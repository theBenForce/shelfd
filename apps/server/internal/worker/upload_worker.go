package worker

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/shelfd/shelfd/internal/audio"
	"github.com/shelfd/shelfd/internal/epub"
	"github.com/shelfd/shelfd/internal/events"
	"github.com/shelfd/shelfd/internal/jobs"
	"github.com/shelfd/shelfd/internal/repository"
	"github.com/shelfd/shelfd/internal/scanner"
)

// QueuedCommitMetadata mirrors CommitUploadRequest persisted into upload_jobs.metadata
// when a PDF upload is committed asynchronously (HTTP 202 Accepted).
type QueuedCommitMetadata struct {
	Title             string   `json:"title,omitempty"`
	Authors           []string `json:"authors,omitempty"`
	Series            *string  `json:"series,omitempty"`
	SequenceNumber    *float64 `json:"sequence_number,omitempty"`
	Description       *string  `json:"description,omitempty"`
	Publisher         *string  `json:"publisher,omitempty"`
	Language          *string  `json:"language,omitempty"`
	Genres            []string `json:"genres,omitempty"`
	AttachToBookID    *string  `json:"attach_to_book_id,omitempty"`
	ForceSeparateBook bool     `json:"force_separate_book,omitempty"`
}

// UploadWorkerConfig defines configuration parameters for the upload background worker.
type UploadWorkerConfig struct {
	PollInterval time.Duration
	Hub          *events.Hub
	JobManager   *jobs.Manager
	Logger       *slog.Logger
}

// UploadWorker processes staged EPUB, Audiobook, and PDF files sequentially and registers them in the catalog.
type UploadWorker struct {
	repo          repository.StorageEngine
	ingester      *scanner.Ingester
	chapterWorker *Worker
	hub           *events.Hub
	jobManager    *jobs.Manager
	pollInterval  time.Duration
	logger        *slog.Logger
	notifyCh      chan struct{}
	stopCh        chan struct{}
	stopOnce      sync.Once
	wg            sync.WaitGroup
	procMu        sync.Mutex
}

// NewUploadWorker initializes a new background upload worker.
func NewUploadWorker(
	repo repository.StorageEngine,
	ingester *scanner.Ingester,
	chapterWorker *Worker,
	cfg UploadWorkerConfig,
) *UploadWorker {
	pollInterval := cfg.PollInterval
	if pollInterval <= 0 {
		pollInterval = 3 * time.Second
	}
	logger := cfg.Logger
	if logger == nil {
		logger = slog.Default()
	}

	return &UploadWorker{
		repo:          repo,
		ingester:      ingester,
		chapterWorker: chapterWorker,
		hub:           cfg.Hub,
		jobManager:    cfg.JobManager,
		pollInterval:  pollInterval,
		logger:        logger,
		notifyCh:      make(chan struct{}, 1),
		stopCh:        make(chan struct{}),
	}
}

// Trigger signals the worker to immediately process pending upload jobs.
func (w *UploadWorker) Trigger() {
	select {
	case w.notifyCh <- struct{}{}:
	default:
	}
}

// DrainPending synchronously drains all currently pending upload jobs.
func (w *UploadWorker) DrainPending(ctx context.Context) {
	for {
		if ctx.Err() != nil {
			return
		}
		processed, err := w.ProcessNext(ctx)
		if err != nil || !processed {
			break
		}
	}
}

