package epub

import (
	"archive/zip"
	"bytes"
	"crypto/rand"
	"encoding/hex"
	"encoding/xml"
	"fmt"
	"io"
	"math"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	nethtml "golang.org/x/net/html"
)

// DocumentWord represents a single word and its target element ID inside an XHTML spine document.
type DocumentWord struct {
	FragmentID string
	Text       string
}

// SpineDocument holds a spine XHTML document in reading order with its chapter index matching ExtractMediaOverlays.
type SpineDocument struct {
	ChapterIndex           int
	ManifestItemID         string
	RelHref                string
	FullPath               string
	ExistingMediaOverlayID string
	RawHTML                []byte
}

// SMILWordSegment describes one synchronized text-to-audio segment to write into a chapter SMIL file.
type SMILWordSegment struct {
	FragmentID string
	AudioPath  string // Archive-relative path (e.g. "OEBPS/audio/p1.mp3") or logical external audio path
	ClipBegin  float64
	ClipEnd    float64
}

// ChapterMediaOverlayUpdate describes the updated XHTML and SMIL segments for a single spine document.
type ChapterMediaOverlayUpdate struct {
	ChapterIndex           int
	ManifestItemID         string
	ChapterFullPath        string
	UpdatedXHTML           []byte // nil if XHTML does not need rewriting
	OverlayDurationSeconds float64
	Segments               []SMILWordSegment
}

// MediaOverlayUpdateOptions configures an atomic SMIL + OPF + XHTML update on an EPUB archive.
type MediaOverlayUpdateOptions struct {
	Chapters             []ChapterMediaOverlayUpdate
	TotalDurationSeconds float64
	ActiveClass          string // optional; preserves existing OPF value if set, else "-epub-media-overlay-active"
	PlaybackActiveClass  string // optional; preserves existing OPF value if set, else "-epub-media-overlay-playing"
}

// FormatSMILClock formats a duration in seconds as a W3C SMIL 3.0 clock value "H:MM:SS.mmm".
func FormatSMILClock(seconds float64) string {
	if seconds < 0 || math.IsNaN(seconds) || math.IsInf(seconds, 0) {
		seconds = 0
	}
	totalMillis := int64(math.Round(seconds * 1000.0))
	if totalMillis < 0 {
		totalMillis = 0
	}
	hours := totalMillis / 3600000
	rem := totalMillis % 3600000
	mins := rem / 60000
	rem %= 60000
	secs := rem / 1000
	millis := rem % 1000
	return fmt.Sprintf("%d:%02d:%02d.%03d", hours, mins, secs, millis)
}

func isAudioExt(p string) bool {
	switch strings.ToLower(path.Ext(strings.TrimSpace(p))) {
	case ".mp3", ".m4a", ".m4b", ".mp4", ".ogg", ".oga", ".opus", ".wav", ".flac", ".aac":
		return true
	default:
		return false
	}
}

func cleanArchivePath(p string) string {
	c := strings.TrimPrefix(path.Clean(strings.ReplaceAll(strings.TrimSpace(p), "\\", "/")), "/")
	if c == "." {
		return ""
	}
	return c
}

// EmbeddedAudioPaths returns ordered, deduplicated zip archive paths of embedded audio files inside the EPUB.
func (r *Reader) EmbeddedAudioPaths() []string {
	if r == nil || r.zip == nil {
		return nil
	}

	var result []string
	seen := make(map[string]bool)
	addIfExists := func(candidate string) {
		if candidate == "" {
			return
		}
		zf := r.findFile(candidate)
		if zf == nil && r.rootBase != "" {
			zf = r.findFile(path.Join(r.rootBase, candidate))
		}
		if zf == nil {
			return
		}
		canon := cleanArchivePath(zf.Name)
		if canon == "" {
			return
		}
		key := strings.ToLower(canon)
		if seen[key] {
			return
		}
		seen[key] = true
		result = append(result, canon)
	}

	if r.opf != nil {
		manifestMap := make(map[string]opfItem, len(r.opf.Manifest.Items))
		for _, item := range r.opf.Manifest.Items {
			manifestMap[item.ID] = item
		}

		// 1. Existing SMIL references in spine reading order
		visitedOverlays := make(map[string]bool)
		for _, itemref := range r.opf.Spine.Itemrefs {
			item, ok := manifestMap[itemref.IDRef]
			if !ok {
				continue
			}
			ovID := strings.TrimSpace(item.MediaOverlay)
			if ovID == "" || visitedOverlays[ovID] {
				continue
			}
			visitedOverlays[ovID] = true
			smilItem, ok := manifestMap[ovID]
			if !ok {
				continue
			}
			smilPath := strings.TrimSpace(smilItem.Href)
			if r.rootBase != "" {
				smilPath = path.Join(r.rootBase, smilPath)
			}
			smilPath = cleanArchivePath(smilPath)
			zf := r.findFile(smilPath)
			if zf == nil {
				continue
			}
			smilBytes, err := readZipFile(zf)
			if err != nil {
				continue
			}
			pars, err := ParseSMIL(smilBytes)
			if err != nil {
				continue
			}
			for _, par := range pars {
				if par.AudioSrc == "" {
					continue
				}
				resolved, _ := splitHrefAndFragment(par.AudioSrc, smilPath)
				addIfExists(resolved)
			}
		}

		// 2. Remaining manifest audio items
		for _, item := range r.opf.Manifest.Items {
			href := strings.TrimSpace(item.Href)
			if href == "" {
				continue
			}
			mt := strings.ToLower(strings.TrimSpace(item.MediaType))
			if !strings.HasPrefix(mt, "audio/") && !isAudioExt(href) {
				continue
			}
			fullPath := href
			if r.rootBase != "" {
				fullPath = path.Join(r.rootBase, href)
			}
			addIfExists(cleanArchivePath(fullPath))
		}
	}

	// 3. Fallback scan of zip archive entries if manifest had no audio items
	if len(result) == 0 {
		var fallback []string
		for _, f := range r.zip.File {
			if f == nil || f.FileInfo().IsDir() {
				continue
			}
			if isAudioExt(f.Name) {
				canon := cleanArchivePath(f.Name)
				if canon != "" {
					fallback = append(fallback, canon)
				}
			}
		}
		sort.Strings(fallback)
		for _, p := range fallback {
			addIfExists(p)
		}
	}

	return result
}

// HasEmbeddedAudio returns true if the EPUB archive contains at least one embedded audio asset.
func (r *Reader) HasEmbeddedAudio() bool {
	return len(r.EmbeddedAudioPaths()) > 0
}

