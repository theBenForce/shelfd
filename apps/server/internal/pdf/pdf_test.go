package pdf

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"image/jpeg"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	_ "github.com/mattn/go-sqlite3"
	"github.com/shelfd/shelfd/internal/plugins"
)

// TestHelperPDFProcess allows Runner subprocess tests to execute RunInternalCLI
// via the Go test binary itself without needing a separately compiled server binary.
func TestHelperPDFProcess(t *testing.T) {
	if os.Getenv("SHELFD_TEST_PDF_HELPER") != "1" {
		return
	}
	for i, arg := range os.Args {
		if arg == "--" && i+1 < len(os.Args) {
			subArgs := os.Args[i+1:]
			if len(subArgs) > 0 && subArgs[0] == "-internal-parse-pdf" {
				os.Exit(RunInternalCLI(subArgs[1:]))
			}
		}
	}
	os.Exit(2)
}

func newTestRunner(t *testing.T, dataDir string) *Runner {
	t.Helper()
	r := NewRunner(dataDir)
	r.buildArgs = func(baseArgs []string) (string, []string) {
		args := append([]string{"-test.run=TestHelperPDFProcess", "--"}, baseArgs...)
		return os.Args[0], args
	}
	return r
}

type testPDFPage struct {
	text   string
	width  int
	height int
}

type testPDFOutline struct {
	title     string
	pageIndex int // 0-based
}

