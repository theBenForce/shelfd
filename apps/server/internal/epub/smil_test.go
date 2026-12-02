package epub_test

import (
	"archive/zip"
	"bytes"
	"encoding/binary"
	"math"
	"strings"
	"testing"

	"github.com/shelfd/shelfd/internal/epub"
)

func TestParseSMILClock(t *testing.T) {
	tests := []struct {
		input   string
		want    float64
		wantErr bool
	}{
		{"0:00:00", 0.0, false},
		{"0:00:14.200", 14.2, false},
		{"01:02:03.5", 3723.5, false},
		{"02:03.25", 123.25, false},
		{"00:05", 5.0, false},
		{"12.345s", 12.345, false},
		{"500ms", 0.5, false},
		{"2.5min", 150.0, false},
		{"1.5h", 5400.0, false},
		{"npt=8.75s", 8.75, false},
		{"42.125", 42.125, false},
		{"", 0, true},
		{"invalid", 0, true},
		{"-5s", 0, true},
	}

	for _, tc := range tests {
		got, err := epub.ParseSMILClock(tc.input)
		if tc.wantErr {
			if err == nil {
				t.Errorf("ParseSMILClock(%q) expected error, got %v", tc.input, got)
			}
			continue
		}
		if err != nil {
			t.Errorf("ParseSMILClock(%q) unexpected error: %v", tc.input, err)
			continue
		}
		if math.Abs(got-tc.want) > 1e-4 {
			t.Errorf("ParseSMILClock(%q) = %v, want %v", tc.input, got, tc.want)
		}
	}
}

func TestParseSMIL_DocumentOrderAndNestedSeq(t *testing.T) {
	smilXML := []byte(`<?xml version="1.0" encoding="UTF-8"?>
<smil xmlns="http://www.w3.org/ns/SMIL" xmlns:epub="http://www.idpf.org/2007/ops" version="3.0">
  <body epub:textref="../xhtml/page01.xhtml" epub:type="bodymatter chapter">
    <par id="par1">
      <text src="../xhtml/page01.xhtml#w1"/>
      <audio src="../audio/part01.mp3" clipBegin="0:00:00.000" clipEnd="0:00:01.250"/>
    </par>
    <seq id="seq1" epub:textref="../xhtml/page01.xhtml#sec1" epub:type="section">
      <par id="par2">
        <text src="../xhtml/page01.xhtml#w2"/>
        <audio src="../audio/part01.mp3" clipBegin="1.25s" clipEnd="2.75s"/>
      </par>
    </seq>
    <par id="par3" epub:type="pagebreak">
      <text src="../xhtml/page01.xhtml#w3"/>
      <audio src="../audio/part01.mp3" clipBegin="2750ms" clipEnd="00:04.500"/>
    </par>
  </body>
</smil>`)

	pars, err := epub.ParseSMIL(smilXML)
	if err != nil {
		t.Fatalf("ParseSMIL failed: %v", err)
	}
	if len(pars) != 3 {
		t.Fatalf("expected 3 pars, got %d", len(pars))
	}

	if pars[0].ID != "par1" || pars[0].TextSrc != "../xhtml/page01.xhtml#w1" || pars[0].ClipBegin != 0 || pars[0].ClipEnd != 1.25 {
		t.Errorf("unexpected par[0]: %+v", pars[0])
	}
	if pars[1].ID != "par2" || pars[1].EPUBType != "section" || pars[1].ClipBegin != 1.25 || pars[1].ClipEnd != 2.75 {
		t.Errorf("unexpected par[1]: %+v", pars[1])
	}
	if pars[2].ID != "par3" || pars[2].EPUBType != "pagebreak" || pars[2].ClipBegin != 2.75 || pars[2].ClipEnd != 4.5 {
		t.Errorf("unexpected par[2]: %+v", pars[2])
	}
}

