package scanner

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unicode"

	"github.com/google/uuid"
	"github.com/shelfd/shelfd/internal/audio"
	"github.com/shelfd/shelfd/internal/epub"
	"github.com/shelfd/shelfd/internal/pdf"
	"github.com/shelfd/shelfd/internal/repository"
	"github.com/shelfd/shelfd/internal/taxonomy"
)

func naturalLess(s1, s2 string) bool {
	i, j := 0, 0
	r1, r2 := []rune(s1), []rune(s2)
	for i < len(r1) && j < len(r2) {
		if unicode.IsDigit(r1[i]) && unicode.IsDigit(r2[j]) {
			start1 := i
			for i < len(r1) && unicode.IsDigit(r1[i]) {
				i++
			}
			start2 := j
			for j < len(r2) && unicode.IsDigit(r2[j]) {
				j++
			}
			n1, _ := strconv.ParseUint(string(r1[start1:i]), 10, 64)
			n2, _ := strconv.ParseUint(string(r2[start2:j]), 10, 64)
			if n1 != n2 {
				return n1 < n2
			}
		} else {
			c1 := unicode.ToLower(r1[i])
			c2 := unicode.ToLower(r2[j])
			if c1 != c2 {
				return c1 < c2
			}
			i++
			j++
		}
	}
	return len(r1) < len(r2)
}

// TaxonomyNormalizer defines the interface for normalizing book taxonomy.
type TaxonomyNormalizer interface {
	NormalizeBookTaxonomy(ctx context.Context, bookID string, force bool) (*taxonomy.TaxonomyResult, error)
}

// PDFParser abstracts isolated PDF metadata and full-text extraction (backed by *pdf.Runner in production).
type PDFParser interface {
	ParseMetadataOnly(ctx context.Context, pdfPath, coverOutPath string) (*pdf.ParseResult, error)
	ParseFull(ctx context.Context, pdfPath, coverOutPath string) (*pdf.ParseResult, error)
}

// Ingester coordinates parsing EPUBs, audiobooks, and PDFs and storing their metadata in the repository.
type Ingester struct {
	repo               repository.StorageEngine
	libraryDir         string
	dataDir            string
	taxonomyNormalizer TaxonomyNormalizer
	pdfParser          PDFParser
}

// NewIngester creates a new Ingester instance.
func NewIngester(repo repository.StorageEngine, libraryDir, dataDir string) *Ingester {
	return &Ingester{
		repo:       repo,
		libraryDir: libraryDir,
		dataDir:    dataDir,
	}
}

// SetTaxonomyNormalizer configures a taxonomy normalizer for automatic topic/genre partitioning.
func (in *Ingester) SetTaxonomyNormalizer(normalizer TaxonomyNormalizer) {
	in.taxonomyNormalizer = normalizer
}

// SetPDFParser configures the isolated PDF parser runner.
func (in *Ingester) SetPDFParser(parser PDFParser) {
	in.pdfParser = parser
}

// PDFParser returns the configured PDFParser, lazily initializing a default pdf.Runner if unset.
func (in *Ingester) PDFParser() PDFParser {
	if in.pdfParser == nil {
		in.pdfParser = pdf.NewRunner(in.dataDir)
	}
	return in.pdfParser
}

// LibraryDir returns the root library directory path.
func (in *Ingester) LibraryDir() string {
	return in.libraryDir
}

// DataDir returns the root data directory path.
func (in *Ingester) DataDir() string {
	return in.dataDir
}

// SyncStatus represents the synchronization outcome for an EPUB file.
type SyncStatus int

const (
	SyncStatusUnchanged SyncStatus = iota
	SyncStatusNew
	SyncStatusModified
)

// primaryFormatOfBook returns the effective primary format ("epub", "audiobook", "pdf") of an existing Book.
func primaryFormatOfBook(b *repository.Book) string {
	if b == nil {
		return "other"
	}
	if b.BookType == "audiobook" {
		return "audiobook"
	}
	if b.Layout == "pdf" {
		return "pdf"
	}
	return "epub"
}

// SyncFile synchronizes an EPUB, Audiobook, or PDF file with the catalog: importing if new,
// updating if modified, promoting/reconciling multi-format directories, or skipping if unchanged.
func (in *Ingester) SyncFile(ctx context.Context, fullPath, relativePath string) (*repository.Book, SyncStatus, error) {
	fi, err := os.Stat(fullPath)
	if err != nil {
		return nil, SyncStatusUnchanged, fmt.Errorf("stating book file: %w", err)
	}
	sizeBytes := fi.Size()
	modTime := fi.ModTime().UTC().Truncate(time.Second)

	fileType, isPrimary := DetectFileType(fullPath)
	if !isPrimary {
		return nil, SyncStatusUnchanged, nil
	}

	existingBook, err := in.repo.GetBookByFilePath(ctx, relativePath)
	if err != nil && !errors.Is(err, repository.ErrNotFound) {
		return nil, SyncStatusUnchanged, fmt.Errorf("checking existing book: %w", err)
	}

	if existingBook != nil {
		isModified := false
		if existingBook.FileSizeBytes == nil || *existingBook.FileSizeBytes != sizeBytes {
			isModified = true
		} else if existingBook.FileModifiedAt != nil {
			if existingBook.FileModifiedAt.Unix() != fi.ModTime().Unix() {
				isModified = true
			}
		} else {
			existingBook.FileModifiedAt = &modTime
			_ = in.repo.UpdateBook(ctx, existingBook)
		}

		if !isModified {
			_ = in.syncBookFiles(ctx, existingBook.ID, fullPath, nil)
			return existingBook, SyncStatusUnchanged, nil
		}

		var updatedBook *repository.Book
		var preParsed map[string]*pdf.ParseResult
		switch fileType {
		case "audiobook":
			updatedBook, err = in.updateModifiedAudiobook(ctx, existingBook, fullPath, relativePath, fi)
		case "pdf":
			var parsed *pdf.ParseResult
			updatedBook, parsed, err = in.updateModifiedPDF(ctx, existingBook, fullPath, relativePath, fi)
			if parsed != nil {
				preParsed = map[string]*pdf.ParseResult{relativePath: parsed}
			}
		default:
			updatedBook, err = in.updateModifiedBook(ctx, existingBook, fullPath, relativePath, fi)
		}
		if err != nil {
			return nil, SyncStatusUnchanged, fmt.Errorf("updating modified book: %w", err)
		}
		_ = in.syncBookFiles(ctx, updatedBook.ID, fullPath, preParsed)
		if in.taxonomyNormalizer != nil {
			_, _ = in.taxonomyNormalizer.NormalizeBookTaxonomy(ctx, updatedBook.ID, false)
		}
		return updatedBook, SyncStatusModified, nil
	}

	existingFile, err := in.repo.GetBookFileByFilePath(ctx, relativePath)
	if err != nil && !errors.Is(err, repository.ErrNotFound) {
		return nil, SyncStatusUnchanged, fmt.Errorf("checking existing book file: %w", err)
	}
	if existingFile != nil {
		parentBook, err := in.repo.GetBookByID(ctx, existingFile.BookID)
		if err == nil && parentBook != nil {
			parentFullPath := filepath.Join(in.libraryDir, parentBook.FilePath)
			_ = in.syncBookFiles(ctx, parentBook.ID, parentFullPath, nil)
			return parentBook, SyncStatusUnchanged, nil
		}
	}

	// Check if another file in the same directory already created a Book record
	bookDirRel := filepath.Dir(relativePath)
	dirBook, err := in.repo.GetBookByDirectory(ctx, bookDirRel)
	if err == nil && dirBook != nil {
		existingPrio := FormatPriority(primaryFormatOfBook(dirBook))
		newPrio := FormatPriority(fileType)
		if newPrio > existingPrio {
			switch fileType {
			case "epub":
				// Promoting audiobook or standalone PDF -> EPUB: clear stale PDF chapters & recap cache.
				_ = in.repo.DeleteChaptersByFormat(ctx, dirBook.ID, "pdf")
				_ = in.repo.DeleteRecapCacheByBook(ctx, dirBook.ID)
				dirBook.FilePath = relativePath
				dirBook.FileSizeBytes = &sizeBytes
				dirBook.FileModifiedAt = &modTime
				dirBook.BookType = "ebook"
				updatedBook, err := in.updateModifiedBook(ctx, dirBook, fullPath, relativePath, fi)
				if err == nil {
					_ = in.syncBookFiles(ctx, updatedBook.ID, fullPath, nil)
					if in.taxonomyNormalizer != nil {
						_, _ = in.taxonomyNormalizer.NormalizeBookTaxonomy(ctx, updatedBook.ID, false)
					}
					return updatedBook, SyncStatusModified, nil
				}
			case "audiobook":
				// Promoting standalone PDF -> Audiobook (keeping PDF as companion file + preserving existing cover).
				prevCover := dirBook.CoverPath
				dirBook.FilePath = relativePath
				dirBook.FileSizeBytes = &sizeBytes
				dirBook.FileModifiedAt = &modTime
				dirBook.BookType = "audiobook"
				dirBook.Layout = "reflowable"
				updatedBook, err := in.updateModifiedAudiobook(ctx, dirBook, fullPath, relativePath, fi)
				if err == nil {
					if prevCover != nil && *prevCover != "" && (updatedBook.CoverPath == nil || *updatedBook.CoverPath == "") {
						updatedBook.CoverPath = prevCover
						_ = in.repo.UpdateBook(ctx, updatedBook)
					}
					_ = in.syncBookFiles(ctx, updatedBook.ID, fullPath, nil)
					if in.taxonomyNormalizer != nil {
						_, _ = in.taxonomyNormalizer.NormalizeBookTaxonomy(ctx, updatedBook.ID, false)
					}
					return updatedBook, SyncStatusModified, nil
				}
			}
		}
		dirBookFullPath := filepath.Join(in.libraryDir, dirBook.FilePath)
		_ = in.syncBookFiles(ctx, dirBook.ID, dirBookFullPath, nil)
		return dirBook, SyncStatusUnchanged, nil
	}

	var book *repository.Book
	var preParsed map[string]*pdf.ParseResult
	switch fileType {
	case "audiobook":
		book, err = in.importNewAudiobook(ctx, fullPath, relativePath, fi)
	case "pdf":
		var parsed *pdf.ParseResult
		book, parsed, err = in.importNewPDF(ctx, fullPath, relativePath, fi)
		if parsed != nil {
			preParsed = map[string]*pdf.ParseResult{relativePath: parsed}
		}
	default:
		book, err = in.importNewBook(ctx, fullPath, relativePath, fi)
	}
	if err != nil {
		return nil, SyncStatusUnchanged, err
	}
	_ = in.syncBookFiles(ctx, book.ID, fullPath, preParsed)
	if in.taxonomyNormalizer != nil {
		_, _ = in.taxonomyNormalizer.NormalizeBookTaxonomy(ctx, book.ID, false)
	}
	return book, SyncStatusNew, nil
}