// SpineDocuments returns ordered spine XHTML documents using identical filtering and numbering
// to ExtractMediaOverlays and ExtractChapters.
func (r *Reader) SpineDocuments() ([]SpineDocument, error) {
	if r == nil || r.opf == nil {
		return nil, fmt.Errorf("no opf package loaded")
	}

	parsedBook, err := r.ParseBook()
	if err != nil {
		return nil, err
	}

	manifestMap := make(map[string]opfItem, len(r.opf.Manifest.Items))
	for _, item := range r.opf.Manifest.Items {
		manifestMap[item.ID] = item
	}

	isPrePaginated := r.IsPrePaginated()
	var docs []SpineDocument
	chapterIndex := 0

	for _, itemref := range r.opf.Spine.Itemrefs {
		item, exists := manifestMap[itemref.IDRef]
		if !exists {
			continue
		}
		mediaType := strings.ToLower(item.MediaType)
		if !strings.Contains(mediaType, "html") && !strings.Contains(mediaType, "xhtml") && !strings.Contains(mediaType, "xml") {
			continue
		}

		fullPath := item.Href
		if r.rootBase != "" {
			fullPath = path.Join(r.rootBase, item.Href)
		}
		fullPath = cleanArchivePath(fullPath)

		zf := r.findFile(fullPath)
		if zf == nil {
			continue
		}
		rawHTML, err := readZipFile(zf)
		if err != nil {
			continue
		}
		rawHTMLStr := string(rawHTML)
		_, plaintext := extractTextFromHTMLWithContext(rawHTMLStr, parsedBook.Title, fullPath)
		if !isPrePaginated && strings.TrimSpace(plaintext) == "" {
			continue
		}

		chapterIndex++
		docs = append(docs, SpineDocument{
			ChapterIndex:           chapterIndex,
			ManifestItemID:         item.ID,
			RelHref:                cleanArchivePath(item.Href),
			FullPath:               fullPath,
			ExistingMediaOverlayID: strings.TrimSpace(item.MediaOverlay),
			RawHTML:                rawHTML,
		})
	}

	return docs, nil
}

// ---------- Word Tokenization ----------

var inlineReusableTags = map[string]bool{
	"span":   true,
	"em":     true,
	"i":      true,
	"b":      true,
	"strong": true,
	"a":      true,
	"mark":   true,
	"small":  true,
	"sub":    true,
	"sup":    true,
	"cite":   true,
	"q":      true,
}

var skipWordTokenizeTags = map[string]bool{
	"head":     true,
	"script":   true,
	"style":    true,
	"svg":      true,
	"math":     true,
	"noscript": true,
	"template": true,
	"rt":       true,
	"rp":       true,
}

type textPiece struct {
	isWord bool
	text   string
}

func isCJKIdeographOrKana(r rune) bool {
	return unicode.Is(unicode.Han, r) || unicode.Is(unicode.Hiragana, r) || unicode.Is(unicode.Katakana, r)
}

func isWordCoreRune(r rune) bool {
	return unicode.IsLetter(r) || unicode.IsNumber(r)
}

// splitTextIntoWordPieces splits plain text into alternating non-word separators and word tokens.
func splitTextIntoWordPieces(text string) []textPiece {
	if text == "" {
		return nil
	}

	var pieces []textPiece
	var sepBuf strings.Builder
	var wordBuf strings.Builder

	flushSep := func() {
		if sepBuf.Len() > 0 {
			pieces = append(pieces, textPiece{isWord: false, text: sepBuf.String()})
			sepBuf.Reset()
		}
	}
	flushWord := func() {
		if wordBuf.Len() > 0 {
			pieces = append(pieces, textPiece{isWord: true, text: wordBuf.String()})
			wordBuf.Reset()
		}
	}

	i := 0
	for i < len(text) {
		r, size := utf8.DecodeRuneInString(text[i:])
		if isCJKIdeographOrKana(r) {
			flushWord()
			flushSep()
			pieces = append(pieces, textPiece{isWord: true, text: text[i : i+size]})
			i += size
			continue
		}
		if isWordCoreRune(r) {
			flushSep()
			wordBuf.WriteRune(r)
			i += size
			continue
		}
		if (r == '\'' || r == '\u2019') && wordBuf.Len() > 0 && i+size < len(text) {
			nextR, _ := utf8.DecodeRuneInString(text[i+size:])
			if isWordCoreRune(nextR) && !isCJKIdeographOrKana(nextR) {
				wordBuf.WriteRune(r)
				i += size
				continue
			}
		}
		flushWord()
		wordBuf.Reset()
		sepBuf.WriteRune(r)
		i += size
	}
	flushWord()
	flushSep()
	return pieces
}

func extractSingleWordFromText(text string) (string, bool) {
	pieces := splitTextIntoWordPieces(text)
	var found string
	wordCount := 0
	for _, p := range pieces {
		if p.isWord {
			wordCount++
			if wordCount > 1 {
				return "", false
			}
			found = p.text
		}
	}
	return found, wordCount == 1
}

func xmlNameToString(name xml.Name) string {
	if name.Space != "" {
		return name.Space + ":" + name.Local
	}
	return name.Local
}

func isShelfdWordAttr(attrs []xml.Attr) bool {
	for _, a := range attrs {
		if strings.EqualFold(a.Name.Local, "data-shelfd-word") && strings.EqualFold(strings.TrimSpace(a.Value), "true") {
			return true
		}
	}
	return false
}

func getXMLIDAttr(attrs []xml.Attr) string {
	for _, a := range attrs {
		if strings.EqualFold(a.Name.Local, "id") && (a.Name.Space == "" || strings.EqualFold(a.Name.Space, "xml")) {
			return strings.TrimSpace(a.Value)
		}
	}
	return ""
}

func writeXMLStartTag(buf *bytes.Buffer, se xml.StartElement, selfClosing bool) {
	buf.WriteByte('<')
	buf.WriteString(xmlNameToString(se.Name))
	for _, a := range se.Attr {
		buf.WriteByte(' ')
		buf.WriteString(xmlNameToString(a.Name))
		buf.WriteString(`="`)
		buf.WriteString(escapeAttr(a.Value))
		buf.WriteByte('"')
	}
	if selfClosing {
		buf.WriteString("/>")
	} else {
		buf.WriteByte('>')
	}
}

func canSelfCloseXMLTag(localName string) bool {
	lower := strings.ToLower(localName)
	return htmlSelfClosingAllowedTags[lower] || strings.HasPrefix(lower, "fe")
}

