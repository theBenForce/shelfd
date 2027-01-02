package api_test

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"log/slog"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	sqlite_vec "github.com/asg017/sqlite-vec-go-bindings/cgo"
	"golang.org/x/crypto/bcrypt"

	"github.com/shelfd/shelfd/internal/ai"
	"github.com/shelfd/shelfd/internal/api"
	"github.com/shelfd/shelfd/internal/database"
	"github.com/shelfd/shelfd/internal/epub"
	"github.com/shelfd/shelfd/internal/events"
	"github.com/shelfd/shelfd/internal/mcp"
	"github.com/shelfd/shelfd/internal/repository"
	"github.com/shelfd/shelfd/internal/scanner"
	"github.com/shelfd/shelfd/internal/ulid"
	"github.com/shelfd/shelfd/internal/worker"
)

func init() {
	sqlite_vec.Auto()
}

type mockAIClient struct {
	summaryResp string
	summaryErr  error
	embedResp   []float32
	embedErr    error
	chatResp    string
	chatErr     error
}

func (m *mockAIClient) SummarizeChapter(ctx context.Context, title, content string) (string, error) {
	if m.summaryErr != nil {
		return "", m.summaryErr
	}
	if m.summaryResp != "" {
		return m.summaryResp, nil
	}
	return "Mock summary for " + title, nil
}

func (m *mockAIClient) GenerateEmbedding(ctx context.Context, text string) ([]float32, error) {
	if m.embedErr != nil {
		return nil, m.embedErr
	}
	if len(m.embedResp) > 0 {
		return m.embedResp, nil
	}
	vec := make([]float32, 256)
	vec[0] = 0.1
	return vec, nil
}

func (m *mockAIClient) GenerateBatchEmbeddings(ctx context.Context, texts []string) ([][]float32, error) {
	res := make([][]float32, len(texts))
	for i, t := range texts {
		emb, err := m.GenerateEmbedding(ctx, t)
		if err != nil {
			return nil, err
		}
		res[i] = emb
	}
	return res, nil
}

func (m *mockAIClient) Chat(ctx context.Context, messages []ai.ChatMessage) (string, error) {
	if m.chatErr != nil {
		return "", m.chatErr
	}
	if m.chatResp != "" {
		return m.chatResp, nil
	}
	return "Mock AI response about the book.", nil
}

func (m *mockAIClient) ChatWithTools(ctx context.Context, messages []ai.ChatMessage, tools []ai.ToolDefinition) (*ai.ChatResponse, error) {
	if m.chatErr != nil {
		return nil, m.chatErr
	}
	if m.chatResp != "" {
		return &ai.ChatResponse{Content: m.chatResp}, nil
	}
	hasToolResult := false
	for _, msg := range messages {
		if msg.Role == "tool" {
			hasToolResult = true
			break
		}
	}
	if len(tools) > 0 && !hasToolResult {
		return &ai.ChatResponse{
			ToolCalls: []ai.ToolCall{
				{
					ID:        "call_test_1",
					Name:      "read_chapter_content",
					Arguments: `{"chapter_index":1}`,
				},
			},
		}, nil
	}
	return &ai.ChatResponse{Content: "Mock AI response about the book."}, nil
}

type testFixture struct {
	db           *sql.DB
	repo         repository.StorageEngine
	ingester     *scanner.Ingester
	scanner      *scanner.Scanner
	worker       *worker.Worker
	uploadWorker *worker.UploadWorker
	aiClient     *mockAIClient
	hub          *events.Hub
	handler      http.Handler
	jwtSecret    string
	dataDir      string
	libDir       string
	user         *repository.User
	password     string
}

func strPtr(s string) *string {
	return &s
}

func setupAPITest(t *testing.T) *testFixture {
	t.Helper()

	dataDir := t.TempDir()
	libDir := t.TempDir()

	db, err := database.OpenSQLite(":memory:")
	if err != nil {
		t.Fatalf("failed to open sqlite: %v", err)
	}
	if err := database.RunMigrations(context.Background(), db); err != nil {
		t.Fatalf("failed to run migrations: %v", err)
	}
	repo := repository.NewSQLiteStorageEngine(db)

	password := "admin-secret-123"
	hash, err := bcrypt.GenerateFromPassword([]byte(password), bcrypt.MinCost)
	if err != nil {
		t.Fatalf("failed to hash password: %v", err)
	}

	user := &repository.User{
		Username:     "admin",
		PasswordHash: string(hash),
	}
	if err := repo.CreateUser(context.Background(), user); err != nil {
		t.Fatalf("failed to create user: %v", err)
	}

	ingester := scanner.NewIngester(repo, libDir, dataDir)
	s := scanner.NewScanner(libDir)
	jwtSecret := "super-secure-jwt-test-secret-key-123"
	hub := events.NewHub()

	uploadWorker := worker.NewUploadWorker(repo, ingester, nil, worker.UploadWorkerConfig{
		Hub: hub,
	})
	aiClient := &mockAIClient{}

	handler := api.NewRouter(api.RouterConfig{
		Repo:            repo,
		Ingester:        ingester,
		Scanner:         s,
		Worker:          nil,
		UploadWorker:    uploadWorker,
		AIClient:        aiClient,
		ToolInvoker:     mcp.NewToolExecutor(repo, aiClient, slog.Default()),
		Hub:             hub,
		DataDir:         dataDir,
		LibraryDir:      libDir,
		JWTSecret:       jwtSecret,
		Host:            "127.0.0.1",
		Port:            8080,
		Version:         "0.1.0-test",
		DefaultUsername: "admin",
	})

	return &testFixture{
		db:           db,
		repo:         repo,
		ingester:     ingester,
		scanner:      s,
		worker:       nil,
		uploadWorker: uploadWorker,
		aiClient:     aiClient,
		hub:          hub,
		handler:      handler,
		jwtSecret:    jwtSecret,
		dataDir:      dataDir,
		libDir:       libDir,
		user:         user,
		password:     password,
	}
}

func (f *testFixture) loginAndGetToken(t *testing.T) string {
	t.Helper()
	body := fmt.Sprintf(`{"username":"%s","password":"%s"}`, f.user.Username, f.password)
	req := httptest.NewRequest(http.MethodPost, "/api/v1/auth/login", strings.NewReader(body))
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 on login, got %d: %s", rec.Code, rec.Body.String())
	}

	var resp api.LoginResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode login response: %v", err)
	}
	return resp.Token
}

func TestAPI_Auth_LoginAndMe(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	// 1. Invalid password
	badLogin := `{"username":"admin","password":"wrong-password"}`
	req := httptest.NewRequest(http.MethodPost, "/api/v1/auth/login", strings.NewReader(badLogin))
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("expected 401 for wrong password, got %d", rec.Code)
	}

	// 2. Non-existent username
	badUser := `{"username":"ghost","password":"wrong-password"}`
	req = httptest.NewRequest(http.MethodPost, "/api/v1/auth/login", strings.NewReader(badUser))
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("expected 401 for wrong user, got %d", rec.Code)
	}

	// 3. Valid login
	token := f.loginAndGetToken(t)
	if token == "" {
		t.Fatalf("expected non-empty token")
	}

	// 4. Access /api/v1/auth/me with token
	req = httptest.NewRequest(http.MethodGet, "/api/v1/auth/me", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 for me endpoint, got %d: %s", rec.Code, rec.Body.String())
	}

	var meResp struct {
		User api.UserResponse `json:"user"`
	}
	json.Unmarshal(rec.Body.Bytes(), &meResp)
	if meResp.User.Username != "admin" {
		t.Errorf("expected username admin, got %s", meResp.User.Username)
	}

	// 5. Access /api/v1/auth/me without token -> 401
	req = httptest.NewRequest(http.MethodGet, "/api/v1/auth/me", nil)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("expected 401 without token, got %d", rec.Code)
	}
}

func TestAPI_AuthCookie_LoginAndMeAndLogout(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	// 1. Login sets shelfd_token cookie
	loginBody := fmt.Sprintf(`{"username":"%s","password":"%s"}`, f.user.Username, f.password)
	req := httptest.NewRequest(http.MethodPost, "/api/v1/auth/login", strings.NewReader(loginBody))
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 on login, got %d", rec.Code)
	}

	cookies := rec.Result().Cookies()
	var authCookie *http.Cookie
	for _, c := range cookies {
		if c.Name == "shelfd_token" {
			authCookie = c
			break
		}
	}
	if authCookie == nil {
		t.Fatalf("expected shelfd_token cookie to be set on login")
	}
	if !authCookie.HttpOnly {
		t.Errorf("expected HttpOnly to be true on shelfd_token cookie")
	}
	if authCookie.Path != "/" {
		t.Errorf("expected Path=/ on shelfd_token cookie, got %s", authCookie.Path)
	}

	// 2. Access /api/v1/auth/me using ONLY the cookie
	meReq := httptest.NewRequest(http.MethodGet, "/api/v1/auth/me", nil)
	meReq.AddCookie(authCookie)
	meRec := httptest.NewRecorder()
	f.handler.ServeHTTP(meRec, meReq)
	if meRec.Code != http.StatusOK {
		t.Fatalf("expected 200 on /me with cookie, got %d: %s", meRec.Code, meRec.Body.String())
	}

	// 3. Logout clears the cookie
	logoutReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/logout", nil)
	logoutReq.AddCookie(authCookie)
	logoutRec := httptest.NewRecorder()
	f.handler.ServeHTTP(logoutRec, logoutReq)
	if logoutRec.Code != http.StatusOK {
		t.Fatalf("expected 200 on logout, got %d", logoutRec.Code)
	}

	logoutCookies := logoutRec.Result().Cookies()
	var clearedCookie *http.Cookie
	for _, c := range logoutCookies {
		if c.Name == "shelfd_token" {
			clearedCookie = c
			break
		}
	}
	if clearedCookie == nil {
		t.Fatalf("expected shelfd_token cookie to be cleared on logout")
	}
	if clearedCookie.MaxAge > 0 || clearedCookie.Value != "" {
		t.Errorf("expected cookie to be expired, got MaxAge %d, value %q", clearedCookie.MaxAge, clearedCookie.Value)
	}
}

func TestAPI_Auth_ChangePassword(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	token := f.loginAndGetToken(t)

	// 1. Without token -> 401
	payload := `{"current_password":"admin-secret-123","new_password":"brand-new-password-456"}`
	req := httptest.NewRequest(http.MethodPost, "/api/v1/auth/change-password", strings.NewReader(payload))
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("expected 401 without token, got %d", rec.Code)
	}

	// 2. Incorrect current password -> 401
	wrongOldPass := `{"current_password":"wrong-admin-secret","new_password":"brand-new-password-456"}`
	req = httptest.NewRequest(http.MethodPost, "/api/v1/auth/change-password", strings.NewReader(wrongOldPass))
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("expected 401 for wrong current password, got %d", rec.Code)
	}

	// 3. Short new password (<6 chars) -> 400
	shortPass := `{"current_password":"admin-secret-123","new_password":"short"}`
	req = httptest.NewRequest(http.MethodPost, "/api/v1/auth/change-password", strings.NewReader(shortPass))
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusBadRequest {
		t.Errorf("expected 400 for short new password, got %d", rec.Code)
	}

	// 4. Empty fields -> 400
	emptyFields := `{"current_password":"","new_password":""}`
	req = httptest.NewRequest(http.MethodPost, "/api/v1/auth/change-password", strings.NewReader(emptyFields))
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusBadRequest {
		t.Errorf("expected 400 for empty fields, got %d", rec.Code)
	}

	// 5. Successful password change -> 200
	successPayload := `{"current_password":"admin-secret-123","new_password":"brand-new-password-456"}`
	req = httptest.NewRequest(http.MethodPost, "/api/v1/auth/change-password", strings.NewReader(successPayload))
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 on successful password change, got %d: %s", rec.Code, rec.Body.String())
	}

	// 6. Old password login now fails -> 401
	oldLogin := `{"username":"admin","password":"admin-secret-123"}`
	req = httptest.NewRequest(http.MethodPost, "/api/v1/auth/login", strings.NewReader(oldLogin))
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("expected 401 using old password, got %d", rec.Code)
	}

	// 7. New password login succeeds -> 200
	newLogin := `{"username":"admin","password":"brand-new-password-456"}`
	req = httptest.NewRequest(http.MethodPost, "/api/v1/auth/login", strings.NewReader(newLogin))
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Errorf("expected 200 using new password, got %d: %s", rec.Code, rec.Body.String())
	}
}

func TestAPI_Auth_Tokens(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	jwtToken := f.loginAndGetToken(t)

	// 1. Create API token
	createReq := `{"name":"Cursor Integration"}`
	req := httptest.NewRequest(http.MethodPost, "/api/v1/auth/tokens", strings.NewReader(createReq))
	req.Header.Set("Authorization", "Bearer "+jwtToken)
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusCreated {
		t.Fatalf("expected 201 on create token, got %d: %s", rec.Code, rec.Body.String())
	}

	var tokenResp api.CreateTokenResponse
	json.Unmarshal(rec.Body.Bytes(), &tokenResp)
	if !strings.HasPrefix(tokenResp.Token, "shelfd_") {
		t.Errorf("expected shelfd_ prefix on token, got %s", tokenResp.Token)
	}

	// 2. List API tokens
	req = httptest.NewRequest(http.MethodGet, "/api/v1/auth/tokens", nil)
	req.Header.Set("Authorization", "Bearer "+jwtToken)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 on list tokens, got %d: %s", rec.Code, rec.Body.String())
	}

	var listResp struct {
		Tokens []api.APITokenListItem `json:"tokens"`
	}
	json.Unmarshal(rec.Body.Bytes(), &listResp)
	if len(listResp.Tokens) != 1 || listResp.Tokens[0].ID != tokenResp.ID {
		t.Fatalf("expected 1 token matching created id, got %v", listResp.Tokens)
	}

	// 3. Use newly created API token directly on protected endpoint
	req = httptest.NewRequest(http.MethodGet, "/api/v1/auth/me", nil)
	req.Header.Set("Authorization", "Bearer "+tokenResp.Token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 when authenticated via API token, got %d", rec.Code)
	}

	// 4. Delete token
	req = httptest.NewRequest(http.MethodDelete, "/api/v1/auth/tokens/"+tokenResp.ID, nil)
	req.Header.Set("Authorization", "Bearer "+jwtToken)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 on delete token, got %d", rec.Code)
	}

	// 5. Try accessing endpoint with deleted token -> 401
	req = httptest.NewRequest(http.MethodGet, "/api/v1/auth/me", nil)
	req.Header.Set("Authorization", "Bearer "+tokenResp.Token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("expected 401 on deleted token, got %d", rec.Code)
	}
}

