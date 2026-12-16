package readalong

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/shelfd/shelfd/internal/config"
)

const (
	// DefaultWhisperModelBaseURL points to official pre-converted GGML models on Hugging Face.
	DefaultWhisperModelBaseURL = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main"
	defaultWhisperCPPTimeout   = 600
)

var validModelNameRe = regexp.MustCompile(`^[a-zA-Z0-9._-]+$`)

var whisperDTWPresets = map[string]string{
	"tiny":           "tiny",
	"tiny.en":        "tiny.en",
	"base":           "base",
	"base.en":        "base.en",
	"small":          "small",
	"small.en":       "small.en",
	"medium":         "medium",
	"medium.en":      "medium.en",
	"large-v1":       "large-v1",
	"large-v2":       "large-v2",
	"large-v3":       "large-v3",
	"large-v3-turbo": "large-v3-turbo",
}

// WhisperCPPTranscriber invokes a bundled or configured whisper.cpp CLI binary (whisper-cli)
// with full token JSON output (-ojf) and DTW alignment (-dtw <preset> -nfa when supported).
type WhisperCPPTranscriber struct {
	binaryPath   string
	modelsDir    string
	model        string
	language     string
	threads      int
	ffmpegPath   string
	modelBaseURL string
	httpClient   *http.Client
	downloadMu   sync.Mutex
}

// ResolveWhisperCPPBinary locates an executable whisper.cpp CLI binary on the system.
func ResolveWhisperCPPBinary(configured string) (string, error) {
	if c := strings.TrimSpace(configured); c != "" {
		if strings.ContainsRune(c, os.PathSeparator) || strings.ContainsRune(c, '/') {
			if info, err := os.Stat(c); err == nil && !info.IsDir() {
				return c, nil
			}
			return "", fmt.Errorf("configured whisper.cpp binary not found at %q", c)
		}
		p, err := exec.LookPath(c)
		if err != nil {
			return "", fmt.Errorf("configured whisper.cpp binary %q not found in PATH: %w", c, err)
		}
		return p, nil
	}

	for _, candidate := range []string{"whisper-cli", "whisper-cpp"} {
		if p, err := exec.LookPath(candidate); err == nil {
			return p, nil
		}
	}
	for _, fallbackPath := range []string{"/usr/local/bin/whisper-cli", "/usr/bin/whisper-cli"} {
		if info, err := os.Stat(fallbackPath); err == nil && !info.IsDir() {
			return fallbackPath, nil
		}
	}
	return "", fmt.Errorf("whisper.cpp CLI binary (whisper-cli) not found; install whisper-cli, set ai.transcription.binary_path, or configure ai.transcription.provider: openai")
}

// NewWhisperCPPTranscriber builds a WhisperCPPTranscriber from configuration.
func NewWhisperCPPTranscriber(cfg config.TranscriptionConfig, dataDir string) (*WhisperCPPTranscriber, error) {
	binPath, err := ResolveWhisperCPPBinary(cfg.BinaryPath)
	if err != nil {
		return nil, err
	}

	modelsDir := strings.TrimSpace(cfg.ModelsDir)
	if modelsDir == "" {
		baseData := strings.TrimSpace(dataDir)
		if baseData == "" {
			baseData = "/data"
		}
		modelsDir = filepath.Join(baseData, "models")
	}

	lang := strings.TrimSpace(cfg.Language)
	model := strings.TrimSpace(cfg.Model)
	if model == "" {
		if lang == "" || strings.EqualFold(lang, "en") || strings.HasPrefix(strings.ToLower(lang), "en-") {
			model = "base.en"
		} else {
			model = "base"
		}
	}

	timeoutSec := cfg.TimeoutSeconds
	if timeoutSec <= 0 {
		timeoutSec = defaultWhisperCPPTimeout
	}

	return &WhisperCPPTranscriber{
		binaryPath:   binPath,
		modelsDir:    modelsDir,
		model:        model,
		language:     lang,
		threads:      cfg.Threads,
		ffmpegPath:   strings.TrimSpace(cfg.FFmpegPath),
		modelBaseURL: DefaultWhisperModelBaseURL,
		httpClient: &http.Client{
			Timeout: time.Duration(timeoutSec) * time.Second,
		},
	}, nil
}