// IngestFile parses an EPUB file and registers its metadata, chapters, and cover in storage.
// If the book already exists and is unmodified on disk, it returns the existing book
// without re-chunking or invalidating vector embeddings.
func (in *Ingester) IngestFile(ctx context.Context, fullPath, relativePath string) (*repository.Book, error) {
	book, _, err := in.SyncFile(ctx, fullPath, relativePath)
	return book, err
}

func (in *Ingester) importNewBook(ctx context.Context, fullPath, relativePath string, fi os.FileInfo) (*repository.Book, error) {
	reader, err := epub.Open(fullPath)
	if err != nil {
		return nil, fmt.Errorf("opening epub: %w", err)
	}
	defer reader.Close()

	parsed, err := reader.ParseBook()
	if err != nil {
		return nil, fmt.Errorf("parsing book metadata: %w", err)
	}

	sizeBytes := fi.Size()
	modTime := fi.ModTime().UTC().Truncate(time.Second)
	bookID := uuid.NewString()

	bookDirFull := filepath.Dir(fullPath)
	bookDirRel := filepath.Dir(relativePath)
	coverRelPath := in.resolveCover(reader, bookDirFull, bookDirRel, bookID)

	book := &repository.Book{
		ID:                       bookID,
		Title:                    parsed.Title,
		FilePath:                 relativePath,
		CoverPath:                coverRelPath,
		FileSizeBytes:            &sizeBytes,
		FileModifiedAt:           &modTime,
		Layout:                   parsed.Layout,
		RenditionSpread:          parsed.RenditionSpread,
		RenditionOrientation:     parsed.RenditionOrientation,
		PageProgressionDirection: parsed.PageProgressionDirection,
		BookType:                 "ebook",
		DurationSeconds:          parsed.MediaDurationSeconds,
	}
	if parsed.Description != "" {
		book.Description = &parsed.Description
	}
	if parsed.Publisher != "" {
		book.Publisher = &parsed.Publisher
	}
	if parsed.Language != "" {
		book.Language = &parsed.Language
	}
	if parsed.Identifier != "" {
		book.Identifier = &parsed.Identifier
	}
	if parsed.PublishedDate != "" {
		book.PublishedDate = &parsed.PublishedDate
	}

	if err := in.repo.CreateBook(ctx, book); err != nil {
		return nil, fmt.Errorf("saving book to database: %w", err)
	}

	// Link Authors
	for _, a := range resolveAuthors(parsed.Authors, relativePath) {
		author, err := in.repo.UpsertAuthor(ctx, a.Name)
		if err != nil {
			continue
		}
		_ = in.repo.LinkBookAuthor(ctx, book.ID, author.ID, a.Role)
	}
	if parsed.MediaNarrator != "" {
		if narrator, err := in.repo.UpsertAuthor(ctx, parsed.MediaNarrator); err == nil {
			_ = in.repo.LinkBookAuthor(ctx, book.ID, narrator.ID, "Narrator")
		}
	}

	// Link Genres
	for _, g := range parsed.Genres {
		genre, err := in.repo.UpsertGenre(ctx, g)
		if err != nil {
			continue
		}
		_ = in.repo.LinkBookGenre(ctx, book.ID, genre.ID)
	}

	// Link Series
	if parsed.Series != nil && parsed.Series.Name != "" {
		seriesName := CleanSeriesName(parsed.Series.Name)
		series, err := in.repo.UpsertSeries(ctx, seriesName, nil)
		if err == nil {
			_ = in.repo.LinkBookSeries(ctx, book.ID, series.ID, parsed.Series.SequenceNumber)
		}
	}

	// Extract and register Chapters and Paragraphs
	if err := in.reparseChaptersFromReader(ctx, book.ID, reader); err != nil {
		return nil, fmt.Errorf("registering chapters and paragraphs: %w", err)
	}

	return book, nil
}

func (in *Ingester) updateModifiedBook(ctx context.Context, book *repository.Book, fullPath, relativePath string, fi os.FileInfo) (*repository.Book, error) {
	reader, err := epub.Open(fullPath)
	if err != nil {
		return nil, fmt.Errorf("opening epub: %w", err)
	}
	defer reader.Close()

	parsed, err := reader.ParseBook()
	if err != nil {
		return nil, fmt.Errorf("parsing book metadata: %w", err)
	}

	sizeBytes := fi.Size()
	modTime := fi.ModTime().UTC().Truncate(time.Second)

	book.Title = parsed.Title
	book.FileSizeBytes = &sizeBytes
	book.FileModifiedAt = &modTime
	book.Layout = parsed.Layout
	book.RenditionSpread = parsed.RenditionSpread
	book.RenditionOrientation = parsed.RenditionOrientation
	book.PageProgressionDirection = parsed.PageProgressionDirection
	if parsed.Description != "" {
		book.Description = &parsed.Description
	}
	if parsed.Publisher != "" {
		book.Publisher = &parsed.Publisher
	}
	if parsed.Language != "" {
		book.Language = &parsed.Language
	}
	if parsed.Identifier != "" {
		book.Identifier = &parsed.Identifier
	}
	if parsed.PublishedDate != "" {
		book.PublishedDate = &parsed.PublishedDate
	}

	bookDirFull := filepath.Dir(fullPath)
	bookDirRel := filepath.Dir(relativePath)
	coverRelPath := in.resolveCover(reader, bookDirFull, bookDirRel, book.ID)
	if coverRelPath != nil {
		book.CoverPath = coverRelPath
	}

	if err := in.repo.UpdateBook(ctx, book); err != nil {
		return nil, fmt.Errorf("updating book in database: %w", err)
	}

	// Link Authors
	for _, a := range resolveAuthors(parsed.Authors, relativePath) {
		author, err := in.repo.UpsertAuthor(ctx, a.Name)
		if err != nil {
			continue
		}
		_ = in.repo.LinkBookAuthor(ctx, book.ID, author.ID, a.Role)
	}

	// Link Genres
	for _, g := range parsed.Genres {
		genre, err := in.repo.UpsertGenre(ctx, g)
		if err != nil {
			continue
		}
		_ = in.repo.LinkBookGenre(ctx, book.ID, genre.ID)
	}

	// Link Series
	if parsed.Series != nil && parsed.Series.Name != "" {
		seriesName := CleanSeriesName(parsed.Series.Name)
		series, err := in.repo.UpsertSeries(ctx, seriesName, nil)
		if err == nil {
			_ = in.repo.LinkBookSeries(ctx, book.ID, series.ID, parsed.Series.SequenceNumber)
		}
	}

	if err := in.reparseChaptersFromReader(ctx, book.ID, reader); err != nil {
		return nil, fmt.Errorf("reparsing chapters: %w", err)
	}

	return book, nil
}

