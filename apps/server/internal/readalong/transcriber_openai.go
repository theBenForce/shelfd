package readalong

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/shelfd/shelfd/internal/config"
)

const defaultOpenAITranscriptionModel = "whisper-1"

// OpenAITranscriber calls an OpenAI-compatible /v1/audio/transcriptions endpoint.
type OpenAITranscriber struct {
	baseURL        string
	apiKey         string
	model          string
	language       string
	ffmpegPath     string
	maxUploadBytes int64
	httpClient     *http.Client
}

// NewOpenAITranscriber constructs an OpenAITranscriber from resolved configuration.
func NewOpenAITranscriber(cfg config.TranscriptionConfig, fallbackAPIKey string) *OpenAITranscriber {
	baseURL := strings.TrimSpace(cfg.BaseURL)
	if baseURL == "" {
		baseURL = config.DefaultBaseURLForProvider("openai")
	}
	baseURL = strings.TrimRight(baseURL, "/")
	baseURL = strings.TrimSuffix(baseURL, "/v1")

	apiKey := strings.TrimSpace(cfg.APIKey)
	if apiKey == "" {
		apiKey = strings.TrimSpace(fallbackAPIKey)
	}

	model := strings.TrimSpace(cfg.Model)
	if model == "" {
		model = defaultOpenAITranscriptionModel
	}

	timeoutSec := cfg.TimeoutSeconds
	if timeoutSec <= 0 {
		timeoutSec = 600
	}

	return &OpenAITranscriber{
		baseURL:        baseURL,
		apiKey:         apiKey,
		model:          model,
		language:       strings.TrimSpace(cfg.Language),
		ffmpegPath:     strings.TrimSpace(cfg.FFmpegPath),
		maxUploadBytes: defaultOpenAIMaxChunkBytes,
		httpClient: &http.Client{
			Timeout: time.Duration(timeoutSec) * time.Second,
		},
	}
}

func (o *OpenAITranscriber) Name() string {
	return "openai"
}

func (o *OpenAITranscriber) Transcribe(ctx context.Context, req TranscribeRequest) ([]TimedWord, error) {
	chunks, _, err := PrepareOpenAIChunks(ctx, req.AudioPath, o.ffmpegPath, o.maxUploadBytes)
	if err != nil {
		return nil, fmt.Errorf("preparing audio for openai transcription: %w", err)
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
		lang = o.language
	}

	var allWords []TimedWord
	for i, chunk := range chunks {
		reportProgress(req.OnProgress, float64(i)/float64(len(chunks)), fmt.Sprintf("Transcribing audio chunk %d/%d", i+1, len(chunks)))
		words, err := o.transcribeChunk(ctx, chunk, lang)
		if err != nil {
			return nil, fmt.Errorf("transcribing chunk %d/%d: %w", i+1, len(chunks), err)
		}
		allWords = append(allWords, words...)
	}
	reportProgress(req.OnProgress, 1.0, "Transcription complete")

	return enforceMonotonicTimedWords(splitHyphenatedTimedWords(allWords)), nil
}

type openAIVerboseResponse struct {
	Text     string          `json:"text"`
	Words    []openAIWord    `json:"words"`
	Segments []openAISegment `json:"segments"`
}

type openAIWord struct {
	Word  string  `json:"word"`
	Text  string  `json:"text"`
	Start float64 `json:"start"`
	End   float64 `json:"end"`
}

type openAISegment struct {
	Text  string       `json:"text"`
	Start float64      `json:"start"`
	End   float64      `json:"end"`
	Words []openAIWord `json:"words"`
}

func (o *OpenAITranscriber) transcribeChunk(ctx context.Context, chunk AudioChunk, language string) ([]TimedWord, error) {
	f, err := os.Open(chunk.FilePath)
	if err != nil {
		return nil, fmt.Errorf("opening chunk file: %w", err)
	}
	defer f.Close()

	var body bytes.Buffer
	mw := multipart.NewWriter(&body)

	part, err := mw.CreateFormFile("file", filepath.Base(chunk.FilePath))
	if err != nil {
		return nil, fmt.Errorf("creating multipart file field: %w", err)
	}
	if _, err := io.Copy(part, f); err != nil {
		return nil, fmt.Errorf("copying audio file into multipart body: %w", err)
	}

	_ = mw.WriteField("model", o.model)
	_ = mw.WriteField("response_format", "verbose_json")
	_ = mw.WriteField("timestamp_granularities[]", "word")
	_ = mw.WriteField("timestamp_granularities[]", "segment")
	if language != "" {
		_ = mw.WriteField("language", language)
	}
	if err := mw.Close(); err != nil {
		return nil, fmt.Errorf("closing multipart writer: %w", err)
	}

	endpoint := o.baseURL + "/v1/audio/transcriptions"
	httpReq, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, &body)
	if err != nil {
		return nil, fmt.Errorf("building transcription request: %w", err)
	}
	httpReq.Header.Set("Content-Type", mw.FormDataContentType())
	if o.apiKey != "" {
		httpReq.Header.Set("Authorization", "Bearer "+o.apiKey)
	}

	resp, err := o.httpClient.Do(httpReq)
	if err != nil {
		return nil, fmt.Errorf("calling transcription endpoint: %w", err)
	}
	defer resp.Body.Close()

	respBytes, err := io.ReadAll(io.LimitReader(resp.Body, 32*1024*1024))
	if err != nil {
		return nil, fmt.Errorf("reading transcription response: %w", err)
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		snippet := string(respBytes)
		if len(snippet) > 1024 {
			snippet = snippet[:1024] + "..."
		}
		return nil, fmt.Errorf("transcription API returned HTTP %d: %s", resp.StatusCode, strings.TrimSpace(snippet))
	}

	var parsed openAIVerboseResponse
	if err := json.Unmarshal(respBytes, &parsed); err != nil {
		return nil, fmt.Errorf("decoding transcription response: %w", err)
	}

	return parseOpenAIWords(parsed, chunk.OffsetSeconds), nil
}

