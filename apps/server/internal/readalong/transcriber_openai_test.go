package readalong

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/shelfd/shelfd/internal/config"
)

func TestOpenAITranscriber_VerboseJSONWordsAndM4BAlias(t *testing.T) {
	var gotAuth string
	var gotModel string
	var gotFormat string
	var gotLang string
	var gotGranularities []string
	var gotFilename string

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v1/audio/transcriptions" {
			t.Errorf("unexpected request path: %s", r.URL.Path)
		}
		gotAuth = r.Header.Get("Authorization")
		if err := r.ParseMultipartForm(8 << 20); err != nil {
			t.Fatalf("ParseMultipartForm: %v", err)
		}
		gotModel = r.FormValue("model")
		gotFormat = r.FormValue("response_format")
		gotLang = r.FormValue("language")
		gotGranularities = append([]string(nil), r.MultipartForm.Value["timestamp_granularities[]"]...)

		file, hdr, err := r.FormFile("file")
		if err != nil {
			t.Fatalf("FormFile: %v", err)
		}
		defer file.Close()
		gotFilename = hdr.Filename
		_, _ = io.ReadAll(file)

		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"text": "Once upon a time",
			"words": []map[string]any{
				{"word": "Once", "start": 0.25, "end": 0.70},
				{"word": "upon", "start": 0.70, "end": 1.10},
				{"word": "a", "start": 1.10, "end": 1.25},
				{"word": "time", "start": 1.25, "end": 1.85},
			},
		})
	}))
	defer srv.Close()

	// Create a small fake .m4b file so PrepareOpenAIChunks exercises .m4b -> .m4a alias without needing ffmpeg.
	m4bPath := filepath.Join(t.TempDir(), "audiobook.m4b")
	if err := os.WriteFile(m4bPath, []byte("fake-m4b-container"), 0644); err != nil {
		t.Fatalf("writing m4b file: %v", err)
	}

	tr := NewOpenAITranscriber(config.TranscriptionConfig{
		Provider:       "openai",
		BaseURL:        srv.URL + "/v1", // also verifies /v1 suffix normalization
		APIKey:         "sk-test-123",
		Model:          "whisper-1",
		Language:       "en",
		TimeoutSeconds: 30,
	}, "")

	words, err := tr.Transcribe(context.Background(), TranscribeRequest{
		AudioPath: m4bPath,
	})
	if err != nil {
		t.Fatalf("Transcribe failed: %v", err)
	}
	if gotAuth != "Bearer sk-test-123" {
		t.Errorf("expected Bearer auth, got %q", gotAuth)
	}
	if gotModel != "whisper-1" || gotFormat != "verbose_json" || gotLang != "en" {
		t.Errorf("unexpected multipart fields: model=%q format=%q lang=%q", gotModel, gotFormat, gotLang)
	}
	if len(gotGranularities) != 2 || gotGranularities[0] != "word" || gotGranularities[1] != "segment" {
		t.Errorf("unexpected timestamp_granularities[]: %+v", gotGranularities)
	}
	if gotFilename != "audiobook.m4a" {
		t.Errorf("expected .m4b aliased to audiobook.m4a, got %q", gotFilename)
	}
	if len(words) != 4 || words[0].Text != "Once" || words[3].Begin != 1.25 || words[3].End != 1.85 {
		t.Fatalf("unexpected parsed words: %+v", words)
	}
}

func TestOpenAITranscriber_NestedAndSegmentFallbacksAndErrors(t *testing.T) {
	t.Run("nested segment words", func(t *testing.T) {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(map[string]any{
				"segments": []map[string]any{
					{
						"start": 0.0,
						"end":   1.5,
						"text":  "Hello world",
						"words": []map[string]any{
							{"word": "Hello", "start": 0.1, "end": 0.6},
							{"word": "world", "start": 0.6, "end": 1.3},
						},
					},
				},
			})
		}))
		defer srv.Close()

		mp3Path := filepath.Join(t.TempDir(), "test.mp3")
		_ = os.WriteFile(mp3Path, []byte("mp3"), 0644)

		tr := NewOpenAITranscriber(config.TranscriptionConfig{BaseURL: srv.URL, APIKey: "k"}, "")
		words, err := tr.Transcribe(context.Background(), TranscribeRequest{AudioPath: mp3Path})
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if len(words) != 2 || words[0].Text != "Hello" || words[1].End != 1.3 {
			t.Fatalf("unexpected nested words: %+v", words)
		}
	})

	t.Run("segment only proportional fallback", func(t *testing.T) {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(map[string]any{
				"segments": []map[string]any{
					{"start": 1.0, "end": 3.0, "text": "Four silly skeletons"},
				},
			})
		}))
		defer srv.Close()

		mp3Path := filepath.Join(t.TempDir(), "test.mp3")
		_ = os.WriteFile(mp3Path, []byte("mp3"), 0644)

		tr := NewOpenAITranscriber(config.TranscriptionConfig{BaseURL: srv.URL, APIKey: "k"}, "")
		words, err := tr.Transcribe(context.Background(), TranscribeRequest{AudioPath: mp3Path})
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if len(words) != 3 {
			t.Fatalf("expected 3 interpolated words, got %d: %+v", len(words), words)
		}
		if words[0].Begin != 1.0 || words[2].End != 3.0 {
			t.Errorf("expected segment bounds [1.0, 3.0], got [%v, %v]", words[0].Begin, words[2].End)
		}
	})

	t.Run("HTTP error returns descriptive error", func(t *testing.T) {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			http.Error(w, `{"error":"invalid api key"}`, http.StatusUnauthorized)
		}))
		defer srv.Close()

		mp3Path := filepath.Join(t.TempDir(), "test.mp3")
		_ = os.WriteFile(mp3Path, []byte("mp3"), 0644)

		tr := NewOpenAITranscriber(config.TranscriptionConfig{BaseURL: srv.URL, APIKey: "bad"}, "")
		_, err := tr.Transcribe(context.Background(), TranscribeRequest{AudioPath: mp3Path})
		if err == nil || !strings.Contains(err.Error(), "401") {
			t.Fatalf("expected HTTP 401 error, got %v", err)
		}
	})
}
