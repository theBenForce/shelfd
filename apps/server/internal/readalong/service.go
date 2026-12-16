package readalong

import (
	"archive/zip"
	"context"
	"fmt"
	"io"
	"log/slog"
	"os"
	"path"
	"path/filepath"
	"strings"

	"github.com/shelfd/shelfd/internal/config"
	"github.com/shelfd/shelfd/internal/epub"
)

// Service orchestrates read-along audio transcription, word-level text alignment,
// original EPUB backup preservation, and atomic EPUB SMIL/OPF updates.
type Service struct {
	cfg                 config.AIConfig
	dataDir             string
	logger              *slog.Logger
	transcriberOverride Transcriber
}

// NewService constructs a read-along synchronization service using configured AI/transcription settings.
func NewService(cfg config.AIConfig, dataDir string, logger *slog.Logger) *Service {
	if logger == nil {
		logger = slog.Default()
	}
	return &Service{
		cfg:     cfg,
		dataDir: strings.TrimSpace(dataDir),
		logger:  logger,
	}
}

// NewServiceWithTranscriber constructs a Service with an explicit Transcriber (useful for testing).
func NewServiceWithTranscriber(tr Transcriber, cfg config.AIConfig, dataDir string, logger *slog.Logger) *Service {
	svc := NewService(cfg, dataDir, logger)
	svc.transcriberOverride = tr
	return svc
}

// ResolveTranscriber returns the configured or auto-detected Transcriber backend.
func (s *Service) ResolveTranscriber() (Transcriber, string, error) {
	if s.transcriberOverride != nil {
		return s.transcriberOverride, s.transcriberOverride.Name(), nil
	}
	return ResolveTranscriber(s.cfg, s.dataDir)
}

type tokenizedChapter struct {
	doc          epub.SpineDocument
	updatedXHTML []byte
	changed      bool
	words        []epub.DocumentWord
}

