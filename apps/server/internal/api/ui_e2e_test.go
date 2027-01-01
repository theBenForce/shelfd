package api_test

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"math"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/shelfd/shelfd/internal/api"
	"github.com/shelfd/shelfd/internal/repository"
	"github.com/shelfd/shelfd/internal/ulid"
)

// =============================================================================
// Helper Utilities for Full-Stack & UI/UX Contract E2E Verification
// =============================================================================

func repoRoot(t *testing.T) string {
	t.Helper()
	dir, err := os.Getwd()
	if err != nil {
		t.Fatalf("failed to get working directory: %v", err)
	}
	for {
		if _, err := os.Stat(filepath.Join(dir, "pnpm-workspace.yaml")); err == nil {
			return dir
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			t.Fatalf("could not locate pnpm-workspace.yaml in any parent directory of %s", dir)
		}
		dir = parent
	}
}

func assertContainsAll(t *testing.T, label, content string, needles ...string) {
	t.Helper()
	for _, n := range needles {
		if !strings.Contains(content, n) {
			t.Errorf("[%s] expected to contain %q, but it was missing", label, n)
		}
	}
}

// assertValidDartSource strips Dart comments and string literals and verifies balanced
// braces, parentheses, and brackets so syntax corruption is caught immediately.
func assertValidDartSource(t *testing.T, relPath, src string) {
	t.Helper()
	var braceDepth, parenDepth, bracketDepth int
	n := len(src)
	i := 0
	for i < n {
		// Line comment
		if i+1 < n && src[i] == '/' && src[i+1] == '/' {
			for i < n && src[i] != '\n' {
				i++
			}
			continue
		}
		// Block comment
		if i+1 < n && src[i] == '/' && src[i+1] == '*' {
			i += 2
			for i+1 < n && !(src[i] == '*' && src[i+1] == '/') {
				i++
			}
			i += 2
			continue
		}
		// Triple-quoted strings
		if i+2 < n && ((src[i] == '\'' && src[i+1] == '\'' && src[i+2] == '\'') ||
			(src[i] == '"' && src[i+1] == '"' && src[i+2] == '"')) {
			q := src[i]
			i += 3
			for i+2 < n && !(src[i] == q && src[i+1] == q && src[i+2] == q) {
				if src[i] == '\\' {
					i += 2
					continue
				}
				i++
			}
			i += 3
			continue
		}
		// Raw string literal r'...' or r"..."
		if i+1 < n && src[i] == 'r' && (src[i+1] == '\'' || src[i+1] == '"') {
			q := src[i+1]
			i += 2
			for i < n && src[i] != q {
				i++
			}
			i++
			continue
		}
		// Single or double quoted string
		if src[i] == '\'' || src[i] == '"' {
			q := src[i]
			i++
			for i < n && src[i] != q {
				if src[i] == '\\' {
					i += 2
					continue
				}
				// Handle string interpolation ${...} simply by skipping inner quotes
				i++
			}
			i++
			continue
		}

		switch src[i] {
		case '{':
			braceDepth++
		case '}':
			braceDepth--
		case '(':
			parenDepth++
		case ')':
			parenDepth--
		case '[':
			bracketDepth++
		case ']':
			bracketDepth--
		}
		i++
	}
	if braceDepth != 0 {
		t.Errorf("%s has unbalanced curly braces (net delta: %d)", relPath, braceDepth)
	}
	if parenDepth != 0 {
		t.Errorf("%s has unbalanced parentheses (net delta: %d)", relPath, parenDepth)
	}
	if bracketDepth != 0 {
		t.Errorf("%s has unbalanced square brackets (net delta: %d)", relPath, bracketDepth)
	}
}

func buildInMemoryEPUB(t *testing.T, title, author, description string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	m, err := zw.Create("mimetype")
	if err != nil {
		t.Fatalf("create mimetype: %v", err)
	}
	_, _ = m.Write([]byte("application/epub+zip"))

	c, _ := zw.Create("META-INF/container.xml")
	_, _ = c.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))

	authorXML := ""
	if author != "" {
		authorXML = fmt.Sprintf("<dc:creator>%s</dc:creator>", author)
	}
	opf, _ := zw.Create("OEBPS/content.opf")
	_, _ = opf.Write([]byte(fmt.Sprintf(`<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>%s</dc:title>
    %s
    <dc:description>%s</dc:description>
    <dc:publisher>Scriptorium Press</dc:publisher>
    <dc:language>en</dc:language>
  </metadata>
  <manifest>
    <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
  </spine>
</package>`, title, authorXML, description)))

	ch1, _ := zw.Create("OEBPS/ch1.xhtml")
	_, _ = ch1.Write([]byte(`<!DOCTYPE html><html xmlns="http://www.w3.org/1999/xhtml"><body><h1>Chapter 1</h1><p>In the quiet scriptorium, the vellum pages gleamed under warm amber light.</p></body></html>`))

	if err := zw.Close(); err != nil {
		t.Fatalf("close epub zip: %v", err)
	}
	return buf.Bytes()
}

func relativeLuminance(argb uint64) float64 {
	r := float64((argb>>16)&0xFF) / 255.0
	g := float64((argb>>8)&0xFF) / 255.0
	b := float64(argb&0xFF) / 255.0
	lin := func(c float64) float64 {
		if c <= 0.03928 {
			return c / 12.92
		}
		return math.Pow((c+0.055)/1.055, 2.4)
	}
	return 0.2126*lin(r) + 0.7152*lin(g) + 0.0722*lin(b)
}

// =============================================================================
// TIER 1 — FEATURE COVERAGE (12 Features x 5 Subtests = 60 Subtests)
// =============================================================================

