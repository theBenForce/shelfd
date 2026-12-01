package worker_test

import (
	"context"
	"database/sql"
	"errors"
	"io"
	"log/slog"
	"sync"
	"testing"
	"time"

	sqlite_vec "github.com/asg017/sqlite-vec-go-bindings/cgo"
	"github.com/shelfd/shelfd/internal/ai"
	"github.com/shelfd/shelfd/internal/database"
	"github.com/shelfd/shelfd/internal/repository"
	"github.com/shelfd/shelfd/internal/worker"
)

func init() {
	sqlite_vec.Auto()
}

type mockAIClient struct {
	mu                        sync.Mutex
	summaryErr                error
	embeddingErr              error
	summaryCalled             int
	embedCalled               int
	onGenerateBatchEmbeddings func(texts []string)
}

func (m *mockAIClient) SummarizeChapter(ctx context.Context, title, chapterText string) (string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.summaryCalled++
	if m.summaryErr != nil {
		return "", m.summaryErr
	}
	return "Summary: " + chapterText[:min(20, len(chapterText))], nil
}

func (m *mockAIClient) GenerateEmbedding(ctx context.Context, text string) ([]float32, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.embedCalled++
	if m.embeddingErr != nil {
		return nil, m.embeddingErr
	}
	vec := make([]float32, 256)
	vec[0] = 1.0
	return vec, nil
}

func (m *mockAIClient) GenerateBatchEmbeddings(ctx context.Context, texts []string) ([][]float32, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.embedCalled += len(texts)
	if m.onGenerateBatchEmbeddings != nil {
		m.onGenerateBatchEmbeddings(texts)
	}
	if m.embeddingErr != nil {
		return nil, m.embeddingErr
	}
	res := make([][]float32, len(texts))
	for i := range texts {
		vec := make([]float32, 256)
		vec[0] = 1.0
		res[i] = vec
	}
	return res, nil
}

func (m *mockAIClient) Chat(ctx context.Context, messages []ai.ChatMessage) (string, error) {
	return "Mock chat response", nil
}

func (m *mockAIClient) ChatWithTools(ctx context.Context, messages []ai.ChatMessage, tools []ai.ToolDefinition) (*ai.ChatResponse, error) {
	return &ai.ChatResponse{Content: "Mock chat response"}, nil
}

func setupTestDB(t *testing.T) (*sql.DB, repository.StorageEngine) {
	t.Helper()
	db, err := database.OpenSQLite(":memory:")
	if err != nil {
		t.Fatalf("failed to open in-memory db: %v", err)
	}
	if err := database.RunMigrations(context.Background(), db); err != nil {
		t.Fatalf("failed to run migrations: %v", err)
	}
	repo := repository.NewSQLiteStorageEngine(db)
	return db, repo
}

func TestWorker_ProcessBatch_Success(t *testing.T) {
	ctx := context.Background()
	db, repo := setupTestDB(t)
	defer db.Close()
	defer repo.Close()

	book := &repository.Book{
		Title:    "Dune",
		FilePath: "Frank Herbert/Dune/Dune.epub",
	}
	if err := repo.CreateBook(ctx, book); err != nil {
		t.Fatalf("create book: %v", err)
	}

	var paras []*repository.Paragraph
	for i := 1; i <= 3; i++ {
		ch := &repository.Chapter{
			BookID:       book.ID,
			ChapterIndex: i,
			ContentPlain: "A beginning is a very delicate time in the universe.",
		}
		if err := repo.CreateChapter(ctx, ch); err != nil {
			t.Fatalf("create chapter %d: %v", i, err)
		}
		paras = append(paras, &repository.Paragraph{
			BookID:         book.ID,
			ChapterID:      ch.ID,
			ChapterIndex:   i,
			StartParagraph: 1,
			EndParagraph:   1,
			Content:        ch.ContentPlain,
		})
	}
	if err := repo.CreateParagraphs(ctx, paras); err != nil {
		t.Fatalf("create paragraphs: %v", err)
	}

	aiMock := &mockAIClient{}
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	w := worker.NewWorker(repo, aiMock, worker.Config{
		BatchSize: 10,
		Logger:    logger,
	})

	count, err := w.ProcessBatch(ctx)
	if err != nil {
		t.Fatalf("process batch: %v", err)
	}
	if count != 3 {
		t.Fatalf("expected 3 paragraphs processed, got %d", count)
	}

	unindexed, err := repo.GetUnindexedParagraphs(ctx, 10)
	if err != nil {
		t.Fatalf("get unindexed: %v", err)
	}
	if len(unindexed) != 0 {
		t.Fatalf("expected 0 unindexed paragraphs, got %d", len(unindexed))
	}

	// Verify second run processes 0
	count2, err := w.ProcessBatch(ctx)
	if err != nil {
		t.Fatalf("process batch 2: %v", err)
	}
	if count2 != 0 {
		t.Fatalf("expected 0 paragraphs processed on second run, got %d", count2)
	}
}