// TokenizeXHTMLWords parses an EPUB content document and wraps every visible word inside <body>
// in an inline <span id="..." data-shelfd-word="true">word</span>, reusing existing single-word
// inline elements that already carry an ID, preserving layout/CSS/SVG/XML headers, and unwrapping
// any previous data-shelfd-word spans so repeated runs are idempotent.
func TokenizeXHTMLWords(raw []byte) (updated []byte, words []DocumentWord, changed bool, err error) {
	updatedXML, wordsXML, okXML := tokenizeXHTMLWordsXML(raw)
	if okXML {
		changed = !bytes.Equal(bytes.TrimSpace(raw), bytes.TrimSpace(updatedXML))
		return updatedXML, wordsXML, changed, nil
	}

	updatedHTML, wordsHTML, errHTML := tokenizeXHTMLWordsHTMLFallback(raw)
	if errHTML != nil {
		return nil, nil, false, errHTML
	}
	changed = !bytes.Equal(bytes.TrimSpace(raw), bytes.TrimSpace(updatedHTML))
	return updatedHTML, wordsHTML, changed, nil
}

func tokenizeXHTMLWordsXML(raw []byte) ([]byte, []DocumentWord, bool) {
	type scanFrame struct {
		elemIdx       int
		tagLower      string
		idAttr        string
		isShelfdWord  bool
		inBody        bool
		skipSubtree   bool
		hasChildElem  bool
		textBuf       strings.Builder
	}

	// Pass 1: collect existing IDs and detect reusable single-word leaf inline elements.
	dec1 := xml.NewDecoder(bytes.NewReader(raw))
	dec1.Strict = false
	dec1.Entity = xml.HTMLEntity

	usedIDs := make(map[string]bool)
	reusableLeaves := make(map[int]DocumentWord)
	var stack1 []*scanFrame
	nextElemIdx := 0

	for {
		tok, err := dec1.RawToken()
		if err == io.EOF {
			break
		}
		if err != nil {
			return nil, nil, false
		}

		switch t := tok.(type) {
		case xml.StartElement:
			elemIdx := nextElemIdx
			nextElemIdx++
			tagLower := strings.ToLower(t.Name.Local)
			isShelfd := isShelfdWordAttr(t.Attr)
			idAttr := getXMLIDAttr(t.Attr)
			if idAttr != "" && !isShelfd {
				usedIDs[idAttr] = true
			}

			parentInBody := false
			parentSkip := false
			if len(stack1) > 0 {
				parent := stack1[len(stack1)-1]
				if !isShelfd {
					parent.hasChildElem = true
				}
				parentInBody = parent.inBody
				parentSkip = parent.skipSubtree
			}

			inBody := parentInBody || tagLower == "body"
			skip := parentSkip || skipWordTokenizeTags[tagLower]
			stack1 = append(stack1, &scanFrame{
				elemIdx:      elemIdx,
				tagLower:     tagLower,
				idAttr:       idAttr,
				isShelfdWord: isShelfd,
				inBody:       inBody,
				skipSubtree:  skip,
			})
		case xml.CharData:
			if len(stack1) > 0 {
				top := stack1[len(stack1)-1]
				if top.inBody && !top.skipSubtree && !top.hasChildElem {
					top.textBuf.Write(t)
				}
			}
		case xml.EndElement:
			if len(stack1) == 0 {
				return nil, nil, false
			}
			top := stack1[len(stack1)-1]
			if !strings.EqualFold(top.tagLower, t.Name.Local) {
				return nil, nil, false
			}
			stack1 = stack1[:len(stack1)-1]
			if top.inBody && !top.skipSubtree && !top.isShelfdWord && !top.hasChildElem &&
				top.idAttr != "" && inlineReusableTags[top.tagLower] {
				if word, ok := extractSingleWordFromText(top.textBuf.String()); ok {
					reusableLeaves[top.elemIdx] = DocumentWord{
						FragmentID: top.idAttr,
						Text:       word,
					}
				}
			}
		}
	}
	if len(stack1) != 0 {
		return nil, nil, false
	}

	// Pass 2: stream tokens, unwrapping previous data-shelfd-word spans and wrapping words cleanly.
	dec2 := xml.NewDecoder(bytes.NewReader(raw))
	dec2.Strict = false
	dec2.Entity = xml.HTMLEntity

	type writeFrame struct {
		elemIdx       int
		tagLower      string
		startElem     xml.StartElement
		startEmitted  bool
		isShelfdWord  bool
		inBody        bool
		skipSubtree   bool
		reusableDepth bool
	}

	var out bytes.Buffer
	out.Grow(len(raw) + len(raw)/4)

	var words []DocumentWord
	var stack2 []*writeFrame
	var pendingText strings.Builder
	wordCounter := 0
	elemCursor := 0

	nextWordID := func() string {
		for {
			wordCounter++
			candidate := fmt.Sprintf("shelfd_w_%d", wordCounter)
			if !usedIDs[candidate] {
				usedIDs[candidate] = true
				return candidate
			}
		}
	}

	ensureOpenParents := func() {
		for _, f := range stack2 {
			if !f.isShelfdWord && !f.startEmitted {
				writeXMLStartTag(&out, f.startElem, false)
				f.startEmitted = true
			}
		}
	}

	shouldTokenizeText := func() bool {
		if len(stack2) == 0 {
			return false
		}
		top := stack2[len(stack2)-1]
		return top.inBody && !top.skipSubtree && !top.reusableDepth
	}

	flushPendingText := func() {
		if pendingText.Len() == 0 {
			return
		}
		txt := pendingText.String()
		pendingText.Reset()
		ensureOpenParents()

		if !shouldTokenizeText() {
			writeEscapedXMLText(&out, txt)
			return
		}

		pieces := splitTextIntoWordPieces(txt)
		for _, p := range pieces {
			if !p.isWord {
				writeEscapedXMLText(&out, p.text)
				continue
			}
			id := nextWordID()
			words = append(words, DocumentWord{
				FragmentID: id,
				Text:       p.text,
			})
			out.WriteString(`<span id="`)
			out.WriteString(escapeAttr(id))
			out.WriteString(`" data-shelfd-word="true">`)
			writeEscapedXMLText(&out, p.text)
			out.WriteString(`</span>`)
		}
	}

	for {
		tok, err := dec2.RawToken()
		if err == io.EOF {
			break
		}
		if err != nil {
			return nil, nil, false
		}

		switch t := tok.(type) {
		case xml.CharData:
			pendingText.Write(t)
		case xml.StartElement:
			flushPendingText()
			elemIdx := elemCursor
			elemCursor++
			tagLower := strings.ToLower(t.Name.Local)
			isShelfd := isShelfdWordAttr(t.Attr)

			parentInBody := false
			parentSkip := false
			parentReusable := false
			if len(stack2) > 0 {
				p := stack2[len(stack2)-1]
				parentInBody = p.inBody
				parentSkip = p.skipSubtree
				parentReusable = p.reusableDepth
			}

			if !isShelfd {
				ensureOpenParents()
			}

			isReusable := false
			if rw, ok := reusableLeaves[elemIdx]; ok && !parentReusable {
				isReusable = true
				words = append(words, rw)
			}

			stack2 = append(stack2, &writeFrame{
				elemIdx:       elemIdx,
				tagLower:      tagLower,
				startElem:     t.Copy(),
				isShelfdWord:  isShelfd,
				inBody:        parentInBody || tagLower == "body",
				skipSubtree:   parentSkip || skipWordTokenizeTags[tagLower],
				reusableDepth: parentReusable || isReusable,
			})
		case xml.EndElement:
			flushPendingText()
			if len(stack2) == 0 {
				return nil, nil, false
			}
			top := stack2[len(stack2)-1]
			stack2 = stack2[:len(stack2)-1]

			if top.isShelfdWord {
				continue
			}
			if !top.startEmitted {
				if canSelfCloseXMLTag(top.startElem.Name.Local) {
					writeXMLStartTag(&out, top.startElem, true)
					continue
				}
				writeXMLStartTag(&out, top.startElem, false)
			}
			out.WriteString("</")
			out.WriteString(xmlNameToString(t.Name))
			out.WriteByte('>')
		case xml.ProcInst:
			flushPendingText()
			ensureOpenParents()
			out.WriteString("<?")
			out.WriteString(t.Target)
			if len(t.Inst) > 0 {
				out.WriteByte(' ')
				out.Write(t.Inst)
			}
			out.WriteString("?>")
		case xml.Directive:
			flushPendingText()
			ensureOpenParents()
			out.WriteString("<!")
			out.Write(t)
			out.WriteByte('>')
		case xml.Comment:
			flushPendingText()
			ensureOpenParents()
			out.WriteString("<!--")
			out.Write(t)
			out.WriteString("-->")
		}
	}
	flushPendingText()

	return out.Bytes(), words, true
}

