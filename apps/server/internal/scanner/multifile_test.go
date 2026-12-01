package scanner_test

import (
	"bytes"
	"context"
	"encoding/binary"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/shelfd/shelfd/internal/database"
	"github.com/shelfd/shelfd/internal/pdf"
	"github.com/shelfd/shelfd/internal/repository"
	"github.com/shelfd/shelfd/internal/scanner"
)

func createSampleM4A(albumTitle, trackTitle string, trackNum uint32, durationSec uint32) []byte {
	var moovBuf bytes.Buffer

	// mvhd box (duration in timescale 1000)
	var mvhdBuf bytes.Buffer
	mvhdBuf.WriteByte(0) // version 0
	mvhdBuf.Write([]byte{0, 0, 0}) // flags
	binary.Write(&mvhdBuf, binary.BigEndian, uint32(0)) // creation
	binary.Write(&mvhdBuf, binary.BigEndian, uint32(0)) // mod
	binary.Write(&mvhdBuf, binary.BigEndian, uint32(1000)) // timescale = 1000
	binary.Write(&mvhdBuf, binary.BigEndian, durationSec*1000) // duration
	binary.Write(&mvhdBuf, binary.BigEndian, uint32(0x00010000)) // rate 1.0
	binary.Write(&mvhdBuf, binary.BigEndian, uint16(0x0100))     // volume 1.0
	mvhdBuf.Write(make([]byte, 10))                              // reserved
	mvhdBuf.Write(make([]byte, 36))                              // matrix
	mvhdBuf.Write(make([]byte, 24))                              // pre-defined
	binary.Write(&mvhdBuf, binary.BigEndian, uint32(2))          // next track id
	writeBox(&moovBuf, "mvhd", mvhdBuf.Bytes())

	// udta -> meta -> ilst
	var ilstBuf bytes.Buffer
	if albumTitle != "" {
		writeIlstTextAtom(&ilstBuf, "\xa9alb", albumTitle)
	}
	if trackTitle != "" {
		writeIlstTextAtom(&ilstBuf, "\xa9nam", trackTitle)
	}
	if trackNum > 0 {
		var trknData bytes.Buffer
		binary.Write(&trknData, binary.BigEndian, uint16(0)) // reserved
		binary.Write(&trknData, binary.BigEndian, uint16(trackNum))
		binary.Write(&trknData, binary.BigEndian, uint16(21)) // total tracks
		binary.Write(&trknData, binary.BigEndian, uint16(0))
		writeIlstDataAtom(&ilstBuf, "trkn", 0, trknData.Bytes())
	}

	var metaBuf bytes.Buffer
	metaBuf.Write([]byte{0, 0, 0, 0}) // version & flags
	writeBox(&metaBuf, "hdlr", []byte{0, 0, 0, 0, 0, 0, 0, 0, 'm', 'd', 'i', 'r', 'a', 'p', 'p', 'l', 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0})
	writeBox(&metaBuf, "ilst", ilstBuf.Bytes())

	var udtaBuf bytes.Buffer
	writeBox(&udtaBuf, "meta", metaBuf.Bytes())
	writeBox(&moovBuf, "udta", udtaBuf.Bytes())

	var buf bytes.Buffer
	// ftyp box
	writeBox(&buf, "ftyp", []byte("M4A \x00\x00\x02\x00M4A mp42isom"))
	// moov box
	writeBox(&buf, "moov", moovBuf.Bytes())

	return buf.Bytes()
}

func writeBox(w *bytes.Buffer, boxType string, payload []byte) {
	size := uint32(len(payload) + 8)
	binary.Write(w, binary.BigEndian, size)
	w.WriteString(boxType)
	w.Write(payload)
}

func writeIlstTextAtom(w *bytes.Buffer, atomName, textVal string) {
	writeIlstDataAtom(w, atomName, 1, []byte(textVal))
}

