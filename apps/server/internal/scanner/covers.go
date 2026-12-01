package scanner

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// ResolveExistingLibraryCover checks for a pre-existing sibling cover file
// (cover.jpg, cover.jpeg, cover.png, cover.webp) in /library/<bookDirRel> and
// returns its library-relative path if present and non-empty.
func ResolveExistingLibraryCover(libraryDir, bookDirRel string) *string {
	if strings.TrimSpace(libraryDir) == "" {
		return nil
	}
	bookDirFull := filepath.Join(libraryDir, bookDirRel)
	for _, candidate := range coverCandidates {
		candidatePath := filepath.Join(bookDirFull, candidate)
		if fi, err := os.Stat(candidatePath); err == nil && !fi.IsDir() && fi.Size() > 0 {
			rel := filepath.Join(bookDirRel, candidate)
			return &rel
		}
	}
	return nil
}

// DetectCoverExtension infers a cover image extension from magic bytes or a fallback.
func DetectCoverExtension(data []byte, fallbackExt string) string {
	if bytes.HasPrefix(data, []byte("\x89PNG\r\n\x1a\n")) {
		return ".png"
	}
	if len(data) >= 12 && string(data[0:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		return ".webp"
	}
	if len(data) >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF {
		return ".jpg"
	}
	ext := strings.ToLower(strings.TrimSpace(fallbackExt))
	if ext != "" {
		if !strings.HasPrefix(ext, ".") {
			ext = "." + ext
		}
		return ext
	}
	return ".jpg"
}

// PersistBookCover writes cover bytes using Shelfd's format-aware storage policy:
//   - For PDF-backed books (standalone PDF or PDF + Audio without EPUB), covers are
//     written exclusively to /data/covers/<bookID><ext> ("covers/<bookID><ext>")
//     so /library is never mutated with generated sidecar files.
//   - For non-PDF books (EPUB, pure audiobooks), covers are written alongside the
//     book in /library/<bookDirRel>/cover<ext>, falling back to /data/covers/<bookID><ext>
//     when /library is read-only.
func PersistBookCover(libraryDir, dataDir, bookID, bookDirRel string, isPDFBacked bool, coverData []byte, ext string) (*string, error) {
	if len(coverData) == 0 {
		return nil, nil
	}
	resolvedExt := DetectCoverExtension(coverData, ext)

	if !isPDFBacked && strings.TrimSpace(libraryDir) != "" && strings.TrimSpace(bookDirRel) != "" {
		bookDirFull := filepath.Join(libraryDir, bookDirRel)
		targetFilename := "cover" + resolvedExt
		targetPath := filepath.Join(bookDirFull, targetFilename)
		tmpPath := filepath.Join(bookDirFull, "."+targetFilename+".tmp")
		if err := os.WriteFile(tmpPath, coverData, 0o644); err == nil {
			if err := os.Rename(tmpPath, targetPath); err == nil {
				rel := filepath.Join(bookDirRel, targetFilename)
				return &rel, nil
			}
			_ = os.Remove(tmpPath)
		}
	}

	if strings.TrimSpace(dataDir) == "" {
		return nil, fmt.Errorf("dataDir is empty; cannot persist cover")
	}
	coversDir := filepath.Join(dataDir, "covers")
	if err := os.MkdirAll(coversDir, 0o755); err != nil {
		return nil, fmt.Errorf("creating covers directory: %w", err)
	}
	filename := bookID + resolvedExt
	diskPath := filepath.Join(coversDir, filename)
	tmpPath := diskPath + ".tmp"
	if err := os.WriteFile(tmpPath, coverData, 0o644); err != nil {
		return nil, fmt.Errorf("writing temp cover: %w", err)
	}
	if err := os.Rename(tmpPath, diskPath); err != nil {
		_ = os.Remove(tmpPath)
		return nil, fmt.Errorf("renaming cover into place: %w", err)
	}
	rel := filepath.Join("covers", filename)
	return &rel, nil
}