// RegenerateBook analyzes the audio track(s) for an EPUB, aligns word timestamps against
// the spine text, writes a one-time backup under <dataDir>/backups/readalong, and updates
// the EPUB archive atomically with word spans and SMIL 3.0 media overlays.
func (s *Service) RegenerateBook(ctx context.Context, opts RegenerateOptions) (*RegenerateResult, error) {
	if strings.TrimSpace(opts.EPUBPath) == "" {
		return nil, fmt.Errorf("epub path is required")
	}

	transcriber, providerName, err := s.ResolveTranscriber()
	if err != nil {
		return nil, err
	}

	reportProgress(opts.OnProgress, 0.03, "Inspecting EPUB structure")

	reader, err := epub.Open(opts.EPUBPath)
	if err != nil {
		return nil, fmt.Errorf("opening epub %q: %w", opts.EPUBPath, err)
	}

	bookMeta, _ := reader.ParseBook()
	spineDocs, err := reader.SpineDocuments()
	if err != nil {
		reader.Close()
		return nil, fmt.Errorf("reading epub spine documents: %w", err)
	}
	if len(spineDocs) == 0 {
		reader.Close()
		return nil, fmt.Errorf("epub contains no spine documents")
	}

	existingManifest, _ := reader.ExtractMediaOverlays()
	embeddedAudioPaths := reader.EmbeddedAudioPaths()
	reader.Close()

	chapters := make([]tokenizedChapter, 0, len(spineDocs))
	totalWords := 0
	for _, doc := range spineDocs {
		updXHTML, words, changed, tokErr := epub.TokenizeXHTMLWords(doc.RawHTML)
		if tokErr != nil {
			return nil, fmt.Errorf("tokenizing chapter %d (%s): %w", doc.ChapterIndex, doc.FullPath, tokErr)
		}
		chapters = append(chapters, tokenizedChapter{
			doc:          doc,
			updatedXHTML: updXHTML,
			changed:      changed,
			words:        words,
		})
		totalWords += len(words)
	}
	if totalWords == 0 {
		return nil, fmt.Errorf("epub spine documents contain 0 alignable words")
	}

	// Resolve audio tracks (either external sidecars or embedded EPUB audio streams)
	var tracks []AudioTrackInput
	var cleanupExtracted func()
	if len(opts.ExternalAudio) > 0 {
		tracks = make([]AudioTrackInput, 0, len(opts.ExternalAudio))
		for _, ext := range opts.ExternalAudio {
			if strings.TrimSpace(ext.FilePath) == "" {
				continue
			}
			logical := strings.TrimSpace(ext.LogicalPath)
			if logical == "" {
				logical = filepath.Base(ext.FilePath)
			}
			tracks = append(tracks, AudioTrackInput{
				FilePath:        ext.FilePath,
				LogicalPath:     logical,
				DurationSeconds: ext.DurationSeconds,
			})
		}
	} else {
		if len(embeddedAudioPaths) == 0 {
			return nil, fmt.Errorf("epub has no embedded audio tracks and no external audio files were provided")
		}
		orderedEmbedded := orderEmbeddedAudioPaths(embeddedAudioPaths, existingManifest)
		tracks, cleanupExtracted, err = extractEmbeddedAudioTracks(opts.EPUBPath, orderedEmbedded)
		if err != nil {
			return nil, fmt.Errorf("extracting embedded audio from epub: %w", err)
		}
		defer cleanupExtracted()
	}
	if len(tracks) == 0 {
		return nil, fmt.Errorf("no valid audio tracks available for transcription")
	}

	lang := strings.TrimSpace(opts.Language)
	if lang == "" && bookMeta != nil {
		lang = normalizeEPUBLanguageForWhisper(bookMeta.Language)
	}

	reportProgress(opts.OnProgress, 0.08, fmt.Sprintf("Transcribing %d audio track(s) using %s", len(tracks), providerName))

	// Determine whether existing SMIL cleanly maps individual chapters to individual tracks
	// (e.g. LibriVox / chapter-per-MP3 multi-track books).
	chapterUpdates := make([]epub.ChapterMediaOverlayUpdate, 0, len(chapters))
	matchedWords := 0
	segmentCount := 0
	var totalDuration float64

	if perTrackChaps, ok := matchChaptersToTracksFromSMIL(tracks, chapters, existingManifest); ok {
		for trackIdx, track := range tracks {
			chapIndices := perTrackChaps[trackIdx]
			if len(chapIndices) == 0 {
				continue
			}
			tBase := 0.08 + 0.72*(float64(trackIdx)/float64(len(tracks)))
			tSpan := 0.72 / float64(len(tracks))
			spoken, tErr := transcriber.Transcribe(ctx, TranscribeRequest{
				AudioPath:  track.FilePath,
				Language:   lang,
				OnProgress: scaleProgress(opts.OnProgress, tBase, tSpan),
			})
			if tErr != nil {
				return nil, fmt.Errorf("transcribing track %d (%s): %w", trackIdx+1, track.LogicalPath, tErr)
			}

			var docWords []AlignDocWord
			for _, ci := range chapIndices {
				ch := chapters[ci]
				for _, w := range ch.words {
					docWords = append(docWords, AlignDocWord{
						ChapterIndex: ch.doc.ChapterIndex,
						FragmentID:   w.FragmentID,
						Text:         w.Text,
					})
				}
			}

			aligned, matched, aErr := AlignWords(docWords, spoken)
			if aErr != nil {
				return nil, fmt.Errorf("aligning track %d (%s): %w", trackIdx+1, track.LogicalPath, aErr)
			}
			matchedWords += matched

			dur := track.DurationSeconds
			if dur <= 0 {
				if probed, pErr := ProbeAudioDuration(ctx, track.FilePath, s.cfg.Transcription.FFmpegPath); pErr == nil && probed > 0 {
					dur = probed
				}
			}
			maxSegEnd := 0.0
			segsByChap := make(map[int][]epub.SMILWordSegment)
			for _, aw := range aligned {
				if !aw.Matched {
					continue
				}
				if aw.End > maxSegEnd {
					maxSegEnd = aw.End
				}
				segsByChap[aw.ChapterIndex] = append(segsByChap[aw.ChapterIndex], epub.SMILWordSegment{
					FragmentID: aw.FragmentID,
					AudioPath:  track.LogicalPath,
					ClipBegin:  aw.Begin,
					ClipEnd:    aw.End,
				})
				segmentCount++
			}
			if dur < maxSegEnd {
				dur = maxSegEnd
			}
			totalDuration += dur

			for _, ci := range chapIndices {
				ch := chapters[ci]
				segs := segsByChap[ch.doc.ChapterIndex]
				var updHTML []byte
				if len(segs) > 0 && ch.changed {
					updHTML = ch.updatedXHTML
				}
				var ovDur float64
				if len(chapIndices) == 1 && dur > 0 {
					ovDur = dur
				}
				chapterUpdates = append(chapterUpdates, epub.ChapterMediaOverlayUpdate{
					ChapterIndex:           ch.doc.ChapterIndex,
					ManifestItemID:         ch.doc.ManifestItemID,
					ChapterFullPath:        ch.doc.FullPath,
					UpdatedXHTML:           updHTML,
					OverlayDurationSeconds: ovDur,
					Segments:               segs,
				})
			}
		}

		// Ensure unmapped front/back-matter chapters also clear any stale overlays
		mappedChapNums := make(map[int]bool, len(chapterUpdates))
		for _, cu := range chapterUpdates {
			mappedChapNums[cu.ChapterIndex] = true
		}
		for _, ch := range chapters {
			if mappedChapNums[ch.doc.ChapterIndex] {
				continue
			}
			chapterUpdates = append(chapterUpdates, epub.ChapterMediaOverlayUpdate{
				ChapterIndex:    ch.doc.ChapterIndex,
				ManifestItemID:  ch.doc.ManifestItemID,
				ChapterFullPath: ch.doc.FullPath,
				Segments:        nil,
			})
		}
	} else {
		// Global combined timeline alignment (single-track books or multi-track books without reliable SMIL chapter mapping)
		trackStarts := make([]float64, len(tracks))
		trackEnds := make([]float64, len(tracks))
		trackDurations := make([]float64, len(tracks))
		var allSpoken []TimedWord
		var cursor float64

		for i, track := range tracks {
			trackStarts[i] = cursor
			dur := track.DurationSeconds
			if dur <= 0 {
				if probed, pErr := ProbeAudioDuration(ctx, track.FilePath, s.cfg.Transcription.FFmpegPath); pErr == nil && probed > 0 {
					dur = probed
				}
			}

			tBase := 0.08 + 0.67*(float64(i)/float64(len(tracks)))
			tSpan := 0.67 / float64(len(tracks))
			spoken, tErr := transcriber.Transcribe(ctx, TranscribeRequest{
				AudioPath:  track.FilePath,
				Language:   lang,
				OnProgress: scaleProgress(opts.OnProgress, tBase, tSpan),
			})
			if tErr != nil {
				return nil, fmt.Errorf("transcribing track %d (%s): %w", i+1, track.LogicalPath, tErr)
			}

			maxSpokenEnd := 0.0
			for _, sw := range spoken {
				if sw.End > maxSpokenEnd {
					maxSpokenEnd = sw.End
				}
				allSpoken = append(allSpoken, TimedWord{
					Text:  sw.Text,
					Begin: cursor + sw.Begin,
					End:   cursor + sw.End,
				})
			}
			if dur <= 0 {
				dur = maxSpokenEnd
			}
			if len(tracks) > 1 && i < len(tracks)-1 && dur <= 0 {
				return nil, fmt.Errorf("unable to determine duration for non-final audio track %d (%s)", i+1, track.LogicalPath)
			}
			trackDurations[i] = dur
			cursor += dur
			trackEnds[i] = cursor
		}
		totalDuration = cursor

		reportProgress(opts.OnProgress, 0.78, "Aligning spoken words with EPUB text")

		docWords := make([]AlignDocWord, 0, totalWords)
		for _, ch := range chapters {
			for _, w := range ch.words {
				docWords = append(docWords, AlignDocWord{
					ChapterIndex: ch.doc.ChapterIndex,
					FragmentID:   w.FragmentID,
					Text:         w.Text,
				})
			}
		}

		aligned, matched, aErr := AlignWords(docWords, allSpoken)
		if aErr != nil {
			return nil, fmt.Errorf("aligning transcription to book text: %w", aErr)
		}
		matchedWords = matched

		segsByChap := make(map[int][]epub.SMILWordSegment)
		isExternalAudio := len(opts.ExternalAudio) > 0
		canonicalExternalPath := tracks[0].LogicalPath
		for _, aw := range aligned {
			if !aw.Matched {
				continue
			}
			var audioPath string
			var clipBegin, clipEnd float64
			if isExternalAudio {
				// External audiobooks stream on one continuous global timeline; use canonical
				// tracks[0].LogicalPath with global timestamps so SMIL parser preserves exact offsets.
				audioPath = canonicalExternalPath
				clipBegin = aw.Begin
				clipEnd = aw.End
				if clipEnd > totalDuration {
					totalDuration = clipEnd
				}
			} else {
				trackIdx := findTrackIndexForTime(0.5*(aw.Begin+aw.End), trackEnds)
				tStart := trackStarts[trackIdx]
				tDur := trackDurations[trackIdx]

				audioPath = tracks[trackIdx].LogicalPath
				clipBegin = aw.Begin - tStart
				clipEnd = aw.End - tStart
				if clipBegin < 0 {
					clipBegin = 0
				}
				if tDur > 0 && clipEnd > tDur && trackIdx < len(tracks)-1 {
					clipEnd = tDur
				}
				if clipEnd < clipBegin {
					clipEnd = clipBegin + 0.01
				}
				if trackIdx == len(tracks)-1 && tStart+clipEnd > totalDuration {
					totalDuration = tStart + clipEnd
				}
			}

			segsByChap[aw.ChapterIndex] = append(segsByChap[aw.ChapterIndex], epub.SMILWordSegment{
				FragmentID: aw.FragmentID,
				AudioPath:  audioPath,
				ClipBegin:  clipBegin,
				ClipEnd:    clipEnd,
			})
			segmentCount++
		}

		for _, ch := range chapters {
			segs := segsByChap[ch.doc.ChapterIndex]
			var updHTML []byte
			if len(segs) > 0 && ch.changed {
				updHTML = ch.updatedXHTML
			}
			chapterUpdates = append(chapterUpdates, epub.ChapterMediaOverlayUpdate{
				ChapterIndex:    ch.doc.ChapterIndex,
				ManifestItemID:  ch.doc.ManifestItemID,
				ChapterFullPath: ch.doc.FullPath,
				UpdatedXHTML:    updHTML,
				Segments:        segs,
			})
		}
	}

	var backupPath string
	if !opts.DryRun {
		reportProgress(opts.OnProgress, 0.88, "Saving original EPUB safety backup")
		backupPath, err = s.ensureOriginalBackup(opts.BookID, opts.EPUBPath)
		if err != nil {
			return nil, fmt.Errorf("creating read-along backup: %w", err)
		}

		reportProgress(opts.OnProgress, 0.92, "Writing updated EPUB word highlights and SMIL overlays")
		var activeCls, playbackCls string
		if bookMeta != nil {
			activeCls = bookMeta.MediaActiveClass
			playbackCls = bookMeta.MediaPlaybackActiveClass
		}
		if err := epub.UpdateMediaOverlays(opts.EPUBPath, epub.MediaOverlayUpdateOptions{
			Chapters:             chapterUpdates,
			TotalDurationSeconds: totalDuration,
			ActiveClass:          activeCls,
			PlaybackActiveClass:  playbackCls,
		}); err != nil {
			return nil, fmt.Errorf("updating epub media overlays: %w", err)
		}
	}

	reportProgress(opts.OnProgress, 1.0, "Read-along word highlights updated")

	if s.logger != nil {
		s.logger.Info("read-along word highlights regenerated",
			"book_id", opts.BookID,
			"provider", providerName,
			"tracks", len(tracks),
			"matched_words", matchedWords,
			"total_words", totalWords,
			"segments", segmentCount,
			"dry_run", opts.DryRun,
		)
	}

	return &RegenerateResult{
		BookID:          opts.BookID,
		Provider:        providerName,
		BackupPath:      backupPath,
		TrackCount:      len(tracks),
		ChapterCount:    len(chapters),
		TotalWords:      totalWords,
		MatchedWords:    matchedWords,
		SegmentCount:    segmentCount,
		DurationSeconds: totalDuration,
	}, nil
}