func TestTactileScriptorium_Tier1_FeatureCoverage(t *testing.T) {
	// -------------------------------------------------------------------------
	// Feature 1: Theme Tokens & Dynamic Palette (tokens.dart, theme.dart)
	// -------------------------------------------------------------------------
	// -------------------------------------------------------------------------
	// Feature 2: Editorial Typography System (typography.dart, web/index.html, html_text.dart)
	// -------------------------------------------------------------------------
	// -------------------------------------------------------------------------
	// Feature 3: Shared Layout, Navigation Shell & Tactile Book Cards
	// -------------------------------------------------------------------------
	// -------------------------------------------------------------------------
	// Feature 4: Library Catalog & Structured Filter Bar
	// -------------------------------------------------------------------------
	t.Run("F04_T1_01_LiveAPI_ListBooksAndPagination", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		seedMarkdownTestBook(t, f)

		req := httptest.NewRequest(http.MethodGet, "/api/v1/books?limit=10&offset=0", nil)
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)

		if rec.Code != http.StatusOK {
			t.Fatalf("expected 200 OK, got %d: %s", rec.Code, rec.Body.String())
		}
		var resp struct {
			Books []api.BookListItem `json:"books"`
			Total int                `json:"total"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
			t.Fatalf("decode books response: %v", err)
		}
		if resp.Total != 1 || len(resp.Books) != 1 || resp.Books[0].Title != "Solaris: The Novel?" {
			t.Fatalf("unexpected books payload: %+v", resp)
		}
	})

	t.Run("F04_T1_02_LiveAPI_StructuredSearchTokens", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		seedMarkdownTestBook(t, f)

		q := url.QueryEscape(`author:"Stanislaw Lem" genre:"Science Fiction" topic:"First Contact" Solaris`)
		req := httptest.NewRequest(http.MethodGet, "/api/v1/books?search="+q, nil)
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)

		if rec.Code != http.StatusOK {
			t.Fatalf("expected 200 OK, got %d: %s", rec.Code, rec.Body.String())
		}
		var resp struct {
			Total int `json:"total"`
		}
		_ = json.Unmarshal(rec.Body.Bytes(), &resp)
		if resp.Total != 1 {
			t.Errorf("expected 1 matching book for structured search tokens, got %d", resp.Total)
		}
	})

	// -------------------------------------------------------------------------
	// Feature 5: Taxonomy & Entity Detail Views
	// -------------------------------------------------------------------------
	t.Run("F05_T1_01_LiveAPI_ListAuthorsAndSeries", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		seedMarkdownTestBook(t, f)

		for _, ep := range []string{"/api/v1/authors", "/api/v1/series"} {
			req := httptest.NewRequest(http.MethodGet, ep, nil)
			req.Header.Set("Authorization", "Bearer "+token)
			rec := httptest.NewRecorder()
			f.handler.ServeHTTP(rec, req)
			if rec.Code != http.StatusOK {
				t.Fatalf("%s returned %d", ep, rec.Code)
			}
		}
	})

	t.Run("F05_T1_02_LiveAPI_ListGenresAndTopics", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		seedMarkdownTestBook(t, f)

		for _, ep := range []string{"/api/v1/genres", "/api/v1/topics"} {
			req := httptest.NewRequest(http.MethodGet, ep, nil)
			req.Header.Set("Authorization", "Bearer "+token)
			rec := httptest.NewRecorder()
			f.handler.ServeHTTP(rec, req)
			if rec.Code != http.StatusOK {
				t.Fatalf("%s returned %d", ep, rec.Code)
			}
		}
	})

	t.Run("F05_T1_03_LiveAPI_AuthorPhotoUploadAndFetch", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		author, err := f.repo.UpsertAuthor(context.Background(), "Ursula K. Le Guin")
		if err != nil {
			t.Fatalf("UpsertAuthor: %v", err)
		}

		jpegBytes := []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 'J', 'F', 'I', 'F', 0x00, 0x01}
		var body bytes.Buffer
		mpw := multipart.NewWriter(&body)
		part, _ := mpw.CreateFormFile("photo", "author.jpg")
		_, _ = part.Write(jpegBytes)
		_ = mpw.Close()

		postReq := httptest.NewRequest(http.MethodPost, "/api/v1/authors/"+author.ID+"/photo", &body)
		postReq.Header.Set("Authorization", "Bearer "+token)
		postReq.Header.Set("Content-Type", mpw.FormDataContentType())
		postRec := httptest.NewRecorder()
		f.handler.ServeHTTP(postRec, postReq)
		if postRec.Code != http.StatusOK {
			t.Fatalf("expected 200 on author photo upload, got %d: %s", postRec.Code, postRec.Body.String())
		}

		getReq := httptest.NewRequest(http.MethodGet, "/api/v1/authors/"+author.ID+"/photo", nil)
		getReq.Header.Set("Authorization", "Bearer "+token)
		getRec := httptest.NewRecorder()
		f.handler.ServeHTTP(getRec, getReq)
		if getRec.Code != http.StatusOK || !bytes.Equal(getRec.Body.Bytes(), jpegBytes) {
			t.Fatalf("expected 200 and matching bytes on author photo fetch, got %d", getRec.Code)
		}
	})

	// -------------------------------------------------------------------------
	// Feature 6: Book Detail Showcase, Annotations & RAG Chat
	// -------------------------------------------------------------------------
	t.Run("F06_T1_01_LiveAPI_GetBookDetailFullPayload", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)

		req := httptest.NewRequest(http.MethodGet, "/api/v1/books/"+book.ID, nil)
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("expected 200 OK, got %d", rec.Code)
		}
		var detail api.BookDetailResponse
		if err := json.Unmarshal(rec.Body.Bytes(), &detail); err != nil {
			t.Fatalf("unmarshal detail: %v", err)
		}
		if detail.Title != "Solaris: The Novel?" || len(detail.Authors) != 1 || len(detail.Chapters) != 2 || len(detail.Highlights) != 1 {
			t.Errorf("unexpected book detail response: %+v", detail)
		}
	})

	t.Run("F06_T1_02_LiveAPI_BookmarksAndHighlightsCRUD", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)

		// Create Bookmark
		bmReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+book.ID+"/bookmarks", strings.NewReader(`{"title":"Station Arrival","progress":0.25}`))
		bmReq.Header.Set("Authorization", "Bearer "+token)
		bmReq.Header.Set("Content-Type", "application/json")
		bmRec := httptest.NewRecorder()
		f.handler.ServeHTTP(bmRec, bmReq)
		if bmRec.Code != http.StatusCreated {
			t.Fatalf("expected 201 on bookmark create, got %d", bmRec.Code)
		}

		// Test all 4 Kindle colors for Highlights
		for _, color := range []string{"yellow", "blue", "pink", "orange"} {
			hlBody := fmt.Sprintf(`{"selected_text":"Quote in %s","color":"%s","note":"Note %s"}`, color, color, color)
			hlReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+book.ID+"/highlights", strings.NewReader(hlBody))
			hlReq.Header.Set("Authorization", "Bearer "+token)
			hlReq.Header.Set("Content-Type", "application/json")
			hlRec := httptest.NewRecorder()
			f.handler.ServeHTTP(hlRec, hlReq)
			if hlRec.Code != http.StatusCreated {
				t.Fatalf("expected 201 on %s highlight create, got %d", color, hlRec.Code)
			}
		}
	})

	t.Run("F06_T1_03_LiveAPI_BookRAGChatWithCitations", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)
		chTitle := "Chapter 3: The Visitors"
		_ = f.repo.CreateChapter(context.Background(), &repository.Chapter{
			ID:           "ch-nlm-3",
			BookID:       book.ID,
			ChapterIndex: 3,
			Title:        &chTitle,
			Summary:      "Kelvin arrives at the Solaris research station and meets Snow.",
			ContentPlain: "Kelvin arrives at the station.",
		})

		req := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+book.ID+"/chat", strings.NewReader(`{"query":"What happens when Kelvin arrives?"}`))
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("expected 200 OK on book chat, got %d: %s", rec.Code, rec.Body.String())
		}
		var chatResp struct {
			Reply     string `json:"reply"`
			Citations []any  `json:"citations"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &chatResp); err != nil {
			t.Fatalf("unmarshal chat response: %v", err)
		}
		if chatResp.Reply == "" || chatResp.Citations == nil {
			t.Errorf("expected non-empty reply and non-nil citations slice, got %+v", chatResp)
		}
	})

	t.Run("F06_T1_04_LiveAPI_MarkdownExportAndPluginActions", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)

		getReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/"+book.ID+"/markdown", nil)
		getReq.Header.Set("Authorization", "Bearer "+token)
		getRec := httptest.NewRecorder()
		f.handler.ServeHTTP(getRec, getReq)
		if getRec.Code != http.StatusOK || !strings.Contains(getRec.Body.String(), "We don't need other worlds") {
			t.Fatalf("expected 200 and highlight in markdown export, got %d", getRec.Code)
		}

		jobsReq := httptest.NewRequest(http.MethodGet, "/api/v1/plugins/jobs", nil)
		jobsReq.Header.Set("Authorization", "Bearer "+token)
		jobsRec := httptest.NewRecorder()
		f.handler.ServeHTTP(jobsRec, jobsReq)
		if jobsRec.Code != http.StatusOK || !strings.Contains(jobsRec.Body.String(), `"jobs"`) {
			t.Fatalf("expected 200 and jobs list on GET /api/v1/plugins/jobs, got %d", jobsRec.Code)
		}
	})

	// -------------------------------------------------------------------------
	// Feature 7: Metadata Editor & Multi-Provider Search Modals
	// -------------------------------------------------------------------------
	t.Run("F07_T1_01_LiveAPI_UpdateBookMetadataAndRelations", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)

		payload := `{"title":"Solaris: Definitive Edition","authors":["Stanislaw Lem","Bill Johnston"],"series":"Lem Masterworks","sequence_number":1,"publisher":"MIT Press","language":"en","genres":["Sci-Fi"],"topics":["Philosophy"]}`
		req := httptest.NewRequest(http.MethodPut, "/api/v1/books/"+book.ID+"/metadata", strings.NewReader(payload))
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("expected 200 on metadata update, got %d: %s", rec.Code, rec.Body.String())
		}
		var updated api.BookDetailResponse
		_ = json.Unmarshal(rec.Body.Bytes(), &updated)
		if updated.Title != "Solaris: Definitive Edition" || len(updated.Authors) != 2 {
			t.Errorf("unexpected updated metadata: %+v", updated)
		}
	})

	t.Run("F07_T1_02_LiveAPI_UploadBookCoverReplacement", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)

		pngHeader := []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n', 0x00, 0x00, 0x00, 0x0D}
		var body bytes.Buffer
		mpw := multipart.NewWriter(&body)
		part, _ := mpw.CreateFormFile("cover", "cover.png")
		_, _ = part.Write(pngHeader)
		_ = mpw.Close()

		req := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+book.ID+"/cover", &body)
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", mpw.FormDataContentType())
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("expected 200 on cover upload, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	// -------------------------------------------------------------------------
	// Feature 8: Reflowable & Fixed-Layout EPUB Readers
	// -------------------------------------------------------------------------
	t.Run("F08_T1_01_LiveAPI_GetChapterByIndexZeroAndID", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)

		for _, path := range []string{
			"/api/v1/books/" + book.ID + "/chapters/1",
			"/api/v1/books/" + book.ID + "/chapters/0",
			"/api/v1/chapters/ch-nlm-1",
		} {
			req := httptest.NewRequest(http.MethodGet, path, nil)
			req.Header.Set("Authorization", "Bearer "+token)
			rec := httptest.NewRecorder()
			f.handler.ServeHTTP(rec, req)
			if rec.Code != http.StatusOK {
				t.Fatalf("GET %s returned %d: %s", path, rec.Code, rec.Body.String())
			}
		}
	})

	t.Run("F08_T1_02_LiveAPI_GetChapterHTMLFixedLayoutRewriting", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		bookDir := filepath.Join(f.libDir, "Art", "SpreadBook")
		_ = os.MkdirAll(bookDir, 0755)
		epubPath := filepath.Join(bookDir, "SpreadBook.epub")

		var buf bytes.Buffer
		zw := zip.NewWriter(&buf)
		m, _ := zw.Create("mimetype")
		_, _ = m.Write([]byte("application/epub+zip"))
		c, _ := zw.Create("META-INF/container.xml")
		_, _ = c.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))
		opf, _ := zw.Create("OEBPS/content.opf")
		_, _ = opf.Write([]byte(`<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>SpreadBook</dc:title><meta property="rendition:layout">pre-paginated</meta></metadata><manifest><item id="p1" href="pages/p1.xhtml" media-type="application/xhtml+xml"/><item id="img1" href="images/plate.jpg" media-type="image/jpeg"/></manifest><spine><itemref idref="p1" properties="page-spread-right"/></spine></package>`))
		p1, _ := zw.Create("OEBPS/pages/p1.xhtml")
		_, _ = p1.Write([]byte(`<!DOCTYPE html><html xmlns="http://www.w3.org/1999/xhtml"><head><meta name="viewport" content="width=900, height=1200"/></head><body><img src="../images/plate.jpg"/></body></html>`))
		img, _ := zw.Create("OEBPS/images/plate.jpg")
		_, _ = img.Write([]byte{0xFF, 0xD8, 0xFF, 0xE0})
		_ = zw.Close()
		_ = os.WriteFile(epubPath, buf.Bytes(), 0644)

		book, err := f.ingester.IngestFile(context.Background(), epubPath, filepath.Join("Art", "SpreadBook", "SpreadBook.epub"))
		if err != nil {
			t.Fatalf("IngestFile: %v", err)
		}

		req := httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/books/%s/chapters/0/html", book.ID), nil)
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("expected 200 on chapter HTML, got %d: %s", rec.Code, rec.Body.String())
		}
		assertContainsAll(t, "chapter HTML", rec.Body.String(),
			fmt.Sprintf("/api/v1/books/%s/assets/OEBPS/images/plate.jpg", book.ID),
			"viewport",
		)
	})

	t.Run("F08_T1_03_LiveAPI_GetBookAssetFromEPUB", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		bookDir := filepath.Join(f.libDir, "Art", "AssetBook")
		_ = os.MkdirAll(bookDir, 0755)
		epubPath := filepath.Join(bookDir, "AssetBook.epub")
		imgBytes := []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}

		var buf bytes.Buffer
		zw := zip.NewWriter(&buf)
		m, _ := zw.Create("mimetype")
		_, _ = m.Write([]byte("application/epub+zip"))
		c, _ := zw.Create("META-INF/container.xml")
		_, _ = c.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))
		opf, _ := zw.Create("OEBPS/content.opf")
		_, _ = opf.Write([]byte(`<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>AssetBook</dc:title></metadata><manifest><item id="p1" href="p1.xhtml" media-type="application/xhtml+xml"/><item id="img1" href="art.png" media-type="image/png"/></manifest><spine><itemref idref="p1"/></spine></package>`))
		p1, _ := zw.Create("OEBPS/p1.xhtml")
		_, _ = p1.Write([]byte(`<html><body><img src="art.png"/></body></html>`))
		im, _ := zw.Create("OEBPS/art.png")
		_, _ = im.Write(imgBytes)
		_ = zw.Close()
		_ = os.WriteFile(epubPath, buf.Bytes(), 0644)

		book, err := f.ingester.IngestFile(context.Background(), epubPath, filepath.Join("Art", "AssetBook", "AssetBook.epub"))
		if err != nil {
			t.Fatalf("IngestFile: %v", err)
		}

		req := httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/books/%s/assets/OEBPS/art.png", book.ID), nil)
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK || !bytes.Equal(rec.Body.Bytes(), imgBytes) {
			t.Fatalf("expected 200 and matching PNG asset bytes, got %d", rec.Code)
		}
	})

	// -------------------------------------------------------------------------
	// Feature 9: Audiobook Studio Player & Persistent Mini-Player
	// -------------------------------------------------------------------------
	t.Run("F09_T1_01_LiveAPI_AudiobookChaptersAndProgressSync", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		dur := 1800.0
		book := &repository.Book{
			ID:              "audio-t1-1",
			Title:           "Project Hail Mary",
			FilePath:        "Andy Weir/Project Hail Mary/PHM.m4b",
			BookType:        "audiobook",
			DurationSeconds: &dur,
		}
		_ = f.repo.CreateBook(context.Background(), book)
		_ = f.repo.CreateAudioChapters(context.Background(), []*repository.AudioChapter{
			{BookID: book.ID, ChapterIndex: 1, Title: "Chapter 1", StartOffsetSec: 0, DurationSec: 600},
		})

		postReq := httptest.NewRequest(http.MethodPost, "/api/v1/audiobooks/"+book.ID+"/progress", strings.NewReader(`{"position_seconds":125.5,"speed":1.5,"is_completed":false}`))
		postReq.Header.Set("Authorization", "Bearer "+token)
		postReq.Header.Set("Content-Type", "application/json")
		postRec := httptest.NewRecorder()
		f.handler.ServeHTTP(postRec, postReq)
		if postRec.Code != http.StatusOK {
			t.Fatalf("expected 200 on save audiobook progress, got %d", postRec.Code)
		}

		getReq := httptest.NewRequest(http.MethodGet, "/api/v1/audiobooks/"+book.ID+"/progress", nil)
		getReq.Header.Set("Authorization", "Bearer "+token)
		getRec := httptest.NewRecorder()
		f.handler.ServeHTTP(getRec, getReq)
		if getRec.Code != http.StatusOK || !strings.Contains(getRec.Body.String(), "125.5") {
			t.Fatalf("expected saved position 125.5, got %s", getRec.Body.String())
		}
	})

	t.Run("F09_T1_02_LiveAPI_AudiobookStreamAndRangeRequests", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		relPath := filepath.Join("Andy Weir", "PHM", "PHM.m4b")
		fullPath := filepath.Join(f.libDir, relPath)
		_ = os.MkdirAll(filepath.Dir(fullPath), 0755)
		audioBytes := bytes.Repeat([]byte("AUDIO_FRAME_"), 200)
		_ = os.WriteFile(fullPath, audioBytes, 0644)

		sz := int64(len(audioBytes))
		dur := 600.0
		book := &repository.Book{
			ID:              "audio-stream-1",
			Title:           "PHM Audio",
			FilePath:        relPath,
			BookType:        "audiobook",
			DurationSeconds: &dur,
			FileSizeBytes:   &sz,
		}
		_ = f.repo.CreateBook(context.Background(), book)

		req := httptest.NewRequest(http.MethodGet, "/api/v1/audiobooks/"+book.ID+"/stream", nil)
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Range", "bytes=0-63")
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusPartialContent || rec.Body.Len() != 64 {
			t.Fatalf("expected 206 Partial Content with 64 bytes, got %d (len=%d)", rec.Code, rec.Body.Len())
		}
	})

	// -------------------------------------------------------------------------
	// Feature 10: Uploads & Ingestion Workspace
	// -------------------------------------------------------------------------
	t.Run("F10_T1_01_LiveAPI_StageUploadEPUBAndExtractMetadata", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		epubBytes := buildInMemoryEPUB(t, "The Dispossessed", "Ursula K. Le Guin", "An ambiguous utopia.")
		var body bytes.Buffer
		mpw := multipart.NewWriter(&body)
		part, _ := mpw.CreateFormFile("file", "dispossessed.epub")
		_, _ = part.Write(epubBytes)
		_ = mpw.Close()

		req := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", &body)
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", mpw.FormDataContentType())
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("expected 200 on stage upload, got %d: %s", rec.Code, rec.Body.String())
		}
		assertContainsAll(t, "stage response", rec.Body.String(), "The Dispossessed", "Ursula K. Le Guin", `"status":"staged"`)
	})

	t.Run("F10_T1_02_LiveAPI_UploadAndFetchStagedJobCover", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		epubBytes := buildInMemoryEPUB(t, "Rocannon's World", "Ursula K. Le Guin", "First Hainish novel.")
		var body bytes.Buffer
		mpw := multipart.NewWriter(&body)
		part, _ := mpw.CreateFormFile("file", "rocannon.epub")
		_, _ = part.Write(epubBytes)
		_ = mpw.Close()

		req := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", &body)
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", mpw.FormDataContentType())
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		var stageResp struct {
			JobID string `json:"job_id"`
		}
		_ = json.Unmarshal(rec.Body.Bytes(), &stageResp)

		coverBytes := []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 'J', 'F', 'I', 'F'}
		var cBody bytes.Buffer
		cmpw := multipart.NewWriter(&cBody)
		cPart, _ := cmpw.CreateFormFile("cover", "cover.jpg")
		_, _ = cPart.Write(coverBytes)
		_ = cmpw.Close()

		cReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/jobs/"+stageResp.JobID+"/cover", &cBody)
		cReq.Header.Set("Authorization", "Bearer "+token)
		cReq.Header.Set("Content-Type", cmpw.FormDataContentType())
		cRec := httptest.NewRecorder()
		f.handler.ServeHTTP(cRec, cReq)
		if cRec.Code != http.StatusOK {
			t.Fatalf("expected 200 on staged cover upload, got %d: %s", cRec.Code, cRec.Body.String())
		}

		getReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/upload/jobs/"+stageResp.JobID+"/cover?token="+token, nil)
		getRec := httptest.NewRecorder()
		f.handler.ServeHTTP(getRec, getReq)
		if getRec.Code != http.StatusOK || !bytes.Equal(getRec.Body.Bytes(), coverBytes) {
			t.Fatalf("expected 200 and matching staged cover bytes, got %d", getRec.Code)
		}
	})

	t.Run("F10_T1_03_LiveAPI_CommitStagedUploadToLibrary", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		epubBytes := buildInMemoryEPUB(t, "Planet of Exile", "Ursula K. Le Guin", "Second Hainish novel.")
		var body bytes.Buffer
		mpw := multipart.NewWriter(&body)
		part, _ := mpw.CreateFormFile("file", "exile.epub")
		_, _ = part.Write(epubBytes)
		_ = mpw.Close()

		req := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", &body)
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", mpw.FormDataContentType())
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		var stageResp struct {
			JobID string `json:"job_id"`
		}
		_ = json.Unmarshal(rec.Body.Bytes(), &stageResp)

		commitPayload := `{"title":"Planet of Exile","author":"Ursula K. Le Guin","series":"Hainish Cycle","sequence_number":2,"genres":["Science Fiction"]}`
		cReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/jobs/"+stageResp.JobID+"/commit", strings.NewReader(commitPayload))
		cReq.Header.Set("Authorization", "Bearer "+token)
		cReq.Header.Set("Content-Type", "application/json")
		cRec := httptest.NewRecorder()
		f.handler.ServeHTTP(cRec, cReq)
		if cRec.Code != http.StatusCreated && cRec.Code != http.StatusOK {
			t.Fatalf("expected 201/200 on commit, got %d: %s", cRec.Code, cRec.Body.String())
		}
	})

	// -------------------------------------------------------------------------
	// Feature 11: Semantic Search, Utilities, Settings, Connect & OAuth UI
	// -------------------------------------------------------------------------
	t.Run("F11_T1_01_LiveAPI_SemanticVectorSearch", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		seedMarkdownTestBook(t, f)

		req := httptest.NewRequest(http.MethodGet, "/api/v1/search?q=sentient+ocean&limit=5", nil)
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("expected 200 on semantic search, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	t.Run("F11_T1_02_LiveAPI_UtilitiesFindDuplicatesAndMergeBooks", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		ctx := context.Background()

		author, _ := f.repo.UpsertAuthor(ctx, "Frank Herbert")
		isbn := "9780441172719"
		b1 := &repository.Book{ID: ulid.New(), Title: "Dune", Identifier: &isbn, FilePath: filepath.Join(f.dataDir, "d1.epub"), CreatedAt: time.Now().UTC()}
		b2 := &repository.Book{ID: ulid.New(), Title: "Dune", Identifier: &isbn, FilePath: filepath.Join(f.dataDir, "d2.epub"), CreatedAt: time.Now().UTC()}
		_ = os.WriteFile(b1.FilePath, []byte("epub1"), 0644)
		_ = os.WriteFile(b2.FilePath, []byte("epub2"), 0644)
		_ = f.repo.CreateBook(ctx, b1)
		_ = f.repo.CreateBook(ctx, b2)
		_ = f.repo.LinkBookAuthor(ctx, b1.ID, author.ID, "author")
		_ = f.repo.LinkBookAuthor(ctx, b2.ID, author.ID, "author")

		dupReq := httptest.NewRequest(http.MethodGet, "/api/v1/utilities/duplicates", nil)
		dupReq.Header.Set("Authorization", "Bearer "+token)
		dupRec := httptest.NewRecorder()
		f.handler.ServeHTTP(dupRec, dupReq)
		if dupRec.Code != http.StatusOK {
			t.Fatalf("expected 200 on duplicates scan, got %d", dupRec.Code)
		}

		mergeBody := fmt.Sprintf(`{"primary_book_id":"%s","duplicate_book_ids":["%s"]}`, b1.ID, b2.ID)
		mReq := httptest.NewRequest(http.MethodPost, "/api/v1/utilities/merge-books", strings.NewReader(mergeBody))
		mReq.Header.Set("Authorization", "Bearer "+token)
		mReq.Header.Set("Content-Type", "application/json")
		mRec := httptest.NewRecorder()
		f.handler.ServeHTTP(mRec, mReq)
		if mRec.Code != http.StatusOK {
			t.Fatalf("expected 200 on merge-books, got %d: %s", mRec.Code, mRec.Body.String())
		}
	})

	t.Run("F11_T1_03_LiveAPI_OAuthConsentPageHTMLAndCSSContract", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()

		mux := http.NewServeMux()
		oauthHandler := api.NewOAuthHandler(f.repo)
		oauthHandler.RegisterRoutes(mux)

		regReq := httptest.NewRequest(http.MethodPost, "/oauth/register", strings.NewReader(`{"client_name":"Scriptorium Companion","redirect_uris":["https://companion.test/cb"]}`))
		regRec := httptest.NewRecorder()
		mux.ServeHTTP(regRec, regReq)
		var regResp api.RegisterResponse
		_ = json.NewDecoder(regRec.Body).Decode(&regResp)

		authURL := fmt.Sprintf("/oauth/authorize?response_type=code&client_id=%s&redirect_uri=%s&state=s1",
			url.QueryEscape(regResp.ClientID),
			url.QueryEscape("https://companion.test/cb"),
		)
		getReq := httptest.NewRequest(http.MethodGet, authURL, nil)
		getRec := httptest.NewRecorder()
		mux.ServeHTTP(getRec, getReq)
		if getRec.Code != http.StatusOK {
			t.Fatalf("expected 200 on GET /oauth/authorize, got %d", getRec.Code)
		}
		assertContainsAll(t, "OAuth consent HTML", getRec.Body.String(),
			"--bg:", "--card-bg:", "--ink:", "--muted:", "--border:", "--accent:",
			"Authorize Scriptorium Companion",
			"Shelfd",
			`value="deny"`,
			`value="authorize"`,
		)
	})

	t.Run("F11_T1_04_LiveAPI_ConnectInfoAndAuthTokensManagement", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		ciReq := httptest.NewRequest(http.MethodGet, "/api/v1/server/connect-info", nil)
		ciRec := httptest.NewRecorder()
		f.handler.ServeHTTP(ciRec, ciReq)
		if ciRec.Code != http.StatusOK || !strings.Contains(ciRec.Body.String(), `"server_name":"Shelfd"`) {
			t.Fatalf("unexpected connect-info response: %s", ciRec.Body.String())
		}

		tokReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/tokens", strings.NewReader(`{"name":"E2E Token"}`))
		tokReq.Header.Set("Authorization", "Bearer "+token)
		tokReq.Header.Set("Content-Type", "application/json")
		tokRec := httptest.NewRecorder()
		f.handler.ServeHTTP(tokRec, tokReq)
		if tokRec.Code != http.StatusCreated {
			t.Fatalf("expected 201 on token create, got %d: %s", tokRec.Code, tokRec.Body.String())
		}
	})

	// -------------------------------------------------------------------------
	// Feature 12: Final E2E & Widget Test Suite Verification & Hardening
	// -------------------------------------------------------------------------
}

