package epub_test

import (
	"archive/zip"
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/shelfd/shelfd/internal/epub"
)

// helper to create a test EPUB zip archive in memory
func createTestEPUB(files map[string][]byte) []byte {
	buf := new(bytes.Buffer)
	zw := zip.NewWriter(buf)

	// mimetype must be first
	mimetypeHeader := &zip.FileHeader{
		Name:   "mimetype",
		Method: zip.Store,
	}
	w, _ := zw.CreateHeader(mimetypeHeader)
	w.Write([]byte("application/epub+zip"))

	for name, content := range files {
		if name == "mimetype" {
			continue
		}
		w, _ := zw.Create(name)
		w.Write(content)
	}
	zw.Close()
	return buf.Bytes()
}

func TestParseEPUB2Calibre(t *testing.T) {
	containerXML := `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	opfXML := `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
    <dc:title>Neuromancer</dc:title>
    <dc:creator opf:role="aut">William Gibson</dc:creator>
    <dc:creator opf:role="edt">Terry Carr</dc:creator>
    <dc:subject>Cyberpunk</dc:subject>
    <dc:subject>Science Fiction</dc:subject>
    <dc:description>The sky above the port was the color of television...</dc:description>
    <dc:publisher>Ace Books</dc:publisher>
    <dc:language>en</dc:language>
    <dc:identifier id="BookId">urn:isbn:9780441569595</dc:identifier>
    <dc:date>1984-07-01</dc:date>
    <meta name="calibre:series" content="Sprawl"/>
    <meta name="calibre:series_index" content="1.5"/>
    <meta name="cover" content="cover-image"/>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="cover-image" href="images/cover.jpg" media-type="image/jpeg"/>
    <item id="ch1" href="text/ch01.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="text/ch02.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
  </spine>
</package>`

	ch1HTML := `<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Chapter 1: Chiba City Blues</title></head>
  <body>
    <h1>Chapter 1</h1>
    <p>The sky above the port was the color of television, tuned to a dead channel.</p>
    <p>&quot;It's not like I'm using,&quot; Case heard someone say.</p>
  </body>
</html>`

	ch2HTML := `<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Chapter 2: Shopping</title></head>
  <body>
    <h2>Chapter 2</h2>
    <p>He had an appointment at the Ninsei clinic at four in the morning.</p>
  </body>
</html>`

	coverJPEG := []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46}

	files := map[string][]byte{
		"META-INF/container.xml": []byte(containerXML),
		"content.opf":            []byte(opfXML),
		"text/ch01.xhtml":        []byte(ch1HTML),
		"text/ch02.xhtml":        []byte(ch2HTML),
		"images/cover.jpg":       coverJPEG,
	}

	epubBytes := createTestEPUB(files)
	tempDir := t.TempDir()
	epubPath := filepath.Join(tempDir, "neuromancer.epub")
	if err := os.WriteFile(epubPath, epubBytes, 0644); err != nil {
		t.Fatalf("write epub file: %v", err)
	}

	reader, err := epub.Open(epubPath)
	if err != nil {
		t.Fatalf("epub.Open failed: %v", err)
	}
	defer reader.Close()

	book, err := reader.ParseBook()
	if err != nil {
		t.Fatalf("reader.ParseBook failed: %v", err)
	}

	if book.Title != "Neuromancer" {
		t.Errorf("expected title 'Neuromancer', got '%s'", book.Title)
	}
	if len(book.Authors) != 2 {
		t.Fatalf("expected 2 authors, got %d", len(book.Authors))
	}
	if book.Authors[0].Name != "William Gibson" || book.Authors[0].Role != "aut" {
		t.Errorf("unexpected primary author: %+v", book.Authors[0])
	}
	if book.Authors[1].Name != "Terry Carr" {
		t.Errorf("unexpected secondary author: %+v", book.Authors[1])
	}

	if len(book.Genres) != 2 || book.Genres[0] != "Cyberpunk" || book.Genres[1] != "Science Fiction" {
		t.Errorf("unexpected genres: %v", book.Genres)
	}

	if book.Publisher != "Ace Books" {
		t.Errorf("expected publisher 'Ace Books', got '%s'", book.Publisher)
	}
	if book.Language != "en" {
		t.Errorf("expected language 'en', got '%s'", book.Language)
	}
	if book.Identifier != "urn:isbn:9780441569595" {
		t.Errorf("expected identifier urn:isbn:9780441569595, got '%s'", book.Identifier)
	}

	// Calibre Series
	if book.Series == nil {
		t.Fatalf("expected series to be parsed from Calibre metadata")
	}
	if book.Series.Name != "Sprawl" {
		t.Errorf("expected series name 'Sprawl', got '%s'", book.Series.Name)
	}
	if book.Series.SequenceNumber == nil || *book.Series.SequenceNumber != 1.5 {
		t.Errorf("expected sequence number 1.5, got %v", book.Series.SequenceNumber)
	}

	// Cover Image
	coverData, coverExt, err := reader.ExtractCoverImage()
	if err != nil {
		t.Fatalf("extract cover image error: %v", err)
	}
	if len(coverData) != len(coverJPEG) || coverExt != ".jpg" {
		t.Errorf("unexpected cover data: len=%d, ext=%s", len(coverData), coverExt)
	}

	// Chapters
	chapters, err := reader.ExtractChapters()
	if err != nil {
		t.Fatalf("extract chapters error: %v", err)
	}
	if len(chapters) != 2 {
		t.Fatalf("expected 2 chapters, got %d", len(chapters))
	}

	if chapters[0].Title == nil || !strings.Contains(*chapters[0].Title, "Chapter 1") {
		t.Errorf("expected chapter 1 title, got %v", chapters[0].Title)
	}
	if !strings.Contains(chapters[0].ContentPlain, "The sky above the port was the color of television") {
		t.Errorf("chapter 1 text missing expected content: %s", chapters[0].ContentPlain)
	}
	if !strings.Contains(chapters[0].ContentPlain, "\n\n") {
		t.Errorf("expected paragraph breaks in chapter 1 text: %s", chapters[0].ContentPlain)
	}

	if chapters[1].Title == nil || !strings.Contains(*chapters[1].Title, "Chapter 2") {
		t.Errorf("expected chapter 2 title, got %v", chapters[1].Title)
	}
	if !strings.Contains(chapters[1].ContentPlain, "Ninsei clinic") {
		t.Errorf("chapter 2 text missing expected content: %s", chapters[1].ContentPlain)
	}
}

func TestParseEPUB3Standard(t *testing.T) {
	containerXML := `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="EPUB/package.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	opfXML := `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="pub-id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Children of Dune</dc:title>
    <dc:creator id="creator1">Frank Herbert</dc:creator>
    <meta refines="#creator1" property="role" scheme="marc:relators">aut</meta>
    <dc:subject>Space Opera</dc:subject>
    <dc:language>en-US</dc:language>
    <dc:identifier id="pub-id">urn:uuid:12345678-1234-5678-1234-567812345678</dc:identifier>
    <meta property="belongs-to-collection" id="c01">Dune Chronicles</meta>
    <meta refines="#c01" property="collection-type">series</meta>
    <meta refines="#c01" property="group-position">3.0</meta>
  </metadata>
  <manifest>
    <item id="cover-img" href="assets/cover.png" media-type="image/png" properties="cover-image"/>
    <item id="c1" href="c01.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="c1"/>
  </spine>
</package>`

	c1HTML := `<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Chapter One</title></head>
  <body>
    <h1>Chapter One</h1>
    <p>The desert grew out from Arrakeen like a vast tawny beast.</p>
  </body>
</html>`

	coverPNG := []byte{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A}

	files := map[string][]byte{
		"META-INF/container.xml": []byte(containerXML),
		"EPUB/package.opf":       []byte(opfXML),
		"EPUB/c01.xhtml":         []byte(c1HTML),
		"EPUB/assets/cover.png":  coverPNG,
	}

	epubBytes := createTestEPUB(files)
	tempDir := t.TempDir()
	epubPath := filepath.Join(tempDir, "children_of_dune.epub")
	os.WriteFile(epubPath, epubBytes, 0644)

	reader, err := epub.Open(epubPath)
	if err != nil {
		t.Fatalf("epub.Open failed: %v", err)
	}
	defer reader.Close()

	book, err := reader.ParseBook()
	if err != nil {
		t.Fatalf("ParseBook failed: %v", err)
	}

	if book.Title != "Children of Dune" {
		t.Errorf("expected title 'Children of Dune', got '%s'", book.Title)
	}

	// EPUB 3 Series Priority
	if book.Series == nil {
		t.Fatalf("expected EPUB 3 series")
	}
	if book.Series.Name != "Dune Chronicles" {
		t.Errorf("expected 'Dune Chronicles', got '%s'", book.Series.Name)
	}
	if book.Series.SequenceNumber == nil || *book.Series.SequenceNumber != 3.0 {
		t.Errorf("expected sequence 3.0, got %v", book.Series.SequenceNumber)
	}

	coverData, coverExt, err := reader.ExtractCoverImage()
	if err != nil {
		t.Fatalf("extract cover failed: %v", err)
	}
	if len(coverData) != len(coverPNG) || coverExt != ".png" {
		t.Errorf("unexpected cover png: len=%d, ext=%s", len(coverData), coverExt)
	}
}

func TestZipSlipRejection(t *testing.T) {
	testCases := []struct {
		name      string
		entryName string
	}{
		{"parent traversal", "../../../../etc/passwd"},
		{"leading slash with traversal", "/../../../../etc/passwd"},
		{"root parent traversal", "/.."},
		{"nested parent traversal", "folder/../../../etc/passwd"},
		{"windows backslash traversal", `..\..\windows\win.ini`},
		{"nested backslash traversal", `folder\..\..\secret.txt`},
	}

	for _, tc := range testCases {
		t.Run(tc.name, func(t *testing.T) {
			files := map[string][]byte{
				tc.entryName:             []byte("malicious content"),
				"META-INF/container.xml": []byte("<container/>"),
			}

			epubBytes := createTestEPUB(files)
			tempDir := t.TempDir()
			epubPath := filepath.Join(tempDir, "malicious.epub")
			if err := os.WriteFile(epubPath, epubBytes, 0644); err != nil {
				t.Fatalf("writing malicious epub: %v", err)
			}

			_, err := epub.Open(epubPath)
			if err == nil {
				t.Fatalf("expected error opening zip slip archive for %s, got nil", tc.entryName)
			}
			if !strings.Contains(err.Error(), "illegal path traversal") {
				t.Errorf("expected illegal path traversal error for %s, got: %v", tc.entryName, err)
			}
		})
	}
}

func TestZipRootSlashEntryAllowed(t *testing.T) {
	containerXML := `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	opfXML := `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Root Slash Book</dc:title>
    <dc:creator>Author Name</dc:creator>
  </metadata>
  <manifest>
    <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
  </spine>
</package>`

	files := map[string][]byte{
		"/":                      []byte{},
		"":                       []byte{},
		"META-INF/container.xml": []byte(containerXML),
		"content.opf":            []byte(opfXML),
		"ch1.xhtml":              []byte("<html><body>Chapter 1</body></html>"),
	}

	epubBytes := createTestEPUB(files)
	tempDir := t.TempDir()
	epubPath := filepath.Join(tempDir, "rootslash.epub")
	if err := os.WriteFile(epubPath, epubBytes, 0644); err != nil {
		t.Fatalf("writing test epub: %v", err)
	}

	reader, err := epub.Open(epubPath)
	if err != nil {
		t.Fatalf("expected epub.Open to succeed for archive with '/' and empty entries, got: %v", err)
	}
	defer reader.Close()

	book, err := reader.ParseBook()
	if err != nil {
		t.Fatalf("expected ParseBook to succeed, got: %v", err)
	}
	if book.Title != "Root Slash Book" {
		t.Errorf("expected title 'Root Slash Book', got: %q", book.Title)
	}
}