// ProcessNext fetches and processes a single pending upload job.
// Returns true if a job was found and processed, or false if queue is empty.
func (w *UploadWorker) ProcessNext(ctx context.Context) (bool, error) {
	w.procMu.Lock()
	defer w.procMu.Unlock()

	pendingJobs, err := w.repo.GetPendingUploadJobs(ctx, 1)
	if err != nil {
		return false, fmt.Errorf("getting pending upload jobs: %w", err)
	}
	if len(pendingJobs) == 0 {
		return false, nil
	}

	job := pendingJobs[0]
	w.logger.Info("processing upload job", "job_id", job.ID, "filename", job.Filename)

	if err := w.repo.UpdateUploadJobStatus(ctx, job.ID, "processing", nil, nil); err != nil {
		w.logger.Error("failed to mark job processing", "job_id", job.ID, "error", err)
		return false, err
	}

	bgJobID := "upload-" + job.ID
	if w.jobManager != nil {
		w.jobManager.Create(jobs.CreateOptions{
			ID:       bgJobID,
			Kind:     jobs.KindUploadIngest,
			Title:    "Ingesting Upload",
			Subtitle: job.Filename,
			Status:   jobs.StatusRunning,
			Total:    1,
			Message:  "Parsing metadata...",
			Metadata: map[string]any{
				"upload_job_id": job.ID,
				"filename":      job.Filename,
			},
		})
	}
	failBgJob := func(errMsg string) {
		if w.jobManager != nil {
			w.jobManager.Fail(bgJobID, errMsg)
		}
	}

	// Always ensure staged file and staged cover are removed when done with processing
	defer os.Remove(job.StagedPath)
	stagedCoverPath := filepath.Join(filepath.Dir(job.StagedPath), job.ID+".cover")
	defer os.Remove(stagedCoverPath)

	// Verify staged file exists
	if _, err := os.Stat(job.StagedPath); os.IsNotExist(err) {
		errMsg := "staged file not found on disk"
		_ = w.repo.UpdateUploadJobStatus(ctx, job.ID, "failed", nil, &errMsg)
		failBgJob(errMsg)
		w.logger.Error("upload job failed: staged file missing", "job_id", job.ID)
		return true, nil
	}

	var commitMeta *QueuedCommitMetadata
	if job.Metadata != nil && strings.TrimSpace(*job.Metadata) != "" {
		var parsedMeta QueuedCommitMetadata
		if jsonErr := json.Unmarshal([]byte(*job.Metadata), &parsedMeta); jsonErr == nil {
			commitMeta = &parsedMeta
		}
	}

	fileType, _ := scanner.DetectFileType(job.Filename)
	author := "Unknown"
	title := strings.TrimSuffix(job.Filename, filepath.Ext(job.Filename))

	switch fileType {
	case "epub":
		epubReader, err := epub.Open(job.StagedPath)
		if err != nil {
			errMsg := fmt.Sprintf("invalid epub archive: %v", err)
			_ = w.repo.UpdateUploadJobStatus(ctx, job.ID, "failed", nil, &errMsg)
			failBgJob(errMsg)
			w.logger.Error("upload job failed: opening epub", "job_id", job.ID, "error", err)
			return true, nil
		}
		parsed, err := epubReader.ParseBook()
		epubReader.Close()
		if err != nil {
			errMsg := fmt.Sprintf("failed to parse epub metadata: %v", err)
			_ = w.repo.UpdateUploadJobStatus(ctx, job.ID, "failed", nil, &errMsg)
			failBgJob(errMsg)
			w.logger.Error("upload job failed: parsing metadata", "job_id", job.ID, "error", err)
			return true, nil
		}

		if len(parsed.Authors) > 0 && strings.TrimSpace(parsed.Authors[0].Name) != "" {
			author = parsed.Authors[0].Name
		}
		if strings.TrimSpace(parsed.Title) != "" {
			title = parsed.Title
		}
	case "audiobook":
		meta, err := audio.ExtractMetadata(job.StagedPath)
		if err != nil {
			errMsg := fmt.Sprintf("failed to parse audio metadata: %v", err)
			_ = w.repo.UpdateUploadJobStatus(ctx, job.ID, "failed", nil, &errMsg)
			failBgJob(errMsg)
			w.logger.Error("upload job failed: parsing audio metadata", "job_id", job.ID, "error", err)
			return true, nil
		}
		if meta.Author != "" {
			author = meta.Author
		}
		if meta.Title != "" {
			title = meta.Title
		} else if meta.Album != "" {
			title = meta.Album
		}
	case "pdf":
		if commitMeta != nil && strings.TrimSpace(commitMeta.Title) != "" {
			title = strings.TrimSpace(commitMeta.Title)
		}
		if commitMeta != nil && len(commitMeta.Authors) > 0 && strings.TrimSpace(commitMeta.Authors[0]) != "" {
			author = strings.TrimSpace(commitMeta.Authors[0])
		}
		if commitMeta == nil || strings.TrimSpace(commitMeta.Title) == "" {
			if parsed, err := w.ingester.PDFParser().ParseMetadataOnly(ctx, job.StagedPath, ""); err == nil && parsed != nil {
				if strings.TrimSpace(parsed.Title) != "" && (commitMeta == nil || strings.TrimSpace(commitMeta.Title) == "") {
					title = strings.TrimSpace(parsed.Title)
				}
				if len(parsed.Authors) > 0 && strings.TrimSpace(parsed.Authors[0]) != "" && (commitMeta == nil || len(commitMeta.Authors) == 0) {
					author = strings.TrimSpace(parsed.Authors[0])
				}
			}
		}
	default:
		errMsg := fmt.Sprintf("unsupported upload file type: %s", fileType)
		_ = w.repo.UpdateUploadJobStatus(ctx, job.ID, "failed", nil, &errMsg)
		failBgJob(errMsg)
		return true, nil
	}

	if commitMeta != nil {
		if strings.TrimSpace(commitMeta.Title) != "" {
			title = strings.TrimSpace(commitMeta.Title)
		}
		if len(commitMeta.Authors) > 0 && strings.TrimSpace(commitMeta.Authors[0]) != "" {
			author = strings.TrimSpace(commitMeta.Authors[0])
		}
	}

	if w.jobManager != nil {
		msg := "Importing into library..."
		pct := 50.0
		w.jobManager.UpdateProgress(bgJobID, jobs.ProgressUpdate{
			ItemTitle:       &title,
			ItemProgressPct: &pct,
			Message:         &msg,
		})
	}

	coverBytes, _ := os.ReadFile(stagedCoverPath)

	var book *repository.Book
	attachedCompanion := false

	// Check if PDF should attach to an existing catalog book as a companion file.
	if fileType == "pdf" && commitMeta != nil && !commitMeta.ForceSeparateBook && commitMeta.AttachToBookID != nil && strings.TrimSpace(*commitMeta.AttachToBookID) != "" {
		targetBook, lookupErr := w.repo.GetBookByID(ctx, strings.TrimSpace(*commitMeta.AttachToBookID))
		if lookupErr == nil && targetBook != nil {
			book, err = w.ingester.AttachCompanionPDF(ctx, targetBook, job.Filename, job.StagedPath, nil)
			if err != nil {
				errMsg := fmt.Sprintf("failed to attach companion pdf: %v", err)
				_ = w.repo.UpdateUploadJobStatus(ctx, job.ID, "failed", nil, &errMsg)
				failBgJob(errMsg)
				return true, nil
			}
			attachedCompanion = true
		}
	}

	if !attachedCompanion {
		// For non-PDF books, pre-write staged cover to library directory if present (preserving legacy behavior)
		if fileType != "pdf" && len(coverBytes) > 0 {
			ext := scanner.DetectCoverExtension(coverBytes, ".jpg")
			bookDir := filepath.Join(w.ingester.LibraryDir(), scanner.SanitizeAuthorSegment(author), scanner.SanitizePathSegment(title))
			_ = os.MkdirAll(bookDir, 0o755)
			_ = os.WriteFile(filepath.Join(bookDir, "cover"+ext), coverBytes, 0o644)
		}

		if fileType == "pdf" {
			book, err = w.ingester.SaveUploadFromPath(ctx, author, title, job.Filename, job.StagedPath)
		} else {
			stagedFile, openErr := os.Open(job.StagedPath)
			if openErr != nil {
				errMsg := fmt.Sprintf("failed to open staged file: %v", openErr)
				_ = w.repo.UpdateUploadJobStatus(ctx, job.ID, "failed", nil, &errMsg)
				failBgJob(errMsg)
				w.logger.Error("upload job failed: opening staged file", "job_id", job.ID, "error", openErr)
				return true, nil
			}
			book, err = w.ingester.SaveUpload(ctx, author, title, job.Filename, stagedFile)
			stagedFile.Close()
		}
		if err != nil {
			errMsg := fmt.Sprintf("failed to ingest book into library: %v", err)
			_ = w.repo.UpdateUploadJobStatus(ctx, job.ID, "failed", nil, &errMsg)
			failBgJob(errMsg)
			w.logger.Error("upload job failed: ingestion error", "job_id", job.ID, "error", err)
			return true, nil
		}

		// Persist staged cover for PDFs exclusively to /data/covers/<book_id><ext>
		if fileType == "pdf" && len(coverBytes) > 0 && book != nil {
			if cov, covErr := scanner.PersistBookCover(w.ingester.LibraryDir(), w.ingester.DataDir(), book.ID, filepath.Dir(book.FilePath), true, coverBytes, ""); covErr == nil && cov != nil {
				book.CoverPath = cov
				_ = w.repo.UpdateBook(ctx, book)
			}
		}

		// Apply confirmed CommitUploadRequest metadata overrides (for async 202 PDF commits)
		if commitMeta != nil && book != nil {
			w.applyCommitMetadata(ctx, book, commitMeta)
		}
	}

	if err := w.repo.UpdateUploadJobStatus(ctx, job.ID, "completed", &book.ID, nil); err != nil {
		w.logger.Error("failed to mark job completed", "job_id", job.ID, "error", err)
		failBgJob(err.Error())
		return true, err
	}

	if w.jobManager != nil {
		w.jobManager.Complete(bgJobID, fmt.Sprintf("Added \"%s\" to library", book.Title), map[string]any{
			"book_id":  book.ID,
			"filename": job.Filename,
		})
	}

	w.logger.Info("upload job completed successfully", "job_id", job.ID, "book_id", book.ID, "title", book.Title)

	if w.hub != nil && book != nil {
		w.hub.Broadcast(events.Event{
			Type: events.EventBookAdded,
			Data: book,
		})
	}

	if w.chapterWorker != nil && book != nil {
		if fileType == "epub" {
			w.chapterWorker.Trigger()
		} else if fileType == "pdf" {
			if pdfChs, chErr := w.repo.GetChaptersByFormat(ctx, book.ID, "pdf"); chErr == nil && len(pdfChs) > 0 {
				w.chapterWorker.Trigger()
			}
		}
	}

	return true, nil
}

