package repository

import (
	"context"
	"time"
)

// StorageEngine defines the storage abstraction for Shelfd.
// Handlers and services must interact solely through this interface
// so external backends (e.g. PostgreSQL + pgvector) can be swapped in without modifying domain logic.
type StorageEngine interface {
	// Books
	CreateBook(ctx context.Context, book *Book) error
	GetBookByID(ctx context.Context, id string) (*Book, error)
	GetBookByFilePath(ctx context.Context, filePath string) (*Book, error)
	GetBookByDirectory(ctx context.Context, dirRelPath string) (*Book, error)
	UpdateBook(ctx context.Context, book *Book) error
	DeleteBook(ctx context.Context, id string) error
	ListBooks(ctx context.Context, filter BookFilter) ([]*Book, error)
	CountBooks(ctx context.Context, filter BookFilter) (int, error)

	// Authors
	UpsertAuthor(ctx context.Context, name string) (*Author, error)
	GetAuthorByID(ctx context.Context, id string) (*Author, error)
	GetAuthorByName(ctx context.Context, name string) (*Author, error)
	ListAuthors(ctx context.Context) ([]*Author, error)

	// Genres
	UpsertGenre(ctx context.Context, name string) (*Genre, error)
	GetGenreByID(ctx context.Context, id string) (*Genre, error)
	GetGenreByName(ctx context.Context, name string) (*Genre, error)
	ListGenres(ctx context.Context) ([]*Genre, error)

	// Topics
	UpsertTopic(ctx context.Context, name string) (*Topic, error)
	GetTopicByID(ctx context.Context, id string) (*Topic, error)
	GetTopicByName(ctx context.Context, name string) (*Topic, error)
	ListTopics(ctx context.Context) ([]*Topic, error)

	// Series
	UpsertSeries(ctx context.Context, name string, description *string) (*Series, error)
	GetSeriesByID(ctx context.Context, id string) (*Series, error)
	GetSeriesByName(ctx context.Context, name string) (*Series, error)
	ListSeries(ctx context.Context) ([]*Series, error)

	// Junction links
	LinkBookAuthor(ctx context.Context, bookID, authorID, role string) error
	LinkBookGenre(ctx context.Context, bookID, genreID string) error
	UnlinkBookGenre(ctx context.Context, bookID, genreID string) error
	ClearBookAuthors(ctx context.Context, bookID string) error
	ClearBookGenres(ctx context.Context, bookID string) error
	LinkBookTopic(ctx context.Context, bookID, topicID string) error
	UnlinkBookTopic(ctx context.Context, bookID, topicID string) error
	ClearBookTopics(ctx context.Context, bookID string) error
	LinkBookSeries(ctx context.Context, bookID, seriesID string, sequenceNumber *float64) error
	ClearBookSeries(ctx context.Context, bookID string) error
	GetBookAuthors(ctx context.Context, bookID string) ([]*Author, error)
	GetBookGenres(ctx context.Context, bookID string) ([]*Genre, error)
	GetBookTopics(ctx context.Context, bookID string) ([]*Topic, error)
	GetBookSeries(ctx context.Context, bookID string) ([]*BookSeriesDetail, error)
	PruneOrphanedGenres(ctx context.Context) (int, error)
	ReconcileAuthors(ctx context.Context) error
	PruneOrphanedAuthors(ctx context.Context) (int, error)

	// Chapters
	CreateChapter(ctx context.Context, chapter *Chapter) error
	GetChaptersByBookID(ctx context.Context, bookID string) ([]*Chapter, error)
	GetChaptersByFormat(ctx context.Context, bookID string, sourceFormat string) ([]*Chapter, error)
	DeleteChaptersByFormat(ctx context.Context, bookID string, sourceFormat string) error
	DeleteChaptersByBookFileID(ctx context.Context, bookFileID string) error
	GetBookSpine(ctx context.Context, bookID string) ([]*SpineItem, error)
	GetChapterByID(ctx context.Context, id string) (*Chapter, error)
	GetChapterByBookAndIndex(ctx context.Context, bookID string, chapterIndex int) (*Chapter, error)
	UpdateChapterSummary(ctx context.Context, chapterID string, summary string) error
	UpdateChapterContent(ctx context.Context, chapterID string, contentPlain string) error
	UpdateChapter(ctx context.Context, chapter *Chapter) error
	GetUnindexedChapters(ctx context.Context, limit int) ([]*Chapter, error)

	// Audio Chapters
	CreateAudioChapters(ctx context.Context, chapters []*AudioChapter) error
	GetAudioChaptersByBookID(ctx context.Context, bookID string) ([]*AudioChapter, error)
	DeleteAudioChaptersByBookID(ctx context.Context, bookID string) error

	// Book Files
	CreateBookFiles(ctx context.Context, files []*BookFile) error
	ReconcileBookFiles(ctx context.Context, bookID string, discovered []*BookFile) ([]*BookFile, error)
	UpdateBookFilePDFMetadata(ctx context.Context, fileID string, pageCount int, textLayerStatus string) error
	ReparentBookFiles(ctx context.Context, fromBookID, toBookID string) error
	GetBookFilesByBookID(ctx context.Context, bookID string) ([]*BookFile, error)
	GetBookFileByID(ctx context.Context, id string) (*BookFile, error)
	GetBookFileByFilePath(ctx context.Context, filePath string) (*BookFile, error)
	DeleteBookFile(ctx context.Context, id string) error
	DeleteBookFilesByBookID(ctx context.Context, bookID string) error

	// Audiobook Progress
	UpsertAudiobookProgress(ctx context.Context, progress *AudiobookProgress) error
	GetAudiobookProgress(ctx context.Context, bookID string, userID string) (*AudiobookProgress, error)
	DeleteAudiobookProgress(ctx context.Context, bookID string, userID string) error

	// Unified Ebook / PDF Reading Progress
	UpsertReadingProgress(ctx context.Context, progress *ReadingProgress) error
	GetReadingProgress(ctx context.Context, userID, bookID string) ([]*ReadingProgress, error)
	GetReadingProgressBatch(ctx context.Context, userID string, bookIDs []string) (map[string][]*ReadingProgress, error)
	TransferReadingProgress(ctx context.Context, fromBookID, toBookID string) error

	// Paragraphs
	CreateParagraphs(ctx context.Context, paragraphs []*Paragraph) error
	GetParagraphsByBookID(ctx context.Context, bookID string) ([]*Paragraph, error)
	GetParagraphsByChapterID(ctx context.Context, chapterID string) ([]*Paragraph, error)
	GetUnindexedParagraphs(ctx context.Context, limit int) ([]*Paragraph, error)
	DeleteParagraphsByBookID(ctx context.Context, bookID string) error
	BackfillParagraphs(ctx context.Context) (int, error)

	// Vectors & Full-Text Search
	InsertChapterVector(ctx context.Context, chapterID string, embedding []float32) error
	SearchVectorChapters(ctx context.Context, queryEmbedding []float32, filter SearchFilter) ([]*SearchHit, error)
	InsertParagraphVector(ctx context.Context, paragraphID string, embedding []float32) error
	InsertParagraphVectors(ctx context.Context, items []ParagraphVector) error
	SearchVectorParagraphs(ctx context.Context, queryEmbedding []float32, filter SearchFilter) ([]*SearchHit, error)
	SearchFTSParagraphs(ctx context.Context, query string, filter SearchFilter) ([]*SearchHit, error)

	// Users & Tokens
	CreateUser(ctx context.Context, user *User) error
	GetUserByUsername(ctx context.Context, username string) (*User, error)
	GetUserByID(ctx context.Context, id string) (*User, error)
	UpdateUserPassword(ctx context.Context, userID string, passwordHash string) error
	CreateAPIToken(ctx context.Context, token *APIToken) error
	GetAPITokenByHash(ctx context.Context, tokenHash string) (*APIToken, error)
	ListAPITokensByUserID(ctx context.Context, userID string) ([]*APIToken, error)
	DeleteAPIToken(ctx context.Context, userID, tokenID string) error

	// Upload Jobs
	CreateUploadJob(ctx context.Context, job *UploadJob) error
	GetUploadJob(ctx context.Context, id string) (*UploadJob, error)
	UpdateUploadJobStatus(ctx context.Context, id string, status string, bookID *string, errMessage *string) error
	UpdateUploadJobCommit(ctx context.Context, id string, status string, metadata *string) error
	UpdateUploadJobCover(ctx context.Context, id string, hasCover bool) error
	DeleteUploadJob(ctx context.Context, id string) error
	DeleteExpiredStagedUploadJobs(ctx context.Context, olderThan time.Time) ([]*UploadJob, error)
	GetPendingUploadJobs(ctx context.Context, limit int) ([]*UploadJob, error)
	ListUploadJobs(ctx context.Context, limit int, status ...string) ([]*UploadJob, error)

	// Queue & Background Jobs Status
	GetQueueStatus(ctx context.Context) (*QueueStatus, error)

	// Bookmarks
	CreateBookmark(ctx context.Context, bookmark *Bookmark) error
	ListBookmarksByBookID(ctx context.Context, bookID string) ([]*Bookmark, error)
	DeleteBookmark(ctx context.Context, id string) error

	// Highlights
	CreateHighlight(ctx context.Context, highlight *Highlight) error
	ListHighlightsByBookID(ctx context.Context, bookID string) ([]*Highlight, error)
	DeleteHighlight(ctx context.Context, id string) error
	TransferBookmarksAndHighlights(ctx context.Context, fromBookID, toBookID string) error
	TransferAudiobookProgress(ctx context.Context, fromBookID, toBookID string) error

	// OAuth 2.0
	CreateOAuthClient(ctx context.Context, client *OAuthClient) error
	GetOAuthClientByID(ctx context.Context, id string) (*OAuthClient, error)
	CreateOAuthCode(ctx context.Context, code *OAuthCode) error
	GetOAuthCode(ctx context.Context, code string) (*OAuthCode, error)
	DeleteOAuthCode(ctx context.Context, code string) error

	// Plugins & Book Sources
	GetPluginState(ctx context.Context, name string) (*PluginState, error)
	ListPluginStates(ctx context.Context) ([]*PluginState, error)
	UpsertPluginState(ctx context.Context, state *PluginState) error
	DeletePluginState(ctx context.Context, name string) error
	GetPluginUserConfig(ctx context.Context, userID, pluginName string) (*PluginUserConfig, error)
	UpsertPluginUserConfig(ctx context.Context, cfg *PluginUserConfig) error
	DeletePluginUserConfig(ctx context.Context, userID, pluginName string) error
	UpsertBookSource(ctx context.Context, src *BookSource) error
	GetBookSourcesByExternalIDs(ctx context.Context, pluginName string, externalIDs []string) ([]*BookSource, error)
	LinkBookSourceByUploadJob(ctx context.Context, uploadJobID, bookID string) error
	DeleteUncommittedBookSourceByUploadJob(ctx context.Context, uploadJobID string) error

	// Recap Cache
	GetRecapCache(ctx context.Context, bookID string, chapterIndex int, paragraphOffset int) (*RecapCacheEntry, error)
	UpsertRecapCache(ctx context.Context, entry *RecapCacheEntry) error
	DeleteRecapCacheByBook(ctx context.Context, bookID string) error

	// Lifecycle
	Close() error
}

