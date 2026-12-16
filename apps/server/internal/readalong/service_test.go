package readalong

import (
	"archive/zip"
	"bytes"
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/shelfd/shelfd/internal/config"
	"github.com/shelfd/shelfd/internal/epub"
)

type stubTranscriber struct {
	name  string
	bySrc map[string][]TimedWord
	calls []string
}

func (s *stubTranscriber) Name() string { return s.name }

func (s *stubTranscriber) Transcribe(ctx context.Context, req TranscribeRequest) ([]TimedWord, error) {
	s.calls = append(s.calls, req.AudioPath)
	base := filepath.Base(req.AudioPath)
	if words, ok := s.bySrc[req.AudioPath]; ok {
		return words, nil
	}
	if words, ok := s.bySrc[base]; ok {
		return words, nil
	}
	for k, words := range s.bySrc {
		if strings.Contains(req.AudioPath, k) {
			return words, nil
		}
	}
	return s.bySrc["*"], nil
}

type syntheticEPUBOptions struct {
	Chapters []struct {
		ID           string
		Href         string
		XHTML        string
		MediaOverlay string
		SMILHref     string
		SMILXML      string
	}
	ExtraFiles map[string][]byte
	PrePaginated bool
}

func buildSyntheticEPUB(t *testing.T, epubPath string, opts syntheticEPUBOptions) {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)

	mh, err := zw.CreateHeader(&zip.FileHeader{Name: "mimetype", Method: zip.Store})
	if err != nil {
		t.Fatalf("creating mimetype: %v", err)
	}
	_, _ = mh.Write([]byte("application/epub+zip"))

	cw, _ := zw.Create("META-INF/container.xml")
	_, _ = cw.Write([]byte(`<?xml version="1.0" encoding="utf-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`))

	var manifestItems strings.Builder
	var spineItems strings.Builder
	for i, ch := range opts.Chapters {
		ovAttr := ""
		if ch.MediaOverlay != "" {
			ovAttr = fmt.Sprintf(` media-overlay="%s"`, ch.MediaOverlay)
		}
		manifestItems.WriteString(fmt.Sprintf(`    <item id="%s" href="%s" media-type="application/xhtml+xml"%s/>`+"\n", ch.ID, ch.Href, ovAttr))
		spineItems.WriteString(fmt.Sprintf(`    <itemref idref="%s"/>`+"\n", ch.ID))

		xw, _ := zw.Create("OEBPS/" + ch.Href)
		_, _ = xw.Write([]byte(ch.XHTML))

		if ch.MediaOverlay != "" && ch.SMILHref != "" {
			manifestItems.WriteString(fmt.Sprintf(`    <item id="%s" href="%s" media-type="application/smil+xml"/>`+"\n", ch.MediaOverlay, ch.SMILHref))
			sw, _ := zw.Create("OEBPS/" + ch.SMILHref)
			_, _ = sw.Write([]byte(ch.SMILXML))
		}
		_ = i
	}
	for relPath, data := range opts.ExtraFiles {
		mt := "application/octet-stream"
		switch strings.ToLower(filepath.Ext(relPath)) {
		case ".mp3":
			mt = "audio/mpeg"
		case ".wav":
			mt = "audio/wav"
		case ".m4a":
			mt = "audio/mp4"
		}
		manifestItems.WriteString(fmt.Sprintf(`    <item id="extra_%s" href="%s" media-type="%s"/>`+"\n", strings.ReplaceAll(relPath, "/", "_"), relPath, mt))
		ew, _ := zw.Create("OEBPS/" + relPath)
		_, _ = ew.Write(data)
	}

	layoutMeta := ""
	if opts.PrePaginated {
		layoutMeta = `    <meta property="rendition:layout">pre-paginated</meta>` + "\n"
	}

	opf := fmt.Sprintf(`<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="uid" version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">book-test-1</dc:identifier>
    <dc:title>Test Story</dc:title>
    <dc:creator>Test Author</dc:creator>
    <dc:language>en</dc:language>
%s  </metadata>
  <manifest>
%s  </manifest>
  <spine>
%s  </spine>
</package>`, layoutMeta, manifestItems.String(), spineItems.String())

	ow, _ := zw.Create("OEBPS/content.opf")
	_, _ = ow.Write([]byte(opf))

	if err := zw.Close(); err != nil {
		t.Fatalf("closing epub zip: %v", err)
	}
	if err := os.WriteFile(epubPath, buf.Bytes(), 0644); err != nil {
		t.Fatalf("writing epub file: %v", err)
	}
}