func TestAPI_Books_CRUDAndBrowsing(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	ctx := context.Background()
	token := f.loginAndGetToken(t)

	// Seed data
	author, _ := f.repo.UpsertAuthor(ctx, "Arthur C. Clarke")
	genre, _ := f.repo.UpsertGenre(ctx, "Hard Sci-Fi")
	series, _ := f.repo.UpsertSeries(ctx, "Space Odyssey", nil)

	book := &repository.Book{
		Title:    "2001: A Space Odyssey",
		FilePath: "Arthur C Clarke/2001/2001.epub",
	}
	f.repo.CreateBook(ctx, book)
	f.repo.LinkBookAuthor(ctx, book.ID, author.ID, "author")
	f.repo.LinkBookGenre(ctx, book.ID, genre.ID)
	seq := 1.0
	f.repo.LinkBookSeries(ctx, book.ID, series.ID, &seq)

	chTitle := "Primeval Night"
	f.repo.CreateChapter(ctx, &repository.Chapter{
		BookID:       book.ID,
		ChapterIndex: 1,
		Title:        &chTitle,
		Summary:      "The dawn of man and the arrival of the black monolith.",
		ContentPlain: "A drought of ten million years had come to an end.",
	})

	// 1. List books
	req := httptest.NewRequest(http.MethodGet, "/api/v1/books", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 on list books, got %d: %s", rec.Code, rec.Body.String())
	}

	var listResp struct {
		Books []api.BookListItem `json:"books"`
		Total int                `json:"total"`
	}
	json.Unmarshal(rec.Body.Bytes(), &listResp)
	if listResp.Total != 1 || len(listResp.Books) != 1 {
		t.Fatalf("expected 1 book, got total=%d len=%d", listResp.Total, len(listResp.Books))
	}
	if listResp.Books[0].Title != "2001: A Space Odyssey" {
		t.Errorf("expected title 2001, got %s", listResp.Books[0].Title)
	}
	if len(listResp.Books[0].Authors) == 0 || listResp.Books[0].Authors[0].Name != "Arthur C. Clarke" {
		t.Errorf("expected author Arthur C. Clarke, got %v", listResp.Books[0].Authors)
	}

	// 2. Filter by author
	req = httptest.NewRequest(http.MethodGet, "/api/v1/books?author_id="+author.ID, nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	json.Unmarshal(rec.Body.Bytes(), &listResp)
	if len(listResp.Books) != 1 {
		t.Errorf("expected 1 book for matching author filter, got %d", len(listResp.Books))
	}

	// 3. Search query
	req = httptest.NewRequest(http.MethodGet, "/api/v1/books?search=Odyssey", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	json.Unmarshal(rec.Body.Bytes(), &listResp)
	if len(listResp.Books) != 1 {
		t.Errorf("expected 1 book for matching search, got %d", len(listResp.Books))
	}

	// 3b. Search with Author:"Arthur C. Clarke" syntax
	req = httptest.NewRequest(http.MethodGet, "/api/v1/books?search=Author:%22Arthur%20C.%20Clarke%22", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	var authorSyntaxResp struct {
		Books []api.BookListItem `json:"books"`
	}
	json.Unmarshal(rec.Body.Bytes(), &authorSyntaxResp)
	if len(authorSyntaxResp.Books) != 1 {
		t.Errorf("expected 1 book for Author:\"Arthur C. Clarke\" syntax search, got %d", len(authorSyntaxResp.Books))
	}

	// 3c. Search with combined title and Author:"Clarke" syntax
	req = httptest.NewRequest(http.MethodGet, "/api/v1/books?search=Odyssey%20Author:%22Clarke%22", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	var combinedSyntaxResp struct {
		Books []api.BookListItem `json:"books"`
	}
	json.Unmarshal(rec.Body.Bytes(), &combinedSyntaxResp)
	if len(combinedSyntaxResp.Books) != 1 {
		t.Errorf("expected 1 book for combined title and author search, got %d", len(combinedSyntaxResp.Books))
	}

	// 3d. Test GET /api/v1/topics
	topicReq := httptest.NewRequest(http.MethodGet, "/api/v1/topics", nil)
	topicReq.Header.Set("Authorization", "Bearer "+token)
	topicRec := httptest.NewRecorder()
	f.handler.ServeHTTP(topicRec, topicReq)
	if topicRec.Code != http.StatusOK {
		t.Errorf("expected 200 for GET /api/v1/topics, got %d", topicRec.Code)
	}

	// 4. Get book detail
	req = httptest.NewRequest(http.MethodGet, "/api/v1/books/"+book.ID, nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 on get book, got %d: %s", rec.Code, rec.Body.String())
	}

	var detailResp api.BookDetailResponse
	json.Unmarshal(rec.Body.Bytes(), &detailResp)
	if len(detailResp.Chapters) != 1 || detailResp.Chapters[0].Summary == "" {
		t.Errorf("expected 1 chapter with summary, got %v", detailResp.Chapters)
	}
	if len(detailResp.Spine) != 1 || detailResp.Spine[0].ID == "" {
		t.Errorf("expected 1 spine item with valid ID, got %v", detailResp.Spine)
	}

	chapterID := detailResp.Spine[0].ID

	// 5. Get chapter reading content by index (1)
	req = httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/books/%s/chapters/1", book.ID), nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 on get chapter by index, got %d: %s", rec.Code, rec.Body.String())
	}

	var chResp repository.Chapter
	json.Unmarshal(rec.Body.Bytes(), &chResp)
	if !strings.Contains(chResp.ContentPlain, "A drought of ten million years") {
		t.Errorf("unexpected chapter content: %s", chResp.ContentPlain)
	}

	// 5a. Get chapter reading content by chapter ID (ULID/UUID)
	req = httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/books/%s/chapters/%s", book.ID, chapterID), nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 on get chapter by ID, got %d: %s", rec.Code, rec.Body.String())
	}

	// 5b. Get chapter reading content by index 0 (legacy fallback to first spine item)
	req = httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/books/%s/chapters/0", book.ID), nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 on get chapter index 0 fallback, got %d: %s", rec.Code, rec.Body.String())
	}

	// 5c. Direct chapter endpoint GET /api/v1/chapters/{id}
	req = httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/chapters/%s", chapterID), nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 on direct get chapter, got %d: %s", rec.Code, rec.Body.String())
	}

	// 6. Get non-existent chapter
	req = httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/books/%s/chapters/99", book.ID), nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusNotFound {
		t.Errorf("expected 404 for missing chapter, got %d", rec.Code)
	}
}

func TestAPI_Books_Reparse(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	ctx := context.Background()
	token := f.loginAndGetToken(t)

	// Create a minimal EPUB file in f.libDir
	bookDir := filepath.Join(f.libDir, "Author", "Title")
	if err := os.MkdirAll(bookDir, 0755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	epubPath := filepath.Join(bookDir, "Title.epub")

	writeEPUB := func(chContent string) {
		buf := new(bytes.Buffer)
		zw := zip.NewWriter(buf)
		m, _ := zw.Create("mimetype")
		m.Write([]byte("application/epub+zip"))
		w, _ := zw.Create("META-INF/container.xml")
		w.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))
		opf, _ := zw.Create("content.opf")
		opf.Write([]byte(`<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Test Title</dc:title><dc:creator>Author</dc:creator></metadata><manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/></spine></package>`))
		ch1, _ := zw.Create("ch1.xhtml")
		ch1.Write([]byte(chContent))
		zw.Close()
		os.WriteFile(epubPath, buf.Bytes(), 0644)
	}

	writeEPUB(`<html><body><h1>Old Heading</h1><p>Old text</p></body></html>`)
	relPath := filepath.Join("Author", "Title", "Title.epub")
	book, err := f.ingester.IngestFile(ctx, epubPath, relPath)
	if err != nil {
		t.Fatalf("IngestFile: %v", err)
	}

	// Update EPUB content on disk
	writeEPUB(`<html><body><h2>New Subheading</h2><p>New formatted text with <em>italics</em> and <a href="#fn"><sup class="sup">1</sup></a> footnote.</p></body></html>`)

	// 1. Call POST /api/v1/books/{id}/reparse
	req := httptest.NewRequest(http.MethodPost, fmt.Sprintf("/api/v1/books/%s/reparse", book.ID), nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on reparse, got %d: %s", rec.Code, rec.Body.String())
	}

	// 2. Fetch chapter content via API
	req = httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/books/%s/chapters/0", book.ID), nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on get chapter, got %d: %s", rec.Code, rec.Body.String())
	}

	var chResp repository.Chapter
	if err := json.Unmarshal(rec.Body.Bytes(), &chResp); err != nil {
		t.Fatalf("unmarshal chapter: %v", err)
	}

	if !strings.Contains(chResp.ContentPlain, "## New Subheading") {
		t.Errorf("expected content to contain ## New Subheading, got: %s", chResp.ContentPlain)
	}
	if !strings.Contains(chResp.ContentPlain, "[1]") {
		t.Errorf("expected content to contain [1], got: %s", chResp.ContentPlain)
	}

	// 3. Test reparse non-existent book
	req = httptest.NewRequest(http.MethodPost, "/api/v1/books/nonexistent-id/reparse", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusNotFound {
		t.Errorf("expected 404 for nonexistent book reparse, got %d", rec.Code)
	}
}

func TestAPI_Books_Cover(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	token := f.loginAndGetToken(t)
	bookID := "book-with-cover-123"
	coversDir := filepath.Join(f.dataDir, "covers")
	os.MkdirAll(coversDir, 0755)

	coverPath := filepath.Join(coversDir, bookID+".jpg")
	os.WriteFile(coverPath, []byte("fake-jpeg-data"), 0644)

	// Unauthenticated request should return 401
	unauthReq := httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/books/%s/cover", bookID), nil)
	unauthRec := httptest.NewRecorder()
	f.handler.ServeHTTP(unauthRec, unauthReq)
	if unauthRec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 for unauthenticated cover, got %d", unauthRec.Code)
	}

	// Cover endpoint authenticated via cookie
	req := httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/books/%s/cover", bookID), nil)
	req.AddCookie(&http.Cookie{Name: "shelfd_token", Value: token})
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 for cover, got %d: %s", rec.Code, rec.Body.String())
	}
	if rec.Header().Get("Content-Type") != "image/jpeg" {
		t.Errorf("expected Content-Type image/jpeg, got %s", rec.Header().Get("Content-Type"))
	}
	if !strings.Contains(rec.Header().Get("Cache-Control"), "public") {
		t.Errorf("expected Cache-Control public, got %s", rec.Header().Get("Cache-Control"))
	}

	// Missing cover (authenticated)
	req = httptest.NewRequest(http.MethodGet, "/api/v1/books/missing-book/cover", nil)
	req.AddCookie(&http.Cookie{Name: "shelfd_token", Value: token})
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusNotFound {
		t.Errorf("expected 404 for missing cover, got %d", rec.Code)
	}
}

func TestAPI_Books_UpdateMetadataAndCover(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	ctx := context.Background()
	token := f.loginAndGetToken(t)

	// Create an EPUB on disk
	bookDir := filepath.Join(f.libDir, "Original Author", "Original Title")
	os.MkdirAll(bookDir, 0755)
	epubPath := filepath.Join(bookDir, "Original Title.epub")

	buf := new(bytes.Buffer)
	zw := zip.NewWriter(buf)
	m, _ := zw.Create("mimetype")
	m.Write([]byte("application/epub+zip"))
	w, _ := zw.Create("META-INF/container.xml")
	w.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))
	opf, _ := zw.Create("content.opf")
	opf.Write([]byte(`<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Original Title</dc:title><dc:creator>Original Author</dc:creator></metadata><manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/></spine></package>`))
	ch1, _ := zw.Create("ch1.xhtml")
	ch1.Write([]byte(`<html><body><h1>Original Chapter</h1></body></html>`))
	zw.Close()
	os.WriteFile(epubPath, buf.Bytes(), 0644)

	relPath := filepath.Join("Original Author", "Original Title", "Original Title.epub")
	book, err := f.ingester.IngestFile(ctx, epubPath, relPath)
	if err != nil {
		t.Fatalf("IngestFile: %v", err)
	}

	// 1. Update metadata via PUT /api/v1/books/{id}/metadata
	updatePayload := `{
		"title": "Updated Title",
		"authors": ["Author One", "Author Two"],
		"series": "Galactic Chronicles",
		"sequence_number": 3.5,
		"description": "An updated epic space saga.",
		"publisher": "Orbit Books",
		"language": "en",
		"genres": ["Sci-Fi", "Space Opera"],
		"topics": ["Artificial Intelligence"]
	}`
	req := httptest.NewRequest(http.MethodPut, fmt.Sprintf("/api/v1/books/%s/metadata", book.ID), strings.NewReader(updatePayload))
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on update metadata, got %d: %s", rec.Code, rec.Body.String())
	}

	var updatedResp api.BookDetailResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &updatedResp); err != nil {
		t.Fatalf("unmarshal updated response: %v", err)
	}

	if updatedResp.Title != "Updated Title" {
		t.Errorf("expected Title 'Updated Title', got '%s'", updatedResp.Title)
	}
	if len(updatedResp.Authors) != 2 {
		t.Errorf("expected 2 authors, got %d", len(updatedResp.Authors))
	}
	if len(updatedResp.Genres) != 2 {
		t.Errorf("expected 2 genres, got %d", len(updatedResp.Genres))
	}
	if len(updatedResp.Series) != 1 || updatedResp.Series[0].Name != "Galactic Chronicles" || updatedResp.Series[0].SequenceNumber == nil || *updatedResp.Series[0].SequenceNumber != 3.5 {
		t.Errorf("expected series Galactic Chronicles #3.5, got %v", updatedResp.Series)
	}

	// 2. Verify EPUB file on disk was modified with new title and authors
	epubReader, err := epub.Open(epubPath)
	if err != nil {
		t.Fatalf("opening updated epub: %v", err)
	}
	parsed, err := epubReader.ParseBook()
	epubReader.Close()
	if err != nil {
		t.Fatalf("parsing updated epub: %v", err)
	}
	if parsed.Title != "Updated Title" {
		t.Errorf("expected EPUB title 'Updated Title', got '%s'", parsed.Title)
	}
	if len(parsed.Authors) != 2 {
		t.Errorf("expected 2 authors in EPUB, got %d", len(parsed.Authors))
	}

	// 3. Upload cover via POST /api/v1/books/{id}/cover
	pngHeader := []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}
	bodyBuf := new(bytes.Buffer)
	mpw := multipart.NewWriter(bodyBuf)
	part, _ := mpw.CreateFormFile("cover", "cover.png")
	part.Write(pngHeader)
	mpw.Close()

	coverReq := httptest.NewRequest(http.MethodPost, fmt.Sprintf("/api/v1/books/%s/cover", book.ID), bodyBuf)
	coverReq.Header.Set("Authorization", "Bearer "+token)
	coverReq.Header.Set("Content-Type", mpw.FormDataContentType())
	coverRec := httptest.NewRecorder()
	f.handler.ServeHTTP(coverRec, coverReq)

	if coverRec.Code != http.StatusOK {
		t.Fatalf("expected 200 on cover upload, got %d: %s", coverRec.Code, coverRec.Body.String())
	}

	// Verify cover file was written
	coverFile := filepath.Join(bookDir, "cover.png")
	if _, err := os.Stat(coverFile); os.IsNotExist(err) {
		t.Errorf("expected cover file to be written at %s", coverFile)
	}
}

func TestAPI_Taxonomy(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	ctx := context.Background()
	token := f.loginAndGetToken(t)

	f.repo.UpsertAuthor(ctx, "Stanislaw Lem")
	f.repo.UpsertGenre(ctx, "Philosophical Sci-Fi")
	f.repo.UpsertSeries(ctx, "Ijon Tichy", nil)

	// Authors
	req := httptest.NewRequest(http.MethodGet, "/api/v1/authors", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "Stanislaw Lem") {
		t.Errorf("expected author in response, got %s", rec.Body.String())
	}

	// Genres
	req = httptest.NewRequest(http.MethodGet, "/api/v1/genres", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "Philosophical Sci-Fi") {
		t.Errorf("expected genre in response, got %s", rec.Body.String())
	}

	// Series
	req = httptest.NewRequest(http.MethodGet, "/api/v1/series", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "Ijon Tichy") {
		t.Errorf("expected series in response, got %s", rec.Body.String())
	}
}

func TestAPI_ConnectInfo(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	req := httptest.NewRequest(http.MethodGet, "/api/v1/server/connect-info", nil)
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 for connect-info, got %d", rec.Code)
	}

	var resp api.ConnectInfoResponse
	json.Unmarshal(rec.Body.Bytes(), &resp)
	if resp.ServerName != "Shelfd" || resp.PairingPayload == "" || resp.DefaultUsername != "admin" {
		t.Errorf("unexpected connect-info response: %+v", resp)
	}
}

func TestAPI_LibraryScan(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	token := f.loginAndGetToken(t)

	req := httptest.NewRequest(http.MethodPost, "/api/v1/library/scan", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusAccepted {
		t.Fatalf("expected 202 Accepted on scan trigger, got %d: %s", rec.Code, rec.Body.String())
	}
}

func TestAPI_GetBookCover(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	ctx := context.Background()
	token := f.loginAndGetToken(t)

	// 1. Book with JPEG cover in libraryDir
	book1 := &repository.Book{
		ID:        "book-cov-1",
		Title:     "Solaris",
		FilePath:  "Stanislaw Lem/Solaris/Solaris.epub",
		CoverPath: strPtr("Stanislaw Lem/Solaris/cover.jpg"),
	}
	if err := f.repo.CreateBook(ctx, book1); err != nil {
		t.Fatalf("CreateBook failed: %v", err)
	}

	book1CoverDir := filepath.Join(f.libDir, "Stanislaw Lem", "Solaris")
	os.MkdirAll(book1CoverDir, 0755)
	jpegData := []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46}
	os.WriteFile(filepath.Join(book1CoverDir, "cover.jpg"), jpegData, 0644)

	// 1a. Unauthenticated request should fail with 401
	unauthReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/book-cov-1/cover", nil)
	unauthRec := httptest.NewRecorder()
	f.handler.ServeHTTP(unauthRec, unauthReq)
	if unauthRec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 for unauthenticated cover, got %d", unauthRec.Code)
	}

	// 1b. Authenticated with shelfd_token cookie
	req1 := httptest.NewRequest(http.MethodGet, "/api/v1/books/book-cov-1/cover", nil)
	req1.AddCookie(&http.Cookie{Name: "shelfd_token", Value: token})
	rec1 := httptest.NewRecorder()
	f.handler.ServeHTTP(rec1, req1)

	if rec1.Code != http.StatusOK {
		t.Fatalf("expected 200 for library cover, got %d: %s", rec1.Code, rec1.Body.String())
	}
	if ct := rec1.Header().Get("Content-Type"); ct != "image/jpeg" {
		t.Errorf("expected Content-Type image/jpeg, got %s", ct)
	}
	if !bytes.Equal(rec1.Body.Bytes(), jpegData) {
		t.Errorf("served cover bytes mismatch")
	}

	// 2. Book with PNG cover in libraryDir, authenticated via ?token= query parameter
	book2 := &repository.Book{
		ID:        "book-cov-2",
		Title:     "Story of Your Life",
		FilePath:  "Ted Chiang/Story of Your Life/Story of Your Life.epub",
		CoverPath: strPtr("Ted Chiang/Story of Your Life/cover.png"),
	}
	if err := f.repo.CreateBook(ctx, book2); err != nil {
		t.Fatalf("CreateBook failed: %v", err)
	}

	book2CoverDir := filepath.Join(f.libDir, "Ted Chiang", "Story of Your Life")
	os.MkdirAll(book2CoverDir, 0755)
	pngData := []byte{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A}
	os.WriteFile(filepath.Join(book2CoverDir, "cover.png"), pngData, 0644)

	req2 := httptest.NewRequest(http.MethodGet, "/api/v1/books/book-cov-2/cover?token="+token, nil)
	rec2 := httptest.NewRecorder()
	f.handler.ServeHTTP(rec2, req2)

	if rec2.Code != http.StatusOK {
		t.Fatalf("expected 200 for library PNG cover via query token, got %d: %s", rec2.Code, rec2.Body.String())
	}
	if ct := rec2.Header().Get("Content-Type"); ct != "image/png" {
		t.Errorf("expected Content-Type image/png, got %s", ct)
	}

	// 3. Book with fallback cover in dataDir, authenticated via Authorization header
	book3 := &repository.Book{
		ID:        "book-cov-3",
		Title:     "Fallback Book",
		FilePath:  "Author/Fallback/Fallback.epub",
		CoverPath: strPtr("covers/book-cov-3.jpg"),
	}
	if err := f.repo.CreateBook(ctx, book3); err != nil {
		t.Fatalf("CreateBook failed: %v", err)
	}

	dataCoverDir := filepath.Join(f.dataDir, "covers")
	os.MkdirAll(dataCoverDir, 0755)
	os.WriteFile(filepath.Join(dataCoverDir, "book-cov-3.jpg"), jpegData, 0644)

	req3 := httptest.NewRequest(http.MethodGet, "/api/v1/books/book-cov-3/cover", nil)
	req3.Header.Set("Authorization", "Bearer "+token)
	rec3 := httptest.NewRecorder()
	f.handler.ServeHTTP(rec3, req3)

	if rec3.Code != http.StatusOK {
		t.Fatalf("expected 200 for data fallback cover, got %d", rec3.Code)
	}

	// 4. Non-existent cover (authenticated)
	req4 := httptest.NewRequest(http.MethodGet, "/api/v1/books/nonexistent/cover", nil)
	req4.AddCookie(&http.Cookie{Name: "shelfd_token", Value: token})
	rec4 := httptest.NewRecorder()
	f.handler.ServeHTTP(rec4, req4)

	if rec4.Code != http.StatusNotFound {
		t.Fatalf("expected 404 for missing cover, got %d", rec4.Code)
	}
}