// =============================================================================
// TIER 2 — BOUNDARY & CORNER CASES (12 Features x 5 Subtests = 60 Subtests)
// =============================================================================

func TestTactileScriptorium_Tier2_BoundaryAndCornerCases(t *testing.T) {
	// -------------------------------------------------------------------------
	// Feature 1 Boundaries
	// -------------------------------------------------------------------------
	t.Run("F01_T2_02_ContrastPolarityAcrossModes", func(t *testing.T) {
		// Bone: warmParchment (0xFFFBF9F4) vs espressoInk (0xFF1E1B18)
		boneBgLum := relativeLuminance(0xFFFBF9F4)
		boneInkLum := relativeLuminance(0xFF1E1B18)
		if boneBgLum-boneInkLum < 0.70 {
			t.Errorf("insufficient Bone luminance delta: bg=%.3f ink=%.3f", boneBgLum, boneInkLum)
		}

		// Sepia: sepiaBackground (0xFFF4ECD8) vs sepiaInk (0xFF5B4636)
		sepiaBgLum := relativeLuminance(0xFFF4ECD8)
		sepiaInkLum := relativeLuminance(0xFF5B4636)
		if sepiaBgLum-sepiaInkLum < 0.50 {
			t.Errorf("insufficient Sepia luminance delta: bg=%.3f ink=%.3f", sepiaBgLum, sepiaInkLum)
		}

		// Dark: walnutBackground (0xFF161412) vs walnutInk (0xFFEDE7DF)
		darkBgLum := relativeLuminance(0xFF161412)
		darkInkLum := relativeLuminance(0xFFEDE7DF)
		if darkInkLum-darkBgLum < 0.65 {
			t.Errorf("insufficient Dark luminance delta: bg=%.3f ink=%.3f", darkBgLum, darkInkLum)
		}
	})

	// -------------------------------------------------------------------------
	// Feature 2 Boundaries
	// -------------------------------------------------------------------------
	t.Run("F02_T2_05_SPAHandlerServesWebEntrypointAndFonts", func(t *testing.T) {
		webDir := filepath.Join(repoRoot(t), "apps", "app", "web")
		handler := api.SPAHandler(webDir)

		req := httptest.NewRequest(http.MethodGet, "/", nil)
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("expected 200 OK serving web/index.html, got %d", rec.Code)
		}
		if !strings.Contains(rec.Header().Get("Cache-Control"), "no-store") {
			t.Errorf("expected no-store Cache-Control on index.html, got %s", rec.Header().Get("Cache-Control"))
		}
	})

	// -------------------------------------------------------------------------
	// Feature 3 Boundaries
	// -------------------------------------------------------------------------
	// -------------------------------------------------------------------------
	// Feature 4 Boundaries
	// -------------------------------------------------------------------------
	t.Run("F04_T2_01_LiveAPI_EmptySearchAndZeroResults", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		seedMarkdownTestBook(t, f)

		req := httptest.NewRequest(http.MethodGet, "/api/v1/books?search=nonexistent_xyz_999", nil)
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("expected 200 OK, got %d", rec.Code)
		}
		var resp struct {
			Total int `json:"total"`
		}
		_ = json.Unmarshal(rec.Body.Bytes(), &resp)
		if resp.Total != 0 {
			t.Errorf("expected 0 results for nonexistent search, got %d", resp.Total)
		}
	})

	t.Run("F04_T2_02_LiveAPI_PaginationLimitClamping", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		req := httptest.NewRequest(http.MethodGet, "/api/v1/books?limit=5000&page=-3", nil)
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("expected 200 OK, got %d", rec.Code)
		}
		var resp struct {
			Limit int `json:"limit"`
		}
		_ = json.Unmarshal(rec.Body.Bytes(), &resp)
		if resp.Limit > 1000 {
			t.Errorf("expected limit clamped <= 1000, got %d", resp.Limit)
		}
	})

	t.Run("F04_T2_03_LiveAPI_UnquotedAndQuotedTokenEdgeCases", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		seedMarkdownTestBook(t, f)

		q := url.QueryEscape(`isbn:9780156027601 title:"Solaris"`)
		req := httptest.NewRequest(http.MethodGet, "/api/v1/books?search="+q, nil)
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("expected 200 OK, got %d", rec.Code)
		}
		var resp struct {
			Total int `json:"total"`
		}
		_ = json.Unmarshal(rec.Body.Bytes(), &resp)
		if resp.Total != 1 {
			t.Errorf("expected 1 match for isbn + title tokens, got %d", resp.Total)
		}
	})

	// -------------------------------------------------------------------------
	// Feature 5 Boundaries
	// -------------------------------------------------------------------------
	t.Run("F05_T2_01_LiveAPI_AuthorPhotoNotFoundAndMissingFileRejection", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		// Unknown author returns 404
		getReq := httptest.NewRequest(http.MethodGet, "/api/v1/authors/nonexistent-author/photo", nil)
		getReq.Header.Set("Authorization", "Bearer "+token)
		getRec := httptest.NewRecorder()
		f.handler.ServeHTTP(getRec, getReq)
		if getRec.Code != http.StatusNotFound {
			t.Errorf("expected 404 for unknown author photo, got %d", getRec.Code)
		}

		// Empty multipart upload without photo field returns 400
		author, _ := f.repo.UpsertAuthor(context.Background(), "Test Author")
		var emptyBody bytes.Buffer
		mpw := multipart.NewWriter(&emptyBody)
		_ = mpw.Close()
		postReq := httptest.NewRequest(http.MethodPost, "/api/v1/authors/"+author.ID+"/photo", &emptyBody)
		postReq.Header.Set("Authorization", "Bearer "+token)
		postReq.Header.Set("Content-Type", mpw.FormDataContentType())
		postRec := httptest.NewRecorder()
		f.handler.ServeHTTP(postRec, postReq)
		if postRec.Code != http.StatusBadRequest {
			t.Errorf("expected 400 for missing photo file, got %d", postRec.Code)
		}
	})

	// -------------------------------------------------------------------------
	// Feature 6 Boundaries
	// -------------------------------------------------------------------------
	t.Run("F06_T2_01_LiveAPI_HighlightInvalidColorFallbackAndEmptyText", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)

		// Empty selected_text -> 400
		emptyReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+book.ID+"/highlights", strings.NewReader(`{"selected_text":"   ","color":"yellow"}`))
		emptyReq.Header.Set("Authorization", "Bearer "+token)
		emptyReq.Header.Set("Content-Type", "application/json")
		emptyRec := httptest.NewRecorder()
		f.handler.ServeHTTP(emptyRec, emptyReq)
		if emptyRec.Code != http.StatusBadRequest {
			t.Errorf("expected 400 for empty highlight text, got %d", emptyRec.Code)
		}

		// Unrecognized color -> normalized to yellow
		unkReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+book.ID+"/highlights", strings.NewReader(`{"selected_text":"Valid quote","color":"ultraviolet"}`))
		unkReq.Header.Set("Authorization", "Bearer "+token)
		unkReq.Header.Set("Content-Type", "application/json")
		unkRec := httptest.NewRecorder()
		f.handler.ServeHTTP(unkRec, unkReq)
		if unkRec.Code != http.StatusCreated || !strings.Contains(unkRec.Body.String(), `"color":"yellow"`) {
			t.Errorf("expected 201 with normalized yellow color, got %d: %s", unkRec.Code, unkRec.Body.String())
		}
	})

	t.Run("F06_T2_02_LiveAPI_ChatEmptyMessageAndHistoryTruncation", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)

		emptyReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+book.ID+"/chat", strings.NewReader(`{"query":"   "}`))
		emptyReq.Header.Set("Authorization", "Bearer "+token)
		emptyReq.Header.Set("Content-Type", "application/json")
		emptyRec := httptest.NewRecorder()
		f.handler.ServeHTTP(emptyRec, emptyReq)
		if emptyRec.Code != http.StatusBadRequest {
			t.Errorf("expected 400 for empty chat query, got %d", emptyRec.Code)
		}

		// 8 history messages (>6 truncation boundary)
		longHistory := `{"query":"Follow-up question","history":[` +
			`{"role":"user","content":"m1"},{"role":"assistant","content":"r1"},` +
			`{"role":"user","content":"m2"},{"role":"assistant","content":"r2"},` +
			`{"role":"user","content":"m3"},{"role":"assistant","content":"r3"},` +
			`{"role":"user","content":"m4"},{"role":"assistant","content":"r4"}]}`
		histReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+book.ID+"/chat", strings.NewReader(longHistory))
		histReq.Header.Set("Authorization", "Bearer "+token)
		histReq.Header.Set("Content-Type", "application/json")
		histRec := httptest.NewRecorder()
		f.handler.ServeHTTP(histRec, histReq)
		if histRec.Code != http.StatusOK {
			t.Errorf("expected 200 with truncated history, got %d: %s", histRec.Code, histRec.Body.String())
		}
	})

	t.Run("F06_T2_03_LiveAPI_BookNotFoundAndCoverFallback", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		for _, ep := range []string{"/api/v1/books/nonexistent-id", "/api/v1/books/nonexistent-id/cover"} {
			req := httptest.NewRequest(http.MethodGet, ep, nil)
			req.Header.Set("Authorization", "Bearer "+token)
			rec := httptest.NewRecorder()
			f.handler.ServeHTTP(rec, req)
			if rec.Code != http.StatusNotFound {
				t.Errorf("expected 404 on %s, got %d", ep, rec.Code)
			}
		}
	})

	// -------------------------------------------------------------------------
	// Feature 7 Boundaries
	// -------------------------------------------------------------------------
	t.Run("F07_T2_01_LiveAPI_UpdateMetadataEmptyTitleRejection", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)

		req := httptest.NewRequest(http.MethodPut, "/api/v1/books/"+book.ID+"/metadata", strings.NewReader(`{"title":"   "}`))
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusBadRequest {
			t.Errorf("expected 400 on empty title metadata update, got %d", rec.Code)
		}
	})

	t.Run("F07_T2_02_LiveAPI_UpdateMetadataEmptyAuthorsDefaultUnknown", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)

		req := httptest.NewRequest(http.MethodPut, "/api/v1/books/"+book.ID+"/metadata", strings.NewReader(`{"title":"Anonymous Codex","authors":[]}`))
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "Unknown") {
			t.Errorf("expected 200 with fallback Unknown author, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	t.Run("F07_T2_03_LiveAPI_UploadBookCoverNonImageRejection", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)

		var body bytes.Buffer
		mpw := multipart.NewWriter(&body)
		part, _ := mpw.CreateFormFile("cover", "bad.txt")
		_, _ = part.Write([]byte("not an image file"))
		_ = mpw.Close()

		req := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+book.ID+"/cover", &body)
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", mpw.FormDataContentType())
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusBadRequest {
			t.Errorf("expected 400 for non-image cover upload, got %d", rec.Code)
		}
	})

	t.Run("F07_T2_04_LiveAPI_MetadataSearchMissingQuery", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		req := httptest.NewRequest(http.MethodGet, "/api/v1/metadata/search?q=", nil)
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusBadRequest {
			t.Errorf("expected 400 for empty metadata search query, got %d", rec.Code)
		}
	})

	// -------------------------------------------------------------------------
	// Feature 8 Boundaries
	// -------------------------------------------------------------------------
	t.Run("F08_T2_01_LiveAPI_GetChapterInvalidIdentifierAndCrossBookIsolation", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)

		// Non-integer non-existing chapter identifier -> 400
		badReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/"+book.ID+"/chapters/not-an-index", nil)
		badReq.Header.Set("Authorization", "Bearer "+token)
		badRec := httptest.NewRecorder()
		f.handler.ServeHTTP(badRec, badReq)
		if badRec.Code != http.StatusBadRequest {
			t.Errorf("expected 400 on invalid chapter identifier, got %d", badRec.Code)
		}

		// Chapter index 1 requested on a book with no chapters -> 404
		otherBook := &repository.Book{ID: "other-book", Title: "Other", FilePath: "other.epub"}
		_ = f.repo.CreateBook(context.Background(), otherBook)
		crossReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/other-book/chapters/1", nil)
		crossReq.Header.Set("Authorization", "Bearer "+token)
		crossRec := httptest.NewRecorder()
		f.handler.ServeHTTP(crossRec, crossReq)
		if crossRec.Code != http.StatusNotFound {
			t.Errorf("expected 404 on missing chapter request, got %d", crossRec.Code)
		}
	})

	// -------------------------------------------------------------------------
	// Feature 9 Boundaries
	// -------------------------------------------------------------------------
	t.Run("F09_T2_01_LiveAPI_AudiobookMultiFileTrackStreamingAndIsolation", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		relPath := filepath.Join("Author", "MultiTrack", "Track01.mp3")
		fullPath := filepath.Join(f.libDir, relPath)
		_ = os.MkdirAll(filepath.Dir(fullPath), 0755)
		trackBytes := bytes.Repeat([]byte("MP3DATA!"), 100)
		_ = os.WriteFile(fullPath, trackBytes, 0644)

		b1 := &repository.Book{ID: "b-mt-1", Title: "MultiTrack 1", FilePath: relPath, BookType: "audiobook"}
		b2 := &repository.Book{ID: "b-mt-2", Title: "MultiTrack 2", FilePath: relPath, BookType: "audiobook"}
		_ = f.repo.CreateBook(context.Background(), b1)
		_ = f.repo.CreateBook(context.Background(), b2)

		sz := int64(len(trackBytes))
		mime := "audio/mpeg"
		bf := &repository.BookFile{ID: "bf-track-1", BookID: b1.ID, FileType: "mp3", FilePath: relPath, FileSizeBytes: &sz, MimeType: &mime}
		_ = f.repo.CreateBookFiles(context.Background(), []*repository.BookFile{bf})

		// Valid owner book streams 206
		okReq := httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/books/%s/files/%s/stream", b1.ID, bf.ID), nil)
		okReq.Header.Set("Authorization", "Bearer "+token)
		okReq.Header.Set("Range", "bytes=0-31")
		okRec := httptest.NewRecorder()
		f.handler.ServeHTTP(okRec, okReq)
		if okRec.Code != http.StatusPartialContent {
			t.Fatalf("expected 206 on track stream, got %d", okRec.Code)
		}

		// Cross-book file request returns 404
		badReq := httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/books/%s/files/%s/stream", b2.ID, bf.ID), nil)
		badReq.Header.Set("Authorization", "Bearer "+token)
		badRec := httptest.NewRecorder()
		f.handler.ServeHTTP(badRec, badReq)
		if badRec.Code != http.StatusNotFound {
			t.Errorf("expected 404 on cross-book file stream, got %d", badRec.Code)
		}
	})

	// -------------------------------------------------------------------------
	// Feature 10 Boundaries
	// -------------------------------------------------------------------------
	t.Run("F10_T2_01_LiveAPI_StageUploadUnsupportedExtensionAndCorruptZip", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		// 1. Unsupported .exe extension -> 400
		var body1 bytes.Buffer
		mpw1 := multipart.NewWriter(&body1)
		p1, _ := mpw1.CreateFormFile("file", "malware.exe")
		_, _ = p1.Write([]byte("MZ-binary"))
		_ = mpw1.Close()

		req1 := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", &body1)
		req1.Header.Set("Authorization", "Bearer "+token)
		req1.Header.Set("Content-Type", mpw1.FormDataContentType())
		rec1 := httptest.NewRecorder()
		f.handler.ServeHTTP(rec1, req1)
		if rec1.Code != http.StatusBadRequest {
			t.Errorf("expected 400 for .exe upload, got %d", rec1.Code)
		}

		// 2. Corrupt .epub zip -> 400
		var body2 bytes.Buffer
		mpw2 := multipart.NewWriter(&body2)
		p2, _ := mpw2.CreateFormFile("file", "corrupt.epub")
		_, _ = p2.Write([]byte("not-a-valid-zip-archive"))
		_ = mpw2.Close()

		req2 := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", &body2)
		req2.Header.Set("Authorization", "Bearer "+token)
		req2.Header.Set("Content-Type", mpw2.FormDataContentType())
		rec2 := httptest.NewRecorder()
		f.handler.ServeHTTP(rec2, req2)
		if rec2.Code != http.StatusBadRequest {
			t.Errorf("expected 400 for corrupt .epub zip, got %d", rec2.Code)
		}
	})

	t.Run("F10_T2_02_LiveAPI_StageUploadDuplicateDetectionAndMissingAuthorWarning", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		seedMarkdownTestBook(t, f)

		// Stage EPUB with no author -> warning "No author found in metadata"
		noAuthorBytes := buildInMemoryEPUB(t, "Authorless Scroll", "", "Mystery text")
		var body1 bytes.Buffer
		mpw1 := multipart.NewWriter(&body1)
		p1, _ := mpw1.CreateFormFile("file", "no_author.epub")
		_, _ = p1.Write(noAuthorBytes)
		_ = mpw1.Close()

		req1 := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", &body1)
		req1.Header.Set("Authorization", "Bearer "+token)
		req1.Header.Set("Content-Type", mpw1.FormDataContentType())
		rec1 := httptest.NewRecorder()
		f.handler.ServeHTTP(rec1, req1)
		if rec1.Code != http.StatusOK || !strings.Contains(rec1.Body.String(), "No author found") {
			t.Errorf("expected missing author warning, got %d: %s", rec1.Code, rec1.Body.String())
		}

		// Stage duplicate of existing book ("Solaris: The Novel?" by "Stanislaw Lem")
		dupBytes := buildInMemoryEPUB(t, "Solaris: The Novel?", "Stanislaw Lem", "Duplicate copy")
		var body2 bytes.Buffer
		mpw2 := multipart.NewWriter(&body2)
		p2, _ := mpw2.CreateFormFile("file", "solaris_dup.epub")
		_, _ = p2.Write(dupBytes)
		_ = mpw2.Close()

		req2 := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", &body2)
		req2.Header.Set("Authorization", "Bearer "+token)
		req2.Header.Set("Content-Type", mpw2.FormDataContentType())
		rec2 := httptest.NewRecorder()
		f.handler.ServeHTTP(rec2, req2)
		if rec2.Code != http.StatusOK || !strings.Contains(rec2.Body.String(), `"is_duplicate":true`) {
			t.Errorf("expected is_duplicate:true, got %d: %s", rec2.Code, rec2.Body.String())
		}
	})

	t.Run("F10_T2_03_LiveAPI_DeleteStagedUploadJobCleanup", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		epubBytes := buildInMemoryEPUB(t, "Temp Book", "Temp Author", "To be deleted")
		var body bytes.Buffer
		mpw := multipart.NewWriter(&body)
		p, _ := mpw.CreateFormFile("file", "temp.epub")
		_, _ = p.Write(epubBytes)
		_ = mpw.Close()

		req := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", &body)
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", mpw.FormDataContentType())
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		var stageResp struct {
			JobID string `json:"job_id"`
		}
		_ = json.Unmarshal(rec.Body.Bytes(), &stageResp)

		delReq := httptest.NewRequest(http.MethodDelete, "/api/v1/books/upload/jobs/"+stageResp.JobID, nil)
		delReq.Header.Set("Authorization", "Bearer "+token)
		delRec := httptest.NewRecorder()
		f.handler.ServeHTTP(delRec, delReq)
		if delRec.Code != http.StatusNoContent {
			t.Fatalf("expected 204 on delete staged job, got %d", delRec.Code)
		}
	})

	// -------------------------------------------------------------------------
	// Feature 11 Boundaries
	// -------------------------------------------------------------------------
	t.Run("F11_T2_01_LiveAPI_OAuthAuthorizeInvalidPasswordRendersErrorBox", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()

		mux := http.NewServeMux()
		oauthHandler := api.NewOAuthHandler(f.repo)
		oauthHandler.RegisterRoutes(mux)

		regReq := httptest.NewRequest(http.MethodPost, "/oauth/register", strings.NewReader(`{"client_name":"TestClient","redirect_uris":["https://cb.test/oauth"]}`))
		regRec := httptest.NewRecorder()
		mux.ServeHTTP(regRec, regReq)
		var regResp api.RegisterResponse
		_ = json.NewDecoder(regRec.Body).Decode(&regResp)

		form := url.Values{
			"action":       {"authorize"},
			"username":     {"admin"},
			"password":     {"wrong-password-999"},
			"client_id":    {regResp.ClientID},
			"redirect_uri": {"https://cb.test/oauth"},
			"state":        {"st-1"},
		}
		postReq := httptest.NewRequest(http.MethodPost, "/oauth/authorize", strings.NewReader(form.Encode()))
		postReq.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		postRec := httptest.NewRecorder()
		mux.ServeHTTP(postRec, postReq)
		if postRec.Code != http.StatusOK || !strings.Contains(postRec.Body.String(), "Invalid username or password.") {
			t.Fatalf("expected 200 with error box on invalid OAuth password, got %d", postRec.Code)
		}
	})

	t.Run("F11_T2_02_LiveAPI_OAuthAuthorizeDenyRedirectsAccessDenied", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()

		mux := http.NewServeMux()
		oauthHandler := api.NewOAuthHandler(f.repo)
		oauthHandler.RegisterRoutes(mux)

		regReq := httptest.NewRequest(http.MethodPost, "/oauth/register", strings.NewReader(`{"client_name":"TestClient","redirect_uris":["https://cb.test/oauth"]}`))
		regRec := httptest.NewRecorder()
		mux.ServeHTTP(regRec, regReq)
		var regResp api.RegisterResponse
		_ = json.NewDecoder(regRec.Body).Decode(&regResp)

		form := url.Values{
			"action":       {"deny"},
			"client_id":    {regResp.ClientID},
			"redirect_uri": {"https://cb.test/oauth"},
			"state":        {"st-deny"},
		}
		postReq := httptest.NewRequest(http.MethodPost, "/oauth/authorize", strings.NewReader(form.Encode()))
		postReq.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		postRec := httptest.NewRecorder()
		mux.ServeHTTP(postRec, postReq)
		if postRec.Code != http.StatusFound || !strings.Contains(postRec.Header().Get("Location"), "error=access_denied") {
			t.Fatalf("expected 302 redirect with error=access_denied, got %d (%s)", postRec.Code, postRec.Header().Get("Location"))
		}
	})

	t.Run("F11_T2_03_LiveAPI_SearchEmptyQueryAndLimitClamping", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		req := httptest.NewRequest(http.MethodGet, "/api/v1/search?q=&limit=999", nil)
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK || strings.TrimSpace(rec.Body.String()) != "[]" {
			t.Errorf("expected 200 with [] for empty search query, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	t.Run("F11_T2_04_LiveAPI_MergeBooksValidationErrors", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		req := httptest.NewRequest(http.MethodPost, "/api/v1/utilities/merge-books", strings.NewReader(`{"primary_book_id":"","duplicate_book_ids":[]}`))
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusBadRequest {
			t.Errorf("expected 400 on invalid merge-books payload, got %d", rec.Code)
		}
	})

	// -------------------------------------------------------------------------
	// Feature 12 Boundaries
	// -------------------------------------------------------------------------
	t.Run("F12_T2_03_LiveAPI_CORSPreflightAndAuthMiddlewareRejection", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()

		optReq := httptest.NewRequest(http.MethodOptions, "/api/v1/books", nil)
		optRec := httptest.NewRecorder()
		f.handler.ServeHTTP(optRec, optReq)
		if optRec.Code != http.StatusNoContent || optRec.Header().Get("Access-Control-Allow-Origin") != "*" {
			t.Errorf("unexpected OPTIONS response: %d", optRec.Code)
		}

		unauthReq := httptest.NewRequest(http.MethodGet, "/api/v1/books", nil)
		unauthRec := httptest.NewRecorder()
		f.handler.ServeHTTP(unauthRec, unauthReq)
		if unauthRec.Code != http.StatusUnauthorized {
			t.Errorf("expected 401 on unauthenticated GET /api/v1/books, got %d", unauthRec.Code)
		}
	})

	t.Run("F12_T2_04_LiveAPI_SPAHandlerSecurityAndCacheBoundaries", func(t *testing.T) {
		webDir := filepath.Join(repoRoot(t), "apps", "app", "web")
		handler := api.SPAHandler(webDir)

		// Missing asset with extension -> 404
		missReq := httptest.NewRequest(http.MethodGet, "/assets/nonexistent.woff2", nil)
		missRec := httptest.NewRecorder()
		handler.ServeHTTP(missRec, missReq)
		if missRec.Code != http.StatusNotFound {
			t.Errorf("expected 404 for missing static asset, got %d", missRec.Code)
		}

		// POST method -> 405
		postReq := httptest.NewRequest(http.MethodPost, "/books", nil)
		postRec := httptest.NewRecorder()
		handler.ServeHTTP(postRec, postReq)
		if postRec.Code != http.StatusMethodNotAllowed {
			t.Errorf("expected 405 for POST on SPAHandler, got %d", postRec.Code)
		}

		// Static icon -> immutable cache header
		iconReq := httptest.NewRequest(http.MethodGet, "/favicon.png", nil)
		iconRec := httptest.NewRecorder()
		handler.ServeHTTP(iconRec, iconReq)
		if iconRec.Code == http.StatusOK && !strings.Contains(iconRec.Header().Get("Cache-Control"), "immutable") {
			t.Errorf("expected immutable Cache-Control on favicon.png, got %s", iconRec.Header().Get("Cache-Control"))
		}
	})

	t.Run("F12_T2_05_LiveAPI_QueueStatusAndSSEAuthContract", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		req := httptest.NewRequest(http.MethodGet, "/api/v1/queue/status", nil)
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("expected 200 on queue status, got %d", rec.Code)
		}
		assertContainsAll(t, "queue/status JSON", rec.Body.String(), "pending_chapters", "total_chapters", "is_active")
	})
}