func tokenizeXHTMLWordsHTMLFallback(raw []byte) ([]byte, []DocumentWord, error) {
	doc, err := nethtml.Parse(bytes.NewReader(raw))
	if err != nil {
		return nil, nil, fmt.Errorf("parsing html fallback: %w", err)
	}

	// Unwrap any previously generated data-shelfd-word="true" spans and collect remaining IDs.
	usedIDs := make(map[string]bool)
	var unwrapAndCollect func(*nethtml.Node)
	unwrapAndCollect = func(n *nethtml.Node) {
		var next *nethtml.Node
		for c := n.FirstChild; c != nil; c = next {
			next = c.NextSibling
			unwrapAndCollect(c)
		}
		if n.Type == nethtml.ElementNode {
			isShelfd := false
			idVal := ""
			for _, a := range n.Attr {
				if strings.EqualFold(a.Key, "data-shelfd-word") && strings.EqualFold(strings.TrimSpace(a.Val), "true") {
					isShelfd = true
				}
				if strings.EqualFold(a.Key, "id") || strings.EqualFold(a.Key, "xml:id") {
					idVal = strings.TrimSpace(a.Val)
				}
			}
			if isShelfd && n.Parent != nil {
				for n.FirstChild != nil {
					child := n.FirstChild
					n.RemoveChild(child)
					n.Parent.InsertBefore(child, n)
				}
				n.Parent.RemoveChild(n)
				return
			}
			if idVal != "" {
				usedIDs[idVal] = true
			}
		}
	}
	unwrapAndCollect(doc)

	// Merge adjacent text nodes after unwrapping.
	var mergeText func(*nethtml.Node)
	mergeText = func(n *nethtml.Node) {
		for c := n.FirstChild; c != nil; {
			if c.Type == nethtml.TextNode && c.NextSibling != nil && c.NextSibling.Type == nethtml.TextNode {
				c.Data += c.NextSibling.Data
				n.RemoveChild(c.NextSibling)
				continue
			}
			mergeText(c)
			c = c.NextSibling
		}
	}
	mergeText(doc)

	wordCounter := 0
	nextWordID := func() string {
		for {
			wordCounter++
			candidate := fmt.Sprintf("shelfd_w_%d", wordCounter)
			if !usedIDs[candidate] {
				usedIDs[candidate] = true
				return candidate
			}
		}
	}

	var words []DocumentWord
	var walk func(*nethtml.Node, bool)
	walk = func(n *nethtml.Node, inBody bool) {
		if n.Type == nethtml.ElementNode {
			tag := strings.ToLower(n.Data)
			if n.Namespace != "" || skipWordTokenizeTags[tag] {
				return
			}
			if tag == "body" {
				inBody = true
			}
			if inBody && inlineReusableTags[tag] && n.FirstChild != nil && n.FirstChild == n.LastChild && n.FirstChild.Type == nethtml.TextNode {
				idVal := ""
				for _, a := range n.Attr {
					if strings.EqualFold(a.Key, "id") || strings.EqualFold(a.Key, "xml:id") {
						idVal = strings.TrimSpace(a.Val)
						break
					}
				}
				if idVal != "" {
					if w, ok := extractSingleWordFromText(n.FirstChild.Data); ok {
						words = append(words, DocumentWord{FragmentID: idVal, Text: w})
						return
					}
				}
			}
		}

		var next *nethtml.Node
		for c := n.FirstChild; c != nil; c = next {
			next = c.NextSibling
			if c.Type == nethtml.TextNode && inBody {
				pieces := splitTextIntoWordPieces(c.Data)
				if len(pieces) == 0 {
					continue
				}
				hasWord := false
				for _, p := range pieces {
					if p.isWord {
						hasWord = true
						break
					}
				}
				if !hasWord {
					continue
				}
				for _, p := range pieces {
					if !p.isWord {
						n.InsertBefore(&nethtml.Node{Type: nethtml.TextNode, Data: p.text}, c)
						continue
					}
					id := nextWordID()
					words = append(words, DocumentWord{FragmentID: id, Text: p.text})
					span := &nethtml.Node{
						Type: nethtml.ElementNode,
						Data: "span",
						Attr: []nethtml.Attribute{
							{Key: "id", Val: id},
							{Key: "data-shelfd-word", Val: "true"},
						},
					}
					span.AppendChild(&nethtml.Node{Type: nethtml.TextNode, Data: p.text})
					n.InsertBefore(span, c)
				}
				n.RemoveChild(c)
				continue
			}
			walk(c, inBody)
		}
	}
	walk(doc, false)

	var buf bytes.Buffer
	if err := renderXHTMLSafeNode(&buf, doc); err != nil {
		return nil, nil, err
	}
	return buf.Bytes(), words, nil
}