func TestAPI_DownloadBook(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	ctx := context.Background()
	token := f.loginAndGetToken(t)

	// 1. Create a book in libraryDir
	epubData := []byte("PK\x03\x04mock-epub-content-for-testing")
	book1Dir := filepath.Join(f.libDir, "Stanislaw Lem", "Solaris")
	if err := os.MkdirAll(book1Dir, 0755); err != nil {
		t.Fatalf("failed to create book directory: %v", err)
	}
	epubPath := filepath.Join(book1Dir, "Solaris.epub")
	if err := os.WriteFile(epubPath, epubData, 0644); err != nil {
		t.Fatalf("failed to write epub file: %v", err)
	}

	book1 := &repository.Book{
		ID:       "book-dl-1",
		Title:    "Solaris: The Novel?",
		FilePath: "Stanislaw Lem/Solaris/Solaris.epub",
	}
	if err := f.repo.CreateBook(ctx, book1); err != nil {
		t.Fatalf("CreateBook failed: %v", err)
	}

	// 1a. Unauthenticated request fails with 401
	unauthReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/book-dl-1/download", nil)
	unauthRec := httptest.NewRecorder()
	f.handler.ServeHTTP(unauthRec, unauthReq)
	if unauthRec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 for unauthenticated download, got %d", unauthRec.Code)
	}

	// 1b. Authenticated request with Bearer token header
	req1 := httptest.NewRequest(http.MethodGet, "/api/v1/books/book-dl-1/download", nil)
	req1.Header.Set("Authorization", "Bearer "+token)
	rec1 := httptest.NewRecorder()
	f.handler.ServeHTTP(rec1, req1)

	if rec1.Code != http.StatusOK {
		t.Fatalf("expected 200 for download, got %d: %s", rec1.Code, rec1.Body.String())
	}
	if ct := rec1.Header().Get("Content-Type"); ct != "application/epub+zip" {
		t.Errorf("expected Content-Type application/epub+zip, got %q", ct)
	}
	if cd := rec1.Header().Get("Content-Disposition"); cd != `attachment; filename="Solaris_ The Novel.epub"` {
		t.Errorf("expected sanitized Content-Disposition attachment header, got %q", cd)
	}
	if !bytes.Equal(rec1.Body.Bytes(), epubData) {
		t.Errorf("expected served epub bytes to match disk content, got %s", rec1.Body.String())
	}

	// 2. Authenticated request via ?token= query param
	req2 := httptest.NewRequest(http.MethodGet, "/api/v1/books/book-dl-1/download?token="+token, nil)
	rec2 := httptest.NewRecorder()
	f.handler.ServeHTTP(rec2, req2)
	if rec2.Code != http.StatusOK {
		t.Fatalf("expected 200 for query token download, got %d: %s", rec2.Code, rec2.Body.String())
	}

	// 3. Non-existent book ID returns 404
	req3 := httptest.NewRequest(http.MethodGet, "/api/v1/books/nonexistent-id/download", nil)
	req3.Header.Set("Authorization", "Bearer "+token)
	rec3 := httptest.NewRecorder()
	f.handler.ServeHTTP(rec3, req3)
	if rec3.Code != http.StatusNotFound {
		t.Fatalf("expected 404 for nonexistent book download, got %d", rec3.Code)
	}

	// 4. Book exists in DB but file missing from disk returns 404
	bookMissing := &repository.Book{
		ID:       "book-dl-missing",
		Title:    "Missing Book",
		FilePath: "nonexistent/path/missing.epub",
	}
	if err := f.repo.CreateBook(ctx, bookMissing); err != nil {
		t.Fatalf("CreateBook failed: %v", err)
	}
	req4 := httptest.NewRequest(http.MethodGet, "/api/v1/books/book-dl-missing/download", nil)
	req4.Header.Set("Authorization", "Bearer "+token)
	rec4 := httptest.NewRecorder()
	f.handler.ServeHTTP(rec4, req4)
	if rec4.Code != http.StatusNotFound {
		t.Fatalf("expected 404 for missing disk file download, got %d", rec4.Code)
	}
}

func TestAPI_UploadBook(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	token := f.loginAndGetToken(t)

	// Create valid in-memory EPUB
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	m, _ := zw.Create("mimetype")
	m.Write([]byte("application/epub+zip"))
	w, _ := zw.Create("META-INF/container.xml")
	w.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))

	opf, _ := zw.Create("OEBPS/content.opf")
	opf.Write([]byte(`<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="pub-id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Solaris</dc:title>
    <dc:creator>Stanislaw Lem</dc:creator>
  </metadata>
  <manifest>
    <item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="c1"/>
  </spine>
</package>`))

	ch1, _ := zw.Create("OEBPS/ch1.xhtml")
	ch1.Write([]byte(`<!DOCTYPE html><html><head><title>The Arrival</title></head><body><p>At 19:00 hours, Kelvin entered the capsule.</p></body></html>`))
	zw.Close()

	// 1. Multipart POST valid EPUB
	body := &bytes.Buffer{}
	mpw := multipart.NewWriter(body)
	part, _ := mpw.CreateFormFile("file", "solaris.epub")
	part.Write(buf.Bytes())
	mpw.Close()

	req := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload", body)
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", mpw.FormDataContentType())
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusAccepted {
		t.Fatalf("expected 202 Accepted on upload, got %d: %s", rec.Code, rec.Body.String())
	}

	var uploadResp struct {
		JobID     string `json:"job_id"`
		Status    string `json:"status"`
		Filename  string `json:"filename"`
		Message   string `json:"message"`
		CreatedAt string `json:"created_at"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &uploadResp); err != nil {
		t.Fatalf("failed to parse upload response: %v", err)
	}
	if uploadResp.JobID == "" || uploadResp.Status != "queued" || uploadResp.Filename != "solaris.epub" {
		t.Fatalf("unexpected upload response: %+v", uploadResp)
	}

	// 2. Query job status via GET /api/v1/books/upload/jobs/{id} before worker runs
	jobReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/upload/jobs/"+uploadResp.JobID, nil)
	jobReq.Header.Set("Authorization", "Bearer "+token)
	jobRec := httptest.NewRecorder()
	f.handler.ServeHTTP(jobRec, jobReq)
	if jobRec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on get job, got %d: %s", jobRec.Code, jobRec.Body.String())
	}
	var jobBefore repository.UploadJob
	json.Unmarshal(jobRec.Body.Bytes(), &jobBefore)
	if jobBefore.Status != "queued" {
		t.Fatalf("expected job status queued, got %s", jobBefore.Status)
	}

	// 3. Process the queue with worker
	processed, err := f.uploadWorker.ProcessNext(context.Background())
	if err != nil || !processed {
		t.Fatalf("failed to process upload job: %v", err)
	}

	// 4. Query job status after processing
	jobReq2 := httptest.NewRequest(http.MethodGet, "/api/v1/books/upload/jobs/"+uploadResp.JobID, nil)
	jobReq2.Header.Set("Authorization", "Bearer "+token)
	jobRec2 := httptest.NewRecorder()
	f.handler.ServeHTTP(jobRec2, jobReq2)
	if jobRec2.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on get job after processing, got %d: %s", jobRec2.Code, jobRec2.Body.String())
	}
	var jobAfter repository.UploadJob
	json.Unmarshal(jobRec2.Body.Bytes(), &jobAfter)
	if jobAfter.Status != "completed" || jobAfter.BookID == nil {
		t.Fatalf("expected completed status with book_id, got %+v", jobAfter)
	}

	// 5. Verify book is cataloged in database and visible in ListBooks
	fetched, err := f.repo.GetBookByID(context.Background(), *jobAfter.BookID)
	if err != nil || fetched.Title != "Solaris" {
		t.Fatalf("book not found in database: %v", err)
	}

	// 6. Test GET /api/v1/books/upload/jobs listing
	listReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/upload/jobs", nil)
	listReq.Header.Set("Authorization", "Bearer "+token)
	listRec := httptest.NewRecorder()
	f.handler.ServeHTTP(listRec, listReq)
	if listRec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on list upload jobs, got %d: %s", listRec.Code, listRec.Body.String())
	}
	var listResp struct {
		Jobs  []*repository.UploadJob `json:"jobs"`
		Total int                     `json:"total"`
	}
	json.Unmarshal(listRec.Body.Bytes(), &listResp)
	if listResp.Total < 1 || len(listResp.Jobs) < 1 {
		t.Fatalf("expected at least 1 job in list, got %d", listResp.Total)
	}

	// 7. Nonexistent job ID returns 404
	notfoundReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/upload/jobs/nonexistent-id", nil)
	notfoundReq.Header.Set("Authorization", "Bearer "+token)
	notfoundRec := httptest.NewRecorder()
	f.handler.ServeHTTP(notfoundRec, notfoundReq)
	if notfoundRec.Code != http.StatusNotFound {
		t.Errorf("expected 404 for nonexistent job, got %d", notfoundRec.Code)
	}

	// 8. Reject non-epub file
	badBody := &bytes.Buffer{}
	badMpw := multipart.NewWriter(badBody)
	badPart, _ := badMpw.CreateFormFile("file", "malicious.exe")
	badPart.Write([]byte("not an epub"))
	badMpw.Close()

	badReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload", badBody)
	badReq.Header.Set("Authorization", "Bearer "+token)
	badReq.Header.Set("Content-Type", badMpw.FormDataContentType())
	badRec := httptest.NewRecorder()
	f.handler.ServeHTTP(badRec, badReq)

	if badRec.Code != http.StatusBadRequest {
		t.Errorf("expected 400 Bad Request for non-epub upload, got %d", badRec.Code)
	}

	// 9. Reject corrupted epub (fails zip reader)
	corruptBody := &bytes.Buffer{}
	corruptMpw := multipart.NewWriter(corruptBody)
	corruptPart, _ := corruptMpw.CreateFormFile("file", "corrupt.epub")
	corruptPart.Write([]byte("definitely not a valid zip file archive"))
	corruptMpw.Close()

	corruptReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload", corruptBody)
	corruptReq.Header.Set("Authorization", "Bearer "+token)
	corruptReq.Header.Set("Content-Type", corruptMpw.FormDataContentType())
	corruptRec := httptest.NewRecorder()
	f.handler.ServeHTTP(corruptRec, corruptReq)

	if corruptRec.Code != http.StatusBadRequest {
		t.Errorf("expected 400 Bad Request for corrupt zip, got %d", corruptRec.Code)
	}
}

func TestAPI_StagedUploadAndCommit(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	token := f.loginAndGetToken(t)

	// Create valid in-memory EPUB with cover
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	m, _ := zw.Create("mimetype")
	m.Write([]byte("application/epub+zip"))
	w, _ := zw.Create("META-INF/container.xml")
	w.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))

	opf, _ := zw.Create("OEBPS/content.opf")
	opf.Write([]byte(`<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="pub-id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Original Untitled</dc:title>
    <meta name="cover" content="cover-img"/>
  </metadata>
  <manifest>
    <item id="cover-img" href="cover.jpg" media-type="image/jpeg"/>
    <item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine><itemref idref="c1"/></spine>
</package>`))

	cov, _ := zw.Create("OEBPS/cover.jpg")
	coverData := []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46}
	cov.Write(coverData)

	ch1, _ := zw.Create("OEBPS/ch1.xhtml")
	ch1.Write([]byte(`<!DOCTYPE html><html><head><title>Chapter 1</title></head><body><p>The island of Gont, a single mountain...</p></body></html>`))
	zw.Close()

	// 1. Stage upload via POST /api/v1/books/upload/stage
	body := &bytes.Buffer{}
	mpw := multipart.NewWriter(body)
	part, _ := mpw.CreateFormFile("file", "earthsea.epub")
	part.Write(buf.Bytes())
	mpw.Close()

	req := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", body)
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", mpw.FormDataContentType())
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on stage upload, got %d: %s", rec.Code, rec.Body.String())
	}

	var stageResp struct {
		JobID    string `json:"job_id"`
		Status   string `json:"status"`
		Filename string `json:"filename"`
		HasCover bool   `json:"has_cover"`
		Metadata struct {
			Title   string   `json:"title"`
			Authors []string `json:"authors"`
		} `json:"metadata"`
		Warnings []string `json:"warnings"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &stageResp); err != nil {
		t.Fatalf("failed to unmarshal stage response: %v", err)
	}

	if stageResp.JobID == "" || stageResp.Status != "staged" {
		t.Fatalf("expected staged job status, got %+v", stageResp)
	}
	if !stageResp.HasCover {
		t.Errorf("expected has_cover to be true")
	}
	if len(stageResp.Warnings) == 0 {
		t.Errorf("expected warnings for missing author")
	}

	// 2. Unauthenticated cover preview should fail with 401
	unauthCoverReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/upload/jobs/"+stageResp.JobID+"/cover", nil)
	unauthCoverRec := httptest.NewRecorder()
	f.handler.ServeHTTP(unauthCoverRec, unauthCoverReq)
	if unauthCoverRec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 on unauthenticated cover preview, got %d", unauthCoverRec.Code)
	}

	// 2b. Authenticated cover preview via shelfd_token cookie
	coverReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/upload/jobs/"+stageResp.JobID+"/cover", nil)
	coverReq.AddCookie(&http.Cookie{Name: "shelfd_token", Value: token})
	coverRec := httptest.NewRecorder()
	f.handler.ServeHTTP(coverRec, coverReq)

	if coverRec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on cover preview, got %d: %s", coverRec.Code, coverRec.Body.String())
	}
	if coverRec.Body.Len() != len(coverData) {
		t.Errorf("expected cover length %d, got %d", len(coverData), coverRec.Body.Len())
	}

	// 2c. Upload replacement cover image via POST /api/v1/books/upload/jobs/{id}/cover
	replCoverData := []byte("\x89PNG\r\n\x1a\nreplacement-png-cover-bytes-for-staged-upload")
	replBody := new(bytes.Buffer)
	replMpw := multipart.NewWriter(replBody)
	replPart, _ := replMpw.CreateFormFile("cover", "replacement.png")
	replPart.Write(replCoverData)
	replMpw.Close()

	uploadCoverReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/jobs/"+stageResp.JobID+"/cover", replBody)
	uploadCoverReq.Header.Set("Authorization", "Bearer "+token)
	uploadCoverReq.Header.Set("Content-Type", replMpw.FormDataContentType())
	uploadCoverRec := httptest.NewRecorder()
	f.handler.ServeHTTP(uploadCoverRec, uploadCoverReq)

	if uploadCoverRec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on cover upload, got %d: %s", uploadCoverRec.Code, uploadCoverRec.Body.String())
	}

	// 2d. Verify updated cover preview returns replacement cover
	coverReq2 := httptest.NewRequest(http.MethodGet, "/api/v1/books/upload/jobs/"+stageResp.JobID+"/cover", nil)
	coverReq2.AddCookie(&http.Cookie{Name: "shelfd_token", Value: token})
	coverRec2 := httptest.NewRecorder()
	f.handler.ServeHTTP(coverRec2, coverReq2)
	if coverRec2.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on updated cover preview, got %d", coverRec2.Code)
	}
	if !bytes.Equal(coverRec2.Body.Bytes(), replCoverData) {
		t.Errorf("expected replacement cover bytes, got %q", coverRec2.Body.Bytes())
	}

	// 2b. Test GET /api/v1/books/upload/jobs?status=staged
	listStagedReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/upload/jobs?status=staged", nil)
	listStagedReq.Header.Set("Authorization", "Bearer "+token)
	listStagedRec := httptest.NewRecorder()
	f.handler.ServeHTTP(listStagedRec, listStagedReq)
	if listStagedRec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on list staged jobs, got %d", listStagedRec.Code)
	}
	var stagedListResp struct {
		Jobs  []*repository.UploadJob `json:"jobs"`
		Total int                     `json:"total"`
	}
	if err := json.Unmarshal(listStagedRec.Body.Bytes(), &stagedListResp); err != nil {
		t.Fatalf("failed to unmarshal staged jobs list: %v", err)
	}
	if stagedListResp.Total < 1 || len(stagedListResp.Jobs) < 1 {
		t.Fatalf("expected at least 1 staged job, got %d", stagedListResp.Total)
	}

	// 2c. Test GET /api/v1/queue/status includes staged_uploads
	qReq := httptest.NewRequest(http.MethodGet, "/api/v1/queue/status", nil)
	qReq.Header.Set("Authorization", "Bearer "+token)
	qRec := httptest.NewRecorder()
	f.handler.ServeHTTP(qRec, qReq)
	if qRec.Code != http.StatusOK {
		t.Fatalf("expected 200 on queue status, got %d", qRec.Code)
	}
	var qStat repository.QueueStatus
	if err := json.Unmarshal(qRec.Body.Bytes(), &qStat); err != nil {
		t.Fatalf("failed to unmarshal queue status: %v", err)
	}
	if qStat.StagedUploads < 1 {
		t.Fatalf("expected staged_uploads >= 1, got %d", qStat.StagedUploads)
	}

	// 3. Commit upload with user-edited metadata via POST /api/v1/books/upload/jobs/{id}/commit
	series := "Earthsea Cycle"
	seq := 1.0
	commitBody, _ := json.Marshal(map[string]any{
		"title":           "A Wizard of Earthsea",
		"author":          "Ursula K. Le Guin",
		"series":          series,
		"sequence_number": seq,
		"genres":          []string{"Fantasy", "Speculative Fiction"},
		"description":     "Ged was the greatest sorcerer in all Earthsea...",
		"publisher":       "Parnassus Press",
		"language":        "en",
	})

	commitReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/jobs/"+stageResp.JobID+"/commit", bytes.NewReader(commitBody))
	commitReq.Header.Set("Authorization", "Bearer "+token)
	commitReq.Header.Set("Content-Type", "application/json")
	commitRec := httptest.NewRecorder()
	f.handler.ServeHTTP(commitRec, commitReq)

	if commitRec.Code != http.StatusCreated {
		t.Fatalf("expected 201 Created on commit, got %d: %s", commitRec.Code, commitRec.Body.String())
	}

	var createdBook repository.Book
	if err := json.Unmarshal(commitRec.Body.Bytes(), &createdBook); err != nil {
		t.Fatalf("failed to unmarshal created book: %v", err)
	}

	if createdBook.Title != "A Wizard of Earthsea" {
		t.Errorf("expected Title 'A Wizard of Earthsea', got %q", createdBook.Title)
	}
	expectedRel := filepath.Join(scanner.SanitizeAuthorSegment("Ursula K. Le Guin"), scanner.SanitizePathSegment("A Wizard of Earthsea"), scanner.SanitizePathSegment("A Wizard of Earthsea")+".epub")
	if createdBook.FilePath != expectedRel {
		t.Errorf("expected FilePath %s, got %s", expectedRel, createdBook.FilePath)
	}

	// 4. Verify file was saved to /library/<Author>/<Title>/<Title>.epub
	finalDiskPath := filepath.Join(f.libDir, expectedRel)
	if _, err := os.Stat(finalDiskPath); err != nil {
		t.Fatalf("final epub not found on disk at %s: %v", finalDiskPath, err)
	}

	// 5. Verify the EPUB package OPF inside the final file was updated with the edited metadata!
	reader, err := epub.Open(finalDiskPath)
	if err != nil {
		t.Fatalf("failed to open committed EPUB: %v", err)
	}
	defer reader.Close()

	parsed, err := reader.ParseBook()
	if err != nil {
		t.Fatalf("failed to parse committed EPUB: %v", err)
	}
	if parsed.Title != "A Wizard of Earthsea" {
		t.Errorf("expected updated title inside EPUB, got %q", parsed.Title)
	}
	if len(parsed.Authors) == 0 || parsed.Authors[0].Name != "Ursula K. Le Guin" {
		t.Errorf("expected updated author inside EPUB, got %+v", parsed.Authors)
	}
	if parsed.Series == nil || parsed.Series.Name != "Earthsea Cycle" {
		t.Errorf("expected updated series inside EPUB, got %+v", parsed.Series)
	}

	// 5b. Verify committed book has cover.png in library book folder
	libCoverPath := filepath.Join(filepath.Dir(finalDiskPath), "cover.png")
	if data, err := os.ReadFile(libCoverPath); err != nil {
		t.Fatalf("expected cover.png in library book folder, not found: %v", err)
	} else if !bytes.Equal(data, replCoverData) {
		t.Errorf("expected library cover.png to match replacement cover bytes")
	}

	// 6. Verify staged file was removed from dataDir/uploads
	stagedDiskPath := filepath.Join(f.dataDir, "uploads", stageResp.JobID+".epub")
	if _, err := os.Stat(stagedDiskPath); !os.IsNotExist(err) {
		t.Errorf("expected staged file to be cleaned up after commit, but still exists: %s", stagedDiskPath)
	}
}

