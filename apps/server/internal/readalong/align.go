package readalong

import (
	"fmt"
	"math"
	"sort"
	"strconv"
	"strings"
	"unicode"
)

// AlignDocWord describes a tokenized word from an EPUB spine document waiting for timestamps.
type AlignDocWord struct {
	ChapterIndex int
	FragmentID   string
	Text         string
}

// AlignedDocWord represents the synchronized timing result for an EPUB word.
type AlignedDocWord struct {
	ChapterIndex int
	FragmentID   string
	Text         string
	Begin        float64
	End          float64
	Matched      bool // true when assigned either via direct STT match or interior interpolation
}

// NormalizeWord reduces a token to its lowercase alphanumeric canonical comparison form,
// stripping surrounding/internal punctuation and curly apostrophes.
func NormalizeWord(raw string) string {
	s := strings.TrimSpace(strings.ToLower(raw))
	if s == "" {
		return ""
	}
	var b strings.Builder
	b.Grow(len(s))
	for _, r := range s {
		switch {
		case unicode.IsLetter(r), unicode.IsDigit(r):
			b.WriteRune(r)
		case r == '\'' || r == '’' || r == '‘' || r == '`' || r == '-':
			// Collapse apostrophes/hyphens for comparison ("don't" == "dont", "well-done" == "welldone")
		}
	}
	return b.String()
}

var cardinals0To19 = map[int]string{
	0: "zero", 1: "one", 2: "two", 3: "three", 4: "four",
	5: "five", 6: "six", 7: "seven", 8: "eight", 9: "nine",
	10: "ten", 11: "eleven", 12: "twelve", 13: "thirteen", 14: "fourteen",
	15: "fifteen", 16: "sixteen", 17: "seventeen", 18: "eighteen", 19: "nineteen",
}

var tensWords = map[int]string{
	20: "twenty", 30: "thirty", 40: "forty", 50: "fifty",
	60: "sixty", 70: "seventy", 80: "eighty", 90: "ninety",
}

var wordToNumber0To99 = func() map[string]int {
	m := make(map[string]int, 100)
	for n, w := range cardinals0To19 {
		m[w] = n
	}
	for t, tw := range tensWords {
		m[tw] = t
		for u := 1; u <= 9; u++ {
			m[tw+cardinals0To19[u]] = t + u
		}
	}
	return m
}()

var ordinalsMap = map[string]string{
	"1st": "first", "2nd": "second", "3rd": "third", "4th": "fourth", "5th": "fifth",
	"6th": "sixth", "7th": "seventh", "8th": "eighth", "9th": "ninth", "10th": "tenth",
	"11th": "eleventh", "12th": "twelfth", "13th": "thirteenth", "14th": "fourteenth",
	"15th": "fifteenth", "16th": "sixteenth", "17th": "seventeenth", "18th": "eighteenth",
	"19th": "nineteenth", "20th": "twentieth",
}

func numberWordForms(norm string) []string {
	if norm == "" {
		return nil
	}
	if ord, ok := ordinalsMap[norm]; ok {
		return []string{norm, ord}
	}
	for k, v := range ordinalsMap {
		if norm == v {
			return []string{norm, k}
		}
	}
	if n, err := strconv.Atoi(norm); err == nil && n >= 0 && n <= 99 {
		if w, ok := cardinals0To19[n]; ok {
			return []string{norm, w}
		}
		tens := (n / 10) * 10
		ones := n % 10
		if ones == 0 {
			return []string{norm, tensWords[tens]}
		}
		return []string{norm, tensWords[tens] + cardinals0To19[ones]}
	}
	if n, ok := wordToNumber0To99[norm]; ok {
		return []string{norm, strconv.Itoa(n)}
	}
	return []string{norm}
}

func canonicalCompareKey(norm string) string {
	forms := numberWordForms(norm)
	if len(forms) == 0 {
		return norm
	}
	best := forms[0]
	for _, f := range forms[1:] {
		if f < best {
			best = f
		}
	}
	return best
}

