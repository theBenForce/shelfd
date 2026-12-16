package readalong

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"math"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/shelfd/shelfd/internal/config"
)

func writeTest16kMonoWAV(t *testing.T, path string, durationSec float64) {
	t.Helper()
	const sampleRate = 16000
	const channels = 1
	const bitsPerSample = 16
	numSamples := int(math.Round(durationSec * sampleRate))
	if numSamples < 1 {
		numSamples = 1
	}
	dataSize := uint32(numSamples * channels * (bitsPerSample / 8))

	var buf bytes.Buffer
	buf.WriteString("RIFF")
	_ = binary.Write(&buf, binary.LittleEndian, uint32(36+dataSize))
	buf.WriteString("WAVE")
	buf.WriteString("fmt ")
	_ = binary.Write(&buf, binary.LittleEndian, uint32(16))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(1))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(channels))
	_ = binary.Write(&buf, binary.LittleEndian, uint32(sampleRate))
	_ = binary.Write(&buf, binary.LittleEndian, uint32(sampleRate*channels*(bitsPerSample/8)))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(channels*(bitsPerSample/8)))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(bitsPerSample))
	buf.WriteString("data")
	_ = binary.Write(&buf, binary.LittleEndian, dataSize)
	buf.Write(make([]byte, int(dataSize)))

	if err := os.WriteFile(path, buf.Bytes(), 0644); err != nil {
		t.Fatalf("writing wav file: %v", err)
	}
}

func TestParseWhisperCPPJSON(t *testing.T) {
	payload := map[string]any{
		"transcription": []map[string]any{
			{
				"offsets": map[string]any{"from": 0, "to": 3200},
				"text":    " Skeletons don't dance-well.",
				"tokens": []map[string]any{
					{"text": "[_BEG_]", "offsets": map[string]any{"from": 0, "to": 0}, "t_dtw": -1},
					{"text": " Sk", "offsets": map[string]any{"from": 500, "to": 700}, "t_dtw": 25},
					{"text": "ele", "offsets": map[string]any{"from": 700, "to": 900}, "t_dtw": 40},
					{"text": "tons", "offsets": map[string]any{"from": 900, "to": 1200}, "t_dtw": 55},
					{"text": " don", "offsets": map[string]any{"from": 1200, "to": 1500}, "t_dtw": -1},
					{"text": "'t", "offsets": map[string]any{"from": 1500, "to": 1700}, "t_dtw": -1},
					{"text": " dance", "offsets": map[string]any{"from": 1800, "to": 2300}, "t_dtw": -1},
					{"text": "-well", "offsets": map[string]any{"from": 2300, "to": 2900}, "t_dtw": -1},
					{"text": ".", "offsets": map[string]any{"from": 2900, "to": 3000}, "t_dtw": -1},
					{"text": "[BLANK_AUDIO]", "offsets": map[string]any{"from": 3000, "to": 3200}, "t_dtw": -1},
				},
			},
		},
	}
	raw, _ := json.Marshal(payload)

	words, err := ParseWhisperCPPJSON(raw)
	if err != nil {
		t.Fatalf("ParseWhisperCPPJSON failed: %v", err)
	}
	if len(words) != 4 {
		t.Fatalf("expected 4 words (Skeletons, don't, dance, well), got %d: %+v", len(words), words)
	}
	if words[0].Text != "Skeletons" || math.Abs(words[0].Begin-0.25) > 0.001 {
		t.Errorf("expected word[0]=Skeletons with DTW centisecond begin 0.25s, got %+v", words[0])
	}
	if words[1].Text != "don't" || math.Abs(words[1].Begin-1.20) > 0.001 || math.Abs(words[1].End-1.70) > 0.001 {
		t.Errorf("expected word[1]=don't [1.20, 1.70], got %+v", words[1])
	}
	if words[2].Text != "dance" || words[3].Text != "well" {
		t.Errorf("expected hyphenated split [dance, well], got %+v", words[2:4])
	}
}