func TestExtractMediaOverlays_EPUB3ReadAlong(t *testing.T) {
	files := map[string][]byte{
		"META-INF/container.xml": []byte(`<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`),
		"OEBPS/content.opf": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">urn:isbn:9780000000001</dc:identifier>
    <dc:title>Four Silly Skeletons</dc:title>
    <dc:creator>Mark Sperring</dc:creator>
    <meta property="rendition:layout">pre-paginated</meta>
    <meta property="media:active-class">readaloud-word-active</meta>
    <meta property="media:playback-active-class">readaloud-playing</meta>
    <meta property="media:narrator">Jane Reader</meta>
    <meta property="media:duration" refines="#ov1">0:00:05.000</meta>
    <meta property="media:duration" refines="#ov2">0:00:06.000</meta>
    <meta property="media:duration">0:00:11.000</meta>
  </metadata>
  <manifest>
    <item id="p1" href="xhtml/page01.xhtml" media-type="application/xhtml+xml" media-overlay="ov1"/>
    <item id="p2" href="xhtml/page02.xhtml" media-type="application/xhtml+xml" media-overlay="ov2"/>
    <item id="ov1" href="smil/page01.smil" media-type="application/smil+xml"/>
    <item id="ov2" href="smil/page02.smil" media-type="application/smil+xml"/>
  </manifest>
  <spine>
    <itemref idref="p1"/>
    <itemref idref="p2"/>
  </spine>
</package>`),
		"OEBPS/xhtml/page01.xhtml": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><meta name="viewport" content="width=600, height=800"/></head>
<body>
  <p><span id="w1">Four</span> <span id="w2">silly</span> <span id="w3">skeletons</span></p>
</body>
</html>`),
		"OEBPS/xhtml/page02.xhtml": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><meta name="viewport" content="width=600, height=800"/></head>
<body>
  <p><span id="p2_w1">dancing</span> <span id="p2_w2">in</span> <span id="p2_w3">the</span> <span id="p2_w4">dark!</span></p>
</body>
</html>`),
		"OEBPS/smil/page01.smil": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0">
  <body>
    <par id="s1"><text src="../xhtml/page01.xhtml#w1"/><audio src="../audio/track1.mp3" clipBegin="0:00:00.000" clipEnd="0:00:01.200"/></par>
    <par id="s2"><text src="../xhtml/page01.xhtml#w2"/><audio src="../audio/track1.mp3" clipBegin="0:00:01.200" clipEnd="0:00:02.500"/></par>
    <par id="s3"><text src="../xhtml/page01.xhtml#w3"/><audio src="../audio/track1.mp3" clipBegin="0:00:02.500" clipEnd="0:00:04.800"/></par>
  </body>
</smil>`),
		"OEBPS/smil/page02.smil": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0">
  <body>
    <par id="s4"><text src="../xhtml/page02.xhtml#p2_w1"/><audio src="../audio/track2.mp3" clipBegin="0:00:00.000" clipEnd="0:00:02.000"/></par>
    <par id="s5"><text src="../xhtml/page02.xhtml#p2_w2"/><audio src="../audio/track2.mp3" clipBegin="0:00:02.000" clipEnd="0:00:03.000"/></par>
    <par id="s6"><text src="../xhtml/page02.xhtml#p2_w3"/><audio src="../audio/track2.mp3" clipBegin="0:00:03.000" clipEnd="0:00:04.000"/></par>
    <par id="s7"><text src="../xhtml/page02.xhtml#p2_w4"/><audio src="../audio/track2.mp3" clipBegin="0:00:04.000" clipEnd="0:00:06.000"/></par>
  </body>