func createSyntheticMP3(title, author, narrator string, durationMs uint32, coverBytes []byte) []byte {
	var id3Buf bytes.Buffer

	writeID3FrameHelper(&id3Buf, "TIT2", "\x03"+title)
	writeID3FrameHelper(&id3Buf, "TPE1", "\x03"+author)
	if narrator != "" {
		writeID3FrameHelper(&id3Buf, "TPE2", "\x03"+narrator)
	}
	if durationMs > 0 {
		writeID3FrameHelper(&id3Buf, "TLEN", fmt.Sprintf("\x00%d", durationMs))
	}

	if len(coverBytes) > 0 {
		var apicBuf bytes.Buffer
		apicBuf.WriteByte(0)
		apicBuf.WriteString("image/jpeg\x00")
		apicBuf.WriteByte(3)
		apicBuf.WriteString("Cover\x00")
		apicBuf.Write(coverBytes)
		writeID3FrameHelper(&id3Buf, "APIC", string(apicBuf.Bytes()))
	}

	var buf bytes.Buffer
	buf.WriteString("ID3\x03\x00\x00")
	tagSize := id3Buf.Len()
	buf.Write([]byte{
		byte((tagSize >> 21) & 0x7F),
		byte((tagSize >> 14) & 0x7F),
		byte((tagSize >> 7) & 0x7F),
		byte(tagSize & 0x7F),
	})
	buf.Write(id3Buf.Bytes())
	buf.Write(make([]byte, 1024))
	return buf.Bytes()
}

func writeID3FrameHelper(w *bytes.Buffer, frameID string, payload string) {
	w.WriteString(frameID)
	binary.Write(w, binary.BigEndian, uint32(len(payload)))
	w.Write([]byte{0, 0})
	w.WriteString(payload)
}

func TestAPI_StagedUploadAudiobookAndCommit(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	token := f.loginAndGetToken(t)

	coverData := []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x01, 0x02}
	audioBytes := createSyntheticMP3("Project Hail Mary", "Andy Weir", "Ray Porter", 180000, coverData)

	// 1. Stage upload via POST /api/v1/books/upload/stage
	body := &bytes.Buffer{}
	mpw := multipart.NewWriter(body)
	part, _ := mpw.CreateFormFile("file", "project_hail_mary.mp3")
	part.Write(audioBytes)
	mpw.Close()

	req := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", body)
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", mpw.FormDataContentType())
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on stage upload, got %d: %s", rec.Code, rec.Body.String())
	}

	var stageResp struct {
		JobID    string `json:"job_id"`
		Status   string `json:"status"`
		Filename string `json:"filename"`
		HasCover bool   `json:"has_cover"`
		Metadata struct {
			Title           string   `json:"title"`
			Authors         []string `json:"authors"`
			Narrator        string   `json:"narrator"`
			BookType        string   `json:"book_type"`
			DurationSeconds *float64 `json:"duration_seconds"`
		} `json:"metadata"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &stageResp); err != nil {
		t.Fatalf("failed to unmarshal stage response: %v", err)
	}

	if stageResp.JobID == "" || stageResp.Status != "staged" {
		t.Fatalf("expected staged job status, got %+v", stageResp)
	}
	if !stageResp.HasCover {
		t.Errorf("expected has_cover to be true for embedded cover")
	}
	if stageResp.Metadata.BookType != "audiobook" {
		t.Errorf("expected book_type audiobook, got %q", stageResp.Metadata.BookType)
	}
	if stageResp.Metadata.Title != "Project Hail Mary" {
		t.Errorf("expected title Project Hail Mary, got %q", stageResp.Metadata.Title)
	}
	if len(stageResp.Metadata.Authors) == 0 || stageResp.Metadata.Authors[0] != "Andy Weir" {
		t.Errorf("expected author Andy Weir, got %+v", stageResp.Metadata.Authors)
	}
	if stageResp.Metadata.Narrator != "Ray Porter" {
		t.Errorf("expected narrator Ray Porter, got %q", stageResp.Metadata.Narrator)
	}
	if stageResp.Metadata.DurationSeconds == nil || *stageResp.Metadata.DurationSeconds != 180 {
		t.Errorf("expected duration 180s, got %+v", stageResp.Metadata.DurationSeconds)
	}

	// 2. Authenticated cover preview via shelfd_token cookie
	coverReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/upload/jobs/"+stageResp.JobID+"/cover", nil)
	coverReq.AddCookie(&http.Cookie{Name: "shelfd_token", Value: token})
	coverRec := httptest.NewRecorder()
	f.handler.ServeHTTP(coverRec, coverReq)

	if coverRec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on cover preview, got %d: %s", coverRec.Code, coverRec.Body.String())
	}
	if coverRec.Body.Len() != len(coverData) {
		t.Errorf("expected cover length %d, got %d", len(coverData), coverRec.Body.Len())
	}

	// 3. Commit upload with user-edited metadata via POST /api/v1/books/upload/jobs/{id}/commit
	commitBody, _ := json.Marshal(map[string]any{
		"title":    "Project Hail Mary (Unabridged)",
		"author":   "Andy Weir",
		"narrator": "Ray Porter",
		"genres":   []string{"Science Fiction"},
	})

	commitReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/jobs/"+stageResp.JobID+"/commit", bytes.NewReader(commitBody))
	commitReq.Header.Set("Authorization", "Bearer "+token)
	commitReq.Header.Set("Content-Type", "application/json")
	commitRec := httptest.NewRecorder()
	f.handler.ServeHTTP(commitRec, commitReq)

	if commitRec.Code != http.StatusCreated {
		t.Fatalf("expected 201 Created on commit, got %d: %s", commitRec.Code, commitRec.Body.String())
	}

	var createdBook repository.Book
	if err := json.Unmarshal(commitRec.Body.Bytes(), &createdBook); err != nil {
		t.Fatalf("failed to unmarshal created book: %v", err)
	}

	if createdBook.BookType != "audiobook" {
		t.Errorf("expected BookType audiobook, got %q", createdBook.BookType)
	}
	if createdBook.Title != "Project Hail Mary (Unabridged)" {
		t.Errorf("expected Title 'Project Hail Mary (Unabridged)', got %q", createdBook.Title)
	}
	sanitizedTitle := scanner.SanitizePathSegment("Project Hail Mary (Unabridged)")
	expectedRel := filepath.Join(scanner.SanitizeAuthorSegment("Andy Weir"), sanitizedTitle, sanitizedTitle+".mp3")
	if createdBook.FilePath != expectedRel {
		t.Errorf("expected FilePath %s, got %s", expectedRel, createdBook.FilePath)
	}

	// 4. Verify file was saved to /library/<Author>/<Title>/<Title>.mp3 and is unmutated
	finalDiskPath := filepath.Join(f.libDir, expectedRel)
	savedBytes, err := os.ReadFile(finalDiskPath)
	if err != nil {
		t.Fatalf("final audio not found on disk at %s: %v", finalDiskPath, err)
	}
	if !bytes.Equal(savedBytes, audioBytes) {
		t.Errorf("audiobook file was modified during commit")
	}

	// 5. Verify cover was created in library folder
	libCoverPath := filepath.Join(filepath.Dir(finalDiskPath), "cover.jpg")
	if data, err := os.ReadFile(libCoverPath); err != nil {
		t.Fatalf("expected cover.jpg in library folder, not found: %v", err)
	} else if !bytes.Equal(data, coverData) {
		t.Errorf("expected library cover.jpg to match embedded cover bytes")
	}

	// 6. Verify staged file was removed from dataDir/uploads
	stagedDiskPath := filepath.Join(f.dataDir, "uploads", stageResp.JobID+".mp3")
	if _, err := os.Stat(stagedDiskPath); !os.IsNotExist(err) {
		t.Errorf("expected staged audio file to be cleaned up after commit, but still exists: %s", stagedDiskPath)
	}
}

func TestAPI_StageUploadWithAttachedCover(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	token := f.loginAndGetToken(t)

	// Create audio file with NO embedded cover
	audioBytes := createSyntheticMP3("The Martian", "Andy Weir", "R.C. Bray", 240000, nil)
	externalCoverData := []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x99, 0x88}

	// Stage upload via POST /api/v1/books/upload/stage with attached cover
	body := &bytes.Buffer{}
	mpw := multipart.NewWriter(body)
	part, _ := mpw.CreateFormFile("file", "the_martian.m4b")
	part.Write(audioBytes)
	coverPart, _ := mpw.CreateFormFile("cover", "cover.jpg")
	coverPart.Write(externalCoverData)
	mpw.Close()

	req := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", body)
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", mpw.FormDataContentType())
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on stage upload with cover, got %d: %s", rec.Code, rec.Body.String())
	}

	var stageResp struct {
		JobID    string `json:"job_id"`
		Status   string `json:"status"`
		HasCover bool   `json:"has_cover"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &stageResp); err != nil {
		t.Fatalf("failed to unmarshal stage response: %v", err)
	}

	if !stageResp.HasCover {
		t.Errorf("expected has_cover to be true for attached cover")
	}

	// Verify cover preview returns the attached cover data
	coverReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/upload/jobs/"+stageResp.JobID+"/cover", nil)
	coverReq.AddCookie(&http.Cookie{Name: "shelfd_token", Value: token})
	coverRec := httptest.NewRecorder()
	f.handler.ServeHTTP(coverRec, coverReq)

	if coverRec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on cover preview, got %d: %s", coverRec.Code, coverRec.Body.String())
	}
	if !bytes.Equal(coverRec.Body.Bytes(), externalCoverData) {
		t.Errorf("expected attached cover bytes, got %q", coverRec.Body.Bytes())
	}

	// Commit upload
	commitBody, _ := json.Marshal(map[string]any{
		"title":    "The Martian",
		"author":   "Andy Weir",
		"narrator": "R.C. Bray",
	})
	commitReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/jobs/"+stageResp.JobID+"/commit", bytes.NewReader(commitBody))
	commitReq.Header.Set("Authorization", "Bearer "+token)
	commitReq.Header.Set("Content-Type", "application/json")
	commitRec := httptest.NewRecorder()
	f.handler.ServeHTTP(commitRec, commitReq)

	if commitRec.Code != http.StatusCreated {
		t.Fatalf("expected 201 Created on commit, got %d: %s", commitRec.Code, commitRec.Body.String())
	}

	// Verify cover was written to library folder
	libCoverPath := filepath.Join(f.libDir, "Andy Weir", "The Martian", "cover.jpg")
	if data, err := os.ReadFile(libCoverPath); err != nil {
		t.Fatalf("expected cover.jpg in library folder, not found: %v", err)
	} else if !bytes.Equal(data, externalCoverData) {
		t.Errorf("expected library cover.jpg to match attached cover bytes")
	}
}

