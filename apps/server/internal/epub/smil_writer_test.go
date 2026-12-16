package epub_test

import (
	"archive/zip"
	"bytes"
	"math"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/shelfd/shelfd/internal/epub"
)

func TestFormatSMILClockRoundTrip(t *testing.T) {
	cases := []float64{0, 0.05, 1.234, 65.5, 3661.789}
	for _, sec := range cases {
		formatted := epub.FormatSMILClock(sec)
		parsed, err := epub.ParseSMILClock(formatted)
		if err != nil {
			t.Fatalf("ParseSMILClock(%q) failed: %v", formatted, err)
		}
		if math.Abs(parsed-sec) > 0.0015 {
			t.Errorf("round-trip mismatch for %v: formatted=%q parsed=%v", sec, formatted, parsed)
		}
	}
}

func TestTokenizeXHTMLWords_PreservesLayoutAndIsIdempotent(t *testing.T) {
	input := []byte(`<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xmlns:xlink="http://www.w3.org/1999/xlink">
<head>
  <title>Page 1</title>
  <meta name="viewport" content="width=600, height=800"/>
  <link rel="stylesheet" href="../css/style.css"/>
  <style>body { width: 600px; height: 800px; }</style>
</head>
<body>
  <div class="page" style="position:relative; width:600px; height:800px;">
    <img src="../images/bg.jpg" alt="Background"/>
    <svg viewBox="0 0 600 800"><text x="10" y="20">Ignore SVG Text</text></svg>
    <p id="p1"><span id="w1">Four</span> <em id="w2">silly</em> skeletons' <span class="line" style="position:absolute;top:100px;left:40px;">don't dance-well!</span></p>
  </div>
</body>
</html>`)

	updated, words, changed, err := epub.TokenizeXHTMLWords(input)
	if err != nil {
		t.Fatalf("TokenizeXHTMLWords failed: %v", err)
	}
	if !changed {
		t.Fatalf("expected changed = true")
	}

	wantWords := []struct {
		id   string
		text string
	}{
		{"w1", "Four"},
		{"w2", "silly"},
		{"shelfd_w_1", "skeletons"},
		{"shelfd_w_2", "don't"},
		{"shelfd_w_3", "dance"},
		{"shelfd_w_4", "well"},
	}
	if len(words) != len(wantWords) {
		t.Fatalf("expected %d words, got %d: %+v", len(wantWords), len(words), words)
	}
	for i, w := range wantWords {
		if words[i].FragmentID != w.id || words[i].Text != w.text {
			t.Errorf("word[%d] = %+v, want {FragmentID:%s Text:%s}", i, words[i], w.id, w.text)
		}
	}

	outStr := string(updated)
	for _, mustContain := range []string{
		`<?xml version="1.0" encoding="utf-8"?>`,
		`<!DOCTYPE html>`,
		`xmlns:epub="http://www.idpf.org/2007/ops"`,
		`<meta name="viewport" content="width=600, height=800"/>`,
		`<img src="../images/bg.jpg" alt="Background"/>`,
		`<svg viewBox="0 0 600 800"><text x="10" y="20">Ignore SVG Text</text></svg>`,
		`<span id="w1">Four</span>`,
		`<em id="w2">silly</em>`,
		`<span id="shelfd_w_1" data-shelfd-word="true">skeletons</span>`,
		`<span class="line" style="position:absolute;top:100px;left:40px;"><span id="shelfd_w_2" data-shelfd-word="true">don't</span> <span id="shelfd_w_3" data-shelfd-word="true">dance</span>-<span id="shelfd_w_4" data-shelfd-word="true">well</span>!</span>`,
	} {
		if !strings.Contains(outStr, mustContain) {
			t.Errorf("expected output to contain %q\nOutput:\n%s", mustContain, outStr)
		}
	}
	if strings.Contains(outStr, `data-shelfd-word="true"><span`) {
		t.Errorf("unexpected nested word span in output:\n%s", outStr)
	}

	// Second pass must be 100% idempotent
	updated2, words2, changed2, err := epub.TokenizeXHTMLWords(updated)
	if err != nil {
		t.Fatalf("second TokenizeXHTMLWords failed: %v", err)
	}
	if changed2 {
		t.Errorf("expected changed2 = false on idempotent re-run\nFirst:\n%s\nSecond:\n%s", outStr, string(updated2))
	}
	if len(words2) != len(words) {
		t.Fatalf("expected %d words on second run, got %d", len(words), len(words2))
	}
	for i := range words {
		if words2[i] != words[i] {
			t.Errorf("word[%d] differed on second run: %+v vs %+v", i, words2[i], words[i])
		}
	}
}

