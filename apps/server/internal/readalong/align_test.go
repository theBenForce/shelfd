package readalong

import (
	"fmt"
	"testing"
)

func TestAlignWords_ExactNumbersAndNormalization(t *testing.T) {
	doc := []AlignDocWord{
		{ChapterIndex: 1, FragmentID: "w1", Text: "Four"},
		{ChapterIndex: 1, FragmentID: "w2", Text: "skeletons"},
		{ChapterIndex: 1, FragmentID: "w3", Text: "don't"},
		{ChapterIndex: 1, FragmentID: "w4", Text: "walk"},
		{ChapterIndex: 1, FragmentID: "w5", Text: "21"},
		{ChapterIndex: 1, FragmentID: "w6", Text: "miles"},
		{ChapterIndex: 1, FragmentID: "w7", Text: "1st"},
		{ChapterIndex: 1, FragmentID: "w8", Text: "time."},
	}
	spoken := []TimedWord{
		{Text: "4", Begin: 0.50, End: 0.80},
		{Text: "skeletons", Begin: 0.80, End: 1.40},
		{Text: "don’t", Begin: 1.40, End: 1.75},
		{Text: "walk", Begin: 1.75, End: 2.10},
		{Text: "twenty", Begin: 2.10, End: 2.45},
		{Text: "one", Begin: 2.45, End: 2.75},
		{Text: "miles", Begin: 2.75, End: 3.15},
		{Text: "first", Begin: 3.15, End: 3.55},
		{Text: "time", Begin: 3.55, End: 3.95},
	}

	aligned, matched, err := AlignWords(doc, spoken)
	if err != nil {
		t.Fatalf("AlignWords failed: %v", err)
	}
	if matched != len(doc) {
		t.Fatalf("expected all %d words matched, got %d", len(doc), matched)
	}
	for i, w := range aligned {
		if !w.Matched {
			t.Errorf("word %d (%q) not matched", i, w.Text)
		}
		if w.End <= w.Begin {
			t.Errorf("word %d (%q) has non-positive duration [%v, %v]", i, w.Text, w.Begin, w.End)
		}
		if i > 0 && w.Begin < aligned[i-1].End {
			t.Errorf("word %d overlaps previous: prev.End=%v, cur.Begin=%v", i, aligned[i-1].End, w.Begin)
		}
	}
	if aligned[4].Begin != 2.10 || aligned[4].End != 2.75 {
		t.Errorf("expected coalesced '21' -> [2.10, 2.75], got [%v, %v]", aligned[4].Begin, aligned[4].End)
	}
}

func TestAlignWords_SkipsUnnarratedFrontAndBackMatter(t *testing.T) {
	doc := []AlignDocWord{
		// Chapter 1: cover page (not narrated)
		{ChapterIndex: 1, FragmentID: "c1_1", Text: "PETER"},
		{ChapterIndex: 1, FragmentID: "c1_2", Text: "RABBIT"},
		// Chapter 2: copyright page (not narrated)
		{ChapterIndex: 2, FragmentID: "c2_1", Text: "Copyright"},
		{ChapterIndex: 2, FragmentID: "c2_2", Text: "2020"},
		{ChapterIndex: 2, FragmentID: "c2_3", Text: "Publisher"},
		{ChapterIndex: 2, FragmentID: "c2_4", Text: "Press"},
		// Chapter 3: actual story (narrated)
		{ChapterIndex: 3, FragmentID: "c3_1", Text: "Once"},
		{ChapterIndex: 3, FragmentID: "c3_2", Text: "upon"},
		{ChapterIndex: 3, FragmentID: "c3_3", Text: "a"},
		{ChapterIndex: 3, FragmentID: "c3_4", Text: "time."},
		// Chapter 4: back matter colophon (not narrated)
		{ChapterIndex: 4, FragmentID: "c4_1", Text: "Printed"},
		{ChapterIndex: 4, FragmentID: "c4_2", Text: "in"},
		{ChapterIndex: 4, FragmentID: "c4_3", Text: "London"},
	}
	spoken := []TimedWord{
		{Text: "Once", Begin: 2.0, End: 2.5},
		{Text: "upon", Begin: 2.5, End: 3.0},
		{Text: "a", Begin: 3.0, End: 3.2},
		{Text: "time", Begin: 3.2, End: 3.8},
	}

	aligned, matched, err := AlignWords(doc, spoken)
	if err != nil {
		t.Fatalf("AlignWords failed: %v", err)
	}
	if matched != 4 {
		t.Fatalf("expected 4 matched words (chapter 3 only), got %d", matched)
	}
	for i := 0; i < 6; i++ {
		if aligned[i].Matched {
			t.Errorf("front-matter word %d (%q) should not be matched", i, aligned[i].Text)
		}
	}
	for i := 6; i < 10; i++ {
		if !aligned[i].Matched {
			t.Errorf("story word %d (%q) should be matched", i, aligned[i].Text)
		}
	}
	for i := 10; i < len(aligned); i++ {
		if aligned[i].Matched {
			t.Errorf("back-matter word %d (%q) should not be matched", i, aligned[i].Text)
		}
	}
}

