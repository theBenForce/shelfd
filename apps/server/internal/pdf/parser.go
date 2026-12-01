package pdf

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"image/jpeg"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"strings"
	"syscall"
	"time"

	"github.com/klippa-app/go-pdfium"
	pdfiumerrors "github.com/klippa-app/go-pdfium/errors"
	"github.com/klippa-app/go-pdfium/requests"
	"github.com/klippa-app/go-pdfium/responses"
	"github.com/klippa-app/go-pdfium/webassembly"
	"github.com/tetratelabs/wazero"
)

const (
	// PDFiumVersion pins the cache key segment to the go-pdfium module version.
	PDFiumVersion = "v1.19.0"

	// MaxResultBytes caps the serialized extraction JSON written by the child process.
	MaxResultBytes = 32 * 1024 * 1024 // 32 MiB

	// CoverMaxWidth and CoverMaxHeight bound page-1 cover rasterization while preserving aspect ratio.
	CoverMaxWidth    = 1200
	CoverMaxHeight   = 1600
	CoverJPEGQuality = 85

	// ChildSoftMemoryLimitBytes gives wazero's Go-heap linear memory slice headroom
	// without Go GC thrashing while keeping worst-case child RSS < 450 MiB.
	ChildSoftMemoryLimitBytes = 384 << 20 // 384 MiB

	// WASM linear memory limits in 64 KiB pages.
	MetadataWasmMemoryPages = 2048 // 128 MiB
	FullWasmMemoryPages     = 4096 // 256 MiB

	errorCodePasswordProtected = "password_protected"
	errorCodeInvalidPDF        = "invalid_pdf"
)

var (
	ErrPasswordProtected = errors.New("pdf is password-protected")
	ErrInvalidPDF        = errors.New("invalid or corrupted pdf")
	ErrResultTooLarge    = errors.New("pdf extraction result exceeds 32 MiB limit")
)

// PageText holds cleaned text extracted from a single 1-based PDF page.
type PageText struct {
	PageNumber int    `json:"page_number"`
	Text       string `json:"text"`
}

// SectionResult represents one partitioned PDF section with its cleaned per-page text.
type SectionResult struct {
	Index     int        `json:"index"`
	Title     string     `json:"title"`
	StartPage int        `json:"start_page"`
	EndPage   int        `json:"end_page"`
	Href      string     `json:"href"`
	Text      string     `json:"text,omitempty"`
	Pages     []PageText `json:"pages,omitempty"`
}

// ParseResult is the bounded JSON contract emitted by the -internal-parse-pdf subprocess.
type ParseResult struct {
	Title           string          `json:"title,omitempty"`
	Authors         []string        `json:"authors,omitempty"`
	Subject         string          `json:"subject,omitempty"`
	Creator         string          `json:"creator,omitempty"`
	PageCount       int             `json:"page_count"`
	TextLayerStatus string          `json:"text_layer_status,omitempty"`
	Outlines        []OutlineNode   `json:"outlines,omitempty"`
	Sections        []SectionResult `json:"sections,omitempty"`
	CoverRendered   bool            `json:"cover_rendered"`
	Truncated       bool            `json:"truncated,omitempty"`
	ErrorCode       string          `json:"error_code,omitempty"`
	ErrorMessage    string          `json:"error_message,omitempty"`
}

// CacheDirName returns the versioned wazero compilation cache directory name.
func CacheDirName() string {
	return fmt.Sprintf("pdfium-wasm-%s-%s-%s", runtime.Version(), PDFiumVersion, runtime.GOARCH)
}

type cliOptions struct {
	InputPath    string
	CoverOutPath string
	ResultOut    string
	CacheDir     string
	MetadataOnly bool
}