func TestMalformedLine1XMLDeclaration(t *testing.T) {
	testCases := []struct {
		name         string
		containerXML string
		opfXML       string
	}{
		{
			name: "corrupted container.xml line 1",
			containerXML: `<}-' 1+5nJ(.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`,
			opfXML: `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Resilient Title 1</dc:title>
  </metadata>
  <manifest><item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest>
  <spine><itemref idref="ch1"/></spine>
</package>`,
		},
		{
			name: "corrupted content.opf line 1",
			containerXML: `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`,
			opfXML: `<}Q \  * \t  YFO.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Resilient Title 2</dc:title>
  </metadata>
  <manifest><item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest>
  <spine><itemref idref="ch1"/></spine>
</package>`,
		},
		{
			name: "corrupted both container.xml and opf with prefixed package tag",
			containerXML: `<%]? \n!>3 ="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`,
			opfXML: `<}-' 1+5nJ(.0"?>
<opf:package xmlns:opf="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Resilient Title 3</dc:title>
  </metadata>
  <manifest><item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest>
  <spine><itemref idref="ch1"/></spine>
</opf:package>`,
		},
	}

	for _, tc := range testCases {
		t.Run(tc.name, func(t *testing.T) {
			files := map[string][]byte{
				"META-INF/container.xml": []byte(tc.containerXML),
				"content.opf":            []byte(tc.opfXML),
				"ch1.xhtml":              []byte("<html><body>Chapter 1</body></html>"),
			}

			epubBytes := createTestEPUB(files)
			tempDir := t.TempDir()
			epubPath := filepath.Join(tempDir, "resilient.epub")
			if err := os.WriteFile(epubPath, epubBytes, 0644); err != nil {
				t.Fatalf("writing test epub: %v", err)
			}

			reader, err := epub.Open(epubPath)
			if err != nil {
				t.Fatalf("expected epub.Open to succeed despite corrupted line 1, got: %v", err)
			}
			defer reader.Close()

			book, err := reader.ParseBook()
			if err != nil {
				t.Fatalf("expected ParseBook to succeed, got: %v", err)
			}
			if !strings.HasPrefix(book.Title, "Resilient Title") {
				t.Errorf("unexpected book title: %q", book.Title)
			}
		})
	}
}