func TestAPI_StagedUpload_DuplicateDetection(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	token := f.loginAndGetToken(t)

	// 1. Create and stage first EPUB
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	m, _ := zw.Create("mimetype")
	m.Write([]byte("application/epub+zip"))
	w, _ := zw.Create("META-INF/container.xml")
	w.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))
	opf, _ := zw.Create("content.opf")
	opf.Write([]byte(`<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Dune</dc:title>
    <dc:creator>Frank Herbert</dc:creator>
  </metadata>
  <manifest><item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/></manifest>
  <spine><itemref idref="c1"/></spine>
</package>`))
	ch1, _ := zw.Create("c1.xhtml")
	ch1.Write([]byte(`<html><body><p>A beginning is the time for taking the most delicate care...</p></body></html>`))
	zw.Close()

	body := &bytes.Buffer{}
	mpw := multipart.NewWriter(body)
	part, _ := mpw.CreateFormFile("file", "dune.epub")
	part.Write(buf.Bytes())
	mpw.Close()

	req := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", body)
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", mpw.FormDataContentType())
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on first stage, got %d: %s", rec.Code, rec.Body.String())
	}

	var stage1 struct {
		JobID       string   `json:"job_id"`
		IsDuplicate bool     `json:"is_duplicate"`
		Warnings    []string `json:"warnings"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &stage1); err != nil {
		t.Fatalf("failed to unmarshal stage1 response: %v", err)
	}
	if stage1.IsDuplicate {
		t.Errorf("expected first upload not to be marked as duplicate")
	}

	// Commit first upload into library
	commitPayload := map[string]any{
		"title":   "Dune",
		"author":  "Frank Herbert",
		"authors": []string{"Frank Herbert"},
	}
	commitBody, _ := json.Marshal(commitPayload)
	commitReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/jobs/"+stage1.JobID+"/commit", bytes.NewReader(commitBody))
	commitReq.Header.Set("Authorization", "Bearer "+token)
	commitReq.Header.Set("Content-Type", "application/json")
	commitRec := httptest.NewRecorder()
	f.handler.ServeHTTP(commitRec, commitReq)

	if commitRec.Code != http.StatusCreated && commitRec.Code != http.StatusOK {
		t.Fatalf("expected 201 Created on commit, got %d: %s", commitRec.Code, commitRec.Body.String())
	}

	// 2. Now stage the same EPUB again
	body2 := &bytes.Buffer{}
	mpw2 := multipart.NewWriter(body2)
	part2, _ := mpw2.CreateFormFile("file", "dune-duplicate.epub")
	part2.Write(buf.Bytes())
	mpw2.Close()

	req2 := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", body2)
	req2.Header.Set("Authorization", "Bearer "+token)
	req2.Header.Set("Content-Type", mpw2.FormDataContentType())
	rec2 := httptest.NewRecorder()
	f.handler.ServeHTTP(rec2, req2)

	if rec2.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on duplicate stage, got %d: %s", rec2.Code, rec2.Body.String())
	}

	var stage2 struct {
		JobID       string   `json:"job_id"`
		IsDuplicate bool     `json:"is_duplicate"`
		Warnings    []string `json:"warnings"`
	}
	if err := json.Unmarshal(rec2.Body.Bytes(), &stage2); err != nil {
		t.Fatalf("failed to unmarshal stage2 response: %v", err)
	}

	if !stage2.IsDuplicate {
		t.Errorf("expected duplicate upload to be marked is_duplicate = true")
	}
	foundWarning := false
	for _, w := range stage2.Warnings {
		if w == "Book already exists in library" {
			foundWarning = true
			break
		}
	}
	if !foundWarning {
		t.Errorf("expected 'Book already exists in library' warning, got %+v", stage2.Warnings)
	}
}

func TestAPI_StagedUploadAndCancel(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	token := f.loginAndGetToken(t)

	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	m, _ := zw.Create("mimetype")
	m.Write([]byte("application/epub+zip"))
	w, _ := zw.Create("META-INF/container.xml")
	w.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))
	opf, _ := zw.Create("content.opf")
	opf.Write([]byte(`<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Discarded Book</dc:title></metadata><manifest><item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/></spine></package>`))
	zw.Close()

	// Stage upload using query param ?stage=true
	body := &bytes.Buffer{}
	mpw := multipart.NewWriter(body)
	part, _ := mpw.CreateFormFile("file", "discard.epub")
	part.Write(buf.Bytes())
	mpw.Close()

	req := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload?stage=true", body)
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", mpw.FormDataContentType())
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on stage upload, got %d: %s", rec.Code, rec.Body.String())
	}

	var stageResp struct {
		JobID string `json:"job_id"`
	}
	json.Unmarshal(rec.Body.Bytes(), &stageResp)

	stagedDiskPath := filepath.Join(f.dataDir, "uploads", stageResp.JobID+".epub")
	if _, err := os.Stat(stagedDiskPath); err != nil {
		t.Fatalf("staged file should exist on disk before cancel: %v", err)
	}

	// Delete/cancel upload via DELETE /api/v1/books/upload/jobs/{id}
	delReq := httptest.NewRequest(http.MethodDelete, "/api/v1/books/upload/jobs/"+stageResp.JobID, nil)
	delReq.Header.Set("Authorization", "Bearer "+token)
	delRec := httptest.NewRecorder()
	f.handler.ServeHTTP(delRec, delReq)

	if delRec.Code != http.StatusNoContent {
		t.Fatalf("expected 204 No Content on delete, got %d", delRec.Code)
	}

	// Verify disk file removed
	if _, err := os.Stat(stagedDiskPath); !os.IsNotExist(err) {
		t.Errorf("staged file should have been removed on cancel")
	}

	// Verify job no longer exists
	getReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/upload/jobs/"+stageResp.JobID, nil)
	getReq.Header.Set("Authorization", "Bearer "+token)
	getRec := httptest.NewRecorder()
	f.handler.ServeHTTP(getRec, getReq)

	if getRec.Code != http.StatusNotFound {
		t.Errorf("expected 404 for deleted job, got %d", getRec.Code)
	}
}

func TestAPI_EdgeCasesAndCORS(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	token := f.loginAndGetToken(t)

	// 1. CORS preflight OPTIONS request
	req := httptest.NewRequest(http.MethodOptions, "/api/v1/books", nil)
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusNoContent {
		t.Errorf("expected 204 for OPTIONS, got %d", rec.Code)
	}
	if rec.Header().Get("Access-Control-Allow-Origin") != "*" {
		t.Errorf("expected CORS header *, got %s", rec.Header().Get("Access-Control-Allow-Origin"))
	}

	// 2. Bad JSON in Login
	badJSONReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/login", strings.NewReader("{invalid"))
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, badJSONReq)
	if rec.Code != http.StatusBadRequest {
		t.Errorf("expected 400 for bad json in login, got %d", rec.Code)
	}

	// 3. Empty fields in Login
	emptyReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/login", strings.NewReader(`{"username":"","password":""}`))
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, emptyReq)
	if rec.Code != http.StatusBadRequest {
		t.Errorf("expected 400 for empty username, got %d", rec.Code)
	}

	// 4. Bad JSON in CreateToken
	badTokenReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/tokens", strings.NewReader("{invalid"))
	badTokenReq.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, badTokenReq)
	if rec.Code != http.StatusBadRequest {
		t.Errorf("expected 400 for bad json in create token, got %d", rec.Code)
	}

	// 5. Invalid chapter index in GetChapter
	badIdxReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/any-id/chapters/not-an-int", nil)
	badIdxReq.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, badIdxReq)
	if rec.Code != http.StatusBadRequest {
		t.Errorf("expected 400 for invalid chapter index, got %d", rec.Code)
	}

	// 6. Filter books by genre and series
	ctx := context.Background()
	g, _ := f.repo.UpsertGenre(ctx, "TestGenre")
	s, _ := f.repo.UpsertSeries(ctx, "TestSeries", nil)
	filterReq := httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/books?genre_id=%s&series_id=%s&limit=10&offset=0", g.ID, s.ID), nil)
	filterReq.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, filterReq)
	if rec.Code != http.StatusOK {
		t.Errorf("expected 200 for genre and series query, got %d", rec.Code)
	}

	// 6b. Pagination with per_page and page
	pageReq := httptest.NewRequest(http.MethodGet, "/api/v1/books?page=2&per_page=5", nil)
	pageReq.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, pageReq)
	if rec.Code != http.StatusOK {
		t.Errorf("expected 200 for per_page and page query, got %d", rec.Code)
	}
	var pageResp struct {
		Limit  int `json:"limit"`
		Offset int `json:"offset"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &pageResp); err != nil {
		t.Fatalf("failed to decode page response: %v", err)
	}
	if pageResp.Limit != 5 {
		t.Errorf("expected limit 5, got %d", pageResp.Limit)
	}
	if pageResp.Offset != 5 {
		t.Errorf("expected offset 5, got %d", pageResp.Offset)
	}

	// 7. Missing 'file' in multipart upload
	emptyFormBody := &bytes.Buffer{}
	mpw := multipart.NewWriter(emptyFormBody)
	mpw.Close()
	noFileReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload", emptyFormBody)
	noFileReq.Header.Set("Authorization", "Bearer "+token)
	noFileReq.Header.Set("Content-Type", mpw.FormDataContentType())
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, noFileReq)
	if rec.Code != http.StatusBadRequest {
		t.Errorf("expected 400 for missing file field, got %d", rec.Code)
	}
}

func TestQueueAPI(t *testing.T) {
	f := setupAPITest(t)
	token := f.loginAndGetToken(t)

	// 1. Unauthenticated request to /api/v1/queue/status
	unauthReq := httptest.NewRequest(http.MethodGet, "/api/v1/queue/status", nil)
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, unauthReq)
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("expected 401 unauthorized, got %d", rec.Code)
	}

	// 2. Authenticated request to /api/v1/queue/status
	req := httptest.NewRequest(http.MethodGet, "/api/v1/queue/status", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 ok, got %d: %s", rec.Code, rec.Body.String())
	}

	var status repository.QueueStatus
	if err := json.Unmarshal(rec.Body.Bytes(), &status); err != nil {
		t.Fatalf("failed to decode queue status: %v", err)
	}

	if status.TotalChapters != 0 {
		t.Errorf("expected 0 total chapters, got %d", status.TotalChapters)
	}

	// 3. Create a book and an unindexed chapter
	ctx := context.Background()
	book := &repository.Book{
		ID:       "queue-test-book",
		Title:    "Queue Test Book",
		FilePath: "/test/book.epub",
	}
	if err := f.repo.CreateBook(ctx, book); err != nil {
		t.Fatalf("failed to create book: %v", err)
	}
	title := "Chapter 1"
	ch := &repository.Chapter{
		ID:           "queue-test-ch1",
		BookID:       book.ID,
		ChapterIndex: 1,
		Title:        &title,
		ContentPlain: "Some content here",
	}
	if err := f.repo.CreateChapter(ctx, ch); err != nil {
		t.Fatalf("failed to create chapter: %v", err)
	}

	req = httptest.NewRequest(http.MethodGet, "/api/v1/queue/status", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 ok, got %d", rec.Code)
	}

	if err := json.Unmarshal(rec.Body.Bytes(), &status); err != nil {
		t.Fatalf("failed to decode queue status: %v", err)
	}

	if status.TotalChapters != 1 || status.PendingChapters != 1 {
		t.Errorf("expected 1 total and 1 pending chapter, got total=%d, pending=%d", status.TotalChapters, status.PendingChapters)
	}
	if !status.IsActive {
		t.Errorf("expected queue to be active with pending chapters")
	}
}

func TestBookmarksEndpoints(t *testing.T) {
	f := setupAPITest(t)
	token := f.loginAndGetToken(t)
	ctx := context.Background()

	book := &repository.Book{
		ID:       "bm-book-1",
		Title:    "Bookmark Book",
		FilePath: "/test/bm.epub",
	}
	if err := f.repo.CreateBook(ctx, book); err != nil {
		t.Fatalf("failed to create book: %v", err)
	}

	// 1. Create Bookmark
	createPayload := `{"title": "Chapter Two", "progress": 0.45}`
	req := httptest.NewRequest(http.MethodPost, "/api/v1/books/bm-book-1/bookmarks", strings.NewReader(createPayload))
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusCreated {
		t.Fatalf("expected 201 created, got %d: %s", rec.Code, rec.Body.String())
	}

	var bm repository.Bookmark
	if err := json.Unmarshal(rec.Body.Bytes(), &bm); err != nil {
		t.Fatalf("failed to decode bookmark: %v", err)
	}
	if bm.ID == "" || bm.BookID != "bm-book-1" || bm.Title != "Chapter Two" || bm.Progress != 0.45 {
		t.Fatalf("unexpected bookmark values: %+v", bm)
	}

	// 2. List Bookmarks
	req = httptest.NewRequest(http.MethodGet, "/api/v1/books/bm-book-1/bookmarks", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 ok, got %d: %s", rec.Code, rec.Body.String())
	}
	var bms []repository.Bookmark
	if err := json.Unmarshal(rec.Body.Bytes(), &bms); err != nil {
		t.Fatalf("failed to decode bookmarks: %v", err)
	}
	if len(bms) != 1 || bms[0].ID != bm.ID {
		t.Fatalf("expected 1 bookmark with id %s, got %d", bm.ID, len(bms))
	}

	// 3. GetBook includes bookmarks
	req = httptest.NewRequest(http.MethodGet, "/api/v1/books/bm-book-1", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 ok, got %d: %s", rec.Code, rec.Body.String())
	}
	var bookRes api.BookDetailResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &bookRes); err != nil {
		t.Fatalf("failed to decode book response: %v", err)
	}
	if len(bookRes.Bookmarks) != 1 {
		t.Fatalf("expected 1 bookmark embedded in book, got %d", len(bookRes.Bookmarks))
	}

	// 4. Delete Bookmark
	req = httptest.NewRequest(http.MethodDelete, "/api/v1/bookmarks/"+bm.ID, nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 ok, got %d: %s", rec.Code, rec.Body.String())
	}

	// 5. Verify list is empty
	req = httptest.NewRequest(http.MethodGet, "/api/v1/books/bm-book-1/bookmarks", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	var emptyBms []repository.Bookmark
	json.Unmarshal(rec.Body.Bytes(), &emptyBms)
	if len(emptyBms) != 0 {
		t.Fatalf("expected 0 bookmarks, got %d", len(emptyBms))
	}
}

func TestHighlightsEndpoints(t *testing.T) {
	f := setupAPITest(t)
	token := f.loginAndGetToken(t)
	ctx := context.Background()

	book := &repository.Book{
		ID:       "hl-book-1",
		Title:    "Highlight Book",
		FilePath: "/test/hl.epub",
	}
	if err := f.repo.CreateBook(ctx, book); err != nil {
		t.Fatalf("failed to create book: %v", err)
	}

	// 1. Create Highlight
	createPayload := `{"selected_text": "Call me Ishmael.", "color": "blue", "note": "Famous opening line", "start_offset": 0, "end_offset": 16, "start_paragraph": 1, "end_paragraph": 1, "location": "ch1:0-16"}`
	req := httptest.NewRequest(http.MethodPost, "/api/v1/books/hl-book-1/highlights", strings.NewReader(createPayload))
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusCreated {
		t.Fatalf("expected 201 created, got %d: %s", rec.Code, rec.Body.String())
	}

	var hl repository.Highlight
	if err := json.Unmarshal(rec.Body.Bytes(), &hl); err != nil {
		t.Fatalf("failed to decode highlight: %v", err)
	}
	if hl.ID == "" || hl.BookID != "hl-book-1" || hl.SelectedText != "Call me Ishmael." || hl.Color != "blue" {
		t.Fatalf("unexpected highlight values: %+v", hl)
	}
	if hl.StartOffset == nil || *hl.StartOffset != 0 || hl.EndOffset == nil || *hl.EndOffset != 16 {
		t.Fatalf("expected start/end offset to be populated: %+v", hl)
	}

	// 2. List Highlights
	req = httptest.NewRequest(http.MethodGet, "/api/v1/books/hl-book-1/highlights", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 ok, got %d: %s", rec.Code, rec.Body.String())
	}
	var hls []repository.Highlight
	if err := json.Unmarshal(rec.Body.Bytes(), &hls); err != nil {
		t.Fatalf("failed to decode highlights: %v", err)
	}
	if len(hls) != 1 || hls[0].ID != hl.ID {
		t.Fatalf("expected 1 highlight, got %d", len(hls))
	}

	// 3. GetBook includes highlights
	req = httptest.NewRequest(http.MethodGet, "/api/v1/books/hl-book-1", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	var bookRes api.BookDetailResponse
	json.Unmarshal(rec.Body.Bytes(), &bookRes)
	if len(bookRes.Highlights) != 1 {
		t.Fatalf("expected 1 highlight in book, got %d", len(bookRes.Highlights))
	}

	// 4. Delete Highlight
	req = httptest.NewRequest(http.MethodDelete, "/api/v1/highlights/"+hl.ID, nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 ok, got %d: %s", rec.Code, rec.Body.String())
	}

	// 5. Verify list is empty
	req = httptest.NewRequest(http.MethodGet, "/api/v1/books/hl-book-1/highlights", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	var emptyHls []repository.Highlight
	json.Unmarshal(rec.Body.Bytes(), &emptyHls)
	if len(emptyHls) != 0 {
		t.Fatalf("expected 0 highlights, got %d", len(emptyHls))
	}
}

func TestChatBookEndpoint(t *testing.T) {
	f := setupAPITest(t)
	token := f.loginAndGetToken(t)
	ctx := context.Background()

	bookID := ulid.New()
	chapterID := ulid.New()
	book := &repository.Book{
		ID:       bookID,
		Title:    "Moby Dick",
		FilePath: "/test/moby.epub",
	}
	if err := f.repo.CreateBook(ctx, book); err != nil {
		t.Fatalf("failed to create book: %v", err)
	}
	title := "Loomings"
	summary := "Ishmael decides to go to sea and travels to New Bedford."
	ch := &repository.Chapter{
		ID:           chapterID,
		BookID:       book.ID,
		ChapterIndex: 1,
		Title:        &title,
		Summary:      summary,
		ContentPlain: "Call me Ishmael. Some years ago...",
	}
	if err := f.repo.CreateChapter(ctx, ch); err != nil {
		t.Fatalf("failed to create chapter: %v", err)
	}

	// Valid chat request
	chatPayload := `{"query": "Why does Ishmael go to sea?"}`
	req := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+bookID+"/chat", strings.NewReader(chatPayload))
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 ok, got %d: %s", rec.Code, rec.Body.String())
	}

	var chatRes map[string]interface{}
	if err := json.Unmarshal(rec.Body.Bytes(), &chatRes); err != nil {
		t.Fatalf("failed to decode chat response: %v", err)
	}
	reply, _ := chatRes["reply"].(string)
	if reply == "" {
		t.Errorf("expected non-empty reply, got %+v", chatRes)
	}
	citations, ok := chatRes["citations"].([]interface{})
	if !ok || len(citations) == 0 {
		t.Errorf("expected citations array, got %+v", chatRes["citations"])
	}

	// Empty query error
	req = httptest.NewRequest(http.MethodPost, "/api/v1/books/"+bookID+"/chat", strings.NewReader(`{"query": ""}`))
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusBadRequest {
		t.Errorf("expected 400 bad request for empty query, got %d", rec.Code)
	}

	// Non-existent book error
	req = httptest.NewRequest(http.MethodPost, "/api/v1/books/nonexistent/chat", strings.NewReader(`{"query": "hello"}`))
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusNotFound {
		t.Errorf("expected 404 not found for nonexistent book, got %d", rec.Code)
	}
}