func (s *Service) ensureOriginalBackup(bookID, epubPath string) (string, error) {
	if s.dataDir == "" || strings.TrimSpace(bookID) == "" {
		return "", nil
	}
	safeID := sanitizeBackupComponent(bookID)
	backupDir := filepath.Join(s.dataDir, "backups", "readalong")
	backupPath := filepath.Join(backupDir, safeID+".orig.epub")

	if info, err := os.Stat(backupPath); err == nil && !info.IsDir() && info.Size() > 0 {
		return backupPath, nil
	}

	if err := os.MkdirAll(backupDir, 0755); err != nil {
		return "", fmt.Errorf("creating backup directory %q: %w", backupDir, err)
	}

	src, err := os.Open(epubPath)
	if err != nil {
		return "", fmt.Errorf("opening source epub for backup: %w", err)
	}
	defer src.Close()

	tmpFile, err := os.CreateTemp(backupDir, safeID+".orig.*.tmp")
	if err != nil {
		return "", fmt.Errorf("creating temporary backup file: %w", err)
	}
	tmpPath := tmpFile.Name()
	cleanupTmp := true
	defer func() {
		if cleanupTmp {
			_ = os.Remove(tmpPath)
		}
	}()

	if _, err := io.Copy(tmpFile, src); err != nil {
		tmpFile.Close()
		return "", fmt.Errorf("copying original epub to backup: %w", err)
	}
	if err := tmpFile.Sync(); err != nil {
		tmpFile.Close()
		return "", fmt.Errorf("flushing backup file: %w", err)
	}
	if err := tmpFile.Close(); err != nil {
		return "", fmt.Errorf("closing backup file: %w", err)
	}
	if err := os.Rename(tmpPath, backupPath); err != nil {
		return "", fmt.Errorf("finalizing backup file: %w", err)
	}
	cleanupTmp = false
	return backupPath, nil
}

