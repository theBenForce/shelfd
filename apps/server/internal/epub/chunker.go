package epub

import (
	"strings"
	"unicode/utf8"
)

// ParagraphChunk represents a consolidated range of paragraphs within a chapter.
type ParagraphChunk struct {
	StartParagraph int
	EndParagraph   int
	StartPage      *int
	EndPage        *int
	Content        string
}

// PagedText associates extracted plaintext with its 1-based page number.
type PagedText struct {
	PageNumber int
	Text       string
}

const (
	DefaultMinChunkChars = 400
	DefaultMaxChunkChars = 1000 // UTF-8 byte ceiling fitting 512-token local and 8,192-token cloud embedding models
)

// SanitizeUTF8 strips NUL (\x00) bytes and invalid UTF-8 byte sequences.
func SanitizeUTF8(s string) string {
	if s == "" {
		return ""
	}
	if !utf8.ValidString(s) {
		s = strings.ToValidUTF8(s, "")
	}
	if strings.ContainsRune(s, '\x00') {
		s = strings.ReplaceAll(s, "\x00", "")
	}
	return s
}

// TruncateUTF8Bytes truncates s to at most maxBytes UTF-8 bytes on a valid rune boundary.
func TruncateUTF8Bytes(s string, maxBytes int) string {
	s = SanitizeUTF8(s)
	if maxBytes <= 0 || len(s) <= maxBytes {
		return s
	}
	cut := maxBytes
	for cut > 0 && !utf8.RuneStart(s[cut]) {
		cut--
	}
	return strings.TrimSpace(s[:cut])
}

// splitOversizedParagraph recursively splits a single paragraph exceeding maxBytes on
// sentence boundaries (". ", "? ", "! ", ".\n"), then whitespace word boundaries, and
// finally valid UTF-8 rune boundaries so every emitted piece is <= maxBytes bytes.
func splitOversizedParagraph(text string, maxBytes int) []string {
	text = strings.TrimSpace(SanitizeUTF8(text))
	if text == "" {
		return nil
	}
	if len(text) <= maxBytes {
		return []string{text}
	}

	var out []string
	remaining := text
	for len(remaining) > maxBytes {
		window := remaining[:maxBytes]
		// Ensure window ends on a valid UTF-8 rune boundary.
		end := len(window)
		for end > 0 && !utf8.RuneStart(remaining[end]) {
			end--
		}
		if end == 0 {
			// Single rune larger than maxBytes; advance by one full rune.
			_, size := utf8.DecodeRuneInString(remaining)
			if size <= 0 {
				break
			}
			out = append(out, remaining[:size])
			remaining = strings.TrimSpace(remaining[size:])
			continue
		}
		window = remaining[:end]

		splitAt := -1

		// 1. Prefer sentence boundaries within the second half (or any position > 0) of the window.
		for _, sep := range []string{". ", "? ", "! ", ".\n"} {
			if idx := strings.LastIndex(window, sep); idx >= 0 {
				cand := idx + len(sep)
				if cand > splitAt {
					splitAt = cand
				}
			}
		}

		// 2. Fallback to whitespace word boundaries.
		if splitAt <= 0 {
			for i := len(window) - 1; i >= 0; i-- {
				b := window[i]
				if b == ' ' || b == '\t' || b == '\n' {
					splitAt = i + 1
					break
				}
			}
		}

		// 3. Final fallback: hard UTF-8 rune boundary.
		if splitAt <= 0 {
			splitAt = end
		}

		piece := strings.TrimSpace(remaining[:splitAt])
		if piece != "" {
			out = append(out, piece)
		}
		remaining = strings.TrimSpace(remaining[splitAt:])
	}

	if remaining != "" {
		out = append(out, remaining)
	}
	return out
}