// HasReadalongAudio returns true if an ebook already has an attached read-along audio file in book_files.
func (in *Ingester) HasReadalongAudio(ctx context.Context, bookID string) bool {
	files, err := in.repo.GetBookFilesByBookID(ctx, bookID)
	if err != nil {
		return false
	}
	for _, bf := range files {
		if bf != nil && bf.FileType == "audiobook" {
			return true
		}
	}
	return false
}

// MoveFileAtomic moves src to dst using os.Rename, falling back to a streaming
// dst.tmp copy + rename on cross-device link (EXDEV) errors.
func MoveFileAtomic(src, dst string) error {
	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		return fmt.Errorf("creating destination directory: %w", err)
	}
	if err := os.Rename(src, dst); err == nil {
		return nil
	} else {
		var linkErr *os.LinkError
		if !errors.As(err, &linkErr) || !errors.Is(linkErr.Err, syscall.EXDEV) {
			return err
		}
	}

	inFile, err := os.Open(src)
	if err != nil {
		return fmt.Errorf("opening source file for copy: %w", err)
	}
	defer inFile.Close()

	tmpDst := dst + ".tmp"
	outFile, err := os.Create(tmpDst)
	if err != nil {
		return fmt.Errorf("creating temp destination file: %w", err)
	}
	if _, err := io.Copy(outFile, inFile); err != nil {
		outFile.Close()
		_ = os.Remove(tmpDst)
		return fmt.Errorf("copying file across filesystems: %w", err)
	}
	if err := outFile.Close(); err != nil {
		_ = os.Remove(tmpDst)
		return fmt.Errorf("closing temp destination file: %w", err)
	}
	if err := os.Rename(tmpDst, dst); err != nil {
		_ = os.Remove(tmpDst)
		return fmt.Errorf("renaming temp destination into place: %w", err)
	}
	_ = os.Remove(src)
	return nil
}

// AttachReadalongAudio attaches an uploaded audio stream (and optional cover) as the read-along rendition
// of an existing primary ebook on the shelf, replacing any previously linked read-along audio in place.
// When attaching audio to a standalone PDF (with no EPUB in book_files), the book is promoted to
// BookType="audiobook", Layout="reflowable" and covers are persisted in /data/covers without writing sidecars to /library.
// Returns the updated book and whether a previous read-along audio was already attached (isDuplicate).
func (in *Ingester) AttachReadalongAudio(
	ctx context.Context,
	book *repository.Book,
	originalFilename string,
	r io.Reader,
	authors []string,
	narrator *string,
	coverBytes []byte,
) (*repository.Book, bool, error) {
	if book == nil {
		return nil, false, fmt.Errorf("target book is nil")
	}

	wasDuplicate := in.HasReadalongAudio(ctx, book.ID)

	existingFiles, _ := in.repo.GetBookFilesByBookID(ctx, book.ID)
	hasEpub := false
	for _, ef := range existingFiles {
		if ef != nil && ef.FileType == "epub" {
			hasEpub = true
			break
		}
	}
	isStandalonePDF := book.Layout == "pdf" && !hasEpub

	bookDirRel := filepath.Dir(book.FilePath)
	bookDirFull := filepath.Join(in.libraryDir, bookDirRel)
	if err := os.MkdirAll(bookDirFull, 0755); err != nil {
		return nil, wasDuplicate, fmt.Errorf("creating book directory: %w", err)
	}

	ext := strings.ToLower(filepath.Ext(originalFilename))
	if ext == "" {
		ext = ".m4b"
	}

	baseName := strings.TrimSuffix(filepath.Base(book.FilePath), filepath.Ext(book.FilePath))
	if baseName == "" {
		baseName = SanitizePathSegment(book.Title)
	}
	audioFilename := baseName + ext
	audioFullPath := filepath.Join(bookDirFull, audioFilename)
	relAudioPath := filepath.Join(bookDirRel, audioFilename)
	tmpFilePath := audioFullPath + ".tmp"

	// Remove any older audio files in book_files that had a different filename so replacement doesn't duplicate
	for _, ef := range existingFiles {
		if ef != nil && ef.FileType == "audiobook" {
			oldFull := filepath.Join(in.libraryDir, ef.FilePath)
			if filepath.Clean(oldFull) != filepath.Clean(audioFullPath) {
				_ = os.Remove(oldFull)
			}
		}
	}

	f, err := os.Create(tmpFilePath)
	if err != nil {
		return nil, wasDuplicate, fmt.Errorf("creating temporary read-along file: %w", err)
	}
	if _, err := io.Copy(f, r); err != nil {
		f.Close()
		_ = os.Remove(tmpFilePath)
		return nil, wasDuplicate, fmt.Errorf("writing read-along audio: %w", err)
	}
	if err := f.Close(); err != nil {
		_ = os.Remove(tmpFilePath)
		return nil, wasDuplicate, fmt.Errorf("closing read-along audio: %w", err)
	}
	if err := os.Rename(tmpFilePath, audioFullPath); err != nil {
		_ = os.Remove(tmpFilePath)
		return nil, wasDuplicate, fmt.Errorf("renaming read-along audio: %w", err)
	}

	// Save provided cover or embedded audio cover if present (sidecar-clean for PDF-backed books).
	if len(coverBytes) > 0 {
		if cov, covErr := PersistBookCover(in.libraryDir, in.dataDir, book.ID, bookDirRel, isStandalonePDF, coverBytes, ""); covErr == nil && cov != nil {
			book.CoverPath = cov
		}
	} else if book.CoverPath == nil || *book.CoverPath == "" {
		if existingCov := ResolveExistingLibraryCover(in.libraryDir, bookDirRel); existingCov != nil {
			book.CoverPath = existingCov
		} else if meta, err := audio.ExtractMetadata(audioFullPath); err == nil && meta != nil && len(meta.CoverData) > 0 {
			covExt := ".jpg"
			if meta.CoverMimeType == "image/png" {
				covExt = ".png"
			}
			if cov, covErr := PersistBookCover(in.libraryDir, in.dataDir, book.ID, bookDirRel, isStandalonePDF, meta.CoverData, covExt); covErr == nil && cov != nil {
				book.CoverPath = cov
			}
		}
	}

	if isStandalonePDF {
		// Promote standalone PDF -> Audiobook (epub > audiobook > pdf)
		book.BookType = "audiobook"
		book.Layout = "reflowable"
		book.FilePath = relAudioPath
		if fi, statErr := os.Stat(audioFullPath); statErr == nil {
			size := fi.Size()
			mod := fi.ModTime().UTC().Truncate(time.Second)
			book.FileSizeBytes = &size
			book.FileModifiedAt = &mod
		}
	} else {
		// Ensure ebook stays primary when EPUB is present
		book.BookType = "ebook"
	}
	_ = in.repo.UpdateBook(ctx, book)

	// Update authors if non-Unknown @ART authors were provided
	var validAuthors []string
	for _, a := range authors {
		clean := strings.TrimSpace(a)
		if clean != "" && !strings.EqualFold(clean, "Unknown") {
			validAuthors = append(validAuthors, clean)
		}
	}
	if len(validAuthors) > 0 {
		_ = in.repo.ClearBookAuthors(ctx, book.ID)
		for _, aName := range validAuthors {
			if author, err := in.repo.UpsertAuthor(ctx, aName); err == nil {
				_ = in.repo.LinkBookAuthor(ctx, book.ID, author.ID, "Author")
			}
		}
	}
	if narrator != nil && strings.TrimSpace(*narrator) != "" {
		if narr, err := in.repo.UpsertAuthor(ctx, strings.TrimSpace(*narrator)); err == nil {
			_ = in.repo.LinkBookAuthor(ctx, book.ID, narr.ID, "Narrator")
		}
	}

	// Sync book_files and audio_chapters and update book.DurationSeconds
	primaryFullPath := filepath.Join(in.libraryDir, book.FilePath)
	_ = in.syncBookFiles(ctx, book.ID, primaryFullPath, nil)

	updated, err := in.repo.GetBookByID(ctx, book.ID)
	if err != nil || updated == nil {
		return book, wasDuplicate, nil
	}
	return updated, wasDuplicate, nil
}