func TestAlignWords_InteriorInterpolationAndMonotonicity(t *testing.T) {
	doc := []AlignDocWord{
		{ChapterIndex: 1, FragmentID: "w1", Text: "Once"},
		{ChapterIndex: 1, FragmentID: "w2", Text: "upon"},
		{ChapterIndex: 1, FragmentID: "w3", Text: "a"},
		{ChapterIndex: 1, FragmentID: "w4", Text: "very"},
		{ChapterIndex: 1, FragmentID: "w5", Text: "dark"},
		{ChapterIndex: 1, FragmentID: "w6", Text: "night"},
	}
	// Adjacent words match touching timestamps (1.50 == 1.50) around missed "very dark"
	spoken := []TimedWord{
		{Text: "Once", Begin: 0.50, End: 1.00},
		{Text: "upon", Begin: 1.00, End: 1.30},
		{Text: "a", Begin: 1.30, End: 1.50},
		{Text: "night", Begin: 1.50, End: 2.20},
	}

	aligned, matched, err := AlignWords(doc, spoken)
	if err != nil {
		t.Fatalf("AlignWords failed: %v", err)
	}
	if matched != len(doc) {
		t.Fatalf("expected all %d words matched via interior interpolation, got %d", len(doc), matched)
	}
	for i, w := range aligned {
		if !w.Matched {
			t.Errorf("word %d (%q) should be matched/interpolated", i, w.Text)
		}
		if w.End <= w.Begin {
			t.Errorf("word %d (%q) has non-positive duration [%v, %v]", i, w.Text, w.Begin, w.End)
		}
		if i > 0 && w.Begin < aligned[i-1].End-1e-9 {
			t.Errorf("word %d overlaps previous: prev.End=%v cur.Begin=%v", i, aligned[i-1].End, w.Begin)
		}
	}
}

func TestAlignWords_LargeDocumentAnchorDivideAndConquer(t *testing.T) {
	const wordCount = 2600 // m*n = 6.76M > maxExactDPCells
	doc := make([]AlignDocWord, wordCount)
	spoken := make([]TimedWord, 0, wordCount)

	tCursor := 0.0
	for i := 0; i < wordCount; i++ {
		txt := fmt.Sprintf("word_%04d", i)
		if i%17 == 0 {
			txt = "the"
		}
		doc[i] = AlignDocWord{
			ChapterIndex: (i / 200) + 1,
			FragmentID:   fmt.Sprintf("f_%d", i),
			Text:         txt,
		}
		// Drop a couple interior words to test gap recovery across anchor windows
		if i == 500 || i == 1500 {
			tCursor += 0.25
			continue
		}
		spoken = append(spoken, TimedWord{
			Text:  txt,
			Begin: tCursor,
			End:   tCursor + 0.20,
		})
		tCursor += 0.22
	}

	aligned, matched, err := AlignWords(doc, spoken)
	if err != nil {
		t.Fatalf("large document AlignWords failed: %v", err)
	}
	if matched != wordCount {
		t.Fatalf("expected %d matched/interpolated words, got %d", wordCount, matched)
	}
	for i := 1; i < len(aligned); i++ {
		if aligned[i].Begin < aligned[i-1].End-1e-9 {
			t.Fatalf("non-monotonic output at index %d: prev.End=%v cur.Begin=%v", i, aligned[i-1].End, aligned[i].Begin)
		}
	}
}

func TestAlignWords_ErrorCases(t *testing.T) {
	doc := []AlignDocWord{
		{ChapterIndex: 1, FragmentID: "w1", Text: "Alpha"},
		{ChapterIndex: 1, FragmentID: "w2", Text: "Beta"},
	}

	if _, _, err := AlignWords(doc, nil); err == nil {
		t.Errorf("expected error for 0 spoken words")
	}
	if _, _, err := AlignWords(nil, []TimedWord{{Text: "Alpha", Begin: 0, End: 1}}); err == nil {
		t.Errorf("expected error for 0 doc words")
	}
	if _, _, err := AlignWords(doc, []TimedWord{{Text: "Completely", Begin: 0, End: 1}, {Text: "Different", Begin: 1, End: 2}}); err == nil {
		t.Errorf("expected error when 0 spoken words match book text")
	}
}