</smil>`),
	}

	epubBytes := createTestEPUB(files)
	zr, err := zip.NewReader(bytes.NewReader(epubBytes), int64(len(epubBytes)))
	if err != nil {
		t.Fatalf("zip.NewReader: %v", err)
	}
	reader, err := epub.NewReader(zr)
	if err != nil {
		t.Fatalf("NewReader failed: %v", err)
	}
	defer reader.Close()

	parsedBook, err := reader.ParseBook()
	if err != nil {
		t.Fatalf("ParseBook failed: %v", err)
	}
	if !parsedBook.HasMediaOverlays {
		t.Errorf("expected HasMediaOverlays = true")
	}
	if parsedBook.MediaActiveClass != "readaloud-word-active" {
		t.Errorf("expected MediaActiveClass 'readaloud-word-active', got %q", parsedBook.MediaActiveClass)
	}
	if parsedBook.MediaPlaybackActiveClass != "readaloud-playing" {
		t.Errorf("expected MediaPlaybackActiveClass 'readaloud-playing', got %q", parsedBook.MediaPlaybackActiveClass)
	}
	if parsedBook.MediaNarrator != "Jane Reader" {
		t.Errorf("expected MediaNarrator 'Jane Reader', got %q", parsedBook.MediaNarrator)
	}
	if parsedBook.MediaDurationSeconds == nil || math.Abs(*parsedBook.MediaDurationSeconds-11.0) > 1e-4 {
		t.Errorf("expected MediaDurationSeconds = 11.0, got %v", parsedBook.MediaDurationSeconds)
	}

	manifest, err := reader.ExtractMediaOverlays()
	if err != nil {
		t.Fatalf("ExtractMediaOverlays failed: %v", err)
	}
	if !manifest.HasMediaOverlays {
		t.Fatalf("expected manifest.HasMediaOverlays = true")
	}
	if len(manifest.Segments) != 7 {
		t.Fatalf("expected 7 overlay segments, got %d", len(manifest.Segments))
	}

	// Verify first segment on Page 1
	seg0 := manifest.Segments[0]
	if seg0.ChapterIndex != 1 || seg0.FragmentID != "w1" || seg0.Text != "Four" || seg0.GlobalBegin != 0 || seg0.GlobalEnd != 1.2 {
		t.Errorf("unexpected seg[0]: %+v", seg0)
	}

	// Verify fourth segment (first word on Page 2): since track1 had refined duration 5.0s,
	// track2's global offset starts at 5.0s!
	seg3 := manifest.Segments[3]
	if seg3.ChapterIndex != 2 || seg3.FragmentID != "p2_w1" || seg3.Text != "dancing" {
		t.Errorf("unexpected seg[3]: %+v", seg3)
	}
	if math.Abs(seg3.GlobalBegin-5.0) > 1e-4 || math.Abs(seg3.GlobalEnd-7.0) > 1e-4 {
		t.Errorf("expected seg[3] global [5.0, 7.0], got [%v, %v]", seg3.GlobalBegin, seg3.GlobalEnd)
	}

	// Verify RewritePageHTML injects readalong highlight bridge with chapterHref scoping
	w := 600
	h := 800
	rewritten := epub.RewritePageHTML(string(files["OEBPS/xhtml/page01.xhtml"]), "book-123", "OEBPS/xhtml/page01.xhtml", &w, &h)
	if !strings.Contains(rewritten, "shelfd:readalong-highlight") || !strings.Contains(rewritten, "__shelfdHighlightReadalong") {
		t.Errorf("expected RewritePageHTML to inject readalong highlight bridge")
	}
	if !strings.Contains(rewritten, "d.chapterHref") || !strings.Contains(rewritten, "incomingHref !== normCurrentHref") {
		t.Errorf("expected RewritePageHTML bridge to scope highlights by chapterHref")
	}
}

func TestParseSMILClock_ExtendedFormats(t *testing.T) {
	tests := []struct {
		input string
		want  float64
	}{
		{"0:01:05.5s", 65.5},
		{"1:05.25s", 65.25},
		{"0:01:05,5", 65.5},
		{"01:05,25", 65.25},
	}
	for _, tc := range tests {
		got, err := epub.ParseSMILClock(tc.input)
		if err != nil {
			t.Errorf("ParseSMILClock(%q) unexpected error: %v", tc.input, err)
			continue
		}
		if math.Abs(got-tc.want) > 1e-4 {
			t.Errorf("ParseSMILClock(%q) = %v, want %v", tc.input, got, tc.want)
		}
	}
}

func TestExtractMediaOverlays_MultiTrackLeadingSilenceSharedOverlayAndOmittedClipEnd(t *testing.T) {
	files := map[string][]byte{
		"META-INF/container.xml": []byte(`<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`),
		"OEBPS/content.opf": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">urn:isbn:9780000000002</dc:identifier>
    <dc:title>Longer Read-Along</dc:title>
    <dc:creator>Test Author</dc:creator>
    <meta property="rendition:layout">pre-paginated</meta>
    <meta property="media:duration" refines="#ov1">0:00:02.000</meta>
    <meta property="media:duration" refines="#ov2">0:00:08.000</meta>
  </metadata>
  <manifest>
    <item id="p1" href="xhtml/page01.xhtml" media-type="application/xhtml+xml" media-overlay="ov1"/>
    <item id="p2" href="xhtml/page02.xhtml" media-type="application/xhtml+xml" media-overlay="ov2"/>
    <item id="p3" href="xhtml/page03.xhtml" media-type="application/xhtml+xml" media-overlay="ov2"/>
    <item id="ov1" href="smil/page01.smil" media-type="application/smil+xml"/>
    <item id="ov2" href="smil/page02.smil" media-type="application/smil+xml"/>
  </manifest>
  <spine>
    <itemref idref="p1"/>
    <itemref idref="p2"/>
    <itemref idref="p3"/>
  </spine>
</package>`),
		"OEBPS/xhtml/page01.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p><span id="w1">Title</span></p></body></html>`),
		"OEBPS/xhtml/page02.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p><span id="w2">Chapter</span> <span id="w3">one</span></p></body></html>`),
		"OEBPS/xhtml/page03.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p><span id="w4">End</span></p></body></html>`),
		// Track 1 ends at 1.2s (refined duration 2.0s).
		"OEBPS/smil/page01.smil": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0">
  <body>
    <par id="s1"><text src="../xhtml/page01.xhtml#w1"/><audio src="../audio/track1.mp3" clipBegin="0.0s" clipEnd="1.2s"/></par>
  </body>
