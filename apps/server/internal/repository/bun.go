package repository

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"path/filepath"
	"strings"
	"time"

	sqlite_vec "github.com/asg017/sqlite-vec-go-bindings/cgo"
	"github.com/pgvector/pgvector-go"
	"github.com/uptrace/bun"
	"github.com/uptrace/bun/dialect"
	"github.com/shelfd/shelfd/internal/epub"
	"github.com/shelfd/shelfd/internal/ulid"
)

// BunStorageEngine implements StorageEngine using Bun ORM, supporting both SQLite and PostgreSQL.
type BunStorageEngine struct {
	db *bun.DB
}

var _ StorageEngine = (*BunStorageEngine)(nil)

// NewBunStorageEngine creates a new BunStorageEngine instance.
func NewBunStorageEngine(db *bun.DB) *BunStorageEngine {
	return &BunStorageEngine{db: db}
}

// DB returns the underlying Bun DB handle.
func (r *BunStorageEngine) DB() *bun.DB {
	return r.db
}

// Close closes the database connection.
func (r *BunStorageEngine) Close() error {
	return r.db.Close()
}

func (r *BunStorageEngine) isPG() bool {
	return r.db.Dialect().Name() == dialect.PG
}

// --- Books ---

func (r *BunStorageEngine) CreateBook(ctx context.Context, book *Book) error {
	if book.ID == "" {
		book.ID = ulid.New()
	}
	if book.CreatedAt.IsZero() {
		book.CreatedAt = time.Now().UTC()
	}
	_, err := r.db.NewInsert().Model(book).Exec(ctx)
	if err != nil {
		return fmt.Errorf("creating book: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) GetBookByID(ctx context.Context, id string) (*Book, error) {
	book := new(Book)
	err := r.db.NewSelect().Model(book).Where("id = ?", id).Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting book by ID: %w", err)
	}
	return book, nil
}

func (r *BunStorageEngine) GetBookByFilePath(ctx context.Context, filePath string) (*Book, error) {
	book := new(Book)
	err := r.db.NewSelect().Model(book).Where("file_path = ?", filePath).Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting book by file path: %w", err)
	}
	return book, nil
}

func (r *BunStorageEngine) GetBookByDirectory(ctx context.Context, dirRelPath string) (*Book, error) {
	if dirRelPath == "" || dirRelPath == "." {
		return nil, ErrNotFound
	}
	dirSlash := filepath.ToSlash(dirRelPath)
	pattern := dirSlash + "/%"
	book := new(Book)
	err := r.db.NewSelect().Model(book).
		Where("file_path LIKE ?", pattern).
		OrderExpr("CASE WHEN LOWER(file_path) LIKE '%.epub' THEN 0 WHEN book_type = 'audiobook' THEN 1 WHEN LOWER(file_path) LIKE '%.pdf' THEN 2 ELSE 3 END, created_at ASC").
		Limit(1).
		Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting book by directory: %w", err)
	}
	return book, nil
}

func (r *BunStorageEngine) UpdateBook(ctx context.Context, book *Book) error {
	res, err := r.db.NewUpdate().Model(book).WherePK().Exec(ctx)
	if err != nil {
		return fmt.Errorf("updating book: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking rows affected: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *BunStorageEngine) DeleteBook(ctx context.Context, id string) error {
	res, err := r.db.NewDelete().Model((*Book)(nil)).Where("id = ?", id).Exec(ctx)
	if err != nil {
		return fmt.Errorf("deleting book: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking rows affected: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *BunStorageEngine) applyBookFilter(q *bun.SelectQuery, filter BookFilter) *bun.SelectQuery {
	if filter.AuthorID != nil {
		q = q.Where("id IN (SELECT book_id FROM book_authors WHERE author_id = ?)", *filter.AuthorID)
	}
	if filter.AuthorName != nil && strings.TrimSpace(*filter.AuthorName) != "" {
		term := "%" + strings.ToLower(strings.TrimSpace(*filter.AuthorName)) + "%"
		q = q.Where("id IN (SELECT ba.book_id FROM book_authors ba JOIN authors a ON a.id = ba.author_id WHERE LOWER(a.name) LIKE ?)", term)
	}
	if filter.GenreID != nil {
		q = q.Where("id IN (SELECT book_id FROM book_genres WHERE genre_id = ?)", *filter.GenreID)
	}
	if filter.GenreName != nil && strings.TrimSpace(*filter.GenreName) != "" {
		term := "%" + strings.ToLower(strings.TrimSpace(*filter.GenreName)) + "%"
		q = q.Where("id IN (SELECT bg.book_id FROM book_genres bg JOIN genres g ON g.id = bg.genre_id WHERE LOWER(g.name) LIKE ?)", term)
	}
	if filter.TopicID != nil {
		q = q.Where("id IN (SELECT book_id FROM book_topics WHERE topic_id = ?)", *filter.TopicID)
	}
	if filter.TopicName != nil && strings.TrimSpace(*filter.TopicName) != "" {
		term := "%" + strings.ToLower(strings.TrimSpace(*filter.TopicName)) + "%"
		q = q.Where("id IN (SELECT bt.book_id FROM book_topics bt JOIN topics t ON t.id = bt.topic_id WHERE LOWER(t.name) LIKE ?)", term)
	}
	if filter.SeriesID != nil {
		q = q.Where("id IN (SELECT book_id FROM book_series WHERE series_id = ?)", *filter.SeriesID)
	}
	if filter.Title != nil && strings.TrimSpace(*filter.Title) != "" {
		term := "%" + strings.ToLower(strings.TrimSpace(*filter.Title)) + "%"
		q = q.Where("LOWER(title) LIKE ?", term)
	}
	if filter.ISBN != nil && strings.TrimSpace(*filter.ISBN) != "" {
		clean := CleanISBNTerm(*filter.ISBN)
		term := "%" + clean + "%"
		q = q.Where("(LOWER(identifier) LIKE ? OR REPLACE(REPLACE(LOWER(identifier), '-', ''), ' ', '') LIKE ?)", term, term)
	}
	if filter.Search != nil && strings.TrimSpace(*filter.Search) != "" {
		term := "%" + strings.ToLower(strings.TrimSpace(*filter.Search)) + "%"
		clean := CleanISBNTerm(*filter.Search)
		if clean != "" && clean != strings.ToLower(strings.TrimSpace(*filter.Search)) {
			cleanTerm := "%" + clean + "%"
			q = q.Where("(LOWER(title) LIKE ? OR LOWER(description) LIKE ? OR LOWER(identifier) LIKE ? OR REPLACE(REPLACE(LOWER(identifier), '-', ''), ' ', '') LIKE ?)", term, term, term, cleanTerm)
		} else {
			q = q.Where("(LOWER(title) LIKE ? OR LOWER(description) LIKE ? OR LOWER(identifier) LIKE ?)", term, term, term)
		}
	}
	return q
}

func (r *BunStorageEngine) ListBooks(ctx context.Context, filter BookFilter) ([]*Book, error) {
	var books []*Book
	q := r.db.NewSelect().Model(&books)
	q = r.applyBookFilter(q, filter)

	if filter.SeriesID != nil {
		q = q.Join("JOIN book_series AS bs ON bs.book_id = book.id AND bs.series_id = ?", *filter.SeriesID)
		q = q.OrderExpr("CASE WHEN bs.sequence_number IS NULL THEN 1 ELSE 0 END ASC, bs.sequence_number ASC, LOWER(book.title) ASC")
	} else if filter.SortBy == "created_at" && strings.ToLower(filter.SortOrder) == "desc" {
		q = q.Order("created_at DESC")
	} else {
		q = q.OrderExpr("LOWER(book.title) ASC, book.created_at DESC")
	}

	limit := filter.Limit
	if limit <= 0 {
		limit = 50
	}
	q = q.Limit(limit)

	if filter.Offset > 0 {
		q = q.Offset(filter.Offset)
	}

	if err := q.Scan(ctx); err != nil {
		return nil, fmt.Errorf("listing books: %w", err)
	}
	if books == nil {
		books = []*Book{}
	}
	return books, nil
}

func (r *BunStorageEngine) CountBooks(ctx context.Context, filter BookFilter) (int, error) {
	q := r.db.NewSelect().Model((*Book)(nil))
	q = r.applyBookFilter(q, filter)
	count, err := q.Count(ctx)
	if err != nil {
		return 0, fmt.Errorf("counting books: %w", err)
	}
	return count, nil
}

// --- Authors ---

func (r *BunStorageEngine) UpsertAuthor(ctx context.Context, name string) (*Author, error) {
	cleanName := NormalizeAuthorName(name)
	if cleanName == "" {
		return nil, fmt.Errorf("author name cannot be empty")
	}

	author := new(Author)
	err := r.db.NewSelect().Model(author).Where("LOWER(name) = LOWER(?)", cleanName).Limit(1).Scan(ctx)
	if err == nil {
		return author, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return nil, fmt.Errorf("looking up author: %w", err)
	}

	// Lookup key match
	lookupKey := AuthorLookupKey(cleanName)
	authors, listErr := r.ListAuthors(ctx)
	if listErr == nil {
		for _, existing := range authors {
			if AuthorLookupKey(existing.Name) == lookupKey {
				return existing, nil
			}
		}
	}

	author = &Author{
		ID:        ulid.New(),
		Name:      cleanName,
		CreatedAt: time.Now().UTC(),
	}

	_, err = r.db.NewInsert().Model(author).Exec(ctx)
	if err != nil {
		err2 := r.db.NewSelect().Model(author).Where("LOWER(name) = LOWER(?)", cleanName).Limit(1).Scan(ctx)
		if err2 == nil {
			return author, nil
		}
		return nil, fmt.Errorf("inserting author: %w", err)
	}
	return author, nil
}

func (r *BunStorageEngine) GetAuthorByID(ctx context.Context, id string) (*Author, error) {
	author := new(Author)
	err := r.db.NewSelect().Model(author).Where("id = ?", id).Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting author by ID: %w", err)
	}
	return author, nil
}

func (r *BunStorageEngine) GetAuthorByName(ctx context.Context, name string) (*Author, error) {
	cleanName := strings.TrimSpace(name)
	if cleanName == "" {
		return nil, ErrNotFound
	}
	author := new(Author)
	err := r.db.NewSelect().Model(author).Where("LOWER(name) = LOWER(?)", cleanName).Limit(1).Scan(ctx)
	if errors.Is(err, sql.ErrNoRows) {
		err = r.db.NewSelect().Model(author).Where("LOWER(name) LIKE LOWER(?)", "%"+cleanName+"%").OrderExpr("LENGTH(name) ASC").Limit(1).Scan(ctx)
	}
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting author by name: %w", err)
	}
	return author, nil
}

func (r *BunStorageEngine) ListAuthors(ctx context.Context) ([]*Author, error) {
	var authors []*Author
	err := r.db.NewSelect().
		TableExpr("authors AS a").
		ColumnExpr("a.id, a.name, a.photo_url, a.created_at").
		ColumnExpr("COUNT(ba.book_id) AS book_count").
		Join("LEFT JOIN book_authors AS ba ON ba.author_id = a.id").
		GroupExpr("a.id, a.name, a.photo_url, a.created_at").
		OrderExpr("LOWER(a.name) ASC").
		Scan(ctx, &authors)
	if err != nil {
		return nil, fmt.Errorf("listing authors: %w", err)
	}
	if authors == nil {
		authors = []*Author{}
	}
	return authors, nil
}

// --- Genres ---

func (r *BunStorageEngine) UpsertGenre(ctx context.Context, name string) (*Genre, error) {
	cleanName := strings.TrimSpace(name)
	if cleanName == "" {
		return nil, fmt.Errorf("genre name cannot be empty")
	}

	genre := new(Genre)
	err := r.db.NewSelect().Model(genre).Where("LOWER(name) = LOWER(?)", cleanName).Limit(1).Scan(ctx)
	if err == nil {
		return genre, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return nil, fmt.Errorf("looking up genre: %w", err)
	}

	genre = &Genre{
		ID:        ulid.New(),
		Name:      cleanName,
		CreatedAt: time.Now().UTC(),
	}

	_, err = r.db.NewInsert().Model(genre).Exec(ctx)
	if err != nil {
		err2 := r.db.NewSelect().Model(genre).Where("LOWER(name) = LOWER(?)", cleanName).Limit(1).Scan(ctx)
		if err2 == nil {
			return genre, nil
		}
		return nil, fmt.Errorf("inserting genre: %w", err)
	}
	return genre, nil
}

func (r *BunStorageEngine) GetGenreByID(ctx context.Context, id string) (*Genre, error) {
	genre := new(Genre)
	err := r.db.NewSelect().Model(genre).Where("id = ?", id).Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting genre by ID: %w", err)
	}
	return genre, nil
}

func (r *BunStorageEngine) GetGenreByName(ctx context.Context, name string) (*Genre, error) {
	cleanName := strings.TrimSpace(name)
	if cleanName == "" {
		return nil, ErrNotFound
	}
	genre := new(Genre)
	err := r.db.NewSelect().Model(genre).Where("LOWER(name) = LOWER(?)", cleanName).Limit(1).Scan(ctx)
	if errors.Is(err, sql.ErrNoRows) {
		err = r.db.NewSelect().Model(genre).Where("LOWER(name) LIKE LOWER(?)", "%"+cleanName+"%").OrderExpr("LENGTH(name) ASC").Limit(1).Scan(ctx)
	}
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting genre by name: %w", err)
	}
	return genre, nil
}