func TestSearchLibraryEndpoint(t *testing.T) {
	f := setupAPITest(t)
	token := f.loginAndGetToken(t)

	// Valid search query
	req := httptest.NewRequest(http.MethodGet, "/api/v1/search?q=whale", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 ok, got %d: %s", rec.Code, rec.Body.String())
	}

	var hits []*repository.SearchHit
	if err := json.Unmarshal(rec.Body.Bytes(), &hits); err != nil {
		t.Fatalf("failed to decode search response: %v", err)
	}

	// Empty query returns empty array
	req = httptest.NewRequest(http.MethodGet, "/api/v1/search?q=", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Errorf("expected 200 OK for empty query, got %d", rec.Code)
	}
}

func TestRequestLoggerMiddleware(t *testing.T) {
	var buf bytes.Buffer
	logger := slog.New(slog.NewJSONHandler(&buf, &slog.HandlerOptions{Level: slog.LevelDebug}))

	middleware := api.RequestLoggerMiddleware(logger)

	// 1. Regular 200 OK request with custom bytes and user in context
	handler := middleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		w.Write([]byte("hello world"))
	}))

	req := httptest.NewRequest(http.MethodGet, "/api/v1/test", nil)
	req.RemoteAddr = "192.168.1.50:12345"
	user := &repository.User{ID: "usr-123", Username: "alice"}
	req = req.WithContext(context.WithValue(req.Context(), api.UserContextKey, user))
	rec := httptest.NewRecorder()

	handler.ServeHTTP(rec, req)

	logOutput := buf.String()
	if !strings.Contains(logOutput, `"status":200`) {
		t.Errorf("expected status 200 in log, got %s", logOutput)
	}
	if !strings.Contains(logOutput, `"path":"/api/v1/test"`) {
		t.Errorf("expected path in log, got %s", logOutput)
	}
	if !strings.Contains(logOutput, `"method":"GET"`) {
		t.Errorf("expected method GET in log, got %s", logOutput)
	}
	if !strings.Contains(logOutput, `"user_id":"usr-123"`) {
		t.Errorf("expected user_id in log, got %s", logOutput)
	}
	if !strings.Contains(logOutput, `"bytes":11`) {
		t.Errorf("expected bytes 11 in log, got %s", logOutput)
	}

	// 2. Health check request should be logged at DEBUG level
	buf.Reset()
	healthHandler := middleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
	}))
	healthReq := httptest.NewRequest(http.MethodGet, "/health", nil)
	healthRec := httptest.NewRecorder()
	healthHandler.ServeHTTP(healthRec, healthReq)

	if !strings.Contains(buf.String(), `"level":"DEBUG"`) {
		t.Errorf("expected health check to be logged at DEBUG level, got: %s", buf.String())
	}

	// 3. Error status code 500 should be logged at ERROR level
	buf.Reset()
	errHandler := middleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
	}))
	errReq := httptest.NewRequest(http.MethodPost, "/api/v1/fail", nil)
	errRec := httptest.NewRecorder()
	errHandler.ServeHTTP(errRec, errReq)

	if !strings.Contains(buf.String(), `"level":"ERROR"`) {
		t.Errorf("expected status 500 to be logged at ERROR level, got: %s", buf.String())
	}
}

func TestAuthorPhotoServingAndUpload(t *testing.T) {
	f := setupAPITest(t)
	ctx := context.Background()
	token := f.loginAndGetToken(t)

	// 1. Create an author and book
	author, err := f.repo.UpsertAuthor(ctx, "Neil Gaiman")
	if err != nil {
		t.Fatalf("failed to upsert author: %v", err)
	}

	authorDir := filepath.Join(f.libDir, "Neil Gaiman")
	if err := os.MkdirAll(authorDir, 0755); err != nil {
		t.Fatalf("failed to create author dir: %v", err)
	}

	// 2. Write mock author.jpg into author's directory
	dummyImage := []byte("\xff\xd8\xff\xe0\x00\x10JFIFdummy-author-image-content-long-enough-for-test-check-12345678901234567890")
	photoPath := filepath.Join(authorDir, "author.jpg")
	if err := os.WriteFile(photoPath, dummyImage, 0644); err != nil {
		t.Fatalf("failed to write author.jpg: %v", err)
	}

	// 3. Test GET /api/v1/authors/{id}/photo
	// 3a. Unauthenticated should fail with 401
	unauthReq := httptest.NewRequest(http.MethodGet, "/api/v1/authors/"+author.ID+"/photo", nil)
	unauthRec := httptest.NewRecorder()
	f.handler.ServeHTTP(unauthRec, unauthReq)
	if unauthRec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 on unauthenticated author photo, got %d", unauthRec.Code)
	}

	// 3b. Authenticated with cookie
	req := httptest.NewRequest(http.MethodGet, "/api/v1/authors/"+author.ID+"/photo", nil)
	req.AddCookie(&http.Cookie{Name: "shelfd_token", Value: token})
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 on author photo, got %d: %s", rec.Code, rec.Body.String())
	}
	if rec.Header().Get("Content-Type") != "image/jpeg" {
		t.Errorf("expected image/jpeg, got %s", rec.Header().Get("Content-Type"))
	}
	if !bytes.Equal(rec.Body.Bytes(), dummyImage) {
		t.Errorf("expected returned image bytes to match saved author photo")
	}

	// 4. Test GET /api/v1/authors lists author with photo_url
	listReq := httptest.NewRequest(http.MethodGet, "/api/v1/authors", nil)
	listReq.Header.Set("Authorization", "Bearer "+token)
	listRec := httptest.NewRecorder()
	f.handler.ServeHTTP(listRec, listReq)

	if listRec.Code != http.StatusOK {
		t.Fatalf("expected 200 on list authors, got %d", listRec.Code)
	}
	var authorsResp struct {
		Authors []struct {
			ID       string  `json:"id"`
			Name     string  `json:"name"`
			PhotoURL *string `json:"photo_url"`
		} `json:"authors"`
	}
	json.Unmarshal(listRec.Body.Bytes(), &authorsResp)
	if len(authorsResp.Authors) == 0 {
		t.Fatalf("expected at least 1 author")
	}
	if authorsResp.Authors[0].PhotoURL == nil || *authorsResp.Authors[0].PhotoURL != "/api/v1/authors/"+author.ID+"/photo" {
		t.Errorf("expected photo_url to match /api/v1/authors/%s/photo, got %v", author.ID, authorsResp.Authors[0].PhotoURL)
	}
}

func TestFixedLayoutAssetAndChapterHTMLServing(t *testing.T) {
	f := setupAPITest(t)
	token := f.loginAndGetToken(t)
	ctx := context.Background()

	bookDir := filepath.Join(f.libDir, "Disney", "Coco")
	if err := os.MkdirAll(bookDir, 0755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	epubPath := filepath.Join(bookDir, "Coco.epub")

	// Write pre-paginated EPUB with image and xhtml referencing the image
	buf := new(bytes.Buffer)
	zw := zip.NewWriter(buf)
	m, _ := zw.Create("mimetype")
	m.Write([]byte("application/epub+zip"))
	w, _ := zw.Create("META-INF/container.xml")
	w.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))
	
	opf, _ := zw.Create("OEBPS/content.opf")
	opf.Write([]byte(`<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
  <dc:title>Coco Read-Along</dc:title>
  <dc:creator>Disney</dc:creator>
  <meta property="rendition:layout">pre-paginated</meta>
  <meta property="rendition:spread">auto</meta>
</metadata>
<manifest>
  <item id="c1" href="pages/page1.xhtml" media-type="application/xhtml+xml"/>
  <item id="img1" href="images/cover.jpg" media-type="image/jpeg"/>
</manifest>
<spine page-progression-direction="ltr">
  <itemref idref="c1" properties="page-spread-right"/>
</spine>
</package>`))

	p1, _ := zw.Create("OEBPS/pages/page1.xhtml")
	p1.Write([]byte(`<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
  <meta name="viewport" content="width=1024, height=768"/>
  <style>body { margin: 0; background: #000; }</style>
</head>
<body>
  <div style="z-index: -1;">Background</div>
  <img src="../images/cover.jpg" alt="Cover"/>
</body>
</html>`))

	dummyImage := []byte("\xff\xd8\xff\xe0\x00\x10JFIFdummy-coco-cover-image")
	img, _ := zw.Create("OEBPS/images/cover.jpg")
	img.Write(dummyImage)
	zw.Close()

	if err := os.WriteFile(epubPath, buf.Bytes(), 0644); err != nil {
		t.Fatalf("WriteFile: %v", err)
	}

	relPath := filepath.Join("Disney", "Coco", "Coco.epub")
	book, err := f.ingester.IngestFile(ctx, epubPath, relPath)
	if err != nil {
		t.Fatalf("IngestFile: %v", err)
	}

	if book.Layout != "pre-paginated" {
		t.Errorf("expected book.Layout = 'pre-paginated', got %q", book.Layout)
	}

	// Test GET /api/v1/books/{id} returns layout fields and spine with dimensions
	req := httptest.NewRequest(http.MethodGet, "/api/v1/books/"+book.ID, nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 on get book, got %d", rec.Code)
	}
	var bookResp struct {
		Layout string `json:"layout"`
		Spine  []struct {
			Href       string  `json:"href"`
			PageWidth  float64 `json:"page_width"`
			PageHeight float64 `json:"page_height"`
			PageSpread string  `json:"page_spread"`
		} `json:"spine"`
	}
	json.Unmarshal(rec.Body.Bytes(), &bookResp)
	if bookResp.Layout != "pre-paginated" {
		t.Errorf("expected book response layout 'pre-paginated', got %q", bookResp.Layout)
	}
	if len(bookResp.Spine) != 1 {
		t.Fatalf("expected 1 spine item, got %d", len(bookResp.Spine))
	}
	item := bookResp.Spine[0]
	if item.PageWidth != 1024 || item.PageHeight != 768 {
		t.Errorf("expected 1024x768, got %fx%f", item.PageWidth, item.PageHeight)
	}
	if item.PageSpread != "right" {
		t.Errorf("expected page_spread 'right', got %q", item.PageSpread)
	}

	// Test GET /api/v1/books/{id}/chapters/0/html
	req = httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/books/%s/chapters/0/html", book.ID), nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 on get chapter html, got %d: %s", rec.Code, rec.Body.String())
	}
	htmlBody := rec.Body.String()
	if !strings.Contains(htmlBody, fmt.Sprintf("/api/v1/books/%s/assets/OEBPS/images/cover.jpg", book.ID)) {
		t.Errorf("expected rewritten image asset url in chapter html, got:\n%s", htmlBody)
	}
	// Check negative z-index was corrected
	if strings.Contains(htmlBody, "z-index: -1") {
		t.Errorf("expected negative z-index to be corrected, got:\n%s", htmlBody)
	}
	if !strings.Contains(htmlBody, "z-index: 1") {
		t.Errorf("expected z-index: 1 in corrected style, got:\n%s", htmlBody)
	}

	// Test GET /api/v1/books/{id}/assets/...
	assetReq := httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/books/%s/assets/OEBPS/images/cover.jpg", book.ID), nil)
	assetReq.Header.Set("Authorization", "Bearer "+token)
	assetRec := httptest.NewRecorder()
	f.handler.ServeHTTP(assetRec, assetReq)

	if assetRec.Code != http.StatusOK {
		t.Fatalf("expected 200 on asset get, got %d", assetRec.Code)
	}
	if !bytes.Equal(assetRec.Body.Bytes(), dummyImage) {
		t.Errorf("expected asset body to match dummyImage")
	}

	// Test Path Traversal rejection (Go mux redirects cleaned paths with 301, or handler returns 400/404)
	badReq := httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/books/%s/assets/../../etc/passwd", book.ID), nil)
	badReq.Header.Set("Authorization", "Bearer "+token)
	badRec := httptest.NewRecorder()
	f.handler.ServeHTTP(badRec, badReq)

	if badRec.Code != http.StatusBadRequest && badRec.Code != http.StatusNotFound && badRec.Code != http.StatusMovedPermanently && badRec.Code != http.StatusTemporaryRedirect {
		t.Errorf("expected 400, 404, 301, or 307 on path traversal attempt, got %d", badRec.Code)
	}
}

func TestLibraryScan_PipelinedAndRealtimeEvents(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	token := f.loginAndGetToken(t)

	// Subscribe to event hub before scan starts
	eventCh, unsub := f.hub.Subscribe()
	defer unsub()

	// Create a minimal EPUB in f.libDir
	bookDir := filepath.Join(f.libDir, "Frank Herbert", "Dune")
	if err := os.MkdirAll(bookDir, 0755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	epubPath := filepath.Join(bookDir, "Dune.epub")

	buf := new(bytes.Buffer)
	zw := zip.NewWriter(buf)
	m, _ := zw.Create("mimetype")
	m.Write([]byte("application/epub+zip"))
	w, _ := zw.Create("META-INF/container.xml")
	w.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))
	opf, _ := zw.Create("content.opf")
	opf.Write([]byte(`<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Dune</dc:title><dc:creator>Frank Herbert</dc:creator></metadata><manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/></spine></package>`))
	ch1, _ := zw.Create("ch1.xhtml")
	ch1.Write([]byte(`<html><body><h1>Arrakis</h1><p>A beginning is the time for taking the most delicate care that the balances are correct.</p></body></html>`))
	zw.Close()
	if err := os.WriteFile(epubPath, buf.Bytes(), 0644); err != nil {
		t.Fatalf("write epub: %v", err)
	}

	// Trigger scan
	req := httptest.NewRequest(http.MethodPost, "/api/v1/library/scan", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusAccepted {
		t.Fatalf("expected 202 Accepted on scan trigger, got %d: %s", rec.Code, rec.Body.String())
	}

	// Wait for events to arrive
	receivedScanStarted := false
	receivedBookAdded := false
	receivedScanCompleted := false

	timeout := time.After(3 * time.Second)
	for !receivedScanCompleted {
		select {
		case <-timeout:
			t.Fatalf("timed out waiting for scan events. receivedStarted=%v, receivedBookAdded=%v, receivedCompleted=%v",
				receivedScanStarted, receivedBookAdded, receivedScanCompleted)
		case evt := <-eventCh:
			switch evt.Type {
			case events.EventScanStatus:
				if data, ok := evt.Data.(map[string]any); ok {
					if data["status"] == "started" {
						receivedScanStarted = true
					} else if data["status"] == "completed" {
						receivedScanCompleted = true
					}
				}
			case events.EventBookAdded:
				if bookItem, ok := evt.Data.(api.BookListItem); ok {
					if bookItem.Title == "Dune" {
						receivedBookAdded = true
					}
				}
			}
		}
	}

	if !receivedScanStarted {
		t.Errorf("expected EventScanStatus started event")
	}
	if !receivedBookAdded {
		t.Errorf("expected EventBookAdded event with title Dune")
	}

	// Verify the book is in DB and paragraphs are queued
	qStatus, err := f.repo.GetQueueStatus(context.Background())
	if err != nil {
		t.Fatalf("GetQueueStatus error: %v", err)
	}
	if qStatus.TotalChapters == 0 {
		t.Errorf("expected paragraphs/chapters in database, got 0")
	}
}