func (w *UploadWorker) applyCommitMetadata(ctx context.Context, book *repository.Book, meta *QueuedCommitMetadata) {
	changed := false
	if strings.TrimSpace(meta.Title) != "" && book.Title != strings.TrimSpace(meta.Title) {
		book.Title = strings.TrimSpace(meta.Title)
		changed = true
	}
	if meta.Description != nil {
		book.Description = meta.Description
		changed = true
	}
	if meta.Publisher != nil {
		book.Publisher = meta.Publisher
		changed = true
	}
	if meta.Language != nil {
		book.Language = meta.Language
		changed = true
	}
	if changed {
		_ = w.repo.UpdateBook(ctx, book)
	}
	if len(meta.Authors) > 0 {
		_ = w.repo.ClearBookAuthors(ctx, book.ID)
		for _, aName := range meta.Authors {
			if clean := strings.TrimSpace(aName); clean != "" {
				if author, err := w.repo.UpsertAuthor(ctx, clean); err == nil {
					_ = w.repo.LinkBookAuthor(ctx, book.ID, author.ID, "Author")
				}
			}
		}
	}
	if meta.Series != nil && strings.TrimSpace(*meta.Series) != "" {
		seriesName := scanner.CleanSeriesName(*meta.Series)
		if series, err := w.repo.UpsertSeries(ctx, seriesName, nil); err == nil {
			_ = w.repo.LinkBookSeries(ctx, book.ID, series.ID, meta.SequenceNumber)
		}
	}
	if len(meta.Genres) > 0 {
		for _, gName := range meta.Genres {
			if clean := strings.TrimSpace(gName); clean != "" {
				if genre, err := w.repo.UpsertGenre(ctx, clean); err == nil {
					_ = w.repo.LinkBookGenre(ctx, book.ID, genre.ID)
				}
			}
		}
	}
}