func (w *WhisperCPPTranscriber) Name() string {
	return "whisper_cpp"
}

func (w *WhisperCPPTranscriber) SetModelBaseURL(baseURL string) {
	w.modelBaseURL = strings.TrimRight(strings.TrimSpace(baseURL), "/")
}

// EnsureModel guarantees the configured GGML model exists locally, downloading it atomically on demand.
func (w *WhisperCPPTranscriber) EnsureModel(ctx context.Context) (string, error) {
	m := strings.TrimSpace(w.model)
	if m == "" {
		m = "base.en"
	}

	// Allow an explicit existing local .bin file path when provided directly.
	if strings.ContainsRune(m, os.PathSeparator) || strings.ContainsRune(m, '/') || strings.HasSuffix(strings.ToLower(m), ".bin") {
		if info, err := os.Stat(m); err == nil && !info.IsDir() && info.Size() > 0 {
			return m, nil
		}
		if strings.ContainsRune(m, os.PathSeparator) || strings.ContainsRune(m, '/') {
			return "", fmt.Errorf("whisper.cpp model file not found at %q", m)
		}
	}

	norm := strings.TrimSuffix(strings.TrimPrefix(m, "ggml-"), ".bin")
	if !validModelNameRe.MatchString(norm) {
		return "", fmt.Errorf("invalid whisper.cpp model name %q", m)
	}
	filename := "ggml-" + norm + ".bin"
	destPath := filepath.Join(w.modelsDir, filename)

	w.downloadMu.Lock()
	defer w.downloadMu.Unlock()

	if info, err := os.Stat(destPath); err == nil && !info.IsDir() && info.Size() > 0 {
		return destPath, nil
	}

	if err := os.MkdirAll(w.modelsDir, 0755); err != nil {
		return "", fmt.Errorf("creating whisper models directory %q: %w", w.modelsDir, err)
	}

	downloadURL := strings.TrimRight(w.modelBaseURL, "/") + "/" + filename
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, downloadURL, nil)
	if err != nil {
		return "", fmt.Errorf("building whisper model download request: %w", err)
	}

	resp, err := w.httpClient.Do(req)
	if err != nil {
		return "", fmt.Errorf("downloading whisper model %s from %s: %w", filename, downloadURL, err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("downloading whisper model %s returned HTTP %d", filename, resp.StatusCode)
	}

	tmpFile, err := os.CreateTemp(w.modelsDir, filename+".tmp-*")
	if err != nil {
		return "", fmt.Errorf("creating temporary model file: %w", err)
	}
	tmpPath := tmpFile.Name()
	cleanupTmp := true
	defer func() {
		if cleanupTmp {
			_ = os.Remove(tmpPath)
		}
	}()

	written, err := io.Copy(tmpFile, resp.Body)
	if err != nil {
		tmpFile.Close()
		return "", fmt.Errorf("writing whisper model %s: %w", filename, err)
	}
	if written == 0 {
		tmpFile.Close()
		return "", fmt.Errorf("downloaded whisper model %s is empty", filename)
	}
	if err := tmpFile.Close(); err != nil {
		return "", fmt.Errorf("closing temporary whisper model file: %w", err)
	}
	if err := os.Rename(tmpPath, destPath); err != nil {
		return "", fmt.Errorf("installing whisper model %s: %w", destPath, err)
	}
	cleanupTmp = false
	return destPath, nil
}