func sanitizeBackupComponent(s string) string {
	var b strings.Builder
	for _, r := range strings.TrimSpace(s) {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '-' || r == '_' {
			b.WriteRune(r)
		} else {
			b.WriteByte('_')
		}
	}
	res := b.String()
	if res == "" || res == "." || res == ".." {
		return "book"
	}
	return res
}

func orderEmbeddedAudioPaths(embedded []string, existing *epub.MediaOverlaysManifest) []string {
	if existing == nil || len(existing.AudioTracks) == 0 || len(embedded) <= 1 {
		return embedded
	}
	byLower := make(map[string]string, len(embedded))
	byBase := make(map[string][]string, len(embedded))
	for _, p := range embedded {
		clean := strings.TrimPrefix(path.Clean(p), "/")
		byLower[strings.ToLower(clean)] = p
		base := strings.ToLower(path.Base(clean))
		byBase[base] = append(byBase[base], p)
	}

	used := make(map[string]bool, len(embedded))
	ordered := make([]string, 0, len(embedded))
	for _, t := range existing.AudioTracks {
		src := strings.TrimPrefix(path.Clean(strings.TrimSpace(t.AudioSrc)), "/")
		if src == "" || src == "." {
			continue
		}
		matched := ""
		if p, ok := byLower[strings.ToLower(src)]; ok {
			matched = p
		} else if cands := byBase[strings.ToLower(path.Base(src))]; len(cands) == 1 {
			matched = cands[0]
		}
		if matched != "" && !used[matched] {
			used[matched] = true
			ordered = append(ordered, matched)
		}
	}
	for _, p := range embedded {
		if !used[p] {
			ordered = append(ordered, p)
		}
	}
	return ordered
}