func TestExtractChapters_PreservesMarkdownFormatting(t *testing.T) {
	containerXML := `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	opfXML := `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Formatting Test</dc:title>
  </metadata>
  <manifest>
    <item id="ch1" href="ch01.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
  </spine>
</package>`

	ch1HTML := `<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Chapter 2: The Dixiecrat Dilemma</title></head>
  <body>
    <h1>Chapter 2: The Dixiecrat Dilemma</h1>
    <p>Demythologizing our past is necessary if we are to understand our present.</p>
    <h2 class="h2">
      <span class="line">The reign of the Dixiecrats</span>
    </h2>
    <p class="noindent">
      During much of the twentieth century, the Democratic Party’s rule was hegemonic.
      Democratic senator Theodore Bilbo was <em>chillingly</em> blunt: <strong>Red-blooded men know what I mean.</strong>
      <a id="ch02endnote_5" href="endnotes.xhtml#ch02endnote-5">
        <sup class="sup">5</sup>
      </a>
    </p>
    <blockquote>
      <p>A house divided against itself cannot stand.</p>
    </blockquote>
    <hr/>
    <p>The post-war era transformed politics.</p>
  </body>
</html>`

	files := map[string][]byte{
		"META-INF/container.xml": []byte(containerXML),
		"content.opf":            []byte(opfXML),
		"ch01.xhtml":             []byte(ch1HTML),
	}

	epubBytes := createTestEPUB(files)
	tempDir := t.TempDir()
	epubPath := filepath.Join(tempDir, "formatting_test.epub")
	if err := os.WriteFile(epubPath, epubBytes, 0644); err != nil {
		t.Fatalf("write epub file: %v", err)
	}

	reader, err := epub.Open(epubPath)
	if err != nil {
		t.Fatalf("epub.Open failed: %v", err)
	}
	defer reader.Close()

	chapters, err := reader.ExtractChapters()
	if err != nil {
		t.Fatalf("extract chapters error: %v", err)
	}
	if len(chapters) != 1 {
		t.Fatalf("expected 1 chapter, got %d", len(chapters))
	}

	content := chapters[0].ContentPlain

	// 1. Heading preserved with Markdown ##
	if !strings.Contains(content, "## The reign of the Dixiecrats") {
		t.Errorf("expected ## The reign of the Dixiecrats, got:\n%s", content)
	}

	// 2. Inline footnote [5] attached to sentence, NOT split into its own paragraph
	if strings.Contains(content, "\n\n5\n\n") || strings.Contains(content, "\n5\n") {
		t.Errorf("footnote 5 was split into separate line:\n%s", content)
	}
	if !strings.Contains(content, "[5]") {
		t.Errorf("expected inline [5] footnote marker in content, got:\n%s", content)
	}

	// 3. Emphasis and bold preserved
	if !strings.Contains(content, "*chillingly*") {
		t.Errorf("expected *chillingly* italic formatting, got:\n%s", content)
	}
	if !strings.Contains(content, "**Red-blooded men know what I mean.**") {
		t.Errorf("expected **bold** formatting, got:\n%s", content)
	}

	// 4. Blockquote preserved with >
	if !strings.Contains(content, "> A house divided against itself cannot stand.") {
		t.Errorf("expected blockquote with > prefix, got:\n%s", content)
	}

	// 5. Divider preserved
	if !strings.Contains(content, "---") {
		t.Errorf("expected divider ---, got:\n%s", content)
	}
}

func TestFixedLayoutDetection(t *testing.T) {
	// EPUB 3 pre-paginated
	containerXML := `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	opfEPUB3 := `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Coco Read-Along Storybook</dc:title>
    <meta property="rendition:layout">pre-paginated</meta>
    <meta property="rendition:spread">auto</meta>
    <meta property="rendition:orientation">auto</meta>
  </metadata>
  <manifest>
    <item id="cover" href="text/cover.xhtml" media-type="application/xhtml+xml"/>
    <item id="p1" href="text/p01.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine page-progression-direction="ltr">
    <itemref idref="cover" properties="page-spread-right"/>
    <itemref idref="p1" properties="page-spread-left"/>
  </spine>
</package>`

	coverHTML := `<!DOCTYPE html><html><head><meta name="viewport" content="width=1024, height=768"/></head><body><img src="../images/cover.jpg"/></body></html>`
	p1HTML := `<!DOCTYPE html><html><head><meta name="viewport" content="width=1024, height=768"/></head><body><p>Story text</p></body></html>`

	epubBytes := createTestEPUB(map[string][]byte{
		"META-INF/container.xml": []byte(containerXML),
		"OEBPS/content.opf":      []byte(opfEPUB3),
		"OEBPS/text/cover.xhtml": []byte(coverHTML),
		"OEBPS/text/p01.xhtml":   []byte(p1HTML),
	})

	zr, err := zip.NewReader(bytes.NewReader(epubBytes), int64(len(epubBytes)))
	if err != nil {
		t.Fatalf("zip new reader error: %v", err)
	}

	reader, err := epub.NewReader(zr)
	if err != nil {
		t.Fatalf("epub new reader error: %v", err)
	}

	if !reader.IsPrePaginated() {
		t.Errorf("expected IsPrePaginated to return true for EPUB 3 pre-paginated")
	}

	book, err := reader.ParseBook()
	if err != nil {
		t.Fatalf("parse book error: %v", err)
	}

	if book.Layout != "pre-paginated" {
		t.Errorf("expected book.Layout == 'pre-paginated', got %s", book.Layout)
	}
	if book.RenditionSpread != "auto" {
		t.Errorf("expected rendition_spread == 'auto', got %s", book.RenditionSpread)
	}
	if book.PageProgressionDirection != "ltr" {
		t.Errorf("expected page_progression_direction == 'ltr', got %s", book.PageProgressionDirection)
	}

	chapters, err := reader.ExtractChapters()
	if err != nil {
		t.Fatalf("extract chapters error: %v", err)
	}

	// Cover has no text, but since it's pre-paginated, it MUST NOT be discarded!
	if len(chapters) != 2 {
		t.Fatalf("expected 2 chapters (including image-only cover), got %d", len(chapters))
	}

	if chapters[0].PageWidth == nil || *chapters[0].PageWidth != 1024 {
		t.Errorf("expected cover width 1024, got %v", chapters[0].PageWidth)
	}
	if chapters[0].PageHeight == nil || *chapters[0].PageHeight != 768 {
		t.Errorf("expected cover height 768, got %v", chapters[0].PageHeight)
	}
	if chapters[0].PageSpread == nil || *chapters[0].PageSpread != "right" {
		t.Errorf("expected cover spread 'right', got %v", chapters[0].PageSpread)
	}
	if chapters[1].PageSpread == nil || *chapters[1].PageSpread != "left" {
		t.Errorf("expected p1 spread 'left', got %v", chapters[1].PageSpread)
	}
	if chapters[0].Title != nil {
		t.Errorf("expected untitled cover title to be nil, got %v", *chapters[0].Title)
	}
	if chapters[1].Title != nil {
		t.Errorf("expected untitled p1 title to be nil, got %v", *chapters[1].Title)
	}
}