func parseOpenAIWords(parsed openAIVerboseResponse, offset float64) []TimedWord {
	if len(parsed.Words) > 0 {
		return convertOpenAIWords(parsed.Words, offset)
	}

	var nested []openAIWord
	for _, seg := range parsed.Segments {
		if len(seg.Words) > 0 {
			nested = append(nested, seg.Words...)
		}
	}
	if len(nested) > 0 {
		return convertOpenAIWords(nested, offset)
	}

	// Fallback: distribute each segment's duration proportionally across its whitespace-delimited words.
	var fallback []TimedWord
	for _, seg := range parsed.Segments {
		tokens := strings.Fields(seg.Text)
		if len(tokens) == 0 {
			continue
		}
		start := seg.Start + offset
		end := seg.End + offset
		if start < 0 {
			start = 0
		}
		if end <= start {
			end = start + float64(len(tokens))*0.25
		}
		fallback = append(fallback, distributeTokensEvenly(tokens, start, end)...)
	}
	return fallback
}

func convertOpenAIWords(raw []openAIWord, offset float64) []TimedWord {
	out := make([]TimedWord, 0, len(raw))
	for _, w := range raw {
		text := strings.TrimSpace(w.Word)
		if text == "" {
			text = strings.TrimSpace(w.Text)
		}
		if text == "" {
			continue
		}
		begin := w.Start + offset
		end := w.End + offset
		if begin < 0 {
			begin = 0
		}
		if end < begin {
			end = begin
		}
		out = append(out, TimedWord{
			Text:  text,
			Begin: begin,
			End:   end,
		})
	}
	return out
}

func distributeTokensEvenly(tokens []string, start, end float64) []TimedWord {
	if len(tokens) == 0 {
		return nil
	}
	dur := end - start
	if dur < 0 {
		dur = 0
	}
	totalWeight := 0
	for _, t := range tokens {
		w := len([]rune(t))
		if w <= 0 {
			w = 1
		}
		totalWeight += w
	}
	if totalWeight <= 0 {
		totalWeight = len(tokens)
	}
	out := make([]TimedWord, 0, len(tokens))
	cursor := start
	acc := 0
	for i, tok := range tokens {
		w := len([]rune(tok))
		if w <= 0 {
			w = 1
		}
		var tokEnd float64
		if i == len(tokens)-1 {
			tokEnd = end
		} else {
			acc += w
			tokEnd = start + dur*float64(acc)/float64(totalWeight)
		}
		if tokEnd < cursor {
			tokEnd = cursor
		}
		out = append(out, TimedWord{
			Text:  tok,
			Begin: cursor,
			End:   tokEnd,
		})
		cursor = tokEnd
	}
	return out
}

func enforceMonotonicTimedWords(words []TimedWord) []TimedWord {
	if len(words) == 0 {
		return nil
	}
	out := make([]TimedWord, 0, len(words))
	var prevEnd float64
	for i := range words {
		w := words[i]
		if strings.TrimSpace(w.Text) == "" {
			continue
		}
		if w.Begin < 0 {
			w.Begin = 0
		}
		if w.Begin < prevEnd {
			w.Begin = prevEnd
		}
		if w.End <= w.Begin {
			// Peek at next word's start to pick a gentle duration if End collapsed to Begin.
			step := 0.12
			if i+1 < len(words) && words[i+1].Begin > w.Begin {
				avail := words[i+1].Begin - w.Begin
				if avail < step {
					step = avail
				}
			}
			w.End = w.Begin + step
		}
		prevEnd = w.End
		out = append(out, w)
	}
	return out
}