</smil>`),
		// Track 2 starts with 2.5s of intro music before the first word (clipBegin 2.5s > track 1 maxEnd 1.2s).
		// Also omits clipEnd on s2 (should infer from s3's clipBegin = 4.0s) and s4 (should infer from ov2 duration = 8.0s).
		"OEBPS/smil/page02.smil": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0">
  <body>
    <par id="s2"><text src="../xhtml/page02.xhtml#w2"/><audio src="../audio/track2.mp3" clipBegin="2.5s"/></par>
    <par id="s3"><text src="../xhtml/page02.xhtml#w3"/><audio src="../audio/track2.mp3" clipBegin="4.0s" clipEnd="5.5s"/></par>
    <par id="s4"><text src="../xhtml/page03.xhtml#w4"/><audio src="../audio/track2.mp3" clipBegin="5.5s"/></par>
  </body>
</smil>`),
	}

	epubBytes := createTestEPUB(files)
	zr, err := zip.NewReader(bytes.NewReader(epubBytes), int64(len(epubBytes)))
	if err != nil {
		t.Fatalf("zip.NewReader: %v", err)
	}
	reader, err := epub.NewReader(zr)
	if err != nil {
		t.Fatalf("NewReader failed: %v", err)
	}
	defer reader.Close()

	manifest, err := reader.ExtractMediaOverlays()
	if err != nil {
		t.Fatalf("ExtractMediaOverlays failed: %v", err)
	}

	// Shared overlay ov2 referenced by both p2 and p3 must NOT duplicate segments.
	if len(manifest.Segments) != 4 {
		t.Fatalf("expected 4 deduplicated segments, got %d", len(manifest.Segments))
	}

	// Track 2 offset must advance by track 1's 2.0s duration even though clipBegin (2.5s) > track 1 maxEnd (1.2s).
	seg1 := manifest.Segments[1]
	if math.Abs(seg1.GlobalBegin-4.5) > 1e-4 || math.Abs(seg1.GlobalEnd-6.0) > 1e-4 {
		t.Errorf("expected seg[1] global [4.5, 6.0], got [%v, %v]", seg1.GlobalBegin, seg1.GlobalEnd)
	}

	// Omitted clipEnd on final par must infer from ov2's 8.0s refined duration (globalEnd = 2.0 + 8.0 = 10.0).
	seg3 := manifest.Segments[3]
	if math.Abs(seg3.GlobalBegin-7.5) > 1e-4 || math.Abs(seg3.GlobalEnd-10.0) > 1e-4 {
		t.Errorf("expected seg[3] global [7.5, 10.0], got [%v, %v]", seg3.GlobalBegin, seg3.GlobalEnd)
	}
}

func writeMP4Box(buf *bytes.Buffer, boxType string, payload []byte) {
	var header [8]byte
	binary.BigEndian.PutUint32(header[0:4], uint32(8+len(payload)))
	copy(header[4:8], boxType)
	buf.Write(header[:])
	buf.Write(payload)
}

func buildMinimalM4A(durationSeconds float64) []byte {
	var buf bytes.Buffer
	writeMP4Box(&buf, "ftyp", []byte("M4A \x00\x00\x02\x00isomiso2"))

	mvhd := make([]byte, 100)
	mvhd[0] = 0
	binary.BigEndian.PutUint32(mvhd[12:16], 1000)
	binary.BigEndian.PutUint32(mvhd[16:20], uint32(math.Round(durationSeconds*1000)))

	var moov bytes.Buffer
	writeMP4Box(&moov, "mvhd", mvhd)
	writeMP4Box(&buf, "moov", moov.Bytes())
	return buf.Bytes()
}

func openTestEPUBReader(t *testing.T, files map[string][]byte) *epub.Reader {
	t.Helper()
	epubBytes := createTestEPUB(files)
	zr, err := zip.NewReader(bytes.NewReader(epubBytes), int64(len(epubBytes)))
	if err != nil {
		t.Fatalf("zip.NewReader: %v", err)
	}
	reader, err := epub.NewReader(zr)
	if err != nil {
		t.Fatalf("NewReader failed: %v", err)
	}
	t.Cleanup(func() { reader.Close() })
	return reader
}