func scoreWordPair(docNorm, spkNorm string) (score float64, matched bool) {
	if docNorm == "" || spkNorm == "" {
		return -3.0, false
	}
	if docNorm == spkNorm {
		return 4.0, true
	}
	docForms := numberWordForms(docNorm)
	spkForms := numberWordForms(spkNorm)
	for _, df := range docForms {
		for _, sf := range spkForms {
			if df == sf {
				return 3.8, true
			}
		}
	}

	maxLen := len([]rune(docNorm))
	if sl := len([]rune(spkNorm)); sl > maxLen {
		maxLen = sl
	}
	if maxLen >= 4 {
		dist := levenshteinRunes([]rune(docNorm), []rune(spkNorm))
		sim := 1.0 - float64(dist)/float64(maxLen)
		if sim >= 0.72 {
			return 2.5*sim - 0.3, true
		}
	} else if maxLen == 3 && levenshteinRunes([]rune(docNorm), []rune(spkNorm)) == 1 {
		// Allow minor 1-rune stem variance for 3-letter words like "its"/"it's" only if prefix matches
		dr := []rune(docNorm)
		sr := []rune(spkNorm)
		if dr[0] == sr[0] {
			return 1.2, true
		}
	}
	return -3.0, false
}

func levenshteinRunes(a, b []rune) int {
	if len(a) == 0 {
		return len(b)
	}
	if len(b) == 0 {
		return len(a)
	}
	prev := make([]int, len(b)+1)
	curr := make([]int, len(b)+1)
	for j := 0; j <= len(b); j++ {
		prev[j] = j
	}
	for i := 1; i <= len(a); i++ {
		curr[0] = i
		for j := 1; j <= len(b); j++ {
			cost := 1
			if a[i-1] == b[j-1] {
				cost = 0
			}
			del := prev[j] + 1
			ins := curr[j-1] + 1
			sub := prev[j-1] + cost
			m := del
			if ins < m {
				m = ins
			}
			if sub < m {
				m = sub
			}
			curr[j] = m
		}
		prev, curr = curr, prev
	}
	return prev[len(b)]
}