func TestWorker_ProcessBatch_EmptyContent(t *testing.T) {
	ctx := context.Background()
	db, repo := setupTestDB(t)
	defer db.Close()
	defer repo.Close()

	aiMock := &mockAIClient{}
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	w := worker.NewWorker(repo, aiMock, worker.Config{
		BatchSize: 10,
		Logger:    logger,
	})

	count, err := w.ProcessBatch(ctx)
	if err != nil {
		t.Fatalf("process batch with empty db: %v", err)
	}
	if count != 0 {
		t.Fatalf("expected 0 processed, got %d", count)
	}
}

func TestWorker_ProcessBatch_AiErrors(t *testing.T) {
	ctx := context.Background()
	db, repo := setupTestDB(t)
	defer db.Close()
	defer repo.Close()

	book := &repository.Book{
		Title:    "Faulty Book",
		FilePath: "Author/Book/Book.epub",
	}
	if err := repo.CreateBook(ctx, book); err != nil {
		t.Fatalf("create book: %v", err)
	}

	ch := &repository.Chapter{
		BookID:       book.ID,
		ChapterIndex: 1,
		ContentPlain: "Testing error handling.",
	}
	if err := repo.CreateChapter(ctx, ch); err != nil {
		t.Fatalf("create chapter: %v", err)
	}

	para := &repository.Paragraph{
		BookID:         book.ID,
		ChapterID:      ch.ID,
		ChapterIndex:   1,
		StartParagraph: 1,
		EndParagraph:   1,
		Content:        "Testing paragraph embedding error handling.",
	}
	if err := repo.CreateParagraphs(ctx, []*repository.Paragraph{para}); err != nil {
		t.Fatalf("create paragraph: %v", err)
	}

	aiMock := &mockAIClient{embeddingErr: errors.New("upstream embedding failed")}
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	w := worker.NewWorker(repo, aiMock, worker.Config{
		BatchSize: 10,
		Logger:    logger,
	})

	count, err := w.ProcessBatch(ctx)
	if err == nil {
		t.Fatalf("expected error on embedding failure, got nil")
	}
	if count != 0 {
		t.Fatalf("expected 0 processed due to embedding error, got %d", count)
	}
}