// AttachCompanionPDF attaches a PDF file to an existing ebook or audiobook without
// overwriting its primary cover or writing sidecar files into /library.
func (in *Ingester) AttachCompanionPDF(
	ctx context.Context,
	book *repository.Book,
	originalFilename string,
	stagedPath string,
	r io.Reader,
) (*repository.Book, error) {
	if book == nil {
		return nil, fmt.Errorf("target book is nil")
	}

	bookDirRel := filepath.Dir(book.FilePath)
	bookDirFull := filepath.Join(in.libraryDir, bookDirRel)
	if err := os.MkdirAll(bookDirFull, 0o755); err != nil {
		return nil, fmt.Errorf("creating book directory: %w", err)
	}

	base := strings.TrimSuffix(filepath.Base(originalFilename), filepath.Ext(originalFilename))
	cleanBase := SanitizePathSegment(base)
	if cleanBase == "" || cleanBase == "Unknown" {
		cleanBase = SanitizePathSegment(book.Title)
	}
	pdfFilename := cleanBase + ".pdf"
	pdfFullPath := filepath.Join(bookDirFull, pdfFilename)

	if strings.TrimSpace(stagedPath) != "" {
		if err := MoveFileAtomic(stagedPath, pdfFullPath); err != nil {
			return nil, fmt.Errorf("moving companion pdf into library: %w", err)
		}
	} else if r != nil {
		tmpFilePath := pdfFullPath + ".tmp"
		f, err := os.Create(tmpFilePath)
		if err != nil {
			return nil, fmt.Errorf("creating temp companion pdf: %w", err)
		}
		if _, err := io.Copy(f, r); err != nil {
			f.Close()
			_ = os.Remove(tmpFilePath)
			return nil, fmt.Errorf("writing companion pdf: %w", err)
		}
		if err := f.Close(); err != nil {
			_ = os.Remove(tmpFilePath)
			return nil, fmt.Errorf("closing companion pdf: %w", err)
		}
		if err := os.Rename(tmpFilePath, pdfFullPath); err != nil {
			_ = os.Remove(tmpFilePath)
			return nil, fmt.Errorf("renaming companion pdf: %w", err)
		}
	} else {
		return nil, fmt.Errorf("no source provided for companion pdf")
	}

	primaryFullPath := filepath.Join(in.libraryDir, book.FilePath)
	if err := in.syncBookFiles(ctx, book.ID, primaryFullPath, nil); err != nil {
		return nil, err
	}
	updated, err := in.repo.GetBookByID(ctx, book.ID)
	if err != nil || updated == nil {
		return book, nil
	}
	return updated, nil
}

// SaveUploadFromPath moves a staged file into /library/<Author>/<Title>/<Title><ext>
// using os.Rename with an EXDEV streaming fallback, then ingests it.
func (in *Ingester) SaveUploadFromPath(ctx context.Context, authorName, title, originalFilename, stagedPath string) (*repository.Book, error) {
	fileType, _ := DetectFileType(originalFilename)
	if fileType == "audiobook" {
		if matched, err := repository.MatchBookForReadalong(ctx, in.repo, title, []string{authorName}); err == nil && matched != nil {
			f, openErr := os.Open(stagedPath)
			if openErr == nil {
				updated, _, attachErr := in.AttachReadalongAudio(ctx, matched, originalFilename, f, []string{authorName}, nil, nil)
				f.Close()
				if attachErr == nil {
					_ = os.Remove(stagedPath)
					return updated, nil
				}
			}
		}
	}

	sanitizedAuthor := SanitizeAuthorSegment(authorName)
	sanitizedTitle := SanitizePathSegment(title)

	targetDir := filepath.Join(in.libraryDir, sanitizedAuthor, sanitizedTitle)
	if err := os.MkdirAll(targetDir, 0o755); err != nil {
		return nil, fmt.Errorf("creating book directory: %w", err)
	}

	ext := strings.ToLower(filepath.Ext(originalFilename))
	if ext == "" {
		ext = ".epub"
	}

	finalFilename := sanitizedTitle + ext
	finalFilePath := filepath.Join(targetDir, finalFilename)

	if err := MoveFileAtomic(stagedPath, finalFilePath); err != nil {
		return nil, fmt.Errorf("moving upload to destination: %w", err)
	}

	relPath := filepath.Join(sanitizedAuthor, sanitizedTitle, finalFilename)
	return in.IngestFile(ctx, finalFilePath, relPath)
}

// SaveUpload securely saves an uploaded media stream directly into Audiobookshelf structure:
// /library/<Author>/<Title>/<Title><ext>
// It performs atomic staging (.tmp file) before final rename to ensure no partial reads by ABS scanners.
func (in *Ingester) SaveUpload(ctx context.Context, authorName, title, originalFilename string, r io.Reader) (*repository.Book, error) {
	fileType, _ := DetectFileType(originalFilename)
	if fileType == "audiobook" {
		if matched, err := repository.MatchBookForReadalong(ctx, in.repo, title, []string{authorName}); err == nil && matched != nil {
			updated, _, attachErr := in.AttachReadalongAudio(ctx, matched, originalFilename, r, []string{authorName}, nil, nil)
			if attachErr == nil {
				return updated, nil
			}
		}
	}

	sanitizedAuthor := SanitizeAuthorSegment(authorName)
	sanitizedTitle := SanitizePathSegment(title)

	targetDir := filepath.Join(in.libraryDir, sanitizedAuthor, sanitizedTitle)
	if err := os.MkdirAll(targetDir, 0755); err != nil {
		return nil, fmt.Errorf("creating book directory: %w", err)
	}

	ext := strings.ToLower(filepath.Ext(originalFilename))
	if ext == "" {
		ext = ".epub"
	}

	finalFilename := sanitizedTitle + ext
	finalFilePath := filepath.Join(targetDir, finalFilename)
	tmpFilePath := finalFilePath + ".tmp"

	// 1. Stage file
	f, err := os.Create(tmpFilePath)
	if err != nil {
		return nil, fmt.Errorf("creating temporary upload file: %w", err)
	}

	if _, err := io.Copy(f, r); err != nil {
		f.Close()
		os.Remove(tmpFilePath)
		return nil, fmt.Errorf("writing upload data: %w", err)
	}
	if err := f.Close(); err != nil {
		os.Remove(tmpFilePath)
		return nil, fmt.Errorf("closing upload file: %w", err)
	}

	// 2. Atomic rename to final path
	if err := os.Rename(tmpFilePath, finalFilePath); err != nil {
		os.Remove(tmpFilePath)
		return nil, fmt.Errorf("renaming temporary upload to destination: %w", err)
	}

	// 3. Ingest newly uploaded book
	relPath := filepath.Join(sanitizedAuthor, sanitizedTitle, finalFilename)
	return in.IngestFile(ctx, finalFilePath, relPath)
}