func writeIlstDataAtom(w *bytes.Buffer, atomName string, dataType uint32, rawData []byte) {
	var dataAtom bytes.Buffer
	dataSize := uint32(len(rawData) + 16)
	binary.Write(&dataAtom, binary.BigEndian, dataSize)
	dataAtom.WriteString("data")
	binary.Write(&dataAtom, binary.BigEndian, dataType)
	binary.Write(&dataAtom, binary.BigEndian, uint32(0))
	dataAtom.Write(rawData)

	writeBox(w, atomName, dataAtom.Bytes())
}

func TestMultiFileAudiobookIngestion(t *testing.T) {
	tempLib := t.TempDir()
	tempData := t.TempDir()
	ctx := context.Background()

	db, err := database.OpenSQLite(":memory:")
	if err != nil {
		t.Fatalf("creating db: %v", err)
	}
	defer db.Close()
	if err := database.RunMigrations(ctx, db); err != nil {
		t.Fatalf("run migrations: %v", err)
	}

	repo := repository.NewSQLiteStorageEngine(db)
	defer repo.Close()

	// Setup directory: /library/J.R.R. Tolkien/The Hobbit/
	bookDir := filepath.Join(tempLib, "J.R.R. Tolkien", "The Hobbit")
	if err := os.MkdirAll(bookDir, 0755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}

	// Create 3 track files:
	// Track 1: 100 seconds (e.g. 1. An Unexpected Party)
	// Track 2: 200 seconds (e.g. 2. Roast Mutton)
	// Track 3: 300 seconds (e.g. 3. A Short Rest)
	track1 := createSampleM4A("The Hobbit", "1. An Unexpected Party", 1, 100)
	track2 := createSampleM4A("The Hobbit", "2. Roast Mutton", 2, 200)
	track3 := createSampleM4A("The Hobbit", "3. A Short Rest", 3, 300)

	os.WriteFile(filepath.Join(bookDir, "01 - An Unexpected Party.m4a"), track1, 0644)
	os.WriteFile(filepath.Join(bookDir, "02 - Roast Mutton.m4a"), track2, 0644)
	os.WriteFile(filepath.Join(bookDir, "03 - A Short Rest.m4a"), track3, 0644)

	ingester := scanner.NewIngester(repo, tempLib, tempData)

	// Scan library
	s := scanner.NewScanner(tempLib)
	discovered, err := s.Scan()
	if err != nil {
		t.Fatalf("scan error: %v", err)
	}

	if len(discovered) != 3 {
		t.Fatalf("expected 3 discovered files, got %d", len(discovered))
	}

	// Ingest all 3 files
	for _, f := range discovered {
		_, _, err := ingester.SyncFile(ctx, f.FullPath, f.RelativePath)
		if err != nil {
			t.Fatalf("ingest error on %s: %v", f.RelativePath, err)
		}
	}

	// Verify that ONLY ONE book record was created in the database
	books, err := repo.ListBooks(ctx, repository.BookFilter{})
	if err != nil {
		t.Fatalf("listing books: %v", err)
	}

	if len(books) != 1 {
		t.Fatalf("expected exactly 1 Book record for multi-file audiobook, got %d", len(books))
	}

	b := books[0]
	if b.Title != "The Hobbit" {
		t.Errorf("expected book Title 'The Hobbit', got '%s'", b.Title)
	}
	if b.DurationSeconds == nil || *b.DurationSeconds != 600.0 {
		t.Errorf("expected total DurationSeconds 600 (100+200+300), got %v", b.DurationSeconds)
	}

	// Verify Audio Chapters created
	chapters, err := repo.GetAudioChaptersByBookID(ctx, b.ID)
	if err != nil {
		t.Fatalf("getting audio chapters: %v", err)
	}

	if len(chapters) != 3 {
		t.Fatalf("expected 3 audio chapters, got %d", len(chapters))
	}

	if chapters[0].Title != "1. An Unexpected Party" || chapters[0].StartOffsetSec != 0 || chapters[0].DurationSec != 100 {
		t.Errorf("unexpected chapter 1: %+v", chapters[0])
	}
	if chapters[1].Title != "2. Roast Mutton" || chapters[1].StartOffsetSec != 100 || chapters[1].DurationSec != 200 {
		t.Errorf("unexpected chapter 2: %+v", chapters[1])
	}
	if chapters[2].Title != "3. A Short Rest" || chapters[2].StartOffsetSec != 300 || chapters[2].DurationSec != 300 {
		t.Errorf("unexpected chapter 3: %+v", chapters[2])
	}

	// Verify BookFiles created
	files, err := repo.GetBookFilesByBookID(ctx, b.ID)
	if err != nil {
		t.Fatalf("getting book files: %v", err)
	}
	if len(files) != 3 {
		t.Fatalf("expected 3 book files, got %d", len(files))
	}
}