func TestQueueHandler_StreamEvents_Realtime(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	token := f.loginAndGetToken(t)

	// Create cancellable context for SSE stream
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	req := httptest.NewRequest(http.MethodGet, "/api/v1/queue/events", nil).WithContext(ctx)
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Accept", "text/event-stream")

	rec := httptest.NewRecorder()

	done := make(chan bool)
	go func() {
		f.handler.ServeHTTP(rec, req)
		done <- true
	}()

	// Allow connection setup and initial queue_status
	time.Sleep(50 * time.Millisecond)

	// Broadcast an event
	f.hub.Broadcast(events.Event{
		Type: events.EventBookAdded,
		Data: map[string]string{"title": "Neuromancer"},
	})

	// Wait briefly for write and flush
	time.Sleep(50 * time.Millisecond)
	cancel()
	<-done

	body := rec.Body.String()
	if !strings.Contains(body, "event: queue_status") {
		t.Errorf("expected initial event: queue_status, got:\n%s", body)
	}
	if !strings.Contains(body, "event: book_added") {
		t.Errorf("expected event: book_added in SSE feed, got:\n%s", body)
	}
	if !strings.Contains(body, "Neuromancer") {
		t.Errorf("expected Neuromancer payload in SSE feed, got:\n%s", body)
	}
}

func TestCLIWorkflow_OAuthSearchAndUpload(t *testing.T) {
	f := setupAPITest(t)

	// Combine OAuth routes and /api/v1/ routes on root mux exactly as main.go does
	rootMux := http.NewServeMux()
	oauthHandler := api.NewOAuthHandler(f.repo)
	oauthHandler.RegisterRoutes(rootMux)
	rootMux.Handle("/api/v1/", f.handler)

	// 1. Dynamic Client Registration for CLI
	regPayload := `{"client_name":"Shelfd CLI","redirect_uris":["http://127.0.0.1/callback"]}`
	reqReg := httptest.NewRequest(http.MethodPost, "/oauth/register", strings.NewReader(regPayload))
	recReg := httptest.NewRecorder()
	rootMux.ServeHTTP(recReg, reqReg)

	if recReg.Code != http.StatusCreated {
		t.Fatalf("expected 201 Created on register, got %d: %s", recReg.Code, recReg.Body.String())
	}
	var regResp api.RegisterResponse
	_ = json.NewDecoder(recReg.Body).Decode(&regResp)
	clientID := regResp.ClientID

	// 2. PKCE Authorization on ephemeral loopback port
	codeVerifier := "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
	sha := sha256.Sum256([]byte(codeVerifier))
	codeChallenge := base64.RawURLEncoding.EncodeToString(sha[:])

	form := url.Values{
		"action":                {"authorize"},
		"username":              {f.user.Username},
		"password":              {f.password},
		"client_id":             {clientID},
		"redirect_uri":          {"http://127.0.0.1:49876/callback"},
		"state":                 {"random_state_123"},
		"code_challenge":        {codeChallenge},
		"code_challenge_method": {"S256"},
		"scope":                 {"library read write"},
	}

	reqAuth := httptest.NewRequest(http.MethodPost, "/oauth/authorize", strings.NewReader(form.Encode()))
	reqAuth.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	recAuth := httptest.NewRecorder()
	rootMux.ServeHTTP(recAuth, reqAuth)

	if recAuth.Code != http.StatusFound {
		t.Fatalf("expected 302 Found on authorize, got %d: %s", recAuth.Code, recAuth.Body.String())
	}

	parsedLocation, err := url.Parse(recAuth.Header().Get("Location"))
	if err != nil {
		t.Fatalf("failed to parse redirect location: %v", err)
	}
	authCode := parsedLocation.Query().Get("code")

	// 3. Exchange code for access token
	tokenForm := url.Values{
		"grant_type":    {"authorization_code"},
		"code":          {authCode},
		"client_id":     {clientID},
		"redirect_uri":  {"http://127.0.0.1:49876/callback"},
		"code_verifier": {codeVerifier},
	}
	reqToken := httptest.NewRequest(http.MethodPost, "/oauth/token", strings.NewReader(tokenForm.Encode()))
	reqToken.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	recToken := httptest.NewRecorder()
	rootMux.ServeHTTP(recToken, reqToken)

	if recToken.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on token exchange, got %d: %s", recToken.Code, recToken.Body.String())
	}
	var tokenResp api.TokenResponse
	_ = json.NewDecoder(recToken.Body).Decode(&tokenResp)
	accessToken := tokenResp.AccessToken
	if !strings.HasPrefix(accessToken, "shelfd_") {
		t.Fatalf("expected access token to start with shelfd_, got %s", accessToken)
	}

	// 4. Seed books into repository
	author1, _ := f.repo.UpsertAuthor(context.Background(), "Frank Herbert")
	author2, _ := f.repo.UpsertAuthor(context.Background(), "Isaac Asimov")

	isbn1 := "urn:isbn:9780441569595"
	book1 := &repository.Book{
		Title:      "Dune",
		Identifier: &isbn1,
		FilePath:   "Frank Herbert/Dune/Dune.epub",
	}
	_ = f.repo.CreateBook(context.Background(), book1)
	_ = f.repo.LinkBookAuthor(context.Background(), book1.ID, author1.ID, "author")

	isbn2 := "urn:isbn:9780553293357"
	book2 := &repository.Book{
		Title:      "Foundation",
		Identifier: &isbn2,
		FilePath:   "Isaac Asimov/Foundation/Foundation.epub",
	}
	_ = f.repo.CreateBook(context.Background(), book2)
	_ = f.repo.LinkBookAuthor(context.Background(), book2.ID, author2.ID, "author")

	// 5. Test REST API searches with Bearer token
	testSearches := []struct {
		name          string
		queryURL      string
		expectedCount int
		expectedTitle string
	}{
		{
			name:          "Search by title query param",
			queryURL:      "/api/v1/books?title=Dune",
			expectedCount: 1,
			expectedTitle: "Dune",
		},
		{
			name:          "Search by author query param",
			queryURL:      "/api/v1/books?author=Isaac+Asimov",
			expectedCount: 1,
			expectedTitle: "Foundation",
		},
		{
			name:          "Search by hyphenated ISBN param",
			queryURL:      "/api/v1/books?isbn=978-0441-569595",
			expectedCount: 1,
			expectedTitle: "Dune",
		},
		{
			name:          "Search by tokenized ISBN",
			queryURL:      "/api/v1/books?search=isbn:9780553293357",
			expectedCount: 1,
			expectedTitle: "Foundation",
		},
		{
			name:          "Broad search matching ISBN",
			queryURL:      "/api/v1/books?search=978-0441-569595",
			expectedCount: 1,
			expectedTitle: "Dune",
		},
	}

	for _, tc := range testSearches {
		t.Run(tc.name, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodGet, tc.queryURL, nil)
			req.Header.Set("Authorization", "Bearer "+accessToken)
			rec := httptest.NewRecorder()
			rootMux.ServeHTTP(rec, req)

			if rec.Code != http.StatusOK {
				t.Fatalf("expected 200 OK, got %d: %s", rec.Code, rec.Body.String())
			}
			var listResp struct {
				Books []api.BookListItem `json:"books"`
				Total int                `json:"total"`
			}
			if err := json.Unmarshal(rec.Body.Bytes(), &listResp); err != nil {
				t.Fatalf("failed to decode response: %v", err)
			}
			if listResp.Total != tc.expectedCount || len(listResp.Books) != tc.expectedCount {
				t.Fatalf("expected %d books, got total=%d len=%d", tc.expectedCount, listResp.Total, len(listResp.Books))
			}
			if listResp.Books[0].Title != tc.expectedTitle {
				t.Errorf("expected title %q, got %q", tc.expectedTitle, listResp.Books[0].Title)
			}
		})
	}

	// 6. Test File Upload via POST /api/v1/books/upload with Bearer token
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	mimetype, _ := zw.Create("mimetype")
	mimetype.Write([]byte("application/epub+zip"))
	container, _ := zw.Create("META-INF/container.xml")
	container.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))
	opf, _ := zw.Create("OEBPS/content.opf")
	opf.Write([]byte(`<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Rendezvous with Rama</dc:title>
    <dc:creator>Arthur C. Clarke</dc:creator>
    <dc:identifier>urn:isbn:9780575077331</dc:identifier>
  </metadata>
  <manifest><item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest>
  <spine><itemref idref="ch1"/></spine>
</package>`))
	ch1, _ := zw.Create("OEBPS/ch1.xhtml")
	ch1.Write([]byte(`<!DOCTYPE html><html><body><p>The space probe was launched.</p></body></html>`))
	zw.Close()

	body := &bytes.Buffer{}
	mpw := multipart.NewWriter(body)
	part, _ := mpw.CreateFormFile("file", "rama.epub")
	part.Write(buf.Bytes())
	mpw.Close()

	uploadReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload", body)
	uploadReq.Header.Set("Authorization", "Bearer "+accessToken)
	uploadReq.Header.Set("Content-Type", mpw.FormDataContentType())
	uploadRec := httptest.NewRecorder()
	rootMux.ServeHTTP(uploadRec, uploadReq)

	if uploadRec.Code != http.StatusAccepted {
		t.Fatalf("expected 202 Accepted on upload, got %d: %s", uploadRec.Code, uploadRec.Body.String())
	}
	var uploadResp struct {
		JobID  string `json:"job_id"`
		Status string `json:"status"`
	}
	_ = json.Unmarshal(uploadRec.Body.Bytes(), &uploadResp)
	if uploadResp.JobID == "" || uploadResp.Status != "queued" {
		t.Fatalf("unexpected upload response: %+v", uploadResp)
	}

	statusReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/upload/jobs/"+uploadResp.JobID, nil)
	statusReq.Header.Set("Authorization", "Bearer "+accessToken)
	statusRec := httptest.NewRecorder()
	rootMux.ServeHTTP(statusRec, statusReq)

	if statusRec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on job status query, got %d: %s", statusRec.Code, statusRec.Body.String())
	}
}

func TestAPI_Auth_DeviceLoginAndMeCookieContainment(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	webBody := fmt.Sprintf(`{"username":"%s","password":"%s"}`, f.user.Username, f.password)
	webReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/login", strings.NewReader(webBody))
	webRec := httptest.NewRecorder()
	f.handler.ServeHTTP(webRec, webReq)
	if webRec.Code != http.StatusOK {
		t.Fatalf("expected 200 on web login, got %d: %s", webRec.Code, webRec.Body.String())
	}
	var webResp api.LoginResponse
	if err := json.Unmarshal(webRec.Body.Bytes(), &webResp); err != nil {
		t.Fatalf("decode web login response: %v", err)
	}
	if webResp.APIToken != "" || webResp.APITokenID != "" {
		t.Fatalf("expected empty api_token on web login without device_name, got %q / %q", webResp.APIToken, webResp.APITokenID)
	}

	mobileBody := fmt.Sprintf(`{"username":"%s","password":"%s","device_name":"Shelfd Android (Pixel 9)"}`, f.user.Username, f.password)
	mobileReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/login", strings.NewReader(mobileBody))
	mobileRec := httptest.NewRecorder()
	f.handler.ServeHTTP(mobileRec, mobileReq)
	if mobileRec.Code != http.StatusOK {
		t.Fatalf("expected 200 on mobile login, got %d: %s", mobileRec.Code, mobileRec.Body.String())
	}
	var mobileResp api.LoginResponse
	if err := json.Unmarshal(mobileRec.Body.Bytes(), &mobileResp); err != nil {
		t.Fatalf("decode mobile login response: %v", err)
	}
	if !strings.HasPrefix(mobileResp.APIToken, "shelfd_") || mobileResp.APITokenID == "" {
		t.Fatalf("expected shelfd_ device token and id, got token=%q id=%q", mobileResp.APIToken, mobileResp.APITokenID)
	}

	meAPITokenReq := httptest.NewRequest(http.MethodGet, "/api/v1/auth/me", nil)
	meAPITokenReq.Header.Set("Authorization", "Bearer "+mobileResp.APIToken)
	meAPITokenRec := httptest.NewRecorder()
	f.handler.ServeHTTP(meAPITokenRec, meAPITokenReq)
	if meAPITokenRec.Code != http.StatusOK {
		t.Fatalf("expected 200 on /auth/me with shelfd_ token, got %d", meAPITokenRec.Code)
	}
	if len(meAPITokenRec.Result().Cookies()) != 0 {
		t.Fatalf("expected zero Set-Cookie headers when authenticating with shelfd_ API token, got %v", meAPITokenRec.Result().Cookies())
	}

	meJWTReq := httptest.NewRequest(http.MethodGet, "/api/v1/auth/me", nil)
	meJWTReq.Header.Set("Authorization", "Bearer "+webResp.Token)
	meJWTRec := httptest.NewRecorder()
	f.handler.ServeHTTP(meJWTRec, meJWTReq)
	if meJWTRec.Code != http.StatusOK {
		t.Fatalf("expected 200 on /auth/me with JWT, got %d", meJWTRec.Code)
	}
	if len(meJWTRec.Result().Cookies()) == 0 {
		t.Fatalf("expected Set-Cookie header when authenticating /auth/me with JWT")
	}
}

func TestAPI_Auth_MultipleCookieAndQueryFallback(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	expiredJWT, _, err := api.GenerateJWT(f.user.ID, f.user.Username, f.jwtSecret, -1*time.Minute)
	if err != nil {
		t.Fatalf("GenerateJWT expired: %v", err)
	}
	validMediaJWT, _, err := api.GenerateCastMediaJWT(f.user.ID, f.user.Username, "book-1", f.jwtSecret, time.Hour)
	if err != nil {
		t.Fatalf("GenerateCastMediaJWT book-1: %v", err)
	}
	otherMediaJWT, _, err := api.GenerateCastMediaJWT(f.user.ID, f.user.Username, "book-2", f.jwtSecret, time.Hour)
	if err != nil {
		t.Fatalf("GenerateCastMediaJWT book-2: %v", err)
	}

	mw := api.AuthMiddleware(f.repo, f.jwtSecret)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		u := api.CurrentUser(r.Context())
		if u == nil {
			t.Fatalf("expected authenticated user in context")
		}
		w.WriteHeader(http.StatusOK)
	}))

	// 1. Expired shelfd_token cookie followed by valid shelfd_token cookie -> 200
	req := httptest.NewRequest(http.MethodGet, "/api/v1/books/book-1", nil)
	req.AddCookie(&http.Cookie{Name: "shelfd_token", Value: expiredJWT})
	req.AddCookie(&http.Cookie{Name: "shelfd_token", Value: validMediaJWT})
	rec := httptest.NewRecorder()
	mw.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 when expired cookie precedes valid cookie, got %d: %s", rec.Code, rec.Body.String())
	}

	// 2. Expired shelfd_token cookie with valid ?token= query param -> 200
	req = httptest.NewRequest(http.MethodGet, "/api/v1/books/book-1?token="+validMediaJWT, nil)
	req.AddCookie(&http.Cookie{Name: "shelfd_token", Value: expiredJWT})
	rec = httptest.NewRecorder()
	mw.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 when expired cookie falls back to valid query token, got %d: %s", rec.Code, rec.Body.String())
	}

	// 3. Only expired cookie(s) -> 401
	req = httptest.NewRequest(http.MethodGet, "/api/v1/books/book-1", nil)
	req.AddCookie(&http.Cookie{Name: "shelfd_token", Value: expiredJWT})
	rec = httptest.NewRecorder()
	mw.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 when only expired cookie present, got %d", rec.Code)
	}

	// 4. Valid scoped cookie for a different book -> 403
	req = httptest.NewRequest(http.MethodGet, "/api/v1/books/book-1", nil)
	req.AddCookie(&http.Cookie{Name: "shelfd_token", Value: otherMediaJWT})
	rec = httptest.NewRecorder()
	mw.ServeHTTP(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 on cross-book scoped media cookie, got %d", rec.Code)
	}

	// 5. /api/v1/auth/me aligns Set-Cookie Expires with short-lived JWT exp
	shortJWT, shortExp, err := api.GenerateJWT(f.user.ID, f.user.Username, f.jwtSecret, 30*time.Minute)
	if err != nil {
		t.Fatalf("GenerateJWT short: %v", err)
	}
	meReq := httptest.NewRequest(http.MethodGet, "/api/v1/auth/me", nil)
	meReq.Header.Set("Authorization", "Bearer "+shortJWT)
	meRec := httptest.NewRecorder()
	f.handler.ServeHTTP(meRec, meReq)
	if meRec.Code != http.StatusOK {
		t.Fatalf("expected 200 on /auth/me with short JWT, got %d", meRec.Code)
	}
	var setCookie *http.Cookie
	for _, c := range meRec.Result().Cookies() {
		if c.Name == "shelfd_token" {
			setCookie = c
			break
		}
	}
	if setCookie == nil {
		t.Fatalf("expected shelfd_token cookie from /auth/me")
	}
	diff := setCookie.Expires.Sub(shortExp)
	if diff < -5*time.Second || diff > 5*time.Second {
		t.Fatalf("expected cookie Expires (%v) to match JWT exp (%v)", setCookie.Expires, shortExp)
	}
}