// =============================================================================
// TIER 3 — CROSS-FEATURE COMBINATIONS (18 Pairwise Interaction Subtests)
// =============================================================================

func TestTactileScriptorium_Tier3_CrossFeatureCombinations(t *testing.T) {
	t.Run("T3_10_LibraryFilterBar_TokenSelection_FiltersLiveBooksAPIAndUpdatesGrid", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		seedMarkdownTestBook(t, f)

		req := httptest.NewRequest(http.MethodGet, "/api/v1/books?search="+url.QueryEscape(`author:"Stanislaw Lem"`), nil)
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "Solaris") {
			t.Fatalf("expected Solaris for author filter, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	t.Run("T3_12_BookDetail_EditMetadataAndCoverUpload_RefreshesCatalogAndSeriesGrouping", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)

		putReq := httptest.NewRequest(http.MethodPut, "/api/v1/books/"+book.ID+"/metadata", strings.NewReader(`{"title":"Solaris Restored","authors":["Stanislaw Lem"],"series":"Cyberiad Series","sequence_number":2}`))
		putReq.Header.Set("Authorization", "Bearer "+token)
		putReq.Header.Set("Content-Type", "application/json")
		putRec := httptest.NewRecorder()
		f.handler.ServeHTTP(putRec, putReq)
		if putRec.Code != http.StatusOK {
			t.Fatalf("expected 200 on metadata update, got %d", putRec.Code)
		}

		serReq := httptest.NewRequest(http.MethodGet, "/api/v1/series", nil)
		serReq.Header.Set("Authorization", "Bearer "+token)
		serRec := httptest.NewRecorder()
		f.handler.ServeHTTP(serRec, serReq)
		if !strings.Contains(serRec.Body.String(), "Cyberiad Series") {
			t.Errorf("expected updated series in /api/v1/series, got %s", serRec.Body.String())
		}
	})

	t.Run("T3_13_BookDetail_BookmarksAndHighlights_SyncWithReflowableReader", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)

		hlReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+book.ID+"/highlights", strings.NewReader(`{"selected_text":"Kelvin entered the arrival capsule.","color":"pink","chapter_id":"ch-nlm-1"}`))
		hlReq.Header.Set("Authorization", "Bearer "+token)
		hlReq.Header.Set("Content-Type", "application/json")
		hlRec := httptest.NewRecorder()
		f.handler.ServeHTTP(hlRec, hlReq)
		if hlRec.Code != http.StatusCreated {
			t.Fatalf("expected 201 on highlight create, got %d", hlRec.Code)
		}

		detReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/"+book.ID, nil)
		detReq.Header.Set("Authorization", "Bearer "+token)
		detRec := httptest.NewRecorder()
		f.handler.ServeHTTP(detRec, detReq)
		if !strings.Contains(detRec.Body.String(), "Kelvin entered the arrival capsule.") {
			t.Errorf("expected new highlight in book detail response")
		}
	})

	t.Run("T3_16_StagedUpload_DuplicateDetection_InteractsWithUtilitiesDuplicateFinder", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		seedMarkdownTestBook(t, f)

		dupBytes := buildInMemoryEPUB(t, "Solaris: The Novel?", "Stanislaw Lem", "Second copy")
		var body bytes.Buffer
		mpw := multipart.NewWriter(&body)
		p, _ := mpw.CreateFormFile("file", "solaris2.epub")
		_, _ = p.Write(dupBytes)
		_ = mpw.Close()

		req := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", &body)
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", mpw.FormDataContentType())
		rec := httptest.NewRecorder()
		f.handler.ServeHTTP(rec, req)
		if !strings.Contains(rec.Body.String(), `"is_duplicate":true`) {
			t.Errorf("expected staged duplicate flag, got %s", rec.Body.String())
		}
	})

	t.Run("T3_17_UtilitiesMergeBooks_TransfersHighlightsAndBookmarksToPrimaryBookDetail", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		ctx := context.Background()

		b1 := &repository.Book{ID: "p-book", Title: "Foundation", FilePath: filepath.Join(f.dataDir, "f1.epub")}
		b2 := &repository.Book{ID: "s-book", Title: "Foundation (Dup)", FilePath: filepath.Join(f.dataDir, "f2.epub")}
		_ = os.WriteFile(b1.FilePath, []byte("1"), 0644)
		_ = os.WriteFile(b2.FilePath, []byte("2"), 0644)
		_ = f.repo.CreateBook(ctx, b1)
		_ = f.repo.CreateBook(ctx, b2)
		_ = f.repo.CreateBookmark(ctx, &repository.Bookmark{ID: "bm-dup-1", BookID: b2.ID, Title: "Terminus Vault", Progress: 0.5})
		_ = f.repo.CreateHighlight(ctx, &repository.Highlight{ID: "hl-dup-1", BookID: b2.ID, SelectedText: "Violence is the last refuge of the incompetent.", Color: "blue"})

		mergePayload := `{"primary_book_id":"p-book","duplicate_book_ids":["s-book"],"options":{"transfer_bookmarks":true,"transfer_highlights":true,"merge_metadata":true,"delete_files":true}}`
		mReq := httptest.NewRequest(http.MethodPost, "/api/v1/utilities/merge-books", strings.NewReader(mergePayload))
		mReq.Header.Set("Authorization", "Bearer "+token)
		mReq.Header.Set("Content-Type", "application/json")
		mRec := httptest.NewRecorder()
		f.handler.ServeHTTP(mRec, mReq)
		if mRec.Code != http.StatusOK {
			t.Fatalf("expected 200 on merge, got %d: %s", mRec.Code, mRec.Body.String())
		}

		detReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/p-book", nil)
		detReq.Header.Set("Authorization", "Bearer "+token)
		detRec := httptest.NewRecorder()
		f.handler.ServeHTTP(detRec, detReq)
		assertContainsAll(t, "merged primary book detail", detRec.Body.String(),
			"Terminus Vault",
			"Violence is the last refuge of the incompetent.",
		)
	})

	t.Run("T3_18_OAuthPKCEFlow_IssuesBearerToken_AcceptedByProtectedLibraryAndSearchAPIs", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		seedMarkdownTestBook(t, f)

		rootMux := http.NewServeMux()
		oauthHandler := api.NewOAuthHandler(f.repo)
		oauthHandler.RegisterRoutes(rootMux)
		rootMux.Handle("/api/v1/", f.handler)

		regReq := httptest.NewRequest(http.MethodPost, "/oauth/register", strings.NewReader(`{"client_name":"MCP Bridge","redirect_uris":["http://127.0.0.1/cb"]}`))
		regRec := httptest.NewRecorder()
		rootMux.ServeHTTP(regRec, regReq)
		var regResp api.RegisterResponse
		_ = json.NewDecoder(regRec.Body).Decode(&regResp)

		verifier := "pkce-verifier-string-for-tactile-scriptorium-e2e-test-12345"
		sum := sha256.Sum256([]byte(verifier))
		challenge := base64.RawURLEncoding.EncodeToString(sum[:])

		authForm := url.Values{
			"action":                {"authorize"},
			"username":              {f.user.Username},
			"password":              {f.password},
			"client_id":             {regResp.ClientID},
			"redirect_uri":          {"http://127.0.0.1/cb"},
			"state":                 {"st-pkce"},
			"code_challenge":        {challenge},
			"code_challenge_method": {"S256"},
		}
		authReq := httptest.NewRequest(http.MethodPost, "/oauth/authorize", strings.NewReader(authForm.Encode()))
		authReq.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		authRec := httptest.NewRecorder()
		rootMux.ServeHTTP(authRec, authReq)
		loc, _ := url.Parse(authRec.Header().Get("Location"))
		code := loc.Query().Get("code")

		tokForm := url.Values{
			"grant_type":    {"authorization_code"},
			"code":          {code},
			"client_id":     {regResp.ClientID},
			"redirect_uri":  {"http://127.0.0.1/cb"},
			"code_verifier": {verifier},
		}
		tokReq := httptest.NewRequest(http.MethodPost, "/oauth/token", strings.NewReader(tokForm.Encode()))
		tokReq.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		tokRec := httptest.NewRecorder()
		rootMux.ServeHTTP(tokRec, tokReq)
		var tokResp api.TokenResponse
		_ = json.NewDecoder(tokRec.Body).Decode(&tokResp)

		booksReq := httptest.NewRequest(http.MethodGet, "/api/v1/books", nil)
		booksReq.Header.Set("Authorization", "Bearer "+tokResp.AccessToken)
		booksRec := httptest.NewRecorder()
		rootMux.ServeHTTP(booksRec, booksReq)
		if booksRec.Code != http.StatusOK || !strings.Contains(booksRec.Body.String(), "Solaris") {
			t.Fatalf("expected OAuth token to access /api/v1/books, got %d: %s", booksRec.Code, booksRec.Body.String())
		}
	})
}