func TestMultiFileAudiobook_Track17TitleFixAndAuthorNormalization(t *testing.T) {
	tempLib := t.TempDir()
	tempData := t.TempDir()
	ctx := context.Background()

	db, err := database.OpenSQLite(":memory:")
	if err != nil {
		t.Fatalf("creating db: %v", err)
	}
	defer db.Close()
	if err := database.RunMigrations(ctx, db); err != nil {
		t.Fatalf("run migrations: %v", err)
	}

	repo := repository.NewSQLiteStorageEngine(db)
	defer repo.Close()

	// 1. Create directory structure: J.R.R. Tolkien / The Hobbit
	bookDir := filepath.Join(tempLib, "J.R.R. Tolkien", "The Hobbit")
	if err := os.MkdirAll(bookDir, 0755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}

	// Create Track 17 first with empty album and track title "17. The Clouds Burst"
	track17 := createSampleM4A("", "17. The Clouds Burst", 17, 120)
	os.WriteFile(filepath.Join(bookDir, "17. The Clouds Burst.m4a"), track17, 0644)

	ingester := scanner.NewIngester(repo, tempLib, tempData)

	// Ingest track 17 first
	s := scanner.NewScanner(tempLib)
	files, err := s.Scan()
	if err != nil {
		t.Fatalf("scan error: %v", err)
	}
	for _, f := range files {
		_, _, err := ingester.SyncFile(ctx, f.FullPath, f.RelativePath)
		if err != nil {
			t.Fatalf("ingest track 17 error: %v", err)
		}
	}

	// Verify that title was NOT set to "17. The Clouds Burst" but resolved to folder "The Hobbit"
	books, err := repo.ListBooks(ctx, repository.BookFilter{})
	if err != nil {
		t.Fatalf("list books: %v", err)
	}
	if len(books) != 1 {
		t.Fatalf("expected 1 book, got %d", len(books))
	}
	if books[0].Title != "The Hobbit" {
		t.Errorf("expected book Title 'The Hobbit', got '%s'", books[0].Title)
	}

	// Now add Track 18
	track18 := createSampleM4A("The Hobbit", "18. The Return Journey", 18, 150)
	os.WriteFile(filepath.Join(bookDir, "18. The Return Journey.m4a"), track18, 0644)

	// Rescan
	files2, _ := s.Scan()
	for _, f := range files2 {
		_, _, _ = ingester.SyncFile(ctx, f.FullPath, f.RelativePath)
	}

	// Verify author is normalized
	authors, err := repo.ListAuthors(ctx)
	if err != nil {
		t.Fatalf("list authors: %v", err)
	}
	if len(authors) != 1 {
		t.Fatalf("expected 1 author, got %d", len(authors))
	}
	if authors[0].Name != "J. R. R. Tolkien" {
		t.Errorf("expected normalized author name 'J. R. R. Tolkien', got %q", authors[0].Name)
	}
}