func TestExtractMediaOverlays_PartialCorruptedSMIL_OPFDurationsNoAudio(t *testing.T) {
	files := map[string][]byte{
		"META-INF/container.xml": []byte(`<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`),
		"OEBPS/content.opf": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">urn:isbn:9780000000010</dc:identifier>
    <dc:title>Stripped Read-Along</dc:title>
    <dc:creator>Test Author</dc:creator>
    <meta property="rendition:layout">pre-paginated</meta>
    <meta property="media:duration" refines="#ov1">0:00:04.000</meta>
    <meta property="media:duration" refines="#ov2">0:00:06.000</meta>
    <meta property="media:duration" refines="#ov3">0:00:04.000</meta>
    <meta property="media:duration" refines="#ov4">0:00:06.000</meta>
    <meta property="media:duration" refines="#ov5">0:00:05.000</meta>
  </metadata>
  <manifest>
    <item id="p1" href="xhtml/page01.xhtml" media-type="application/xhtml+xml" media-overlay="ov1"/>
    <item id="p2" href="xhtml/page02.xhtml" media-type="application/xhtml+xml" media-overlay="ov2"/>
    <item id="p3" href="xhtml/page03.xhtml" media-type="application/xhtml+xml" media-overlay="ov3"/>
    <item id="p4" href="xhtml/page04.xhtml" media-type="application/xhtml+xml" media-overlay="ov4"/>
    <item id="p5" href="xhtml/page05.xhtml" media-type="application/xhtml+xml" media-overlay="ov5"/>
    <item id="ov1" href="smil/page01.smil" media-type="application/smil+xml"/>
    <item id="ov2" href="smil/page02.smil" media-type="application/smil+xml"/>
    <item id="ov3" href="smil/page03.smil" media-type="application/smil+xml"/>
    <item id="ov4" href="smil/page04.smil" media-type="application/smil+xml"/>
    <item id="ov5" href="smil/page05.smil" media-type="application/smil+xml"/>
  </manifest>
  <spine>
    <itemref idref="p1"/>
    <itemref idref="p2"/>
    <itemref idref="p3"/>
    <itemref idref="p4"/>
    <itemref idref="p5"/>
  </spine>
</package>`),
		"OEBPS/xhtml/page01.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p><span id="w1">Hello</span> <span id="w2">world</span></p></body></html>`),
		"OEBPS/xhtml/page02.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p><span id="w3">Page</span> <span id="w4">two</span></p></body></html>`),
		"OEBPS/xhtml/page03.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p>Page three text</p></body></html>`),
		"OEBPS/xhtml/page04.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p>Page four text</p></body></html>`),
		"OEBPS/xhtml/page05.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p>Page five text</p></body></html>`),
		"OEBPS/smil/page01.smil": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0">
  <body>
    <par id="s1"><text src="../xhtml/page01.xhtml#w1"/><audio src="../audio/book.m4a" clipBegin="0.0s" clipEnd="2.0s"/></par>
    <par id="s2"><text src="../xhtml/page01.xhtml#w2"/><audio src="../audio/book.m4a" clipBegin="2.0s" clipEnd="4.0s"/></par>
  </body>
</smil>`),
		"OEBPS/smil/page02.smil": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0">
  <body>
    <par id="s3"><text src="../xhtml/page02.xhtml#w3"/><audio src="../audio/book.m4a" clipBegin="4.0s" clipEnd="7.0s"/></par>
    <par id="s4"><text src="../xhtml/page02.xhtml#w4"/><audio src="../audio/book.m4a" clipBegin="7.0s" clipEnd="10.0s"/></par>
  </body>
</smil>`),
		"OEBPS/smil/page03.smil": []byte(`file is protected`),
		"OEBPS/smil/page04.smil": []byte(`file is protected`),
		"OEBPS/smil/page05.smil": []byte(`file is protected`),
	}

	reader := openTestEPUBReader(t, files)
	manifest, err := reader.ExtractMediaOverlays()
	if err != nil {
		t.Fatalf("ExtractMediaOverlays failed: %v", err)
	}
	if !manifest.HasMediaOverlays {
		t.Fatalf("expected HasMediaOverlays = true")
	}
	if len(manifest.Segments) != 7 {
		t.Fatalf("expected 7 segments (4 valid words + 3 fallback pages), got %d", len(manifest.Segments))
	}

	for i := 0; i < 4; i++ {
		if manifest.Segments[i].FragmentID == "" {
			t.Errorf("expected valid word segment[%d] to have non-empty FragmentID", i)
		}
	}

	wantFallbacks := []struct {
		chapter int
		begin   float64
		end     float64
	}{
		{3, 10.0, 14.0},
		{4, 14.0, 20.0},
		{5, 20.0, 25.0},
	}
	for i, want := range wantFallbacks {
		seg := manifest.Segments[4+i]
		if seg.ChapterIndex != want.chapter {
			t.Errorf("fallback[%d] chapter = %d, want %d", i, seg.ChapterIndex, want.chapter)
		}
		if seg.FragmentID != "" {
			t.Errorf("fallback[%d] FragmentID = %q, want empty", i, seg.FragmentID)
		}
		if seg.AudioSrc != "OEBPS/audio/book.m4a" {
			t.Errorf("fallback[%d] AudioSrc = %q, want OEBPS/audio/book.m4a", i, seg.AudioSrc)
		}
		if math.Abs(seg.GlobalBegin-want.begin) > 1e-4 || math.Abs(seg.GlobalEnd-want.end) > 1e-4 {
			t.Errorf("fallback[%d] global [%v, %v], want [%v, %v]", i, seg.GlobalBegin, seg.GlobalEnd, want.begin, want.end)
		}
	}

	if len(manifest.AudioTracks) != 1 {
		t.Fatalf("expected 1 audio track, got %d", len(manifest.AudioTracks))
	}
	if math.Abs(manifest.AudioTracks[0].GlobalEnd-25.0) > 1e-4 {
		t.Errorf("AudioTracks[0].GlobalEnd = %v, want 25.0", manifest.AudioTracks[0].GlobalEnd)
	}
}