func (w *WhisperCPPTranscriber) Transcribe(ctx context.Context, req TranscribeRequest) ([]TimedWord, error) {
	reportProgress(req.OnProgress, 0.02, "Ensuring local Whisper model")
	modelPath, err := w.EnsureModel(ctx)
	if err != nil {
		return nil, err
	}

	chunks, _, err := PrepareWAVChunks(ctx, req.AudioPath, w.ffmpegPath, defaultWhisperMaxChunkSec)
	if err != nil {
		return nil, fmt.Errorf("preparing wav chunks for whisper.cpp: %w", err)
	}
	defer func() {
		for _, ch := range chunks {
			if ch.Cleanup != nil {
				ch.Cleanup()
			}
		}
	}()

	lang := strings.TrimSpace(req.Language)
	if lang == "" {
		lang = w.language
	}
	if lang == "" {
		if strings.HasSuffix(strings.ToLower(strings.TrimSuffix(filepath.Base(modelPath), ".bin")), ".en") {
			lang = "en"
		} else {
			lang = "auto"
		}
	}

	dtwPreset := resolveDTWPreset(w.model, modelPath)
	var allWords []TimedWord
	for i, chunk := range chunks {
		baseProgress := 0.08 + 0.88*(float64(i)/float64(len(chunks)))
		reportProgress(req.OnProgress, baseProgress, fmt.Sprintf("Transcribing audio chunk %d/%d", i+1, len(chunks)))
		words, err := w.transcribeWAVChunk(ctx, modelPath, chunk, lang, dtwPreset)
		if err != nil {
			return nil, fmt.Errorf("transcribing wav chunk %d/%d: %w", i+1, len(chunks), err)
		}
		allWords = append(allWords, words...)
	}
	reportProgress(req.OnProgress, 1.0, "Transcription complete")

	return enforceMonotonicTimedWords(splitHyphenatedTimedWords(allWords)), nil
}

func (w *WhisperCPPTranscriber) transcribeWAVChunk(ctx context.Context, modelPath string, chunk AudioChunk, language, dtwPreset string) ([]TimedWord, error) {
	outDir, err := os.MkdirTemp("", "shelfd-whisper-json-*")
	if err != nil {
		return nil, fmt.Errorf("creating whisper output dir: %w", err)
	}
	defer os.RemoveAll(outDir)

	outPrefix := filepath.Join(outDir, "transcript")
	jsonPath := outPrefix + ".json"

	// IMPORTANT: Never pass --vad to whisper-cli; whisper.cpp <=1.8.x has a known timeline
	// compression bug (#4046) where -ojf token offsets stay in VAD-compressed space.
	runCLI := func(useDTW bool) error {
		args := []string{
			"-m", modelPath,
			"-f", chunk.FilePath,
			"-ojf",
			"-of", outPrefix,
			"-l", language,
		}
		if w.threads > 0 {
			args = append(args, "-t", strconv.Itoa(w.threads))
		}
		if useDTW && dtwPreset != "" {
			// -nfa (no flash attention) is required so whisper.cpp populates t_dtw != -1.
			args = append(args, "-dtw", dtwPreset, "-nfa")
		}
		var stderr bytes.Buffer
		cmd := exec.CommandContext(ctx, w.binaryPath, args...)
		cmd.Stderr = &stderr
		if err := cmd.Run(); err != nil {
			errMsg := strings.TrimSpace(stderr.String())
			if errMsg != "" {
				return fmt.Errorf("%w: %s", err, errMsg)
			}
			return err
		}
		return nil
	}

	usedDTW := dtwPreset != ""
	if err := runCLI(usedDTW); err != nil {
		if usedDTW && shouldRetryWithoutDTW(err) {
			_ = os.Remove(jsonPath)
			if retryErr := runCLI(false); retryErr != nil {
				return nil, fmt.Errorf("whisper-cli execution failed: %w", retryErr)
			}
		} else {
			return nil, fmt.Errorf("whisper-cli execution failed: %w", err)
		}
	}

	rawJSON, err := os.ReadFile(jsonPath)
	if err != nil {
		return nil, fmt.Errorf("reading whisper-cli json output %q: %w", jsonPath, err)
	}

	words, err := ParseWhisperCPPJSON(rawJSON)
	if err != nil {
		return nil, fmt.Errorf("parsing whisper-cli json output: %w", err)
	}

	if chunk.OffsetSeconds != 0 {
		for i := range words {
			words[i].Begin += chunk.OffsetSeconds
			words[i].End += chunk.OffsetSeconds
		}
	}
	return words, nil
}

func shouldRetryWithoutDTW(err error) bool {
	if err == nil {
		return false
	}
	msg := strings.ToLower(err.Error())
	return strings.Contains(msg, "dtw") ||
		strings.Contains(msg, "nfa") ||
		strings.Contains(msg, "flash") ||
		strings.Contains(msg, "unknown argument") ||
		strings.Contains(msg, "invalid argument")
}