func TestExtractChapters_EPUB3_FixedLayout_NamedChapters(t *testing.T) {
	containerXML := `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	opfEPUB3 := `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Toy Story 4</dc:title>
    <meta property="rendition:layout">pre-paginated</meta>
  </metadata>
  <manifest>
    <item id="nav" href="text/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="cover" href="text/cover.xhtml" media-type="application/xhtml+xml"/>
    <item id="page1" href="text/page01.xhtml" media-type="application/xhtml+xml"/>
    <item id="page2" href="text/page02.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="cover"/>
    <itemref idref="page1"/>
    <itemref idref="page2"/>
  </spine>
</package>`

	navHTML := `<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<body>
  <nav epub:type="toc">
    <ol>
      <li><a href="page01.xhtml">Chapter 1: Woody's Journey</a></li>
    </ol>
  </nav>
</body>
</html>`

	coverHTML := `<!DOCTYPE html><html><head><meta name="viewport" content="width=1024, height=768"/></head><body><img src="../images/cover.jpg"/></body></html>`
	page1HTML := `<!DOCTYPE html><html><head><meta name="viewport" content="width=1024, height=768"/></head><body><p>Chapter 1 text</p></body></html>`
	page2HTML := `<!DOCTYPE html><html><head><meta name="viewport" content="width=1024, height=768"/></head><body><p>Continuation text</p></body></html>`

	epubBytes := createTestEPUB(map[string][]byte{
		"META-INF/container.xml": []byte(containerXML),
		"OEBPS/content.opf":      []byte(opfEPUB3),
		"OEBPS/text/nav.xhtml":   []byte(navHTML),
		"OEBPS/text/cover.xhtml": []byte(coverHTML),
		"OEBPS/text/page01.xhtml": []byte(page1HTML),
		"OEBPS/text/page02.xhtml": []byte(page2HTML),
	})

	zr, err := zip.NewReader(bytes.NewReader(epubBytes), int64(len(epubBytes)))
	if err != nil {
		t.Fatalf("zip new reader error: %v", err)
	}

	reader, err := epub.NewReader(zr)
	if err != nil {
		t.Fatalf("epub new reader error: %v", err)
	}

	chapters, err := reader.ExtractChapters()
	if err != nil {
		t.Fatalf("extract chapters error: %v", err)
	}

	if len(chapters) != 3 {
		t.Fatalf("expected 3 spine items, got %d", len(chapters))
	}

	// Cover has no TOC title
	if chapters[0].Title != nil {
		t.Errorf("expected cover title to be nil, got %v", *chapters[0].Title)
	}

	// Page 1 is mapped to Chapter 1 in NAV
	if chapters[1].Title == nil || *chapters[1].Title != "Chapter 1: Woody's Journey" {
		t.Errorf("expected page 1 title to be 'Chapter 1: Woody's Journey', got %v", chapters[1].Title)
	}

	// Page 2 has no TOC title and must NOT be synthesized as 'Page 3'
	if chapters[2].Title != nil {
		t.Errorf("expected page 2 title to be nil, got %v", *chapters[2].Title)
	}
}

func TestFixedLayoutCSSOnlyDetection(t *testing.T) {
	// EPUB with NO rendition:layout meta tag or spine properties, but CSS on body
	// sets fixed pixel dimensions. This matches Spidey/Hoopla books.
	containerXML := `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	// OPF without any rendition:layout or rendition:layout-pre-paginated markers
	opfNoLayout := `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Spider-Man and The Infinity Watch</dc:title>
  </metadata>
  <manifest>
    <item id="nav" href="text/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="p01" href="text/p01.xhtml" media-type="application/xhtml+xml"/>
    <item id="p02" href="text/p02.xhtml" media-type="application/xhtml+xml"/>
    <item id="style" href="css/style.css" media-type="text/css"/>
  </manifest>
  <spine page-progression-direction="ltr">
    <itemref idref="p01"/>
    <itemref idref="p02"/>
  </spine>
</package>`

	// XHTML with linked CSS stylesheet (no inline viewport)
	p01HTML := `<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
  <meta charset="utf-8"/>
  <link href="../css/style.css" type="text/css" rel="stylesheet"/>
</head>
<body>
  <div class="page">
    <h1>Chapter One</h1>
    <p>Spider-Man swung through the city.</p>
  </div>
</body>
</html>`

	p02HTML := `<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
  <meta charset="utf-8"/>
  <link href="../css/style.css" type="text/css" rel="stylesheet"/>
</head>
<body>
  <div class="page">
    <p>The story continues here.</p>
  </div>
</body>
</html>`

	cssContent := `body {
  width: 855px;
  height: 1166px;
  margin: 0;
}
div.page {
  width: 855px;
  height: 1166px;
}`

	// Minimal valid JPEG (1x1 red pixel) — enough bytes to pass as a real image
	jpeg1x1 := []byte{
		0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01,
		0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0xFF, 0xC0, 0x00, 0x0B,
		0x08, 0x00, 0x01, 0x00, 0x01, 0x01, 0x11, 0x00, 0xFF, 0xC4, 0x00, 0x1F,
		0x00, 0x00, 0x01, 0x05, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x00, 0x00,
		0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06,
		0x07, 0x08, 0x09, 0x0A, 0x0B, 0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00,
		0x00, 0x3F, 0x00, 0xFB, 0xD9,
	}

	epubBytes := createTestEPUB(map[string][]byte{
		"META-INF/container.xml": []byte(containerXML),
		"OEBPS/content.opf":      []byte(opfNoLayout),
		"OEBPS/text/nav.xhtml":   []byte(p01HTML), // minimal nav, not used by IsPrePaginated
		"OEBPS/text/p01.xhtml":   []byte(p01HTML),
		"OEBPS/text/p02.xhtml":   []byte(p02HTML),
		"OEBPS/css/style.css":    []byte(cssContent),
		"OEBPS/images/001.jpg":   jpeg1x1,
	})

	zr, err := zip.NewReader(bytes.NewReader(epubBytes), int64(len(epubBytes)))
	if err != nil {
		t.Fatalf("zip new reader error: %v", err)
	}

	reader, err := epub.NewReader(zr)
	if err != nil {
		t.Fatalf("epub new reader error: %v", err)
	}

	// 1. IsPrePaginated must return true based on CSS detection alone
	if !reader.IsPrePaginated() {
		t.Errorf("expected IsPrePaginated() == true (CSS-only detection)")
	}

	// 2. ParseBook().Layout should reflect pre-paginated
	book, err := reader.ParseBook()
	if err != nil {
		t.Fatalf("parse book error: %v", err)
	}
	if book.Layout != "pre-paginated" {
		t.Errorf("expected book.Layout == 'pre-paginated', got '%s'", book.Layout)
	}

	// 3. Extracted chapters should carry page dimensions from CSS
	chapters, err := reader.ExtractChapters()
	if err != nil {
		t.Fatalf("extract chapters error: %v", err)
	}

	if len(chapters) < 2 {
		t.Fatalf("expected at least 2 chapters, got %d", len(chapters))
	}

	// First chapter should have CSS-detected dimensions
	if chapters[0].PageWidth == nil || *chapters[0].PageWidth != 855 {
		t.Errorf("expected chapter 0 PageWidth == 855, got %v", chapters[0].PageWidth)
	}
	if chapters[0].PageHeight == nil || *chapters[0].PageHeight != 1166 {
		t.Errorf("expected chapter 0 PageHeight == 1166, got %v", chapters[0].PageHeight)
	}
}