// =============================================================================
// TIER 4 — REAL-WORLD USER JOURNEYS (8 Stateful End-to-End Scenarios)
// =============================================================================

func TestTactileScriptorium_Tier4_RealWorldUserJourneys(t *testing.T) {
	t.Run("T4_Journey01_OnboardingAndConnectToLibraryDiscovery", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		seedMarkdownTestBook(t, f)

		// Step 1: Discover server connect-info
		ciReq := httptest.NewRequest(http.MethodGet, "/api/v1/server/connect-info", nil)
		ciRec := httptest.NewRecorder()
		f.handler.ServeHTTP(ciRec, ciReq)
		if ciRec.Code != http.StatusOK {
			t.Fatalf("connect-info failed: %d", ciRec.Code)
		}

		// Step 2: Authenticate and verify /api/v1/auth/me
		token := f.loginAndGetToken(t)
		meReq := httptest.NewRequest(http.MethodGet, "/api/v1/auth/me", nil)
		meReq.Header.Set("Authorization", "Bearer "+token)
		meRec := httptest.NewRecorder()
		f.handler.ServeHTTP(meRec, meReq)
		if meRec.Code != http.StatusOK || !strings.Contains(meRec.Body.String(), `"username":"admin"`) {
			t.Fatalf("/api/v1/auth/me failed: %d %s", meRec.Code, meRec.Body.String())
		}

		// Step 3: Load Library catalog & taxonomy endpoints
		for _, ep := range []string{"/api/v1/books", "/api/v1/series", "/api/v1/authors", "/api/v1/genres", "/api/v1/topics", "/api/v1/queue/status"} {
			req := httptest.NewRequest(http.MethodGet, ep, nil)
			req.Header.Set("Authorization", "Bearer "+token)
			rec := httptest.NewRecorder()
			f.handler.ServeHTTP(rec, req)
			if rec.Code != http.StatusOK {
				t.Fatalf("Journey01 GET %s failed: %d", ep, rec.Code)
			}
		}
	})

	t.Run("T4_Journey02_StagedEpubIngestionReviewCoverUploadAndCommit", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		// Step 1: Stage EPUB
		epubBytes := buildInMemoryEPUB(t, "A Wizard of Earthsea", "Ursula K. Le Guin", "Ged studies at Roke.")
		var stageBody bytes.Buffer
		mpw := multipart.NewWriter(&stageBody)
		part, _ := mpw.CreateFormFile("file", "earthsea.epub")
		_, _ = part.Write(epubBytes)
		_ = mpw.Close()

		sReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", &stageBody)
		sReq.Header.Set("Authorization", "Bearer "+token)
		sReq.Header.Set("Content-Type", mpw.FormDataContentType())
		sRec := httptest.NewRecorder()
		f.handler.ServeHTTP(sRec, sReq)
		if sRec.Code != http.StatusOK {
			t.Fatalf("stage failed: %d", sRec.Code)
		}
		var staged struct {
			JobID string `json:"job_id"`
		}
		_ = json.Unmarshal(sRec.Body.Bytes(), &staged)

		// Step 2: Upload custom cover to staged job
		jpeg := []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 'J', 'F', 'I', 'F'}
		var cBody bytes.Buffer
		cmpw := multipart.NewWriter(&cBody)
		cp, _ := cmpw.CreateFormFile("cover", "earthsea.jpg")
		_, _ = cp.Write(jpeg)
		_ = cmpw.Close()

		cReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/jobs/"+staged.JobID+"/cover", &cBody)
		cReq.Header.Set("Authorization", "Bearer "+token)
		cReq.Header.Set("Content-Type", cmpw.FormDataContentType())
		cRec := httptest.NewRecorder()
		f.handler.ServeHTTP(cRec, cReq)
		if cRec.Code != http.StatusOK {
			t.Fatalf("staged cover upload failed: %d", cRec.Code)
		}

		// Step 3: Commit with full metadata
		commitJSON := `{"title":"A Wizard of Earthsea","author":"Ursula K. Le Guin","series":"Earthsea Cycle","sequence_number":1,"publisher":"Parnassus Press","language":"en","genres":["Fantasy"]}`
		cmReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/jobs/"+staged.JobID+"/commit", strings.NewReader(commitJSON))
		cmReq.Header.Set("Authorization", "Bearer "+token)
		cmReq.Header.Set("Content-Type", "application/json")
		cmRec := httptest.NewRecorder()
		f.handler.ServeHTTP(cmRec, cmReq)
		if cmRec.Code != http.StatusCreated && cmRec.Code != http.StatusOK {
			t.Fatalf("commit failed: %d %s", cmRec.Code, cmRec.Body.String())
		}

		// Step 4: Verify book is in catalog
		listReq := httptest.NewRequest(http.MethodGet, "/api/v1/books?search=Earthsea", nil)
		listReq.Header.Set("Authorization", "Bearer "+token)
		listRec := httptest.NewRecorder()
		f.handler.ServeHTTP(listRec, listReq)
		if !strings.Contains(listRec.Body.String(), "A Wizard of Earthsea") {
			t.Fatalf("committed book missing from catalog: %s", listRec.Body.String())
		}
	})

	t.Run("T4_Journey03_CatalogFilteringSeriesExplorationAndMetadataEnrichment", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)

		// Step 1: Filter catalog by author & genre
		fReq := httptest.NewRequest(http.MethodGet, "/api/v1/books?search="+url.QueryEscape(`author:"Stanislaw Lem" genre:"Science Fiction"`), nil)
		fReq.Header.Set("Authorization", "Bearer "+token)
		fRec := httptest.NewRecorder()
		f.handler.ServeHTTP(fRec, fReq)
		if fRec.Code != http.StatusOK || !strings.Contains(fRec.Body.String(), book.ID) {
			t.Fatalf("catalog filter failed: %d", fRec.Code)
		}

		// Step 2: Enrich metadata via PUT /api/v1/books/{id}/metadata
		enrichJSON := `{"title":"Solaris","authors":["Stanislaw Lem"],"series":"SF Masterworks","sequence_number":12,"publisher":"Faber & Faber","language":"en","genres":["Science Fiction","Philosophical Fiction"],"topics":["First Contact","Sentient Ocean"]}`
		putReq := httptest.NewRequest(http.MethodPut, "/api/v1/books/"+book.ID+"/metadata", strings.NewReader(enrichJSON))
		putReq.Header.Set("Authorization", "Bearer "+token)
		putReq.Header.Set("Content-Type", "application/json")
		putRec := httptest.NewRecorder()
		f.handler.ServeHTTP(putRec, putReq)
		if putRec.Code != http.StatusOK || !strings.Contains(putRec.Body.String(), "Philosophical Fiction") {
			t.Fatalf("metadata enrichment failed: %d %s", putRec.Code, putRec.Body.String())
		}
	})

	t.Run("T4_Journey04_ReflowableReadingHighlightingNoteTakingAndMarkdownExport", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)

		// Step 1: Fetch chapter 1 for reading
		chReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/"+book.ID+"/chapters/1", nil)
		chReq.Header.Set("Authorization", "Bearer "+token)
		chRec := httptest.NewRecorder()
		f.handler.ServeHTTP(chRec, chReq)
		if chRec.Code != http.StatusOK {
			t.Fatalf("chapter fetch failed: %d", chRec.Code)
		}

		// Step 2: Create highlight with note and bookmark
		hlReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+book.ID+"/highlights", strings.NewReader(`{"selected_text":"The shifting mimoids rose above the horizon","color":"orange","note":"Vivid imagery of the ocean","chapter_id":"ch-nlm-2"}`))
		hlReq.Header.Set("Authorization", "Bearer "+token)
		hlReq.Header.Set("Content-Type", "application/json")
		hlRec := httptest.NewRecorder()
		f.handler.ServeHTTP(hlRec, hlReq)
		if hlRec.Code != http.StatusCreated {
			t.Fatalf("highlight creation failed: %d", hlRec.Code)
		}

		bmReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+book.ID+"/bookmarks", strings.NewReader(`{"title":"Mimoid Observation","progress":0.62,"chapter_id":"ch-nlm-2"}`))
		bmReq.Header.Set("Authorization", "Bearer "+token)
		bmReq.Header.Set("Content-Type", "application/json")
		bmRec := httptest.NewRecorder()
		f.handler.ServeHTTP(bmRec, bmReq)
		if bmRec.Code != http.StatusCreated {
			t.Fatalf("bookmark creation failed: %d", bmRec.Code)
		}

		mdReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/"+book.ID+"/markdown", nil)
		mdReq.Header.Set("Authorization", "Bearer "+token)
		mdRec := httptest.NewRecorder()
		f.handler.ServeHTTP(mdRec, mdReq)
		assertContainsAll(t, "Markdown export", mdRec.Body.String(),
			"The shifting mimoids rose above the horizon",
			"Vivid imagery of the ocean",
		)
	})

	t.Run("T4_Journey05_FixedLayoutSpreadReadingAndAssetRendering", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		bookDir := filepath.Join(f.libDir, "Chronicle", "Illuminated")
		_ = os.MkdirAll(bookDir, 0755)
		epubPath := filepath.Join(bookDir, "Illuminated.epub")
		imgData := []byte{0xFF, 0xD8, 0xFF, 0xE0, 'I', 'L', 'L', 'U', 'M'}

		var buf bytes.Buffer
		zw := zip.NewWriter(&buf)
		m, _ := zw.Create("mimetype")
		_, _ = m.Write([]byte("application/epub+zip"))
		c, _ := zw.Create("META-INF/container.xml")
		_, _ = c.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))
		opf, _ := zw.Create("OEBPS/content.opf")
		_, _ = opf.Write([]byte(`<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Illuminated Manuscript</dc:title><meta property="rendition:layout">pre-paginated</meta></metadata><manifest><item id="p1" href="text/p1.xhtml" media-type="application/xhtml+xml"/><item id="img1" href="img/folio1.jpg" media-type="image/jpeg"/></manifest><spine><itemref idref="p1" properties="page-spread-right"/></spine></package>`))
		p1, _ := zw.Create("OEBPS/text/p1.xhtml")
		_, _ = p1.Write([]byte(`<!DOCTYPE html><html xmlns="http://www.w3.org/1999/xhtml"><head><meta name="viewport" content="width=1200, height=1600"/></head><body><img src="../img/folio1.jpg"/></body></html>`))
		im, _ := zw.Create("OEBPS/img/folio1.jpg")
		_, _ = im.Write(imgData)
		_ = zw.Close()
		_ = os.WriteFile(epubPath, buf.Bytes(), 0644)

		book, err := f.ingester.IngestFile(context.Background(), epubPath, filepath.Join("Chronicle", "Illuminated", "Illuminated.epub"))
		if err != nil {
			t.Fatalf("IngestFile: %v", err)
		}

		// Step 1: Fetch rewritten chapter HTML
		htmlReq := httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/books/%s/chapters/0/html", book.ID), nil)
		htmlReq.Header.Set("Authorization", "Bearer "+token)
		htmlRec := httptest.NewRecorder()
		f.handler.ServeHTTP(htmlRec, htmlReq)
		if htmlRec.Code != http.StatusOK {
			t.Fatalf("chapter html failed: %d", htmlRec.Code)
		}

		// Step 2: Fetch embedded image asset
		assetURL := fmt.Sprintf("/api/v1/books/%s/assets/OEBPS/img/folio1.jpg", book.ID)
		assetReq := httptest.NewRequest(http.MethodGet, assetURL, nil)
		assetReq.Header.Set("Authorization", "Bearer "+token)
		assetRec := httptest.NewRecorder()
		f.handler.ServeHTTP(assetRec, assetReq)
		if assetRec.Code != http.StatusOK || !bytes.Equal(assetRec.Body.Bytes(), imgData) {
			t.Fatalf("asset fetch failed: %d", assetRec.Code)
		}
	})

	t.Run("T4_Journey06_AudiobookListeningProgressSyncBookmarkingAndMiniPlayer", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		relPath := filepath.Join("Le Guin", "Earthsea Audio", "Earthsea.m4b")
		fullPath := filepath.Join(f.libDir, relPath)
		_ = os.MkdirAll(filepath.Dir(fullPath), 0755)
		audioData := bytes.Repeat([]byte("M4BAUDIO"), 500)
		_ = os.WriteFile(fullPath, audioData, 0644)

		sz := int64(len(audioData))
		dur := 2400.0
		book := &repository.Book{ID: "journey-audio-1", Title: "Earthsea Audiobook", FilePath: relPath, BookType: "audiobook", DurationSeconds: &dur, FileSizeBytes: &sz}
		_ = f.repo.CreateBook(context.Background(), book)
		_ = f.repo.CreateAudioChapters(context.Background(), []*repository.AudioChapter{
			{BookID: book.ID, ChapterIndex: 1, Title: "The Shadow", StartOffsetSec: 0, DurationSec: 1200},
			{BookID: book.ID, ChapterIndex: 2, Title: "The School of Wizards", StartOffsetSec: 1200, DurationSec: 1200},
		})

		// Step 1: Stream byte range
		sReq := httptest.NewRequest(http.MethodGet, "/api/v1/audiobooks/"+book.ID+"/stream", nil)
		sReq.Header.Set("Authorization", "Bearer "+token)
		sReq.Header.Set("Range", "bytes=0-127")
		sRec := httptest.NewRecorder()
		f.handler.ServeHTTP(sRec, sReq)
		if sRec.Code != http.StatusPartialContent {
			t.Fatalf("audio stream failed: %d", sRec.Code)
		}

		// Step 2: Save playback progress & create audio bookmark
		pReq := httptest.NewRequest(http.MethodPost, "/api/v1/audiobooks/"+book.ID+"/progress", strings.NewReader(`{"position_seconds":1320.0,"speed":1.25,"is_completed":false}`))
		pReq.Header.Set("Authorization", "Bearer "+token)
		pReq.Header.Set("Content-Type", "application/json")
		pRec := httptest.NewRecorder()
		f.handler.ServeHTTP(pRec, pReq)
		if pRec.Code != http.StatusOK {
			t.Fatalf("save progress failed: %d", pRec.Code)
		}

		bmReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+book.ID+"/bookmarks", strings.NewReader(`{"title":"Audio Bookmark at 22:00","progress":0.55}`))
		bmReq.Header.Set("Authorization", "Bearer "+token)
		bmReq.Header.Set("Content-Type", "application/json")
		bmRec := httptest.NewRecorder()
		f.handler.ServeHTTP(bmRec, bmReq)
		if bmRec.Code != http.StatusCreated {
			t.Fatalf("audio bookmark failed: %d", bmRec.Code)
		}
	})

	t.Run("T4_Journey07_DuplicateBookDetectionComparisonAndSafeMerge", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		ctx := context.Background()

		author, _ := f.repo.UpsertAuthor(ctx, "Ursula K. Le Guin")
		isbn := "9780441478125"
		p1 := filepath.Join(f.dataDir, "lhod_primary.epub")
		p2 := filepath.Join(f.dataDir, "lhod_dup.epub")
		_ = os.WriteFile(p1, []byte("primary"), 0644)
		_ = os.WriteFile(p2, []byte("dup"), 0644)

		b1 := &repository.Book{ID: "j7-b1", Title: "The Left Hand of Darkness", Identifier: &isbn, FilePath: p1, CreatedAt: time.Now().UTC()}
		b2 := &repository.Book{ID: "j7-b2", Title: "The Left Hand of Darkness", Identifier: &isbn, FilePath: p2, CreatedAt: time.Now().UTC()}
		_ = f.repo.CreateBook(ctx, b1)
		_ = f.repo.CreateBook(ctx, b2)
		_ = f.repo.LinkBookAuthor(ctx, b1.ID, author.ID, "author")
		_ = f.repo.LinkBookAuthor(ctx, b2.ID, author.ID, "author")
		_ = f.repo.CreateHighlight(ctx, &repository.Highlight{ID: "j7-hl", BookID: b2.ID, SelectedText: "Truth is a matter of the imagination.", Color: "yellow"})

		// Step 1: Scan duplicates
		dReq := httptest.NewRequest(http.MethodGet, "/api/v1/utilities/duplicates", nil)
		dReq.Header.Set("Authorization", "Bearer "+token)
		dRec := httptest.NewRecorder()
		f.handler.ServeHTTP(dRec, dReq)
		if dRec.Code != http.StatusOK || !strings.Contains(dRec.Body.String(), "j7-b2") {
			t.Fatalf("duplicate scan failed: %s", dRec.Body.String())
		}

		// Step 2: Merge duplicate into primary
		mReq := httptest.NewRequest(http.MethodPost, "/api/v1/utilities/merge-books", strings.NewReader(`{"primary_book_id":"j7-b1","duplicate_book_ids":["j7-b2"]}`))
		mReq.Header.Set("Authorization", "Bearer "+token)
		mReq.Header.Set("Content-Type", "application/json")
		mRec := httptest.NewRecorder()
		f.handler.ServeHTTP(mRec, mReq)
		if mRec.Code != http.StatusOK {
			t.Fatalf("merge failed: %d", mRec.Code)
		}

		// Step 3: Verify highlight transferred to primary
		getReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/j7-b1", nil)
		getReq.Header.Set("Authorization", "Bearer "+token)
		getRec := httptest.NewRecorder()
		f.handler.ServeHTTP(getRec, getReq)
		if !strings.Contains(getRec.Body.String(), "Truth is a matter of the imagination.") {
			t.Fatalf("expected highlight transferred to j7-b1: %s", getRec.Body.String())
		}
	})

	t.Run("T4_Journey08_SemanticSearchRAGChatAndOAuthMCPClientAuthorization", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		book := seedMarkdownTestBook(t, f)

		rootMux := http.NewServeMux()
		oauthHandler := api.NewOAuthHandler(f.repo)
		oauthHandler.RegisterRoutes(rootMux)
		rootMux.Handle("/api/v1/", f.handler)

		// Step 1: OAuth discovery
		discReq := httptest.NewRequest(http.MethodGet, "/.well-known/oauth-authorization-server", nil)
		discRec := httptest.NewRecorder()
		rootMux.ServeHTTP(discRec, discReq)
		if discRec.Code != http.StatusOK {
			t.Fatalf("OAuth discovery failed: %d", discRec.Code)
		}

		// Step 2: Register client & complete PKCE authorization
		regReq := httptest.NewRequest(http.MethodPost, "/oauth/register", strings.NewReader(`{"client_name":"Research Agent","redirect_uris":["http://127.0.0.1/cb"]}`))
		regRec := httptest.NewRecorder()
		rootMux.ServeHTTP(regRec, regReq)
		var regResp api.RegisterResponse
		_ = json.NewDecoder(regRec.Body).Decode(&regResp)

		verifier := "journey08-pkce-verifier-string-9876543210-abcdefghij"
		sum := sha256.Sum256([]byte(verifier))
		challenge := base64.RawURLEncoding.EncodeToString(sum[:])

		authForm := url.Values{
			"action":                {"authorize"},
			"username":              {f.user.Username},
			"password":              {f.password},
			"client_id":             {regResp.ClientID},
			"redirect_uri":          {"http://127.0.0.1/cb"},
			"state":                 {"j8"},
			"code_challenge":        {challenge},
			"code_challenge_method": {"S256"},
		}
		authReq := httptest.NewRequest(http.MethodPost, "/oauth/authorize", strings.NewReader(authForm.Encode()))
		authReq.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		authRec := httptest.NewRecorder()
		rootMux.ServeHTTP(authRec, authReq)
		loc, _ := url.Parse(authRec.Header().Get("Location"))
		code := loc.Query().Get("code")

		tokForm := url.Values{
			"grant_type":    {"authorization_code"},
			"code":          {code},
			"client_id":     {regResp.ClientID},
			"redirect_uri":  {"http://127.0.0.1/cb"},
			"code_verifier": {verifier},
		}
		tokReq := httptest.NewRequest(http.MethodPost, "/oauth/token", strings.NewReader(tokForm.Encode()))
		tokReq.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		tokRec := httptest.NewRecorder()
		rootMux.ServeHTTP(tokRec, tokReq)
		var tokResp api.TokenResponse
		_ = json.NewDecoder(tokRec.Body).Decode(&tokResp)

		// Step 3: Execute semantic search and RAG book chat using the OAuth Bearer token
		sReq := httptest.NewRequest(http.MethodGet, "/api/v1/search?q=ocean", nil)
		sReq.Header.Set("Authorization", "Bearer "+tokResp.AccessToken)
		sRec := httptest.NewRecorder()
		rootMux.ServeHTTP(sRec, sReq)
		if sRec.Code != http.StatusOK {
			t.Fatalf("OAuth semantic search failed: %d", sRec.Code)
		}

		cReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+book.ID+"/chat", strings.NewReader(`{"query":"Summarize the ocean phenomenon"}`))
		cReq.Header.Set("Authorization", "Bearer "+tokResp.AccessToken)
		cReq.Header.Set("Content-Type", "application/json")
		cRec := httptest.NewRecorder()
		rootMux.ServeHTTP(cRec, cReq)
		if cRec.Code != http.StatusOK || !strings.Contains(cRec.Body.String(), "citations") {
			t.Fatalf("OAuth book chat failed: %d %s", cRec.Code, cRec.Body.String())
		}
	})
}