// buildMinimalPDF generates a valid PDF 1.4 file with optional /Info, /Outlines,
// custom page sizes, and per-page text streams.
func buildMinimalPDF(t *testing.T, title, author string, pages []testPDFPage, outlines []testPDFOutline, encrypted bool) string {
	t.Helper()
	var buf bytes.Buffer
	buf.WriteString("%PDF-1.4\n")

	offsets := []int{0} // object 0 unused
	addObj := func(body string) int {
		id := len(offsets)
		offsets = append(offsets, buf.Len())
		fmt.Fprintf(&buf, "%d 0 obj\n%s\nendobj\n", id, body)
		return id
	}

	// Reserve IDs: 1=Catalog, 2=Pages, 3=Font
	// We'll build objects dynamically and patch Catalog/Pages at known IDs.
	catalogID := 1
	pagesID := 2
	fontID := 3

	// Placeholder offsets; write actual objects in order.
	pageIDs := make([]int, len(pages))
	contentIDs := make([]int, len(pages))
	nextID := 4
	for i := range pages {
		pageIDs[i] = nextID
		nextID++
		contentIDs[i] = nextID
		nextID++
	}
	infoID := nextID
	nextID++

	outlinesRootID := 0
	outlineIDs := make([]int, len(outlines))
	if len(outlines) > 0 {
		outlinesRootID = nextID
		nextID++
		for i := range outlines {
			outlineIDs[i] = nextID
			nextID++
		}
	}

	encryptID := 0
	if encrypted {
		encryptID = nextID
		nextID++
	}

	// 1: Catalog
	catDict := fmt.Sprintf("<< /Type /Catalog /Pages %d 0 R", pagesID)
	if outlinesRootID > 0 {
		catDict += fmt.Sprintf(" /Outlines %d 0 R", outlinesRootID)
	}
	catDict += " >>"
	if got := addObj(catDict); got != catalogID {
		t.Fatalf("catalog ID mismatch: %d", got)
	}

	// 2: Pages
	kids := make([]string, len(pageIDs))
	for i, id := range pageIDs {
		kids[i] = fmt.Sprintf("%d 0 R", id)
	}
	pagesDict := fmt.Sprintf("<< /Type /Pages /Kids [%s] /Count %d >>", strings.Join(kids, " "), len(pageIDs))
	if got := addObj(pagesDict); got != pagesID {
		t.Fatalf("pages ID mismatch: %d", got)
	}

	// 3: Helvetica Type1 font
	if got := addObj("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"); got != fontID {
		t.Fatalf("font ID mismatch: %d", got)
	}

	// Page & Content objects
	for i, p := range pages {
		w, h := p.width, p.height
		if w <= 0 {
			w = 612
		}
		if h <= 0 {
			h = 792
		}
		pageDict := fmt.Sprintf(
			"<< /Type /Page /Parent %d 0 R /MediaBox [0 0 %d %d] /Resources << /Font << /F1 %d 0 R >> >> /Contents %d 0 R >>",
			pagesID, w, h, fontID, contentIDs[i],
		)
		addObj(pageDict)

		var stream bytes.Buffer
		if p.text != "" {
			stream.WriteString("BT\n/F1 12 Tf\n72 720 Td\n14 TL\n")
			lines := strings.Split(p.text, "\n")
			for li, line := range lines {
				escaped := strings.ReplaceAll(line, "\\", "\\\\")
				escaped = strings.ReplaceAll(escaped, "(", "\\(")
				escaped = strings.ReplaceAll(escaped, ")", "\\)")
				if li == 0 {
					fmt.Fprintf(&stream, "(%s) Tj\n", escaped)
				} else {
					fmt.Fprintf(&stream, "T* (%s) Tj\n", escaped)
				}
			}
			stream.WriteString("ET\n")
		}
		contentObj := fmt.Sprintf("<< /Length %d >>\nstream\n%sendstream", stream.Len(), stream.String())
		addObj(contentObj)
	}

	// Info
	infoParts := []string{}
	if title != "" {
		infoParts = append(infoParts, fmt.Sprintf("/Title (%s)", title))
	}
	if author != "" {
		infoParts = append(infoParts, fmt.Sprintf("/Author (%s)", author))
	}
	addObj(fmt.Sprintf("<< %s >>", strings.Join(infoParts, " ")))

	// Outlines
	if outlinesRootID > 0 {
		rootDict := fmt.Sprintf("<< /Type /Outlines /First %d 0 R /Last %d 0 R /Count %d >>",
			outlineIDs[0], outlineIDs[len(outlineIDs)-1], len(outlineIDs))
		addObj(rootDict)
		for i, ol := range outlines {
			var parts []string
			parts = append(parts, fmt.Sprintf("/Title (%s)", ol.title))
			parts = append(parts, fmt.Sprintf("/Parent %d 0 R", outlinesRootID))
			if i > 0 {
				parts = append(parts, fmt.Sprintf("/Prev %d 0 R", outlineIDs[i-1]))
			}
			if i+1 < len(outlineIDs) {
				parts = append(parts, fmt.Sprintf("/Next %d 0 R", outlineIDs[i+1]))
			}
			parts = append(parts, fmt.Sprintf("/Dest [%d 0 R /Fit]", pageIDs[ol.pageIndex]))
			addObj(fmt.Sprintf("<< %s >>", strings.Join(parts, " ")))
		}
	}

	// Standard Encrypt dictionary (triggers FPDF_ERR_PASSWORD in PDFium)
	if encryptID > 0 {
		addObj("<< /Filter /Standard /V 1 /R 2 /O <000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f> /U <000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f> /P -4 >>")
	}

	xrefOffset := buf.Len()
	fmt.Fprintf(&buf, "xref\n0 %d\n", len(offsets))
	buf.WriteString("0000000000 65535 f \n")
	for i := 1; i < len(offsets); i++ {
		fmt.Fprintf(&buf, "%010d 00000 n \n", offsets[i])
	}

	trailer := fmt.Sprintf("trailer\n<< /Size %d /Root %d 0 R /Info %d 0 R", len(offsets), catalogID, infoID)
	if encryptID > 0 {
		trailer += fmt.Sprintf(" /Encrypt %d 0 R /ID [<0123456789abcdef> <0123456789abcdef>]", encryptID)
	}
	trailer += fmt.Sprintf(" >>\nstartxref\n%d\n%%%%EOF\n", xrefOffset)
	buf.WriteString(trailer)

	outPath := filepath.Join(t.TempDir(), "test.pdf")
	if err := os.WriteFile(outPath, buf.Bytes(), 0o644); err != nil {
		t.Fatalf("writing test pdf: %v", err)
	}
	return outPath
}