// Start begins background processing of upload jobs.
func (w *UploadWorker) Start(ctx context.Context) {
	// Startup recovery: reset any orphaned processing jobs back to queued
	pending, err := w.repo.GetPendingUploadJobs(ctx, 100)
	if err == nil {
		for _, job := range pending {
			if job.Status == "processing" {
				w.logger.Warn("re-queuing interrupted upload job from prior run", "job_id", job.ID)
				_ = w.repo.UpdateUploadJobStatus(ctx, job.ID, "queued", nil, nil)
			}
		}
	}

	w.wg.Add(1)
	go func() {
		defer w.wg.Done()
		ticker := time.NewTicker(w.pollInterval)
		defer ticker.Stop()

		for {
			select {
			case <-ctx.Done():
				return
			case <-w.stopCh:
				return
			case <-ticker.C:
				w.processDrain(ctx)
			case <-w.notifyCh:
				w.processDrain(ctx)
			}
		}
	}()
}

func (w *UploadWorker) processDrain(ctx context.Context) {
	for {
		if ctx.Err() != nil {
			return
		}
		processed, err := w.ProcessNext(ctx)
		if err != nil || !processed {
			break
		}
	}
}

// Stop terminates the background upload worker and waits for current jobs to finish.
func (w *UploadWorker) Stop() {
	w.stopOnce.Do(func() {
		close(w.stopCh)
	})
	w.wg.Wait()
}