func TestService_RegenerateEmbeddedEPUB_CreatesBackupAndRepairsBrokenSMIL(t *testing.T) {
	root := t.TempDir()
	libDir := filepath.Join(root, "library")
	dataDir := filepath.Join(root, "data")
	_ = os.MkdirAll(libDir, 0755)
	_ = os.MkdirAll(dataDir, 0755)

	wavTmp := filepath.Join(root, "story.wav")
	writeTest16kMonoWAV(t, wavTmp, 4.0)
	wavBytes, _ := os.ReadFile(wavTmp)

	epubPath := filepath.Join(libDir, "story.epub")
	buildSyntheticEPUB(t, epubPath, syntheticEPUBOptions{
		PrePaginated: true,
		Chapters: []struct {
			ID           string
			Href         string
			XHTML        string
			MediaOverlay string
			SMILHref     string
			SMILXML      string
		}{
			{
				ID:           "cover",
				Href:         "text/cover.xhtml",
				XHTML:        `<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Cover</title></head><body><div>Title Cover</div></body></html>`,
				MediaOverlay: "cov_ov",
				SMILHref:     "smil/cover.smil",
				SMILXML:      `file is protected`, // broken placeholder SMIL
			},
			{
				ID:    "p1",
				Href:  "text/p1.xhtml",
				XHTML: `<html xmlns="http://www.w3.org/1999/xhtml"><head><title>P1</title></head><body><p>Once upon a time</p></body></html>`,
			},
		},
		ExtraFiles: map[string][]byte{
			"audio/story.wav": wavBytes,
		},
	})

	origBytes, _ := os.ReadFile(epubPath)

	tr := &stubTranscriber{
		name: "stub",
		bySrc: map[string][]TimedWord{
			"*": {
				{Text: "Once", Begin: 0.50, End: 0.90},
				{Text: "upon", Begin: 0.90, End: 1.30},
				{Text: "a", Begin: 1.30, End: 1.50},
				{Text: "time", Begin: 1.50, End: 2.10},
			},
		},
	}

	svc := NewServiceWithTranscriber(tr, config.AIConfig{}, dataDir, nil)
	res, err := svc.RegenerateBook(context.Background(), RegenerateOptions{
		BookID:   "book-123",
		EPUBPath: epubPath,
	})
	if err != nil {
		t.Fatalf("RegenerateBook failed: %v", err)
	}
	if res.MatchedWords != 4 || res.SegmentCount != 4 || res.TrackCount != 1 {
		t.Fatalf("unexpected result stats: %+v", res)
	}

	// Backup exists in <dataDir>/backups/readalong/book-123.orig.epub with original pre-edit bytes
	wantBackup := filepath.Join(dataDir, "backups", "readalong", "book-123.orig.epub")
	if res.BackupPath != wantBackup {
		t.Errorf("expected BackupPath %q, got %q", wantBackup, res.BackupPath)
	}
	gotBackupBytes, err := os.ReadFile(wantBackup)
	if err != nil || !bytes.Equal(gotBackupBytes, origBytes) {
		t.Errorf("backup bytes mismatch or missing: err=%v", err)
	}

	// Verify NO stray files created in libraryDir alongside epubPath
	entries, _ := os.ReadDir(libDir)
	if len(entries) != 1 || entries[0].Name() != "story.epub" {
		t.Errorf("library directory must stay clean (Audiobookshelf rule); got entries: %+v", entries)
	}

	// Verify updated EPUB parses cleanly and has repaired overlays
	r, err := epub.Open(epubPath)
	if err != nil {
		t.Fatalf("epub.Open updated: %v", err)
	}
	defer r.Close()

	manifest, err := r.ExtractMediaOverlays()
	if err != nil {
		t.Fatalf("ExtractMediaOverlays: %v", err)
	}
	if !manifest.HasMediaOverlays || len(manifest.Segments) != 4 {
		t.Fatalf("expected 4 repaired segments, got has=%v len=%d", manifest.HasMediaOverlays, len(manifest.Segments))
	}
	if manifest.Segments[0].ChapterIndex != 2 || manifest.Segments[0].Text != "Once" {
		t.Errorf("expected first segment on chapter 2 'Once', got %+v", manifest.Segments[0])
	}

	// Re-run should keep ORIGINAL backup intact (never overwrite .orig.epub with modified epub)
	if _, err := svc.RegenerateBook(context.Background(), RegenerateOptions{
		BookID:   "book-123",
		EPUBPath: epubPath,
	}); err != nil {
		t.Fatalf("second RegenerateBook failed: %v", err)
	}
	gotBackupBytes2, _ := os.ReadFile(wantBackup)
	if !bytes.Equal(gotBackupBytes2, origBytes) {
		t.Errorf("second RegenerateBook overwrote original .orig.epub backup")
	}
}