func renderXHTMLSafeNode(buf *bytes.Buffer, n *nethtml.Node) error {
	switch n.Type {
	case nethtml.DocumentNode:
		for c := n.FirstChild; c != nil; c = c.NextSibling {
			if err := renderXHTMLSafeNode(buf, c); err != nil {
				return err
			}
		}
	case nethtml.DoctypeNode:
		buf.WriteString("<!DOCTYPE ")
		buf.WriteString(n.Data)
		buf.WriteByte('>')
	case nethtml.TextNode:
		writeEscapedXMLText(buf, n.Data)
	case nethtml.CommentNode:
		buf.WriteString("<!--")
		buf.WriteString(n.Data)
		buf.WriteString("-->")
	case nethtml.ElementNode:
		buf.WriteByte('<')
		buf.WriteString(n.Data)
		for _, a := range n.Attr {
			buf.WriteByte(' ')
			if a.Namespace != "" {
				buf.WriteString(a.Namespace)
				buf.WriteByte(':')
			}
			buf.WriteString(a.Key)
			buf.WriteString(`="`)
			buf.WriteString(escapeAttr(a.Val))
			buf.WriteByte('"')
		}
		if n.FirstChild == nil && canSelfCloseXMLTag(n.Data) {
			buf.WriteString("/>")
			return nil
		}
		buf.WriteByte('>')
		for c := n.FirstChild; c != nil; c = c.NextSibling {
			if err := renderXHTMLSafeNode(buf, c); err != nil {
				return err
			}
		}
		buf.WriteString("</")
		buf.WriteString(n.Data)
		buf.WriteByte('>')
	}
	return nil
}

func writeEscapedXMLText(buf *bytes.Buffer, s string) {
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '&':
			buf.WriteString("&amp;")
		case '<':
			buf.WriteString("&lt;")
		case '>':
			buf.WriteString("&gt;")
		default:
			buf.WriteByte(s[i])
		}
	}
}

// ---------- SMIL & OPF Rewriting ----------

func escapeURLPathSegments(rel string) string {
	parts := strings.Split(rel, "/")
	for i, part := range parts {
		if part == "" || part == "." || part == ".." {
			continue
		}
		parts[i] = url.PathEscape(part)
	}
	return strings.Join(parts, "/")
}

func relativeZipPath(fromDir, targetPath string) string {
	fromClean := cleanArchivePath(fromDir)
	targetClean := cleanArchivePath(targetPath)
	if fromClean == "" {
		return escapeURLPathSegments(targetClean)
	}
	fromParts := strings.Split(fromClean, "/")
	targetParts := strings.Split(targetClean, "/")
	common := 0
	for common < len(fromParts) && common < len(targetParts) && fromParts[common] == targetParts[common] {
		common++
	}
	var out []string
	for i := common; i < len(fromParts); i++ {
		out = append(out, "..")
	}
	out = append(out, targetParts[common:]...)
	if len(out) == 0 {
		return "."
	}
	return escapeURLPathSegments(strings.Join(out, "/"))
}

func buildChapterSMILXML(smilFullPath, chapterFullPath string, segments []SMILWordSegment) []byte {
	var buf bytes.Buffer
	buf.WriteString(`<?xml version="1.0" encoding="utf-8"?>` + "\n")
	buf.WriteString(`<smil xmlns="http://www.w3.org/ns/SMIL" xmlns:epub="http://www.idpf.org/2007/ops" version="3.0">` + "\n")
	buf.WriteString("  <body>\n")

	smilDir := path.Dir(smilFullPath)
	if smilDir == "." {
		smilDir = ""
	}
	relChapter := relativeZipPath(smilDir, chapterFullPath)

	buf.WriteString(fmt.Sprintf("    <seq id=\"seq_1\" epub:textref=\"%s\">\n", escapeAttr(relChapter)))
	for i, seg := range segments {
		textHref := relChapter
		if seg.FragmentID != "" {
			textHref += "#" + url.PathEscape(seg.FragmentID)
		}
		audioHref := relativeZipPath(smilDir, seg.AudioPath)
		buf.WriteString(fmt.Sprintf(
			"      <par id=\"par_%d\">\n        <text src=\"%s\"/>\n        <audio src=\"%s\" clipBegin=\"%s\" clipEnd=\"%s\"/>\n      </par>\n",
			i+1,
			escapeAttr(textHref),
			escapeAttr(audioHref),
			escapeAttr(FormatSMILClock(seg.ClipBegin)),
			escapeAttr(FormatSMILClock(seg.ClipEnd)),
		))
	}
	buf.WriteString("    </seq>\n")
	buf.WriteString("  </body>\n")
	buf.WriteString("</smil>\n")
	return buf.Bytes()
}

var (
	opfMetadataOpenRegex  = regexp.MustCompile(`(?is)<(?:[a-zA-Z0-9_-]+:)?metadata\b[^>]*>`)
	opfMetadataCloseRegex = regexp.MustCompile(`(?is)</(?:[a-zA-Z0-9_-]+:)?metadata\s*>`)
	opfMetaDurationRegex  = regexp.MustCompile(`(?is)[ \t]*<(?:[a-zA-Z0-9_-]+:)?meta\b[^>]*\b(?:property|name)\s*=\s*["']media:duration["'][^>]*?(?:/>|>.*?</(?:[a-zA-Z0-9_-]+:)?meta>)\r?\n?`)
	opfManifestOpenRegex  = regexp.MustCompile(`(?is)<(?:[a-zA-Z0-9_-]+:)?manifest\b[^>]*>`)
	opfManifestCloseRegex = regexp.MustCompile(`(?is)</(?:[a-zA-Z0-9_-]+:)?manifest\s*>`)
	opfItemTagRegex       = regexp.MustCompile(`(?is)<(?:[a-zA-Z0-9_-]+:)?item\b([^>]*?)(?:/>|>\s*</(?:[a-zA-Z0-9_-]+:)?item>)`)
	opfAttrRegex          = regexp.MustCompile(`([a-zA-Z_:][a-zA-Z0-9_.:-]*)\s*=\s*("([^"]*)"|'([^']*)')`)
	opfMediaOverlayAttr   = regexp.MustCompile(`\s+\bmedia-overlay\s*=\s*(?:"[^"]*"|'[^']*')`)
)

type desiredSMILItem struct {
	ID       string
	RelHref  string
	FullPath string
	Duration float64
	XMLBytes []byte
}

func parseXMLAttrsSimple(attrRaw string) map[string]string {
	res := make(map[string]string)
	for _, m := range opfAttrRegex.FindAllStringSubmatch(attrRaw, -1) {
		if len(m) >= 5 {
			val := m[3]
			if val == "" && m[2] != "" && strings.HasPrefix(m[2], "'") {
				val = m[4]
			}
			res[strings.ToLower(m[1])] = val
		}
	}
	return res
}