func TestExtractMediaOverlays_PartialCorruptedSMIL_EmbeddedAudioDurationScaling(t *testing.T) {
	files := map[string][]byte{
		"META-INF/container.xml": []byte(`<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`),
		"OEBPS/content.opf": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">urn:isbn:9780000000011</dc:identifier>
    <dc:title>Audio Scaled Fallback</dc:title>
    <dc:creator>Test Author</dc:creator>
    <meta property="rendition:layout">pre-paginated</meta>
    <meta property="media:duration" refines="#ov3">0:00:03.000</meta>
    <meta property="media:duration" refines="#ov4">0:00:06.000</meta>
    <meta property="media:duration" refines="#ov5">0:00:06.000</meta>
  </metadata>
  <manifest>
    <item id="p1" href="xhtml/page01.xhtml" media-type="application/xhtml+xml" media-overlay="ov1"/>
    <item id="p2" href="xhtml/page02.xhtml" media-type="application/xhtml+xml" media-overlay="ov2"/>
    <item id="p3" href="xhtml/page03.xhtml" media-type="application/xhtml+xml" media-overlay="ov3"/>
    <item id="p4" href="xhtml/page04.xhtml" media-type="application/xhtml+xml" media-overlay="ov4"/>
    <item id="p5" href="xhtml/page05.xhtml" media-type="application/xhtml+xml" media-overlay="ov5"/>
    <item id="ov1" href="smil/page01.smil" media-type="application/smil+xml"/>
    <item id="ov2" href="smil/page02.smil" media-type="application/smil+xml"/>
    <item id="ov3" href="smil/page03.smil" media-type="application/smil+xml"/>
    <item id="ov4" href="smil/page04.smil" media-type="application/smil+xml"/>
    <item id="ov5" href="smil/page05.smil" media-type="application/smil+xml"/>
    <item id="aud" href="audio/book.m4a" media-type="audio/mp4"/>
  </manifest>
  <spine>
    <itemref idref="p1"/>
    <itemref idref="p2"/>
    <itemref idref="p3"/>
    <itemref idref="p4"/>
    <itemref idref="p5"/>
  </spine>
</package>`),
		"OEBPS/xhtml/page01.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p><span id="w1">One</span></p></body></html>`),
		"OEBPS/xhtml/page02.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p><span id="w2">Two</span></p></body></html>`),
		"OEBPS/xhtml/page03.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p>Three</p></body></html>`),
		"OEBPS/xhtml/page04.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p>Four</p></body></html>`),
		"OEBPS/xhtml/page05.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p>Five</p></body></html>`),
		"OEBPS/smil/page01.smil": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0">
  <body>
    <par id="s1"><text src="../xhtml/page01.xhtml#w1"/><audio src="../audio/book.m4a" clipBegin="0.0s" clipEnd="4.0s"/></par>
  </body>
</smil>`),
		"OEBPS/smil/page02.smil": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0">
  <body>
    <par id="s2"><text src="../xhtml/page02.xhtml#w2"/><audio src="../audio/book.m4a" clipBegin="4.0s" clipEnd="10.0s"/></par>
  </body>
</smil>`),
		"OEBPS/smil/page03.smil": []byte(`file is protected`),
		"OEBPS/smil/page04.smil": []byte(`file is protected`),
		"OEBPS/smil/page05.smil": []byte(`file is protected`),
		"OEBPS/audio/book.m4a":   buildMinimalM4A(40.0),
	}

	reader := openTestEPUBReader(t, files)
	manifest, err := reader.ExtractMediaOverlays()
	if err != nil {
		t.Fatalf("ExtractMediaOverlays failed: %v", err)
	}
	if len(manifest.Segments) != 5 {
		t.Fatalf("expected 5 segments, got %d", len(manifest.Segments))
	}

	wantFallbacks := []struct {
		chapter int
		begin   float64
		end     float64
	}{
		{3, 10.0, 16.0},
		{4, 16.0, 28.0},
		{5, 28.0, 40.0},
	}
	for i, want := range wantFallbacks {
		seg := manifest.Segments[2+i]
		if seg.ChapterIndex != want.chapter || seg.FragmentID != "" {
			t.Errorf("fallback[%d] chapter=%d frag=%q, want chapter=%d empty frag", i, seg.ChapterIndex, seg.FragmentID, want.chapter)
		}
		if math.Abs(seg.GlobalBegin-want.begin) > 1e-4 || math.Abs(seg.GlobalEnd-want.end) > 1e-4 {
			t.Errorf("fallback[%d] global [%v, %v], want [%v, %v]", i, seg.GlobalBegin, seg.GlobalEnd, want.begin, want.end)
		}
	}

	if len(manifest.AudioTracks) != 1 || math.Abs(manifest.AudioTracks[0].GlobalEnd-40.0) > 1e-4 {
		t.Errorf("unexpected AudioTracks: %+v", manifest.AudioTracks)
	}
}