func TestCrossFolderCompanionFiles_RescanPreservesAndPreventsDuplicates(t *testing.T) {
	tempLib := t.TempDir()
	tempData := t.TempDir()
	ctx := context.Background()

	db, err := database.OpenSQLite(":memory:")
	if err != nil {
		t.Fatalf("creating db: %v", err)
	}
	defer db.Close()
	if err := database.RunMigrations(ctx, db); err != nil {
		t.Fatalf("run migrations: %v", err)
	}

	repo := repository.NewSQLiteStorageEngine(db)
	defer repo.Close()

	epubDir := filepath.Join(tempLib, "Brandon Sanderson", "The Way of Kings")
	audioDir := filepath.Join(tempLib, "Brandon Sanderson", "The Way of Kings (Audiobook)")
	if err := os.MkdirAll(epubDir, 0755); err != nil {
		t.Fatalf("mkdir epubDir: %v", err)
	}
	if err := os.MkdirAll(audioDir, 0755); err != nil {
		t.Fatalf("mkdir audioDir: %v", err)
	}

	epubPath := filepath.Join(epubDir, "The Way of Kings.epub")
	audioPath := filepath.Join(audioDir, "The Way of Kings.m4a")
	os.WriteFile(epubPath, createSampleEPUB("The Way of Kings", "Brandon Sanderson", "Fantasy", "Stormlight Archive", 1.0), 0644)
	os.WriteFile(audioPath, createSampleM4A("The Way of Kings", "Chapter 1", 1, 300), 0644)

	ingester := scanner.NewIngester(repo, tempLib, tempData)

	epubRelPath := filepath.Join("Brandon Sanderson", "The Way of Kings", "The Way of Kings.epub")
	audioRelPath := filepath.Join("Brandon Sanderson", "The Way of Kings (Audiobook)", "The Way of Kings.m4a")

	bEpub, _, err := ingester.SyncFile(ctx, epubPath, epubRelPath)
	if err != nil {
		t.Fatalf("ingest epub: %v", err)
	}
	bAudio, _, err := ingester.SyncFile(ctx, audioPath, audioRelPath)
	if err != nil {
		t.Fatalf("ingest audio: %v", err)
	}

	initialBooks, err := repo.ListBooks(ctx, repository.BookFilter{})
	if err != nil {
		t.Fatalf("list books: %v", err)
	}
	if len(initialBooks) != 2 {
		t.Fatalf("expected 2 books before merge, got %d", len(initialBooks))
	}

	audioFiles, err := repo.GetBookFilesByBookID(ctx, bAudio.ID)
	if err != nil {
		t.Fatalf("get audio book files: %v", err)
	}
	for _, af := range audioFiles {
		af.ID = ""
		af.BookID = bEpub.ID
	}
	if err := repo.CreateBookFiles(ctx, audioFiles); err != nil {
		t.Fatalf("create companion book files on epub: %v", err)
	}
	if err := repo.DeleteBook(ctx, bAudio.ID); err != nil {
		t.Fatalf("delete duplicate audio book: %v", err)
	}

	filesAfterMerge, err := repo.GetBookFilesByBookID(ctx, bEpub.ID)
	if err != nil {
		t.Fatalf("get book files after merge: %v", err)
	}
	if len(filesAfterMerge) != 3 {
		t.Fatalf("expected 3 book files after merge, got %d", len(filesAfterMerge))
	}

	booksAfterMerge, err := repo.ListBooks(ctx, repository.BookFilter{})
	if err != nil {
		t.Fatalf("list books after merge: %v", err)
	}
	if len(booksAfterMerge) != 1 {
		t.Fatalf("expected 1 book after merge, got %d", len(booksAfterMerge))
	}

	s := scanner.NewScanner(tempLib)
	discovered, err := s.Scan()
	if err != nil {
		t.Fatalf("scan error: %v", err)
	}
	if len(discovered) != 2 {
		t.Fatalf("expected 2 discovered files, got %d", len(discovered))
	}

	for _, f := range discovered {
		_, _, err := ingester.SyncFile(ctx, f.FullPath, f.RelativePath)
		if err != nil {
			t.Fatalf("sync file error on %s: %v", f.RelativePath, err)
		}
	}

	booksAfterRescan, err := repo.ListBooks(ctx, repository.BookFilter{})
	if err != nil {
		t.Fatalf("list books after rescan: %v", err)
	}
	if len(booksAfterRescan) != 1 {
		t.Fatalf("expected exactly 1 book after rescan, but duplicate book was created: %d books found", len(booksAfterRescan))
	}

	filesAfterRescan, err := repo.GetBookFilesByBookID(ctx, bEpub.ID)
	if err != nil {
		t.Fatalf("get book files after rescan: %v", err)
	}
	if len(filesAfterRescan) != 3 {
		t.Fatalf("expected 3 book files after rescan, got %d", len(filesAfterRescan))
	}

	foundCompanion := false
	for _, f := range filesAfterRescan {
		if f.FilePath == audioRelPath {
			foundCompanion = true
			break
		}
	}
	if !foundCompanion {
		t.Fatalf("companion file %s was dropped from book_files during rescan", audioRelPath)
	}
}