func TestWhisperCPP_EnsureModelAndTranscribeWithStubCLI(t *testing.T) {
	var downloads atomic.Int32
	modelSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/ggml-base.en.bin" {
			http.NotFound(w, r)
			return
		}
		downloads.Add(1)
		_, _ = w.Write([]byte("ggml-fake-weights"))
	}))
	defer modelSrv.Close()

	tmpDir := t.TempDir()
	modelsDir := filepath.Join(tmpDir, "models")
	wavPath := filepath.Join(tmpDir, "input.wav")
	writeTest16kMonoWAV(t, wavPath, 2.0)

	argsLog := filepath.Join(tmpDir, "cli-args.txt")
	stubCLI := filepath.Join(tmpDir, "whisper-cli")
	script := `#!/bin/sh
echo "$*" >> "` + argsLog + `"
OUT_PREFIX=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -of)
      shift
      OUT_PREFIX="$1"
      ;;
  esac
  shift
done
cat > "${OUT_PREFIX}.json" <<'JSON'
{"transcription":[{"offsets":{"from":0,"to":1500},"text":"Hello world","tokens":[{"text":" Hello","offsets":{"from":100,"to":600},"t_dtw":12},{"text":" world","offsets":{"from":600,"to":1200},"t_dtw":62}]}]}
JSON
`
	if err := os.WriteFile(stubCLI, []byte(script), 0755); err != nil {
		t.Fatalf("writing stub whisper-cli: %v", err)
	}

	tr, err := NewWhisperCPPTranscriber(config.TranscriptionConfig{
		Provider:   "whisper_cpp",
		BinaryPath: stubCLI,
		ModelsDir:  modelsDir,
		Model:      "base.en",
		Threads:    2,
	}, tmpDir)
	if err != nil {
		t.Fatalf("NewWhisperCPPTranscriber failed: %v", err)
	}
	tr.SetModelBaseURL(modelSrv.URL)

	words, err := tr.Transcribe(context.Background(), TranscribeRequest{AudioPath: wavPath})
	if err != nil {
		t.Fatalf("Transcribe failed: %v", err)
	}
	if len(words) != 2 || words[0].Text != "Hello" || words[1].Text != "world" {
		t.Fatalf("unexpected words: %+v", words)
	}
	if downloads.Load() != 1 {
		t.Errorf("expected 1 model download, got %d", downloads.Load())
	}

	// Second call must reuse cached model on disk
	if _, err := tr.Transcribe(context.Background(), TranscribeRequest{AudioPath: wavPath}); err != nil {
		t.Fatalf("second Transcribe failed: %v", err)
	}
	if downloads.Load() != 1 {
		t.Errorf("expected cached model reused without second download, got %d downloads", downloads.Load())
	}

	argsBytes, _ := os.ReadFile(argsLog)
	argsStr := string(argsBytes)
	if strings.Contains(argsStr, "--vad") {
		t.Errorf("whisper-cli must NEVER receive --vad flag, got: %s", argsStr)
	}
	for _, want := range []string{"-ojf", "-dtw base.en", "-nfa", "-t 2"} {
		if !strings.Contains(argsStr, want) {
			t.Errorf("expected %q in whisper-cli args, got: %s", want, argsStr)
		}
	}
}

