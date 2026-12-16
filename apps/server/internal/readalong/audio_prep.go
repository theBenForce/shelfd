package readalong

import (
	"bytes"
	"context"
	"encoding/binary"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"

	"github.com/shelfd/shelfd/internal/audio"
)

const (
	defaultOpenAIMaxChunkBytes   int64   = 24 * 1024 * 1024
	defaultWhisperMaxChunkSec    float64 = 1800 // 30 minutes
	openAISegmentBitrateBytesSec float64 = 8000 // 64 kbps mono MP3 ~= 8000 bytes/s
)

// AudioChunk represents a prepared audio file ready to send to a transcription engine
// along with its cumulative timeline offset relative to the start of the source track.
type AudioChunk struct {
	FilePath        string
	OffsetSeconds   float64
	DurationSeconds float64
	Cleanup         func()
}

// ResolveFFmpegBinary finds an executable ffmpeg binary path.
func ResolveFFmpegBinary(configured string) (string, error) {
	if c := strings.TrimSpace(configured); c != "" {
		if strings.ContainsRune(c, os.PathSeparator) || strings.ContainsRune(c, '/') {
			if info, err := os.Stat(c); err == nil && !info.IsDir() {
				return c, nil
			}
			return "", fmt.Errorf("configured ffmpeg binary not found at %q", c)
		}
		p, err := exec.LookPath(c)
		if err != nil {
			return "", fmt.Errorf("configured ffmpeg binary %q not found in PATH: %w", c, err)
		}
		return p, nil
	}
	p, err := exec.LookPath("ffmpeg")
	if err != nil {
		return "", fmt.Errorf("ffmpeg binary not found in PATH: %w", err)
	}
	return p, nil
}

func resolveFFprobeBinary(ffmpegPath string) string {
	if ffmpegPath != "" {
		dir := filepath.Dir(ffmpegPath)
		base := filepath.Base(ffmpegPath)
		if strings.ContainsRune(ffmpegPath, os.PathSeparator) || strings.ContainsRune(ffmpegPath, '/') {
			cand := filepath.Join(dir, "ffprobe")
			if info, err := os.Stat(cand); err == nil && !info.IsDir() {
				return cand
			}
			if strings.Contains(base, "ffmpeg") {
				cand2 := filepath.Join(dir, strings.Replace(base, "ffmpeg", "ffprobe", 1))
				if info, err := os.Stat(cand2); err == nil && !info.IsDir() {
					return cand2
				}
			}
		}
	}
	if p, err := exec.LookPath("ffprobe"); err == nil {
		return p
	}
	return ""
}

// ProbeAudioDuration determines the duration of an audio file in seconds using pure-Go
// WAV / MP3 / M4A / M4B parsers first and falling back to ffprobe when available.
func ProbeAudioDuration(ctx context.Context, filePath, ffmpegPath string) (float64, error) {
	ext := strings.ToLower(filepath.Ext(filePath))
	if ext == ".wav" {
		if dur, ok := probeWAVDuration(filePath); ok && dur > 0 {
			return dur, nil
		}
	}

	if meta, err := audio.ExtractMetadata(filePath); err == nil && meta != nil && meta.DurationSeconds > 0 {
		return meta.DurationSeconds, nil
	}

	ffprobe := resolveFFprobeBinary(ffmpegPath)
	if ffprobe != "" {
		cmd := exec.CommandContext(
			ctx,
			ffprobe,
			"-v", "error",
			"-show_entries", "format=duration",
			"-of", "default=noprint_wrappers=1:nokey=1",
			filePath,
		)
		out, err := cmd.Output()
		if err == nil {
			trimmed := strings.TrimSpace(string(out))
			if dur, parseErr := strconv.ParseFloat(trimmed, 64); parseErr == nil && dur > 0 {
				return dur, nil
			}
		}
	}

	return 0, fmt.Errorf("unable to determine duration for audio file %q", filePath)
}

