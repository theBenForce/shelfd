package api_test

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"log/slog"
	"math"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"golang.org/x/crypto/bcrypt"

	"github.com/shelfd/shelfd/internal/api"
	"github.com/shelfd/shelfd/internal/config"
	"github.com/shelfd/shelfd/internal/database"
	"github.com/shelfd/shelfd/internal/events"
	"github.com/shelfd/shelfd/internal/jobs"
	"github.com/shelfd/shelfd/internal/readalong"
	"github.com/shelfd/shelfd/internal/repository"
	"github.com/shelfd/shelfd/internal/scanner"
	"github.com/shelfd/shelfd/internal/ulid"
	"github.com/shelfd/shelfd/internal/worker"
)

func buildReadalongEPUB(t *testing.T, title, author string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)

	mh := &zip.FileHeader{Name: "mimetype", Method: zip.Store}
	mw, _ := zw.CreateHeader(mh)
	_, _ = mw.Write([]byte("application/epub+zip"))

	cw, _ := zw.Create("META-INF/container.xml")
	_, _ = cw.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))

	creatorTag := ""
	if author != "" {
		creatorTag = `<dc:creator>` + author + `</dc:creator>`
	}

	opfw, _ := zw.Create("OEBPS/content.opf")
	_, _ = opfw.Write([]byte(`<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">urn:isbn:9780001112223</dc:identifier>
    <dc:title>` + title + `</dc:title>
    ` + creatorTag + `
    <meta property="rendition:layout">pre-paginated</meta>
    <meta property="media:active-class">-epub-media-overlay-active</meta>
    <meta property="media:playback-active-class">-epub-media-overlay-playing</meta>
    <meta property="media:duration" refines="#ov1">0:00:04.000</meta>
    <meta property="media:duration" refines="#ov2">0:00:05.000</meta>
    <meta property="media:duration">0:00:09.000</meta>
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
</package>`))

	p1, _ := zw.Create("OEBPS/xhtml/page01.xhtml")
	_, _ = p1.Write([]byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p><span id="w1">Four</span> <span id="w2">silly</span> <span id="w3">skeletons</span></p></body></html>`))

	p2, _ := zw.Create("OEBPS/xhtml/page02.xhtml")
	_, _ = p2.Write([]byte(`<!DOCTYPE html><html><head><meta name="viewport" content="width=600, height=800"/></head><body><p><span id="w4">dancing</span> <span id="w5">in</span> <span id="w6">the</span> <span id="w7">night!</span></p></body></html>`))

	s1, _ := zw.Create("OEBPS/smil/page01.smil")
	_, _ = s1.Write([]byte(`<?xml version="1.0" encoding="UTF-8"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0">
  <body>
    <par id="par1"><text src="../xhtml/page01.xhtml#w1"/><audio src="../audio/p1.mp3" clipBegin="0:00:00.000" clipEnd="0:00:01.200"/></par>
    <par id="par2"><text src="../xhtml/page01.xhtml#w2"/><audio src="../audio/p1.mp3" clipBegin="0:00:01.200" clipEnd="0:00:02.400"/></par>
    <par id="par3"><text src="../xhtml/page01.xhtml#w3"/><audio src="../audio/p1.mp3" clipBegin="0:00:02.400" clipEnd="0:00:04.000"/></par>
  </body>
</smil>`))

	s2, _ := zw.Create("OEBPS/smil/page02.smil")
	_, _ = s2.Write([]byte(`<?xml version="1.0" encoding="UTF-8"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0">
  <body>
    <par id="par4"><text src="../xhtml/page02.xhtml#w4"/><audio src="../audio/p2.mp3" clipBegin="0:00:00.000" clipEnd="0:00:02.000"/></par>
    <par id="par5"><text src="../xhtml/page02.xhtml#w5"/><audio src="../audio/p2.mp3" clipBegin="0:00:02.000" clipEnd="0:00:03.000"/></par>
    <par id="par6"><text src="../xhtml/page02.xhtml#w6"/><audio src="../audio/p2.mp3" clipBegin="0:00:03.000" clipEnd="0:00:04.000"/></par>
    <par id="par7"><text src="../xhtml/page02.xhtml#w7"/><audio src="../audio/p2.mp3" clipBegin="0:00:04.000" clipEnd="0:00:05.000"/></par>
  </body>
</smil>`))

	_ = zw.Close()
	return buf.Bytes()
}

func TestAPI_ReadalongStageUpload_MatchLinkDedupeAndTimeline(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	token := f.loginAndGetToken(t)

	// Step 1: POST the epub via /api/v1/books/upload (even with missing author in EPUB to test @ART author update)
	epubBytes := buildReadalongEPUB(t, "Four Silly Skeletons!", "")
	var epubBody bytes.Buffer
	epubMpw := multipart.NewWriter(&epubBody)
	epubPart, _ := epubMpw.CreateFormFile("file", "four_silly_skeletons.epub")
	_, _ = epubPart.Write(epubBytes)
	_ = epubMpw.Close()

	uploadReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload", &epubBody)
	uploadReq.Header.Set("Authorization", "Bearer "+token)
	uploadReq.Header.Set("Content-Type", epubMpw.FormDataContentType())
	uploadRec := httptest.NewRecorder()
	f.handler.ServeHTTP(uploadRec, uploadReq)
	if uploadRec.Code != http.StatusAccepted {
		t.Fatalf("expected 202 Accepted on EPUB upload, got %d: %s", uploadRec.Code, uploadRec.Body.String())
	}

	// Step 2: POST the read-along audio with cover via /api/v1/books/upload/stage
	audioBytes := createSyntheticMP3("Four Silly Skeletons", "Mark Sperring & Sue Hendra", "Jane Narrator", 9000, nil)
	coverBytes := []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 'J', 'F', 'I', 'F', 0x01, 0x02}

	var stageBody bytes.Buffer
	stageMpw := multipart.NewWriter(&stageBody)
	audioPart, _ := stageMpw.CreateFormFile("file", "four_silly_skeletons.m4b")
	_, _ = audioPart.Write(audioBytes)
	coverPart, _ := stageMpw.CreateFormFile("cover", "cover.jpg")
	_, _ = coverPart.Write(coverBytes)
	_ = stageMpw.Close()

	stageReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", &stageBody)
	stageReq.Header.Set("Authorization", "Bearer "+token)
	stageReq.Header.Set("Content-Type", stageMpw.FormDataContentType())
	stageRec := httptest.NewRecorder()
	f.handler.ServeHTTP(stageRec, stageReq)
	if stageRec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on stage upload, got %d: %s", stageRec.Code, stageRec.Body.String())
	}

	var stageResp1 struct {
		ID          string `json:"id"`
		JobID       string `json:"job_id"`
		Status      string `json:"status"`
		IsDuplicate bool   `json:"is_duplicate"`
		HasCover    bool   `json:"has_cover"`
	}
	if err := json.Unmarshal(stageRec.Body.Bytes(), &stageResp1); err != nil {
		t.Fatalf("unmarshal stageResp1: %v", err)
	}
	if stageResp1.IsDuplicate {
		t.Errorf("expected first read-along upload to have is_duplicate = false")
	}
	if !stageResp1.HasCover {
		t.Errorf("expected has_cover = true")
	}

	// Acceptance Criterion 1: GET /api/v1/books?title=<t>&author=<a> ->
	// exactly ONE book entry for the title, with the audio linked (has_readalong true, duration > 0), author = the @ART value.
	lookupURL := "/api/v1/books?title=" + url.QueryEscape("Four Silly Skeletons") + "&author=" + url.QueryEscape("Mark Sperring & Sue Hendra")
	listReq := httptest.NewRequest(http.MethodGet, lookupURL, nil)
	listReq.Header.Set("Authorization", "Bearer "+token)
	listRec := httptest.NewRecorder()
	f.handler.ServeHTTP(listRec, listReq)
	if listRec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on GET /api/v1/books, got %d: %s", listRec.Code, listRec.Body.String())
	}

	var listResp struct {
		Books []api.BookListItem `json:"books"`
		Total int                `json:"total"`
	}
	if err := json.Unmarshal(listRec.Body.Bytes(), &listResp); err != nil {
		t.Fatalf("unmarshal listResp: %v", err)
	}
	if len(listResp.Books) != 1 || listResp.Total != 1 {
		t.Fatalf("expected exactly 1 book entry, got %d (total=%d): %+v", len(listResp.Books), listResp.Total, listResp.Books)
	}

	bookItem := listResp.Books[0]
	if !bookItem.HasReadalong {
		t.Errorf("expected has_readalong = true on linked book")
	}
	if bookItem.BookType != "ebook" && bookItem.BookType != "" {
		t.Errorf("expected primary book_type to remain ebook, got %q", bookItem.BookType)
	}
	if bookItem.DurationSeconds == nil || *bookItem.DurationSeconds <= 0 {
		t.Errorf("expected duration_seconds > 0, got %v", bookItem.DurationSeconds)
	}
	if len(bookItem.Authors) == 0 || bookItem.Authors[0].Name != "Mark Sperring & Sue Hendra" {
		t.Errorf("expected author 'Mark Sperring & Sue Hendra', got %+v", bookItem.Authors)
	}

	// Acceptance Criterion 2: Re-POST the same m4b -> is_duplicate: true, no second entry.
	var stageBody2 bytes.Buffer
	stageMpw2 := multipart.NewWriter(&stageBody2)
	audioPart2, _ := stageMpw2.CreateFormFile("file", "four_silly_skeletons.m4b")
	_, _ = audioPart2.Write(audioBytes)
	_ = stageMpw2.Close()

	stageReq2 := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload/stage", &stageBody2)
	stageReq2.Header.Set("Authorization", "Bearer "+token)
	stageReq2.Header.Set("Content-Type", stageMpw2.FormDataContentType())
	stageRec2 := httptest.NewRecorder()
	f.handler.ServeHTTP(stageRec2, stageReq2)
	if stageRec2.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on second stage upload, got %d: %s", stageRec2.Code, stageRec2.Body.String())
	}

	var stageResp2 struct {
		IsDuplicate bool `json:"is_duplicate"`
	}
	if err := json.Unmarshal(stageRec2.Body.Bytes(), &stageResp2); err != nil {
		t.Fatalf("unmarshal stageResp2: %v", err)
	}
	if !stageResp2.IsDuplicate {
		t.Errorf("expected re-POST of read-along audio to return is_duplicate = true")
	}

	// Verify still only 1 book in library
	allBooksReq := httptest.NewRequest(http.MethodGet, "/api/v1/books", nil)
	allBooksReq.Header.Set("Authorization", "Bearer "+token)
	allBooksRec := httptest.NewRecorder()
	f.handler.ServeHTTP(allBooksRec, allBooksReq)
	var allBooksResp struct {
		Total int `json:"total"`
	}
	_ = json.Unmarshal(allBooksRec.Body.Bytes(), &allBooksResp)
	if allBooksResp.Total != 1 {
		t.Fatalf("expected total books = 1 after duplicate re-POST, got %d", allBooksResp.Total)
	}

	// Verify GET /api/v1/books/{id}/readalong returns the SMIL Media Overlays timeline
	raReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/"+bookItem.ID+"/readalong", nil)
	raReq.Header.Set("Authorization", "Bearer "+token)
	raRec := httptest.NewRecorder()
	f.handler.ServeHTTP(raRec, raReq)
	if raRec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on GET /readalong, got %d: %s", raRec.Code, raRec.Body.String())
	}

	var raResp api.ReadalongResponse
	if err := json.Unmarshal(raRec.Body.Bytes(), &raResp); err != nil {
		t.Fatalf("unmarshal ReadalongResponse: %v", err)
	}
	if !raResp.HasReadalong || !raResp.HasMediaOverlays {
		t.Errorf("expected HasReadalong=true and HasMediaOverlays=true, got %+v", raResp)
	}
	if len(raResp.Segments) != 7 {
		t.Fatalf("expected 7 SMIL segments, got %d", len(raResp.Segments))
	}
	if raResp.Segments[0].FragmentID != "w1" || raResp.Segments[0].Text != "Four" || raResp.Segments[0].ChapterIndex != 1 {
		t.Errorf("unexpected first segment: %+v", raResp.Segments[0])
	}
	if raResp.Segments[3].FragmentID != "w4" || raResp.Segments[3].Text != "dancing" || raResp.Segments[3].ChapterIndex != 2 || raResp.Segments[3].GlobalBegin != 4.0 {
		t.Errorf("unexpected page 2 segment: %+v", raResp.Segments[3])
	}

	// Verify GET /api/v1/books/{id}/audio streams the linked audio file
	streamReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/"+bookItem.ID+"/audio", nil)
	streamReq.Header.Set("Authorization", "Bearer "+token)
	streamRec := httptest.NewRecorder()
	f.handler.ServeHTTP(streamRec, streamReq)
	if streamRec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK streaming linked read-along audio, got %d: %s", streamRec.Code, streamRec.Body.String())
	}
}

func TestAPI_ReadalongEmbeddedMultiTrackAudioTracks(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	token := f.loginAndGetToken(t)

	epubBytes := buildReadalongEPUB(t, "Multi-Track Read-Along", "Test Author")
	var epubBody bytes.Buffer
	epubMpw := multipart.NewWriter(&epubBody)
	epubPart, _ := epubMpw.CreateFormFile("file", "multitrack.epub")
	_, _ = epubPart.Write(epubBytes)
	_ = epubMpw.Close()

	uploadReq := httptest.NewRequest(http.MethodPost, "/api/v1/books/upload", &epubBody)
	uploadReq.Header.Set("Authorization", "Bearer "+token)
	uploadReq.Header.Set("Content-Type", epubMpw.FormDataContentType())
	uploadRec := httptest.NewRecorder()
	f.handler.ServeHTTP(uploadRec, uploadReq)
	if uploadRec.Code != http.StatusAccepted {
		t.Fatalf("expected 202 Accepted on EPUB upload, got %d: %s", uploadRec.Code, uploadRec.Body.String())
	}
	if _, err := f.uploadWorker.ProcessNext(context.Background()); err != nil {
		t.Fatalf("ProcessNext upload failed: %v", err)
	}

	listReq := httptest.NewRequest(http.MethodGet, "/api/v1/books", nil)
	listReq.Header.Set("Authorization", "Bearer "+token)
	listRec := httptest.NewRecorder()
	f.handler.ServeHTTP(listRec, listReq)
	var listResp struct {
		Books []api.BookListItem `json:"books"`
	}
	if err := json.Unmarshal(listRec.Body.Bytes(), &listResp); err != nil || len(listResp.Books) != 1 {
		t.Fatalf("expected 1 uploaded book, got %d (err=%v)", len(listResp.Books), err)
	}
	bookID := listResp.Books[0].ID

	raReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/"+bookID+"/readalong", nil)
	raReq.Header.Set("Authorization", "Bearer "+token)
	raRec := httptest.NewRecorder()
	f.handler.ServeHTTP(raRec, raReq)
	if raRec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK on GET /readalong, got %d: %s", raRec.Code, raRec.Body.String())
	}

	var raResp api.ReadalongResponse
	if err := json.Unmarshal(raRec.Body.Bytes(), &raResp); err != nil {
		t.Fatalf("unmarshal ReadalongResponse: %v", err)
	}
	if len(raResp.AudioTracks) != 2 {
		t.Fatalf("expected 2 embedded audio_tracks, got %d: %+v", len(raResp.AudioTracks), raResp.AudioTracks)
	}
	wantTrack0 := "/api/v1/books/" + bookID + "/assets/OEBPS/audio/p1.mp3"
	wantTrack1 := "/api/v1/books/" + bookID + "/assets/OEBPS/audio/p2.mp3"
	if raResp.AudioTracks[0].StreamURL != wantTrack0 || raResp.AudioTracks[0].GlobalBegin != 0.0 || raResp.AudioTracks[0].GlobalEnd != 4.0 {
		t.Errorf("unexpected track[0]: %+v", raResp.AudioTracks[0])
	}
	if raResp.AudioTracks[1].StreamURL != wantTrack1 || raResp.AudioTracks[1].GlobalBegin != 4.0 || raResp.AudioTracks[1].GlobalEnd != 9.0 {
		t.Errorf("unexpected track[1]: %+v", raResp.AudioTracks[1])
	}
}

type blockingStubTranscriber struct {
	mu        sync.Mutex
	startedCh chan struct{}
	releaseCh chan struct{}
	onceStart sync.Once
	words     []readalong.TimedWord
}

func (b *blockingStubTranscriber) Name() string { return "stub" }

func (b *blockingStubTranscriber) Transcribe(ctx context.Context, req readalong.TranscribeRequest) ([]readalong.TimedWord, error) {
	if b.startedCh != nil {
		b.onceStart.Do(func() { close(b.startedCh) })
	}
	if b.releaseCh != nil {
		select {
		case <-b.releaseCh:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	out := make([]readalong.TimedWord, len(b.words))
	copy(out, b.words)
	return out, nil
}

func writeAPI16kMonoWAV(t *testing.T, durationSec float64) []byte {
	t.Helper()
	const sampleRate = 16000
	const channels = 1
	const bitsPerSample = 16
	numSamples := int(math.Round(durationSec * sampleRate))
	if numSamples < 1 {
		numSamples = 1
	}
	dataSize := uint32(numSamples * channels * (bitsPerSample / 8))

	var buf bytes.Buffer
	buf.WriteString("RIFF")
	_ = binary.Write(&buf, binary.LittleEndian, uint32(36+dataSize))
	buf.WriteString("WAVE")
	buf.WriteString("fmt ")
	_ = binary.Write(&buf, binary.LittleEndian, uint32(16))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(1))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(channels))
	_ = binary.Write(&buf, binary.LittleEndian, uint32(sampleRate))
	_ = binary.Write(&buf, binary.LittleEndian, uint32(sampleRate*channels*(bitsPerSample/8)))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(channels*(bitsPerSample/8)))
	_ = binary.Write(&buf, binary.LittleEndian, uint16(bitsPerSample))
	buf.WriteString("data")
	_ = binary.Write(&buf, binary.LittleEndian, dataSize)
	buf.Write(make([]byte, int(dataSize)))
	return buf.Bytes()
}

func buildEmbeddedBrokenSMILEPUB(t *testing.T, wavBytes []byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)

	mw, _ := zw.CreateHeader(&zip.FileHeader{Name: "mimetype", Method: zip.Store})
	_, _ = mw.Write([]byte("application/epub+zip"))

	cw, _ := zw.Create("META-INF/container.xml")
	_, _ = cw.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))

	ow, _ := zw.Create("OEBPS/content.opf")
	_, _ = ow.Write([]byte(`<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">urn:uuid:readalong-regen-1</dc:identifier>
    <dc:title>Broken Read-Along</dc:title>
    <dc:creator>Test Author</dc:creator>
    <dc:language>en</dc:language>
    <meta property="rendition:layout">pre-paginated</meta>
  </metadata>
  <manifest>
    <item id="cov" href="text/cover.xhtml" media-type="application/xhtml+xml" media-overlay="cov_ov"/>
    <item id="cov_ov" href="smil/cover.smil" media-type="application/smil+xml"/>
    <item id="p1" href="text/p1.xhtml" media-type="application/xhtml+xml"/>
    <item id="aud1" href="audio/story.wav" media-type="audio/wav"/>
  </manifest>
  <spine>
    <itemref idref="cov"/>
    <itemref idref="p1"/>
  </spine>
</package>`))

	covW, _ := zw.Create("OEBPS/text/cover.xhtml")
	_, _ = covW.Write([]byte(`<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Cover</title></head><body><div>Title Cover</div></body></html>`))

	smilW, _ := zw.Create("OEBPS/smil/cover.smil")
	_, _ = smilW.Write([]byte(`file is protected`))

	p1W, _ := zw.Create("OEBPS/text/p1.xhtml")
	_, _ = p1W.Write([]byte(`<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Page 1</title></head><body><p>Once upon a time</p></body></html>`))

	audW, _ := zw.Create("OEBPS/audio/story.wav")
	_, _ = audW.Write(wavBytes)

	_ = zw.Close()
	return buf.Bytes()
}

func buildPlainEPUBBytes(t *testing.T, title string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)

	mw, _ := zw.CreateHeader(&zip.FileHeader{Name: "mimetype", Method: zip.Store})
	_, _ = mw.Write([]byte("application/epub+zip"))

	cw, _ := zw.Create("META-INF/container.xml")
	_, _ = cw.Write([]byte(`<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`))

	ow, _ := zw.Create("OEBPS/content.opf")
	_, _ = ow.Write([]byte(fmt.Sprintf(`<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">urn:uuid:plain-1</dc:identifier>
    <dc:title>%s</dc:title>
    <dc:creator>Test Author</dc:creator>
    <dc:language>en</dc:language>
  </metadata>
  <manifest>
    <item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
  </spine>
</package>`, title)))

	chW, _ := zw.Create("OEBPS/text/ch1.xhtml")
	_, _ = chW.Write([]byte(`<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Chapter 1</title></head><body><p>Once upon a time</p></body></html>`))

	_ = zw.Close()
	return buf.Bytes()
}

func setupReadalongRegenRouter(t *testing.T, tr readalong.Transcriber) (http.Handler, repository.StorageEngine, *scanner.Ingester, string, string, string, func()) {
	t.Helper()
	dataDir := t.TempDir()
	libDir := t.TempDir()

	db, err := database.OpenSQLite(":memory:")
	if err != nil {
		t.Fatalf("failed to open sqlite: %v", err)
	}
	if err := database.RunMigrations(context.Background(), db); err != nil {
		t.Fatalf("failed to run migrations: %v", err)
	}
	repo := repository.NewSQLiteStorageEngine(db)

	pw := "admin-secret-123"
	hash, _ := bcrypt.GenerateFromPassword([]byte(pw), bcrypt.MinCost)
	user := &repository.User{Username: "admin", PasswordHash: string(hash)}
	if err := repo.CreateUser(context.Background(), user); err != nil {
		t.Fatalf("CreateUser failed: %v", err)
	}

	ingester := scanner.NewIngester(repo, libDir, dataDir)
	sc := scanner.NewScanner(libDir)
	hub := events.NewHub()
	jm := jobs.NewManager(hub)
	uploadWorker := worker.NewUploadWorker(repo, ingester, nil, worker.UploadWorkerConfig{Hub: hub})

	var svc *readalong.Service
	if tr != nil {
		svc = readalong.NewServiceWithTranscriber(tr, config.AIConfig{}, dataDir, slog.Default())
	}

	handler := api.NewRouter(api.RouterConfig{
		Repo:             repo,
		Ingester:         ingester,
		Scanner:          sc,
		UploadWorker:     uploadWorker,
		Hub:              hub,
		JobManager:       jm,
		ReadalongService: svc,
		DataDir:          dataDir,
		LibraryDir:       libDir,
		JWTSecret:        "test-jwt-secret-readalong-123456",
		DefaultUsername:  "admin",
		Logger:           slog.Default(),
	})

	loginBody := `{"username":"admin","password":"` + pw + `"}`
	loginReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/login", strings.NewReader(loginBody))
	loginReq.Header.Set("Content-Type", "application/json")
	loginRec := httptest.NewRecorder()
	handler.ServeHTTP(loginRec, loginReq)
	if loginRec.Code != http.StatusOK {
		t.Fatalf("login failed: %d %s", loginRec.Code, loginRec.Body.String())
	}
	var loginResp struct {
		Token string `json:"token"`
	}
	_ = json.Unmarshal(loginRec.Body.Bytes(), &loginResp)

	cleanup := func() {
		db.Close()
		repo.Close()
	}
	return handler, repo, ingester, dataDir, libDir, loginResp.Token, cleanup
}

func TestAPI_RegenerateReadalong_EmbeddedAudioAndDeduplication(t *testing.T) {
	startedCh := make(chan struct{})
	releaseCh := make(chan struct{})
	tr := &blockingStubTranscriber{
		startedCh: startedCh,
		releaseCh: releaseCh,
		words: []readalong.TimedWord{
			{Text: "Once", Begin: 0.4, End: 0.8},
			{Text: "upon", Begin: 0.8, End: 1.2},
			{Text: "a", Begin: 1.2, End: 1.4},
			{Text: "time", Begin: 1.4, End: 1.9},
		},
	}

	handler, _, ingester, dataDir, libDir, token, cleanup := setupReadalongRegenRouter(t, tr)
	defer cleanup()

	wavBytes := writeAPI16kMonoWAV(t, 3.0)
	epubBytes := buildEmbeddedBrokenSMILEPUB(t, wavBytes)
	epubPath := filepath.Join(libDir, "broken.epub")
	if err := os.WriteFile(epubPath, epubBytes, 0644); err != nil {
		t.Fatalf("writing epub: %v", err)
	}

	ingestedBook, err := ingester.IngestFile(context.Background(), epubPath, "broken.epub")
	if err != nil {
		t.Fatalf("IngestFile failed: %v", err)
	}
	bookID := ingestedBook.ID

	// GET /api/v1/books/{id} must report has_readalong=true even when DurationSeconds was nil (via embedded audio fallback)
	getReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/"+bookID, nil)
	getReq.Header.Set("Authorization", "Bearer "+token)
	getRec := httptest.NewRecorder()
	handler.ServeHTTP(getRec, getReq)
	if getRec.Code != http.StatusOK {
		t.Fatalf("GET /books/{id} failed: %d %s", getRec.Code, getRec.Body.String())
	}
	var detailResp struct {
		HasReadalong bool `json:"has_readalong"`
	}
	_ = json.Unmarshal(getRec.Body.Bytes(), &detailResp)
	if !detailResp.HasReadalong {
		t.Errorf("expected GET /books/{id} has_readalong=true for EPUB with embedded audio")
	}

	// First POST starts async job -> 202 Accepted
	post1 := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+bookID+"/readalong/regenerate", nil)
	post1.Header.Set("Authorization", "Bearer "+token)
	rec1 := httptest.NewRecorder()
	handler.ServeHTTP(rec1, post1)
	if rec1.Code != http.StatusAccepted {
		t.Fatalf("expected 202 Accepted, got %d: %s", rec1.Code, rec1.Body.String())
	}
	var startResp struct {
		Status string   `json:"status"`
		Job    jobs.Job `json:"job"`
	}
	if err := json.Unmarshal(rec1.Body.Bytes(), &startResp); err != nil {
		t.Fatalf("unmarshal startResp: %v", err)
	}
	if startResp.Status != "started" || startResp.Job.Kind != jobs.KindReadalongSync || startResp.Job.ID == "" {
		t.Fatalf("unexpected startResp: %+v", startResp)
	}

	// Wait until background transcriber has entered Transcribe()
	select {
	case <-startedCh:
	case <-time.After(3 * time.Second):
		t.Fatalf("timed out waiting for background readalong job to start")
	}

	// Duplicate POST while running -> 200 OK with already_running and same job ID
	post2 := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+bookID+"/readalong/regenerate", nil)
	post2.Header.Set("Authorization", "Bearer "+token)
	rec2 := httptest.NewRecorder()
	handler.ServeHTTP(rec2, post2)
	if rec2.Code != http.StatusOK {
		t.Fatalf("expected 200 OK for duplicate POST, got %d: %s", rec2.Code, rec2.Body.String())
	}
	var dupResp struct {
		Status string   `json:"status"`
		Job    jobs.Job `json:"job"`
	}
	_ = json.Unmarshal(rec2.Body.Bytes(), &dupResp)
	if dupResp.Status != "already_running" || dupResp.Job.ID != startResp.Job.ID {
		t.Fatalf("expected already_running with same job ID %q, got %+v", startResp.Job.ID, dupResp)
	}

	// Unblock transcriber and poll GET /api/v1/jobs until completed
	close(releaseCh)
	deadline := time.Now().Add(5 * time.Second)
	var finalJob jobs.Job
	for time.Now().Before(deadline) {
		jReq := httptest.NewRequest(http.MethodGet, "/api/v1/jobs", nil)
		jReq.Header.Set("Authorization", "Bearer "+token)
		jRec := httptest.NewRecorder()
		handler.ServeHTTP(jRec, jReq)
		if jRec.Code == http.StatusOK {
			var listJobsResp struct {
				Jobs []jobs.Job `json:"jobs"`
			}
			_ = json.Unmarshal(jRec.Body.Bytes(), &listJobsResp)
			for _, j := range listJobsResp.Jobs {
				if j.ID == startResp.Job.ID {
					finalJob = j
					break
				}
			}
			if finalJob.Status == jobs.StatusCompleted || finalJob.Status == jobs.StatusFailed {
				break
			}
		}
		time.Sleep(20 * time.Millisecond)
	}
	if finalJob.Status != jobs.StatusCompleted {
		t.Fatalf("expected completed job status, got %+v", finalJob)
	}

	// Verify backup is in <dataDir>/backups/readalong and libraryDir has NO extra files
	backupPath := filepath.Join(dataDir, "backups", "readalong", bookID+".orig.epub")
	if info, statErr := os.Stat(backupPath); statErr != nil || info.Size() == 0 {
		t.Errorf("expected original backup at %q, err=%v", backupPath, statErr)
	}
	libEntries, _ := os.ReadDir(libDir)
	if len(libEntries) != 1 || libEntries[0].Name() != "broken.epub" {
		t.Errorf("expected only broken.epub in libraryDir, got %+v", libEntries)
	}

	// Verify GET /api/v1/books/{id}/readalong now returns repaired word-level segments
	raReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/"+bookID+"/readalong", nil)
	raReq.Header.Set("Authorization", "Bearer "+token)
	raRec := httptest.NewRecorder()
	handler.ServeHTTP(raRec, raReq)
	if raRec.Code != http.StatusOK {
		t.Fatalf("GET /readalong failed: %d %s", raRec.Code, raRec.Body.String())
	}
	var raResp api.ReadalongResponse
	_ = json.Unmarshal(raRec.Body.Bytes(), &raResp)
	if !raResp.HasMediaOverlays || len(raResp.Segments) != 4 {
		t.Fatalf("expected HasMediaOverlays=true and 4 segments, got has=%v len=%d", raResp.HasMediaOverlays, len(raResp.Segments))
	}
	if raResp.Segments[0].Text != "Once" || raResp.Segments[0].FragmentID != "shelfd_w_1" {
		t.Errorf("unexpected first segment: %+v", raResp.Segments[0])
	}

	// Verify GET /api/v1/books/{id}/chapters/2/html contains generated word spans
	chReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/"+bookID+"/chapters/2/html", nil)
	chReq.Header.Set("Authorization", "Bearer "+token)
	chRec := httptest.NewRecorder()
	handler.ServeHTTP(chRec, chReq)
	if chRec.Code != http.StatusOK {
		t.Fatalf("GET /chapters/2/html failed: %d %s", chRec.Code, chRec.Body.String())
	}
	htmlBody := chRec.Body.String()
	if !strings.Contains(htmlBody, `id="shelfd_w_1"`) || !strings.Contains(htmlBody, `data-shelfd-word="true"`) {
		t.Errorf("expected chapter HTML to include word spans, got:\n%s", htmlBody)
	}
}

func TestAPI_RegenerateReadalong_ExternalAudioAndErrorCases(t *testing.T) {
	tr := &blockingStubTranscriber{
		words: []readalong.TimedWord{
			{Text: "Once", Begin: 0.2, End: 0.6},
			{Text: "upon", Begin: 0.6, End: 1.0},
			{Text: "a", Begin: 1.0, End: 1.2},
			{Text: "time", Begin: 1.2, End: 1.7},
		},
	}

	handler, repo, ingester, _, libDir, token, cleanup := setupReadalongRegenRouter(t, tr)
	defer cleanup()

	// 1. 404 unknown book
	req404 := httptest.NewRequest(http.MethodPost, "/api/v1/books/nonexistent-book/readalong/regenerate", nil)
	req404.Header.Set("Authorization", "Bearer "+token)
	rec404 := httptest.NewRecorder()
	handler.ServeHTTP(rec404, req404)
	if rec404.Code != http.StatusNotFound {
		t.Errorf("expected 404 on nonexistent book, got %d", rec404.Code)
	}

	// Ingest a plain EPUB with NO audio
	plainPath := filepath.Join(libDir, "plain.epub")
	_ = os.WriteFile(plainPath, buildPlainEPUBBytes(t, "Plain Book"), 0644)
	plainBook, err := ingester.IngestFile(context.Background(), plainPath, "plain.epub")
	if err != nil {
		t.Fatalf("IngestFile plain epub: %v", err)
	}
	bookID := plainBook.ID

	// 2. 400 when book has no audio track
	req400 := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+bookID+"/readalong/regenerate", nil)
	req400.Header.Set("Authorization", "Bearer "+token)
	rec400 := httptest.NewRecorder()
	handler.ServeHTTP(rec400, req400)
	if rec400.Code != http.StatusBadRequest {
		t.Errorf("expected 400 on EPUB without audio, got %d: %s", rec400.Code, rec400.Body.String())
	}

	// Link external .wav file to book_files and regenerate cleanly
	extWav := filepath.Join(libDir, "external.wav")
	_ = os.WriteFile(extWav, writeAPI16kMonoWAV(t, 2.5), 0644)
	dur := 2.5
	if err := repo.CreateBookFiles(context.Background(), []*repository.BookFile{{
		ID:              ulid.New(),
		BookID:          bookID,
		FileType:        "audiobook",
		FilePath:        "external.wav",
		DurationSeconds: &dur,
	}}); err != nil {
		t.Fatalf("CreateBookFiles failed: %v", err)
	}

	reqExt := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+bookID+"/readalong/regenerate", strings.NewReader(`{"language":"en"}`))
	reqExt.Header.Set("Authorization", "Bearer "+token)
	reqExt.Header.Set("Content-Type", "application/json")
	recExt := httptest.NewRecorder()
	handler.ServeHTTP(recExt, reqExt)
	if recExt.Code != http.StatusAccepted {
		t.Fatalf("expected 202 for external audio book, got %d: %s", recExt.Code, recExt.Body.String())
	}
	var startExt struct {
		Job jobs.Job `json:"job"`
	}
	_ = json.Unmarshal(recExt.Body.Bytes(), &startExt)

	deadline := time.Now().Add(5 * time.Second)
	var finalJob jobs.Job
	for time.Now().Before(deadline) {
		jReq := httptest.NewRequest(http.MethodGet, "/api/v1/jobs", nil)
		jReq.Header.Set("Authorization", "Bearer "+token)
		jRec := httptest.NewRecorder()
		handler.ServeHTTP(jRec, jReq)
		if jRec.Code == http.StatusOK {
			var listJobsResp struct {
				Jobs []jobs.Job `json:"jobs"`
			}
			_ = json.Unmarshal(jRec.Body.Bytes(), &listJobsResp)
			for _, j := range listJobsResp.Jobs {
				if j.ID == startExt.Job.ID {
					finalJob = j
					break
				}
			}
		}
		if finalJob.Status == jobs.StatusCompleted || finalJob.Status == jobs.StatusFailed {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if finalJob.Status != jobs.StatusCompleted {
		t.Fatalf("expected external audio job completed, got %+v", finalJob)
	}

	// External audio must NOT be duplicated into EPUB archive
	zr, err := zip.OpenReader(plainPath)
	if err != nil {
		t.Fatalf("zip.OpenReader: %v", err)
	}
	for _, zf := range zr.File {
		if strings.HasSuffix(strings.ToLower(zf.Name), ".wav") {
			t.Errorf("external audio %q must not be embedded into EPUB zip", zf.Name)
		}
	}
	zr.Close()

	// Verify 503 when ReadalongService is nil (unconfigured)
	h503, _, ing503, _, lib503, tok503, clean503 := setupReadalongRegenRouter(t, nil)
	defer clean503()

	p503 := filepath.Join(lib503, "emb.epub")
	_ = os.WriteFile(p503, buildEmbeddedBrokenSMILEPUB(t, writeAPI16kMonoWAV(t, 2.0)), 0644)
	b503, _ := ing503.IngestFile(context.Background(), p503, "emb.epub")

	req503 := httptest.NewRequest(http.MethodPost, "/api/v1/books/"+b503.ID+"/readalong/regenerate", nil)
	req503.Header.Set("Authorization", "Bearer "+tok503)
	rec503 := httptest.NewRecorder()
	h503.ServeHTTP(rec503, req503)
	if rec503.Code != http.StatusServiceUnavailable {
		t.Errorf("expected 503 when ReadalongService is nil, got %d: %s", rec503.Code, rec503.Body.String())
	}
}