func TestFixedLayoutInlineStyleDetection(t *testing.T) {
	// EPUB with NO rendition:layout meta tag, NO external CSS file — but inline <style>
	// block sets fixed pixel dimensions on body/div. This matches Hoopla books that embed
	// styles directly in XHTML documents instead of using separate .css files.
	containerXML := `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	opfNoCSS := `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Hoopla Read Along Comic</dc:title>
  </metadata>
  <manifest>
    <item id="nav" href="text/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="p01" href="text/p01.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine page-progression-direction="ltr">
    <itemref idref="p01"/>
  </spine>
</package>`

	// XHTML with INLINE <style> block (no external CSS link) — Hoopla pattern
	p01HTMLWithStyle := `<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
  <meta charset="utf-8"/>
  <style type="text/css">
    @page { size: 855px 1166px; }
    body { width: 855px; height: 1166px; margin: 0; padding: 0; background: #fff; }
    div.page { width: 855px; height: 1166px; position: relative; overflow: hidden; }
  </style>
</head>
<body>
  <div class="page" id="spread-0">
    <img src="../images/plate.jpg" alt="Cover illustration"/>
  </div>
</body>
</html>`

	epubBytes := createTestEPUB(map[string][]byte{
		"META-INF/container.xml": []byte(containerXML),
		"OEBPS/content.opf":      []byte(opfNoCSS),
		"OEBPS/text/nav.xhtml":   []byte(p01HTMLWithStyle),
		"OEBPS/text/p01.xhtml":   []byte(p01HTMLWithStyle),
	})

	zr, err := zip.NewReader(bytes.NewReader(epubBytes), int64(len(epubBytes)))
	if err != nil {
		t.Fatalf("zip new reader error: %v", err)
	}

	reader, err := epub.NewReader(zr)
	if err != nil {
		t.Fatalf("epub new reader error: %v", err)
	}

	// IsPrePaginated must detect via inline <style> block dimensions
	if !reader.IsPrePaginated() {
		t.Errorf("expected IsPrePaginated() == true (inline style detection)")
	}

	// ParseBook().Layout should reflect pre-paginated
	book, err := reader.ParseBook()
	if err != nil {
		t.Fatalf("parse book error: %v", err)
	}
	if book.Layout != "pre-paginated" {
		t.Errorf("expected book.Layout == 'pre-paginated', got '%s'", book.Layout)
	}
}

func TestExtractChapters_EPUB2_NCX_TOC(t *testing.T) {
	containerXML := `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	opfXML := `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Potty Training in 3 Days</dc:title>
    <dc:creator>Brandi Brucks</dc:creator>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="ch1" href="text/step1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="text/step2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
  </spine>
</package>`

	ncxXML := `<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <navMap>
    <navPoint id="np1" playOrder="1">
      <navLabel><text>Step 1: Timing is Everything</text></navLabel>
      <content src="text/step1.xhtml"/>
    </navPoint>
    <navPoint id="np2" playOrder="2">
      <navLabel><text>Step 2: The Three Days</text></navLabel>
      <content src="text/step2.xhtml"/>
    </navPoint>
  </navMap>
</ncx>`

	ch1HTML := `<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Potty Training in 3 Days</title></head>
  <body>
    <p class="chapter-title">timing is everything</p>
    <p>Body text of step 1.</p>
  </body>
</html>`

	ch2HTML := `<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Potty Training in 3 Days</title></head>
  <body>
    <p class="chapter-title">the three days</p>
    <p>Body text of step 2.</p>
  </body>
</html>`

	epubBytes := createTestEPUB(map[string][]byte{
		"META-INF/container.xml": []byte(containerXML),
		"OEBPS/content.opf":      []byte(opfXML),
		"OEBPS/toc.ncx":          []byte(ncxXML),
		"OEBPS/text/step1.xhtml": []byte(ch1HTML),
		"OEBPS/text/step2.xhtml": []byte(ch2HTML),
	})

	zr, err := zip.NewReader(bytes.NewReader(epubBytes), int64(len(epubBytes)))
	if err != nil {
		t.Fatalf("zip new reader error: %v", err)
	}

	reader, err := epub.NewReader(zr)
	if err != nil {
		t.Fatalf("epub new reader error: %v", err)
	}

	chapters, err := reader.ExtractChapters()
	if err != nil {
		t.Fatalf("ExtractChapters error: %v", err)
	}

	if len(chapters) != 2 {
		t.Fatalf("expected 2 chapters, got %d", len(chapters))
	}

	if chapters[0].Title == nil || *chapters[0].Title != "Step 1: Timing is Everything" {
		t.Errorf("expected chapter 0 title 'Step 1: Timing is Everything', got %v", chapters[0].Title)
	}
	if chapters[1].Title == nil || *chapters[1].Title != "Step 2: The Three Days" {
		t.Errorf("expected chapter 1 title 'Step 2: The Three Days', got %v", chapters[1].Title)
	}
}

func TestExtractChapters_EPUB3_NAV_TOC(t *testing.T) {
	containerXML := `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OPS/package.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	opfXML := `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Asperger's Syndrome For Dummies</dc:title>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="flast" href="03_9780470660874-flast.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch1" href="06_9780470660874-ch01.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="flast"/>
    <itemref idref="ch1"/>
  </spine>
</package>`

	navHTML := `<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
  <head><title>Navigation</title></head>
  <body>
    <nav epub:type="toc" id="toc">
      <h1>Table of Contents</h1>
      <ol>
        <li><a href="03_9780470660874-flast.xhtml">Foreword</a></li>
        <li>
          <a href="06_9780470660874-ch01.xhtml#section1">Chapter 1: Looking at Autism</a>
          <ol>
            <li><a href="06_9780470660874-ch01.xhtml#sec1-1">What is Autism?</a></li>
          </ol>
        </li>
      </ol>
    </nav>
  </body>
</html>`

	flastHTML := `<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>03_9780470660874-flast</title></head>
  <body>
    <div class="heading">Foreword</div>
    <p>Foreword body text.</p>
  </body>
</html>`

	ch1HTML := `<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>06_9780470660874-ch01</title></head>
  <body>
    <div class="chapter">Chapter 1: Looking at Autism</div>
    <p>Chapter 1 body text.</p>
  </body>
</html>`

	epubBytes := createTestEPUB(map[string][]byte{
		"META-INF/container.xml":            []byte(containerXML),
		"OPS/package.opf":                   []byte(opfXML),
		"OPS/nav.xhtml":                     []byte(navHTML),
		"OPS/03_9780470660874-flast.xhtml": []byte(flastHTML),
		"OPS/06_9780470660874-ch01.xhtml":  []byte(ch1HTML),
	})

	zr, err := zip.NewReader(bytes.NewReader(epubBytes), int64(len(epubBytes)))
	if err != nil {
		t.Fatalf("zip new reader error: %v", err)
	}

	reader, err := epub.NewReader(zr)
	if err != nil {
		t.Fatalf("epub new reader error: %v", err)
	}

	chapters, err := reader.ExtractChapters()
	if err != nil {
		t.Fatalf("ExtractChapters error: %v", err)
	}

	if len(chapters) != 2 {
		t.Fatalf("expected 2 chapters, got %d", len(chapters))
	}

	if chapters[0].Title == nil || *chapters[0].Title != "Foreword" {
		t.Errorf("expected chapter 0 title 'Foreword', got %v", chapters[0].Title)
	}
	if chapters[1].Title == nil || *chapters[1].Title != "Chapter 1: Looking at Autism" {
		t.Errorf("expected chapter 1 title 'Chapter 1: Looking at Autism', got %v", chapters[1].Title)
	}
}

func TestExtractChapters_FallbackFiltersBookTitleAndFilenameDocTitles(t *testing.T) {
	containerXML := `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	opfXML := `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Self Published Guide</dc:title>
  </metadata>
  <manifest>
    <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch3" href="ch3.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
    <itemref idref="ch3"/>
  </spine>
</package>`

	// ch1: title matches book title, no heading in body -> Title should be nil
	ch1HTML := `<html><head><title>Self Published Guide</title></head><body><p>Intro text</p></body></html>`
	// ch2: title matches filename, body has h2 -> Title should be the h2
	ch2HTML := `<html><head><title>ch2.xhtml</title></head><body><h2>Real Chapter Heading</h2><p>Content</p></body></html>`
	// ch3: title is a valid unique section title -> Title should be the docTitle
	ch3HTML := `<html><head><title>Custom Section Name</title></head><body><p>Content</p></body></html>`

	epubBytes := createTestEPUB(map[string][]byte{
		"META-INF/container.xml": []byte(containerXML),
		"content.opf":            []byte(opfXML),
		"ch1.xhtml":              []byte(ch1HTML),
		"ch2.xhtml":              []byte(ch2HTML),
		"ch3.xhtml":              []byte(ch3HTML),
	})

	zr, err := zip.NewReader(bytes.NewReader(epubBytes), int64(len(epubBytes)))
	if err != nil {
		t.Fatalf("zip new reader error: %v", err)
	}

	reader, err := epub.NewReader(zr)
	if err != nil {
		t.Fatalf("epub new reader error: %v", err)
	}

	chapters, err := reader.ExtractChapters()
	if err != nil {
		t.Fatalf("ExtractChapters error: %v", err)
	}

	if len(chapters) != 3 {
		t.Fatalf("expected 3 chapters, got %d", len(chapters))
	}

	if chapters[0].Title != nil {
		t.Errorf("expected chapter 0 title to be nil (not book title), got %s", *chapters[0].Title)
	}
	if chapters[1].Title == nil || *chapters[1].Title != "Real Chapter Heading" {
		t.Errorf("expected chapter 1 title 'Real Chapter Heading', got %v", chapters[1].Title)
	}
	if chapters[2].Title == nil || *chapters[2].Title != "Custom Section Name" {
		t.Errorf("expected chapter 2 title 'Custom Section Name', got %v", chapters[2].Title)
	}
}

func TestExtractChapters_URLEncodedAndNestedTOC(t *testing.T) {
	containerXML := `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	opfXML := `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Nested Book</dc:title>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="ch1" href="text/Chapter%201.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="ch1"/>
  </spine>
</package>`

	ncxXML := `<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <navMap>
    <navPoint id="np1" playOrder="1">
      <navLabel><text>Chapter 1: The Adventure Begins</text></navLabel>
      <content src="text/Chapter%201.xhtml#start"/>
    </navPoint>
  </navMap>
</ncx>`

	ch1HTML := `<html><head><title>Nested Book</title></head><body><p>Adventure text.</p></body></html>`

	epubBytes := createTestEPUB(map[string][]byte{
		"META-INF/container.xml":        []byte(containerXML),
		"OEBPS/content.opf":             []byte(opfXML),
		"OEBPS/toc.ncx":                 []byte(ncxXML),
		"OEBPS/text/Chapter 1.xhtml":    []byte(ch1HTML),
	})

	zr, err := zip.NewReader(bytes.NewReader(epubBytes), int64(len(epubBytes)))
	if err != nil {
		t.Fatalf("zip new reader error: %v", err)
	}

	reader, err := epub.NewReader(zr)
	if err != nil {
		t.Fatalf("epub new reader error: %v", err)
	}

	chapters, err := reader.ExtractChapters()
	if err != nil {
		t.Fatalf("ExtractChapters error: %v", err)
	}

	if len(chapters) != 1 {
		t.Fatalf("expected 1 chapter, got %d", len(chapters))
	}

	if chapters[0].Title == nil || *chapters[0].Title != "Chapter 1: The Adventure Begins" {
		t.Errorf("expected chapter 0 title 'Chapter 1: The Adventure Begins', got %v", chapters[0].Title)
	}
}

func TestExtractPageDimensions_SVGViewBox(t *testing.T) {
	svgHTML := `<!DOCTYPE html><html><head><title>Page</title></head><body>
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1200 800" width="100%" height="100%">
  <image href="../images/p1.jpg" width="1200" height="800"/>
</svg></body></html>`

	w, h := epub.ExtractPageDimensions(svgHTML)
	if w == nil || *w != 1200 {
		t.Errorf("expected width 1200, got %v", w)
	}
	if h == nil || *h != 800 {
		t.Errorf("expected height 800, got %v", h)
	}
}

func TestRewritePageHTML(t *testing.T) {
	rawHTML := `<!DOCTYPE html>
<html>
<head>
  <link rel="stylesheet" href="../css/styles.css" type="text/css"/>
</head>
<body>
  <div style="position: relative; width: 1024px; height: 768px;">
    <img src="../images/artwork.jpg" style="position: absolute; left: 0; top: 0; z-index: -1;" />
    <div style="position: absolute; left: 50px; top: 100px; z-index: 2;">
      <p>Hello Story</p>
    </div>
  </div>
</body>
</html>`

	bookID := "test-book-123"
	chapterHref := "OEBPS/text/page01.xhtml"
	pageWidth := 1024
	pageHeight := 768

	rewritten := epub.RewritePageHTML(rawHTML, bookID, chapterHref, &pageWidth, &pageHeight)

	// Verify relative asset URLs are rewritten to Shelfd API endpoints
	expectedCSS := `/api/v1/books/test-book-123/assets/OEBPS/css/styles.css`
	if !strings.Contains(rewritten, expectedCSS) {
		t.Errorf("expected rewritten CSS url %s, got:\n%s", expectedCSS, rewritten)
	}

	expectedImg := `/api/v1/books/test-book-123/assets/OEBPS/images/artwork.jpg`
	if !strings.Contains(rewritten, expectedImg) {
		t.Errorf("expected rewritten image url %s, got:\n%s", expectedImg, rewritten)
	}

	// Verify negative z-index is normalized to 1
	if strings.Contains(rewritten, "z-index: -1") {
		t.Errorf("expected negative z-index to be normalized to positive")
	}
	if !strings.Contains(rewritten, "z-index: 1") {
		t.Errorf("expected z-index: 1 for background image")
	}

	if !strings.Contains(rewritten, `content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no"`) {
		t.Errorf("expected device-width viewport meta tag, got:\n%s", rewritten)
	}
	if !strings.Contains(rewritten, `data-shelfd-page-width="1024" data-shelfd-page-height="768"`) {
		t.Errorf("expected data-shelfd-page-width/height attributes on viewport meta tag")
	}
	if !strings.Contains(rewritten, `window.__shelfdFitPage`) {
		t.Errorf("expected window.__shelfdFitPage hook in rewritten HTML")
	}

	// Verify paper canvas default background color is #ffffff rather than transparent
	if !strings.Contains(rewritten, "background-color: #ffffff;") {
		t.Errorf("expected background-color: #ffffff; for paper canvas default")
	}
	if strings.Contains(rewritten, "background-color: transparent") {
		t.Errorf("did not expect background-color: transparent")
	}
}