func TestWorker_BackgroundTriggerAndStop(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	db, repo := setupTestDB(t)
	defer db.Close()
	defer repo.Close()

	book := &repository.Book{
		Title:    "Trigger Test",
		FilePath: "Author/Book/Book.epub",
	}
	if err := repo.CreateBook(ctx, book); err != nil {
		t.Fatalf("create book: %v", err)
	}

	ch := &repository.Chapter{
		BookID:       book.ID,
		ChapterIndex: 1,
		ContentPlain: "Immediate background processing.",
	}
	if err := repo.CreateChapter(ctx, ch); err != nil {
		t.Fatalf("create chapter: %v", err)
	}

	para := &repository.Paragraph{
		BookID:         book.ID,
		ChapterID:      ch.ID,
		ChapterIndex:   1,
		StartParagraph: 1,
		EndParagraph:   1,
		Content:        ch.ContentPlain,
	}
	if err := repo.CreateParagraphs(ctx, []*repository.Paragraph{para}); err != nil {
		t.Fatalf("create paragraph: %v", err)
	}

	aiMock := &mockAIClient{}
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	w := worker.NewWorker(repo, aiMock, worker.Config{
		BatchSize:    10,
		PollInterval: 50 * time.Millisecond,
		Logger:       logger,
	})

	w.Start(ctx)
	w.Trigger()

	// Wait up to 2 seconds for worker to process
	deadline := time.Now().Add(2 * time.Second)
	success := false
	for time.Now().Before(deadline) {
		unindexed, err := repo.GetUnindexedParagraphs(ctx, 10)
		if err == nil && len(unindexed) == 0 {
			success = true
			break
		}
		time.Sleep(20 * time.Millisecond)
	}

	if !success {
		t.Fatalf("expected paragraph to be processed by background worker via trigger")
	}

	w.Stop()
}

func TestWorker_ProcessParagraphs(t *testing.T) {
	ctx := context.Background()
	db, repo := setupTestDB(t)
	defer db.Close()
	defer repo.Close()

	book := &repository.Book{
		Title:    "Neuromancer",
		FilePath: "William Gibson/Neuromancer/Neuromancer.epub",
	}
	if err := repo.CreateBook(ctx, book); err != nil {
		t.Fatalf("create book: %v", err)
	}

	ch := &repository.Chapter{
		BookID:       book.ID,
		ChapterIndex: 1,
		ContentPlain: "The sky above the port was the color of television, tuned to a dead channel.",
	}
	if err := repo.CreateChapter(ctx, ch); err != nil {
		t.Fatalf("create chapter: %v", err)
	}

	para := &repository.Paragraph{
		BookID:         book.ID,
		ChapterID:      ch.ID,
		ChapterIndex:   1,
		StartParagraph: 1,
		EndParagraph:   1,
		Content:        ch.ContentPlain,
	}
	if err := repo.CreateParagraphs(ctx, []*repository.Paragraph{para}); err != nil {
		t.Fatalf("create paragraph: %v", err)
	}

	aiMock := &mockAIClient{}
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	w := worker.NewWorker(repo, aiMock, worker.Config{
		BatchSize: 10,
		Logger:    logger,
	})

	n, err := w.ProcessBatch(ctx)
	if err != nil {
		t.Fatalf("ProcessBatch error: %v", err)
	}
	if n != 1 {
		t.Errorf("expected 1 processed paragraph, got %d", n)
	}

	// Verify paragraph is indexed in vec_paragraphs
	unindexed, err := repo.GetUnindexedParagraphs(ctx, 10)
	if err != nil {
		t.Fatalf("GetUnindexedParagraphs error: %v", err)
	}
	if len(unindexed) != 0 {
		t.Errorf("expected 0 unindexed paragraphs, got %d", len(unindexed))
	}
}

type callbackAIClient struct {
	mockAIClient
	onGenerateEmbedding func()
}

func (c *callbackAIClient) GenerateEmbedding(ctx context.Context, text string) ([]float32, error) {
	if c.onGenerateEmbedding != nil {
		c.onGenerateEmbedding()
	}
	return c.mockAIClient.GenerateEmbedding(ctx, text)
}

func (c *callbackAIClient) GenerateBatchEmbeddings(ctx context.Context, texts []string) ([][]float32, error) {
	if c.onGenerateEmbedding != nil {
		c.onGenerateEmbedding()
	}
	return c.mockAIClient.GenerateBatchEmbeddings(ctx, texts)
}