func probeWAVFormat(filePath string) (sampleRate uint32, channels uint16, bitsPerSample uint16, duration float64, ok bool) {
	f, err := os.Open(filePath)
	if err != nil {
		return 0, 0, 0, 0, false
	}
	defer f.Close()

	var header [12]byte
	if _, err := io.ReadFull(f, header[:]); err != nil {
		return 0, 0, 0, 0, false
	}
	if string(header[0:4]) != "RIFF" || string(header[8:12]) != "WAVE" {
		return 0, 0, 0, 0, false
	}

	var audioFormat uint16
	var byteRate uint32
	var dataSize uint32
	var haveFmt, haveData bool

	for {
		var chunkHdr [8]byte
		if _, err := io.ReadFull(f, chunkHdr[:]); err != nil {
			break
		}
		chunkID := string(chunkHdr[0:4])
		chunkSize := binary.LittleEndian.Uint32(chunkHdr[4:8])

		switch chunkID {
		case "fmt ":
			bufSize := chunkSize
			if bufSize > 64 {
				bufSize = 64
			}
			if bufSize >= 16 {
				buf := make([]byte, bufSize)
				if _, err := io.ReadFull(f, buf); err != nil {
					return 0, 0, 0, 0, false
				}
				audioFormat = binary.LittleEndian.Uint16(buf[0:2])
				channels = binary.LittleEndian.Uint16(buf[2:4])
				sampleRate = binary.LittleEndian.Uint32(buf[4:8])
				byteRate = binary.LittleEndian.Uint32(buf[8:12])
				bitsPerSample = binary.LittleEndian.Uint16(buf[14:16])
				haveFmt = audioFormat == 1 && channels > 0 && sampleRate > 0 && byteRate > 0
				if remaining := int64(chunkSize) - int64(bufSize); remaining > 0 {
					if _, err := f.Seek(remaining, io.SeekCurrent); err != nil {
						return 0, 0, 0, 0, false
					}
				}
			} else if _, err := f.Seek(int64(chunkSize), io.SeekCurrent); err != nil {
				return 0, 0, 0, 0, false
			}
		case "data":
			dataSize = chunkSize
			haveData = true
			if _, err := f.Seek(int64(chunkSize), io.SeekCurrent); err != nil {
				// Reached EOF even if chunkSize was padded; rely on haveData
				break
			}
		default:
			if _, err := f.Seek(int64(chunkSize), io.SeekCurrent); err != nil {
				break
			}
		}

		// RIFF chunks are word-aligned (padded to even size).
		if chunkSize%2 == 1 {
			_, _ = f.Seek(1, io.SeekCurrent)
		}
		if haveFmt && haveData {
			break
		}
	}

	if !haveFmt || !haveData || byteRate == 0 {
		return 0, 0, 0, 0, false
	}
	return sampleRate, channels, bitsPerSample, float64(dataSize) / float64(byteRate), true
}

func probeWAVDuration(filePath string) (float64, bool) {
	_, _, _, dur, ok := probeWAVFormat(filePath)
	return dur, ok
}

func is16kMonoPCMWAV(filePath string) (float64, bool) {
	sr, ch, bps, dur, ok := probeWAVFormat(filePath)
	if !ok {
		return 0, false
	}
	return dur, sr == 16000 && ch == 1 && bps == 16
}