func TestService_RegenerateExternalMultiTrackAudio_StaysExternal(t *testing.T) {
	root := t.TempDir()
	libDir := filepath.Join(root, "library")
	dataDir := filepath.Join(root, "data")
	_ = os.MkdirAll(libDir, 0755)
	_ = os.MkdirAll(dataDir, 0755)

	epubPath := filepath.Join(libDir, "novel.epub")
	buildSyntheticEPUB(t, epubPath, syntheticEPUBOptions{
		Chapters: []struct {
			ID           string
			Href         string
			XHTML        string
			MediaOverlay string
			SMILHref     string
			SMILXML      string
		}{
			{
				ID:    "ch1",
				Href:  "text/ch1.xhtml",
				XHTML: `<html xmlns="http://www.w3.org/1999/xhtml"><head><title>1</title></head><body><p>Alpha beta gamma delta</p></body></html>`,
			},
		},
	})

	t1 := filepath.Join(libDir, "part1.wav")
	t2 := filepath.Join(libDir, "part2.wav")
	writeTest16kMonoWAV(t, t1, 2.0) // exactly 2.0s
	writeTest16kMonoWAV(t, t2, 3.0) // starts at 2.0s on combined global timeline

	tr := &stubTranscriber{
		name: "stub",
		bySrc: map[string][]TimedWord{
			"part1.wav": {
				{Text: "Alpha", Begin: 0.2, End: 0.8},
				{Text: "beta", Begin: 0.8, End: 1.4},
			},
			"part2.wav": {
				{Text: "gamma", Begin: 0.1, End: 0.9},
				{Text: "delta", Begin: 0.9, End: 1.8},
			},
		},
	}

	svc := NewServiceWithTranscriber(tr, config.AIConfig{}, dataDir, nil)
	res, err := svc.RegenerateBook(context.Background(), RegenerateOptions{
		BookID:   "ext-book",
		EPUBPath: epubPath,
		ExternalAudio: []AudioTrackInput{
			{FilePath: t1, LogicalPath: "part1.wav"},
			{FilePath: t2, LogicalPath: "part2.wav"},
		},
	})
	if err != nil {
		t.Fatalf("RegenerateBook external audio failed: %v", err)
	}
	if res.TrackCount != 2 || res.SegmentCount != 4 {
		t.Fatalf("unexpected result: %+v", res)
	}

	// Ensure external audio was NOT copied into the EPUB zip
	zr, err := zip.OpenReader(epubPath)
	if err != nil {
		t.Fatalf("zip.OpenReader: %v", err)
	}
	for _, f := range zr.File {
		if strings.HasSuffix(strings.ToLower(f.Name), ".wav") {
			t.Errorf("external audio %q must not be embedded into EPUB archive", f.Name)
		}
	}
	zr.Close()

	// Verify ExtractMediaOverlays preserves exact global offset for track 2 (0.1 + 2.0 = 2.1s)
	r, err := epub.Open(epubPath)
	if err != nil {
		t.Fatalf("epub.Open: %v", err)
	}
	defer r.Close()

	manifest, err := r.ExtractMediaOverlays()
	if err != nil {
		t.Fatalf("ExtractMediaOverlays: %v", err)
	}
	if len(manifest.Segments) != 4 {
		t.Fatalf("expected 4 segments, got %d", len(manifest.Segments))
	}
	if manifest.Segments[2].Text != "gamma" || manifest.Segments[2].GlobalBegin < 2.09 || manifest.Segments[2].GlobalBegin > 2.11 {
		t.Errorf("expected 'gamma' at global offset ~2.1s, got %+v", manifest.Segments[2])
	}
}