func resolveDTWPreset(configuredModel, modelPath string) string {
	candidates := []string{
		strings.TrimSpace(configuredModel),
		strings.TrimSuffix(filepath.Base(modelPath), ".bin"),
	}
	for _, cand := range candidates {
		norm := strings.ToLower(strings.TrimSuffix(strings.TrimPrefix(cand, "ggml-"), ".bin"))
		if norm == "" {
			continue
		}
		if preset, ok := whisperDTWPresets[norm]; ok {
			return preset
		}
		// Strip quantization tags such as "-q5_0", "-q5_1", "-q8_0"
		if idx := strings.Index(norm, "-q"); idx > 0 {
			base := norm[:idx]
			if preset, ok := whisperDTWPresets[base]; ok {
				return preset
			}
		}
	}
	return ""
}

type whisperCPPJSON struct {
	Transcription []whisperCPPSegment `json:"transcription"`
}

type whisperCPPOffsets struct {
	From int64 `json:"from"`
	To   int64 `json:"to"`
}

type whisperCPPToken struct {
	Text    string            `json:"text"`
	Offsets whisperCPPOffsets `json:"offsets"`
	ID      int               `json:"id"`
	P       float64           `json:"p"`
	TDTW    int64             `json:"t_dtw"`
}

type whisperCPPSegment struct {
	Offsets whisperCPPOffsets `json:"offsets"`
	Text    string            `json:"text"`
	Tokens  []whisperCPPToken `json:"tokens"`
}