// ReparseBookChapters reads the primary EPUB or PDF file(s) on disk for a book and updates
// its layout, chapters, and paragraphs in the repository.
func (in *Ingester) ReparseBookChapters(ctx context.Context, bookID string) error {
	book, err := in.repo.GetBookByID(ctx, bookID)
	if err != nil {
		return fmt.Errorf("fetching book: %w", err)
	}

	files, _ := in.repo.GetBookFilesByBookID(ctx, bookID)
	hasEpub := false
	var pdfFiles []*repository.BookFile
	for _, bf := range files {
		if bf == nil {
			continue
		}
		if bf.FileType == "epub" {
			hasEpub = true
		} else if bf.FileType == "pdf" {
			pdfFiles = append(pdfFiles, bf)
		}
	}

	// Route standalone PDFs and audiobook+companion-PDF books (without EPUB) through pdfRunner.ParseFull.
	if book.Layout == "pdf" || (!hasEpub && len(pdfFiles) > 0) {
		_ = in.repo.DeleteRecapCacheByBook(ctx, bookID)
		if len(pdfFiles) == 0 && strings.HasSuffix(strings.ToLower(book.FilePath), ".pdf") {
			// Ensure book_files is populated first
			_ = in.syncBookFiles(ctx, bookID, filepath.Join(in.libraryDir, book.FilePath), nil)
			files, _ = in.repo.GetBookFilesByBookID(ctx, bookID)
			for _, bf := range files {
				if bf != nil && bf.FileType == "pdf" {
					pdfFiles = append(pdfFiles, bf)
				}
			}
		}

		nextChapterIdx := 1
		for _, bf := range pdfFiles {
			_ = in.repo.DeleteChaptersByBookFileID(ctx, bf.ID)
			fullPath := filepath.Join(in.libraryDir, bf.FilePath)
			parsed, parseErr := in.PDFParser().ParseFull(ctx, fullPath, "")
			if parseErr != nil {
				return fmt.Errorf("reparsing pdf %s: %w", bf.FilePath, parseErr)
			}
			_ = in.repo.UpdateBookFilePDFMetadata(ctx, bf.ID, parsed.PageCount, parsed.TextLayerStatus)
			nextChapterIdx, err = in.indexPDFChaptersForFile(ctx, bookID, bf.ID, parsed, nextChapterIdx)
			if err != nil {
				return fmt.Errorf("indexing reparsed pdf chapters: %w", err)
			}
		}
		return nil
	}

	fullPath := filepath.Join(in.libraryDir, book.FilePath)
	if fi, err := os.Stat(fullPath); err == nil {
		modTime := fi.ModTime().UTC().Truncate(time.Second)
		sizeBytes := fi.Size()
		book.FileModifiedAt = &modTime
		book.FileSizeBytes = &sizeBytes
	}

	reader, err := epub.Open(fullPath)
	if err != nil {
		return fmt.Errorf("opening epub: %w", err)
	}
	defer reader.Close()

	if parsed, err := reader.ParseBook(); err == nil {
		book.Layout = parsed.Layout
		book.RenditionSpread = parsed.RenditionSpread
		book.RenditionOrientation = parsed.RenditionOrientation
		book.PageProgressionDirection = parsed.PageProgressionDirection
	}
	_ = in.repo.UpdateBook(ctx, book)
	_ = in.repo.DeleteRecapCacheByBook(ctx, bookID)

	return in.reparseChaptersFromReader(ctx, bookID, reader)
}

func (in *Ingester) reparseChaptersFromReader(ctx context.Context, bookID string, reader *epub.Reader) error {
	chapters, err := reader.ExtractChapters()
	if err != nil {
		return fmt.Errorf("extracting chapters: %w", err)
	}

	existingChapters, err := in.repo.GetChaptersByFormat(ctx, bookID, "epub")
	if err != nil {
		return fmt.Errorf("fetching existing chapters: %w", err)
	}

	chapterMap := make(map[int]*repository.Chapter, len(existingChapters))
	for _, ch := range existingChapters {
		chapterMap[ch.ChapterIndex] = ch
	}

	// Delete existing paragraphs for this book so they are re-chunked and re-indexed
	_ = in.repo.DeleteParagraphsByBookID(ctx, bookID)

	for _, ch := range chapters {
		var chapterID string
		var chapterIndex int
		if existing, ok := chapterMap[ch.Index]; ok {
			existing.Title = ch.Title
			existing.ContentPlain = ch.ContentPlain
			existing.Href = &ch.Href
			existing.PageWidth = ch.PageWidth
			existing.PageHeight = ch.PageHeight
			existing.PageSpread = ch.PageSpread
			existing.SourceFormat = "epub"
			if err := in.repo.UpdateChapter(ctx, existing); err != nil {
				return fmt.Errorf("updating chapter %d: %w", ch.Index, err)
			}
			chapterID = existing.ID
			chapterIndex = existing.ChapterIndex
		} else {
			chapter := &repository.Chapter{
				BookID:       bookID,
				ChapterIndex: ch.Index,
				Title:        ch.Title,
				Summary:      "",
				ContentPlain: ch.ContentPlain,
				Href:         &ch.Href,
				PageWidth:    ch.PageWidth,
				PageHeight:   ch.PageHeight,
				PageSpread:   ch.PageSpread,
				SourceFormat: "epub",
			}
			if err := in.repo.CreateChapter(ctx, chapter); err != nil {
				return fmt.Errorf("creating chapter %d: %w", ch.Index, err)
			}
			chapterID = chapter.ID
			chapterIndex = chapter.ChapterIndex
		}

		chunks := epub.ChunkChapterParagraphs(ch.ContentPlain, 300, epub.DefaultMaxChunkChars)
		if len(chunks) > 0 {
			chapterParagraphs := make([]*repository.Paragraph, 0, len(chunks))
			for _, chk := range chunks {
				chapterParagraphs = append(chapterParagraphs, &repository.Paragraph{
					BookID:         bookID,
					ChapterID:      chapterID,
					ChapterIndex:   chapterIndex,
					StartParagraph: chk.StartParagraph,
					EndParagraph:   chk.EndParagraph,
					Content:        chk.Content,
				})
			}
			_ = in.repo.CreateParagraphs(ctx, chapterParagraphs)
		}
	}

	return nil
}

var coverCandidates = []string{"cover.jpg", "cover.jpeg", "cover.png", "cover.webp"}

// resolveCover finds an existing sibling cover file or extracts from EPUB and saves alongside it in /library.
// If /library is read-only, it falls back to caching in /data/covers/.
func (in *Ingester) resolveCover(reader *epub.Reader, bookDirFull, bookDirRel, bookID string) *string {
	// 1. Check if a sibling cover file already exists in the book folder (Audiobookshelf standard)
	for _, candidate := range coverCandidates {
		candidatePath := filepath.Join(bookDirFull, candidate)
		if fi, err := os.Stat(candidatePath); err == nil && !fi.IsDir() && fi.Size() > 0 {
			rel := filepath.Join(bookDirRel, candidate)
			return &rel
		}
	}

	// 2. Extract cover image from EPUB
	coverData, ext, err := reader.ExtractCoverImage()
	if err != nil || len(coverData) == 0 {
		return nil
	}

	if ext == "" {
		ext = ".jpg"
	}

	// 3. Attempt writing directly alongside the EPUB in /library
	targetFilename := "cover" + ext
	targetPath := filepath.Join(bookDirFull, targetFilename)
	tmpPath := filepath.Join(bookDirFull, "."+targetFilename+".tmp")

	if err := os.WriteFile(tmpPath, coverData, 0644); err == nil {
		if err := os.Rename(tmpPath, targetPath); err == nil {
			rel := filepath.Join(bookDirRel, targetFilename)
			return &rel
		}
		_ = os.Remove(tmpPath)
	}

	// 4. Fallback if /library is read-only: save to /data/covers/<book_id>.<ext>
	coversDir := filepath.Join(in.dataDir, "covers")
	if err := os.MkdirAll(coversDir, 0755); err == nil {
		fallbackFilename := bookID + ext
		fallbackDiskPath := filepath.Join(coversDir, fallbackFilename)
		if err := os.WriteFile(fallbackDiskPath, coverData, 0644); err == nil {
			rel := filepath.Join("covers", fallbackFilename)
			return &rel
		}
	}

	return nil
}

// CleanSeriesName normalizes series names, e.g. mapping "Percy Jackson and the Olympians" to "Percy Jackson".
func CleanSeriesName(name string) string {
	clean := strings.TrimSpace(name)
	if strings.EqualFold(clean, "Percy Jackson and the Olympians") || strings.EqualFold(clean, "Percy Jackson & the Olympians") {
		return "Percy Jackson"
	}
	return clean
}

func resolveAuthors(parsedAuthors []epub.ParsedAuthor, relativePath string) []epub.ParsedAuthor {
	if len(parsedAuthors) > 0 {
		return parsedAuthors
	}
	parts := strings.Split(filepath.ToSlash(relativePath), "/")
	if len(parts) >= 2 {
		dirAuthor := strings.TrimSpace(parts[0])
		if dirAuthor != "" && !strings.EqualFold(dirAuthor, "Unknown") {
			return []epub.ParsedAuthor{{Name: dirAuthor}}
		}
	}
	return nil
}

func splitAuthors(raw string) []string {
	if raw == "" {
		return nil
	}
	fields := strings.FieldsFunc(raw, func(r rune) bool {
		return r == ';' || r == '/' || r == '\n'
	})
	var results []string
	for _, f := range fields {
		clean := repository.NormalizeAuthorName(f)
		if clean != "" {
			results = append(results, clean)
		}
	}
	if len(results) == 0 {
		clean := repository.NormalizeAuthorName(raw)
		if clean != "" {
			results = append(results, clean)
		}
	}
	return results
}

type audioTrackCandidate struct {
	file DiscoveredFile
	meta *audio.Metadata
}

