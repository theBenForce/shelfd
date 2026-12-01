package pdf

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/shelfd/shelfd/internal/plugins"
)

const (
	defaultMetaTimeout    = 30 * time.Second
	defaultColdCacheBonus = 20 * time.Second
	defaultFullTimeout    = 180 * time.Second
	cacheDirPrefix        = "pdfium-wasm-"
)

// Runner supervises isolated `-internal-parse-pdf` child processes on two
// independent 1-slot concurrency lanes: an interactive metadata lane and a batch full-parse lane.
type Runner struct {
	execPath       string
	cacheBaseDir   string
	metaSem        chan struct{}
	fullSem        chan struct{}
	metaTimeout    time.Duration
	coldCacheBonus time.Duration
	fullTimeout    time.Duration
	logger         *slog.Logger

	// buildArgs allows unit tests to override the subprocess invocation (e.g. test binary helper).
	buildArgs func(baseArgs []string) (string, []string)
}

// NewRunner constructs a Runner whose wazero compilation cache lives under
// `<dataDir>/cache` (or os.TempDir() when dataDir is empty) and prunes stale sibling caches.
func NewRunner(dataDir string) *Runner {
	cacheBase := os.TempDir()
	if strings.TrimSpace(dataDir) != "" {
		cacheBase = filepath.Join(dataDir, "cache")
	}
	execPath, _ := os.Executable()

	r := &Runner{
		execPath:       execPath,
		cacheBaseDir:   cacheBase,
		metaSem:        make(chan struct{}, 1),
		fullSem:        make(chan struct{}, 1),
		metaTimeout:    defaultMetaTimeout,
		coldCacheBonus: defaultColdCacheBonus,
		fullTimeout:    defaultFullTimeout,
		logger:         slog.Default(),
	}
	r.PruneStaleCaches()
	return r
}

// PruneStaleCaches removes sibling `pdfium-wasm-*` cache directories whose key
// does not match the current Go/go-pdfium/GOARCH tuple.
func (r *Runner) PruneStaleCaches() {
	current := CacheDirName()
	entries, err := os.ReadDir(r.cacheBaseDir)
	if err != nil {
		return
	}
	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		name := e.Name()
		if !strings.HasPrefix(name, cacheDirPrefix) || name == current {
			continue
		}
		stalePath := filepath.Join(r.cacheBaseDir, name)
		if err := os.RemoveAll(stalePath); err != nil {
			r.logger.Warn("Failed to prune stale pdfium wasm cache", "path", stalePath, "error", err)
		}
	}
}

// ParseMetadataOnly runs the interactive metadata-only lane (1-slot semaphore, 30s + 20s cold-cache bonus).
func (r *Runner) ParseMetadataOnly(ctx context.Context, pdfPath, coverOutPath string) (*ParseResult, error) {
	if err := acquireSlot(ctx, r.metaSem); err != nil {
		return nil, err
	}
	defer func() { <-r.metaSem }()

	timeout := r.metaTimeout
	if r.isCacheCold() {
		timeout += r.coldCacheBonus
	}
	runCtx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()

	return r.runSubprocess(runCtx, pdfPath, coverOutPath, true)
}

// ParseFull runs the batch full-extraction lane (1-slot semaphore, 180s execution deadline).
func (r *Runner) ParseFull(ctx context.Context, pdfPath, coverOutPath string) (*ParseResult, error) {
	if err := acquireSlot(ctx, r.fullSem); err != nil {
		return nil, err
	}
	defer func() { <-r.fullSem }()

	runCtx, cancel := context.WithTimeout(ctx, r.fullTimeout)
	defer cancel()

	return r.runSubprocess(runCtx, pdfPath, coverOutPath, false)
}

func (r *Runner) isCacheCold() bool {
	_, err := os.Stat(filepath.Join(r.cacheBaseDir, CacheDirName()))
	return err != nil
}

func acquireSlot(ctx context.Context, sem chan struct{}) error {
	select {
	case sem <- struct{}{}:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (r *Runner) runSubprocess(ctx context.Context, pdfPath, coverOutPath string, metadataOnly bool) (*ParseResult, error) {
	tmpFile, err := os.CreateTemp("", "shelfd-pdf-result-*.json")
	if err != nil {
		return nil, fmt.Errorf("creating temp result file: %w", err)
	}
	resultPath := tmpFile.Name()
	_ = tmpFile.Close()
	defer os.Remove(resultPath)

	args := []string{
		"-internal-parse-pdf",
		"--input", pdfPath,
		"--result-out", resultPath,
		"--cache-dir", r.cacheBaseDir,
	}
	if strings.TrimSpace(coverOutPath) != "" {
		args = append(args, "--cover-out", coverOutPath)
	}
	if metadataOnly {
		args = append(args, "--metadata-only")
	}

	bin := r.execPath
	if r.buildArgs != nil {
		bin, args = r.buildArgs(args)
	}
	if bin == "" {
		return nil, errors.New("pdf subprocess executable path is empty")
	}

	cmd := exec.CommandContext(ctx, bin, args...)
	cmd.Env = plugins.BuildCleanSubprocessEnv()

	var stderr bytes.Buffer
	cmd.Stderr = &stderr

	runErr := cmd.Run()

	// Always attempt to read structured error output if the child wrote resultPath.
	parsed, readErr := readBoundedResult(resultPath)
	if parsed != nil && parsed.ErrorCode != "" {
		switch parsed.ErrorCode {
		case errorCodePasswordProtected:
			return nil, ErrPasswordProtected
		case errorCodeInvalidPDF:
			return nil, fmt.Errorf("%w: %s", ErrInvalidPDF, parsed.ErrorMessage)
		default:
			return nil, fmt.Errorf("pdf parse error: %s", parsed.ErrorMessage)
		}
	}

	if runErr != nil {
		if ctx.Err() != nil {
			return nil, fmt.Errorf("pdf subprocess canceled or timed out: %w", ctx.Err())
		}
		errMsg := strings.TrimSpace(stderr.String())
		if errMsg != "" {
			return nil, fmt.Errorf("pdf subprocess failed: %w: %s", runErr, errMsg)
		}
		return nil, fmt.Errorf("pdf subprocess failed: %w", runErr)
	}
	if readErr != nil {
		return nil, readErr
	}
	return parsed, nil
}

func readBoundedResult(path string) (*ParseResult, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, fmt.Errorf("opening pdf result file: %w", err)
	}
	defer f.Close()

	data, err := io.ReadAll(io.LimitReader(f, MaxResultBytes+1))
	if err != nil {
		return nil, fmt.Errorf("reading pdf result file: %w", err)
	}
	if len(data) == 0 {
		return nil, errors.New("pdf subprocess produced empty result")
	}
	if len(data) > MaxResultBytes {
		return nil, ErrResultTooLarge
	}

	var res ParseResult
	if err := json.Unmarshal(data, &res); err != nil {
		return nil, fmt.Errorf("decoding pdf result json: %w", err)
	}
	return &res, nil
}