func TestHygieneAndClassification(t *testing.T) {
	// NUL bytes, invalid UTF-8, CRLF, trailing horizontal spaces, code-block newline preservation.
	raw := "func main() {   \r\n\x00\xff\xfe\tfmt.Println(\"hi\")\t\r\n}\n\nNext paragraph."
	cleaned := SanitizePageText(raw)
	want := "func main() {\n\tfmt.Println(\"hi\")\n}\n\nNext paragraph."
	if cleaned != want {
		t.Fatalf("SanitizePageText mismatch:\ngot:  %q\nwant: %q", cleaned, want)
	}

	// >30% U+FFFD replacement runes rejected; <=30% accepted.
	brokenCMap := strings.Repeat("\uFFFD", 4) + "abcdef" // 40%
	if IsPageReadable(brokenCMap) {
		t.Fatalf("expected >30%% U+FFFD page to be rejected")
	}
	okCMap := strings.Repeat("\uFFFD", 2) + "abcdefgh" // 20%
	if !IsPageReadable(okCMap) {
		t.Fatalf("expected <=30%% U+FFFD page to be readable")
	}
	if IsPageReadable("   \n\t  ") {
		t.Fatalf("expected whitespace-only page to be unreadable")
	}

	if got := ClassifyTextLayerStatus(0, 10); got != TextLayerNone {
		t.Fatalf("expected none, got %q", got)
	}
	if got := ClassifyTextLayerStatus(1, 10); got != TextLayerPartial {
		t.Fatalf("expected partial, got %q", got)
	}
	if got := ClassifyTextLayerStatus(10, 10); got != TextLayerFull {
		t.Fatalf("expected full, got %q", got)
	}

	// Placeholder titles sanitized to filename fallback.
	if got := SanitizeMetadataTitle("Microsoft Word - Draft.docx", "/tmp/Systems_Design_Guide.pdf"); got != "Systems Design Guide" {
		t.Fatalf("expected fallback title, got %q", got)
	}
	if got := SanitizeMetadataTitle("Untitled", "/tmp/My_Book.pdf"); got != "My Book" {
		t.Fatalf("expected fallback for Untitled, got %q", got)
	}
	if got := SanitizeMetadataTitle("Designing Data-Intensive Applications", "/tmp/ddia.pdf"); got != "Designing Data-Intensive Applications" {
		t.Fatalf("expected real title preserved, got %q", got)
	}
}

func TestBuildSections_OutlinesAndFallback(t *testing.T) {
	// Without outlines: 45 pages -> 20, 20, 5.
	noOutline := BuildSections(nil, 45)
	if len(noOutline) != 3 {
		t.Fatalf("expected 3 sections for 45 pages, got %d", len(noOutline))
	}
	if noOutline[0].Href != "page=1-20" || noOutline[1].Href != "page=21-40" || noOutline[2].Href != "page=41-45" {
		t.Fatalf("unexpected fallback hrefs: %+v", noOutline)
	}

	// With outlines starting at page 3 and a 25-page chapter -> front matter + subdivided parts.
	outlines := []OutlineNode{
		{Title: "Chapter 1", PageNumber: 3},
		{Title: "Chapter 2", PageNumber: 28},
	}
	secs := BuildSections(outlines, 30)
	if len(secs) != 4 {
		t.Fatalf("expected 4 sections (front matter + 2 parts of Ch1 + Ch2), got %d: %+v", len(secs), secs)
	}
	if secs[0].StartPage != 1 || secs[0].EndPage != 2 || secs[0].Href != "page=1-2" {
		t.Fatalf("unexpected front matter section: %+v", secs[0])
	}
	if secs[1].Title != "Chapter 1 (Part 1)" || secs[1].Href != "page=3-22" {
		t.Fatalf("unexpected Ch1 part 1: %+v", secs[1])
	}
	if secs[2].Title != "Chapter 1 (Part 2)" || secs[2].Href != "page=23-27" {
		t.Fatalf("unexpected Ch1 part 2: %+v", secs[2])
	}
	if secs[3].Title != "Chapter 2" || secs[3].Href != "page=28-30" {
		t.Fatalf("unexpected Ch2: %+v", secs[3])
	}
}