func TestWorker_ProcessParagraphs_SetsCurrentBookTitle(t *testing.T) {
	ctx := context.Background()
	db, repo := setupTestDB(t)
	defer db.Close()
	defer repo.Close()

	book := &repository.Book{
		Title:    "Neuromancer",
		FilePath: "William Gibson/Neuromancer/Neuromancer.epub",
	}
	if err := repo.CreateBook(ctx, book); err != nil {
		t.Fatalf("create book: %v", err)
	}

	ch := &repository.Chapter{
		BookID:       book.ID,
		ChapterIndex: 16,
		ContentPlain: "The sky above the port was the color of television, tuned to a dead channel.",
	}
	if err := repo.CreateChapter(ctx, ch); err != nil {
		t.Fatalf("create chapter: %v", err)
	}

	para := &repository.Paragraph{
		BookID:         book.ID,
		ChapterID:      ch.ID,
		ChapterIndex:   16,
		StartParagraph: 94,
		EndParagraph:   101,
		Content:        ch.ContentPlain,
	}
	if err := repo.CreateParagraphs(ctx, []*repository.Paragraph{para}); err != nil {
		t.Fatalf("create paragraph: %v", err)
	}

	var capturedBook string
	var capturedChapter string
	var capturedBusy bool
	var w *worker.Worker

	aiMock := &callbackAIClient{
		onGenerateEmbedding: func() {
			status := w.GetRuntimeStatus()
			capturedBook = status.CurrentBook
			capturedChapter = status.CurrentChapter
			capturedBusy = status.IsBusy
		},
	}
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	w = worker.NewWorker(repo, aiMock, worker.Config{
		BatchSize: 10,
		Logger:    logger,
	})

	n, err := w.ProcessBatch(ctx)
	if err != nil {
		t.Fatalf("ProcessBatch error: %v", err)
	}
	if n != 1 {
		t.Errorf("expected 1 processed paragraph, got %d", n)
	}

	if !capturedBusy {
		t.Errorf("expected worker to be busy during embedding")
	}
	if capturedBook != "Neuromancer" {
		t.Errorf("expected currentBook to be 'Neuromancer', got %q", capturedBook)
	}
	if capturedBook == book.ID {
		t.Errorf("expected currentBook not to be the book UUID %q", book.ID)
	}
	if capturedChapter != "Chapter 16 (p.94-101)" {
		t.Errorf("expected currentChapter to be 'Chapter 16 (p.94-101)', got %q", capturedChapter)
	}
}

func TestWorker_ProcessBatch_TruncatesOversizedUTF8(t *testing.T) {
	ctx := context.Background()
	db, repo := setupTestDB(t)
	defer db.Close()
	defer repo.Close()

	book := &repository.Book{Title: "CJK Oversized", FilePath: "Author/CJK/Book.pdf", Layout: "pdf"}
	if err := repo.CreateBook(ctx, book); err != nil {
		t.Fatal(err)
	}
	ch := &repository.Chapter{BookID: book.ID, ChapterIndex: 1, ContentPlain: "body", SourceFormat: "pdf"}
	if err := repo.CreateChapter(ctx, ch); err != nil {
		t.Fatal(err)
	}

	// 2,400 UTF-8 bytes of 3-byte CJK runes (800 runes)
	oversized := ""
	for i := 0; i < 800; i++ {
		oversized += "漢"
	}
	if err := repo.CreateParagraphs(ctx, []*repository.Paragraph{{
		BookID: book.ID, ChapterID: ch.ID, ChapterIndex: 1, StartParagraph: 1, EndParagraph: 1, Content: oversized,
	}}); err != nil {
		t.Fatal(err)
	}

	var capturedLen int
	aiMock := &mockAIClient{
		onGenerateBatchEmbeddings: func(texts []string) {
			if len(texts) == 1 {
				capturedLen = len(texts[0])
			}
		},
	}
	w := worker.NewWorker(repo, aiMock, worker.Config{
		BatchSize: 10,
		Logger:    slog.New(slog.NewTextHandler(io.Discard, nil)),
	})
	if n, err := w.ProcessBatch(ctx); err != nil || n != 1 {
		t.Fatalf("ProcessBatch failed: n=%d err=%v", n, err)
	}
	if capturedLen == 0 || capturedLen > 1000 {
		t.Fatalf("expected truncated embedding text <= 1000 UTF-8 bytes, got %d", capturedLen)
	}
}