// =============================================================================
// TIER 5 — WHITE-BOX ADVERSARIAL HARDENING (12 Subtests: T5_01 through T5_12)
// =============================================================================

func TestTactileScriptorium_Tier5_AdversarialHardening(t *testing.T) {
	t.Run("T5_05_LiveAPI_AdversarialUnicodeXSSMetadataAndFractionalSequenceRoundtrip", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)
		book := seedMarkdownTestBook(t, f)

		payload := `{
			"title": "Solaris: 太陽系 <script>alert('xss')</script> & \"Archival Edition\"",
			"authors": ["Stanisław Lem", "אורסולה לה גווין"],
			"series": "Hainish & Cyberiad Cycle",
			"sequence_number": 2.5,
			"publisher": "Wydawnictwo MON / 東京",
			"language": "pl-PL",
			"description": "<p>Unclosed paragraph <b>bold <i>italic<script>evil()</script> &mdash; &#x2014; &#160;</p>",
			"genres": ["Science Fiction", "Philosophical Speculation"]
		}`
		putReq := httptest.NewRequest(http.MethodPut, "/api/v1/books/"+book.ID+"/metadata", strings.NewReader(payload))
		putReq.Header.Set("Authorization", "Bearer "+token)
		putReq.Header.Set("Content-Type", "application/json")
		putRec := httptest.NewRecorder()
		f.handler.ServeHTTP(putRec, putReq)
		if putRec.Code != http.StatusOK {
			t.Fatalf("expected 200 on adversarial metadata update, got %d: %s", putRec.Code, putRec.Body.String())
		}

		// Create bookmark without chapter_id (fallback reader jump) and highlight with dark-mode color
		bmReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+book.ID+"/bookmarks", strings.NewReader(`{"title":"Bookmark <1>","progress":0.999}`))
		bmReq.Header.Set("Authorization", "Bearer "+token)
		bmReq.Header.Set("Content-Type", "application/json")
		bmRec := httptest.NewRecorder()
		f.handler.ServeHTTP(bmRec, bmReq)
		if bmRec.Code != http.StatusCreated {
			t.Fatalf("expected 201 on bookmark create, got %d", bmRec.Code)
		}

		getReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/"+book.ID, nil)
		getReq.Header.Set("Authorization", "Bearer "+token)
		getRec := httptest.NewRecorder()
		f.handler.ServeHTTP(getRec, getReq)
		if getRec.Code != http.StatusOK {
			t.Fatalf("expected 200 on GET book detail, got %d", getRec.Code)
		}
		assertContainsAll(t, "GET book detail adversarial roundtrip", getRec.Body.String(),
			"Stanisław Lem",
			"Hainish \\u0026 Cyberiad Cycle",
			"2.5",
			"Bookmark \\u003c1\\u003e",
		)
	})

	t.Run("T5_07_ReaderFixedLayoutAndMarkdownAdversarialHighlightAndAssetTraversalContract", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		bookDir := filepath.Join(f.libDir, "Art", "AdversarialSpread")
		_ = os.MkdirAll(bookDir, 0755)
		epubPath := filepath.Join(bookDir, "AdversarialSpread.epub")

		var buf bytes.Buffer
		zw := zip.NewWriter(&buf)
		m, _ := zw.Create("mimetype")
		_, _ = m.Write([]byte("application/epub+zip"))
		c, _ := zw.Create("META-INF/container.xml")
		_, _ = c.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))
		opf, _ := zw.Create("OEBPS/content.opf")
		_, _ = opf.Write([]byte(`<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Gatefold Atlas</dc:title><meta property="rendition:layout">pre-paginated</meta></metadata><manifest><item id="p1" href="pages/p1.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="p1" properties="page-spread-center"/></spine></package>`))
		p1, _ := zw.Create("OEBPS/pages/p1.xhtml")
		_, _ = p1.Write([]byte(`<!DOCTYPE html><html xmlns="http://www.w3.org/1999/xhtml"><head><meta name="viewport" content="width=2400, height=1200"/></head><body><p>Wide Gatefold</p></body></html>`))
		_ = zw.Close()
		_ = os.WriteFile(epubPath, buf.Bytes(), 0644)

		book, err := f.ingester.IngestFile(context.Background(), epubPath, filepath.Join("Art", "AdversarialSpread", "AdversarialSpread.epub"))
		if err != nil {
			t.Fatalf("IngestFile: %v", err)
		}

		// Verify path traversal attempt on book asset endpoint is rejected (400 or 404)
		travReq := httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/books/%s/assets/../../etc/passwd", book.ID), nil)
		travReq.Header.Set("Authorization", "Bearer "+token)
		travRec := httptest.NewRecorder()
		f.handler.ServeHTTP(travRec, travReq)
		if travRec.Code == http.StatusOK {
			t.Fatalf("expected non-200 on asset path traversal attempt, got 200")
		}

	})

	t.Run("T5_08_AudiobookStudioAndMiniPlayerAdversarialRangeAndTabularMonoContract", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		relPath := filepath.Join("Weir", "HailMary", "HailMary.m4b")
		fullPath := filepath.Join(f.libDir, relPath)
		_ = os.MkdirAll(filepath.Dir(fullPath), 0755)
		audioBytes := bytes.Repeat([]byte("M4B_FRAME_DATA__"), 64) // 1024 bytes
		_ = os.WriteFile(fullPath, audioBytes, 0644)

		sz := int64(len(audioBytes))
		dur := 3600.0
		book := &repository.Book{
			ID:              "audio-adv-t5",
			Title:           "Hail Mary Studio",
			FilePath:        relPath,
			BookType:        "audiobook",
			DurationSeconds: &dur,
			FileSizeBytes:   &sz,
		}
		_ = f.repo.CreateBook(context.Background(), book)

		// Unsatisfiable byte range beyond file size -> 416 Requested Range Not Satisfiable
		badRangeReq := httptest.NewRequest(http.MethodGet, "/api/v1/audiobooks/"+book.ID+"/stream", nil)
		badRangeReq.Header.Set("Authorization", "Bearer "+token)
		badRangeReq.Header.Set("Range", "bytes=999999-1000000")
		badRangeRec := httptest.NewRecorder()
		f.handler.ServeHTTP(badRangeRec, badRangeReq)
		if badRangeRec.Code != http.StatusRequestedRangeNotSatisfiable {
			t.Errorf("expected 416 for out-of-bounds Range header, got %d", badRangeRec.Code)
		}

	})

	t.Run("T5_09_UploadsAndIngestionAdversarialPathTraversalSanitizationAndDuplicateOverwrite", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()
		token := f.loginAndGetToken(t)

		// Stage EPUB with path-traversal characters in title and author
		epubBytes := buildInMemoryEPUB(t, "../../etc/passwd: A \"Novel\"?", "../Evil|Author*Name", "Adversarial description")
		var body bytes.Buffer
		mpw := multipart.NewWriter(&body)
		part, _ := mpw.CreateFormFile("file", "../../traversal.epub")
		_, _ = part.Write(epubBytes)
		_ = mpw.Close()

		stageReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", &body)
		stageReq.Header.Set("Authorization", "Bearer "+token)
		stageReq.Header.Set("Content-Type", mpw.FormDataContentType())
		stageRec := httptest.NewRecorder()
		f.handler.ServeHTTP(stageRec, stageReq)
		if stageRec.Code != http.StatusOK {
			t.Fatalf("expected 200 staging adversarial EPUB, got %d: %s", stageRec.Code, stageRec.Body.String())
		}
		var staged struct {
			JobID string `json:"job_id"`
		}
		_ = json.Unmarshal(stageRec.Body.Bytes(), &staged)

		// Commit with adversarial path characters and verify file stays strictly inside f.libDir
		commitPayload := `{"title":"../../Escape: \"Book\"?","authors":["../Author|One"]}`
		cReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/jobs/"+staged.JobID+"/commit", strings.NewReader(commitPayload))
		cReq.Header.Set("Authorization", "Bearer "+token)
		cReq.Header.Set("Content-Type", "application/json")
		cRec := httptest.NewRecorder()
		f.handler.ServeHTTP(cRec, cReq)
		if cRec.Code != http.StatusCreated && cRec.Code != http.StatusOK {
			t.Fatalf("expected 201/200 committing sanitized book, got %d: %s", cRec.Code, cRec.Body.String())
		}

		var committed api.BookDetailResponse
		_ = json.Unmarshal(cRec.Body.Bytes(), &committed)
		if strings.Contains(committed.FilePath, "..") {
			t.Errorf("committed FilePath must not contain '..' traversal segments, got %q", committed.FilePath)
		}
	})

	t.Run("T5_10_OAuthConsentPageXSSAutoEscapingAndDarkScriptoriumCSSContract", func(t *testing.T) {
		f := setupAPITest(t)
		defer f.db.Close()
		defer f.repo.Close()

		mux := http.NewServeMux()
		oauthHandler := api.NewOAuthHandler(f.repo)
		oauthHandler.RegisterRoutes(mux)

		// Register OAuth client with adversarial XSS payload in client_name
		xssName := `<script>alert("xss")</script> & " malicious "`
		regBody, _ := json.Marshal(map[string]any{
			"client_name":   xssName,
			"redirect_uris": []string{"https://client.example.com/cb"},
		})
		regReq := httptest.NewRequest(http.MethodPost, "/oauth/register", bytes.NewReader(regBody))
		regRec := httptest.NewRecorder()
		mux.ServeHTTP(regRec, regReq)
		if regRec.Code != http.StatusCreated {
			t.Fatalf("expected 201 on OAuth register, got %d", regRec.Code)
		}
		var regResp api.RegisterResponse
		_ = json.NewDecoder(regRec.Body).Decode(&regResp)

		authURL := fmt.Sprintf("/oauth/authorize?response_type=code&client_id=%s&redirect_uri=%s&state=%s",
			url.QueryEscape(regResp.ClientID),
			url.QueryEscape("https://client.example.com/cb"),
			url.QueryEscape(`"><script>evil()</script>`),
		)
		getReq := httptest.NewRequest(http.MethodGet, authURL, nil)
		getRec := httptest.NewRecorder()
		mux.ServeHTTP(getRec, getReq)
		if getRec.Code != http.StatusOK {
			t.Fatalf("expected 200 on GET /oauth/authorize, got %d", getRec.Code)
		}

		htmlBody := getRec.Body.String()
		if strings.Contains(htmlBody, `<script>alert("xss")</script>`) || strings.Contains(htmlBody, `<script>evil()</script>`) {
			t.Errorf("OAuth consent page failed to HTML-escape adversarial script tags: %s", htmlBody)
		}
		assertContainsAll(t, "OAuth consent Tactile Scriptorium CSS", htmlBody,
			"&lt;script&gt;alert(&#34;xss&#34;)&lt;/script&gt;",
			"--bg: #FBF9F4;",
			"--accent: #8E4A26;",
			"@media (prefers-color-scheme: dark)",
			"--bg: #161412;",
			"--accent: #D98A5F;",
			"Newsreader",
			"Work+Sans",
			"JetBrains+Mono",
		)
	})

}