func (in *Ingester) importNewAudiobook(ctx context.Context, fullPath, relativePath string, fi os.FileInfo) (*repository.Book, error) {
	meta, err := audio.ExtractMetadata(fullPath)
	if err != nil {
		return nil, fmt.Errorf("extracting audio metadata: %w", err)
	}

	sizeBytes := fi.Size()
	modTime := fi.ModTime().UTC().Truncate(time.Second)
	bookID := uuid.NewString()

	title := meta.Album
	if title == "" {
		title = meta.Title
	}
	isTrackLike := false
	if matched, _ := regexp.MatchString(`^\d+[\.\-\s]`, title); matched {
		isTrackLike = true
	}
	if title == "" || title == meta.TrackTitle || isTrackLike {
		parts := strings.Split(filepath.ToSlash(filepath.Dir(relativePath)), "/")
		if len(parts) >= 1 && parts[len(parts)-1] != "." && parts[len(parts)-1] != "" && !strings.EqualFold(parts[len(parts)-1], "audiobooks") {
			title = parts[len(parts)-1]
		}
	}
	if title == "" {
		title = strings.TrimSuffix(filepath.Base(fullPath), filepath.Ext(fullPath))
	}

	bookDirFull := filepath.Dir(fullPath)
	bookDirRel := filepath.Dir(relativePath)
	coverRelPath := in.resolveAudioCover(meta, bookDirFull, bookDirRel, bookID)

	duration := meta.DurationSeconds
	book := &repository.Book{
		ID:              bookID,
		Title:           title,
		FilePath:        relativePath,
		CoverPath:       coverRelPath,
		FileSizeBytes:   &sizeBytes,
		FileModifiedAt:  &modTime,
		BookType:        "audiobook",
		DurationSeconds: &duration,
		Layout:          "reflowable",
	}

	if meta.Description != "" {
		book.Description = &meta.Description
	}
	if meta.PublishedDate != "" {
		book.PublishedDate = &meta.PublishedDate
	}

	if err := in.repo.CreateBook(ctx, book); err != nil {
		return nil, fmt.Errorf("saving audiobook to database: %w", err)
	}

	// Link Author
	authorName := meta.Author
	if authorName == "" {
		parts := strings.Split(filepath.ToSlash(relativePath), "/")
		if len(parts) >= 2 && !strings.EqualFold(parts[0], "Unknown") {
			authorName = parts[0]
		}
	}
	if authorName != "" {
		for _, aName := range splitAuthors(authorName) {
			author, err := in.repo.UpsertAuthor(ctx, aName)
			if err == nil {
				_ = in.repo.LinkBookAuthor(ctx, book.ID, author.ID, "Author")
			}
		}
	}

	// Link Narrator if provided
	if meta.Narrator != "" {
		for _, nName := range splitAuthors(meta.Narrator) {
			if !strings.EqualFold(nName, authorName) {
				narrator, err := in.repo.UpsertAuthor(ctx, nName)
				if err == nil {
					_ = in.repo.LinkBookAuthor(ctx, book.ID, narrator.ID, "Narrator")
				}
			}
		}
	}

	return book, nil
}

func (in *Ingester) updateModifiedAudiobook(ctx context.Context, book *repository.Book, fullPath, relativePath string, fi os.FileInfo) (*repository.Book, error) {
	meta, err := audio.ExtractMetadata(fullPath)
	if err != nil {
		return nil, fmt.Errorf("extracting audio metadata: %w", err)
	}

	sizeBytes := fi.Size()
	modTime := fi.ModTime().UTC().Truncate(time.Second)

	if meta.Album != "" {
		isAlbumTrackLike, _ := regexp.MatchString(`^\d+[\.\-\s]`, meta.Album)
		if !isAlbumTrackLike {
			book.Title = meta.Album
		}
	} else if meta.Title != "" {
		isTitleTrackLike, _ := regexp.MatchString(`^\d+[\.\-\s]`, meta.Title)
		if !isTitleTrackLike && book.Title == "" {
			book.Title = meta.Title
		}
	}
	book.FileSizeBytes = &sizeBytes
	book.FileModifiedAt = &modTime
	duration := meta.DurationSeconds
	book.DurationSeconds = &duration
	book.BookType = "audiobook"

	if meta.Description != "" {
		book.Description = &meta.Description
	}
	if meta.PublishedDate != "" {
		book.PublishedDate = &meta.PublishedDate
	}

	bookDirFull := filepath.Dir(fullPath)
	bookDirRel := filepath.Dir(relativePath)
	coverRelPath := in.resolveAudioCover(meta, bookDirFull, bookDirRel, book.ID)
	if coverRelPath != nil {
		book.CoverPath = coverRelPath
	}

	if err := in.repo.UpdateBook(ctx, book); err != nil {
		return nil, fmt.Errorf("updating audiobook in database: %w", err)
	}

	return book, nil
}

func (in *Ingester) resolveAudioCover(meta *audio.Metadata, bookDirFull, bookDirRel, bookID string) *string {
	// 1. Sibling cover file
	for _, candidate := range coverCandidates {
		candidatePath := filepath.Join(bookDirFull, candidate)
		if fi, err := os.Stat(candidatePath); err == nil && !fi.IsDir() && fi.Size() > 0 {
			rel := filepath.Join(bookDirRel, candidate)
			return &rel
		}
	}

	// 2. Extracted cover data from audio file
	if len(meta.CoverData) == 0 {
		return nil
	}

	ext := ".jpg"
	if meta.CoverMimeType == "image/png" {
		ext = ".png"
	}

	targetFilename := "cover" + ext
	targetPath := filepath.Join(bookDirFull, targetFilename)
	tmpPath := filepath.Join(bookDirFull, "."+targetFilename+".tmp")

	if err := os.WriteFile(tmpPath, meta.CoverData, 0644); err == nil {
		if err := os.Rename(tmpPath, targetPath); err == nil {
			rel := filepath.Join(bookDirRel, targetFilename)
			return &rel
		}
		_ = os.Remove(tmpPath)
	}

	coversDir := filepath.Join(in.dataDir, "covers")
	if err := os.MkdirAll(coversDir, 0755); err == nil {
		fallbackFilename := bookID + ext
		fallbackDiskPath := filepath.Join(coversDir, fallbackFilename)
		if err := os.WriteFile(fallbackDiskPath, meta.CoverData, 0644); err == nil {
			rel := filepath.Join("covers", fallbackFilename)
			return &rel
		}
	}

	return nil
}

func (in *Ingester) importNewPDF(ctx context.Context, fullPath, relativePath string, fi os.FileInfo) (*repository.Book, *pdf.ParseResult, error) {
	sizeBytes := fi.Size()
	modTime := fi.ModTime().UTC().Truncate(time.Second)
	bookID := uuid.NewString()
	bookDirRel := filepath.Dir(relativePath)

	// Reuse pre-existing sibling cover in /library if present; otherwise render page 1 to a temp file
	// and persist exclusively under /data/covers/<bookID>.jpg (zero /library sidecars).
	coverRelPath := ResolveExistingLibraryCover(in.libraryDir, bookDirRel)
	var tmpCoverPath string
	if coverRelPath == nil {
		tmpFile, err := os.CreateTemp("", "shelfd-pdf-cover-*.jpg")
		if err == nil {
			tmpCoverPath = tmpFile.Name()
			_ = tmpFile.Close()
			defer os.Remove(tmpCoverPath)
		}
	}

	parsed, err := in.PDFParser().ParseFull(ctx, fullPath, tmpCoverPath)
	if err != nil {
		return nil, nil, fmt.Errorf("parsing pdf: %w", err)
	}

	if coverRelPath == nil && tmpCoverPath != "" && parsed.CoverRendered {
		if coverBytes, readErr := os.ReadFile(tmpCoverPath); readErr == nil && len(coverBytes) > 0 {
			if persisted, covErr := PersistBookCover(in.libraryDir, in.dataDir, bookID, bookDirRel, true, coverBytes, ".jpg"); covErr == nil && persisted != nil {
				coverRelPath = persisted
			}
		}
	}

	title := strings.TrimSpace(parsed.Title)
	if title == "" {
		title = pdf.SanitizeMetadataTitle("", fullPath)
	}

	book := &repository.Book{
		ID:             bookID,
		Title:          title,
		FilePath:       relativePath,
		CoverPath:      coverRelPath,
		FileSizeBytes:  &sizeBytes,
		FileModifiedAt: &modTime,
		Layout:         "pdf",
		BookType:       "ebook",
	}
	if strings.TrimSpace(parsed.Subject) != "" {
		subj := strings.TrimSpace(parsed.Subject)
		book.Description = &subj
	}

	if err := in.repo.CreateBook(ctx, book); err != nil {
		return nil, nil, fmt.Errorf("saving pdf book to database: %w", err)
	}

	// Link authors from PDF metadata, falling back to /library/<Author>/... directory segment.
	var parsedAuthors []epub.ParsedAuthor
	for _, a := range parsed.Authors {
		for _, norm := range splitAuthors(a) {
			parsedAuthors = append(parsedAuthors, epub.ParsedAuthor{Name: norm, Role: "Author"})
		}
	}
	for _, a := range resolveAuthors(parsedAuthors, relativePath) {
		if author, err := in.repo.UpsertAuthor(ctx, a.Name); err == nil {
			role := a.Role
			if role == "" {
				role = "Author"
			}
			_ = in.repo.LinkBookAuthor(ctx, book.ID, author.ID, role)
		}
	}

	return book, parsed, nil
}