// AlignWords aligns tokenized EPUB document words against STT spoken words using
// anchor-guided divide-and-conquer + banded Needleman-Wunsch dynamic programming.
// Un-narrated leading/trailing regions (such as cover/title/copyright pages) stay
// unmatched, while interior gaps are interpolated proportionally and kept strictly
// monotonic and non-overlapping.
func AlignWords(docWords []AlignDocWord, spoken []TimedWord) ([]AlignedDocWord, int, error) {
	if len(docWords) == 0 {
		return nil, 0, fmt.Errorf("book contains 0 alignable text words")
	}
	cleanSpoken := enforceMonotonicTimedWords(splitHyphenatedTimedWords(spoken))
	if len(cleanSpoken) == 0 {
		return nil, 0, fmt.Errorf("transcription produced 0 spoken words")
	}

	docNorm := make([]string, len(docWords))
	docKeys := make([]string, len(docWords))
	for i, w := range docWords {
		docNorm[i] = NormalizeWord(w.Text)
		docKeys[i] = canonicalCompareKey(docNorm[i])
	}

	// Coalesce split two-word numbers/contractions in spoken stream when matching compound numbers (20-99)
	// e.g. spoken ["twenty", "one"] vs doc ["21"] stays handled effortlessly in a gentle normalization slice.
	spkMerged := coalesceCompoundSpokenTokens(cleanSpoken, docWords)

	spkNorm := make([]string, len(spkMerged))
	spkKeys := make([]string, len(spkMerged))
	for i, w := range spkMerged {
		spkNorm[i] = NormalizeWord(w.Text)
		spkKeys[i] = canonicalCompareKey(spkNorm[i])
	}

	// docToSpoken[d] = matched index in spkMerged, or -1 if unmatched
	docToSpoken := make([]int, len(docWords))
	for i := range docToSpoken {
		docToSpoken[i] = -1
	}

	alignRecursive(docNorm, docKeys, spkNorm, spkKeys, 0, len(docWords), 0, len(spkMerged), docToSpoken)

	// Build output timestamps from direct matches
	out := make([]AlignedDocWord, len(docWords))
	firstMatchedDoc := -1
	lastMatchedDoc := -1
	directMatches := 0
	matchedChapters := make(map[int]bool)

	for i, dw := range docWords {
		out[i] = AlignedDocWord{
			ChapterIndex: dw.ChapterIndex,
			FragmentID:   dw.FragmentID,
			Text:         dw.Text,
		}
		if sIdx := docToSpoken[i]; sIdx >= 0 {
			out[i].Begin = spkMerged[sIdx].Begin
			out[i].End = spkMerged[sIdx].End
			out[i].Matched = true
			matchedChapters[dw.ChapterIndex] = true
			if firstMatchedDoc == -1 {
				firstMatchedDoc = i
			}
			lastMatchedDoc = i
			directMatches++
		}
	}

	if directMatches == 0 {
		return nil, 0, fmt.Errorf("could not align any spoken words with book text (doc words=%d, spoken words=%d)", len(docWords), len(spkMerged))
	}

	// Recover small leading/trailing unmatched runs ONLY inside the same narrated chapter when leftover
	// boundary spoken tokens exist (e.g. first word mis-transcribed on a chapter page, never on cover pages).
	if firstMatchedDoc > 0 {
		firstMatchedSpk := docToSpoken[firstMatchedDoc]
		firstChap := docWords[firstMatchedDoc].ChapterIndex
		sameChapStart := firstMatchedDoc
		for sameChapStart > 0 && docWords[sameChapStart-1].ChapterIndex == firstChap {
			sameChapStart--
		}
		leadingMissing := firstMatchedDoc - sameChapStart
		if leadingMissing > 0 && leadingMissing <= 2 && firstMatchedSpk > 0 {
			leftoverCount := firstMatchedSpk
			if leftoverCount > leadingMissing {
				leftoverCount = leadingMissing
			}
			spanStart := spkMerged[firstMatchedSpk-leftoverCount].Begin
			spanEnd := spkMerged[firstMatchedDocIndexSpoken(docToSpoken, firstMatchedDoc)-1].End
			if spanEnd > out[firstMatchedDoc].Begin {
				spanEnd = out[firstMatchedDoc].Begin
			}
			if spanEnd > spanStart {
				fillRangeProportional(out, sameChapStart, firstMatchedDoc, spanStart, spanEnd)
				firstMatchedDoc = sameChapStart
			}
		}
	}

	if lastMatchedDoc >= 0 && lastMatchedDoc+1 < len(docWords) {
		lastMatchedSpk := docToSpoken[lastMatchedDoc]
		lastChap := docWords[lastMatchedDoc].ChapterIndex
		sameChapEnd := lastMatchedDoc + 1
		for sameChapEnd < len(docWords) && docWords[sameChapEnd].ChapterIndex == lastChap {
			sameChapEnd++
		}
		trailingMissing := sameChapEnd - (lastMatchedDoc + 1)
		leftoverSpk := len(spkMerged) - (lastMatchedSpk + 1)
		if trailingMissing > 0 && trailingMissing <= 2 && leftoverSpk > 0 {
			useCount := leftoverSpk
			if useCount > trailingMissing {
				useCount = trailingMissing
			}
			spanStart := spkMerged[lastMatchedSpk+1].Begin
			if spanStart < out[lastMatchedDoc].End {
				spanStart = out[lastMatchedDoc].End
			}
			spanEnd := spkMerged[lastMatchedSpk+useCount].End
			if spanEnd > spanStart {
				fillRangeProportional(out, lastMatchedDoc+1, sameChapEnd, spanStart, spanEnd)
				lastMatchedDoc = sameChapEnd - 1
			}
		}
	}

	// Interpolate interior gaps [firstMatchedDoc .. lastMatchedDoc]
	prevMatch := -1
	for i := firstMatchedDoc; i <= lastMatchedDoc; i++ {
		if !out[i].Matched {
			continue
		}
		if prevMatch >= 0 && i > prevMatch+1 {
			prevSpk := docToSpoken[prevMatch]
			curSpk := docToSpoken[i]

			spanStart := out[prevMatch].End
			spanEnd := out[i].Begin
			if prevSpk >= 0 && curSpk > prevSpk+1 {
				candStart := spkMerged[prevSpk+1].Begin
				candEnd := spkMerged[curSpk-1].End
				if candStart >= spanStart && candStart <= spanEnd {
					spanStart = candStart
				}
				if candEnd >= spanStart && candEnd <= spanEnd {
					spanEnd = candEnd
				}
			}

			// Carve a minimal boundary window if two matched words touch at identical timestamp
			// so dropped interior words still receive non-zero clip duration.
			if spanEnd <= spanStart {
				gapCount := i - prevMatch - 1
				needed := float64(gapCount) * 0.04
				prevAvail := (out[prevMatch].End - out[prevMatch].Begin) * 0.25
				curAvail := (out[i].End - out[i].Begin) * 0.25
				borrowPrev := math.Min(prevAvail, needed*0.5)
				borrowCur := math.Min(curAvail, needed*0.5)
				out[prevMatch].End -= borrowPrev
				out[i].Begin += borrowCur
				spanStart = out[prevMatch].End
				spanEnd = out[i].Begin
			}
			fillRangeProportional(out, prevMatch+1, i, spanStart, spanEnd)
		}
		prevMatch = i
	}

	// Final monotonic non-overlapping enforcement on matched entries
	var prevEnd float64
	matchedCount := 0
	for i := range out {
		if !out[i].Matched {
			continue
		}
		matchedCount++
		if out[i].Begin < 0 {
			out[i].Begin = 0
		}
		if out[i].Begin < prevEnd {
			out[i].Begin = prevEnd
		}
		if out[i].End < out[i].Begin {
			out[i].End = out[i].Begin
		}
		if out[i].End == out[i].Begin {
			out[i].End = out[i].Begin + 0.01
		}
		prevEnd = out[i].End
	}

	return out, matchedCount, nil
}