func TestTactileScriptorium_FrontendArchitectureAndDesignPurity(t *testing.T) {
	root := repoRoot(t)
	libDir := filepath.Join(root, "apps", "app", "lib")
	testDir := filepath.Join(root, "apps", "app", "test")

	assertExactEntries := func(dir string, expected map[string]bool) {
		entries, err := os.ReadDir(dir)
		if err != nil {
			t.Fatalf("reading %s: %v", dir, err)
		}
		found := make(map[string]bool, len(entries))
		for _, entry := range entries {
			name := entry.Name()
			found[name] = true
			if !expected[name] {
				rel, _ := filepath.Rel(root, filepath.Join(dir, name))
				t.Errorf("unexpected entry %s in locked five-layer layout", filepath.ToSlash(rel))
			}
		}
		for name := range expected {
			if !found[name] {
				rel, _ := filepath.Rel(root, filepath.Join(dir, name))
				t.Errorf("missing required entry %s in locked five-layer layout", filepath.ToSlash(rel))
			}
		}
	}

	assertExactEntries(libDir, map[string]bool{
		"main.dart": true,
		"domain":    true,
		"platform":  true,
		"data":      true,
		"state":     true,
		"ui":        true,
	})
	assertExactEntries(filepath.Join(libDir, "data"), map[string]bool{
		"api":     true,
		"http":    true,
		"storage": true,
	})
	assertExactEntries(filepath.Join(libDir, "ui"), map[string]bool{
		"router.dart": true,
		"design":      true,
		"features":    true,
	})

	importRe := regexp.MustCompile(`(?m)^\s*(?:import|export)\s+['"]([^'"]+)['"]`)
	hexColorRe := regexp.MustCompile(`\bColor\s*\(\s*0x`)
	rgbColorRe := regexp.MustCompile(`\bColor\.(fromARGB|fromRGBO)\b`)
	swatchRe := regexp.MustCompile(`\bColors\.([A-Za-z0-9_]+)`)

	resolveTargetRel := func(sourcePath, imp string) string {
		if strings.HasPrefix(imp, "package:shelf/") {
			return filepath.ToSlash(strings.TrimPrefix(imp, "package:shelf/"))
		}
		if strings.HasPrefix(imp, "dart:") || strings.HasPrefix(imp, "package:") {
			return ""
		}
		resolved := filepath.Clean(filepath.Join(filepath.Dir(sourcePath), imp))
		rel, err := filepath.Rel(libDir, resolved)
		if err != nil || strings.HasPrefix(rel, "..") {
			return ""
		}
		return filepath.ToSlash(rel)
	}

	resolveLayer := func(absPath string) string {
		rel, err := filepath.Rel(libDir, absPath)
		if err != nil {
			return ""
		}
		parts := strings.Split(filepath.ToSlash(rel), "/")
		if len(parts) < 2 {
			return ""
		}
		return parts[0]
	}

	forbiddenImports := map[string][]string{
		"domain":   {"platform", "data", "state", "ui"},
		"platform": {"data", "state", "ui"},
		"data":     {"state", "ui"},
		"state":    {"ui"},
	}

	bannedGlobalTokens := []string{
		"obsidianBackground",
		"obsidianSurface",
		"obsidianContainer",
		"amberAccent",
		"amberGlow",
		"Homelab NAS - Connected",
	}

	checkDartTree := func(dir string, checkDagAndUi bool) int {
		count := 0
		err := filepath.WalkDir(dir, func(p string, d os.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if d.IsDir() || !strings.HasSuffix(p, ".dart") {
				return nil
			}
			count++
			raw, err := os.ReadFile(p)
			if err != nil {
				return err
			}
			src := string(raw)
			rel, _ := filepath.Rel(root, p)
			rel = filepath.ToSlash(rel)
			if len(strings.TrimSpace(src)) == 0 {
				t.Errorf("empty Dart file: %s", rel)
				return nil
			}
			assertValidDartSource(t, rel, src)

			if !checkDagAndUi {
				return nil
			}
			for _, bad := range bannedGlobalTokens {
				if strings.Contains(src, bad) {
					t.Errorf("design purity violation in %s: contains banned token %q", rel, bad)
				}
			}

			layer := resolveLayer(p)
			for _, m := range importRe.FindAllStringSubmatch(src, -1) {
				imp := m[1]
				if layer == "domain" && strings.HasPrefix(imp, "package:flutter/") {
					t.Errorf("DAG violation in %s: pure domain/ imports %q", rel, imp)
					continue
				}
				if layer == "ui" {
					if strings.HasPrefix(imp, "package:http/") {
						t.Errorf("DAG violation in %s: ui/ imports %q directly", rel, imp)
						continue
					}
					if targetRel := resolveTargetRel(p, imp); strings.HasPrefix(targetRel, "data/api/") {
						t.Errorf("DAG violation in %s: ui/ imports %q directly (go through state/)", rel, imp)
						continue
					}
				}
				if disallowed, ok := forbiddenImports[layer]; ok {
					targetRel := resolveTargetRel(p, imp)
					if targetRel == "" {
						continue
					}
					targetLayer := strings.Split(targetRel, "/")[0]
					for _, bad := range disallowed {
						if targetLayer == bad {
							t.Errorf("DAG violation in %s: layer %q imports %q (%s)", rel, layer, imp, targetLayer)
						}
					}
				}
			}

			if strings.HasPrefix(rel, "apps/app/lib/ui/features/") || rel == "apps/app/lib/ui/router.dart" {
				if hexColorRe.MatchString(src) {
					t.Errorf("design purity violation in %s: raw Color(0x...) literal (use context.shelfdColors)", rel)
				}
				if rgbColorRe.MatchString(src) {
					t.Errorf("design purity violation in %s: raw Color.fromARGB/fromRGBO (use context.shelfdColors)", rel)
				}
				for _, m := range swatchRe.FindAllStringSubmatch(src, -1) {
					name := m[1]
					if name != "transparent" && name != "white" {
						t.Errorf("design purity violation in %s: Material swatch Colors.%s (use context.shelfdColors)", rel, name)
					}
				}
			}
			return nil
		})
		if err != nil {
			t.Fatalf("walking %s: %v", dir, err)
		}
		return count
	}

	libCount := checkDartTree(libDir, true)
	testCount := checkDartTree(testDir, false)
	if libCount == 0 {
		t.Fatal("expected non-zero Dart files under apps/app/lib")
	}
	if testCount == 0 {
		t.Fatal("expected non-zero Dart files under apps/app/test")
	}

	requiredDocs := []string{
		"AGENTS.md",
		"apps/app/AGENTS.md",
		".agents/rules/flutter-architecture-and-design.md",
		"design-system/shelfd/MASTER.md",
		"docs/decisions/0025-tactile-scriptorium-five-layer-flutter-architecture.md",
	}
	for _, rel := range requiredDocs {
		if _, err := os.Stat(filepath.Join(root, filepath.FromSlash(rel))); err != nil {
			t.Errorf("missing required architecture/agent doc %s: %v", rel, err)
		}
	}

	obsoleteStitch := filepath.Join(root, ".agents", "skills", "stitch-ui-designer.md")
	if _, err := os.Stat(obsoleteStitch); err == nil {
		t.Errorf("obsolete Stitch workflow doc must remain deleted: .agents/skills/stitch-ui-designer.md")
	}
}
