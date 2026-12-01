package pdf

import (
	"fmt"
	"sort"
	"strings"
)

const MaxSectionPages = 20

// OutlineNode represents an entry in a PDF's /Outlines bookmark hierarchy.
type OutlineNode struct {
	Title      string        `json:"title"`
	PageNumber int           `json:"page_number"` // 1-based page number
	Children   []OutlineNode `json:"children,omitempty"`
}

// Section represents a non-overlapping 1-based page span mapped to a Shelfd chapter.
type Section struct {
	Index     int    `json:"index"` // 1-based section index
	Title     string `json:"title"`
	StartPage int    `json:"start_page"`
	EndPage   int    `json:"end_page"`
	Href      string `json:"href"` // "page=<startPage>-<endPage>"
}

// BuildSections flattens nested PDF /Outlines into non-overlapping 1-based leaf spans
// subdivided to at most MaxSectionPages (20) pages per section. When outlines are absent
// or begin after page 1, uncovered pages are partitioned into fixed 20-page windows.
func BuildSections(outlines []OutlineNode, totalPages int) []Section {
	if totalPages <= 0 {
		return nil
	}

	type flatEntry struct {
		title string
		page  int
	}

	var raw []flatEntry
	var walk func(nodes []OutlineNode)
	walk = func(nodes []OutlineNode) {
		for _, n := range nodes {
			if n.PageNumber >= 1 && n.PageNumber <= totalPages {
				t := strings.TrimSpace(SanitizePageText(n.Title))
				if t == "" {
					t = fmt.Sprintf("Page %d", n.PageNumber)
				}
				raw = append(raw, flatEntry{title: t, page: n.PageNumber})
			}
			if len(n.Children) > 0 {
				walk(n.Children)
			}
		}
	}
	walk(outlines)

	// Deduplicate by 1-based start page while preserving first-seen title, then sort ascending.
	sort.SliceStable(raw, func(i, j int) bool {
		return raw[i].page < raw[j].page
	})
	var deduped []flatEntry
	for _, e := range raw {
		if len(deduped) > 0 && deduped[len(deduped)-1].page == e.page {
			continue
		}
		deduped = append(deduped, e)
	}

	var sections []Section
	appendWindowed := func(baseTitle string, startPage, endPage int) {
		if startPage > endPage || startPage < 1 {
			return
		}
		span := endPage - startPage + 1
		if span <= MaxSectionPages {
			idx := len(sections) + 1
			title := baseTitle
			if title == "" {
				if startPage == endPage {
					title = fmt.Sprintf("Page %d", startPage)
				} else {
					title = fmt.Sprintf("Pages %d–%d", startPage, endPage)
				}
			}
			sections = append(sections, Section{
				Index:     idx,
				Title:     title,
				StartPage: startPage,
				EndPage:   endPage,
				Href:      fmt.Sprintf("page=%d-%d", startPage, endPage),
			})
			return
		}
		part := 1
		for p := startPage; p <= endPage; p += MaxSectionPages {
			q := p + MaxSectionPages - 1
			if q > endPage {
				q = endPage
			}
			idx := len(sections) + 1
			var title string
			if baseTitle == "" {
				if p == q {
					title = fmt.Sprintf("Page %d", p)
				} else {
					title = fmt.Sprintf("Pages %d–%d", p, q)
				}
			} else {
				title = fmt.Sprintf("%s (Part %d)", baseTitle, part)
			}
			sections = append(sections, Section{
				Index:     idx,
				Title:     title,
				StartPage: p,
				EndPage:   q,
				Href:      fmt.Sprintf("page=%d-%d", p, q),
			})
			part++
		}
	}

	if len(deduped) == 0 {
		appendWindowed("", 1, totalPages)
		return sections
	}

	// Cover any front-matter pages preceding the first outline entry.
	if deduped[0].page > 1 {
		appendWindowed("", 1, deduped[0].page-1)
	}

	for i, e := range deduped {
		endPage := totalPages
		if i+1 < len(deduped) {
			endPage = deduped[i+1].page - 1
		}
		appendWindowed(e.title, e.page, endPage)
	}

	return sections
}