// UpdateMediaOverlays atomically updates XHTML word spans, SMIL media overlays, and OPF manifest/metadata
// inside an EPUB archive on disk while preserving all other archive entries verbatim.
func UpdateMediaOverlays(epubPath string, opts MediaOverlayUpdateOptions) error {
	cleanPath := filepath.Clean(epubPath)
	fi, err := os.Stat(cleanPath)
	if err != nil {
		return fmt.Errorf("stating epub archive: %w", err)
	}

	zr, err := zip.OpenReader(cleanPath)
	if err != nil {
		return fmt.Errorf("opening epub archive: %w", err)
	}
	defer zr.Close()

	for _, f := range zr.File {
		if err := validateZipEntry(f.Name); err != nil {
			return err
		}
	}

	var containerFile *zip.File
	for _, f := range zr.File {
		if cleanArchivePath(f.Name) == "META-INF/container.xml" {
			containerFile = f
			break
		}
	}
	if containerFile == nil {
		return fmt.Errorf("META-INF/container.xml not found")
	}

	containerData, err := readZipFile(containerFile)
	if err != nil {
		return fmt.Errorf("reading container.xml: %w", err)
	}
	rootPath, err := parseContainerXML(containerData)
	if err != nil {
		return fmt.Errorf("parsing container.xml: %w", err)
	}
	cleanRootPath := cleanArchivePath(rootPath)
	rootBase := path.Dir(cleanRootPath)
	if rootBase == "." {
		rootBase = ""
	}

	var opfFile *zip.File
	for _, f := range zr.File {
		if f.Name == rootPath || cleanArchivePath(f.Name) == cleanRootPath {
			opfFile = f
			break
		}
	}
	if opfFile == nil {
		return fmt.Errorf("package file not found at %s", rootPath)
	}

	opfData, err := readZipFile(opfFile)
	if err != nil {
		return fmt.Errorf("reading package file: %w", err)
	}
	if pkgIdx := findRootElement(opfData, "package"); pkgIdx > 0 {
		testXML := append(append([]byte(nil), opfData[:pkgIdx]...), []byte("<test/>")...)
		var dummy struct{}
		if err := xml.NewDecoder(bytes.NewReader(testXML)).Decode(&dummy); err != nil {
			opfData = append([]byte("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"), opfData[pkgIdx:]...)
		}
	}

	parsedOPF, err := parseOPF(opfData)
	if err != nil {
		return fmt.Errorf("parsing opf package: %w", err)
	}

	manifestMap := make(map[string]opfItem, len(parsedOPF.Manifest.Items))
	usedManifestIDs := make(map[string]bool, len(parsedOPF.Manifest.Items))
	existingNonSMILPaths := make(map[string]bool, len(zr.File))
	oldSMILPaths := make(map[string]bool)

	for _, item := range parsedOPF.Manifest.Items {
		manifestMap[item.ID] = item
		usedManifestIDs[item.ID] = true
		full := cleanArchivePath(item.Href)
		if rootBase != "" {
			full = cleanArchivePath(path.Join(rootBase, item.Href))
		}
		if strings.EqualFold(strings.TrimSpace(item.MediaType), "application/smil+xml") || strings.HasSuffix(strings.ToLower(item.Href), ".smil") {
			if full != "" {
				oldSMILPaths[strings.ToLower(full)] = true
			}
		} else if full != "" {
			existingNonSMILPaths[strings.ToLower(full)] = true
		}
	}
	for _, f := range zr.File {
		c := cleanArchivePath(f.Name)
		if c != "" && !strings.HasSuffix(strings.ToLower(c), ".smil") {
			existingNonSMILPaths[strings.ToLower(c)] = true
		}
	}

	// Build SMIL items and per-chapter XHTML/overlay assignments.
	claimedOverlayIDs := make(map[string]bool)
	claimedSMILPaths := make(map[string]bool)
	desiredSMIL := make(map[string]*desiredSMILItem) // key: overlayID
	desiredSMILOrder := make([]string, 0, len(opts.Chapters))
	chapterOverlayByItemID := make(map[string]string) // manifest item ID -> overlay ID (or "" to clear)
	updatedXHTMLByPath := make(map[string][]byte)      // cleanArchivePath -> bytes
	smilFilesByPath := make(map[string][]byte)         // cleanArchivePath -> bytes

	allocSeq := 0
	allocOverlayIDAndPath := func(chIdx int) (string, string, string) {
		for {
			allocSeq++
			id := fmt.Sprintf("shelfd_ov_%03d", allocSeq)
			if usedManifestIDs[id] || claimedOverlayIDs[id] {
				continue
			}
			rel := fmt.Sprintf("smil/shelfd_ch%03d.smil", chIdx)
			if allocSeq > chIdx {
				rel = fmt.Sprintf("smil/shelfd_ch%03d_%d.smil", chIdx, allocSeq)
			}
			full := rel
			if rootBase != "" {
				full = cleanArchivePath(path.Join(rootBase, rel))
			}
			if existingNonSMILPaths[strings.ToLower(full)] || claimedSMILPaths[strings.ToLower(full)] {
				continue
			}
			usedManifestIDs[id] = true
			claimedOverlayIDs[id] = true
			claimedSMILPaths[strings.ToLower(full)] = true
			return id, rel, full
		}
	}

	var computedTotalDur float64
	for idx, ch := range opts.Chapters {
		chapFull := cleanArchivePath(ch.ChapterFullPath)
		if len(ch.UpdatedXHTML) > 0 && chapFull != "" {
			updatedXHTMLByPath[strings.ToLower(chapFull)] = ch.UpdatedXHTML
		}

		manifestID := strings.TrimSpace(ch.ManifestItemID)
		if len(ch.Segments) == 0 {
			if manifestID != "" {
				chapterOverlayByItemID[manifestID] = ""
			}
			continue
		}

		chNum := ch.ChapterIndex
		if chNum <= 0 {
			chNum = idx + 1
		}

		var overlayID, smilRelHref, smilFullPath string
		if manifestID != "" {
			if item, ok := manifestMap[manifestID]; ok {
				existingOv := strings.TrimSpace(item.MediaOverlay)
				if existingOv != "" && !claimedOverlayIDs[existingOv] {
					if smilItem, hasSmil := manifestMap[existingOv]; hasSmil {
						rel := cleanArchivePath(smilItem.Href)
						full := rel
						if rootBase != "" {
							full = cleanArchivePath(path.Join(rootBase, rel))
						}
						if rel != "" && full != "" && !claimedSMILPaths[strings.ToLower(full)] {
							overlayID = existingOv
							smilRelHref = rel
							smilFullPath = full
							claimedOverlayIDs[overlayID] = true
							claimedSMILPaths[strings.ToLower(smilFullPath)] = true
						}
					}
				}
			}
		}
		if overlayID == "" {
			overlayID, smilRelHref, smilFullPath = allocOverlayIDAndPath(chNum)
		}

		if manifestID != "" {
			chapterOverlayByItemID[manifestID] = overlayID
		}

		var minBegin float64
		var maxEnd float64
		for i, s := range ch.Segments {
			if i == 0 || s.ClipBegin < minBegin {
				minBegin = s.ClipBegin
			}
			if s.ClipEnd > maxEnd {
				maxEnd = s.ClipEnd
			}
		}
		ovDur := maxEnd - minBegin
		if ovDur <= 0 && maxEnd > 0 {
			ovDur = maxEnd
		}
		if ch.OverlayDurationSeconds > ovDur {
			ovDur = ch.OverlayDurationSeconds
		}
		if ch.OverlayDurationSeconds > computedTotalDur {
			computedTotalDur = ch.OverlayDurationSeconds
		} else if maxEnd > computedTotalDur {
			computedTotalDur = maxEnd
		}

		smilXML := buildChapterSMILXML(smilFullPath, chapFull, ch.Segments)
		desiredSMIL[overlayID] = &desiredSMILItem{
			ID:       overlayID,
			RelHref:  smilRelHref,
			FullPath: smilFullPath,
			Duration: ovDur,
			XMLBytes: smilXML,
		}
		desiredSMILOrder = append(desiredSMILOrder, overlayID)
		smilFilesByPath[strings.ToLower(smilFullPath)] = smilXML
	}

	totalDuration := opts.TotalDurationSeconds
	if totalDuration <= 0 {
		totalDuration = computedTotalDur
	}

	// Build updated OPF bytes surgically.
	newOPFData, err := updateOPFMediaOverlays(opfData, parsedOPF, opts, chapterOverlayByItemID, desiredSMIL, desiredSMILOrder, totalDuration)
	if err != nil {
		return fmt.Errorf("updating opf media overlays: %w", err)
	}

	// Write updated archive atomically in the same directory.
	randBuf := make([]byte, 4)
	_, _ = rand.Read(randBuf)
	tmpPath := fmt.Sprintf("%s.tmp.%s", cleanPath, hex.EncodeToString(randBuf))
	tmpFile, err := os.OpenFile(tmpPath, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, fi.Mode().Perm())
	if err != nil {
		return fmt.Errorf("creating temp epub file: %w", err)
	}
	cleanupTmp := true
	defer func() {
		tmpFile.Close()
		if cleanupTmp {
			_ = os.Remove(tmpPath)
		}
	}()

	zw := zip.NewWriter(tmpFile)

	// 1. Entry 1: uncompressed mimetype
	mw, err := zw.CreateHeader(&zip.FileHeader{
		Name:     "mimetype",
		Method:   zip.Store,
		Modified: time.Now(),
	})
	if err != nil {
		return fmt.Errorf("creating mimetype entry: %w", err)
	}
	if _, err := mw.Write([]byte("application/epub+zip")); err != nil {
		return fmt.Errorf("writing mimetype entry: %w", err)
	}

	writtenPaths := make(map[string]bool)
	for _, entry := range zr.File {
		if entry.Name == "mimetype" || entry.Name == "" {
			continue
		}
		entryClean := cleanArchivePath(entry.Name)
		entryKey := strings.ToLower(entryClean)

		if entry.Name == rootPath || entryClean == cleanRootPath {
			w, err := zw.CreateHeader(&zip.FileHeader{
				Name:     rootPath,
				Method:   zip.Deflate,
				Modified: time.Now(),
			})
			if err != nil {
				return fmt.Errorf("creating opf entry: %w", err)
			}
			if _, err := w.Write(newOPFData); err != nil {
				return fmt.Errorf("writing updated opf entry: %w", err)
			}
			writtenPaths[entryKey] = true
			continue
		}

		if replacement, ok := updatedXHTMLByPath[entryKey]; ok {
			w, err := zw.CreateHeader(&zip.FileHeader{
				Name:     entry.Name,
				Method:   zip.Deflate,
				Modified: time.Now(),
			})
			if err != nil {
				return fmt.Errorf("creating updated xhtml entry %s: %w", entry.Name, err)
			}
			if _, err := w.Write(replacement); err != nil {
				return fmt.Errorf("writing updated xhtml entry %s: %w", entry.Name, err)
			}
			writtenPaths[entryKey] = true
			continue
		}

		if smilBytes, ok := smilFilesByPath[entryKey]; ok {
			w, err := zw.CreateHeader(&zip.FileHeader{
				Name:     entry.Name,
				Method:   zip.Deflate,
				Modified: time.Now(),
			})
			if err != nil {
				return fmt.Errorf("creating updated smil entry %s: %w", entry.Name, err)
			}
			if _, err := w.Write(smilBytes); err != nil {
				return fmt.Errorf("writing updated smil entry %s: %w", entry.Name, err)
			}
			writtenPaths[entryKey] = true
			continue
		}

		// Drop obsolete/stale SMIL entries that are no longer referenced
		if oldSMILPaths[entryKey] {
			continue
		}

		w, err := zw.CreateHeader(&zip.FileHeader{
			Name:     entry.Name,
			Method:   entry.Method,
			Modified: entry.Modified,
		})
		if err != nil {
			return fmt.Errorf("creating entry %s: %w", entry.Name, err)
		}
		rc, err := entry.Open()
		if err != nil {
			return fmt.Errorf("opening source entry %s: %w", entry.Name, err)
		}
		_, copyErr := io.Copy(w, rc)
		rc.Close()
		if copyErr != nil {
			return fmt.Errorf("copying entry %s: %w", entry.Name, copyErr)
		}
		writtenPaths[entryKey] = true
	}

	// Write any newly created SMIL files that didn't already exist in the source zip.
	for _, ovID := range desiredSMILOrder {
		item := desiredSMIL[ovID]
		key := strings.ToLower(item.FullPath)
		if writtenPaths[key] {
			continue
		}
		w, err := zw.CreateHeader(&zip.FileHeader{
			Name:     item.FullPath,
			Method:   zip.Deflate,
			Modified: time.Now(),
		})
		if err != nil {
			return fmt.Errorf("creating new smil entry %s: %w", item.FullPath, err)
		}
		if _, err := w.Write(item.XMLBytes); err != nil {
			return fmt.Errorf("writing new smil entry %s: %w", item.FullPath, err)
		}
		writtenPaths[key] = true
	}

	if err := zw.Close(); err != nil {
		return fmt.Errorf("closing zip writer: %w", err)
	}
	if err := tmpFile.Close(); err != nil {
		return fmt.Errorf("closing temp file: %w", err)
	}
	_ = os.Chmod(tmpPath, fi.Mode().Perm())

	if err := os.Rename(tmpPath, cleanPath); err != nil {
		return fmt.Errorf("replacing original epub file: %w", err)
	}
	cleanupTmp = false
	return nil
}