// PrepareWAVChunks converts audioPath into one or more 16kHz mono PCM WAV chunks
// suitable for whisper.cpp, probing each chunk's duration for cumulative offsets.
func PrepareWAVChunks(ctx context.Context, audioPath, ffmpegPath string, maxChunkSeconds float64) ([]AudioChunk, float64, error) {
	if maxChunkSeconds <= 0 {
		maxChunkSeconds = defaultWhisperMaxChunkSec
	}

	// Fast path: already 16kHz mono 16-bit PCM WAV within chunk duration limit.
	if dur, ok := is16kMonoPCMWAV(audioPath); ok && dur > 0 && dur <= maxChunkSeconds {
		return []AudioChunk{{
			FilePath:        audioPath,
			OffsetSeconds:   0,
			DurationSeconds: dur,
			Cleanup:         func() {},
		}}, dur, nil
	}

	ffmpegBin, err := ResolveFFmpegBinary(ffmpegPath)
	if err != nil {
		return nil, 0, err
	}

	tmpDir, err := os.MkdirTemp("", "shelfd-whisper-wav-*")
	if err != nil {
		return nil, 0, fmt.Errorf("creating temp dir for wav chunks: %w", err)
	}
	cleanupDir := func() { _ = os.RemoveAll(tmpDir) }

	segSec := int(maxChunkSeconds)
	if segSec < 1 {
		segSec = 1
	}
	outPattern := filepath.Join(tmpDir, "chunk_%04d.wav")

	var stderr bytes.Buffer
	cmd := exec.CommandContext(
		ctx,
		ffmpegBin,
		"-y",
		"-v", "error",
		"-i", audioPath,
		"-vn",
		"-ac", "1",
		"-ar", "16000",
		"-c:a", "pcm_s16le",
		"-f", "segment",
		"-segment_time", strconv.Itoa(segSec),
		"-reset_timestamps", "1",
		outPattern,
	)
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		cleanupDir()
		errMsg := strings.TrimSpace(stderr.String())
		if errMsg != "" {
			return nil, 0, fmt.Errorf("ffmpeg wav conversion failed: %w: %s", err, errMsg)
		}
		return nil, 0, fmt.Errorf("ffmpeg wav conversion failed: %w", err)
	}

	matches, err := filepath.Glob(filepath.Join(tmpDir, "chunk_*.wav"))
	if err != nil || len(matches) == 0 {
		cleanupDir()
		return nil, 0, fmt.Errorf("ffmpeg produced no wav chunks")
	}
	sort.Strings(matches)

	chunks := make([]AudioChunk, 0, len(matches))
	var offset float64
	for i, chunkPath := range matches {
		dur, durErr := ProbeAudioDuration(ctx, chunkPath, ffmpegBin)
		if durErr != nil {
			if len(matches) == 1 {
				// Best effort single-chunk fallback if source duration can be probed.
				if srcDur, srcErr := ProbeAudioDuration(ctx, audioPath, ffmpegBin); srcErr == nil && srcDur > 0 {
					dur = srcDur
					durErr = nil
				}
			}
			if durErr != nil {
				cleanupDir()
				return nil, 0, fmt.Errorf("probing duration of wav chunk %d: %w", i, durErr)
			}
		}
		var chunkCleanup func()
		if i == 0 {
			chunkCleanup = cleanupDir
		} else {
			chunkCleanup = func() {}
		}
		chunks = append(chunks, AudioChunk{
			FilePath:        chunkPath,
			OffsetSeconds:   offset,
			DurationSeconds: dur,
			Cleanup:         chunkCleanup,
		})
		offset += dur
	}

	return chunks, offset, nil
}

func isOpenAISupportedExt(ext string) bool {
	switch strings.ToLower(ext) {
	case ".mp3", ".mp4", ".mpeg", ".mpga", ".m4a", ".wav", ".webm", ".ogg", ".flac":
		return true
	default:
		return false
	}
}

