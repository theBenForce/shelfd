package epub_test

import (
	"strings"
	"testing"

	"github.com/shelfd/shelfd/internal/epub"
)

func TestChunkChapterParagraphs_Empty(t *testing.T) {
	chunks := epub.ChunkChapterParagraphs("", 200, 500)
	if len(chunks) != 0 {
		t.Errorf("expected 0 chunks, got %d", len(chunks))
	}
}

func TestChunkChapterParagraphs_GroupingDialogue(t *testing.T) {
	text := `
"Are you ready?" she asked.

"As ready as I'll ever be," he replied, checking the chronometer on his wrist.

The hangar bay hissed as the pressure locks engaged. Outside, the dust of Mars blew against the reinforced viewport in reddish waves.
`
	chunks := epub.ChunkChapterParagraphs(text, 100, 300)
	if len(chunks) != 1 {
		t.Fatalf("expected 1 chunk, got %d", len(chunks))
	}

	c := chunks[0]
	if c.StartParagraph != 1 || c.EndParagraph != 3 {
		t.Errorf("expected paragraph range 1-3, got %d-%d", c.StartParagraph, c.EndParagraph)
	}
	if !strings.Contains(c.Content, "Are you ready?") || !strings.Contains(c.Content, "reinforced viewport") {
		t.Errorf("expected combined content in chunk, got %s", c.Content)
	}
}

func TestChunkChapterParagraphs_SplittingAtMaxChars(t *testing.T) {
	para1 := strings.Repeat("Alpha bravo charlie delta. ", 10) // ~270 chars
	para2 := strings.Repeat("Echo foxtrot golf hotel. ", 10)   // ~250 chars
	para3 := strings.Repeat("India juliet kilo lima. ", 10)    // ~240 chars

	text := strings.Join([]string{para1, para2, para3}, "\n\n")

	chunks := epub.ChunkChapterParagraphs(text, 200, 400)
	if len(chunks) < 2 {
		t.Fatalf("expected at least 2 chunks, got %d", len(chunks))
	}

	if chunks[0].StartParagraph != 1 {
		t.Errorf("expected chunk 0 to start at paragraph 1, got %d", chunks[0].StartParagraph)
	}
	lastChunk := chunks[len(chunks)-1]
	if lastChunk.EndParagraph != 3 {
		t.Errorf("expected last chunk to end at paragraph 3, got %d", lastChunk.EndParagraph)
	}
}

func TestChunkChapterParagraphs_HeadingSplitting(t *testing.T) {
	text := `
Paragraph one has enough text to satisfy the minimum character count of the chunker easily.

Paragraph two continues the discussion with even more detailed explanation.

# New Major Section

This is paragraph four under the new heading.
`
	chunks := epub.ChunkChapterParagraphs(text, 100, 800)
	if len(chunks) != 2 {
		t.Fatalf("expected 2 chunks split at heading, got %d", len(chunks))
	}

	if chunks[0].EndParagraph != 2 {
		t.Errorf("expected first chunk to end at paragraph 2, got %d", chunks[0].EndParagraph)
	}
	if chunks[1].StartParagraph != 3 {
		t.Errorf("expected second chunk to start at paragraph 3 (# New Major Section), got %d", chunks[1].StartParagraph)
	}
}

func TestChunkChapterParagraphs_MassiveSingleBlockBounded(t *testing.T) {
	// 100,000-byte single block with no "\n\n" breaks.
	massive := strings.Repeat("The quick brown fox jumps over the lazy dog.\n", 2300)
	chunks := epub.ChunkChapterParagraphs(massive, 400, 1000)
	if len(chunks) < 90 {
		t.Fatalf("expected many bounded chunks for 100k block, got %d", len(chunks))
	}
	for i, c := range chunks {
		if len(c.Content) > 1000 {
			t.Fatalf("chunk %d exceeded 1000 UTF-8 bytes: got %d", i, len(c.Content))
		}
	}
}

func TestChunkChapterParagraphs_CJKRuneSafeAndNULStripping(t *testing.T) {
	// 600 3-byte CJK runes = 1,800 UTF-8 bytes plus embedded NUL bytes.
	cjk := strings.Repeat("漢", 300) + "\x00" + strings.Repeat("字", 300)
	chunks := epub.ChunkChapterParagraphs(cjk, 200, 1000)
	if len(chunks) < 2 {
		t.Fatalf("expected at least 2 CJK chunks, got %d", len(chunks))
	}
	for i, c := range chunks {
		if len(c.Content) > 1000 {
			t.Fatalf("CJK chunk %d exceeded 1000 bytes: got %d", i, len(c.Content))
		}
		if strings.ContainsRune(c.Content, '\x00') {
			t.Fatalf("chunk %d retained NUL byte", i)
		}
		if strings.ContainsRune(c.Content, '\uFFFD') {
			t.Fatalf("chunk %d split a multi-byte UTF-8 rune", i)
		}
	}
}

func TestChunkPagedParagraphs_MultiPageRangeTracking(t *testing.T) {
	pages := []epub.PagedText{
		{PageNumber: 10, Text: "Short intro on page ten."},
		{PageNumber: 11, Text: "Continuation on page eleven with enough text.\n\nSecond paragraph on page eleven."},
		{PageNumber: 12, Text: strings.Repeat("Dense technical text on page twelve. ", 35)},
	}
	chunks := epub.ChunkPagedParagraphs(pages, 100, 1000)
	if len(chunks) < 2 {
		t.Fatalf("expected at least 2 paged chunks, got %d", len(chunks))
	}
	if chunks[0].StartPage == nil || chunks[0].EndPage == nil {
		t.Fatalf("expected non-nil StartPage and EndPage on chunk 0")
	}
	if *chunks[0].StartPage != 10 || *chunks[0].EndPage != 11 {
		t.Errorf("expected chunk 0 to span pages 10..11, got %d..%d", *chunks[0].StartPage, *chunks[0].EndPage)
	}
	last := chunks[len(chunks)-1]
	if last.StartPage == nil || last.EndPage == nil || *last.StartPage != 12 || *last.EndPage != 12 {
		t.Errorf("expected last chunk to be on page 12, got %v..%v", last.StartPage, last.EndPage)
	}
	for i, c := range chunks {
		if len(c.Content) > 1000 {
			t.Fatalf("paged chunk %d exceeded 1000 bytes: got %d", i, len(c.Content))
		}
	}
}