type fakePDFParser struct {
	results map[string]*pdf.ParseResult
	calls   int
}

func (f *fakePDFParser) ParseMetadataOnly(_ context.Context, pdfPath, coverOutPath string) (*pdf.ParseResult, error) {
	return f.ParseFull(context.Background(), pdfPath, coverOutPath)
}

func (f *fakePDFParser) ParseFull(_ context.Context, pdfPath, coverOutPath string) (*pdf.ParseResult, error) {
	f.calls++
	if coverOutPath != "" {
		// Write minimal valid JPEG header bytes
		_ = os.WriteFile(coverOutPath, []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10}, 0o644)
	}
	if res, ok := f.results[filepath.Base(pdfPath)]; ok {
		cp := *res
		cp.CoverRendered = coverOutPath != ""
		return &cp, nil
	}
	return &pdf.ParseResult{
		Title:           "Default PDF",
		Authors:         []string{"PDF Author"},
		PageCount:       12,
		TextLayerStatus: pdf.TextLayerFull,
		CoverRendered:   coverOutPath != "",
		Sections: []pdf.SectionResult{
			{
				Index: 1, Title: "Pages 1–12", StartPage: 1, EndPage: 12, Href: "page=1-12",
				Text:  "Sample PDF text content for indexing.",
				Pages: []pdf.PageText{{PageNumber: 1, Text: "Sample PDF text content for indexing."}},
			},
		},
	}, nil
}

