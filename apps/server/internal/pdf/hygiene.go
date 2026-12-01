package pdf

import (
	"path/filepath"
	"strings"
	"unicode"
	"unicode/utf8"
)

const (
	TextLayerFull    = "full"
	TextLayerPartial = "partial"
	TextLayerNone    = "none"

	maxReplacementRuneRatio = 0.30
)

// SanitizePageText strips NUL bytes and invalid UTF-8 sequences, normalizes
// CRLF/CR line endings to LF, and trims trailing horizontal whitespace per line
// while preserving "\n\n" paragraph breaks and single "\n" code-block lines.
func SanitizePageText(raw string) string {
	if raw == "" {
		return ""
	}
	if !utf8.ValidString(raw) {
		raw = strings.ToValidUTF8(raw, "")
	}
	if strings.ContainsRune(raw, '\x00') {
		raw = strings.ReplaceAll(raw, "\x00", "")
	}
	raw = strings.ReplaceAll(raw, "\r\n", "\n")
	raw = strings.ReplaceAll(raw, "\r", "\n")

	lines := strings.Split(raw, "\n")
	for i, line := range lines {
		lines[i] = strings.TrimRight(line, " \t\f\v")
	}
	return strings.TrimSpace(strings.Join(lines, "\n"))
}

// IsPageReadable returns true when cleaned text contains at least one non-whitespace
// rune and at most 30% U+FFFD replacement runes (which indicate broken CMap/CIDFont tables).
func IsPageReadable(cleaned string) bool {
	totalNonSpace := 0
	replacementCount := 0
	for _, r := range cleaned {
		if unicode.IsSpace(r) {
			continue
		}
		totalNonSpace++
		if r == unicode.ReplacementChar {
			replacementCount++
		}
	}
	if totalNonSpace == 0 {
		return false
	}
	return float64(replacementCount)/float64(totalNonSpace) <= maxReplacementRuneRatio
}

// ClassifyTextLayerStatus deterministically maps (validPages, totalPages) to
// "none", "partial", or "full".
func ClassifyTextLayerStatus(validPages, totalPages int) string {
	if validPages <= 0 || totalPages <= 0 {
		return TextLayerNone
	}
	if validPages >= totalPages {
		return TextLayerFull
	}
	return TextLayerPartial
}

// SanitizeMetadataTitle filters placeholder/default authoring-tool titles
// ("Microsoft Word - *", "Untitled", raw ".pdf" filenames) in favor of the
// cleaned fallback filename.
func SanitizeMetadataTitle(rawTitle, fallbackFilename string) string {
	clean := strings.TrimSpace(SanitizePageText(rawTitle))
	lower := strings.ToLower(clean)

	isPlaceholder := clean == "" ||
		lower == "untitled" ||
		lower == "document" ||
		strings.HasPrefix(lower, "microsoft word -") ||
		strings.HasPrefix(lower, "microsoft powerpoint -") ||
		strings.HasPrefix(lower, "microsoft excel -") ||
		strings.HasSuffix(lower, ".pdf") ||
		strings.HasSuffix(lower, ".docx") ||
		strings.HasSuffix(lower, ".doc") ||
		strings.HasSuffix(lower, ".indd")

	if !isPlaceholder {
		return clean
	}

	base := filepath.Base(strings.TrimSpace(fallbackFilename))
	ext := filepath.Ext(base)
	name := strings.TrimSpace(strings.TrimSuffix(base, ext))
	name = strings.ReplaceAll(name, "_", " ")
	name = strings.Join(strings.Fields(name), " ")
	if name == "" {
		return "Untitled PDF"
	}
	return name
}