// RunInternalCLI executes the isolated `-internal-parse-pdf` worker process.
// It returns the process exit code (0 on success).
func RunInternalCLI(args []string) int {
	debug.SetMemoryLimit(ChildSoftMemoryLimitBytes)

	fs := flag.NewFlagSet("internal-parse-pdf", flag.ContinueOnError)
	var opts cliOptions
	fs.StringVar(&opts.InputPath, "input", "", "Path to input PDF file")
	fs.StringVar(&opts.CoverOutPath, "cover-out", "", "Optional output path for rendered JPEG cover")
	fs.StringVar(&opts.ResultOut, "result-out", "", "Output path for extraction JSON result")
	fs.StringVar(&opts.CacheDir, "cache-dir", "", "Base directory for wazero compilation cache")
	fs.BoolVar(&opts.MetadataOnly, "metadata-only", false, "Extract only metadata, page count, and optional cover")

	if err := fs.Parse(args); err != nil {
		fmt.Fprintf(os.Stderr, "internal-parse-pdf: %v\n", err)
		return 2
	}
	if strings.TrimSpace(opts.InputPath) == "" || strings.TrimSpace(opts.ResultOut) == "" {
		fmt.Fprintln(os.Stderr, "internal-parse-pdf: --input and --result-out are required")
		return 2
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	res, err := parsePDFInProcess(ctx, opts)
	if err != nil {
		errRes := &ParseResult{ErrorMessage: err.Error()}
		switch {
		case errors.Is(err, ErrPasswordProtected):
			errRes.ErrorCode = errorCodePasswordProtected
		case errors.Is(err, ErrInvalidPDF):
			errRes.ErrorCode = errorCodeInvalidPDF
		default:
			errRes.ErrorCode = "parse_error"
		}
		_ = writeResultFile(opts.ResultOut, errRes)
		fmt.Fprintf(os.Stderr, "internal-parse-pdf: %v\n", err)
		return 1
	}

	if err := writeResultFile(opts.ResultOut, res); err != nil {
		fmt.Fprintf(os.Stderr, "internal-parse-pdf: writing result: %v\n", err)
		return 1
	}
	return 0
}

func writeResultFile(path string, res *ParseResult) error {
	data, err := json.Marshal(res)
	if err != nil {
		return fmt.Errorf("marshaling parse result: %w", err)
	}
	if len(data) > MaxResultBytes {
		return ErrResultTooLarge
	}
	return os.WriteFile(path, data, 0o600)
}

func openCompilationCache(baseDir string) (wazero.CompilationCache, func()) {
	candidates := make([]string, 0, 2)
	if strings.TrimSpace(baseDir) != "" {
		candidates = append(candidates, filepath.Join(baseDir, CacheDirName()))
	}
	candidates = append(candidates, filepath.Join(os.TempDir(), CacheDirName()))

	for _, dir := range candidates {
		if err := os.MkdirAll(dir, 0o700); err != nil {
			continue
		}
		cache, err := wazero.NewCompilationCacheWithDir(dir)
		if err == nil {
			return cache, func() { _ = cache.Close(context.Background()) }
		}
	}
	return nil, func() {}
}

func parsePDFInProcess(ctx context.Context, opts cliOptions) (*ParseResult, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}

	f, err := os.Open(opts.InputPath)
	if err != nil {
		return nil, fmt.Errorf("opening pdf: %w", err)
	}
	defer f.Close()

	fi, err := f.Stat()
	if err != nil {
		return nil, fmt.Errorf("stat pdf: %w", err)
	}
	if fi.Size() == 0 {
		return nil, ErrInvalidPDF
	}

	memPages := uint32(FullWasmMemoryPages)
	if opts.MetadataOnly {
		memPages = uint32(MetadataWasmMemoryPages)
	}

	rtCfg := wazero.NewRuntimeConfig().
		WithMemoryLimitPages(memPages).
		WithCloseOnContextDone(true)

	cache, closeCache := openCompilationCache(opts.CacheDir)
	defer closeCache()
	if cache != nil {
		rtCfg = rtCfg.WithCompilationCache(cache)
	}

	pool, err := webassembly.Init(webassembly.Config{
		MinIdle:       0,
		MaxIdle:       1,
		MaxTotal:      1,
		FSConfig:      wazero.NewFSConfig(),
		RuntimeConfig: rtCfg,
	})
	if err != nil {
		return nil, fmt.Errorf("initializing pdfium wasm runtime: %w", err)
	}
	defer pool.Close()

	inst, err := pool.GetInstance(10 * time.Second)
	if err != nil {
		return nil, fmt.Errorf("acquiring pdfium instance: %w", err)
	}
	defer inst.Close()

	doc, err := inst.OpenDocument(&requests.OpenDocument{
		FileReader:     f,
		FileReaderSize: fi.Size(),
	})
	if err != nil {
		return nil, classifyOpenError(err)
	}
	defer func() {
		_, _ = inst.FPDF_CloseDocument(&requests.FPDF_CloseDocument{Document: doc.Document})
	}()

	pageCountResp, err := inst.FPDF_GetPageCount(&requests.FPDF_GetPageCount{Document: doc.Document})
	if err != nil {
		return nil, fmt.Errorf("reading page count: %w", err)
	}
	pageCount := pageCountResp.PageCount

	rawTitle := readMetaText(inst, doc, "Title")
	rawAuthor := readMetaText(inst, doc, "Author")
	rawSubject := readMetaText(inst, doc, "Subject")
	rawCreator := readMetaText(inst, doc, "Creator")

	result := &ParseResult{
		Title:     SanitizeMetadataTitle(rawTitle, opts.InputPath),
		Authors:   parsePDFAuthors(rawAuthor),
		Subject:   SanitizePageText(rawSubject),
		Creator:   SanitizePageText(rawCreator),
		PageCount: pageCount,
	}

	if strings.TrimSpace(opts.CoverOutPath) != "" && pageCount > 0 {
		if err := renderCoverJPEG(inst, doc, opts.CoverOutPath); err == nil {
			result.CoverRendered = true
		}
	}

	if opts.MetadataOnly {
		return result, nil
	}

	if err := ctx.Err(); err != nil {
		return nil, err
	}

	// Extract /Outlines bookmarks.
	if bmResp, bmErr := inst.GetBookmarks(&requests.GetBookmarks{Document: doc.Document}); bmErr == nil && bmResp != nil {
		result.Outlines = convertBookmarks(bmResp.Bookmarks, pageCount)
	}

	sections := BuildSections(result.Outlines, pageCount)
	sectionResults := make([]SectionResult, len(sections))
	for i, s := range sections {
		sectionResults[i] = SectionResult{
			Index:     s.Index,
			Title:     s.Title,
			StartPage: s.StartPage,
			EndPage:   s.EndPage,
			Href:      s.Href,
		}
	}

	// Budget raw text bytes so marshaled JSON (including structure + escaping + duplicate Section.Text)
	// stays comfortably below MaxResultBytes (32 MiB).
	const maxRawTextBudget = 12 * 1024 * 1024 // 12 MiB raw text (~24 MiB with Pages + Section.Text + JSON)
	usedTextBytes := 0
	validPages := 0

	secCursor := 0
	for pageIdx := 0; pageIdx < pageCount; pageIdx++ {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		pageNum := pageIdx + 1
		txtResp, txtErr := inst.GetPageText(&requests.GetPageText{
			Page: requests.Page{
				ByIndex: &requests.PageByIndex{
					Document: doc.Document,
					Index:    pageIdx,
				},
			},
		})
		if txtErr != nil || txtResp == nil {
			continue
		}
		cleaned := SanitizePageText(txtResp.Text)
		if !IsPageReadable(cleaned) {
			continue
		}
		validPages++

		if usedTextBytes >= maxRawTextBudget {
			result.Truncated = true
			continue
		}
		if usedTextBytes+len(cleaned) > maxRawTextBudget {
			remaining := maxRawTextBudget - usedTextBytes
			cleaned = truncateValidUTF8(cleaned, remaining)
			result.Truncated = true
		}
		usedTextBytes += len(cleaned)

		for secCursor < len(sectionResults) && sectionResults[secCursor].EndPage < pageNum {
			secCursor++
		}
		if secCursor < len(sectionResults) &&
			pageNum >= sectionResults[secCursor].StartPage &&
			pageNum <= sectionResults[secCursor].EndPage {
			sectionResults[secCursor].Pages = append(sectionResults[secCursor].Pages, PageText{
				PageNumber: pageNum,
				Text:       cleaned,
			})
		}
	}

	for i := range sectionResults {
		if len(sectionResults[i].Pages) == 0 {
			continue
		}
		var sb strings.Builder
		for j, p := range sectionResults[i].Pages {
			if j > 0 {
				sb.WriteString("\n\n")
			}
			sb.WriteString(p.Text)
		}
		sectionResults[i].Text = sb.String()
	}

	result.Sections = sectionResults
	result.TextLayerStatus = ClassifyTextLayerStatus(validPages, pageCount)
	return result, nil
}