func TestService_RegenerateMultiTrackEmbedded_PerTrackSMIL(t *testing.T) {
	root := t.TempDir()
	libDir := filepath.Join(root, "library")
	dataDir := filepath.Join(root, "data")
	_ = os.MkdirAll(libDir, 0755)
	_ = os.MkdirAll(dataDir, 0755)

	wav1 := filepath.Join(root, "c1.wav")
	wav2 := filepath.Join(root, "c2.wav")
	writeTest16kMonoWAV(t, wav1, 5.0)
	writeTest16kMonoWAV(t, wav2, 4.0)
	b1, _ := os.ReadFile(wav1)
	b2, _ := os.ReadFile(wav2)

	epubPath := filepath.Join(libDir, "multi.epub")
	buildSyntheticEPUB(t, epubPath, syntheticEPUBOptions{
		Chapters: []struct {
			ID           string
			Href         string
			XHTML        string
			MediaOverlay string
			SMILHref     string
			SMILXML      string
		}{
			{
				ID:    "ch1",
				Href:  "text/ch1.xhtml",
				XHTML: `<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch1</title></head><body><p id="c1p">First chapter</p></body></html>`,
				MediaOverlay: "ov1",
				SMILHref:     "smil/ch1.smil",
				SMILXML: `<?xml version="1.0" encoding="utf-8"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0"><body><par id="p1"><text src="../text/ch1.xhtml#c1p"/><audio src="../audio/track1.wav" clipBegin="0:00:00.000" clipEnd="0:00:02.000"/></par></body></smil>`,
			},
			{
				ID:    "ch2",
				Href:  "text/ch2.xhtml",
				XHTML: `<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch2</title></head><body><p id="c2p">Second chapter</p></body></html>`,
				MediaOverlay: "ov2",
				SMILHref:     "smil/ch2.smil",
				SMILXML: `<?xml version="1.0" encoding="utf-8"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0"><body><par id="p1"><text src="../text/ch2.xhtml#c2p"/><audio src="../audio/track2.wav" clipBegin="0:00:00.000" clipEnd="0:00:02.000"/></par></body></smil>`,
			},
		},
		ExtraFiles: map[string][]byte{
			"audio/track1.wav": b1,
			"audio/track2.wav": b2,
		},
	})

	tr := &stubTranscriber{
		name: "stub",
		bySrc: map[string][]TimedWord{
			"track_001.wav": {
				{Text: "First", Begin: 0.2, End: 0.7},
				{Text: "chapter", Begin: 0.7, End: 1.4},
			},
			"track_002.wav": {
				{Text: "Second", Begin: 0.3, End: 0.9},
				{Text: "chapter", Begin: 0.9, End: 1.6},
			},
		},
	}

	svc := NewServiceWithTranscriber(tr, config.AIConfig{}, dataDir, nil)
	res, err := svc.RegenerateBook(context.Background(), RegenerateOptions{
		BookID:   "multi-book",
		EPUBPath: epubPath,
	})
	if err != nil {
		t.Fatalf("RegenerateBook multi-track failed: %v", err)
	}
	if res.TrackCount != 2 || res.MatchedWords != 4 {
		t.Fatalf("unexpected result: %+v", res)
	}

	r, err := epub.Open(epubPath)
	if err != nil {
		t.Fatalf("epub.Open: %v", err)
	}
	defer r.Close()

	manifest, err := r.ExtractMediaOverlays()
	if err != nil {
		t.Fatalf("ExtractMediaOverlays: %v", err)
	}
	if len(manifest.Segments) != 4 {
		t.Fatalf("expected 4 segments, got %d", len(manifest.Segments))
	}
	// Track 1 is 5.0s long via OverlayDurationSeconds, so ch2 word "Second" (clipBegin=0.3s) has GlobalBegin=5.3s!
	if manifest.Segments[2].Text != "Second" || manifest.Segments[2].GlobalBegin < 5.29 || manifest.Segments[2].GlobalBegin > 5.31 {
		t.Errorf("expected chapter 2 'Second' shifted by full track1 duration 5.0s -> 5.3s, got %+v", manifest.Segments[2])
	}
}