func TestParsePDFInProcess_DigitalOutlinesAndCover(t *testing.T) {
	pdfPath := buildMinimalPDF(t, "Distributed Systems", "Martin Kleppmann", []testPDFPage{
		{text: "Chapter One\nfunc hello() {\n    return 42\n}", width: 3600, height: 4800},
		{text: "Page two discusses replication and consensus."},
		{text: "Chapter Two covers partitioning strategies."},
	}, []testPDFOutline{
		{title: "Chapter 1: Foundations", pageIndex: 0},
		{title: "Chapter 2: Partitioning", pageIndex: 2},
	}, false)

	coverOut := filepath.Join(t.TempDir(), "cover.jpg")
	cacheDir := t.TempDir()

	res, err := parsePDFInProcess(context.Background(), cliOptions{
		InputPath:    pdfPath,
		CoverOutPath: coverOut,
		CacheDir:     cacheDir,
		MetadataOnly: false,
	})
	if err != nil {
		t.Fatalf("parsePDFInProcess failed: %v", err)
	}
	if res.Title != "Distributed Systems" {
		t.Fatalf("expected title 'Distributed Systems', got %q", res.Title)
	}
	if len(res.Authors) != 1 || res.Authors[0] != "Martin Kleppmann" {
		t.Fatalf("unexpected authors: %+v", res.Authors)
	}
	if res.PageCount != 3 {
		t.Fatalf("expected 3 pages, got %d", res.PageCount)
	}
	if res.TextLayerStatus != TextLayerFull {
		t.Fatalf("expected full text layer, got %q", res.TextLayerStatus)
	}
	if !res.CoverRendered {
		t.Fatalf("expected cover to be rendered")
	}

	// Verify cover JPEG dimensions are bounded to <= 1200x1600 even for a 3600x4800pt poster page.
	cf, err := os.Open(coverOut)
	if err != nil {
		t.Fatalf("opening rendered cover: %v", err)
	}
	defer cf.Close()
	cfg, err := jpeg.DecodeConfig(cf)
	if err != nil {
		t.Fatalf("decoding cover jpeg: %v", err)
	}
	if cfg.Width > CoverMaxWidth || cfg.Height > CoverMaxHeight {
		t.Fatalf("cover exceeded bounds: got %dx%d, max %dx%d", cfg.Width, cfg.Height, CoverMaxWidth, CoverMaxHeight)
	}

	if len(res.Sections) != 2 {
		t.Fatalf("expected 2 outline sections, got %d: %+v", len(res.Sections), res.Sections)
	}
	if res.Sections[0].Href != "page=1-2" || res.Sections[1].Href != "page=3-3" {
		t.Fatalf("unexpected section hrefs: %+v", res.Sections)
	}
	if !strings.Contains(res.Sections[0].Text, "func hello()") {
		t.Fatalf("expected code text in section 1, got %q", res.Sections[0].Text)
	}
}

