package ai

import "fmt"

// ToolDefinition represents a schema for function calling by LLM chat clients.
type ToolDefinition struct {
	Name        string         `json:"name"`
	Description string         `json:"description"`
	Parameters  map[string]any `json:"parameters"`
}

// ToolCall represents a model-requested invocation of a specific tool.
type ToolCall struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Arguments string `json:"arguments"` // JSON-encoded arguments
}

// BookCitation records an exact paragraph or PDF page reference for user verification.
type BookCitation struct {
	BookID         string  `json:"bookId"`
	BookTitle      string  `json:"bookTitle"`
	AuthorName     string  `json:"authorName,omitempty"`
	ChapterID      string  `json:"chapterId"`
	ChapterTitle   string  `json:"chapterTitle"`
	ChapterIndex   int     `json:"chapterIndex"`
	StartParagraph int     `json:"startParagraph"`
	EndParagraph   int     `json:"endParagraph"`
	SourceFormat   string  `json:"sourceFormat,omitempty"`
	BookFileID     *string `json:"bookFileId,omitempty"`
	StartPage      *int    `json:"startPage,omitempty"`
	EndPage        *int    `json:"endPage,omitempty"`
	Excerpt        string  `json:"excerpt"`
	CosineDistance float32 `json:"cosineDistance,omitempty"`
}

// FormatPageCitation formats a 1-based page span as "p. N" or "pp. N–M".
func FormatPageCitation(startPage, endPage *int) string {
	if startPage == nil || *startPage <= 0 {
		return ""
	}
	if endPage == nil || *endPage <= *startPage {
		return fmt.Sprintf("p. %d", *startPage)
	}
	return fmt.Sprintf("pp. %d–%d", *startPage, *endPage)
}

// ToolExecutionResult represents the internal output of executing a tool,
// including text for the model context and structured citations for client rendering.
type ToolExecutionResult struct {
	Content   string         `json:"content"`
	IsError   bool           `json:"isError,omitempty"`
	Citations []BookCitation `json:"citations,omitempty"`
}