func TestRewritePageHTML_NormalizesSelfClosingTagsAndInlineSpanWhitespace(t *testing.T) {
	rawHTML := `<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
  <title/>
  <link rel="stylesheet" href="../css/idGeneratedStyles.css" type="text/css"/>
</head>
<body style="width:5310px;height:8600px">
  <div class="empty-layer"/>
  <p class="tx ParaOverride-1">
    <span class="CharOverride-7 _idTextSpan3716" style="position:absolute;top:60.82px;left:270px;">“
      
      <span class="audio" id="word1">Look</span>
    </span>
    <span class="CharOverride-7 _idTextSpan3758" style="position:absolute;top:1860.82px;left:270px;">“
      
      <span class="audio" id="word2">T</span>-
      
      <span class="audio" id="word3">t</span>-
      
      <span class="audio" id="word4">trash</span>?”
    </span>
    <span class="CharOverride-7 _idTextSpan859" style="position:absolute;top:4380.82px;left:5310px;" data-loc="227"/>
    <span class="CharOverride-7 _idTextSpan860" style="position:absolute;top:4740.82px;left:0px;" data-loc="228">
      <span class="audio" id="word5">The</span>
    </span>
  </p>
  <img src="../images/bg.jpg" />
</body>
</html>`

	pw := 5310
	ph := 8600
	rewritten := epub.RewritePageHTML(rawHTML, "book-ts4", "OEBPS/xhtml/Toy_Story_4-9.xhtml", &pw, &ph)

	if !strings.Contains(rewritten, "<title></title>") {
		t.Errorf("expected self-closing <title/> to expand to <title></title>, got:\n%s", rewritten)
	}
	if !strings.Contains(rewritten, `<div class="empty-layer"></div>`) {
		t.Errorf("expected self-closing <div/> to expand to <div></div>, got:\n%s", rewritten)
	}
	if !strings.Contains(rewritten, `data-loc="227"></span>`) {
		t.Errorf("expected self-closing <span .../> to expand to <span ...></span>, got:\n%s", rewritten)
	}
	if strings.Contains(rewritten, "</img>") || strings.Contains(rewritten, "</link>") {
		t.Errorf("expected HTML void elements img and link not to have closing tags, got:\n%s", rewritten)
	}
	if !strings.Contains(rewritten, `“<span class="audio" id="word1">Look</span>`) {
		t.Errorf("expected newline after opening quote to be removed before <span, got:\n%s", rewritten)
	}
	if !strings.Contains(rewritten, `<span class="audio" id="word2">T</span>-<span class="audio" id="word3">t</span>-<span class="audio" id="word4">trash</span>`) {
		t.Errorf("expected newlines after hyphens to be removed before <span, got:\n%s", rewritten)
	}
}