func classifyOpenError(err error) error {
	if err == nil {
		return nil
	}
	if errors.Is(err, pdfiumerrors.ErrPassword) {
		return ErrPasswordProtected
	}
	lower := strings.ToLower(err.Error())
	if strings.Contains(lower, "password") || strings.Contains(lower, "4: invalid password") {
		return ErrPasswordProtected
	}
	if errors.Is(err, pdfiumerrors.ErrFormat) || errors.Is(err, pdfiumerrors.ErrFile) || errors.Is(err, pdfiumerrors.ErrSecurity) {
		return fmt.Errorf("%w: %v", ErrInvalidPDF, err)
	}
	return fmt.Errorf("%w: %v", ErrInvalidPDF, err)
}

func readMetaText(inst pdfium.Pdfium, doc *responses.OpenDocument, tag string) string {
	resp, err := inst.FPDF_GetMetaText(&requests.FPDF_GetMetaText{
		Document: doc.Document,
		Tag:      tag,
	})
	if err != nil || resp == nil {
		return ""
	}
	return resp.Value
}

func parsePDFAuthors(raw string) []string {
	cleaned := strings.TrimSpace(SanitizePageText(raw))
	if cleaned == "" {
		return nil
	}
	var parts []string
	if strings.Contains(cleaned, ";") {
		parts = strings.Split(cleaned, ";")
	} else if strings.Contains(cleaned, " & ") {
		parts = strings.Split(cleaned, " & ")
	} else {
		parts = []string{cleaned}
	}
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		if trimmed := strings.TrimSpace(p); trimmed != "" {
			out = append(out, trimmed)
		}
	}
	return out
}

