package api

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/shelfd/shelfd/internal/epub"
	"github.com/shelfd/shelfd/internal/events"
	"github.com/shelfd/shelfd/internal/jobs"
	"github.com/shelfd/shelfd/internal/readalong"
	"github.com/shelfd/shelfd/internal/repository"
)

type regenerateReadalongRequest struct {
	Language string `json:"language,omitempty"`
}

// RegenerateBookReadalong triggers an asynchronous background job to analyze a book's
// audio track(s), generate word-level timestamps, and update its EPUB SMIL overlays.
func (h *BookHandler) RegenerateBookReadalong(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSONError(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}

	bookID := r.PathValue("id")
	if bookID == "" {
		bookID = extractIDFromPath(r.URL.Path, "books")
	}
	if bookID == "" {
		writeJSONError(w, http.StatusBadRequest, "Book ID required")
		return
	}

	var bodyReq regenerateReadalongRequest
	if r.Body != nil {
		dec := json.NewDecoder(io.LimitReader(r.Body, 1<<20))
		if err := dec.Decode(&bodyReq); err != nil && !errors.Is(err, io.EOF) {
			writeJSONError(w, http.StatusBadRequest, "Invalid JSON request body")
			return
		}
	}

	book, err := h.repo.GetBookByID(r.Context(), bookID)
	if errors.Is(err, repository.ErrNotFound) || book == nil {
		writeJSONError(w, http.StatusNotFound, "Book not found")
		return
	}
	if err != nil {
		writeJSONError(w, http.StatusInternalServerError, fmt.Sprintf("Failed to load book: %v", err))
		return
	}

	if book.BookType == "audiobook" || book.Layout == "pdf" {
		writeJSONError(w, http.StatusBadRequest, "Read-along highlight regeneration requires an EPUB book with narration audio")
		return
	}

	files, _ := h.repo.GetBookFilesByBookID(r.Context(), book.ID)
	epubPath := h.resolveBookEPUBPath(book, files)
	if epubPath == "" {
		writeJSONError(w, http.StatusBadRequest, "Book does not have an EPUB file on disk")
		return
	}

	// Collect external audio files sorted deterministically if linked to the book.
	var audioFiles []*repository.BookFile
	for _, f := range files {
		if f == nil {
			continue
		}
		if f.FileType == "audiobook" || f.FileType == "audio" {
			audioFiles = append(audioFiles, f)
		}
	}
	sort.Slice(audioFiles, func(i, j int) bool {
		return audioFiles[i].FilePath < audioFiles[j].FilePath
	})

	var externalAudio []readalong.AudioTrackInput
	for _, af := range audioFiles {
		resolvedAudio := resolveStoredPath(h.libraryDir, h.dataDir, af.FilePath)
		if resolvedAudio == "" {
			continue
		}
		var dur float64
		if af.DurationSeconds != nil && *af.DurationSeconds > 0 {
			dur = *af.DurationSeconds
		}
		externalAudio = append(externalAudio, readalong.AudioTrackInput{
			FilePath:        resolvedAudio,
			LogicalPath:     filepath.Base(resolvedAudio),
			DurationSeconds: dur,
		})
	}

	if len(externalAudio) == 0 {
		reader, openErr := epub.Open(epubPath)
		if openErr != nil {
			writeJSONError(w, http.StatusBadRequest, fmt.Sprintf("Failed to open EPUB archive: %v", openErr))
			return
		}
		hasEmbedded := reader.HasEmbeddedAudio()
		reader.Close()
		if !hasEmbedded {
			writeJSONError(w, http.StatusBadRequest, "Book has no audio track for read-along synchronization")
			return
		}
	}

	if h.readalongService == nil {
		writeJSONError(w, http.StatusServiceUnavailable, "Read-along transcription service is not configured")
		return
	}
	if _, _, err := h.readalongService.ResolveTranscriber(); err != nil {
		writeJSONError(w, http.StatusServiceUnavailable, fmt.Sprintf("Read-along transcription unavailable: %v", err))
		return
	}

	userID := ""
	if u := CurrentUser(r.Context()); u != nil {
		userID = u.ID
	}

	h.readalongMu.Lock()
	if h.jobManager != nil {
		if existingID, ok := h.activeReadalong[book.ID]; ok && existingID != "" {
			if existing := h.jobManager.Get(existingID); existing != nil && existing.IsActive() {
				h.readalongMu.Unlock()
				writeJSON(w, http.StatusOK, map[string]any{
					"status": "already_running",
					"job":    existing,
				})
				return
			}
		}
		for _, j := range h.jobManager.ListForUser(userID) {
			if j.Kind == jobs.KindReadalongSync && j.IsActive() {
				if bid, _ := j.Metadata["book_id"].(string); bid == book.ID {
					if h.activeReadalong == nil {
						h.activeReadalong = make(map[string]string)
					}
					h.activeReadalong[book.ID] = j.ID
					jobCopy := j
					h.readalongMu.Unlock()
					writeJSON(w, http.StatusOK, map[string]any{
						"status": "already_running",
						"job":    &jobCopy,
					})
					return
				}
			}
		}
	}

	var job *jobs.Job
	if h.jobManager != nil {
		job = h.jobManager.Create(jobs.CreateOptions{
			Kind:     jobs.KindReadalongSync,
			UserID:   userID,
			Title:    fmt.Sprintf("Regenerating highlights: %s", book.Title),
			Subtitle: "Analyzing narration audio",
			Status:   jobs.StatusRunning,
			Total:    100,
			Message:  "Starting read-along synchronization...",
			Metadata: map[string]any{
				"book_id":    book.ID,
				"book_title": book.Title,
			},
		})
		if h.activeReadalong == nil {
			h.activeReadalong = make(map[string]string)
		}
		h.activeReadalong[book.ID] = job.ID
	}
	h.readalongMu.Unlock()

	jobID := ""
	if job != nil {
		jobID = job.ID
	}

	bookCopy := *book
	lang := strings.TrimSpace(bodyReq.Language)

	go func() {
		defer func() {
			h.readalongMu.Lock()
			if h.activeReadalong != nil && h.activeReadalong[bookCopy.ID] == jobID {
				delete(h.activeReadalong, bookCopy.ID)
			}
			h.readalongMu.Unlock()
		}()

		bgCtx, cancel := context.WithTimeout(context.Background(), 2*time.Hour)
		defer cancel()

		res, runErr := h.readalongService.RegenerateBook(bgCtx, readalong.RegenerateOptions{
			BookID:        bookCopy.ID,
			EPUBPath:      epubPath,
			ExternalAudio: externalAudio,
			Language:      lang,
			OnProgress: func(progress float64, message string) {
				if h.jobManager == nil || jobID == "" {
					return
				}
				pct := progress * 100.0
				if pct < 0 {
					pct = 0
				} else if pct > 100 {
					pct = 100
				}
				curr := int(math.Round(pct))
				total := 100
				msg := message
				h.jobManager.UpdateProgress(jobID, jobs.ProgressUpdate{
					Current:         &curr,
					Total:           &total,
					ItemProgressPct: &pct,
					Message:         &msg,
				})
			},
		})
		if runErr != nil {
			if h.jobManager != nil && jobID != "" {
				h.jobManager.Fail(jobID, runErr.Error())
			}
			h.logger.Warn("Read-along highlight regeneration failed", "book_id", bookCopy.ID, "error", runErr)
			return
		}

		// Persist updated EPUB stats and resolved duration in repository
		if fi, statErr := os.Stat(epubPath); statErr == nil {
			sz := fi.Size()
			mt := fi.ModTime().UTC().Truncate(time.Second)
			if strings.HasSuffix(strings.ToLower(bookCopy.FilePath), ".epub") {
				bookCopy.FileSizeBytes = &sz
				bookCopy.FileModifiedAt = &mt
			}
		}
		if res.DurationSeconds > 0 && (bookCopy.DurationSeconds == nil || *bookCopy.DurationSeconds <= 0 || len(externalAudio) == 0) {
			dur := res.DurationSeconds
			bookCopy.DurationSeconds = &dur
		}
		if updErr := h.repo.UpdateBook(bgCtx, &bookCopy); updErr != nil {
			h.logger.Warn("Failed to update book record after read-along regeneration", "book_id", bookCopy.ID, "error", updErr)
		}

		if h.jobManager != nil && jobID != "" {
			h.jobManager.Complete(jobID, fmt.Sprintf("Updated %d word highlights across %d chapters", res.SegmentCount, res.ChapterCount), map[string]any{
				"book_id":          bookCopy.ID,
				"book_title":       bookCopy.Title,
				"provider":         res.Provider,
				"matched_words":    res.MatchedWords,
				"total_words":      res.TotalWords,
				"segment_count":    res.SegmentCount,
				"duration_seconds": res.DurationSeconds,
			})
		}

		if h.hub != nil {
			h.hub.Broadcast(events.Event{
				Type: events.EventBookUpdated,
				Data: BuildBookListItem(bgCtx, h.repo, &bookCopy),
			})
		}
	}()

	writeJSON(w, http.StatusAccepted, map[string]any{
		"status": "started",
		"job":    job,
	})
}