func firstMatchedDocIndexSpoken(docToSpoken []int, docIdx int) int {
	return docToSpoken[docIdx]
}

func fillRangeProportional(out []AlignedDocWord, startIdx, endIdx int, spanStart, spanEnd float64) {
	if startIdx >= endIdx {
		return
	}
	if spanEnd < spanStart {
		spanEnd = spanStart
	}
	totalWeight := 0
	for i := startIdx; i < endIdx; i++ {
		w := len([]rune(NormalizeWord(out[i].Text)))
		if w <= 0 {
			w = 1
		}
		totalWeight += w
	}
	if totalWeight <= 0 {
		totalWeight = endIdx - startIdx
	}

	dur := spanEnd - spanStart
	cursor := spanStart
	acc := 0
	for i := startIdx; i < endIdx; i++ {
		w := len([]rune(NormalizeWord(out[i].Text)))
		if w <= 0 {
			w = 1
		}
		var end float64
		if i == endIdx-1 {
			end = spanEnd
		} else {
			acc += w
			end = spanStart + dur*float64(acc)/float64(totalWeight)
		}
		if end < cursor {
			end = cursor
		}
		out[i].Begin = cursor
		out[i].End = end
		out[i].Matched = true
		cursor = end
	}
}

func coalesceCompoundSpokenTokens(spoken []TimedWord, docWords []AlignDocWord) []TimedWord {
	docHasCompound := make(map[string]bool)
	for _, dw := range docWords {
		k := canonicalCompareKey(NormalizeWord(dw.Text))
		if k != "" {
			docHasCompound[k] = true
		}
	}

	out := make([]TimedWord, 0, len(spoken))
	for i := 0; i < len(spoken); i++ {
		if i+1 < len(spoken) {
			joined := canonicalCompareKey(NormalizeWord(spoken[i].Text) + NormalizeWord(spoken[i+1].Text))
			if docHasCompound[joined] {
				// Only merge two-word spoken tokens when neither word individually matches common standalone unless merged forms a compound number/contraction present in doc.
				n1 := NormalizeWord(spoken[i].Text)
				n2 := NormalizeWord(spoken[i+1].Text)
				_, isTens := wordToNumber0To99[n1+n2]
				isContraction := strings.HasPrefix(strings.TrimSpace(spoken[i+1].Text), "'") ||
					strings.HasPrefix(strings.TrimSpace(spoken[i+1].Text), "’") ||
					n1+n2 == "dont" || n1+n2 == "cant" || n1+n2 == "wont" || n1+n2 == "isnt" || n1+n2 == "arent"
				if isTens || isContraction {
					end := spoken[i+1].End
					if end < spoken[i].Begin {
						end = spoken[i].End
					}
					out = append(out, TimedWord{
						Text:  spoken[i].Text + spoken[i+1].Text,
						Begin: spoken[i].Begin,
						End:   end,
					})
					i++
					continue
				}
			}
		}
		out = append(out, spoken[i])
	}
	return out
}

