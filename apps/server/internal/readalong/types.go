package readalong

import (
	"context"
	"strings"
)

// TimedWord represents a single spoken word emitted by a speech-to-text provider
// with timestamps in seconds relative to the transcribed audio file.
type TimedWord struct {
	Text  string
	Begin float64
	End   float64
}

// ProgressFunc reports fractional completion in [0, 1] alongside a human-readable stage message.
type ProgressFunc func(progress float64, message string)

// TranscribeRequest configures a single audio file transcription call.
type TranscribeRequest struct {
	AudioPath  string
	Language   string
	OnProgress ProgressFunc
}

// Transcriber produces word-level timestamps for an audio track.
type Transcriber interface {
	Name() string
	Transcribe(ctx context.Context, req TranscribeRequest) ([]TimedWord, error)
}

// AudioTrackInput describes an audio file used as a narration source during regeneration.
type AudioTrackInput struct {
	FilePath        string  // Local filesystem path to read/transcode audio bytes from
	LogicalPath     string  // Path/href recorded in SMIL <audio src="...">
	DurationSeconds float64 // Optional known duration; 0 probes automatically
}

// RegenerateOptions configures read-along word highlight regeneration for a book.
type RegenerateOptions struct {
	BookID        string
	EPUBPath      string
	ExternalAudio []AudioTrackInput // Optional ordered external audio tracks; empty uses embedded EPUB audio
	Language      string
	DryRun        bool
	OnProgress    ProgressFunc
}

// RegenerateResult summarizes the outcome of regenerating read-along highlights.
type RegenerateResult struct {
	BookID          string  `json:"book_id"`
	Provider        string  `json:"provider"`
	BackupPath      string  `json:"backup_path,omitempty"`
	TrackCount      int     `json:"track_count"`
	ChapterCount    int     `json:"chapter_count"`
	TotalWords      int     `json:"total_words"`
	MatchedWords    int     `json:"matched_words"`
	SegmentCount    int     `json:"segment_count"`
	DurationSeconds float64 `json:"duration_seconds"`
}

func reportProgress(fn ProgressFunc, progress float64, msg string) {
	if fn == nil {
		return
	}
	if progress < 0 {
		progress = 0
	} else if progress > 1 {
		progress = 1
	}
	fn(progress, msg)
}

func scaleProgress(parent ProgressFunc, base, span float64) ProgressFunc {
	if parent == nil {
		return nil
	}
	return func(p float64, msg string) {
		if p < 0 {
			p = 0
		} else if p > 1 {
			p = 1
		}
		reportProgress(parent, base+span*p, msg)
	}
}

func splitHyphenatedTimedWords(words []TimedWord) []TimedWord {
	if len(words) == 0 {
		return nil
	}
	out := make([]TimedWord, 0, len(words))
	for _, w := range words {
		text := strings.TrimSpace(w.Text)
		if text == "" {
			continue
		}
		parts := splitOnDashSeparators(text)
		if len(parts) <= 1 {
			out = append(out, TimedWord{Text: text, Begin: w.Begin, End: w.End})
			continue
		}
		totalWeight := 0
		for _, p := range parts {
			totalWeight += len([]rune(p))
		}
		if totalWeight <= 0 {
			totalWeight = len(parts)
		}
		dur := w.End - w.Begin
		if dur < 0 {
			dur = 0
		}
		cursor := w.Begin
		used := 0
		for i, p := range parts {
			pw := len([]rune(p))
			if pw <= 0 {
				pw = 1
			}
			var end float64
			if i == len(parts)-1 {
				end = w.End
			} else {
				used += pw
				end = w.Begin + dur*float64(used)/float64(totalWeight)
			}
			if end < cursor {
				end = cursor
			}
			out = append(out, TimedWord{Text: p, Begin: cursor, End: end})
			cursor = end
		}
	}
	return out
}

func splitOnDashSeparators(s string) []string {
	if !strings.ContainsAny(s, "-—–/") {
		return []string{s}
	}
	var parts []string
	var cur strings.Builder
	for _, r := range s {
		switch r {
		case '-', '—', '–', '/':
			if cur.Len() > 0 {
				parts = append(parts, cur.String())
				cur.Reset()
			}
		default:
			cur.WriteRune(r)
		}
	}
	if cur.Len() > 0 {
		parts = append(parts, cur.String())
	}
	if len(parts) == 0 {
		return []string{s}
	}
	return parts
}