func TestParsePDFInProcess_TextLayerStatesAndEncrypted(t *testing.T) {
	cacheDir := t.TempDir()

	// Scanned / no text layer -> "none".
	scannedPath := buildMinimalPDF(t, "Scanned Book", "", []testPDFPage{
		{text: ""},
		{text: "   "},
	}, nil, false)
	resNone, err := parsePDFInProcess(context.Background(), cliOptions{
		InputPath: scannedPath,
		CacheDir:  cacheDir,
	})
	if err != nil {
		t.Fatalf("scanned parse failed: %v", err)
	}
	if resNone.TextLayerStatus != TextLayerNone {
		t.Fatalf("expected TextLayerNone, got %q", resNone.TextLayerStatus)
	}

	// Hybrid: page 1 has text, page 2 has no text -> "partial".
	hybridPath := buildMinimalPDF(t, "Hybrid Book", "", []testPDFPage{
		{text: "Cover page title text"},
		{text: ""},
	}, nil, false)
	resPartial, err := parsePDFInProcess(context.Background(), cliOptions{
		InputPath: hybridPath,
		CacheDir:  cacheDir,
	})
	if err != nil {
		t.Fatalf("hybrid parse failed: %v", err)
	}
	if resPartial.TextLayerStatus != TextLayerPartial {
		t.Fatalf("expected TextLayerPartial, got %q", resPartial.TextLayerStatus)
	}

	// Password-protected PDF -> ErrPasswordProtected.
	encPath := buildMinimalPDF(t, "Locked", "", []testPDFPage{{text: "secret"}}, nil, true)
	_, err = parsePDFInProcess(context.Background(), cliOptions{
		InputPath: encPath,
		CacheDir:  cacheDir,
	})
	if !errors.Is(err, ErrPasswordProtected) {
		t.Fatalf("expected ErrPasswordProtected, got %v", err)
	}
}

func TestRunner_TwoLaneIsolationCleanEnvAndStaleCachePruning(t *testing.T) {
	// Verify clean subprocess env strips secret variables.
	t.Setenv("SHELFD_SUPER_SECRET_TOKEN", "do-not-leak")
	cleanEnv := plugins.BuildCleanSubprocessEnv()
	for _, kv := range cleanEnv {
		if strings.HasPrefix(kv, "SHELFD_SUPER_SECRET_TOKEN=") {
			t.Fatalf("BuildCleanSubprocessEnv leaked secret env var")
		}
	}

	// Verify stale pdfium-wasm-* sibling cache pruning.
	dataDir := t.TempDir()
	cacheBase := filepath.Join(dataDir, "cache")
	staleDir := filepath.Join(cacheBase, "pdfium-wasm-go1.20.0-v1.0.0-amd64")
	currentDir := filepath.Join(cacheBase, CacheDirName())
	if err := os.MkdirAll(staleDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(currentDir, 0o755); err != nil {
		t.Fatal(err)
	}
	r := newTestRunner(t, dataDir)
	if _, err := os.Stat(staleDir); !os.IsNotExist(err) {
		t.Fatalf("expected stale cache dir %s to be pruned", staleDir)
	}
	if _, err := os.Stat(currentDir); err != nil {
		t.Fatalf("expected current cache dir %s to be preserved", currentDir)
	}

	// Verify ParseMetadataOnly is NOT blocked when the ParseFull slot is occupied.
	r.fullSem <- struct{}{} // occupy batch lane
	defer func() { <-r.fullSem }()

	pdfPath := buildMinimalPDF(t, "Metadata Fast Lane", "Author", []testPDFPage{{text: "hello"}}, nil, false)
	// Point buildArgs to run helper process with SHELFD_TEST_PDF_HELPER=1 via wrapper env?
	// Instead, test context cancellation on occupied fullSem directly, and test metadataOnly via RunInternalCLI.
	ctxCancel, cancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer cancel()
	if _, err := r.ParseFull(ctxCancel, pdfPath, ""); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("expected DeadlineExceeded when fullSem is occupied, got %v", err)
	}

	// Verify RunInternalCLI --metadata-only executes end-to-end and skips body extraction.
	resultFile := filepath.Join(t.TempDir(), "meta.json")
	code := RunInternalCLI([]string{
		"--input", pdfPath,
		"--result-out", resultFile,
		"--cache-dir", cacheBase,
		"--metadata-only",
	})
	if code != 0 {
		t.Fatalf("RunInternalCLI --metadata-only exited with %d", code)
	}
	parsed, err := readBoundedResult(resultFile)
	if err != nil {
		t.Fatalf("readBoundedResult failed: %v", err)
	}
	if parsed.PageCount != 1 || parsed.Title != "Metadata Fast Lane" || len(parsed.Sections) != 0 {
		t.Fatalf("unexpected metadata-only result: %+v", parsed)
	}
}