func TestExtractMediaOverlays_CorruptedSMILInMiddleGap(t *testing.T) {
	files := map[string][]byte{
		"META-INF/container.xml": []byte(`<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`),
		"OEBPS/content.opf": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">urn:isbn:9780000000012</dc:identifier>
    <dc:title>Middle Gap Read-Along</dc:title>
    <dc:creator>Test Author</dc:creator>
    <meta property="rendition:layout">pre-paginated</meta>
  </metadata>
  <manifest>
    <item id="p1" href="xhtml/page01.xhtml" media-type="application/xhtml+xml" media-overlay="ov1"/>
    <item id="p2" href="xhtml/page02.xhtml" media-type="application/xhtml+xml" media-overlay="ov2"/>
    <item id="p3" href="xhtml/page03.xhtml" media-type="application/xhtml+xml" media-overlay="ov3"/>
    <item id="ov1" href="smil/page01.smil" media-type="application/smil+xml"/>
    <item id="ov2" href="smil/page02.smil" media-type="application/smil+xml"/>
    <item id="ov3" href="smil/page03.smil" media-type="application/smil+xml"/>
  </manifest>
  <spine>
    <itemref idref="p1"/>
    <itemref idref="p2"/>
    <itemref idref="p3"/>
  </spine>
</package>`),
		"OEBPS/xhtml/page01.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p><span id="w1">Start</span></p></body></html>`),
		"OEBPS/xhtml/page02.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p>Middle broken page</p></body></html>`),
		"OEBPS/xhtml/page03.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p><span id="w3">Finish</span></p></body></html>`),
		"OEBPS/smil/page01.smil": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0">
  <body>
    <par id="s1"><text src="../xhtml/page01.xhtml#w1"/><audio src="../audio/book.m4a" clipBegin="0.0s" clipEnd="5.0s"/></par>
  </body>
</smil>`),
		"OEBPS/smil/page02.smil": []byte(`file is protected`),
		"OEBPS/smil/page03.smil": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0">
  <body>
    <par id="s3"><text src="../xhtml/page03.xhtml#w3"/><audio src="../audio/book.m4a" clipBegin="12.0s" clipEnd="18.0s"/></par>
  </body>
</smil>`),
	}

	reader := openTestEPUBReader(t, files)
	manifest, err := reader.ExtractMediaOverlays()
	if err != nil {
		t.Fatalf("ExtractMediaOverlays failed: %v", err)
	}
	if len(manifest.Segments) != 3 {
		t.Fatalf("expected 3 segments, got %d", len(manifest.Segments))
	}

	mid := manifest.Segments[1]
	if mid.ChapterIndex != 2 || mid.FragmentID != "" || mid.AudioSrc != "OEBPS/audio/book.m4a" {
		t.Errorf("unexpected middle fallback segment: %+v", mid)
	}
	if math.Abs(mid.GlobalBegin-5.0) > 1e-4 || math.Abs(mid.GlobalEnd-12.0) > 1e-4 {
		t.Errorf("middle fallback global [%v, %v], want [5.0, 12.0]", mid.GlobalBegin, mid.GlobalEnd)
	}

	last := manifest.Segments[2]
	if last.ChapterIndex != 3 || last.FragmentID != "w3" {
		t.Errorf("unexpected third segment: %+v", last)
	}
	if math.Abs(last.GlobalBegin-12.0) > 1e-4 || math.Abs(last.GlobalEnd-18.0) > 1e-4 {
		t.Errorf("third segment global [%v, %v], want [12.0, 18.0]", last.GlobalBegin, last.GlobalEnd)
	}

	if len(manifest.AudioTracks) != 1 || math.Abs(manifest.AudioTracks[0].GlobalEnd-18.0) > 1e-4 {
		t.Errorf("unexpected AudioTracks: %+v", manifest.AudioTracks)
	}
}