func (r *BunStorageEngine) ListGenres(ctx context.Context) ([]*Genre, error) {
	var genres []*Genre
	err := r.db.NewSelect().
		TableExpr("genres AS g").
		ColumnExpr("g.id, g.name, g.created_at").
		ColumnExpr("COUNT(bg.book_id) AS book_count").
		Join("LEFT JOIN book_genres AS bg ON bg.genre_id = g.id").
		GroupExpr("g.id, g.name, g.created_at").
		OrderExpr("g.name ASC").
		Scan(ctx, &genres)
	if err != nil {
		return nil, fmt.Errorf("listing genres: %w", err)
	}
	if genres == nil {
		genres = []*Genre{}
	}
	return genres, nil
}

// --- Topics ---

func (r *BunStorageEngine) UpsertTopic(ctx context.Context, name string) (*Topic, error) {
	cleanName := strings.TrimSpace(name)
	if cleanName == "" {
		return nil, fmt.Errorf("topic name cannot be empty")
	}

	topic := new(Topic)
	err := r.db.NewSelect().Model(topic).Where("LOWER(name) = LOWER(?)", cleanName).Limit(1).Scan(ctx)
	if err == nil {
		return topic, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return nil, fmt.Errorf("looking up topic: %w", err)
	}

	topic = &Topic{
		ID:        ulid.New(),
		Name:      cleanName,
		CreatedAt: time.Now().UTC(),
	}

	_, err = r.db.NewInsert().Model(topic).Exec(ctx)
	if err != nil {
		err2 := r.db.NewSelect().Model(topic).Where("LOWER(name) = LOWER(?)", cleanName).Limit(1).Scan(ctx)
		if err2 == nil {
			return topic, nil
		}
		return nil, fmt.Errorf("inserting topic: %w", err)
	}
	return topic, nil
}

func (r *BunStorageEngine) GetTopicByID(ctx context.Context, id string) (*Topic, error) {
	topic := new(Topic)
	err := r.db.NewSelect().Model(topic).Where("id = ?", id).Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting topic by ID: %w", err)
	}
	return topic, nil
}

func (r *BunStorageEngine) GetTopicByName(ctx context.Context, name string) (*Topic, error) {
	cleanName := strings.TrimSpace(name)
	if cleanName == "" {
		return nil, ErrNotFound
	}
	topic := new(Topic)
	err := r.db.NewSelect().Model(topic).Where("LOWER(name) = LOWER(?)", cleanName).Limit(1).Scan(ctx)
	if errors.Is(err, sql.ErrNoRows) {
		err = r.db.NewSelect().Model(topic).Where("LOWER(name) LIKE LOWER(?)", "%"+cleanName+"%").OrderExpr("LENGTH(name) ASC").Limit(1).Scan(ctx)
	}
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting topic by name: %w", err)
	}
	return topic, nil
}

func (r *BunStorageEngine) ListTopics(ctx context.Context) ([]*Topic, error) {
	var topics []*Topic
	err := r.db.NewSelect().
		TableExpr("topics AS t").
		ColumnExpr("t.id, t.name, t.created_at").
		ColumnExpr("COUNT(bt.book_id) AS book_count").
		Join("LEFT JOIN book_topics AS bt ON bt.topic_id = t.id").
		GroupExpr("t.id, t.name, t.created_at").
		OrderExpr("t.name ASC").
		Scan(ctx, &topics)
	if err != nil {
		return nil, fmt.Errorf("listing topics: %w", err)
	}
	if topics == nil {
		topics = []*Topic{}
	}
	return topics, nil
}

// --- Series ---

func (r *BunStorageEngine) UpsertSeries(ctx context.Context, name string, description *string) (*Series, error) {
	cleanName := strings.TrimSpace(name)
	if cleanName == "" {
		return nil, fmt.Errorf("series name cannot be empty")
	}

	series := new(Series)
	err := r.db.NewSelect().Model(series).Where("LOWER(name) = LOWER(?)", cleanName).Limit(1).Scan(ctx)
	if err == nil {
		if description != nil && *description != "" {
			series.Description = description
			_, _ = r.db.NewUpdate().Model(series).Column("description").WherePK().Exec(ctx)
		}
		return series, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return nil, fmt.Errorf("looking up series: %w", err)
	}

	series = &Series{
		ID:          ulid.New(),
		Name:        cleanName,
		Description: description,
		CreatedAt:   time.Now().UTC(),
	}

	_, err = r.db.NewInsert().Model(series).Exec(ctx)
	if err != nil {
		err2 := r.db.NewSelect().Model(series).Where("LOWER(name) = LOWER(?)", cleanName).Limit(1).Scan(ctx)
		if err2 == nil {
			return series, nil
		}
		return nil, fmt.Errorf("inserting series: %w", err)
	}
	return series, nil
}

func (r *BunStorageEngine) GetSeriesByID(ctx context.Context, id string) (*Series, error) {
	series := new(Series)
	err := r.db.NewSelect().Model(series).Where("id = ?", id).Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting series by ID: %w", err)
	}
	return series, nil
}

func (r *BunStorageEngine) GetSeriesByName(ctx context.Context, name string) (*Series, error) {
	cleanName := strings.TrimSpace(name)
	if cleanName == "" {
		return nil, ErrNotFound
	}
	series := new(Series)
	err := r.db.NewSelect().Model(series).Where("LOWER(name) = LOWER(?)", cleanName).Limit(1).Scan(ctx)
	if errors.Is(err, sql.ErrNoRows) {
		err = r.db.NewSelect().Model(series).Where("LOWER(name) LIKE LOWER(?)", "%"+cleanName+"%").OrderExpr("LENGTH(name) ASC").Limit(1).Scan(ctx)
	}
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting series by name: %w", err)
	}
	return series, nil
}

func (r *BunStorageEngine) ListSeries(ctx context.Context) ([]*Series, error) {
	var seriesList []*Series
	err := r.db.NewSelect().
		TableExpr("series AS s").
		ColumnExpr("s.id, s.name, s.description, s.created_at").
		ColumnExpr("COUNT(bs.book_id) AS book_count").
		ColumnExpr("MIN(bs.book_id) AS cover_book_id").
		Join("LEFT JOIN book_series AS bs ON bs.series_id = s.id").
		GroupExpr("s.id, s.name, s.description, s.created_at").
		OrderExpr("LOWER(s.name) ASC").
		Scan(ctx, &seriesList)
	if err != nil {
		return nil, fmt.Errorf("listing series: %w", err)
	}
	if seriesList == nil {
		seriesList = []*Series{}
	}
	return seriesList, nil
}

// --- Junction Links ---