func TestAPI_Auth_PairBeginExchangeReplayExpiryAndRateLimit(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	unauthBeginReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/pair/begin", nil)
	unauthBeginRec := httptest.NewRecorder()
	f.handler.ServeHTTP(unauthBeginRec, unauthBeginReq)
	if unauthBeginRec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 on unauthenticated pair/begin, got %d", unauthBeginRec.Code)
	}

	jwtToken := f.loginAndGetToken(t)

	beginReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/pair/begin", nil)
	beginReq.Header.Set("Authorization", "Bearer "+jwtToken)
	beginRec := httptest.NewRecorder()
	f.handler.ServeHTTP(beginRec, beginReq)
	if beginRec.Code != http.StatusCreated {
		t.Fatalf("expected 201 on pair/begin, got %d: %s", beginRec.Code, beginRec.Body.String())
	}
	var beginResp api.PairBeginResponse
	if err := json.Unmarshal(beginRec.Body.Bytes(), &beginResp); err != nil {
		t.Fatalf("decode pair/begin: %v", err)
	}
	if len(beginResp.Code) != 64 {
		t.Fatalf("expected 64-hex pairing code, got len=%d (%q)", len(beginResp.Code), beginResp.Code)
	}

	exchangeBody := fmt.Sprintf(`{"code":"%s","device_name":"Shelfd Android (Pixel 8)"}`, beginResp.Code)
	exReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/pair/exchange", strings.NewReader(exchangeBody))
	exReq.RemoteAddr = "192.168.1.50:54321"
	exRec := httptest.NewRecorder()
	f.handler.ServeHTTP(exRec, exReq)
	if exRec.Code != http.StatusOK {
		t.Fatalf("expected 200 on pair/exchange, got %d: %s", exRec.Code, exRec.Body.String())
	}
	var exResp api.PairExchangeResponse
	if err := json.Unmarshal(exRec.Body.Bytes(), &exResp); err != nil {
		t.Fatalf("decode pair/exchange: %v", err)
	}
	if !strings.HasPrefix(exResp.Token, "shelfd_") || exResp.ID == "" || exResp.Name != "Shelfd Android (Pixel 8)" {
		t.Fatalf("unexpected pair/exchange response: %+v", exResp)
	}
	if exResp.User.Username != f.user.Username {
		t.Fatalf("expected paired username %q, got %q", f.user.Username, exResp.User.Username)
	}

	replayReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/pair/exchange", strings.NewReader(exchangeBody))
	replayReq.RemoteAddr = "192.168.1.50:54321"
	replayRec := httptest.NewRecorder()
	f.handler.ServeHTTP(replayRec, replayReq)
	if replayRec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 on replayed pairing code, got %d", replayRec.Code)
	}

	now := time.Now().UTC()
	authHandler := api.NewAuthHandler(f.repo, f.jwtSecret, slog.Default())
	authHandler.SetClockForTest(func() time.Time { return now })
	authMw := api.AuthMiddleware(f.repo, f.jwtSecret)

	expBeginReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/pair/begin", nil)
	expBeginReq.Header.Set("Authorization", "Bearer "+jwtToken)
	expBeginRec := httptest.NewRecorder()
	authMw(http.HandlerFunc(authHandler.PairBegin)).ServeHTTP(expBeginRec, expBeginReq)
	var expBeginResp api.PairBeginResponse
	_ = json.Unmarshal(expBeginRec.Body.Bytes(), &expBeginResp)

	authHandler.SetClockForTest(func() time.Time { return now.Add(91 * time.Second) })
	expExReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/pair/exchange", strings.NewReader(fmt.Sprintf(`{"code":"%s"}`, expBeginResp.Code)))
	expExReq.RemoteAddr = "10.0.0.15:40000"
	expExRec := httptest.NewRecorder()
	authHandler.PairExchange(expExRec, expExReq)
	if expExRec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 on expired pairing code, got %d", expExRec.Code)
	}

	for attempt := 0; attempt < 10; attempt++ {
		rlReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/pair/exchange", strings.NewReader(`{"code":"deadbeef"}`))
		rlReq.RemoteAddr = "10.0.0.99:41000"
		rlRec := httptest.NewRecorder()
		authHandler.PairExchange(rlRec, rlReq)
		if rlRec.Code != http.StatusUnauthorized {
			t.Fatalf("attempt %d: expected 401 before rate limit, got %d", attempt, rlRec.Code)
		}
	}
	blockedReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/pair/exchange", strings.NewReader(`{"code":"deadbeef"}`))
	blockedReq.RemoteAddr = "10.0.0.99:41000"
	blockedRec := httptest.NewRecorder()
	authHandler.PairExchange(blockedRec, blockedReq)
	if blockedRec.Code != http.StatusTooManyRequests {
		t.Fatalf("expected 429 Too Many Requests after 10 attempts per IP, got %d", blockedRec.Code)
	}
}

func TestAPI_Auth_CrossUserDeleteTokenIsolation(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	hashB, _ := bcrypt.GenerateFromPassword([]byte("bob-pass-123"), bcrypt.MinCost)
	bob := &repository.User{
		Username:     "bob",
		PasswordHash: string(hashB),
	}
	if err := f.repo.CreateUser(context.Background(), bob); err != nil {
		t.Fatalf("create bob: %v", err)
	}

	adminJWT := f.loginAndGetToken(t)
	createReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/tokens", strings.NewReader(`{"name":"Admin Phone"}`))
	createReq.Header.Set("Authorization", "Bearer "+adminJWT)
	createRec := httptest.NewRecorder()
	f.handler.ServeHTTP(createRec, createReq)
	if createRec.Code != http.StatusCreated {
		t.Fatalf("create token failed: %d", createRec.Code)
	}
	var created api.CreateTokenResponse
	_ = json.Unmarshal(createRec.Body.Bytes(), &created)

	bobJWT, _, err := api.GenerateJWT(bob.ID, bob.Username, f.jwtSecret, time.Hour)
	if err != nil {
		t.Fatalf("bob jwt: %v", err)
	}

	crossDelReq := httptest.NewRequest(http.MethodDelete, "/api/v1/auth/tokens/"+created.ID, nil)
	crossDelReq.Header.Set("Authorization", "Bearer "+bobJWT)
	crossDelRec := httptest.NewRecorder()
	f.handler.ServeHTTP(crossDelRec, crossDelReq)
	if crossDelRec.Code != http.StatusNotFound {
		t.Fatalf("expected 404 when bob tries to delete admin token, got %d", crossDelRec.Code)
	}

	ownDelReq := httptest.NewRequest(http.MethodDelete, "/api/v1/auth/tokens/"+created.ID, nil)
	ownDelReq.Header.Set("Authorization", "Bearer "+adminJWT)
	ownDelRec := httptest.NewRecorder()
	f.handler.ServeHTTP(ownDelRec, ownDelReq)
	if ownDelRec.Code != http.StatusOK {
		t.Fatalf("expected 200 when admin deletes own token, got %d", ownDelRec.Code)
	}
}

func TestAPI_BookMediaTokenScopeAndHeadRoutes(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	adminJWT := f.loginAndGetToken(t)

	bookDir := filepath.Join(f.libDir, "Beatrix Potter", "Peter Rabbit")
	if err := os.MkdirAll(bookDir, 0755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	var epubBuf bytes.Buffer
	zw := zip.NewWriter(&epubBuf)
	mt, _ := zw.CreateHeader(&zip.FileHeader{Name: "mimetype", Method: zip.Store})
	_, _ = mt.Write([]byte("application/epub+zip"))
	ct, _ := zw.Create("META-INF/container.xml")
	_, _ = ct.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))
	opf, _ := zw.Create("OEBPS/content.opf")
	_, _ = opf.Write([]byte(`<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Peter Rabbit</dc:title>
    <dc:creator>Beatrix Potter</dc:creator>
    <meta property="rendition:layout">pre-paginated</meta>
  </metadata>
  <manifest>
    <item id="p1" href="page1.xhtml" media-type="application/xhtml+xml"/>
    <item id="img1" href="images/rabbit.png" media-type="image/png" properties="cover-image"/>
  </manifest>
  <spine><itemref idref="p1"/></spine>
</package>`))
	p1, _ := zw.Create("OEBPS/page1.xhtml")
	_, _ = p1.Write([]byte(`<!DOCTYPE html><html xmlns="http://www.w3.org/1999/xhtml"><head><meta name="viewport" content="width=600, height=800"/></head><body><img src="images/rabbit.png"/><span id="s1">Once upon a time</span></body></html>`))
	img1, _ := zw.Create("OEBPS/images/rabbit.png")
	pngBytes := []byte{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A}
	_, _ = img1.Write(pngBytes)
	_ = zw.Close()

	epubPath := filepath.Join(bookDir, "Peter Rabbit.epub")
	if err := os.WriteFile(epubPath, epubBuf.Bytes(), 0644); err != nil {
		t.Fatalf("write epub: %v", err)
	}
	book1, err := f.ingester.IngestFile(context.Background(), epubPath, "Beatrix Potter/Peter Rabbit/Peter Rabbit.epub")
	if err != nil {
		t.Fatalf("ingest book1: %v", err)
	}

	book2 := &repository.Book{
		Title:    "Other Book",
		FilePath: "Other/Book.epub",
	}
	if err := f.repo.CreateBook(context.Background(), book2); err != nil {
		t.Fatalf("create book2: %v", err)
	}

	missingMintReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/non-existent/media-token", nil)
	missingMintReq.Header.Set("Authorization", "Bearer "+adminJWT)
	missingMintRec := httptest.NewRecorder()
	f.handler.ServeHTTP(missingMintRec, missingMintReq)
	if missingMintRec.Code != http.StatusNotFound {
		t.Fatalf("expected 404 on missing book media-token, got %d", missingMintRec.Code)
	}

	mintReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+book1.ID+"/media-token", nil)
	mintReq.Header.Set("Authorization", "Bearer "+adminJWT)
	mintRec := httptest.NewRecorder()
	f.handler.ServeHTTP(mintRec, mintReq)
	if mintRec.Code != http.StatusOK {
		t.Fatalf("expected 200 on media-token mint, got %d: %s", mintRec.Code, mintRec.Body.String())
	}
	var mintResp api.BookMediaTokenResponse
	if err := json.Unmarshal(mintRec.Body.Bytes(), &mintResp); err != nil || mintResp.Token == "" {
		t.Fatalf("decode media-token response: %v / %+v", err, mintResp)
	}

	for _, method := range []string{http.MethodGet, http.MethodHead} {
		chReq := httptest.NewRequest(method, "/api/v1/books/"+book1.ID+"/chapters/1/html", nil)
		chReq.AddCookie(&http.Cookie{Name: "shelfd_token", Value: mintResp.Token})
		chRec := httptest.NewRecorder()
		f.handler.ServeHTTP(chRec, chReq)
		if chRec.Code != http.StatusOK {
			t.Fatalf("%s chapter html with book media cookie failed: %d (%s)", method, chRec.Code, chRec.Body.String())
		}
		if method == http.MethodHead && chRec.Body.Len() != 0 {
			t.Fatalf("expected empty body on HEAD chapter html, got %d bytes", chRec.Body.Len())
		}
		if method == http.MethodGet && !strings.Contains(chRec.Body.String(), "ShelfdBridge") {
			t.Fatalf("expected rewritten chapter html to include ShelfdBridge script")
		}

		assetReq := httptest.NewRequest(method, "/api/v1/books/"+book1.ID+"/assets/OEBPS/images/rabbit.png", nil)
		assetReq.AddCookie(&http.Cookie{Name: "shelfd_token", Value: mintResp.Token})
		assetRec := httptest.NewRecorder()
		f.handler.ServeHTTP(assetRec, assetReq)
		if assetRec.Code != http.StatusOK {
			t.Fatalf("%s asset with book media cookie failed: %d", method, assetRec.Code)
		}
		if gotCC := assetRec.Header().Get("Cache-Control"); gotCC != "private, max-age=86400" {
			t.Fatalf("expected private Cache-Control on book asset, got %q", gotCC)
		}
	}

	otherBookReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/"+book2.ID+"/chapters/1/html", nil)
	otherBookReq.AddCookie(&http.Cookie{Name: "shelfd_token", Value: mintResp.Token})
	otherBookRec := httptest.NewRecorder()
	f.handler.ServeHTTP(otherBookRec, otherBookReq)
	if otherBookRec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 when using book1 media token on book2, got %d", otherBookRec.Code)
	}

	nonMediaReq := httptest.NewRequest(http.MethodGet, "/api/v1/books", nil)
	nonMediaReq.AddCookie(&http.Cookie{Name: "shelfd_token", Value: mintResp.Token})
	nonMediaRec := httptest.NewRecorder()
	f.handler.ServeHTTP(nonMediaRec, nonMediaReq)
	if nonMediaRec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 when using book media token on /api/v1/books, got %d", nonMediaRec.Code)
	}

	writeReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+book1.ID+"/bookmarks", strings.NewReader(`{"title":"p1","progress":0.5}`))
	writeReq.AddCookie(&http.Cookie{Name: "shelfd_token", Value: mintResp.Token})
	writeRec := httptest.NewRecorder()
	f.handler.ServeHTTP(writeRec, writeReq)
	if writeRec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 on write request with book media token, got %d", writeRec.Code)
	}

	authors, _ := f.repo.ListAuthors(context.Background())
	if len(authors) > 0 {
		authorPhotoDir := filepath.Join(f.libDir, "Beatrix Potter")
		_ = os.WriteFile(filepath.Join(authorPhotoDir, "author.png"), pngBytes, 0644)
		headAuthorReq := httptest.NewRequest(http.MethodHead, "/api/v1/authors/"+authors[0].ID+"/photo", nil)
		headAuthorReq.Header.Set("Authorization", "Bearer "+adminJWT)
		headAuthorRec := httptest.NewRecorder()
		f.handler.ServeHTTP(headAuthorRec, headAuthorReq)
		if headAuthorRec.Code != http.StatusOK || headAuthorRec.Body.Len() != 0 {
			t.Fatalf("expected 200 empty body on HEAD author photo, got %d len=%d", headAuthorRec.Code, headAuthorRec.Body.Len())
		}
	}

	if err := os.MkdirAll(filepath.Join(f.dataDir, "uploads"), 0755); err != nil {
		t.Fatalf("mkdir uploads: %v", err)
	}
	if err := os.WriteFile(filepath.Join(f.dataDir, "uploads", "job-head-1.cover"), pngBytes, 0644); err != nil {
		t.Fatalf("write job cover: %v", err)
	}
	headJobCoverReq := httptest.NewRequest(http.MethodHead, "/api/v1/books/upload/jobs/job-head-1/cover", nil)
	headJobCoverReq.Header.Set("Authorization", "Bearer "+adminJWT)
	headJobCoverRec := httptest.NewRecorder()
	f.handler.ServeHTTP(headJobCoverRec, headJobCoverReq)
	if headJobCoverRec.Code != http.StatusOK || headJobCoverRec.Body.Len() != 0 {
		t.Fatalf("expected 200 empty body on HEAD upload job cover, got %d len=%d", headJobCoverRec.Code, headJobCoverRec.Body.Len())
	}
}

func TestAPI_ForwardedHeadersAndRedactedAuthLogging(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	connReq := httptest.NewRequest(http.MethodGet, "/api/v1/server/connect-info", nil)
	connReq.Header.Set("X-Forwarded-Host", "shelfd.tailnet.ts.net, 10.0.0.2:8080")
	connReq.Header.Set("X-Forwarded-Proto", "https, http")
	connRec := httptest.NewRecorder()
	f.handler.ServeHTTP(connRec, connReq)
	if connRec.Code != http.StatusOK {
		t.Fatalf("connect-info failed: %d", connRec.Code)
	}
	var connResp api.ConnectInfoResponse
	_ = json.Unmarshal(connRec.Body.Bytes(), &connResp)
	decodedPayload, err := base64.StdEncoding.DecodeString(connResp.PairingPayload)
	if err != nil {
		t.Fatalf("decode pairing_payload: %v", err)
	}
	if !strings.Contains(string(decodedPayload), `"server":"https://shelfd.tailnet.ts.net"`) {
		t.Fatalf("expected first X-Forwarded-Host/Proto in pairing_payload, got %s", string(decodedPayload))
	}

	var logBuf bytes.Buffer
	logger := slog.New(slog.NewJSONHandler(&logBuf, nil))
	loggedHandler := api.RequestLoggerMiddleware(logger)(f.handler)

	secretLeakToken := "shelfd_supersecret_do_not_log_me"
	badReq := httptest.NewRequest(http.MethodGet, "/api/v1/books?token="+secretLeakToken, nil)
	badRec := httptest.NewRecorder()
	loggedHandler.ServeHTTP(badRec, badReq)
	if badRec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 for invalid query token, got %d", badRec.Code)
	}

	logOutput := logBuf.String()
	if strings.Contains(logOutput, secretLeakToken) {
		t.Fatalf("request logger leaked raw token in log output: %s", logOutput)
	}
	if !strings.Contains(logOutput, `"auth_source":"query"`) || !strings.Contains(logOutput, `"auth_error_reason":"invalid_token"`) {
		t.Fatalf("expected auth_source and auth_error_reason in 401 log output, got %s", logOutput)
	}
}