func TestExtractMediaOverlays_AllSMILCorruptedWithManifestAudio(t *testing.T) {
	files := map[string][]byte{
		"META-INF/container.xml": []byte(`<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`),
		"OEBPS/content.opf": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">urn:isbn:9780000000013</dc:identifier>
    <dc:title>All Protected SMIL</dc:title>
    <dc:creator>Test Author</dc:creator>
    <meta property="rendition:layout">pre-paginated</meta>
  </metadata>
  <manifest>
    <item id="p1" href="xhtml/page01.xhtml" media-type="application/xhtml+xml" media-overlay="ov1"/>
    <item id="p2" href="xhtml/page02.xhtml" media-type="application/xhtml+xml" media-overlay="ov2"/>
    <item id="p3" href="xhtml/page03.xhtml" media-type="application/xhtml+xml" media-overlay="ov3"/>
    <item id="ov1" href="smil/page01.smil" media-type="application/smil+xml"/>
    <item id="ov2" href="smil/page02.smil" media-type="application/smil+xml"/>
    <item id="ov3" href="smil/page03.smil" media-type="application/smil+xml"/>
    <item id="aud" href="audio/narration.m4a" media-type="audio/mp4"/>
  </manifest>
  <spine>
    <itemref idref="p1"/>
    <itemref idref="p2"/>
    <itemref idref="p3"/>
  </spine>
</package>`),
		"OEBPS/xhtml/page01.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p>Short page one.</p></body></html>`),
		"OEBPS/xhtml/page02.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p>A much longer second page with significantly more words for pacing weight calculation.</p></body></html>`),
		"OEBPS/xhtml/page03.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p>The end.</p></body></html>`),
		"OEBPS/smil/page01.smil":   []byte(`file is protected`),
		"OEBPS/smil/page02.smil":   []byte(`file is protected`),
		"OEBPS/smil/page03.smil":   []byte(`file is protected`),
		"OEBPS/audio/narration.m4a": buildMinimalM4A(30.0),
	}

	reader := openTestEPUBReader(t, files)
	manifest, err := reader.ExtractMediaOverlays()
	if err != nil {
		t.Fatalf("ExtractMediaOverlays failed: %v", err)
	}
	if !manifest.HasMediaOverlays {
		t.Fatalf("expected HasMediaOverlays = true")
	}
	if len(manifest.AudioTracks) != 1 {
		t.Fatalf("expected 1 audio track, got %d", len(manifest.AudioTracks))
	}
	if manifest.AudioTracks[0].AudioSrc != "OEBPS/audio/narration.m4a" || math.Abs(manifest.AudioTracks[0].GlobalEnd-30.0) > 1e-4 {
		t.Errorf("unexpected AudioTracks[0]: %+v", manifest.AudioTracks[0])
	}
	if len(manifest.Segments) != 3 {
		t.Fatalf("expected 3 fallback segments, got %d", len(manifest.Segments))
	}

	prevEnd := 0.0
	for i, seg := range manifest.Segments {
		if seg.ChapterIndex != i+1 {
			t.Errorf("seg[%d].ChapterIndex = %d, want %d", i, seg.ChapterIndex, i+1)
		}
		if seg.FragmentID != "" {
			t.Errorf("seg[%d].FragmentID = %q, want empty", i, seg.FragmentID)
		}
		if seg.AudioSrc != "OEBPS/audio/narration.m4a" {
			t.Errorf("seg[%d].AudioSrc = %q, want OEBPS/audio/narration.m4a", i, seg.AudioSrc)
		}
		if math.Abs(seg.GlobalBegin-prevEnd) > 1e-4 {
			t.Errorf("seg[%d].GlobalBegin = %v, want contiguous %v", i, seg.GlobalBegin, prevEnd)
		}
		if seg.GlobalEnd <= seg.GlobalBegin {
			t.Errorf("seg[%d] non-positive duration: [%v, %v]", i, seg.GlobalBegin, seg.GlobalEnd)
		}
		prevEnd = seg.GlobalEnd
	}
	if math.Abs(prevEnd-30.0) > 1e-4 {
		t.Errorf("final segment GlobalEnd = %v, want 30.0", prevEnd)
	}
	if (manifest.Segments[1].GlobalEnd - manifest.Segments[1].GlobalBegin) <= (manifest.Segments[0].GlobalEnd - manifest.Segments[0].GlobalBegin) {
		t.Errorf("expected longer page 2 to receive larger duration weight than shorter page 1")
	}
}