func TestExtractChapters_SelfClosingTitleAndOdnormSpanWhitespace(t *testing.T) {
	containerXML := `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	opfXML := `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Toy Story 4</dc:title>
    <meta property="rendition:layout">pre-paginated</meta>
  </metadata>
  <manifest>
    <item id="p1" href="xhtml/page1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="p1"/>
  </spine>
</package>`

	page1XHTML := `<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
  <title/>
  <meta name="viewport" content="width=576, height=576"/>
</head>
<body>
  <p class="tx ParaOverride-1">
    <span class="_idTextSpan1">“
      
      <span class="audio" id="word1">Look</span>,
    </span>
    <span class="_idTextSpan2">
      <span class="audio" id="word2">T</span>-
      
      <span class="audio" id="word3">trash</span>—
      
      <span class="audio" id="word4">Forky</span>!”
    </span>
  </p>
</body>
</html>`

	epubBytes := createTestEPUB(map[string][]byte{
		"META-INF/container.xml":  []byte(containerXML),
		"OEBPS/content.opf":       []byte(opfXML),
		"OEBPS/xhtml/page1.xhtml": []byte(page1XHTML),
	})

	zr, err := zip.NewReader(bytes.NewReader(epubBytes), int64(len(epubBytes)))
	if err != nil {
		t.Fatalf("zip new reader error: %v", err)
	}

	reader, err := epub.NewReader(zr)
	if err != nil {
		t.Fatalf("epub new reader error: %v", err)
	}

	chapters, err := reader.ExtractChapters()
	if err != nil {
		t.Fatalf("ExtractChapters error: %v", err)
	}
	if len(chapters) != 1 {
		t.Fatalf("expected 1 chapter, got %d", len(chapters))
	}
	if chapters[0].Title != nil {
		t.Errorf("expected nil chapter title for empty <title/>, got %q", *chapters[0].Title)
	}
	expectedPlain := "“Look, T-trash—Forky!”"
	if chapters[0].ContentPlain != expectedPlain {
		t.Errorf("expected ContentPlain %q, got %q", expectedPlain, chapters[0].ContentPlain)
	}
}

func TestRewritePageHTMLShelfdBridge(t *testing.T) {
	pw, ph := 600, 800
	raw := `<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><link rel="stylesheet" href="css/page.css"/></head>
<body><div class="spread"><img src="img/p1.jpg"/><span id="frag-1">Hello</span></div></body>
</html>`
	rewritten := epub.RewritePageHTML(raw, "book-123", "OEBPS/xhtml/page1.xhtml", &pw, &ph)
	for _, needle := range []string{
		"/api/v1/books/book-123/assets/OEBPS/xhtml/css/page.css",
		"/api/v1/books/book-123/assets/OEBPS/xhtml/img/p1.jpg",
		"window.ShelfdBridge",
		"shelfd:readalong-click",
		"fragmentIds:",
		"elementsFromPoint",
		"xml:id",
		`[data-shelfd-word="true"]`,
		"cursor: pointer;",
		"shelfd:toggle-controls",
		"shelfd:swipe",
		"relX:",
	} {
		if !strings.Contains(rewritten, needle) {
			t.Errorf("expected rewritten HTML to contain %q", needle)
		}
	}
}

func TestRewritePageHTML_StripsOriginalFixedViewportAndInferredDimensions(t *testing.T) {
	raw := `<!DOCTYPE html>
<html>
<head>
  <meta name="viewport" content="width=1024, height=1024"/>
  <link rel="stylesheet" href="../css/page.css"/>
</head>
<body style="width:1024px;height:1024px">
  <div class="spread"><img src="../img/cover.jpg"/></div>
</body>
</html>`

	rewritten := epub.RewritePageHTML(raw, "book-spidey", "OEBPS/xhtml/cover.xhtml", nil, nil)
	if strings.Contains(rewritten, `content="width=1024`) {
		t.Fatalf("expected original fixed-pixel viewport meta to be stripped, got:\n%s", rewritten)
	}
	if !strings.Contains(rewritten, `data-shelfd-page-width="1024" data-shelfd-page-height="1024"`) {
		t.Errorf("expected inferred 1024x1024 dimensions in rewritten meta tag, got:\n%s", rewritten)
	}
	cssIdx := strings.Index(rewritten, `/api/v1/books/book-spidey/assets/OEBPS/css/page.css`)
	styleIdx := strings.Index(rewritten, `transform-origin: 0 0 !important;`)
	if cssIdx < 0 || styleIdx < 0 || styleIdx < cssIdx {
		t.Errorf("expected containment style to be injected after linked EPUB stylesheets (cssIdx=%d, styleIdx=%d)", cssIdx, styleIdx)
	}
}