func updateOPFMediaOverlays(
	rawOPF []byte,
	parsedOPF *opfPackage,
	opts MediaOverlayUpdateOptions,
	chapterOverlayByItemID map[string]string,
	desiredSMIL map[string]*desiredSMILItem,
	desiredSMILOrder []string,
	totalDuration float64,
) ([]byte, error) {
	// 1. Update <metadata>...</metadata>
	metaOpen := opfMetadataOpenRegex.FindIndex(rawOPF)
	metaClose := opfMetadataCloseRegex.FindIndex(rawOPF)
	if metaOpen == nil || metaClose == nil || metaClose[0] < metaOpen[1] {
		return nil, fmt.Errorf("valid <metadata> block not found in opf")
	}

	metaInner := rawOPF[metaOpen[1]:metaClose[0]]
	metaInner = opfMetaDurationRegex.ReplaceAll(metaInner, nil)

	hasActiveClass := false
	hasPlaybackClass := false
	for _, m := range parsedOPF.Metadata.Metas {
		prop := strings.ToLower(strings.TrimSpace(m.Property))
		name := strings.ToLower(strings.TrimSpace(m.Name))
		if prop == "media:active-class" || name == "media:active-class" {
			hasActiveClass = true
		}
		if prop == "media:playback-active-class" || name == "media:playback-active-class" {
			hasPlaybackClass = true
		}
	}

	var metaAdd strings.Builder
	if len(metaInner) > 0 && metaInner[len(metaInner)-1] != '\n' {
		metaAdd.WriteByte('\n')
	}
	if !hasActiveClass {
		activeCls := strings.TrimSpace(opts.ActiveClass)
		if activeCls == "" {
			activeCls = "-epub-media-overlay-active"
		}
		metaAdd.WriteString(fmt.Sprintf("    <meta property=\"media:active-class\">%s</meta>\n", escapeXML(activeCls)))
	}
	if !hasPlaybackClass {
		playCls := strings.TrimSpace(opts.PlaybackActiveClass)
		if playCls == "" {
			playCls = "-epub-media-overlay-playing"
		}
		metaAdd.WriteString(fmt.Sprintf("    <meta property=\"media:playback-active-class\">%s</meta>\n", escapeXML(playCls)))
	}
	for _, ovID := range desiredSMILOrder {
		sm := desiredSMIL[ovID]
		if sm.Duration > 0 {
			metaAdd.WriteString(fmt.Sprintf("    <meta property=\"media:duration\" refines=\"#%s\">%s</meta>\n", escapeAttr(sm.ID), FormatSMILClock(sm.Duration)))
		}
	}
	if totalDuration > 0 {
		metaAdd.WriteString(fmt.Sprintf("    <meta property=\"media:duration\">%s</meta>\n", FormatSMILClock(totalDuration)))
	}

	var step1 bytes.Buffer
	step1.Write(rawOPF[:metaOpen[1]])
	step1.Write(metaInner)
	step1.WriteString(metaAdd.String())
	step1.WriteString("  ")
	step1.Write(rawOPF[metaClose[0]:])

	opfAfterMeta := step1.Bytes()

	// 2. Update <manifest>...</manifest>
	manOpen := opfManifestOpenRegex.FindIndex(opfAfterMeta)
	manClose := opfManifestCloseRegex.FindIndex(opfAfterMeta)
	if manOpen == nil || manClose == nil || manClose[0] < manOpen[1] {
		return nil, fmt.Errorf("valid <manifest> block not found in opf")
	}

	manInner := string(opfAfterMeta[manOpen[1]:manClose[0]])
	writtenSMILIDs := make(map[string]bool)

	updatedManInner := opfItemTagRegex.ReplaceAllStringFunc(manInner, func(match string) string {
		sub := opfItemTagRegex.FindStringSubmatch(match)
		if len(sub) < 2 {
			return match
		}
		attrs := parseXMLAttrsSimple(sub[1])
		id := strings.TrimSpace(attrs["id"])
		href := strings.TrimSpace(attrs["href"])
		mt := strings.ToLower(strings.TrimSpace(attrs["media-type"]))

		if mt == "application/smil+xml" || strings.HasSuffix(strings.ToLower(href), ".smil") {
			if sm, keep := desiredSMIL[id]; keep {
				writtenSMILIDs[id] = true
				return fmt.Sprintf(`<item id="%s" href="%s" media-type="application/smil+xml"/>`, escapeAttr(sm.ID), escapeAttr(sm.RelHref))
			}
			// Drop stale/unused SMIL item
			return ""
		}

		if ovID, isChapter := chapterOverlayByItemID[id]; isChapter {
			attrStr := opfMediaOverlayAttr.ReplaceAllString(sub[1], "")
			attrStr = strings.TrimRight(attrStr, " \t")
			if ovID != "" {
				attrStr += fmt.Sprintf(` media-overlay="%s"`, escapeAttr(ovID))
			}
			if strings.HasSuffix(strings.TrimSpace(match), "/>") {
				return "<item" + attrStr + "/>"
			}
			return "<item" + attrStr + "></item>"
		}

		return match
	})

	// Clean up blank lines left behind by removed SMIL items
	blankLineRegex := regexp.MustCompile(`\n[ \t]*\n`)
	updatedManInner = blankLineRegex.ReplaceAllString(updatedManInner, "\n")

	var manAdd strings.Builder
	if len(updatedManInner) > 0 && !strings.HasSuffix(updatedManInner, "\n") {
		manAdd.WriteByte('\n')
	}
	for _, ovID := range desiredSMILOrder {
		if writtenSMILIDs[ovID] {
			continue
		}
		sm := desiredSMIL[ovID]
		manAdd.WriteString(fmt.Sprintf("    <item id=\"%s\" href=\"%s\" media-type=\"application/smil+xml\"/>\n", escapeAttr(sm.ID), escapeAttr(sm.RelHref)))
	}

	var result bytes.Buffer
	result.Write(opfAfterMeta[:manOpen[1]])
	result.WriteString(updatedManInner)
	result.WriteString(manAdd.String())
	if !strings.HasSuffix(manAdd.String(), "  ") && !strings.HasSuffix(updatedManInner, "  ") {
		result.WriteString("  ")
	}
	result.Write(opfAfterMeta[manClose[0]:])

	return result.Bytes(), nil
}