// ParseWhisperCPPJSON decodes whisper-cli -ojf JSON output into merged word-level timestamps.
// Note that whisper.cpp stores offsets in milliseconds while t_dtw is reported in centiseconds
// (with -1 indicating DTW timing was unavailable for that token).
func ParseWhisperCPPJSON(data []byte) ([]TimedWord, error) {
	var parsed whisperCPPJSON
	if err := json.Unmarshal(data, &parsed); err != nil {
		return nil, err
	}

	type wordDraft struct {
		text    strings.Builder
		begin   float64
		end     float64
		segEnd  float64
		hasDTW  bool
		lastCJK bool
	}

	var drafts []*wordDraft
	var cur *wordDraft

	flushCur := func() {
		if cur == nil {
			return
		}
		cleaned := trimOuterWordPunctuation(cur.text.String())
		if cleaned != "" {
			cur.text.Reset()
			cur.text.WriteString(cleaned)
			drafts = append(drafts, cur)
		}
		cur = nil
	}

	for _, seg := range parsed.Transcription {
		segFromSec := float64(seg.Offsets.From) / 1000.0
		segToSec := float64(seg.Offsets.To) / 1000.0
		if segFromSec < 0 {
			segFromSec = 0
		}
		if segToSec < segFromSec {
			segToSec = segFromSec
		}

		if len(seg.Tokens) == 0 {
			flushCur()
			tokens := strings.Fields(seg.Text)
			if len(tokens) > 0 {
				segEnd := segToSec
				if segEnd <= segFromSec {
					segEnd = segFromSec + float64(len(tokens))*0.25
				}
				for _, tw := range distributeTokensEvenly(tokens, segFromSec, segEnd) {
					cleaned := trimOuterWordPunctuation(tw.Text)
					if cleaned == "" {
						continue
					}
					d := &wordDraft{
						begin:  tw.Begin,
						end:    tw.End,
						segEnd: segEnd,
					}
					d.text.WriteString(cleaned)
					drafts = append(drafts, d)
				}
			}
			continue
		}

		for _, tok := range seg.Tokens {
			rawText := tok.Text
			trimmed := strings.TrimSpace(rawText)
			if trimmed == "" {
				continue
			}
			// Control/special Whisper tokens: [_BEG_], [_TT_123], [BLANK_AUDIO], <|endoftext|>, etc.
			if (strings.HasPrefix(trimmed, "[") && strings.HasSuffix(trimmed, "]")) ||
				(strings.HasPrefix(trimmed, "<|") && strings.HasSuffix(trimmed, "|>")) {
				flushCur()
				continue
			}

			offFrom := float64(tok.Offsets.From) / 1000.0
			offTo := float64(tok.Offsets.To) / 1000.0
			if offFrom < 0 {
				offFrom = 0
			}
			if offTo < offFrom {
				offTo = offFrom
			}

			hasDTW := tok.TDTW >= 0
			tokBegin := offFrom
			tokEnd := offTo
			if hasDTW {
				dtwSec := float64(tok.TDTW) / 100.0
				tokBegin = dtwSec
				if offTo > dtwSec && (segToSec == 0 || offTo <= segToSec+0.5) {
					tokEnd = offTo
				} else {
					tokEnd = dtwSec
				}
			}

			startsWithWS := len(rawText) > 0 && unicode.IsSpace(rune(rawText[0]))
			tokRunes := []rune(trimmed)
			tokHasWordRune := false
			tokIsCJK := false
			for _, r := range tokRunes {
				if unicode.IsLetter(r) || unicode.IsDigit(r) {
					tokHasWordRune = true
				}
				if isCJKWordRune(r) {
					tokIsCJK = true
				}
			}

			// Pure punctuation tokens after spaces should flush an open word rather than starting one.
			if !tokHasWordRune && !isContractionConnector(trimmed) {
				if cur != nil && !startsWithWS {
					cur.text.WriteString(trimmed)
					if tokEnd > cur.end {
						cur.end = tokEnd
					}
				}
				flushCur()
				continue
			}

			if cur == nil {
				cur = &wordDraft{
					begin:   tokBegin,
					end:     tokEnd,
					segEnd:  segToSec,
					hasDTW:  hasDTW,
					lastCJK: tokIsCJK,
				}
				cur.text.WriteString(trimmed)
				continue
			}

			if startsWithWS || tokIsCJK || cur.lastCJK {
				flushCur()
				cur = &wordDraft{
					begin:   tokBegin,
					end:     tokEnd,
					segEnd:  segToSec,
					hasDTW:  hasDTW,
					lastCJK: tokIsCJK,
				}
				cur.text.WriteString(trimmed)
				continue
			}

			// Continuation subword token
			cur.text.WriteString(trimmed)
			if tokBegin < cur.begin && tokBegin >= 0 {
				cur.begin = tokBegin
			}
			if tokEnd > cur.end {
				cur.end = tokEnd
			}
			if hasDTW {
				cur.hasDTW = true
			}
			if segToSec > cur.segEnd {
				cur.segEnd = segToSec
			}
		}
		flushCur()
	}

	words := make([]TimedWord, 0, len(drafts))
	for i, d := range drafts {
		b := d.begin
		e := d.end
		if e <= b {
			// For DTW point anchors or collapsed token durations, fill cleanly up to next word start.
			maxSpan := 0.45
			if i+1 < len(drafts) && drafts[i+1].begin > b {
				nextGap := drafts[i+1].begin - b
				if nextGap <= 0.85 {
					e = drafts[i+1].begin
				} else {
					e = b + maxSpan
				}
			} else if d.segEnd > b {
				avail := d.segEnd - b
				if avail > maxSpan {
					avail = maxSpan
				}
				e = b + avail
			} else {
				e = b + 0.15
			}
		} else if i+1 < len(drafts) && drafts[i+1].begin > b && e > drafts[i+1].begin {
			e = drafts[i+1].begin
		}
		words = append(words, TimedWord{
			Text:  d.text.String(),
			Begin: b,
			End:   e,
		})
	}

	return enforceMonotonicTimedWords(splitHyphenatedTimedWords(words)), nil
}

func isContractionConnector(s string) bool {
	return s == "'" || s == "’" || s == "-"
}

func isCJKWordRune(r rune) bool {
	return unicode.Is(unicode.Han, r) || unicode.Is(unicode.Hiragana, r) || unicode.Is(unicode.Katakana, r)
}

func trimOuterWordPunctuation(s string) string {
	runes := []rune(strings.TrimSpace(s))
	isKeepRune := func(r rune) bool {
		return unicode.IsLetter(r) || unicode.IsDigit(r)
	}
	start := 0
	for start < len(runes) && !isKeepRune(runes[start]) {
		start++
	}
	end := len(runes)
	for end > start && !isKeepRune(runes[end-1]) {
		end--
	}
	if start >= end {
		return ""
	}
	return string(runes[start:end])
}