const (
	maxExactDPCells = 2_000_000
	dpGapPenalty    = -1.5
)

type anchorPair struct {
	docIdx int
	spkIdx int
}

func alignRecursive(docNorm, docKeys, spkNorm, spkKeys []string, dL, dR, sL, sR int, out []int) {
	dLen := dR - dL
	sLen := sR - sL
	if dLen <= 0 || sLen <= 0 {
		return
	}

	if dLen*sLen <= maxExactDPCells {
		dpAlignExact(docNorm, spkNorm, dL, dR, sL, sR, out)
		return
	}

	// Large window: extract strictly increasing unique / bigram anchors to divide and conquer.
	anchors := findMonotonicAnchors(docKeys, spkKeys, dL, dR, sL, sR)
	if len(anchors) > 0 {
		curD := dL
		curS := sL
		for _, a := range anchors {
			alignRecursive(docNorm, docKeys, spkNorm, spkKeys, curD, a.docIdx, curS, a.spkIdx, out)
			out[a.docIdx] = a.spkIdx
			curD = a.docIdx + 1
			curS = a.spkIdx + 1
		}
		alignRecursive(docNorm, docKeys, spkNorm, spkKeys, curD, dR, curS, sR, out)
		return
	}

	// No anchors in huge region -> banded Needleman-Wunsch so memory/time stay O(N * band).
	dpAlignBanded(docNorm, spkNorm, dL, dR, sL, sR, out)
}