func (in *Ingester) updateModifiedPDF(ctx context.Context, book *repository.Book, fullPath, relativePath string, fi os.FileInfo) (*repository.Book, *pdf.ParseResult, error) {
	sizeBytes := fi.Size()
	modTime := fi.ModTime().UTC().Truncate(time.Second)
	bookDirRel := filepath.Dir(relativePath)

	var tmpCoverPath string
	if book.CoverPath == nil || *book.CoverPath == "" {
		if sibling := ResolveExistingLibraryCover(in.libraryDir, bookDirRel); sibling != nil {
			book.CoverPath = sibling
		} else if tmpFile, err := os.CreateTemp("", "shelfd-pdf-cover-*.jpg"); err == nil {
			tmpCoverPath = tmpFile.Name()
			_ = tmpFile.Close()
			defer os.Remove(tmpCoverPath)
		}
	}

	parsed, err := in.PDFParser().ParseFull(ctx, fullPath, tmpCoverPath)
	if err != nil {
		return nil, nil, fmt.Errorf("parsing modified pdf: %w", err)
	}

	if (book.CoverPath == nil || *book.CoverPath == "") && tmpCoverPath != "" && parsed.CoverRendered {
		if coverBytes, readErr := os.ReadFile(tmpCoverPath); readErr == nil && len(coverBytes) > 0 {
			if persisted, covErr := PersistBookCover(in.libraryDir, in.dataDir, book.ID, bookDirRel, true, coverBytes, ".jpg"); covErr == nil && persisted != nil {
				book.CoverPath = persisted
			}
		}
	}

	if strings.TrimSpace(book.Title) == "" && strings.TrimSpace(parsed.Title) != "" {
		book.Title = strings.TrimSpace(parsed.Title)
	}
	book.FilePath = relativePath
	book.FileSizeBytes = &sizeBytes
	book.FileModifiedAt = &modTime
	book.Layout = "pdf"
	book.BookType = "ebook"

	if err := in.repo.UpdateBook(ctx, book); err != nil {
		return nil, nil, fmt.Errorf("updating modified pdf book: %w", err)
	}

	_ = in.repo.DeleteChaptersByFormat(ctx, book.ID, "pdf")
	_ = in.repo.DeleteRecapCacheByBook(ctx, book.ID)

	return book, parsed, nil
}

// indexPDFChaptersForFile inserts non-empty PDF sections as chapters (source_format = 'pdf',
// book_file_id = bookFileID) and chunks/inserts paragraphs one chapter at a time.
// Returns the next monotonic chapter_index to use for any subsequent companion PDF.
func (in *Ingester) indexPDFChaptersForFile(ctx context.Context, bookID, bookFileID string, parsed *pdf.ParseResult, startChapterIndex int) (int, error) {
	if parsed == nil || len(parsed.Sections) == 0 {
		return startChapterIndex, nil
	}
	nextIdx := startChapterIndex
	if nextIdx < 1 {
		nextIdx = 1
	}

	for _, sec := range parsed.Sections {
		if strings.TrimSpace(sec.Text) == "" {
			continue
		}
		href := sec.Href
		if href == "" {
			href = fmt.Sprintf("page=%d-%d", sec.StartPage, sec.EndPage)
		}
		bfID := bookFileID
		secTitle := sec.Title
		ch := &repository.Chapter{
			BookID:       bookID,
			BookFileID:   &bfID,
			SourceFormat: "pdf",
			ChapterIndex: nextIdx,
			Title:        &secTitle,
			Summary:      "",
			ContentPlain: sec.Text,
			Href:         &href,
		}
		if err := in.repo.CreateChapter(ctx, ch); err != nil {
			return nextIdx, fmt.Errorf("creating pdf chapter %d: %w", nextIdx, err)
		}

		// Chunk per-page text so each paragraph preserves accurate [StartPage, EndPage] provenance.
		pagedInputs := make([]epub.PagedText, 0, len(sec.Pages))
		for _, p := range sec.Pages {
			if strings.TrimSpace(p.Text) != "" {
				pagedInputs = append(pagedInputs, epub.PagedText{
					PageNumber: p.PageNumber,
					Text:       p.Text,
				})
			}
		}
		if len(pagedInputs) == 0 {
			pagedInputs = []epub.PagedText{{PageNumber: sec.StartPage, Text: sec.Text}}
		}

		chunks := epub.ChunkPagedParagraphs(pagedInputs, 300, epub.DefaultMaxChunkChars)
		if len(chunks) > 0 {
			chapterParagraphs := make([]*repository.Paragraph, 0, len(chunks))
			for _, chk := range chunks {
				chapterParagraphs = append(chapterParagraphs, &repository.Paragraph{
					BookID:         bookID,
					ChapterID:      ch.ID,
					ChapterIndex:   ch.ChapterIndex,
					StartParagraph: chk.StartParagraph,
					EndParagraph:   chk.EndParagraph,
					StartPage:      chk.StartPage,
					EndPage:        chk.EndPage,
					Content:        chk.Content,
				})
			}
			if err := in.repo.CreateParagraphs(ctx, chapterParagraphs); err != nil {
				return nextIdx, fmt.Errorf("creating pdf paragraphs for chapter %d: %w", nextIdx, err)
			}
		}
		nextIdx++
	}
	return nextIdx, nil
}

// SyncBookFiles reconciles all physical files for a book directory and indexes any unparsed PDFs.
func (in *Ingester) SyncBookFiles(ctx context.Context, bookID, bookFullPath string) error {
	return in.syncBookFiles(ctx, bookID, bookFullPath, nil)
}