func extractEmbeddedAudioTracks(epubPath string, archivePaths []string) ([]AudioTrackInput, func(), error) {
	zr, err := zip.OpenReader(epubPath)
	if err != nil {
		return nil, nil, fmt.Errorf("opening epub archive for audio extraction: %w", err)
	}
	defer zr.Close()

	entries := make(map[string]*zip.File, len(zr.File))
	for _, f := range zr.File {
		clean := strings.TrimPrefix(path.Clean(strings.ReplaceAll(f.Name, "\\", "/")), "/")
		entries[strings.ToLower(clean)] = f
	}

	tmpDir, err := os.MkdirTemp("", "shelfd-readalong-audio-*")
	if err != nil {
		return nil, nil, fmt.Errorf("creating temp dir for extracted audio: %w", err)
	}
	cleanup := func() { _ = os.RemoveAll(tmpDir) }

	tracks := make([]AudioTrackInput, 0, len(archivePaths))
	for i, ap := range archivePaths {
		clean := strings.TrimPrefix(path.Clean(strings.ReplaceAll(ap, "\\", "/")), "/")
		zf, ok := entries[strings.ToLower(clean)]
		if !ok {
			cleanup()
			return nil, nil, fmt.Errorf("embedded audio archive entry not found: %s", ap)
		}
		ext := path.Ext(clean)
		dstPath := filepath.Join(tmpDir, fmt.Sprintf("track_%03d%s", i+1, ext))

		rc, err := zf.Open()
		if err != nil {
			cleanup()
			return nil, nil, fmt.Errorf("opening embedded audio %s: %w", ap, err)
		}
		out, err := os.Create(dstPath)
		if err != nil {
			rc.Close()
			cleanup()
			return nil, nil, fmt.Errorf("creating temp audio file: %w", err)
		}
		_, copyErr := io.Copy(out, rc)
		rc.Close()
		closeErr := out.Close()
		if copyErr != nil || closeErr != nil {
			cleanup()
			return nil, nil, fmt.Errorf("writing temp audio file %s: %v", ap, copyErr)
		}

		tracks = append(tracks, AudioTrackInput{
			FilePath:    dstPath,
			LogicalPath: clean,
		})
	}

	return tracks, cleanup, nil
}