func renderCoverJPEG(inst pdfium.Pdfium, doc *responses.OpenDocument, coverOutPath string) error {
	rendered, err := inst.RenderPageInPixels(&requests.RenderPageInPixels{
		Width:  CoverMaxWidth,
		Height: CoverMaxHeight,
		Page: requests.Page{
			ByIndex: &requests.PageByIndex{
				Document: doc.Document,
				Index:    0,
			},
		},
	})
	if err != nil {
		return fmt.Errorf("rendering page 1 cover: %w", err)
	}
	defer rendered.Cleanup()

	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, rendered.Result.Image, &jpeg.Options{Quality: CoverJPEGQuality}); err != nil {
		return fmt.Errorf("encoding cover jpeg: %w", err)
	}
	if err := os.MkdirAll(filepath.Dir(coverOutPath), 0o755); err != nil {
		return fmt.Errorf("creating cover dir: %w", err)
	}
	return os.WriteFile(coverOutPath, buf.Bytes(), 0o644)
}

func convertBookmarks(bms []responses.GetBookmarksBookmark, totalPages int) []OutlineNode {
	if len(bms) == 0 {
		return nil
	}
	out := make([]OutlineNode, 0, len(bms))
	for _, b := range bms {
		pageNum := 0
		if b.DestInfo != nil {
			pageNum = b.DestInfo.PageIndex + 1
		} else if b.ActionInfo != nil && b.ActionInfo.DestInfo != nil {
			pageNum = b.ActionInfo.DestInfo.PageIndex + 1
		}
		if pageNum < 1 || pageNum > totalPages {
			pageNum = 0
		}
		node := OutlineNode{
			Title:      strings.TrimSpace(SanitizePageText(b.Title)),
			PageNumber: pageNum,
			Children:   convertBookmarks(b.Children, totalPages),
		}
		if node.PageNumber > 0 || len(node.Children) > 0 {
			out = append(out, node)
		}
	}
	return out
}

func truncateValidUTF8(s string, maxBytes int) string {
	if maxBytes <= 0 || len(s) <= maxBytes {
		if maxBytes <= 0 {
			return ""
		}
		return s
	}
	i := maxBytes
	for i > 0 && (s[i]&0xC0) == 0x80 {
		i--
	}
	return s[:i]
}