func (in *Ingester) syncBookFiles(ctx context.Context, bookID, bookFullPath string, preParsedPDFs map[string]*pdf.ParseResult) error {
	bookDirFull := filepath.Dir(bookFullPath)
	s := NewScanner(in.libraryDir)
	discovered, err := s.ScanBookDirectory(bookDirFull)
	if err != nil {
		return err
	}

	existingFiles, err := in.repo.GetBookFilesByBookID(ctx, bookID)
	if err == nil && len(existingFiles) > 0 {
		seenPaths := make(map[string]bool, len(discovered))
		for _, d := range discovered {
			seenPaths[d.RelativePath] = true
		}

		for _, ef := range existingFiles {
			if seenPaths[ef.FilePath] {
				continue
			}
			efFullPath := filepath.Join(in.libraryDir, ef.FilePath)
			efDirFull := filepath.Dir(efFullPath)
			if filepath.Clean(efDirFull) == filepath.Clean(bookDirFull) {
				continue
			}

			fi, statErr := os.Stat(efFullPath)
			if statErr == nil && !fi.IsDir() {
				fileType := ef.FileType
				if fileType == "" {
					fileType, _ = DetectFileType(filepath.Base(efFullPath))
				}
				discovered = append(discovered, DiscoveredFile{
					FullPath:     efFullPath,
					RelativePath: ef.FilePath,
					ModTime:      fi.ModTime().UTC().Truncate(time.Second),
					SizeBytes:    fi.Size(),
					FileType:     fileType,
				})
				seenPaths[ef.FilePath] = true
			}
		}
	}

	var audioTracks []audioTrackCandidate
	var nonAudioFiles []DiscoveredFile

	for _, f := range discovered {
		if f.FileType == "audiobook" {
			meta, err := audio.ExtractMetadata(f.FullPath)
			if err != nil {
				meta = &audio.Metadata{
					Title: strings.TrimSuffix(filepath.Base(f.FullPath), filepath.Ext(f.FullPath)),
				}
			}
			audioTracks = append(audioTracks, audioTrackCandidate{
				file: f,
				meta: meta,
			})
		} else {
			nonAudioFiles = append(nonAudioFiles, f)
		}
	}

	// Sort audio tracks by DiscNumber, TrackNumber, and Natural Filename
	sort.SliceStable(audioTracks, func(i, j int) bool {
		t1, t2 := audioTracks[i], audioTracks[j]
		if t1.meta.DiscNumber != t2.meta.DiscNumber {
			return t1.meta.DiscNumber < t2.meta.DiscNumber
		}
		if t1.meta.TrackNumber != t2.meta.TrackNumber && t1.meta.TrackNumber > 0 && t2.meta.TrackNumber > 0 {
			return t1.meta.TrackNumber < t2.meta.TrackNumber
		}
		return naturalLess(filepath.Base(t1.file.FullPath), filepath.Base(t2.file.FullPath))
	})

	// Sort non-audio files (EPUB first, then PDF, then others by natural name)
	sort.SliceStable(nonAudioFiles, func(i, j int) bool {
		f1, f2 := nonAudioFiles[i], nonAudioFiles[j]
		p1, p2 := FormatPriority(f1.FileType), FormatPriority(f2.FileType)
		if p1 != p2 {
			return p1 > p2
		}
		return naturalLess(filepath.Base(f1.FullPath), filepath.Base(f2.FullPath))
	})

	var bookFiles []*repository.BookFile
	var audioChapters []*repository.AudioChapter
	var totalAudioDuration float64 = 0.0

	// Add non-audio companion files
	for _, f := range nonAudioFiles {
		size := f.SizeBytes
		mod := f.ModTime
		bf := &repository.BookFile{
			BookID:         bookID,
			FileType:       f.FileType,
			FilePath:       f.RelativePath,
			FileSizeBytes:  &size,
			FileModifiedAt: &mod,
		}
		if f.FileType == "pdf" {
			mime := "application/pdf"
			bf.MimeType = &mime
		}
		bookFiles = append(bookFiles, bf)
	}

	// Add audio tracks and build combined chapter index
	for _, at := range audioTracks {
		f := at.file
		meta := at.meta
		size := f.SizeBytes
		mod := f.ModTime
		dur := meta.DurationSeconds
		bf := &repository.BookFile{
			BookID:          bookID,
			FileType:        f.FileType,
			FilePath:        f.RelativePath,
			FileSizeBytes:   &size,
			FileModifiedAt:  &mod,
			DurationSeconds: &dur,
		}
		if meta.BitrateKbps > 0 {
			br := meta.BitrateKbps
			bf.BitrateKbps = &br
		}
		bookFiles = append(bookFiles, bf)

		trackStartOffset := totalAudioDuration
		if len(meta.Chapters) > 1 {
			for _, ch := range meta.Chapters {
				audioChapters = append(audioChapters, &repository.AudioChapter{
					BookID:         bookID,
					ChapterIndex:   len(audioChapters) + 1,
					Title:          ch.Title,
					StartOffsetSec: trackStartOffset + ch.StartOffsetSec,
					DurationSec:    ch.DurationSec,
				})
			}
		} else {
			chTitle := meta.TrackTitle
			if chTitle == "" {
				chTitle = meta.Title
			}
			if chTitle == "" || chTitle == meta.Album {
				chTitle = strings.TrimSuffix(filepath.Base(f.FullPath), filepath.Ext(f.FullPath))
			}
			audioChapters = append(audioChapters, &repository.AudioChapter{
				BookID:         bookID,
				ChapterIndex:   len(audioChapters) + 1,
				Title:          chTitle,
				StartOffsetSec: trackStartOffset,
				DurationSec:    dur,
			})
		}
		totalAudioDuration += dur
	}

	// Update Book total duration and Title if appropriate
	book, err := in.repo.GetBookByID(ctx, bookID)
	if err == nil && book != nil {
		changed := false
		if totalAudioDuration > 0 && (book.DurationSeconds == nil || *book.DurationSeconds != totalAudioDuration) {
			book.DurationSeconds = &totalAudioDuration
			changed = true
		}

		if book.BookType == "audiobook" && len(audioTracks) > 0 {
			firstMeta := audioTracks[0].meta
			dirName := filepath.Base(bookDirFull)

			// Determine if current title is a track title / track number
			isTrackTitle := false
			if book.Title == "" {
				isTrackTitle = true
			} else {
				for _, at := range audioTracks {
					if at.meta != nil && at.meta.TrackTitle != "" && strings.EqualFold(book.Title, at.meta.TrackTitle) {
						isTrackTitle = true
						break
					}
					trackBase := strings.TrimSuffix(filepath.Base(at.file.FullPath), filepath.Ext(at.file.FullPath))
					if strings.EqualFold(book.Title, trackBase) {
						isTrackTitle = true
						break
					}
				}
				if !isTrackTitle {
					matched, _ := regexp.MatchString(`^\d+[\.\-\s]`, book.Title)
					if matched {
						isTrackTitle = true
					}
				}
			}

			if isTrackTitle {
				if firstMeta != nil && firstMeta.Album != "" {
					isAlbumTrackLike, _ := regexp.MatchString(`^\d+[\.\-\s]`, firstMeta.Album)
					if !isAlbumTrackLike {
						book.Title = firstMeta.Album
						changed = true
					} else if dirName != "." && dirName != "" && !strings.EqualFold(dirName, "audiobooks") {
						book.Title = dirName
						changed = true
					}
				} else if dirName != "." && dirName != "" && !strings.EqualFold(dirName, "audiobooks") {
					book.Title = dirName
					changed = true
				}
			}

			// Ensure authors and narrators from audio tracks are linked
			for _, at := range audioTracks {
				if at.meta != nil {
					if at.meta.Author != "" {
						for _, aName := range splitAuthors(at.meta.Author) {
							author, err := in.repo.UpsertAuthor(ctx, aName)
							if err == nil {
								_ = in.repo.LinkBookAuthor(ctx, book.ID, author.ID, "Author")
							}
						}
					}
					if at.meta.Narrator != "" {
						for _, nName := range splitAuthors(at.meta.Narrator) {
							narrator, err := in.repo.UpsertAuthor(ctx, nName)
							if err == nil {
								_ = in.repo.LinkBookAuthor(ctx, book.ID, narrator.ID, "Narrator")
							}
						}
					}
				}
			}
		}

		if changed {
			_ = in.repo.UpdateBook(ctx, book)
		}
	}

	// Update audio chapters in DB
	_ = in.repo.DeleteAudioChaptersByBookID(ctx, bookID)
	if len(audioChapters) > 0 {
		_ = in.repo.CreateAudioChapters(ctx, audioChapters)
	}

	// Reconcile book_files in place, preserving ULIDs and cached PDF metadata for unmodified rows.
	reconciled, err := in.repo.ReconcileBookFiles(ctx, bookID, bookFiles)
	if err != nil {
		return err
	}

	// Determine whether the book has an EPUB (which takes precedence for indexed chapters).
	hasEpub := false
	for _, bf := range reconciled {
		if bf != nil && bf.FileType == "epub" {
			hasEpub = true
			break
		}
	}

	// Track monotonic max chapter_index across existing chapters so multi-companion PDFs never collide.
	maxChapterIdx := 0
	if existingChs, chErr := in.repo.GetChaptersByBookID(ctx, bookID); chErr == nil {
		for _, ch := range existingChs {
			if ch.ChapterIndex > maxChapterIdx {
				maxChapterIdx = ch.ChapterIndex
			}
		}
	}

	for _, bf := range reconciled {
		if bf == nil || bf.FileType != "pdf" {
			continue
		}
		var parsed *pdf.ParseResult
		if preParsedPDFs != nil {
			parsed = preParsedPDFs[bf.FilePath]
		}
		needsParse := parsed == nil && (bf.PageCount == nil || bf.TextLayerStatus == nil)
		if needsParse {
			pdfFull := filepath.Join(in.libraryDir, bf.FilePath)
			p, parseErr := in.PDFParser().ParseFull(ctx, pdfFull, "")
			if parseErr != nil {
				continue
			}
			parsed = p
		}
		if parsed != nil {
			_ = in.repo.UpdateBookFilePDFMetadata(ctx, bf.ID, parsed.PageCount, parsed.TextLayerStatus)
			if !hasEpub {
				_ = in.repo.DeleteChaptersByBookFileID(ctx, bf.ID)
				nextIdx, idxErr := in.indexPDFChaptersForFile(ctx, bookID, bf.ID, parsed, maxChapterIdx+1)
				if idxErr == nil && nextIdx-1 > maxChapterIdx {
					maxChapterIdx = nextIdx - 1
				}
			}
		}
	}

	return nil
}