func findMonotonicAnchors(docKeys, spkKeys []string, dL, dR, sL, sR int) []anchorPair {
	docPos := make(map[string][]int, dR-dL)
	for i := dL; i < dR; i++ {
		if docKeys[i] == "" {
			continue
		}
		docPos[docKeys[i]] = append(docPos[docKeys[i]], i)
	}
	spkPos := make(map[string][]int, sR-sL)
	for j := sL; j < sR; j++ {
		if spkKeys[j] == "" {
			continue
		}
		spkPos[spkKeys[j]] = append(spkPos[spkKeys[j]], j)
	}

	var candidates []anchorPair
	for key, dList := range docPos {
		if len(dList) == 1 {
			if sList, ok := spkPos[key]; ok && len(sList) == 1 {
				candidates = append(candidates, anchorPair{docIdx: dList[0], spkIdx: sList[0]})
			}
		}
	}

	// Supplement with unique 2-gram anchors when unigram anchors are sparse.
	if len(candidates) < 4 && (dR-dL) >= 2 && (sR-sL) >= 2 {
		docBigram := make(map[string][]int, dR-dL)
		for i := dL; i+1 < dR; i++ {
			if docKeys[i] == "" || docKeys[i+1] == "" {
				continue
			}
			bg := docKeys[i] + "\x00" + docKeys[i+1]
			docBigram[bg] = append(docBigram[bg], i)
		}
		spkBigram := make(map[string][]int, sR-sL)
		for j := sL; j+1 < sR; j++ {
			if spkKeys[j] == "" || spkKeys[j+1] == "" {
				continue
			}
			bg := spkKeys[j] + "\x00" + spkKeys[j+1]
			spkBigram[bg] = append(spkBigram[bg], j)
		}
		seenDoc := make(map[int]bool, len(candidates))
		seenSpk := make(map[int]bool, len(candidates))
		for _, c := range candidates {
			seenDoc[c.docIdx] = true
			seenSpk[c.spkIdx] = true
		}
		for bg, dList := range docBigram {
			if len(dList) == 1 {
				if sList, ok := spkBigram[bg]; ok && len(sList) == 1 {
					if !seenDoc[dList[0]] && !seenSpk[sList[0]] {
						candidates = append(candidates, anchorPair{docIdx: dList[0], spkIdx: sList[0]})
						seenDoc[dList[0]] = true
						seenSpk[sList[0]] = true
					}
				}
			}
		}
	}

	if len(candidates) == 0 {
		return nil
	}

	sort.Slice(candidates, func(i, j int) bool {
		if candidates[i].docIdx != candidates[j].docIdx {
			return candidates[i].docIdx < candidates[j].docIdx
		}
		return candidates[i].spkIdx < candidates[j].spkIdx
	})

	// Longest Increasing Subsequence over spkIdx (with strictly increasing docIdx)
	n := len(candidates)
	tailsIdx := make([]int, 0, n)
	parent := make([]int, n)
	for i := range parent {
		parent[i] = -1
	}

	for i, c := range candidates {
		// Binary search in tailsIdx for first element with candidates[tailsIdx[k]].spkIdx >= c.spkIdx
		lo, hi := 0, len(tailsIdx)
		for lo < hi {
			mid := (lo + hi) / 2
			if candidates[tailsIdx[mid]].spkIdx < c.spkIdx {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		if lo > 0 {
			parent[i] = tailsIdx[lo-1]
		}
		if lo == len(tailsIdx) {
			tailsIdx = append(tailsIdx, i)
		} else {
			tailsIdx[lo] = i
		}
	}

	if len(tailsIdx) == 0 {
		return nil
	}
	res := make([]anchorPair, len(tailsIdx))
	k := tailsIdx[len(tailsIdx)-1]
	for pos := len(res) - 1; pos >= 0; pos-- {
		res[pos] = candidates[k]
		k = parent[k]
	}
	return res
}

func dpAlignExact(docNorm, spkNorm []string, dL, dR, sL, sR int, out []int) {
	m := dR - dL
	n := sR - sL
	cols := n + 1

	// Flat slice avoids m separate slice allocations.
	dp := make([]float64, (m+1)*cols)
	dir := make([]uint8, (m+1)*cols) // 1=diag, 2=up(doc gap), 3=left(spk gap)

	for i := 1; i <= m; i++ {
		dp[i*cols] = float64(i) * dpGapPenalty
		dir[i*cols] = 2
	}
	for j := 1; j <= n; j++ {
		dp[j] = float64(j) * dpGapPenalty
		dir[j] = 3
	}

	for i := 1; i <= m; i++ {
		dWord := docNorm[dL+i-1]
		row := i * cols
		prevRow := (i - 1) * cols
		for j := 1; j <= n; j++ {
			simScore, _ := scoreWordPair(dWord, spkNorm[sL+j-1])
			diag := dp[prevRow+j-1] + simScore
			up := dp[prevRow+j] + dpGapPenalty
			left := dp[row+j-1] + dpGapPenalty

			best := diag
			move := uint8(1)
			if up > best {
				best = up
				move = 2
			}
			if left > best {
				best = left
				move = 3
			}
			dp[row+j] = best
			dir[row+j] = move
		}
	}

	i, j := m, n
	for i > 0 || j > 0 {
		switch dir[i*cols+j] {
		case 1:
			if _, ok := scoreWordPair(docNorm[dL+i-1], spkNorm[sL+j-1]); ok {
				out[dL+i-1] = sL + j - 1
			}
			i--
			j--
		case 2:
			i--
		default:
			j--
		}
	}
}

func dpAlignBanded(docNorm, spkNorm []string, dL, dR, sL, sR int, out []int) {
	m := dR - dL
	n := sR - sL
	if m == 0 || n == 0 {
		return
	}

	halfBand := maxExactDPCells / (m + 1)
	if halfBand < 64 {
		halfBand = 64
	}
	diff := m - n
	if diff < 0 {
		diff = -diff
	}
	if diff+128 > halfBand && (m+1)*(2*(diff+128)+1) <= 16_000_000 {
		halfBand = diff + 128
	}
	if halfBand > n {
		halfBand = n
	}

	bandWidth := 2*halfBand + 1
	// Offset b = j - center(i) + halfBand
	dp := make([]float64, (m+1)*bandWidth)
	dir := make([]uint8, (m+1)*bandWidth)
	const negInf = -1e18
	for idx := range dp {
		dp[idx] = negInf
	}

	centerFor := func(i int) int {
		return int(math.Round(float64(i) * float64(n) / float64(m)))
	}

	dp[halfBand] = 0 // i=0, j=0 => center(0)=0 => b=halfBand
	for b := halfBand + 1; b < bandWidth; b++ {
		j := b - halfBand
		if j > n {
			break
		}
		dp[b] = float64(j) * dpGapPenalty
		dir[b] = 3
	}

	for i := 1; i <= m; i++ {
		cPrev := centerFor(i - 1)
		cCurr := centerFor(i)
		row := i * bandWidth
		prevRow := (i - 1) * bandWidth
		dWord := docNorm[dL+i-1]

		jMin := cCurr - halfBand
		if jMin < 0 {
			jMin = 0
		}
		jMax := cCurr + halfBand
		if jMax > n {
			jMax = n
		}

		for j := jMin; j <= jMax; j++ {
			b := j - cCurr + halfBand
			if j == 0 {
				dp[row+b] = float64(i) * dpGapPenalty
				dir[row+b] = 2
				continue
			}

			best := negInf
			var move uint8

			// Diag: (i-1, j-1)
			bDiag := (j - 1) - cPrev + halfBand
			if bDiag >= 0 && bDiag < bandWidth && dp[prevRow+bDiag] > negInf/2 {
				simScore, _ := scoreWordPair(dWord, spkNorm[sL+j-1])
				cand := dp[prevRow+bDiag] + simScore
				if cand > best {
					best = cand
					move = 1
				}
			}

			// Up: (i-1, j)
			bUp := j - cPrev + halfBand
			if bUp >= 0 && bUp < bandWidth && dp[prevRow+bUp] > negInf/2 {
				cand := dp[prevRow+bUp] + dpGapPenalty
				if cand > best {
					best = cand
					move = 2
				}
			}

			// Left: (i, j-1)
			if b-1 >= 0 && dp[row+b-1] > negInf/2 {
				cand := dp[row+b-1] + dpGapPenalty
				if cand > best {
					best = cand
					move = 3
				}
			}

			dp[row+b] = best
			dir[row+b] = move
		}
	}

	i := m
	j := n
	for i > 0 || j > 0 {
		cCurr := centerFor(i)
		b := j - cCurr + halfBand
		if b < 0 || b >= bandWidth {
			if i > 0 {
				i--
			} else {
				j--
			}
			continue
		}
		switch dir[i*bandWidth+b] {
		case 1:
			if i > 0 && j > 0 {
				if _, ok := scoreWordPair(docNorm[dL+i-1], spkNorm[sL+j-1]); ok {
					out[dL+i-1] = sL + j - 1
				}
				i--
				j--
			} else {
				i = 0
				j = 0
			}
		case 2:
			i--
		case 3:
			j--
		default:
			if i > 0 {
				i--
			} else {
				j--
			}
		}
	}
}