func TestTokenizeXHTMLWords_HTMLFallback(t *testing.T) {
	malformedHTML := []byte(`<!DOCTYPE html>
<html>
<head><meta name="viewport" content="width=600, height=800"><title>Malformed</title></head>
<body><p>Hello world!<br>Next line.</p></body>
</html>`)

	updated, words, changed, err := epub.TokenizeXHTMLWords(malformedHTML)
	if err != nil {
		t.Fatalf("TokenizeXHTMLWords HTML fallback failed: %v", err)
	}
	if !changed {
		t.Fatalf("expected changed = true")
	}
	if len(words) != 4 {
		t.Fatalf("expected 4 words, got %d: %+v", len(words), words)
	}
	outStr := string(updated)
	if !strings.Contains(outStr, `<br/>`) || !strings.Contains(outStr, `<meta name="viewport" content="width=600, height=800"/>`) {
		t.Errorf("expected XHTML self-closing void tags in HTML fallback output:\n%s", outStr)
	}
}

func TestReaderEmbeddedAudioPathsAndSpineDocuments(t *testing.T) {
	files := map[string][]byte{
		"META-INF/container.xml": []byte(`<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>`),
		"OEBPS/content.opf": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">urn:isbn:9780000000021</dc:identifier>
    <dc:title>Test Embedded Audio</dc:title>
    <meta property="rendition:layout">pre-paginated</meta>
  </metadata>
  <manifest>
    <item id="p1" href="xhtml/page01.xhtml" media-type="application/xhtml+xml" media-overlay="ov1"/>
    <item id="p2" href="xhtml/page02.xhtml" media-type="application/xhtml+xml" media-overlay="ov2"/>
    <item id="ov1" href="smil/page01.smil" media-type="application/smil+xml"/>
    <item id="ov2" href="smil/page02.smil" media-type="application/smil+xml"/>
    <item id="aud1" href="audio/track1.m4a" media-type="audio/mp4"/>
  </manifest>
  <spine>
    <itemref idref="p1"/>
    <itemref idref="p2"/>
  </spine>
</package>`),
		"OEBPS/xhtml/page01.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p>Page one.</p></body></html>`),
		"OEBPS/xhtml/page02.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p>Page two.</p></body></html>`),
		"OEBPS/smil/page01.smil":   []byte(`file is protected`),
		"OEBPS/smil/page02.smil":   []byte(`file is protected`),
		"OEBPS/audio/track1.m4a":   buildMinimalM4A(12.0),
	}

	reader := openTestEPUBReader(t, files)
	if !reader.HasEmbeddedAudio() {
		t.Fatalf("expected HasEmbeddedAudio() == true")
	}
	audioPaths := reader.EmbeddedAudioPaths()
	if len(audioPaths) != 1 || audioPaths[0] != "OEBPS/audio/track1.m4a" {
		t.Fatalf("unexpected EmbeddedAudioPaths: %+v", audioPaths)
	}

	docs, err := reader.SpineDocuments()
	if err != nil {
		t.Fatalf("SpineDocuments failed: %v", err)
	}
	if len(docs) != 2 || docs[0].ChapterIndex != 1 || docs[1].ChapterIndex != 2 || docs[0].ExistingMediaOverlayID != "ov1" {
		t.Fatalf("unexpected SpineDocuments: %+v", docs)
	}
}