func TestExtractChapters_LinkedStylesheetAndInlineBodyDimensions(t *testing.T) {
	containerXML := `<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	opfXML := `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Spidey Storybook</dc:title>
    <meta property="rendition:layout">pre-paginated</meta>
  </metadata>
  <manifest>
    <item id="css" href="css/idGeneratedStyles.css" media-type="text/css"/>
    <item id="p1" href="xhtml/cover.xhtml" media-type="application/xhtml+xml"/>
    <item id="p2" href="xhtml/page2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="p1"/>
    <itemref idref="p2"/>
  </spine>
</package>`

	cssBytes := []byte(`body { margin: 0; width: 768px; height: 1024px; }`)
	coverXHTML := `<!DOCTYPE html><html><head><link rel="stylesheet" href="../css/idGeneratedStyles.css"/></head><body><img src="../img/cover.jpg"/></body></html>`
	page2XHTML := `<!DOCTYPE html><html><head><title/></head><body style="max-width:none;width:1200px;height:900px"><p>Webs out!</p></body></html>`

	epubBytes := createTestEPUB(map[string][]byte{
		"META-INF/container.xml":            []byte(containerXML),
		"OEBPS/content.opf":                 []byte(opfXML),
		"OEBPS/css/idGeneratedStyles.css":   cssBytes,
		"OEBPS/xhtml/cover.xhtml":           []byte(coverXHTML),
		"OEBPS/xhtml/page2.xhtml":           []byte(page2XHTML),
	})

	zr, err := zip.NewReader(bytes.NewReader(epubBytes), int64(len(epubBytes)))
	if err != nil {
		t.Fatalf("zip reader: %v", err)
	}
	reader, err := epub.NewReader(zr)
	if err != nil {
		t.Fatalf("epub reader: %v", err)
	}
	chapters, err := reader.ExtractChapters()
	if err != nil {
		t.Fatalf("ExtractChapters: %v", err)
	}
	if len(chapters) != 2 {
		t.Fatalf("expected 2 chapters, got %d", len(chapters))
	}
	if chapters[0].PageWidth == nil || *chapters[0].PageWidth != 768 || chapters[0].PageHeight == nil || *chapters[0].PageHeight != 1024 {
		t.Errorf("expected cover dimensions 768x1024 from linked CSS, got %vx%v", chapters[0].PageWidth, chapters[0].PageHeight)
	}
	if chapters[1].PageWidth == nil || *chapters[1].PageWidth != 1200 || chapters[1].PageHeight == nil || *chapters[1].PageHeight != 900 {
		t.Errorf("expected page2 dimensions 1200x900 from inline body style, got %vx%v", chapters[1].PageWidth, chapters[1].PageHeight)
	}
}

func TestRewritePageHTML_LocksScrollOnFixedLayoutPages(t *testing.T) {
	pw, ph := 1024, 1536
	raw := `<!DOCTYPE html>
<html>
<head><title>Page 1</title></head>
<body><div style="width:1024px;height:1536px"><span id="w1">Hello</span></div></body>
</html>`

	rewritten := epub.RewritePageHTML(raw, "book-scroll-lock", "OEBPS/xhtml/page1.xhtml", &pw, &ph)

	for _, needle := range []string{
		"position: fixed !important;",
		"inset: 0 !important;",
		"overflow: clip !important;",
		"overscroll-behavior: none !important;",
		"touch-action: none !important;",
		"background-color: #ffffff;",
		"transform-origin: 0 0 !important;",
		"touchmove",
		"wheel",
		"__shelfdResetScroll",
		"shelfd:swipe",
		"shelfd:readalong-click",
	} {
		if !strings.Contains(rewritten, needle) {
			t.Errorf("expected rewritten HTML to contain %q", needle)
		}
	}
	if strings.Contains(rewritten, "bs.setProperty('position', 'absolute', 'important')") {
		t.Errorf("expected fit() not to use position: absolute")
	}
}

func TestRewritePageHTMLWithTokenAndCSSAssetURLs(t *testing.T) {
	pw, ph := 800, 1000
	rawHTML := `<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:xlink="http://www.w3.org/1999/xlink">
<head>
  <link rel="stylesheet" href="../css/style.css?v=2#top"/>
  <style>.hero { background-image: url('../img/bg.png?size=lg#card'); }</style>
</head>
<body>
  <img src="../img/cover.jpg?q=1#fig"/>
  <svg><image xlink:href="../img/plate.png"/><image href="#local-symbol"/></svg>
  <img src="data:image/png;base64,AAAA"/>
  <img src="https://cdn.example.com/ext.png"/>
  <audio><source src="../audio/clip.mp3"/></audio>
  <img src="/api/v1/books/b1/assets/OEBPS/img/already.png"/>
</body>
</html>`

	tokenized := epub.RewritePageHTMLWithToken(rawHTML, "b1", "OEBPS/xhtml/page1.xhtml", &pw, &ph, "tok123")
	for _, want := range []string{
		"/api/v1/books/b1/assets/OEBPS/css/style.css?v=2&token=tok123#top",
		"url('/api/v1/books/b1/assets/OEBPS/img/bg.png?size=lg&token=tok123#card')",
		"/api/v1/books/b1/assets/OEBPS/img/cover.jpg?q=1&token=tok123#fig",
		"/api/v1/books/b1/assets/OEBPS/img/plate.png?token=tok123",
		"/api/v1/books/b1/assets/OEBPS/audio/clip.mp3?token=tok123",
		"/api/v1/books/b1/assets/OEBPS/img/already.png?token=tok123",
		`href="#local-symbol"`,
		`src="data:image/png;base64,AAAA"`,
		`src="https://cdn.example.com/ext.png"`,
	} {
		if !strings.Contains(tokenized, want) {
			t.Errorf("expected tokenized HTML to contain %q\nfull output:\n%s", want, tokenized)
		}
	}

	plain := epub.RewritePageHTMLWithToken(rawHTML, "b1", "OEBPS/xhtml/page1.xhtml", &pw, &ph, "")
	if strings.Contains(plain, "token=") {
		t.Errorf("expected empty mediaToken not to append token= parameter")
	}

	rawCSS := `@font-face { src: url('../fonts/book.woff2?v=1#iefix'); }
.bg { background: url('/api/v1/books/b1/assets/OEBPS/img/dot.png'); }
.ext { background: url('https://cdn.example.com/a.png'); }
.hash { clip-path: url('#clip1'); }`
	rewrittenCSS := epub.RewriteCSSAssetURLs(rawCSS, "b1", "OEBPS/css/style.css", "tok123")
	for _, want := range []string{
		"url('/api/v1/books/b1/assets/OEBPS/fonts/book.woff2?v=1&token=tok123#iefix')",
		"url('/api/v1/books/b1/assets/OEBPS/img/dot.png?token=tok123')",
		"url('https://cdn.example.com/a.png')",
		"url('#clip1')",
	} {
		if !strings.Contains(rewrittenCSS, want) {
			t.Errorf("expected rewritten CSS to contain %q\nfull CSS:\n%s", want, rewrittenCSS)
		}
	}
}