func TestPDFIngestion_SidecarCleanPrecedencePromotionAndULIDStability(t *testing.T) {
	tempLib := t.TempDir()
	tempData := t.TempDir()
	ctx := context.Background()

	db, err := database.OpenSQLite(":memory:")
	if err != nil {
		t.Fatalf("creating db: %v", err)
	}
	defer db.Close()
	if err := database.RunMigrations(ctx, db); err != nil {
		t.Fatalf("run migrations: %v", err)
	}
	repo := repository.NewSQLiteStorageEngine(db)
	defer repo.Close()

	// 1. Standalone PDF: cover persisted in /data/covers, zero cover.* sidecars in /library, ULID preserved on rescan.
	bookDir := filepath.Join(tempLib, "Ada Lovelace", "Analytical Engine")
	if err := os.MkdirAll(bookDir, 0o755); err != nil {
		t.Fatal(err)
	}
	pdfPath := filepath.Join(bookDir, "Analytical Engine.pdf")
	if err := os.WriteFile(pdfPath, []byte("%PDF-1.4 standalone"), 0o644); err != nil {
		t.Fatal(err)
	}

	fp := &fakePDFParser{
		results: map[string]*pdf.ParseResult{
			"Analytical Engine.pdf": {
				Title:           "Analytical Engine",
				Authors:         []string{"Ada Lovelace"},
				PageCount:       24,
				TextLayerStatus: pdf.TextLayerFull,
				Sections: []pdf.SectionResult{
					{Index: 1, Title: "Notes A", StartPage: 1, EndPage: 20, Href: "page=1-20", Text: "First section body.", Pages: []pdf.PageText{{PageNumber: 1, Text: "First section body."}}},
					{Index: 2, Title: "Empty Scan", StartPage: 21, EndPage: 24, Href: "page=21-24", Text: "   "},
				},
			},
		},
	}

	ingester := scanner.NewIngester(repo, tempLib, tempData)
	ingester.SetPDFParser(fp)

	relPDF := filepath.Join("Ada Lovelace", "Analytical Engine", "Analytical Engine.pdf")
	book, status, err := ingester.SyncFile(ctx, pdfPath, relPDF)
	if err != nil || status != scanner.SyncStatusNew {
		t.Fatalf("SyncFile standalone PDF failed: status=%v err=%v", status, err)
	}
	if book.Layout != "pdf" || book.BookType != "ebook" {
		t.Fatalf("expected ebook/pdf, got %s/%s", book.BookType, book.Layout)
	}
	if book.CoverPath == nil || !strings.HasPrefix(*book.CoverPath, "covers/") {
		t.Fatalf("expected /data/covers path, got %v", book.CoverPath)
	}
	// Verify zero cover.* sidecars written in /library
	for _, cand := range []string{"cover.jpg", "cover.jpeg", "cover.png", "cover.webp"} {
		if _, err := os.Stat(filepath.Join(bookDir, cand)); !os.IsNotExist(err) {
			t.Fatalf("unexpected sidecar %s written in /library", cand)
		}
	}

	// Only non-empty PDF section inserted (1 chapter, not 2).
	chs, err := repo.GetChaptersByFormat(ctx, book.ID, "pdf")
	if err != nil || len(chs) != 1 {
		t.Fatalf("expected 1 non-empty pdf chapter, got %d (err=%v)", len(chs), err)
	}
	// Verify parsed only once on initial ingest.
	if fp.calls != 1 {
		t.Fatalf("expected single PDF parse on initial ingest, got %d", fp.calls)
	}

	// Rescan preserves book_files ULID without re-parsing.
	filesBefore, _ := repo.GetBookFilesByBookID(ctx, book.ID)
	if len(filesBefore) != 1 || filesBefore[0].PageCount == nil || *filesBefore[0].PageCount != 24 {
		t.Fatalf("unexpected initial book_files: %+v", filesBefore)
	}
	origFileID := filesBefore[0].ID

	_, status2, err := ingester.SyncFile(ctx, pdfPath, relPDF)
	if err != nil || status2 != scanner.SyncStatusUnchanged {
		t.Fatalf("expected unchanged on rescan, got %v err=%v", status2, err)
	}
	filesAfter, _ := repo.GetBookFilesByBookID(ctx, book.ID)
	if len(filesAfter) != 1 || filesAfter[0].ID != origFileID {
		t.Fatalf("book_files ULID mutated on rescan: before=%s after=%+v", origFileID, filesAfter)
	}
	if fp.calls != 1 {
		t.Fatalf("expected zero re-parses on unchanged rescan, got %d", fp.calls)
	}

	// 2. AttachReadalongAudio onto standalone PDF promotes to audiobook + keeps zero /library sidecars.
	audioBytes := createSampleM4A("Analytical Engine", "Chapter 1", 1, 180)
	promoted, _, err := ingester.AttachReadalongAudio(ctx, book, "Analytical Engine.m4b", bytes.NewReader(audioBytes), []string{"Ada Lovelace"}, nil, []byte{0xFF, 0xD8, 0xFF, 0xE0})
	if err != nil {
		t.Fatalf("AttachReadalongAudio onto PDF failed: %v", err)
	}
	if promoted.BookType != "audiobook" || promoted.Layout != "reflowable" {
		t.Fatalf("expected audiobook/reflowable after promotion, got %s/%s", promoted.BookType, promoted.Layout)
	}
	if _, err := os.Stat(filepath.Join(bookDir, "cover.jpg")); !os.IsNotExist(err) {
		t.Fatalf("AttachReadalongAudio wrote cover.jpg sidecar into /library for PDF-backed book")
	}

	// 3. Scanner.Scan() orders 01-Track.m4b BEFORE 00-Map.pdf (audiobook > pdf).
	dir2 := filepath.Join(tempLib, "Author Two", "Companion Test")
	if err := os.MkdirAll(dir2, 0o755); err != nil {
		t.Fatal(err)
	}
	_ = os.WriteFile(filepath.Join(dir2, "00-Map.pdf"), []byte("%PDF-1.4 map"), 0o644)
	_ = os.WriteFile(filepath.Join(dir2, "00-Appendix.pdf"), []byte("%PDF-1.4 app"), 0o644)
	_ = os.WriteFile(filepath.Join(dir2, "01-Track.m4b"), createSampleM4A("Companion Test", "Track 1", 1, 100), 0o644)

	s := scanner.NewScanner(tempLib)
	discovered, err := s.Scan()
	if err != nil {
		t.Fatalf("Scan failed: %v", err)
	}
	var dir2Files []scanner.DiscoveredFile
	for _, d := range discovered {
		if filepath.Dir(d.RelativePath) == filepath.Join("Author Two", "Companion Test") {
			dir2Files = append(dir2Files, d)
		}
	}
	if len(dir2Files) != 3 || dir2Files[0].FileType != "audiobook" {
		t.Fatalf("expected audiobook first in Companion Test dir, got %+v", dir2Files)
	}

	// Ingest dir2 -> audiobook primary + 2 companion PDFs with monotonic chapter_index (1, 2).
	for _, d := range dir2Files {
		if _, _, err := ingester.SyncFile(ctx, d.FullPath, d.RelativePath); err != nil {
			t.Fatalf("SyncFile %s failed: %v", d.RelativePath, err)
		}
	}
	compBook, err := repo.GetBookByDirectory(ctx, filepath.Join("Author Two", "Companion Test"))
	if err != nil || compBook.BookType != "audiobook" {
		t.Fatalf("expected audiobook primary for Companion Test, got %+v err=%v", compBook, err)
	}
	pdfChs, err := repo.GetChaptersByFormat(ctx, compBook.ID, "pdf")
	if err != nil || len(pdfChs) != 2 {
		t.Fatalf("expected 2 monotonic companion PDF chapters, got %d (err=%v)", len(pdfChs), err)
	}
	if pdfChs[0].ChapterIndex != 1 || pdfChs[1].ChapterIndex != 2 {
		t.Fatalf("expected monotonic chapter indices 1,2, got %d,%d", pdfChs[0].ChapterIndex, pdfChs[1].ChapterIndex)
	}

	// 4. Sibling cover.jpg in /library is reused in place without calling PDF page-1 renderer.
	dir3 := filepath.Join(tempLib, "Author Three", "Sibling Cover PDF")
	_ = os.MkdirAll(dir3, 0o755)
	_ = os.WriteFile(filepath.Join(dir3, "cover.jpg"), []byte{0xFF, 0xD8, 0xFF, 0xE0}, 0o644)
	sibPDF := filepath.Join(dir3, "Book.pdf")
	_ = os.WriteFile(sibPDF, []byte("%PDF-1.4 sibling"), 0o644)
	sibBook, _, err := ingester.SyncFile(ctx, sibPDF, filepath.Join("Author Three", "Sibling Cover PDF", "Book.pdf"))
	if err != nil {
		t.Fatalf("SyncFile sibling cover PDF failed: %v", err)
	}
	expectedSibCover := filepath.Join("Author Three", "Sibling Cover PDF", "cover.jpg")
	if sibBook.CoverPath == nil || *sibBook.CoverPath != expectedSibCover {
		t.Fatalf("expected sibling cover %q reused in place, got %v", expectedSibCover, sibBook.CoverPath)
	}
}