func (r *BunStorageEngine) LinkBookAuthor(ctx context.Context, bookID, authorID, role string) error {
	if role == "" {
		role = "author"
	}
	ba := &BookAuthor{BookID: bookID, AuthorID: authorID, Role: role}
	_, err := r.db.NewInsert().Model(ba).
		On("CONFLICT (book_id, author_id) DO UPDATE").
		Set("role = EXCLUDED.role").
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("linking book author: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) LinkBookGenre(ctx context.Context, bookID, genreID string) error {
	bg := &BookGenre{BookID: bookID, GenreID: genreID}
	_, err := r.db.NewInsert().Model(bg).
		On("CONFLICT (book_id, genre_id) DO NOTHING").
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("linking book genre: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) LinkBookSeries(ctx context.Context, bookID, seriesID string, sequenceNumber *float64) error {
	bs := &BookSeries{BookID: bookID, SeriesID: seriesID, SequenceNumber: sequenceNumber}
	_, err := r.db.NewInsert().Model(bs).
		On("CONFLICT (book_id, series_id) DO UPDATE").
		Set("sequence_number = EXCLUDED.sequence_number").
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("linking book series: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) GetBookAuthors(ctx context.Context, bookID string) ([]*Author, error) {
	var authors []*Author
	err := r.db.NewSelect().
		TableExpr("authors AS a").
		ColumnExpr("a.id, a.name, a.created_at").
		Join("JOIN book_authors AS ba ON a.id = ba.author_id").
		Where("ba.book_id = ?", bookID).
		Order("a.name ASC").
		Scan(ctx, &authors)
	if err != nil {
		return nil, fmt.Errorf("getting book authors: %w", err)
	}
	if authors == nil {
		authors = []*Author{}
	}
	return authors, nil
}

func (r *BunStorageEngine) GetBookGenres(ctx context.Context, bookID string) ([]*Genre, error) {
	var genres []*Genre
	err := r.db.NewSelect().
		TableExpr("genres AS g").
		ColumnExpr("g.id, g.name, g.created_at").
		Join("JOIN book_genres AS bg ON g.id = bg.genre_id").
		Where("bg.book_id = ?", bookID).
		Order("g.name ASC").
		Scan(ctx, &genres)
	if err != nil {
		return nil, fmt.Errorf("getting book genres: %w", err)
	}
	if genres == nil {
		genres = []*Genre{}
	}
	return genres, nil
}

func (r *BunStorageEngine) UnlinkBookGenre(ctx context.Context, bookID, genreID string) error {
	_, err := r.db.NewDelete().Model((*BookGenre)(nil)).
		Where("book_id = ? AND genre_id = ?", bookID, genreID).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("unlinking book genre: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) LinkBookTopic(ctx context.Context, bookID, topicID string) error {
	bt := &BookTopic{BookID: bookID, TopicID: topicID}
	_, err := r.db.NewInsert().Model(bt).
		On("CONFLICT (book_id, topic_id) DO NOTHING").
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("linking book topic: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) ClearBookAuthors(ctx context.Context, bookID string) error {
	_, err := r.db.NewDelete().Model((*BookAuthor)(nil)).
		Where("book_id = ?", bookID).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("clearing book authors: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) ClearBookGenres(ctx context.Context, bookID string) error {
	_, err := r.db.NewDelete().Model((*BookGenre)(nil)).
		Where("book_id = ?", bookID).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("clearing book genres: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) ClearBookTopics(ctx context.Context, bookID string) error {
	_, err := r.db.NewDelete().Model((*BookTopic)(nil)).
		Where("book_id = ?", bookID).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("clearing book topics: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) ClearBookSeries(ctx context.Context, bookID string) error {
	_, err := r.db.NewDelete().Model((*BookSeries)(nil)).
		Where("book_id = ?", bookID).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("clearing book series: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) UnlinkBookTopic(ctx context.Context, bookID, topicID string) error {
	_, err := r.db.NewDelete().Model((*BookTopic)(nil)).
		Where("book_id = ? AND topic_id = ?", bookID, topicID).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("unlinking book topic: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) GetBookTopics(ctx context.Context, bookID string) ([]*Topic, error) {
	var topics []*Topic
	err := r.db.NewSelect().
		TableExpr("topics AS t").
		ColumnExpr("t.id, t.name, t.created_at").
		Join("JOIN book_topics AS bt ON t.id = bt.topic_id").
		Where("bt.book_id = ?", bookID).
		Order("t.name ASC").
		Scan(ctx, &topics)
	if err != nil {
		return nil, fmt.Errorf("getting book topics: %w", err)
	}
	if topics == nil {
		topics = []*Topic{}
	}
	return topics, nil
}

func (r *BunStorageEngine) PruneOrphanedGenres(ctx context.Context) (int, error) {
	res, err := r.db.NewDelete().Model((*Genre)(nil)).
		Where("id NOT IN (SELECT DISTINCT genre_id FROM book_genres)").
		Exec(ctx)
	if err != nil {
		return 0, fmt.Errorf("pruning orphaned genres: %w", err)
	}
	n, _ := res.RowsAffected()
	return int(n), nil
}

func (r *BunStorageEngine) ReconcileAuthors(ctx context.Context) error {
	authors, err := r.ListAuthors(ctx)
	if err != nil {
		return fmt.Errorf("listing authors for reconciliation: %w", err)
	}

	groups := make(map[string][]*Author)
	for _, a := range authors {
		key := AuthorLookupKey(a.Name)
		if key != "" {
			groups[key] = append(groups[key], a)
		}
	}

	for _, group := range groups {
		if len(group) == 0 {
			continue
		}

		var primary *Author = group[0]
		for _, a := range group[1:] {
			if a.BookCount > primary.BookCount {
				primary = a
			} else if a.BookCount == primary.BookCount && (primary.PhotoURL == nil || *primary.PhotoURL == "") && (a.PhotoURL != nil && *a.PhotoURL != "") {
				primary = a
			}
		}

		canonicalName := NormalizeAuthorName(primary.Name)
		if primary.Name != canonicalName {
			_, _ = r.db.NewUpdate().Model((*Author)(nil)).Set("name = ?", canonicalName).Where("id = ?", primary.ID).Exec(ctx)
			primary.Name = canonicalName
		}

		for _, secondary := range group {
			if secondary.ID == primary.ID {
				continue
			}

			var links []BookAuthor
			if err := r.db.NewSelect().Model(&links).Where("author_id = ?", secondary.ID).Scan(ctx); err == nil {
				for _, l := range links {
					exists, _ := r.db.NewSelect().Model((*BookAuthor)(nil)).Where("book_id = ? AND author_id = ? AND role = ?", l.BookID, primary.ID, l.Role).Exists(ctx)
					if exists {
						_, _ = r.db.NewDelete().Model((*BookAuthor)(nil)).Where("book_id = ? AND author_id = ? AND role = ?", l.BookID, secondary.ID, l.Role).Exec(ctx)
					} else {
						_, _ = r.db.NewUpdate().Model((*BookAuthor)(nil)).Set("author_id = ?", primary.ID).Where("book_id = ? AND author_id = ? AND role = ?", l.BookID, secondary.ID, l.Role).Exec(ctx)
					}
				}
			}

			_, _ = r.db.NewDelete().Model((*Author)(nil)).Where("id = ?", secondary.ID).Exec(ctx)
		}
	}

	_, _ = r.PruneOrphanedAuthors(ctx)
	return nil
}

func (r *BunStorageEngine) PruneOrphanedAuthors(ctx context.Context) (int, error) {
	res, err := r.db.NewDelete().
		TableExpr("authors").
		Where("id NOT IN (SELECT DISTINCT author_id FROM book_authors) AND (photo_url IS NULL OR photo_url = '')").
		Exec(ctx)
	if err != nil {
		return 0, fmt.Errorf("pruning orphaned authors: %w", err)
	}
	n, _ := res.RowsAffected()
	return int(n), nil
}

func (r *BunStorageEngine) GetBookSeries(ctx context.Context, bookID string) ([]*BookSeriesDetail, error) {
	type rawDetail struct {
		ID             string    `bun:"id"`
		Name           string    `bun:"name"`
		Description    *string   `bun:"description"`
		CreatedAt      time.Time `bun:"created_at"`
		SequenceNumber *float64  `bun:"sequence_number"`
	}

	var rawList []rawDetail
	err := r.db.NewSelect().
		TableExpr("series AS s").
		ColumnExpr("s.id, s.name, s.description, s.created_at, bs.sequence_number").
		Join("JOIN book_series AS bs ON s.id = bs.series_id").
		Where("bs.book_id = ?", bookID).
		Order("s.name ASC").
		Scan(ctx, &rawList)
	if err != nil {
		return nil, fmt.Errorf("getting book series: %w", err)
	}

	details := make([]*BookSeriesDetail, len(rawList))
	for i, row := range rawList {
		details[i] = &BookSeriesDetail{
			Series: Series{
				ID:          row.ID,
				Name:        row.Name,
				Description: row.Description,
				CreatedAt:   row.CreatedAt,
			},
			SequenceNumber: row.SequenceNumber,
		}
	}
	return details, nil
}

// --- Chapters ---

func (r *BunStorageEngine) CreateChapter(ctx context.Context, chapter *Chapter) error {
	if chapter.ID == "" {
		chapter.ID = ulid.New()
	}
	if chapter.SourceFormat == "" {
		chapter.SourceFormat = "epub"
	}
	if chapter.CreatedAt.IsZero() {
		chapter.CreatedAt = time.Now().UTC()
	}
	_, err := r.db.NewInsert().Model(chapter).Exec(ctx)
	if err != nil {
		return fmt.Errorf("creating chapter: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) GetChaptersByBookID(ctx context.Context, bookID string) ([]*Chapter, error) {
	var chapters []*Chapter
	err := r.db.NewSelect().Model(&chapters).
		Where("book_id = ?", bookID).
		Order("chapter_index ASC").
		Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("getting chapters by book ID: %w", err)
	}
	if chapters == nil {
		chapters = []*Chapter{}
	}
	return chapters, nil
}

func (r *BunStorageEngine) GetBookSpine(ctx context.Context, bookID string) ([]*SpineItem, error) {
	var spine []*SpineItem
	err := r.db.NewSelect().
		TableExpr("chapters AS c").
		ColumnExpr("c.id, c.book_id, c.book_file_id, c.source_format, c.chapter_index, c.title, c.summary, c.href, c.page_width, c.page_height, c.page_spread").
		Where("c.book_id = ? AND c.source_format = 'epub'", bookID).
		Order("c.chapter_index ASC").
		Scan(ctx, &spine)
	if err != nil {
		return nil, fmt.Errorf("getting book spine: %w", err)
	}
	if spine == nil {
		spine = []*SpineItem{}
	}
	return spine, nil
}

func (r *BunStorageEngine) GetChapterByID(ctx context.Context, id string) (*Chapter, error) {
	ch := new(Chapter)
	err := r.db.NewSelect().Model(ch).Where("id = ?", id).Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting chapter by ID: %w", err)
	}
	return ch, nil
}

func (r *BunStorageEngine) GetChapterByBookAndIndex(ctx context.Context, bookID string, chapterIndex int) (*Chapter, error) {
	ch := new(Chapter)
	err := r.db.NewSelect().Model(ch).
		Where("book_id = ? AND chapter_index = ?", bookID, chapterIndex).
		Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting chapter by book and index: %w", err)
	}
	return ch, nil
}

func (r *BunStorageEngine) UpdateChapterSummary(ctx context.Context, chapterID string, summary string) error {
	res, err := r.db.NewUpdate().
		Model((*Chapter)(nil)).
		Set("summary = ?", summary).
		Where("id = ?", chapterID).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("updating chapter summary: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking rows affected: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *BunStorageEngine) UpdateChapterContent(ctx context.Context, chapterID string, contentPlain string) error {
	res, err := r.db.NewUpdate().
		Model((*Chapter)(nil)).
		Set("content_plain = ?", contentPlain).
		Where("id = ?", chapterID).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("updating chapter content: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking rows affected: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *BunStorageEngine) UpdateChapter(ctx context.Context, chapter *Chapter) error {
	res, err := r.db.NewUpdate().Model(chapter).WherePK().Exec(ctx)
	if err != nil {
		return fmt.Errorf("updating chapter: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking rows affected: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *BunStorageEngine) GetUnindexedChapters(ctx context.Context, limit int) ([]*Chapter, error) {
	if limit <= 0 {
		limit = 10
	}
	var chapters []*Chapter
	err := r.db.NewSelect().Model(&chapters).
		Where("summary = '' OR summary = 'No summary available.'").
		Order("created_at ASC").
		Limit(limit).
		Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("getting unindexed chapters: %w", err)
	}
	if chapters == nil {
		chapters = []*Chapter{}
	}
	return chapters, nil
}

// --- Paragraphs ---

func (r *BunStorageEngine) CreateParagraphs(ctx context.Context, paragraphs []*Paragraph) error {
	if len(paragraphs) == 0 {
		return nil
	}

	now := time.Now().UTC()
	for _, p := range paragraphs {
		if p.ID == "" {
			p.ID = ulid.New()
		}
		if p.CreatedAt.IsZero() {
			p.CreatedAt = now
		}
	}

	// Chunk inserts into batches of 500 to stay within SQL parameter limits
	batchSize := 500
	for i := 0; i < len(paragraphs); i += batchSize {
		end := i + batchSize
		if end > len(paragraphs) {
			end = len(paragraphs)
		}
		batch := paragraphs[i:end]
		_, err := r.db.NewInsert().Model(&batch).Exec(ctx)
		if err != nil {
			return fmt.Errorf("inserting paragraph batch %d-%d: %w", i, end, err)
		}
	}
	return nil
}

func (r *BunStorageEngine) GetParagraphsByBookID(ctx context.Context, bookID string) ([]*Paragraph, error) {
	var paras []*Paragraph
	err := r.db.NewSelect().Model(&paras).
		Where("book_id = ?", bookID).
		Order("chapter_index ASC", "start_paragraph ASC").
		Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("getting paragraphs by book ID: %w", err)
	}
	if paras == nil {
		paras = []*Paragraph{}
	}
	return paras, nil
}

func (r *BunStorageEngine) GetParagraphsByChapterID(ctx context.Context, chapterID string) ([]*Paragraph, error) {
	var paras []*Paragraph
	err := r.db.NewSelect().Model(&paras).
		Where("chapter_id = ?", chapterID).
		Order("start_paragraph ASC").
		Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("getting paragraphs by chapter ID: %w", err)
	}
	if paras == nil {
		paras = []*Paragraph{}
	}
	return paras, nil
}

func (r *BunStorageEngine) GetUnindexedParagraphs(ctx context.Context, limit int) ([]*Paragraph, error) {
	if limit <= 0 {
		limit = 50
	}
	var paras []*Paragraph
	err := r.db.NewSelect().
		Model(&paras).
		Where("is_embedded = ?", false).
		OrderExpr("created_at ASC, chapter_index ASC, start_paragraph ASC").
		Limit(limit).
		Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("getting unindexed paragraphs: %w", err)
	}
	if paras == nil {
		paras = []*Paragraph{}
	}
	return paras, nil
}

func (r *BunStorageEngine) DeleteParagraphsByBookID(ctx context.Context, bookID string) error {
	_, err := r.db.NewDelete().Model((*Paragraph)(nil)).Where("book_id = ?", bookID).Exec(ctx)
	if err != nil {
		return fmt.Errorf("deleting paragraphs by book ID: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) BackfillParagraphs(ctx context.Context) (int, error) {
	type chInfo struct {
		ID           string `bun:"id"`
		BookID       string `bun:"book_id"`
		ChapterIndex int    `bun:"chapter_index"`
		ContentPlain string `bun:"content_plain"`
	}

	var unmigrated []chInfo
	err := r.db.NewSelect().
		TableExpr("chapters AS c").
		ColumnExpr("c.id, c.book_id, c.chapter_index, c.content_plain").
		Where("TRIM(c.content_plain) <> ''").
		Where("c.id NOT IN (SELECT DISTINCT chapter_id FROM paragraphs)").
		Order("c.book_id ASC", "c.chapter_index ASC").
		Scan(ctx, &unmigrated)
	if err != nil {
		return 0, fmt.Errorf("querying unmigrated chapters: %w", err)
	}

	totalParas := 0
	var paras []*Paragraph
	for _, ch := range unmigrated {
		chunks := epub.ChunkChapterParagraphs(ch.ContentPlain, epub.DefaultMinChunkChars, epub.DefaultMaxChunkChars)
		for _, chk := range chunks {
			paras = append(paras, &Paragraph{
				BookID:         ch.BookID,
				ChapterID:      ch.ID,
				ChapterIndex:   ch.ChapterIndex,
				StartParagraph: chk.StartParagraph,
				EndParagraph:   chk.EndParagraph,
				Content:        chk.Content,
			})
		}
		if len(paras) >= 500 {
			if err := r.CreateParagraphs(ctx, paras); err != nil {
				return totalParas, fmt.Errorf("saving backfilled paragraphs: %w", err)
			}
			totalParas += len(paras)
			paras = nil
		}
	}

	if len(paras) > 0 {
		if err := r.CreateParagraphs(ctx, paras); err != nil {
			return totalParas, fmt.Errorf("saving backfilled paragraphs: %w", err)
		}
		totalParas += len(paras)
	}

	return totalParas, nil
}

// --- Vectors & Full-Text Search ---

func (r *BunStorageEngine) InsertChapterVector(ctx context.Context, chapterID string, embedding []float32) error {
	paras, err := r.GetParagraphsByChapterID(ctx, chapterID)
	if err != nil || len(paras) == 0 {
		ch, chErr := r.GetChapterByID(ctx, chapterID)
		if chErr != nil {
			return chErr
		}
		p := &Paragraph{
			BookID:         ch.BookID,
			ChapterID:      ch.ID,
			ChapterIndex:   ch.ChapterIndex,
			StartParagraph: 1,
			EndParagraph:   1,
			Content:        ch.ContentPlain,
		}
		if err := r.CreateParagraphs(ctx, []*Paragraph{p}); err != nil {
			return err
		}
		paras = []*Paragraph{p}
	}
	return r.InsertParagraphVector(ctx, paras[0].ID, embedding)
}

func (r *BunStorageEngine) SearchVectorChapters(ctx context.Context, queryEmbedding []float32, filter SearchFilter) ([]*SearchHit, error) {
	return r.SearchVectorParagraphs(ctx, queryEmbedding, filter)
}

func (r *BunStorageEngine) InsertParagraphVectors(ctx context.Context, items []ParagraphVector) error {
	if len(items) == 0 {
		return nil
	}

	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("beginning transaction: %w", err)
	}
	defer tx.Rollback()

	if r.isPG() {
		query := `
			INSERT INTO vec_paragraphs (paragraph_id, embedding)
			VALUES (?, ?)
			ON CONFLICT (paragraph_id) DO UPDATE SET embedding = EXCLUDED.embedding
		`
		for _, item := range items {
			vec := pgvector.NewVector(item.Embedding)
			if _, err := tx.ExecContext(ctx, query, item.ParagraphID, vec); err != nil {
				return fmt.Errorf("inserting postgres paragraph vector %s: %w", item.ParagraphID, err)
			}
		}
	} else {
		// SQLite
		delQuery := "DELETE FROM vec_paragraphs WHERE paragraph_id = ?"
		insQuery := "INSERT INTO vec_paragraphs (paragraph_id, embedding) VALUES (?, ?)"
		for _, item := range items {
			blob, err := sqlite_vec.SerializeFloat32(item.Embedding)
			if err != nil {
				return fmt.Errorf("serializing embedding for %s: %w", item.ParagraphID, err)
			}
			if _, err := tx.ExecContext(ctx, delQuery, item.ParagraphID); err != nil {
				return fmt.Errorf("deleting sqlite paragraph vector %s: %w", item.ParagraphID, err)
			}
			if _, err := tx.ExecContext(ctx, insQuery, item.ParagraphID, blob); err != nil {
				return fmt.Errorf("inserting sqlite paragraph vector %s: %w", item.ParagraphID, err)
			}
		}
	}

	ids := make([]string, len(items))
	for i, item := range items {
		ids[i] = item.ParagraphID
	}
	if _, err := tx.NewUpdate().
		Model((*Paragraph)(nil)).
		Set("is_embedded = ?", true).
		Where("id IN (?)", bun.In(ids)).
		Exec(ctx); err != nil {
		return fmt.Errorf("updating paragraphs is_embedded: %w", err)
	}

	return tx.Commit()
}

func (r *BunStorageEngine) InsertParagraphVector(ctx context.Context, paragraphID string, embedding []float32) error {
	return r.InsertParagraphVectors(ctx, []ParagraphVector{{ParagraphID: paragraphID, Embedding: embedding}})
}

func (r *BunStorageEngine) SearchVectorParagraphs(ctx context.Context, queryEmbedding []float32, filter SearchFilter) ([]*SearchHit, error) {
	limit := filter.Limit
	if limit <= 0 {
		limit = 20
	}

	filterClauses, filterArgs := buildSearchFilterClauses(filter)

	if r.isPG() {
		vec := pgvector.NewVector(queryEmbedding)
		whereSQL := ""
		if len(filterClauses) > 0 {
			whereSQL = "WHERE " + strings.Join(filterClauses, " AND ")
		}
		query := `
			SELECT
				b.id AS book_id,
				b.title AS book_title,
				b.cover_path AS cover_path,
				(SELECT a.name FROM authors a JOIN book_authors ba ON a.id = ba.author_id WHERE ba.book_id = b.id LIMIT 1) AS author_name,
				(SELECT s.name FROM series s JOIN book_series bs ON s.id = bs.series_id WHERE bs.book_id = b.id LIMIT 1) AS series_name,
				(SELECT bs.sequence_number FROM book_series bs WHERE bs.book_id = b.id LIMIT 1) AS series_index,
				c.id AS chapter_id,
				c.chapter_index AS chapter_index,
				c.title AS chapter_title,
				p.start_paragraph AS start_paragraph,
				p.end_paragraph AS end_paragraph,
				p.start_page AS start_page,
				p.end_page AS end_page,
				c.source_format AS source_format,
				c.book_file_id AS book_file_id,
				p.content AS content,
				(v.embedding <=> ?) AS distance
			FROM vec_paragraphs v
			JOIN paragraphs p ON v.paragraph_id = p.id
			JOIN chapters c ON p.chapter_id = c.id
			JOIN books b ON p.book_id = b.id
			` + whereSQL + `
			ORDER BY distance ASC
			LIMIT ?
		`
		args := make([]any, 0, 2+len(filterArgs))
		args = append(args, vec)
		args = append(args, filterArgs...)
		args = append(args, limit)

		rows, err := r.db.QueryContext(ctx, query, args...)
		if err != nil {
			return nil, fmt.Errorf("executing pgvector paragraph search: %w", err)
		}
		defer rows.Close()

		var hits []*SearchHit
		for rows.Next() {
			hit := &SearchHit{}
			var sourceFormat sql.NullString
			if err := rows.Scan(
				&hit.BookID,
				&hit.BookTitle,
				&hit.CoverPath,
				&hit.AuthorName,
				&hit.SeriesName,
				&hit.SeriesIndex,
				&hit.ChapterID,
				&hit.ChapterIndex,
				&hit.ChapterTitle,
				&hit.StartParagraph,
				&hit.EndParagraph,
				&hit.StartPage,
				&hit.EndPage,
				&sourceFormat,
				&hit.BookFileID,
				&hit.Content,
				&hit.Distance,
			); err != nil {
				return nil, fmt.Errorf("scanning pgvector hit: %w", err)
			}
			if sourceFormat.Valid {
				hit.SourceFormat = sourceFormat.String
			}
			hit.Summary = hit.Content
			hits = append(hits, hit)
		}
		if hits == nil {
			hits = []*SearchHit{}
		}
		return hits, rows.Err()
	}

	blob, err := sqlite_vec.SerializeFloat32(queryEmbedding)
	if err != nil {
		return nil, fmt.Errorf("serializing query embedding: %w", err)
	}

	k := sqliteKNNLimit(limit, filter)
	extraWhere := ""
	if len(filterClauses) > 0 {
		extraWhere = " AND " + strings.Join(filterClauses, " AND ")
	}

	query := `
		SELECT
			b.id AS book_id,
			b.title AS book_title,
			b.cover_path AS cover_path,
			(SELECT a.name FROM authors a JOIN book_authors ba ON a.id = ba.author_id WHERE ba.book_id = b.id LIMIT 1) AS author_name,
			(SELECT s.name FROM series s JOIN book_series bs ON s.id = bs.series_id WHERE bs.book_id = b.id LIMIT 1) AS series_name,
			(SELECT bs.sequence_number FROM book_series bs WHERE bs.book_id = b.id LIMIT 1) AS series_index,
			c.id AS chapter_id,
			c.chapter_index AS chapter_index,
			c.title AS chapter_title,
			p.start_paragraph AS start_paragraph,
			p.end_paragraph AS end_paragraph,
			p.start_page AS start_page,
			p.end_page AS end_page,
			c.source_format AS source_format,
			c.book_file_id AS book_file_id,
			p.content AS content,
			vec_distance_cosine(v.embedding, ?) AS distance
		FROM vec_paragraphs v
		JOIN paragraphs p ON v.paragraph_id = p.id
		JOIN chapters c ON p.chapter_id = c.id
		JOIN books b ON p.book_id = b.id
		WHERE v.embedding MATCH ? AND k = ?` + extraWhere + `
		ORDER BY distance ASC
		LIMIT ?
	`

	args := make([]any, 0, 4+len(filterArgs))
	args = append(args, blob, blob, k)
	args = append(args, filterArgs...)
	args = append(args, limit)

	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("executing sqlite vector search query: %w", err)
	}
	defer rows.Close()

	var hits []*SearchHit
	for rows.Next() {
		hit := &SearchHit{}
		var sourceFormat sql.NullString
		if err := rows.Scan(
			&hit.BookID,
			&hit.BookTitle,
			&hit.CoverPath,
			&hit.AuthorName,
			&hit.SeriesName,
			&hit.SeriesIndex,
			&hit.ChapterID,
			&hit.ChapterIndex,
			&hit.ChapterTitle,
			&hit.StartParagraph,
			&hit.EndParagraph,
			&hit.StartPage,
			&hit.EndPage,
			&sourceFormat,
			&hit.BookFileID,
			&hit.Content,
			&hit.Distance,
		); err != nil {
			return nil, fmt.Errorf("scanning sqlite vector hit: %w", err)
		}
		if sourceFormat.Valid {
			hit.SourceFormat = sourceFormat.String
		}
		hit.Summary = hit.Content
		hits = append(hits, hit)
	}
	if hits == nil {
		hits = []*SearchHit{}
	}
	return hits, rows.Err()
}

func (r *BunStorageEngine) SearchFTSParagraphs(ctx context.Context, queryText string, filter SearchFilter) ([]*SearchHit, error) {
	limit := filter.Limit
	if limit <= 0 {
		limit = 20
	}

	cleanQuery := strings.TrimSpace(queryText)
	if cleanQuery == "" {
		return []*SearchHit{}, nil
	}

	filterClauses, filterArgs := buildSearchFilterClauses(filter)
	extraWhere := ""
	if len(filterClauses) > 0 {
		extraWhere = " AND " + strings.Join(filterClauses, " AND ")
	}

	if r.isPG() {
		query := `
			SELECT
				b.id AS book_id,
				b.title AS book_title,
				b.cover_path AS cover_path,
				(SELECT a.name FROM authors a JOIN book_authors ba ON a.id = ba.author_id WHERE ba.book_id = b.id LIMIT 1) AS author_name,
				(SELECT s.name FROM series s JOIN book_series bs ON s.id = bs.series_id WHERE bs.book_id = b.id LIMIT 1) AS series_name,
				(SELECT bs.sequence_number FROM book_series bs WHERE bs.book_id = b.id LIMIT 1) AS series_index,
				c.id AS chapter_id,
				c.chapter_index AS chapter_index,
				c.title AS chapter_title,
				p.start_paragraph AS start_paragraph,
				p.end_paragraph AS end_paragraph,
				p.start_page AS start_page,
				p.end_page AS end_page,
				c.source_format AS source_format,
				c.book_file_id AS book_file_id,
				p.content AS content,
				ts_rank_cd(to_tsvector('english', p.content), plainto_tsquery('english', ?)) AS rank
			FROM paragraphs p
			JOIN chapters c ON p.chapter_id = c.id
			JOIN books b ON p.book_id = b.id
			WHERE to_tsvector('english', p.content) @@ plainto_tsquery('english', ?)` + extraWhere + `
			ORDER BY rank DESC
			LIMIT ?
		`
		args := make([]any, 0, 3+len(filterArgs))
		args = append(args, cleanQuery, cleanQuery)
		args = append(args, filterArgs...)
		args = append(args, limit)

		rows, err := r.db.QueryContext(ctx, query, args...)
		if err != nil {
			return nil, fmt.Errorf("executing postgres FTS search query: %w", err)
		}
		defer rows.Close()

		var hits []*SearchHit
		for rows.Next() {
			hit := &SearchHit{}
			var sourceFormat sql.NullString
			var rank float64
			if err := rows.Scan(
				&hit.BookID,
				&hit.BookTitle,
				&hit.CoverPath,
				&hit.AuthorName,
				&hit.SeriesName,
				&hit.SeriesIndex,
				&hit.ChapterID,
				&hit.ChapterIndex,
				&hit.ChapterTitle,
				&hit.StartParagraph,
				&hit.EndParagraph,
				&hit.StartPage,
				&hit.EndPage,
				&sourceFormat,
				&hit.BookFileID,
				&hit.Content,
				&rank,
			); err != nil {
				return nil, fmt.Errorf("scanning postgres FTS hit: %w", err)
			}
			if sourceFormat.Valid {
				hit.SourceFormat = sourceFormat.String
			}
			hit.Distance = rank
			hit.Summary = hit.Content
			hits = append(hits, hit)
		}
		if hits == nil {
			hits = []*SearchHit{}
		}
		return hits, rows.Err()
	}

	query := `
		SELECT
			b.id AS book_id,
			b.title AS book_title,
			b.cover_path AS cover_path,
			(SELECT a.name FROM authors a JOIN book_authors ba ON a.id = ba.author_id WHERE ba.book_id = b.id LIMIT 1) AS author_name,
			(SELECT s.name FROM series s JOIN book_series bs ON s.id = bs.series_id WHERE bs.book_id = b.id LIMIT 1) AS series_name,
			(SELECT bs.sequence_number FROM book_series bs WHERE bs.book_id = b.id LIMIT 1) AS series_index,
			c.id AS chapter_id,
			c.chapter_index AS chapter_index,
			c.title AS chapter_title,
			p.start_paragraph AS start_paragraph,
			p.end_paragraph AS end_paragraph,
			p.start_page AS start_page,
			p.end_page AS end_page,
			c.source_format AS source_format,
			c.book_file_id AS book_file_id,
			p.content AS content,
			bm25(paragraphs_fts) AS rank
		FROM paragraphs_fts f
		JOIN paragraphs p ON f.rowid = p.rowid
		JOIN chapters c ON p.chapter_id = c.id
		JOIN books b ON p.book_id = b.id
		WHERE paragraphs_fts MATCH ?` + extraWhere + `
		ORDER BY rank ASC
		LIMIT ?
	`

	args := make([]any, 0, 2+len(filterArgs))
	args = append(args, cleanQuery)
	args = append(args, filterArgs...)
	args = append(args, limit)

	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("executing sqlite FTS search query: %w", err)
	}
	defer rows.Close()

	var hits []*SearchHit
	for rows.Next() {
		hit := &SearchHit{}
		var sourceFormat sql.NullString
		var rank float64
		if err := rows.Scan(
			&hit.BookID,
			&hit.BookTitle,
			&hit.CoverPath,
			&hit.AuthorName,
			&hit.SeriesName,
			&hit.SeriesIndex,
			&hit.ChapterID,
			&hit.ChapterIndex,
			&hit.ChapterTitle,
			&hit.StartParagraph,
			&hit.EndParagraph,
			&hit.StartPage,
			&hit.EndPage,
			&sourceFormat,
			&hit.BookFileID,
			&hit.Content,
			&rank,
		); err != nil {
			return nil, fmt.Errorf("scanning sqlite FTS hit: %w", err)
		}
		if sourceFormat.Valid {
			hit.SourceFormat = sourceFormat.String
		}
		hit.Distance = rank
		hit.Summary = hit.Content
		hits = append(hits, hit)
	}
	if hits == nil {
		hits = []*SearchHit{}
	}
	return hits, rows.Err()
}

// --- Users & Tokens ---

func (r *BunStorageEngine) CreateUser(ctx context.Context, user *User) error {
	if user.ID == "" {
		user.ID = ulid.New()
	}
	if user.CreatedAt.IsZero() {
		user.CreatedAt = time.Now().UTC()
	}
	_, err := r.db.NewInsert().Model(user).Exec(ctx)
	if err != nil {
		return fmt.Errorf("creating user: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) GetUserByUsername(ctx context.Context, username string) (*User, error) {
	user := new(User)
	err := r.db.NewSelect().Model(user).Where("LOWER(username) = LOWER(?)", strings.TrimSpace(username)).Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting user by username: %w", err)
	}
	return user, nil
}

func (r *BunStorageEngine) GetUserByID(ctx context.Context, id string) (*User, error) {
	user := new(User)
	err := r.db.NewSelect().Model(user).Where("id = ?", id).Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting user by ID: %w", err)
	}
	return user, nil
}

func (r *BunStorageEngine) UpdateUserPassword(ctx context.Context, userID string, passwordHash string) error {
	res, err := r.db.NewUpdate().
		Model((*User)(nil)).
		Set("password_hash = ?", passwordHash).
		Where("id = ?", userID).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("updating user password: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking rows affected: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *BunStorageEngine) CreateAPIToken(ctx context.Context, token *APIToken) error {
	if token.ID == "" {
		token.ID = ulid.New()
	}
	if token.CreatedAt.IsZero() {
		token.CreatedAt = time.Now().UTC()
	}
	_, err := r.db.NewInsert().Model(token).Exec(ctx)
	if err != nil {
		return fmt.Errorf("creating API token: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) GetAPITokenByHash(ctx context.Context, tokenHash string) (*APIToken, error) {
	token := new(APIToken)
	err := r.db.NewSelect().Model(token).Where("token_hash = ?", tokenHash).Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting API token by hash: %w", err)
	}
	return token, nil
}

func (r *BunStorageEngine) ListAPITokensByUserID(ctx context.Context, userID string) ([]*APIToken, error) {
	var tokens []*APIToken
	err := r.db.NewSelect().Model(&tokens).Where("user_id = ?", userID).Order("created_at DESC").Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("listing API tokens: %w", err)
	}
	if tokens == nil {
		tokens = []*APIToken{}
	}
	return tokens, nil
}

func (r *BunStorageEngine) DeleteAPIToken(ctx context.Context, userID, tokenID string) error {
	res, err := r.db.NewDelete().Model((*APIToken)(nil)).Where("id = ? AND user_id = ?", tokenID, userID).Exec(ctx)
	if err != nil {
		return fmt.Errorf("deleting API token: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking rows affected: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

// --- Upload Jobs ---

func (r *BunStorageEngine) CreateUploadJob(ctx context.Context, job *UploadJob) error {
	if job.ID == "" {
		job.ID = ulid.New()
	}
	now := time.Now().UTC()
	if job.CreatedAt.IsZero() {
		job.CreatedAt = now
	}
	if job.UpdatedAt.IsZero() {
		job.UpdatedAt = now
	}
	if job.Status == "" {
		job.Status = "queued"
	}
	_, err := r.db.NewInsert().Model(job).Exec(ctx)
	if err != nil {
		return fmt.Errorf("creating upload job: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) GetUploadJob(ctx context.Context, id string) (*UploadJob, error) {
	job := new(UploadJob)
	err := r.db.NewSelect().Model(job).Where("id = ?", id).Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting upload job: %w", err)
	}
	return job, nil
}

func (r *BunStorageEngine) UpdateUploadJobStatus(ctx context.Context, id string, status string, bookID *string, errMessage *string) error {
	now := time.Now().UTC()
	q := r.db.NewUpdate().
		Model((*UploadJob)(nil)).
		Set("status = ?", status).
		Set("updated_at = ?", now).
		Where("id = ?", id)

	if bookID != nil {
		q = q.Set("book_id = ?", *bookID)
	}
	if errMessage != nil {
		q = q.Set("error_message = ?", *errMessage)
	}

	res, err := q.Exec(ctx)
	if err != nil {
		return fmt.Errorf("updating upload job status: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking rows affected: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *BunStorageEngine) UpdateUploadJobCommit(ctx context.Context, id string, status string, metadata *string) error {
	now := time.Now().UTC()
	q := r.db.NewUpdate().
		Model((*UploadJob)(nil)).
		Set("status = ?", status).
		Set("updated_at = ?", now).
		Where("id = ?", id)

	if metadata != nil {
		q = q.Set("metadata = ?", *metadata)
	}

	res, err := q.Exec(ctx)
	if err != nil {
		return fmt.Errorf("updating upload job commit: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking rows affected: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *BunStorageEngine) UpdateUploadJobCover(ctx context.Context, id string, hasCover bool) error {
	now := time.Now().UTC()
	res, err := r.db.NewUpdate().
		Model((*UploadJob)(nil)).
		Set("has_cover = ?", hasCover).
		Set("updated_at = ?", now).
		Where("id = ?", id).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("updating upload job cover: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking rows affected: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *BunStorageEngine) DeleteUploadJob(ctx context.Context, id string) error {
	res, err := r.db.NewDelete().
		Model((*UploadJob)(nil)).
		Where("id = ?", id).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("deleting upload job: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking rows affected: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *BunStorageEngine) GetPendingUploadJobs(ctx context.Context, limit int) ([]*UploadJob, error) {
	if limit <= 0 {
		limit = 10
	}
	var jobs []*UploadJob
	err := r.db.NewSelect().Model(&jobs).
		Where("status = ?", "queued").
		Order("created_at ASC").
		Limit(limit).
		Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("getting pending upload jobs: %w", err)
	}
	if jobs == nil {
		jobs = []*UploadJob{}
	}
	return jobs, nil
}

func (r *BunStorageEngine) ListUploadJobs(ctx context.Context, limit int, status ...string) ([]*UploadJob, error) {
	if limit <= 0 {
		limit = 50
	}
	var jobs []*UploadJob
	q := r.db.NewSelect().Model(&jobs).
		Order("created_at DESC").
		Limit(limit)
	if len(status) > 0 && status[0] != "" {
		q = q.Where("status = ?", status[0])
	}
	err := q.Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("listing upload jobs: %w", err)
	}
	if jobs == nil {
		jobs = []*UploadJob{}
	}
	return jobs, nil
}

// --- Queue Status ---

func (r *BunStorageEngine) GetQueueStatus(ctx context.Context) (*QueueStatus, error) {
	totalParagraphs, err := r.db.NewSelect().Table("paragraphs").Count(ctx)
	if err != nil {
		return nil, fmt.Errorf("counting total paragraphs: %w", err)
	}

	var pendingParagraphs, indexedParagraphs, totalCount int
	var progressPercent float64

	if totalParagraphs > 0 {
		pending, err := r.db.NewSelect().
			Table("paragraphs").
			Where("is_embedded = ?", false).
			Count(ctx)
		if err != nil {
			return nil, fmt.Errorf("counting pending paragraphs: %w", err)
		}
		pendingParagraphs = pending
		indexedParagraphs = totalParagraphs - pendingParagraphs
		totalCount = totalParagraphs
		progressPercent = (float64(indexedParagraphs) / float64(totalParagraphs)) * 100.0
	} else {
		totalChapters, err := r.db.NewSelect().Table("chapters").Count(ctx)
		if err != nil {
			return nil, fmt.Errorf("counting total chapters: %w", err)
		}
		totalCount = totalChapters
		if totalChapters > 0 {
			pendingParagraphs = totalChapters
			indexedParagraphs = 0
			progressPercent = 0.0
		} else {
			progressPercent = 100.0
		}
	}

	pendingUploads, err := r.db.NewSelect().Table("upload_jobs").
		Where("status = ? OR status = ?", "queued", "processing").
		Count(ctx)
	if err != nil {
		return nil, fmt.Errorf("counting pending uploads: %w", err)
	}

	stagedUploads, err := r.db.NewSelect().Table("upload_jobs").
		Where("status = ?", "staged").
		Count(ctx)
	if err != nil {
		return nil, fmt.Errorf("counting staged uploads: %w", err)
	}

	return &QueueStatus{
		TotalChapters:   totalCount,
		IndexedChapters: indexedParagraphs,
		PendingChapters: pendingParagraphs,
		PendingUploads:  pendingUploads,
		StagedUploads:   stagedUploads,
		ProgressPercent: progressPercent,
		IsActive:        pendingParagraphs > 0 || pendingUploads > 0,
	}, nil
}

// --- Bookmarks ---

func (r *BunStorageEngine) CreateBookmark(ctx context.Context, bookmark *Bookmark) error {
	if bookmark.ID == "" {
		bookmark.ID = ulid.New()
	}
	if bookmark.CreatedAt.IsZero() {
		bookmark.CreatedAt = time.Now().UTC()
	}
	_, err := r.db.NewInsert().Model(bookmark).Exec(ctx)
	if err != nil {
		return fmt.Errorf("creating bookmark: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) ListBookmarksByBookID(ctx context.Context, bookID string) ([]*Bookmark, error) {
	var bookmarks []*Bookmark
	err := r.db.NewSelect().Model(&bookmarks).
		Where("book_id = ?", bookID).
		Order("created_at DESC").
		Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("listing bookmarks: %w", err)
	}
	if bookmarks == nil {
		bookmarks = []*Bookmark{}
	}
	return bookmarks, nil
}

func (r *BunStorageEngine) DeleteBookmark(ctx context.Context, id string) error {
	res, err := r.db.NewDelete().Model((*Bookmark)(nil)).Where("id = ?", id).Exec(ctx)
	if err != nil {
		return fmt.Errorf("deleting bookmark: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking rows affected: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

// --- Highlights ---

func (r *BunStorageEngine) CreateHighlight(ctx context.Context, highlight *Highlight) error {
	if highlight.ID == "" {
		highlight.ID = ulid.New()
	}
	if highlight.CreatedAt.IsZero() {
		highlight.CreatedAt = time.Now().UTC()
	}
	_, err := r.db.NewInsert().Model(highlight).Exec(ctx)
	if err != nil {
		return fmt.Errorf("creating highlight: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) ListHighlightsByBookID(ctx context.Context, bookID string) ([]*Highlight, error) {
	var highlights []*Highlight
	err := r.db.NewSelect().Model(&highlights).
		Where("book_id = ?", bookID).
		Order("created_at DESC").
		Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("listing highlights: %w", err)
	}
	if highlights == nil {
		highlights = []*Highlight{}
	}
	return highlights, nil
}

func (r *BunStorageEngine) DeleteHighlight(ctx context.Context, id string) error {
	res, err := r.db.NewDelete().Model((*Highlight)(nil)).Where("id = ?", id).Exec(ctx)
	if err != nil {
		return fmt.Errorf("deleting highlight: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking rows affected: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *BunStorageEngine) TransferBookmarksAndHighlights(ctx context.Context, fromBookID, toBookID string) error {
	_, err := r.db.NewUpdate().Model((*Bookmark)(nil)).Set("book_id = ?", toBookID).Where("book_id = ?", fromBookID).Exec(ctx)
	if err != nil {
		return fmt.Errorf("transferring bookmarks: %w", err)
	}
	_, err = r.db.NewUpdate().Model((*Highlight)(nil)).Set("book_id = ?", toBookID).Where("book_id = ?", fromBookID).Exec(ctx)
	if err != nil {
		return fmt.Errorf("transferring highlights: %w", err)
	}
	return nil
}

// --- OAuth 2.0 ---

func (r *BunStorageEngine) CreateOAuthClient(ctx context.Context, client *OAuthClient) error {
	if client.CreatedAt.IsZero() {
		client.CreatedAt = time.Now().UTC()
	}
	_, err := r.db.NewInsert().Model(client).Exec(ctx)
	if err != nil {
		return fmt.Errorf("creating oauth client: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) GetOAuthClientByID(ctx context.Context, id string) (*OAuthClient, error) {
	client := new(OAuthClient)
	err := r.db.NewSelect().Model(client).Where("id = ?", id).Scan(ctx)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("getting oauth client: %w", err)
	}
	return client, nil
}

func (r *BunStorageEngine) CreateOAuthCode(ctx context.Context, code *OAuthCode) error {
	if code.CreatedAt.IsZero() {
		code.CreatedAt = time.Now().UTC()
	}
	_, err := r.db.NewInsert().Model(code).Exec(ctx)
	if err != nil {
		return fmt.Errorf("creating oauth code: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) GetOAuthCode(ctx context.Context, codeStr string) (*OAuthCode, error) {
	code := new(OAuthCode)
	err := r.db.NewSelect().Model(code).Where("code = ?", codeStr).Scan(ctx)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("getting oauth code: %w", err)
	}
	return code, nil
}

func (r *BunStorageEngine) DeleteOAuthCode(ctx context.Context, codeStr string) error {
	res, err := r.db.NewDelete().Model((*OAuthCode)(nil)).Where("code = ?", codeStr).Exec(ctx)
	if err != nil {
		return fmt.Errorf("deleting oauth code: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking rows affected: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

// --- Audio Chapters ---

func (r *BunStorageEngine) CreateAudioChapters(ctx context.Context, chapters []*AudioChapter) error {
	if len(chapters) == 0 {
		return nil
	}
	now := time.Now().UTC()
	for _, ch := range chapters {
		if ch.ID == "" {
			ch.ID = ulid.New()
		}
		if ch.CreatedAt.IsZero() {
			ch.CreatedAt = now
		}
	}
	_, err := r.db.NewInsert().Model(&chapters).Exec(ctx)
	if err != nil {
		return fmt.Errorf("creating audio chapters: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) GetAudioChaptersByBookID(ctx context.Context, bookID string) ([]*AudioChapter, error) {
	var chapters []*AudioChapter
	err := r.db.NewSelect().Model(&chapters).
		Where("book_id = ?", bookID).
		Order("chapter_index ASC").
		Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("getting audio chapters by book ID: %w", err)
	}
	if chapters == nil {
		chapters = []*AudioChapter{}
	}
	return chapters, nil
}

func (r *BunStorageEngine) DeleteAudioChaptersByBookID(ctx context.Context, bookID string) error {
	_, err := r.db.NewDelete().Model((*AudioChapter)(nil)).
		Where("book_id = ?", bookID).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("deleting audio chapters by book ID: %w", err)
	}
	return nil
}

// --- Book Files ---

func (r *BunStorageEngine) CreateBookFiles(ctx context.Context, files []*BookFile) error {
	if len(files) == 0 {
		return nil
	}
	now := time.Now().UTC()
	for _, f := range files {
		if f.ID == "" {
			f.ID = ulid.New()
		}
		if f.CreatedAt.IsZero() {
			f.CreatedAt = now
		}
	}
	_, err := r.db.NewInsert().Model(&files).Exec(ctx)
	if err != nil {
		return fmt.Errorf("creating book files: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) GetBookFilesByBookID(ctx context.Context, bookID string) ([]*BookFile, error) {
	var files []*BookFile
	err := r.db.NewSelect().Model(&files).
		Where("book_id = ?", bookID).
		Order("created_at ASC").
		Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("getting book files by book ID: %w", err)
	}
	if files == nil {
		files = []*BookFile{}
	}
	return files, nil
}

func (r *BunStorageEngine) GetBookFileByID(ctx context.Context, id string) (*BookFile, error) {
	file := new(BookFile)
	err := r.db.NewSelect().Model(file).Where("id = ?", id).Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting book file by ID: %w", err)
	}
	return file, nil
}

func (r *BunStorageEngine) GetBookFileByFilePath(ctx context.Context, filePath string) (*BookFile, error) {
	file := new(BookFile)
	err := r.db.NewSelect().Model(file).Where("file_path = ?", filePath).Limit(1).Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting book file by file path: %w", err)
	}
	return file, nil
}

func (r *BunStorageEngine) DeleteBookFile(ctx context.Context, id string) error {
	if err := r.DeleteChaptersByBookFileID(ctx, id); err != nil {
		return fmt.Errorf("deleting book file chapters: %w", err)
	}
	res, err := r.db.NewDelete().Model((*BookFile)(nil)).
		Where("id = ?", id).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("deleting book file: %w", err)
	}
	affected, _ := res.RowsAffected()
	if affected == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *BunStorageEngine) DeleteBookFilesByBookID(ctx context.Context, bookID string) error {
	_, err := r.db.NewDelete().Model((*BookFile)(nil)).
		Where("book_id = ?", bookID).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("deleting book files by book ID: %w", err)
	}
	return nil
}

// --- Audiobook Progress ---

func (r *BunStorageEngine) UpsertAudiobookProgress(ctx context.Context, progress *AudiobookProgress) error {
	if progress.ID == "" {
		progress.ID = ulid.New()
	}
	now := time.Now().UTC()
	if progress.CreatedAt.IsZero() {
		progress.CreatedAt = now
	}
	progress.UpdatedAt = now

	q := r.db.NewInsert().Model(progress)
	if r.isPG() {
		q = q.On("CONFLICT (book_id, user_id) DO UPDATE SET position_seconds = EXCLUDED.position_seconds, speed = EXCLUDED.speed, is_completed = EXCLUDED.is_completed, updated_at = EXCLUDED.updated_at")
	} else {
		q = q.On("CONFLICT (book_id, user_id) DO UPDATE SET position_seconds = excluded.position_seconds, speed = excluded.speed, is_completed = excluded.is_completed, updated_at = excluded.updated_at")
	}
	_, err := q.Exec(ctx)
	if err != nil {
		return fmt.Errorf("upserting audiobook progress: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) GetAudiobookProgress(ctx context.Context, bookID string, userID string) (*AudiobookProgress, error) {
	progress := new(AudiobookProgress)
	err := r.db.NewSelect().Model(progress).
		Where("book_id = ? AND user_id = ?", bookID, userID).
		Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting audiobook progress: %w", err)
	}
	return progress, nil
}

func (r *BunStorageEngine) DeleteAudiobookProgress(ctx context.Context, bookID string, userID string) error {
	_, err := r.db.NewDelete().Model((*AudiobookProgress)(nil)).
		Where("book_id = ? AND user_id = ?", bookID, userID).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("deleting audiobook progress: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) TransferAudiobookProgress(ctx context.Context, fromBookID, toBookID string) error {
	// If progress already exists for (toBookID, user_id), keep the most recently updated one and remove the duplicate
	var fromProgress []*AudiobookProgress
	err := r.db.NewSelect().Model(&fromProgress).
		Where("book_id = ?", fromBookID).
		Scan(ctx)
	if err != nil {
		return fmt.Errorf("querying audiobook progress to transfer: %w", err)
	}
	for _, p := range fromProgress {
		existing, err := r.GetAudiobookProgress(ctx, toBookID, p.UserID)
		_ = r.DeleteAudiobookProgress(ctx, fromBookID, p.UserID)
		if err == nil && existing != nil {
			if p.UpdatedAt.After(existing.UpdatedAt) {
				p.ID = existing.ID
				p.BookID = toBookID
				if err := r.UpsertAudiobookProgress(ctx, p); err != nil {
					return err
				}
			}
		} else {
			p.ID = ulid.New()
			p.BookID = toBookID
			if err := r.UpsertAudiobookProgress(ctx, p); err != nil {
				return err
			}
		}
	}
	return nil
}

// --- Plugins & Book Sources ---

func (r *BunStorageEngine) GetPluginState(ctx context.Context, name string) (*PluginState, error) {
	st := new(PluginState)
	err := r.db.NewSelect().Model(st).
		Where("name = ?", name).
		Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting plugin state: %w", err)
	}
	return st, nil
}

func (r *BunStorageEngine) ListPluginStates(ctx context.Context) ([]*PluginState, error) {
	var states []*PluginState
	err := r.db.NewSelect().Model(&states).
		Order("name ASC").
		Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("listing plugin states: %w", err)
	}
	return states, nil
}

func (r *BunStorageEngine) UpsertPluginState(ctx context.Context, state *PluginState) error {
	now := time.Now().UTC()
	if state.CreatedAt.IsZero() {
		state.CreatedAt = now
	}
	state.UpdatedAt = now
	if state.CachedManifestJSON == "" {
		state.CachedManifestJSON = "{}"
	}

	q := r.db.NewInsert().Model(state)
	if r.isPG() {
		q = q.On("CONFLICT (name) DO UPDATE SET enabled = EXCLUDED.enabled, installed_version = EXCLUDED.installed_version, cached_manifest_json = EXCLUDED.cached_manifest_json, updated_at = EXCLUDED.updated_at")
	} else {
		q = q.On("CONFLICT (name) DO UPDATE SET enabled = excluded.enabled, installed_version = excluded.installed_version, cached_manifest_json = excluded.cached_manifest_json, updated_at = excluded.updated_at")
	}
	if _, err := q.Exec(ctx); err != nil {
		return fmt.Errorf("upserting plugin state: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) DeletePluginState(ctx context.Context, name string) error {
	_, err := r.db.NewDelete().Model((*PluginState)(nil)).
		Where("name = ?", name).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("deleting plugin state: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) GetPluginUserConfig(ctx context.Context, userID, pluginName string) (*PluginUserConfig, error) {
	cfg := new(PluginUserConfig)
	err := r.db.NewSelect().Model(cfg).
		Where("user_id = ? AND plugin_name = ?", userID, pluginName).
		Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting plugin user config: %w", err)
	}
	return cfg, nil
}

func (r *BunStorageEngine) UpsertPluginUserConfig(ctx context.Context, cfg *PluginUserConfig) error {
	if cfg.ID == "" {
		cfg.ID = ulid.New()
	}
	now := time.Now().UTC()
	if cfg.CreatedAt.IsZero() {
		cfg.CreatedAt = now
	}
	cfg.UpdatedAt = now
	if cfg.ConfigJSON == "" {
		cfg.ConfigJSON = "{}"
	}

	q := r.db.NewInsert().Model(cfg)
	if r.isPG() {
		q = q.On("CONFLICT (user_id, plugin_name) DO UPDATE SET config_json = EXCLUDED.config_json, updated_at = EXCLUDED.updated_at")
	} else {
		q = q.On("CONFLICT (user_id, plugin_name) DO UPDATE SET config_json = excluded.config_json, updated_at = excluded.updated_at")
	}
	if _, err := q.Exec(ctx); err != nil {
		return fmt.Errorf("upserting plugin user config: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) DeletePluginUserConfig(ctx context.Context, userID, pluginName string) error {
	_, err := r.db.NewDelete().Model((*PluginUserConfig)(nil)).
		Where("user_id = ? AND plugin_name = ?", userID, pluginName).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("deleting plugin user config: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) UpsertBookSource(ctx context.Context, src *BookSource) error {
	if src.ID == "" {
		src.ID = ulid.New()
	}
	now := time.Now().UTC()
	if src.CreatedAt.IsZero() {
		src.CreatedAt = now
	}
	src.UpdatedAt = now

	q := r.db.NewInsert().Model(src)
	if r.isPG() {
		q = q.On("CONFLICT (plugin_name, external_id) DO UPDATE SET upload_job_id = COALESCE(EXCLUDED.upload_job_id, book_sources.upload_job_id), book_id = COALESCE(EXCLUDED.book_id, book_sources.book_id), metadata_json = COALESCE(EXCLUDED.metadata_json, book_sources.metadata_json), updated_at = EXCLUDED.updated_at")
	} else {
		q = q.On("CONFLICT (plugin_name, external_id) DO UPDATE SET upload_job_id = COALESCE(excluded.upload_job_id, book_sources.upload_job_id), book_id = COALESCE(excluded.book_id, book_sources.book_id), metadata_json = COALESCE(excluded.metadata_json, book_sources.metadata_json), updated_at = excluded.updated_at")
	}
	if _, err := q.Exec(ctx); err != nil {
		return fmt.Errorf("upserting book source: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) GetBookSourcesByExternalIDs(ctx context.Context, pluginName string, externalIDs []string) ([]*BookSource, error) {
	if len(externalIDs) == 0 {
		return nil, nil
	}
	var res []*BookSource
	err := r.db.NewSelect().Model(&res).
		Where("plugin_name = ?", pluginName).
		Where("external_id IN (?)", bun.In(externalIDs)).
		Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("querying book sources: %w", err)
	}
	return res, nil
}

func (r *BunStorageEngine) LinkBookSourceByUploadJob(ctx context.Context, uploadJobID, bookID string) error {
	now := time.Now().UTC()
	_, err := r.db.NewUpdate().Model((*BookSource)(nil)).
		Set("book_id = ?", bookID).
		Set("updated_at = ?", now).
		Where("upload_job_id = ?", uploadJobID).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("linking book source by upload job: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) DeleteUncommittedBookSourceByUploadJob(ctx context.Context, uploadJobID string) error {
	_, err := r.db.NewDelete().Model((*BookSource)(nil)).
		Where("upload_job_id = ? AND book_id IS NULL", uploadJobID).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("deleting uncommitted book source: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) GetRecapCache(ctx context.Context, bookID string, chapterIndex int, paragraphOffset int) (*RecapCacheEntry, error) {
	entry := new(RecapCacheEntry)
	err := r.db.NewSelect().Model(entry).
		Where("book_id = ? AND chapter_index = ? AND paragraph_offset = ?", bookID, chapterIndex, paragraphOffset).
		Scan(ctx)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting recap cache: %w", err)
	}
	return entry, nil
}

func (r *BunStorageEngine) UpsertRecapCache(ctx context.Context, entry *RecapCacheEntry) error {
	if entry.CreatedAt.IsZero() {
		entry.CreatedAt = time.Now().UTC()
	}

	q := r.db.NewInsert().Model(entry)
	if r.isPG() {
		q = q.On("CONFLICT (book_id, chapter_index, paragraph_offset) DO UPDATE SET content = EXCLUDED.content, created_at = EXCLUDED.created_at")
	} else {
		q = q.On("CONFLICT (book_id, chapter_index, paragraph_offset) DO UPDATE SET content = excluded.content, created_at = excluded.created_at")
	}
	if _, err := q.Exec(ctx); err != nil {
		return fmt.Errorf("upserting recap cache: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) DeleteRecapCacheByBook(ctx context.Context, bookID string) error {
	if _, err := r.db.NewDelete().Model((*RecapCacheEntry)(nil)).Where("book_id = ?", bookID).Exec(ctx); err != nil {
		return fmt.Errorf("deleting recap cache by book: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) GetChaptersByFormat(ctx context.Context, bookID string, sourceFormat string) ([]*Chapter, error) {
	var chapters []*Chapter
	err := r.db.NewSelect().Model(&chapters).
		Where("book_id = ? AND source_format = ?", bookID, sourceFormat).
		Order("chapter_index ASC").
		Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("getting chapters by format: %w", err)
	}
	if chapters == nil {
		chapters = []*Chapter{}
	}
	return chapters, nil
}

func (r *BunStorageEngine) DeleteChaptersByFormat(ctx context.Context, bookID string, sourceFormat string) error {
	return r.db.RunInTx(ctx, nil, func(ctx context.Context, tx bun.Tx) error {
		if _, err := tx.ExecContext(ctx, `
			DELETE FROM vec_paragraphs
			WHERE paragraph_id IN (
				SELECT p.id FROM paragraphs p
				JOIN chapters c ON p.chapter_id = c.id
				WHERE c.book_id = ? AND c.source_format = ?
			)
		`, bookID, sourceFormat); err != nil {
			return fmt.Errorf("deleting vec_paragraphs by format: %w", err)
		}
		if _, err := tx.ExecContext(ctx, `
			DELETE FROM paragraphs
			WHERE chapter_id IN (SELECT id FROM chapters WHERE book_id = ? AND source_format = ?)
		`, bookID, sourceFormat); err != nil {
			return fmt.Errorf("deleting paragraphs by format: %w", err)
		}
		if _, err := tx.ExecContext(ctx, `
			DELETE FROM chapters WHERE book_id = ? AND source_format = ?
		`, bookID, sourceFormat); err != nil {
			return fmt.Errorf("deleting chapters by format: %w", err)
		}
		return nil
	})
}

func (r *BunStorageEngine) DeleteChaptersByBookFileID(ctx context.Context, bookFileID string) error {
	return r.db.RunInTx(ctx, nil, func(ctx context.Context, tx bun.Tx) error {
		if _, err := tx.ExecContext(ctx, `
			DELETE FROM vec_paragraphs
			WHERE paragraph_id IN (
				SELECT p.id FROM paragraphs p
				JOIN chapters c ON p.chapter_id = c.id
				WHERE c.book_file_id = ?
			)
		`, bookFileID); err != nil {
			return fmt.Errorf("deleting vec_paragraphs by book_file_id: %w", err)
		}
		if _, err := tx.ExecContext(ctx, `
			DELETE FROM paragraphs
			WHERE chapter_id IN (SELECT id FROM chapters WHERE book_file_id = ?)
		`, bookFileID); err != nil {
			return fmt.Errorf("deleting paragraphs by book_file_id: %w", err)
		}
		if _, err := tx.ExecContext(ctx, `
			DELETE FROM chapters WHERE book_file_id = ?
		`, bookFileID); err != nil {
			return fmt.Errorf("deleting chapters by book_file_id: %w", err)
		}
		return nil
	})
}

func (r *BunStorageEngine) ReconcileBookFiles(ctx context.Context, bookID string, discovered []*BookFile) ([]*BookFile, error) {
	existing, err := r.GetBookFilesByBookID(ctx, bookID)
	if err != nil {
		return nil, fmt.Errorf("loading existing book files: %w", err)
	}
	existingByPath := make(map[string]*BookFile, len(existing))
	for _, ef := range existing {
		existingByPath[ef.FilePath] = ef
	}

	seenPaths := make(map[string]bool, len(discovered))
	now := time.Now().UTC()
	result := make([]*BookFile, 0, len(discovered))

	err = r.db.RunInTx(ctx, nil, func(ctx context.Context, tx bun.Tx) error {
		for _, df := range discovered {
			if df == nil {
				continue
			}
			df.BookID = bookID
			seenPaths[df.FilePath] = true

			if ef, ok := existingByPath[df.FilePath]; ok {
				df.ID = ef.ID
				df.CreatedAt = ef.CreatedAt
				sameSize := (ef.FileSizeBytes == nil && df.FileSizeBytes == nil) ||
					(ef.FileSizeBytes != nil && df.FileSizeBytes != nil && *ef.FileSizeBytes == *df.FileSizeBytes)
				sameMod := (ef.FileModifiedAt == nil && df.FileModifiedAt == nil) ||
					(ef.FileModifiedAt != nil && df.FileModifiedAt != nil && ef.FileModifiedAt.Unix() == df.FileModifiedAt.Unix())
				if sameSize && sameMod {
					if df.PageCount == nil {
						df.PageCount = ef.PageCount
					}
					if df.TextLayerStatus == nil {
						df.TextLayerStatus = ef.TextLayerStatus
					}
				}
				if _, err := tx.NewUpdate().Model(df).WherePK().Exec(ctx); err != nil {
					return fmt.Errorf("updating reconciled book_file %s: %w", df.ID, err)
				}
				result = append(result, df)
				continue
			}

			if df.ID == "" {
				df.ID = ulid.New()
			}
			if df.CreatedAt.IsZero() {
				df.CreatedAt = now
			}
			if _, err := tx.NewInsert().Model(df).Exec(ctx); err != nil {
				return fmt.Errorf("inserting reconciled book_file %s: %w", df.FilePath, err)
			}
			result = append(result, df)
		}

		for _, ef := range existing {
			if seenPaths[ef.FilePath] {
				continue
			}
			if _, err := tx.ExecContext(ctx, `
				DELETE FROM vec_paragraphs
				WHERE paragraph_id IN (
					SELECT p.id FROM paragraphs p
					JOIN chapters c ON p.chapter_id = c.id
					WHERE c.book_file_id = ?
				)
			`, ef.ID); err != nil {
				return fmt.Errorf("cleaning vec_paragraphs for removed book_file %s: %w", ef.ID, err)
			}
			if _, err := tx.NewDelete().Model((*BookFile)(nil)).Where("id = ?", ef.ID).Exec(ctx); err != nil {
				return fmt.Errorf("deleting removed book_file %s: %w", ef.ID, err)
			}
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return result, nil
}

func (r *BunStorageEngine) UpdateBookFilePDFMetadata(ctx context.Context, fileID string, pageCount int, textLayerStatus string) error {
	var tls *string
	if strings.TrimSpace(textLayerStatus) != "" {
		s := strings.TrimSpace(textLayerStatus)
		tls = &s
	}
	res, err := r.db.NewUpdate().
		Model((*BookFile)(nil)).
		Set("page_count = ?", pageCount).
		Set("text_layer_status = ?", tls).
		Where("id = ?", fileID).
		Exec(ctx)
	if err != nil {
		return fmt.Errorf("updating book file pdf metadata: %w", err)
	}
	n, _ := res.RowsAffected()
	if n == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *BunStorageEngine) ReparentBookFiles(ctx context.Context, fromBookID, toBookID string) error {
	fromFiles, err := r.GetBookFilesByBookID(ctx, fromBookID)
	if err != nil {
		return fmt.Errorf("loading source book_files: %w", err)
	}
	toFiles, err := r.GetBookFilesByBookID(ctx, toBookID)
	if err != nil {
		return fmt.Errorf("loading target book_files: %w", err)
	}

	toByPath := make(map[string]*BookFile, len(toFiles))
	var targetPrimaryPDF *BookFile
	for _, tf := range toFiles {
		toByPath[tf.FilePath] = tf
		if tf.FileType == "pdf" && targetPrimaryPDF == nil {
			targetPrimaryPDF = tf
		}
	}

	return r.db.RunInTx(ctx, nil, func(ctx context.Context, tx bun.Tx) error {
		for _, ff := range fromFiles {
			var collisionTarget *BookFile
			if existing, ok := toByPath[ff.FilePath]; ok {
				collisionTarget = existing
			} else if ff.FileType == "pdf" && targetPrimaryPDF != nil {
				collisionTarget = targetPrimaryPDF
			}

			if collisionTarget != nil {
				if _, err := tx.ExecContext(ctx, "UPDATE highlights SET book_file_id = ? WHERE book_file_id = ?", collisionTarget.ID, ff.ID); err != nil {
					return fmt.Errorf("remapping highlights book_file_id: %w", err)
				}
				if _, err := tx.ExecContext(ctx, "UPDATE bookmarks SET book_file_id = ? WHERE book_file_id = ?", collisionTarget.ID, ff.ID); err != nil {
					return fmt.Errorf("remapping bookmarks book_file_id: %w", err)
				}
				if _, err := tx.ExecContext(ctx, "UPDATE reading_progress SET file_id = ? WHERE file_id = ?", collisionTarget.ID, ff.ID); err != nil {
					return fmt.Errorf("remapping reading_progress file_id: %w", err)
				}
				if _, err := tx.ExecContext(ctx, `
					DELETE FROM vec_paragraphs
					WHERE paragraph_id IN (
						SELECT p.id FROM paragraphs p
						JOIN chapters c ON p.chapter_id = c.id
						WHERE c.book_file_id = ?
					)
				`, ff.ID); err != nil {
					return fmt.Errorf("cleaning duplicate book_file vec_paragraphs: %w", err)
				}
				if _, err := tx.ExecContext(ctx, "DELETE FROM chapters WHERE book_file_id = ?", ff.ID); err != nil {
					return fmt.Errorf("deleting duplicate book_file chapters: %w", err)
				}
				if _, err := tx.ExecContext(ctx, "DELETE FROM book_files WHERE id = ?", ff.ID); err != nil {
					return fmt.Errorf("deleting duplicate book_file: %w", err)
				}
				continue
			}

			if _, err := tx.ExecContext(ctx, "UPDATE book_files SET book_id = ? WHERE id = ?", toBookID, ff.ID); err != nil {
				return fmt.Errorf("reparenting book_file %s: %w", ff.ID, err)
			}
			if _, err := tx.ExecContext(ctx, "UPDATE chapters SET book_id = ? WHERE book_file_id = ?", toBookID, ff.ID); err != nil {
				return fmt.Errorf("reparenting chapters for book_file %s: %w", ff.ID, err)
			}
			if _, err := tx.ExecContext(ctx, "UPDATE paragraphs SET book_id = ? WHERE chapter_id IN (SELECT id FROM chapters WHERE book_file_id = ?)", toBookID, ff.ID); err != nil {
				return fmt.Errorf("reparenting paragraphs for book_file %s: %w", ff.ID, err)
			}
		}
		return nil
	})
}

func (r *BunStorageEngine) DeleteExpiredStagedUploadJobs(ctx context.Context, olderThan time.Time) ([]*UploadJob, error) {
	var expired []*UploadJob
	err := r.db.NewSelect().Model(&expired).
		Where("status = 'staged' AND created_at < ?", olderThan.UTC()).
		Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("querying expired staged upload jobs: %w", err)
	}
	if len(expired) == 0 {
		return []*UploadJob{}, nil
	}
	if _, err := r.db.NewDelete().Model((*UploadJob)(nil)).
		Where("status = 'staged' AND created_at < ?", olderThan.UTC()).
		Exec(ctx); err != nil {
		return nil, fmt.Errorf("deleting expired staged upload jobs: %w", err)
	}
	return expired, nil
}

func (r *BunStorageEngine) UpsertReadingProgress(ctx context.Context, progress *ReadingProgress) error {
	if progress.ID == "" {
		progress.ID = ulid.New()
	}
	if progress.Format == "" {
		progress.Format = "epub"
	}
	progress.UpdatedAt = time.Now().UTC()

	q := r.db.NewInsert().Model(progress)
	if r.isPG() {
		q = q.On("CONFLICT (book_id, user_id, format) DO UPDATE SET file_id = EXCLUDED.file_id, chapter_index = EXCLUDED.chapter_index, page_number = EXCLUDED.page_number, total_pages = EXCLUDED.total_pages, progress = EXCLUDED.progress, updated_at = EXCLUDED.updated_at")
	} else {
		q = q.On("CONFLICT (book_id, user_id, format) DO UPDATE SET file_id = excluded.file_id, chapter_index = excluded.chapter_index, page_number = excluded.page_number, total_pages = excluded.total_pages, progress = excluded.progress, updated_at = excluded.updated_at")
	}
	if _, err := q.Exec(ctx); err != nil {
		return fmt.Errorf("upserting reading progress: %w", err)
	}
	return nil
}

func (r *BunStorageEngine) GetReadingProgress(ctx context.Context, userID, bookID string) ([]*ReadingProgress, error) {
	var out []*ReadingProgress
	err := r.db.NewSelect().Model(&out).
		Where("user_id = ? AND book_id = ?", userID, bookID).
		Order("updated_at DESC").
		Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("querying reading progress: %w", err)
	}
	if out == nil {
		out = []*ReadingProgress{}
	}
	return out, nil
}

func (r *BunStorageEngine) GetReadingProgressBatch(ctx context.Context, userID string, bookIDs []string) (map[string][]*ReadingProgress, error) {
	result := make(map[string][]*ReadingProgress)
	cleanIDs := nonEmptyStrings(bookIDs)
	if len(cleanIDs) == 0 {
		return result, nil
	}
	var rows []*ReadingProgress
	err := r.db.NewSelect().Model(&rows).
		Where("user_id = ? AND book_id IN (?)", userID, bun.In(cleanIDs)).
		Order("updated_at DESC").
		Scan(ctx)
	if err != nil {
		return nil, fmt.Errorf("querying reading progress batch: %w", err)
	}
	for _, rp := range rows {
		result[rp.BookID] = append(result[rp.BookID], rp)
	}
	return result, nil
}

func (r *BunStorageEngine) TransferReadingProgress(ctx context.Context, fromBookID, toBookID string) error {
	var source []*ReadingProgress
	if err := r.db.NewSelect().Model(&source).Where("book_id = ?", fromBookID).Scan(ctx); err != nil {
		return fmt.Errorf("querying source reading progress: %w", err)
	}
	for _, rp := range source {
		cp := *rp
		cp.ID = ulid.New()
		cp.BookID = toBookID
		q := r.db.NewInsert().Model(&cp)
		if r.isPG() {
			q = q.On("CONFLICT (book_id, user_id, format) DO UPDATE SET file_id = CASE WHEN EXCLUDED.updated_at > reading_progress.updated_at THEN EXCLUDED.file_id ELSE reading_progress.file_id END, chapter_index = CASE WHEN EXCLUDED.updated_at > reading_progress.updated_at THEN EXCLUDED.chapter_index ELSE reading_progress.chapter_index END, page_number = CASE WHEN EXCLUDED.updated_at > reading_progress.updated_at THEN EXCLUDED.page_number ELSE reading_progress.page_number END, total_pages = CASE WHEN EXCLUDED.updated_at > reading_progress.updated_at THEN EXCLUDED.total_pages ELSE reading_progress.total_pages END, progress = CASE WHEN EXCLUDED.updated_at > reading_progress.updated_at THEN EXCLUDED.progress ELSE reading_progress.progress END, updated_at = GREATEST(EXCLUDED.updated_at, reading_progress.updated_at)")
		} else {
			q = q.On("CONFLICT (book_id, user_id, format) DO UPDATE SET file_id = CASE WHEN excluded.updated_at > reading_progress.updated_at THEN excluded.file_id ELSE reading_progress.file_id END, chapter_index = CASE WHEN excluded.updated_at > reading_progress.updated_at THEN excluded.chapter_index ELSE reading_progress.chapter_index END, page_number = CASE WHEN excluded.updated_at > reading_progress.updated_at THEN excluded.page_number ELSE reading_progress.page_number END, total_pages = CASE WHEN excluded.updated_at > reading_progress.updated_at THEN excluded.total_pages ELSE reading_progress.total_pages END, progress = CASE WHEN excluded.updated_at > reading_progress.updated_at THEN excluded.progress ELSE reading_progress.progress END, updated_at = CASE WHEN excluded.updated_at > reading_progress.updated_at THEN excluded.updated_at ELSE reading_progress.updated_at END")
		}
		if _, err := q.Exec(ctx); err != nil {
			return fmt.Errorf("transferring reading progress: %w", err)
		}
	}
	if _, err := r.db.NewDelete().Model((*ReadingProgress)(nil)).Where("book_id = ?", fromBookID).Exec(ctx); err != nil {
		return fmt.Errorf("cleaning transferred reading progress: %w", err)
	}
	return nil
}