func TestWhisperCPP_RetryWithoutDTWOnUnsupportedFlag(t *testing.T) {
	tmpDir := t.TempDir()
	modelsDir := filepath.Join(tmpDir, "models")
	_ = os.MkdirAll(modelsDir, 0755)
	_ = os.WriteFile(filepath.Join(modelsDir, "ggml-tiny.en.bin"), []byte("weights"), 0644)

	wavPath := filepath.Join(tmpDir, "audio.wav")
	writeTest16kMonoWAV(t, wavPath, 1.5)

	argsLog := filepath.Join(tmpDir, "calls.log")
	stubCLI := filepath.Join(tmpDir, "whisper-cli")
	script := `#!/bin/sh
echo "$*" >> "` + argsLog + `"
HAS_DTW=0
OUT_PREFIX=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -dtw) HAS_DTW=1 ;;
    -of) shift; OUT_PREFIX="$1" ;;
  esac
  shift
done
if [ "$HAS_DTW" = "1" ]; then
  echo "error: unknown argument: -dtw" >&2
  exit 1
fi
cat > "${OUT_PREFIX}.json" <<'JSON'
{"transcription":[{"offsets":{"from":0,"to":1000},"text":"Fallback works","tokens":[{"text":" Fallback","offsets":{"from":100,"to":400},"t_dtw":-1},{"text":" works","offsets":{"from":400,"to":900},"t_dtw":-1}]}]}
JSON
`
	if err := os.WriteFile(stubCLI, []byte(script), 0755); err != nil {
		t.Fatalf("writing stub script: %v", err)
	}

	tr, err := NewWhisperCPPTranscriber(config.TranscriptionConfig{
		BinaryPath: stubCLI,
		ModelsDir:  modelsDir,
		Model:      "tiny.en",
	}, tmpDir)
	if err != nil {
		t.Fatalf("NewWhisperCPPTranscriber failed: %v", err)
	}

	words, err := tr.Transcribe(context.Background(), TranscribeRequest{AudioPath: wavPath})
	if err != nil {
		t.Fatalf("expected retry without DTW to succeed, got err=%v", err)
	}
	if len(words) != 2 || words[0].Text != "Fallback" || words[1].Text != "works" {
		t.Fatalf("unexpected fallback words: %+v", words)
	}

	logBytes, _ := os.ReadFile(argsLog)
	lines := strings.Split(strings.TrimSpace(string(logBytes)), "\n")
	if len(lines) != 2 {
		t.Fatalf("expected 2 CLI invocations (initial + retry), got %d: %q", len(lines), string(logBytes))
	}
}

func TestResolveTranscriber(t *testing.T) {
	tmpDir := t.TempDir()
	stubCLI := filepath.Join(tmpDir, "whisper-cli")
	_ = os.WriteFile(stubCLI, []byte("#!/bin/sh\n"), 0755)

	// 1. Auto prefers explicit base_url -> openai even if binary exists
	tr, name, err := ResolveTranscriber(config.AIConfig{
		Transcription: config.TranscriptionConfig{
			Provider:   "auto",
			BaseURL:    "http://localhost:8000",
			BinaryPath: stubCLI,
		},
	}, tmpDir)
	if err != nil || name != "openai" || tr.Name() != "openai" {
		t.Errorf("expected auto+base_url -> openai, got name=%q err=%v", name, err)
	}

	// 2. Auto uses whisper_cpp when binary exists and no explicit base_url
	_, name, err = ResolveTranscriber(config.AIConfig{
		Provider: "openai",
		APIKey:   "sk-top",
		Transcription: config.TranscriptionConfig{
			Provider:   "auto",
			BinaryPath: stubCLI,
		},
	}, tmpDir)
	if err != nil || name != "whisper_cpp" {
		t.Errorf("expected auto+binary -> whisper_cpp, got name=%q err=%v", name, err)
	}

	// 3. Auto uses top-level OpenAI api_key when whisper-cli is absent
	_, name, err = ResolveTranscriber(config.AIConfig{
		Provider: "openai",
		APIKey:   "sk-top",
		Transcription: config.TranscriptionConfig{
			Provider:   "auto",
			BinaryPath: filepath.Join(tmpDir, "missing-whisper-cli"),
		},
	}, tmpDir)
	if err != nil || name != "openai" {
		t.Errorf("expected auto fallback to top-level OpenAI key, got name=%q err=%v", name, err)
	}

	// 4. Explicit openai without key or base_url fails
	if _, _, err := ResolveTranscriber(config.AIConfig{
		Transcription: config.TranscriptionConfig{Provider: "openai"},
	}, tmpDir); err == nil {
		t.Errorf("expected error for explicit openai without api_key or base_url")
	}

	// 5. Explicit whisper_cpp with missing binary fails
	if _, _, err := ResolveTranscriber(config.AIConfig{
		Transcription: config.TranscriptionConfig{
			Provider:   "whisper_cpp",
			BinaryPath: filepath.Join(tmpDir, "nonexistent-cli"),
		},
	}, tmpDir); err == nil {
		t.Errorf("expected error for explicit whisper_cpp with missing binary")
	}
}