func findTrackIndexForTime(ts float64, trackEnds []float64) int {
	for i, end := range trackEnds {
		if ts <= end || i == len(trackEnds)-1 {
			return i
		}
	}
	return 0
}

func normalizeEPUBLanguageForWhisper(raw string) string {
	l := strings.ToLower(strings.TrimSpace(raw))
	if l == "" {
		return ""
	}
	// Strip BCP-47 region tags ("en-US" -> "en")
	if idx := strings.IndexAny(l, "-_"); idx > 0 {
		l = l[:idx]
	}
	switch l {
	case "eng":
		return "en"
	case "spa":
		return "es"
	case "fra", "fre":
		return "fr"
	case "deu", "ger":
		return "de"
	case "ita":
		return "it"
	case "por":
		return "pt"
	case "jpn":
		return "ja"
	case "kor":
		return "ko"
	case "zho", "chi":
		return "zh"
	}
	if len(l) >= 2 && len(l) <= 3 {
		return l
	}
	return ""
}

func matchChaptersToTracksFromSMIL(tracks []AudioTrackInput, chapters []tokenizedChapter, existing *epub.MediaOverlaysManifest) ([][]int, bool) {
	if len(tracks) <= 1 || existing == nil || !existing.HasMediaOverlays || len(existing.Segments) == 0 {
		return nil, false
	}

	var wordChapCount int
	chapIdxByNumber := make(map[int]int, len(chapters))
	for sliceIdx, ch := range chapters {
		chapIdxByNumber[ch.doc.ChapterIndex] = sliceIdx
		if len(ch.words) > 0 {
			wordChapCount++
		}
	}
	if wordChapCount < 2 {
		return nil, false
	}

	trackByLower := make(map[string]int, len(tracks))
	baseMatches := make(map[string][]int, len(tracks))
	for i, tr := range tracks {
		clean := strings.TrimPrefix(path.Clean(strings.ReplaceAll(tr.LogicalPath, "\\", "/")), "/")
		trackByLower[strings.ToLower(clean)] = i
		base := strings.ToLower(path.Base(clean))
		baseMatches[base] = append(baseMatches[base], i)
	}

	chapTrackVotes := make(map[int]map[int]int)
	for _, seg := range existing.Segments {
		src := strings.TrimPrefix(path.Clean(strings.ReplaceAll(strings.TrimSpace(seg.AudioSrc), "\\", "/")), "/")
		if src == "" || src == "." {
			continue
		}
		tIdx, ok := trackByLower[strings.ToLower(src)]
		if !ok {
			cands := baseMatches[strings.ToLower(path.Base(src))]
			if len(cands) != 1 {
				continue
			}
			tIdx = cands[0]
		}
		sliceIdx, exists := chapIdxByNumber[seg.ChapterIndex]
		if !exists {
			continue
		}
		if chapTrackVotes[sliceIdx] == nil {
			chapTrackVotes[sliceIdx] = make(map[int]int)
		}
		chapTrackVotes[sliceIdx][tIdx]++
	}

	mappedWordChaps := 0
	perTrack := make([][]int, len(tracks))
	prevTrackIdx := -1
	for sliceIdx, ch := range chapters {
		votes := chapTrackVotes[sliceIdx]
		if len(votes) == 0 {
			continue
		}
		if len(votes) > 1 {
			// Chapter spans multiple audio tracks -> use combined timeline alignment instead
			return nil, false
		}
		var trackIdx int
		for k := range votes {
			trackIdx = k
		}
		if trackIdx < prevTrackIdx {
			// Non-monotonic track mapping across spine chapters -> fall back to global alignment
			return nil, false
		}
		prevTrackIdx = trackIdx
		perTrack[trackIdx] = append(perTrack[trackIdx], sliceIdx)
		if len(ch.words) > 0 {
			mappedWordChaps++
		}
	}

	tracksWithChapters := 0
	for _, list := range perTrack {
		if len(list) > 0 {
			tracksWithChapters++
		}
	}
	if tracksWithChapters < 2 || mappedWordChaps*5 < wordChapCount*4 {
		// Require >=80% coverage across word-containing chapters and >=2 tracks mapped cleanly
		return nil, false
	}
	return perTrack, true
}