// PrepareOpenAIChunks prepares audioPath for an OpenAI-compatible /v1/audio/transcriptions endpoint.
// When .m4b fits within maxBytes, it aliases/copies to .m4a without re-encoding; otherwise oversized
// or unsupported files are segmented into 64kbps mono MP3 chunks under maxBytes.
func PrepareOpenAIChunks(ctx context.Context, audioPath, ffmpegPath string, maxBytes int64) ([]AudioChunk, float64, error) {
	if maxBytes <= 0 {
		maxBytes = defaultOpenAIMaxChunkBytes
	}

	fi, err := os.Stat(audioPath)
	if err != nil {
		return nil, 0, fmt.Errorf("stating audio file: %w", err)
	}
	ext := strings.ToLower(filepath.Ext(audioPath))

	if ext == ".m4b" && fi.Size() <= maxBytes {
		tmpDir, err := os.MkdirTemp("", "shelfd-openai-m4a-*")
		if err != nil {
			return nil, 0, fmt.Errorf("creating temp dir for m4a alias: %w", err)
		}
		cleanupDir := func() { _ = os.RemoveAll(tmpDir) }
		base := strings.TrimSuffix(filepath.Base(audioPath), filepath.Ext(audioPath))
		if base == "" {
			base = "track"
		}
		aliasPath := filepath.Join(tmpDir, base+".m4a")
		if err := linkOrCopyFile(audioPath, aliasPath); err != nil {
			cleanupDir()
			return nil, 0, fmt.Errorf("aliasing m4b to m4a: %w", err)
		}
		dur, _ := ProbeAudioDuration(ctx, aliasPath, ffmpegPath)
		return []AudioChunk{{
			FilePath:        aliasPath,
			OffsetSeconds:   0,
			DurationSeconds: dur,
			Cleanup:         cleanupDir,
		}}, dur, nil
	}

	if isOpenAISupportedExt(ext) && fi.Size() <= maxBytes {
		dur, _ := ProbeAudioDuration(ctx, audioPath, ffmpegPath)
		return []AudioChunk{{
			FilePath:        audioPath,
			OffsetSeconds:   0,
			DurationSeconds: dur,
			Cleanup:         func() {},
		}}, dur, nil
	}

	ffmpegBin, err := ResolveFFmpegBinary(ffmpegPath)
	if err != nil {
		return nil, 0, err
	}

	tmpDir, err := os.MkdirTemp("", "shelfd-openai-mp3-*")
	if err != nil {
		return nil, 0, fmt.Errorf("creating temp dir for mp3 chunks: %w", err)
	}
	cleanupDir := func() { _ = os.RemoveAll(tmpDir) }

	// Target ~70% of maxBytes at 64kbps mono MP3 (~8 KB/s) so VBR spikes stay safely under limit.
	segSec := int((float64(maxBytes) * 0.70) / openAISegmentBitrateBytesSec)
	if segSec < 10 {
		segSec = 10
	}
	if segSec > 1800 {
		segSec = 1800
	}
	outPattern := filepath.Join(tmpDir, "chunk_%04d.mp3")

	var stderr bytes.Buffer
	cmd := exec.CommandContext(
		ctx,
		ffmpegBin,
		"-y",
		"-v", "error",
		"-i", audioPath,
		"-vn",
		"-ac", "1",
		"-ar", "16000",
		"-b:a", "64k",
		"-f", "segment",
		"-segment_time", strconv.Itoa(segSec),
		"-reset_timestamps", "1",
		outPattern,
	)
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		cleanupDir()
		errMsg := strings.TrimSpace(stderr.String())
		if errMsg != "" {
			return nil, 0, fmt.Errorf("ffmpeg mp3 chunking failed: %w: %s", err, errMsg)
		}
		return nil, 0, fmt.Errorf("ffmpeg mp3 chunking failed: %w", err)
	}

	matches, err := filepath.Glob(filepath.Join(tmpDir, "chunk_*.mp3"))
	if err != nil || len(matches) == 0 {
		cleanupDir()
		return nil, 0, fmt.Errorf("ffmpeg produced no mp3 chunks")
	}
	sort.Strings(matches)

	chunks := make([]AudioChunk, 0, len(matches))
	var offset float64
	for i, chunkPath := range matches {
		var dur float64
		if len(matches) > 1 || i < len(matches)-1 {
			d, durErr := ProbeAudioDuration(ctx, chunkPath, ffmpegBin)
			if durErr != nil {
				cleanupDir()
				return nil, 0, fmt.Errorf("probing duration of mp3 chunk %d: %w", i, durErr)
			}
			dur = d
		} else {
			dur, _ = ProbeAudioDuration(ctx, chunkPath, ffmpegBin)
		}
		var chunkCleanup func()
		if i == 0 {
			chunkCleanup = cleanupDir
		} else {
			chunkCleanup = func() {}
		}
		chunks = append(chunks, AudioChunk{
			FilePath:        chunkPath,
			OffsetSeconds:   offset,
			DurationSeconds: dur,
			Cleanup:         chunkCleanup,
		})
		offset += dur
	}

	return chunks, offset, nil
}

func linkOrCopyFile(src, dst string) error {
	if err := os.Link(src, dst); err == nil {
		return nil
	}
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()

	out, err := os.Create(dst)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		return err
	}
	return out.Close()
}