// ChunkChapterParagraphs groups raw chapter paragraphs into semantic chunks capped at maxBytes UTF-8 bytes.
// Paragraph numbering is 1-based and matches the paragraph splitting in read_chapter_content.
func ChunkChapterParagraphs(contentPlain string, minChars, maxChars int) []ParagraphChunk {
	if minChars <= 0 {
		minChars = DefaultMinChunkChars
	}
	if maxChars <= 0 || maxChars < minChars {
		maxChars = DefaultMaxChunkChars
		if maxChars < minChars {
			maxChars = minChars
		}
	}

	normalized := strings.ReplaceAll(SanitizeUTF8(contentPlain), "\r\n", "\n")
	rawParas := strings.Split(normalized, "\n\n")

	type indexedPara struct {
		index int
		text  string
	}

	var paras []indexedPara
	for i, p := range rawParas {
		clean := strings.TrimSpace(p)
		if clean == "" {
			continue
		}
		for _, piece := range splitOversizedParagraph(clean, maxChars) {
			paras = append(paras, indexedPara{
				index: i + 1, // 1-based index
				text:  piece,
			})
		}
	}

	if len(paras) == 0 {
		return nil
	}

	var chunks []ParagraphChunk
	var curTexts []string
	startIdx := paras[0].index
	endIdx := paras[0].index
	curLen := 0

	flush := func() {
		if len(curTexts) > 0 {
			chunks = append(chunks, ParagraphChunk{
				StartParagraph: startIdx,
				EndParagraph:   endIdx,
				Content:        strings.Join(curTexts, "\n\n"),
			})
			curTexts = nil
			curLen = 0
		}
	}

	for _, p := range paras {
		pLen := len(p.text)
		isHeading := strings.HasPrefix(p.text, "# ") || strings.HasPrefix(p.text, "## ") || strings.HasPrefix(p.text, "### ")

		// Flush before adding if appending would exceed maxChars, or at a heading once minChars is met.
		if len(curTexts) > 0 {
			sepLen := 2
			if curLen+sepLen+pLen > maxChars || (isHeading && curLen >= minChars) {
				flush()
			}
		}

		if len(curTexts) == 0 {
			startIdx = p.index
		} else {
			curLen += 2 // account for \n\n separator
		}
		curTexts = append(curTexts, p.text)
		endIdx = p.index
		curLen += pLen

		if curLen >= maxChars {
			flush()
		}
	}

	flush()
	return chunks
}

// ChunkPagedParagraphs groups page-attributed plaintext into UTF-8 byte-bounded chunks,
// preserving 1-based StartPage and EndPage across multi-page paragraph merges.
func ChunkPagedParagraphs(pages []PagedText, minBytes, maxBytes int) []ParagraphChunk {
	if minBytes <= 0 {
		minBytes = DefaultMinChunkChars
	}
	if maxBytes <= 0 || maxBytes < minBytes {
		maxBytes = DefaultMaxChunkChars
		if maxBytes < minBytes {
			maxBytes = minBytes
		}
	}

	type indexedPagedPara struct {
		index int
		page  int
		text  string
	}

	var paras []indexedPagedPara
	paraIndex := 0
	for _, pg := range pages {
		normalized := strings.ReplaceAll(SanitizeUTF8(pg.Text), "\r\n", "\n")
		normalized = strings.ReplaceAll(normalized, "\r", "\n")
		for _, raw := range strings.Split(normalized, "\n\n") {
			clean := strings.TrimSpace(raw)
			if clean == "" {
				continue
			}
			paraIndex++
			for _, piece := range splitOversizedParagraph(clean, maxBytes) {
				paras = append(paras, indexedPagedPara{
					index: paraIndex,
					page:  pg.PageNumber,
					text:  piece,
				})
			}
		}
	}

	if len(paras) == 0 {
		return nil
	}

	var chunks []ParagraphChunk
	var curTexts []string
	startIdx := paras[0].index
	endIdx := paras[0].index
	startPage := paras[0].page
	endPage := paras[0].page
	curLen := 0

	flush := func() {
		if len(curTexts) > 0 {
			sp := startPage
			ep := endPage
			chunks = append(chunks, ParagraphChunk{
				StartParagraph: startIdx,
				EndParagraph:   endIdx,
				StartPage:      &sp,
				EndPage:        &ep,
				Content:        strings.Join(curTexts, "\n\n"),
			})
			curTexts = nil
			curLen = 0
		}
	}

	for _, p := range paras {
		pLen := len(p.text)
		isHeading := strings.HasPrefix(p.text, "# ") || strings.HasPrefix(p.text, "## ") || strings.HasPrefix(p.text, "### ")

		if len(curTexts) > 0 {
			if curLen+2+pLen > maxBytes || (isHeading && curLen >= minBytes) {
				flush()
			}
		}

		if len(curTexts) == 0 {
			startIdx = p.index
			startPage = p.page
			endPage = p.page
		} else {
			curLen += 2
		}
		curTexts = append(curTexts, p.text)
		endIdx = p.index
		if p.page < startPage {
			startPage = p.page
		}
		if p.page > endPage {
			endPage = p.page
		}
		curLen += pLen

		if curLen >= maxBytes {
			flush()
		}
	}

	flush()
	return chunks
}