func TestUpdateMediaOverlays_RepairsCorruptedSMILAndPreservesMetadata(t *testing.T) {
	coverBytes := []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 'J', 'F', 'I', 'F'}
	audioBytes := buildMinimalM4A(10.0)

	epubBytes := createTestEPUB(map[string][]byte{
		"META-INF/container.xml": []byte(`<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>`),
		"OEBPS/content.opf": []byte(`<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">urn:isbn:9780000000099</dc:identifier>
    <dc:title>Peter Rabbit</dc:title>
    <dc:creator>Beatrix Potter</dc:creator>
    <meta property="rendition:layout">pre-paginated</meta>
    <meta property="media:active-class">-custom-active</meta>
    <meta name="cover" content="cover-img"/>
    <meta property="media:duration" refines="#ov_cover">0:00:01.000</meta>
    <meta property="media:duration" refines="#ov_p1">0:00:02.000</meta>
    <meta property="media:duration">0:00:03.000</meta>
  </metadata>
  <manifest>
    <item id="cover-img" href="images/cover.jpg" media-type="image/jpeg" properties="cover-image"/>
    <item id="p_cover" href="xhtml/cover.xhtml" media-type="application/xhtml+xml" media-overlay="ov_cover"/>
    <item id="p1" href="xhtml/page01.xhtml" media-type="application/xhtml+xml" media-overlay="ov_p1"/>
    <item id="p2" href="xhtml/page02.xhtml" media-type="application/xhtml+xml"/>
    <item id="ov_cover" href="smil/cover.smil" media-type="application/smil+xml"/>
    <item id="ov_p1" href="smil/page01.smil" media-type="application/smil+xml"/>
    <item id="aud" href="audio/story.m4a" media-type="audio/mp4"/>
  </manifest>
  <spine>
    <itemref idref="p_cover"/>
    <itemref idref="p1"/>
    <itemref idref="p2"/>
  </spine>
</package>`),
		"OEBPS/images/cover.jpg":   coverBytes,
		"OEBPS/xhtml/cover.xhtml":  []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><img src="../images/cover.jpg"/></body></html>`),
		"OEBPS/xhtml/page01.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p>Once upon</p></body></html>`),
		"OEBPS/xhtml/page02.xhtml": []byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p>a time</p></body></html>`),
		"OEBPS/smil/cover.smil":    []byte(`file is protected`),
		"OEBPS/smil/page01.smil":   []byte(`file is protected`),
		"OEBPS/audio/story.m4a":    audioBytes,
	})

	tmpPath := filepath.Join(t.TempDir(), "peter.epub")
	if err := os.WriteFile(tmpPath, epubBytes, 0644); err != nil {
		t.Fatalf("write temp epub: %v", err)
	}

	r1, err := epub.Open(tmpPath)
	if err != nil {
		t.Fatalf("open original epub: %v", err)
	}
	docs, err := r1.SpineDocuments()
	r1.Close()
	if err != nil {
		t.Fatalf("SpineDocuments: %v", err)
	}
	if len(docs) != 3 {
		t.Fatalf("expected 3 spine documents, got %d", len(docs))
	}

	p1XHTML, p1Words, _, err := epub.TokenizeXHTMLWords(docs[1].RawHTML)
	if err != nil || len(p1Words) != 2 {
		t.Fatalf("tokenize p1 failed: words=%+v err=%v", p1Words, err)
	}
	p2XHTML, p2Words, _, err := epub.TokenizeXHTMLWords(docs[2].RawHTML)
	if err != nil || len(p2Words) != 2 {
		t.Fatalf("tokenize p2 failed: words=%+v err=%v", p2Words, err)
	}

	err = epub.UpdateMediaOverlays(tmpPath, epub.MediaOverlayUpdateOptions{
		TotalDurationSeconds: 10.0,
		Chapters: []epub.ChapterMediaOverlayUpdate{
			{
				ChapterIndex:    docs[0].ChapterIndex,
				ManifestItemID:  docs[0].ManifestItemID,
				ChapterFullPath: docs[0].FullPath,
				Segments:        nil, // blank image-only cover page: clear broken SMIL
			},
			{
				ChapterIndex:    docs[1].ChapterIndex,
				ManifestItemID:  docs[1].ManifestItemID,
				ChapterFullPath: docs[1].FullPath,
				UpdatedXHTML:    p1XHTML,
				Segments: []epub.SMILWordSegment{
					{FragmentID: p1Words[0].FragmentID, AudioPath: "OEBPS/audio/story.m4a", ClipBegin: 1.0, ClipEnd: 2.5},
					{FragmentID: p1Words[1].FragmentID, AudioPath: "OEBPS/audio/story.m4a", ClipBegin: 2.5, ClipEnd: 4.0},
				},
			},
			{
				ChapterIndex:    docs[2].ChapterIndex,
				ManifestItemID:  docs[2].ManifestItemID,
				ChapterFullPath: docs[2].FullPath,
				UpdatedXHTML:    p2XHTML,
				Segments: []epub.SMILWordSegment{
					{FragmentID: p2Words[0].FragmentID, AudioPath: "OEBPS/audio/story.m4a", ClipBegin: 4.0, ClipEnd: 6.0},
					{FragmentID: p2Words[1].FragmentID, AudioPath: "OEBPS/audio/story.m4a", ClipBegin: 6.0, ClipEnd: 8.5},
				},
			},
		},
	})
	if err != nil {
		t.Fatalf("UpdateMediaOverlays failed: %v", err)
	}

	// Verify ZIP invariants
	zr, err := zip.OpenReader(tmpPath)
	if err != nil {
		t.Fatalf("zip.OpenReader: %v", err)
	}
	if zr.File[0].Name != "mimetype" || zr.File[0].Method != zip.Store {
		t.Errorf("first zip entry must be uncompressed mimetype, got name=%q method=%d", zr.File[0].Name, zr.File[0].Method)
	}
	for _, f := range zr.File {
		if f.Name == "OEBPS/smil/cover.smil" {
			t.Errorf("stale unreferenced OEBPS/smil/cover.smil should have been removed from archive")
		}
	}
	zr.Close()

	// Verify round-trip parsing with epub.Open
	r2, err := epub.Open(tmpPath)
	if err != nil {
		t.Fatalf("epub.Open after update: %v", err)
	}
	defer r2.Close()

	bookMeta, err := r2.ParseBook()
	if err != nil {
		t.Fatalf("ParseBook after update: %v", err)
	}
	if bookMeta.Title != "Peter Rabbit" || len(bookMeta.Authors) != 1 || bookMeta.Authors[0].Name != "Beatrix Potter" {
		t.Errorf("book metadata altered: %+v", bookMeta)
	}
	if bookMeta.Layout != "pre-paginated" {
		t.Errorf("expected pre-paginated layout preserved, got %q", bookMeta.Layout)
	}
	if bookMeta.MediaActiveClass != "-custom-active" {
		t.Errorf("expected custom media:active-class preserved, got %q", bookMeta.MediaActiveClass)
	}
	if bookMeta.MediaDurationSeconds == nil || math.Abs(*bookMeta.MediaDurationSeconds-10.0) > 0.01 {
		t.Errorf("expected updated total duration 10.0, got %v", bookMeta.MediaDurationSeconds)
	}

	gotCover, _, err := r2.ExtractCoverImage()
	if err != nil || !bytes.Equal(gotCover, coverBytes) {
		t.Errorf("cover image damaged: err=%v len=%d", err, len(gotCover))
	}
	gotAudio, _, err := r2.ExtractMediaAsset("OEBPS/audio/story.m4a")
	if err != nil || !bytes.Equal(gotAudio, audioBytes) {
		t.Errorf("embedded audio damaged: err=%v len=%d", err, len(gotAudio))
	}

	manifest, err := r2.ExtractMediaOverlays()
	if err != nil {
		t.Fatalf("ExtractMediaOverlays after update: %v", err)
	}
	if !manifest.HasMediaOverlays {
		t.Fatalf("expected HasMediaOverlays = true")
	}
	if len(manifest.Segments) != 4 {
		t.Fatalf("expected 4 word-level segments (cover skipped, 2 on p1, 2 on p2), got %d: %+v", len(manifest.Segments), manifest.Segments)
	}
	wantSegs := []struct {
		chap int
		text string
		b    float64
		e    float64
	}{
		{2, "Once", 1.0, 2.5},
		{2, "upon", 2.5, 4.0},
		{3, "a", 4.0, 6.0},
		{3, "time", 6.0, 8.5},
	}
	for i, w := range wantSegs {
		got := manifest.Segments[i]
		if got.ChapterIndex != w.chap || got.Text != w.text || math.Abs(got.GlobalBegin-w.b) > 0.01 || math.Abs(got.GlobalEnd-w.e) > 0.01 {
			t.Errorf("seg[%d] = %+v, want chap=%d text=%q [%v, %v]", i, got, w.chap, w.text, w.b, w.e)
		}
	}
}
