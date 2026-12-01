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
	"github.com/google/uuid"
	"github.com/shelfd/shelfd/internal/epub"
	"github.com/shelfd/shelfd/internal/ulid"
)

var (
	// ErrNotFound indicates the requested entity was not found.
	ErrNotFound = errors.New("record not found")
)

// SQLiteStorageEngine implements StorageEngine backed by SQLite + sqlite-vec.
type SQLiteStorageEngine struct {
	db *sql.DB
}

// NewSQLiteStorageEngine creates a new repository backed by an active SQLite database.
func NewSQLiteStorageEngine(db *sql.DB) *SQLiteStorageEngine {
	return &SQLiteStorageEngine{db: db}
}

// Close closes the underlying database connection.
func (r *SQLiteStorageEngine) Close() error {
	return r.db.Close()
}

// --- Books ---

func (r *SQLiteStorageEngine) CreateBook(ctx context.Context, b *Book) error {
	if b.ID == "" {
		b.ID = uuid.NewString()
	}
	if b.CreatedAt.IsZero() {
		b.CreatedAt = time.Now().UTC()
	}

	if b.BookType == "" {
		b.BookType = "ebook"
	}
	if b.Layout == "" {
		b.Layout = "reflowable"
	}
	if b.RenditionSpread == "" {
		b.RenditionSpread = "auto"
	}
	if b.RenditionOrientation == "" {
		b.RenditionOrientation = "auto"
	}
	if b.PageProgressionDirection == "" {
		b.PageProgressionDirection = "ltr"
	}

	query := `
		INSERT INTO books (id, title, description, language, publisher, identifier, file_path, cover_path, file_size_bytes, file_modified_at, published_date, layout, rendition_spread, rendition_orientation, page_progression_direction, book_type, duration_seconds, created_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
	`
	_, err := r.db.ExecContext(ctx, query,
		b.ID, b.Title, b.Description, b.Language, b.Publisher, b.Identifier,
		b.FilePath, b.CoverPath, b.FileSizeBytes, b.FileModifiedAt, b.PublishedDate,
		b.Layout, b.RenditionSpread, b.RenditionOrientation, b.PageProgressionDirection,
		b.BookType, b.DurationSeconds, b.CreatedAt,
	)
	if err != nil {
		return fmt.Errorf("creating book: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) GetBookByID(ctx context.Context, id string) (*Book, error) {
	query := `
		SELECT id, title, description, language, publisher, identifier, file_path, cover_path, file_size_bytes, file_modified_at, published_date, layout, rendition_spread, rendition_orientation, page_progression_direction, book_type, duration_seconds, created_at
		FROM books WHERE id = ?
	`
	b := &Book{}
	var fileModAt sql.NullTime
	err := r.db.QueryRowContext(ctx, query, id).Scan(
		&b.ID, &b.Title, &b.Description, &b.Language, &b.Publisher, &b.Identifier,
		&b.FilePath, &b.CoverPath, &b.FileSizeBytes, &fileModAt, &b.PublishedDate,
		&b.Layout, &b.RenditionSpread, &b.RenditionOrientation, &b.PageProgressionDirection,
		&b.BookType, &b.DurationSeconds, &b.CreatedAt,
	)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("querying book by id: %w", err)
	}
	if fileModAt.Valid {
		b.FileModifiedAt = &fileModAt.Time
	}
	return b, nil
}

func (r *SQLiteStorageEngine) GetBookByFilePath(ctx context.Context, filePath string) (*Book, error) {
	query := `
		SELECT id, title, description, language, publisher, identifier, file_path, cover_path, file_size_bytes, file_modified_at, published_date, layout, rendition_spread, rendition_orientation, page_progression_direction, book_type, duration_seconds, created_at
		FROM books WHERE file_path = ?
	`
	b := &Book{}
	var fileModAt sql.NullTime
	err := r.db.QueryRowContext(ctx, query, filePath).Scan(
		&b.ID, &b.Title, &b.Description, &b.Language, &b.Publisher, &b.Identifier,
		&b.FilePath, &b.CoverPath, &b.FileSizeBytes, &fileModAt, &b.PublishedDate,
		&b.Layout, &b.RenditionSpread, &b.RenditionOrientation, &b.PageProgressionDirection,
		&b.BookType, &b.DurationSeconds, &b.CreatedAt,
	)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("querying book by file path: %w", err)
	}
	if fileModAt.Valid {
		b.FileModifiedAt = &fileModAt.Time
	}
	return b, nil
}

func (r *SQLiteStorageEngine) GetBookByDirectory(ctx context.Context, dirRelPath string) (*Book, error) {
	if dirRelPath == "" || dirRelPath == "." {
		return nil, ErrNotFound
	}
	dirSlash := filepath.ToSlash(dirRelPath)
	dirSlashPrefix := dirSlash + "/%"
	dirBackslashPrefix := filepath.FromSlash(dirSlash) + "\\%"

	query := `
		SELECT b.id, b.title, b.description, b.language, b.publisher, b.identifier, b.file_path, b.cover_path, b.file_size_bytes, b.file_modified_at, b.published_date, b.layout, b.rendition_spread, b.rendition_orientation, b.page_progression_direction, b.book_type, b.duration_seconds, b.created_at
		FROM books b
		WHERE b.file_path LIKE ? OR b.file_path LIKE ?
		ORDER BY CASE
			WHEN LOWER(b.file_path) LIKE '%.epub' THEN 0
			WHEN b.book_type = 'audiobook' THEN 1
			WHEN LOWER(b.file_path) LIKE '%.pdf' THEN 2
			ELSE 3
		END, b.created_at ASC
		LIMIT 1
	`
	b := &Book{}
	var fileModAt sql.NullTime
	err := r.db.QueryRowContext(ctx, query, dirSlashPrefix, dirBackslashPrefix).Scan(
		&b.ID, &b.Title, &b.Description, &b.Language, &b.Publisher, &b.Identifier,
		&b.FilePath, &b.CoverPath, &b.FileSizeBytes, &fileModAt, &b.PublishedDate,
		&b.Layout, &b.RenditionSpread, &b.RenditionOrientation, &b.PageProgressionDirection,
		&b.BookType, &b.DurationSeconds, &b.CreatedAt,
	)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("querying book by directory: %w", err)
	}
	if fileModAt.Valid {
		b.FileModifiedAt = &fileModAt.Time
	}
	return b, nil
}

func (r *SQLiteStorageEngine) UpdateBook(ctx context.Context, b *Book) error {
	if b.BookType == "" {
		b.BookType = "ebook"
	}
	if b.Layout == "" {
		b.Layout = "reflowable"
	}
	if b.RenditionSpread == "" {
		b.RenditionSpread = "auto"
	}
	if b.RenditionOrientation == "" {
		b.RenditionOrientation = "auto"
	}
	if b.PageProgressionDirection == "" {
		b.PageProgressionDirection = "ltr"
	}

	query := `
		UPDATE books
		SET title = ?, description = ?, language = ?, publisher = ?, identifier = ?,
		    file_path = ?, cover_path = ?, file_size_bytes = ?, file_modified_at = ?, published_date = ?,
		    layout = ?, rendition_spread = ?, rendition_orientation = ?, page_progression_direction = ?,
		    book_type = ?, duration_seconds = ?
		WHERE id = ?
	`
	res, err := r.db.ExecContext(ctx, query,
		b.Title, b.Description, b.Language, b.Publisher, b.Identifier,
		b.FilePath, b.CoverPath, b.FileSizeBytes, b.FileModifiedAt, b.PublishedDate,
		b.Layout, b.RenditionSpread, b.RenditionOrientation, b.PageProgressionDirection,
		b.BookType, b.DurationSeconds, b.ID,
	)
	if err != nil {
		return fmt.Errorf("updating book: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking update result: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *SQLiteStorageEngine) DeleteBook(ctx context.Context, id string) error {
	res, err := r.db.ExecContext(ctx, "DELETE FROM books WHERE id = ?", id)
	if err != nil {
		return fmt.Errorf("deleting book: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking delete result: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *SQLiteStorageEngine) ListBooks(ctx context.Context, filter BookFilter) ([]*Book, error) {
	var conditions []string
	var args []interface{}
	var joins string

	if filter.SeriesID != nil {
		joins = " JOIN book_series bs ON bs.book_id = b.id AND bs.series_id = ?"
		args = append(args, *filter.SeriesID)
	}
	if filter.AuthorID != nil {
		conditions = append(conditions, "b.id IN (SELECT book_id FROM book_authors WHERE author_id = ?)")
		args = append(args, *filter.AuthorID)
	}
	if filter.AuthorName != nil && strings.TrimSpace(*filter.AuthorName) != "" {
		conditions = append(conditions, "b.id IN (SELECT ba.book_id FROM book_authors ba JOIN authors a ON a.id = ba.author_id WHERE LOWER(a.name) LIKE ?)")
		args = append(args, "%"+strings.ToLower(strings.TrimSpace(*filter.AuthorName))+"%")
	}
	if filter.GenreID != nil {
		conditions = append(conditions, "b.id IN (SELECT book_id FROM book_genres WHERE genre_id = ?)")
		args = append(args, *filter.GenreID)
	}
	if filter.GenreName != nil && strings.TrimSpace(*filter.GenreName) != "" {
		conditions = append(conditions, "b.id IN (SELECT bg.book_id FROM book_genres bg JOIN genres g ON g.id = bg.genre_id WHERE LOWER(g.name) LIKE ?)")
		args = append(args, "%"+strings.ToLower(strings.TrimSpace(*filter.GenreName))+"%")
	}
	if filter.TopicID != nil {
		conditions = append(conditions, "b.id IN (SELECT book_id FROM book_topics WHERE topic_id = ?)")
		args = append(args, *filter.TopicID)
	}
	if filter.TopicName != nil && strings.TrimSpace(*filter.TopicName) != "" {
		conditions = append(conditions, "b.id IN (SELECT bt.book_id FROM book_topics bt JOIN topics t ON t.id = bt.topic_id WHERE LOWER(t.name) LIKE ?)")
		args = append(args, "%"+strings.ToLower(strings.TrimSpace(*filter.TopicName))+"%")
	}
	if filter.Title != nil && strings.TrimSpace(*filter.Title) != "" {
		conditions = append(conditions, "LOWER(b.title) LIKE ?")
		args = append(args, "%"+strings.ToLower(strings.TrimSpace(*filter.Title))+"%")
	}
	if filter.ISBN != nil && strings.TrimSpace(*filter.ISBN) != "" {
		clean := CleanISBNTerm(*filter.ISBN)
		term := "%" + clean + "%"
		conditions = append(conditions, "(LOWER(b.identifier) LIKE ? OR REPLACE(REPLACE(LOWER(b.identifier), '-', ''), ' ', '') LIKE ?)")
		args = append(args, term, term)
	}
	if filter.Search != nil && strings.TrimSpace(*filter.Search) != "" {
		term := "%" + strings.ToLower(strings.TrimSpace(*filter.Search)) + "%"
		clean := CleanISBNTerm(*filter.Search)
		if clean != "" && clean != strings.ToLower(strings.TrimSpace(*filter.Search)) {
			cleanTerm := "%" + clean + "%"
			conditions = append(conditions, "(LOWER(b.title) LIKE ? OR LOWER(b.description) LIKE ? OR LOWER(b.identifier) LIKE ? OR REPLACE(REPLACE(LOWER(b.identifier), '-', ''), ' ', '') LIKE ?)")
			args = append(args, term, term, term, cleanTerm)
		} else {
			conditions = append(conditions, "(LOWER(b.title) LIKE ? OR LOWER(b.description) LIKE ? OR LOWER(b.identifier) LIKE ?)")
			args = append(args, term, term, term)
		}
	}

	query := `
		SELECT b.id, b.title, b.description, b.language, b.publisher, b.identifier, b.file_path, b.cover_path, b.file_size_bytes, b.file_modified_at, b.published_date, b.layout, b.rendition_spread, b.rendition_orientation, b.page_progression_direction, b.book_type, b.duration_seconds, b.created_at
		FROM books b
	` + joins
	if len(conditions) > 0 {
		query += " WHERE " + strings.Join(conditions, " AND ")
	}

	if filter.SeriesID != nil {
		query += " ORDER BY CASE WHEN bs.sequence_number IS NULL THEN 1 ELSE 0 END ASC, bs.sequence_number ASC, LOWER(b.title) ASC"
	} else if filter.SortBy == "created_at" && strings.ToLower(filter.SortOrder) == "desc" {
		query += " ORDER BY b.created_at DESC"
	} else {
		query += " ORDER BY LOWER(b.title) ASC, b.created_at DESC"
	}

	limit := filter.Limit
	if limit <= 0 {
		limit = 50
	}
	query += " LIMIT ?"
	args = append(args, limit)

	if filter.Offset > 0 {
		query += " OFFSET ?"
		args = append(args, filter.Offset)
	}

	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("listing books: %w", err)
	}
	defer rows.Close()

	var books []*Book
	for rows.Next() {
		b := &Book{}
		var fileModAt sql.NullTime
		err := rows.Scan(
			&b.ID, &b.Title, &b.Description, &b.Language, &b.Publisher, &b.Identifier,
			&b.FilePath, &b.CoverPath, &b.FileSizeBytes, &fileModAt, &b.PublishedDate,
			&b.Layout, &b.RenditionSpread, &b.RenditionOrientation, &b.PageProgressionDirection,
			&b.BookType, &b.DurationSeconds, &b.CreatedAt,
		)
		if err != nil {
			return nil, fmt.Errorf("scanning book row: %w", err)
		}
		if fileModAt.Valid {
			b.FileModifiedAt = &fileModAt.Time
		}
		books = append(books, b)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterating book rows: %w", err)
	}
	return books, nil
}

// --- Authors ---

func (r *SQLiteStorageEngine) UpsertAuthor(ctx context.Context, name string) (*Author, error) {
	cleanName := NormalizeAuthorName(name)
	if cleanName == "" {
		return nil, fmt.Errorf("author name cannot be empty")
	}

	// 1. Direct case-insensitive match
	a := &Author{}
	var photoURL sql.NullString
	err := r.db.QueryRowContext(ctx, "SELECT id, name, photo_url, created_at FROM authors WHERE name = ? COLLATE NOCASE", cleanName).Scan(&a.ID, &a.Name, &photoURL, &a.CreatedAt)
	if err == nil {
		if photoURL.Valid {
			a.PhotoURL = &photoURL.String
		}
		return a, nil
	}

	// 2. Lookup key match for existing variations (e.g. "J.R.R. Tolkien" vs "J. R. R. Tolkien")
	lookupKey := AuthorLookupKey(cleanName)
	authors, listErr := r.ListAuthors(ctx)
	if listErr == nil {
		for _, existing := range authors {
			if AuthorLookupKey(existing.Name) == lookupKey {
				return existing, nil
			}
		}
	}

	// 3. Insert new canonical author
	query := `
		INSERT INTO authors (id, name, created_at)
		VALUES (?, ?, CURRENT_TIMESTAMP)
		ON CONFLICT(name) DO UPDATE SET name = excluded.name
		RETURNING id, name, created_at
	`
	err = r.db.QueryRowContext(ctx, query, uuid.NewString(), cleanName).Scan(&a.ID, &a.Name, &a.CreatedAt)
	if err != nil {
		return nil, fmt.Errorf("upserting author: %w", err)
	}
	return a, nil
}

func (r *SQLiteStorageEngine) GetAuthorByID(ctx context.Context, id string) (*Author, error) {
	a := &Author{}
	var photoURL sql.NullString
	err := r.db.QueryRowContext(ctx, "SELECT id, name, photo_url, created_at FROM authors WHERE id = ?", id).Scan(&a.ID, &a.Name, &photoURL, &a.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("querying author by id: %w", err)
	}
	if photoURL.Valid {
		a.PhotoURL = &photoURL.String
	}
	return a, nil
}

func (r *SQLiteStorageEngine) GetAuthorByName(ctx context.Context, name string) (*Author, error) {
	cleanName := strings.TrimSpace(name)
	if cleanName == "" {
		return nil, ErrNotFound
	}
	a := &Author{}
	var photoURL sql.NullString
	err := r.db.QueryRowContext(ctx, "SELECT id, name, photo_url, created_at FROM authors WHERE name = ? COLLATE NOCASE", cleanName).Scan(&a.ID, &a.Name, &photoURL, &a.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		err = r.db.QueryRowContext(ctx, "SELECT id, name, photo_url, created_at FROM authors WHERE name LIKE ? ORDER BY LENGTH(name) ASC LIMIT 1", "%"+cleanName+"%").Scan(&a.ID, &a.Name, &photoURL, &a.CreatedAt)
	}
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("querying author by name: %w", err)
	}
	if photoURL.Valid {
		a.PhotoURL = &photoURL.String
	}
	return a, nil
}

func (r *SQLiteStorageEngine) ListAuthors(ctx context.Context) ([]*Author, error) {
	query := `
		SELECT a.id, a.name, a.photo_url, a.created_at, COUNT(ba.book_id) AS book_count
		FROM authors a
		LEFT JOIN book_authors ba ON ba.author_id = a.id
		GROUP BY a.id, a.name, a.photo_url, a.created_at
		ORDER BY a.name COLLATE NOCASE ASC
	`
	rows, err := r.db.QueryContext(ctx, query)
	if err != nil {
		return nil, fmt.Errorf("listing authors: %w", err)
	}
	defer rows.Close()

	var authors []*Author
	for rows.Next() {
		a := &Author{}
		var photoURL sql.NullString
		if err := rows.Scan(&a.ID, &a.Name, &photoURL, &a.CreatedAt, &a.BookCount); err != nil {
			return nil, fmt.Errorf("scanning author: %w", err)
		}
		if photoURL.Valid {
			a.PhotoURL = &photoURL.String
		}
		authors = append(authors, a)
	}
	return authors, rows.Err()
}

// --- Genres ---

func (r *SQLiteStorageEngine) UpsertGenre(ctx context.Context, name string) (*Genre, error) {
	trimmed := strings.TrimSpace(name)
	if trimmed == "" {
		return nil, fmt.Errorf("genre name cannot be empty")
	}

	query := `
		INSERT INTO genres (id, name, created_at)
		VALUES (?, ?, CURRENT_TIMESTAMP)
		ON CONFLICT(name) DO UPDATE SET name = excluded.name
		RETURNING id, name, created_at
	`
	g := &Genre{}
	err := r.db.QueryRowContext(ctx, query, uuid.NewString(), trimmed).Scan(&g.ID, &g.Name, &g.CreatedAt)
	if err != nil {
		return nil, fmt.Errorf("upserting genre: %w", err)
	}
	return g, nil
}

func (r *SQLiteStorageEngine) GetGenreByID(ctx context.Context, id string) (*Genre, error) {
	g := &Genre{}
	err := r.db.QueryRowContext(ctx, "SELECT id, name, created_at FROM genres WHERE id = ?", id).Scan(&g.ID, &g.Name, &g.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("querying genre by id: %w", err)
	}
	return g, nil
}

func (r *SQLiteStorageEngine) GetGenreByName(ctx context.Context, name string) (*Genre, error) {
	cleanName := strings.TrimSpace(name)
	if cleanName == "" {
		return nil, ErrNotFound
	}
	g := &Genre{}
	err := r.db.QueryRowContext(ctx, "SELECT id, name, created_at FROM genres WHERE name = ? COLLATE NOCASE", cleanName).Scan(&g.ID, &g.Name, &g.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		err = r.db.QueryRowContext(ctx, "SELECT id, name, created_at FROM genres WHERE name LIKE ? ORDER BY LENGTH(name) ASC LIMIT 1", "%"+cleanName+"%").Scan(&g.ID, &g.Name, &g.CreatedAt)
	}
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("querying genre by name: %w", err)
	}
	return g, nil
}

func (r *SQLiteStorageEngine) ListGenres(ctx context.Context) ([]*Genre, error) {
	query := `
		SELECT g.id, g.name, g.created_at, COUNT(bg.book_id) AS book_count
		FROM genres g
		LEFT JOIN book_genres bg ON bg.genre_id = g.id
		GROUP BY g.id, g.name, g.created_at
		ORDER BY g.name COLLATE NOCASE ASC
	`
	rows, err := r.db.QueryContext(ctx, query)
	if err != nil {
		return nil, fmt.Errorf("listing genres: %w", err)
	}
	defer rows.Close()

	var genres []*Genre
	for rows.Next() {
		g := &Genre{}
		if err := rows.Scan(&g.ID, &g.Name, &g.CreatedAt, &g.BookCount); err != nil {
			return nil, fmt.Errorf("scanning genre: %w", err)
		}
		genres = append(genres, g)
	}
	return genres, rows.Err()
}

// --- Topics ---

func (r *SQLiteStorageEngine) UpsertTopic(ctx context.Context, name string) (*Topic, error) {
	trimmed := strings.TrimSpace(name)
	if trimmed == "" {
		return nil, fmt.Errorf("topic name cannot be empty")
	}

	query := `
		INSERT INTO topics (id, name, created_at)
		VALUES (?, ?, CURRENT_TIMESTAMP)
		ON CONFLICT(name) DO UPDATE SET name = excluded.name
		RETURNING id, name, created_at
	`
	t := &Topic{}
	err := r.db.QueryRowContext(ctx, query, uuid.NewString(), trimmed).Scan(&t.ID, &t.Name, &t.CreatedAt)
	if err != nil {
		return nil, fmt.Errorf("upserting topic: %w", err)
	}
	return t, nil
}

func (r *SQLiteStorageEngine) GetTopicByID(ctx context.Context, id string) (*Topic, error) {
	t := &Topic{}
	err := r.db.QueryRowContext(ctx, "SELECT id, name, created_at FROM topics WHERE id = ?", id).Scan(&t.ID, &t.Name, &t.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("querying topic by id: %w", err)
	}
	return t, nil
}

func (r *SQLiteStorageEngine) GetTopicByName(ctx context.Context, name string) (*Topic, error) {
	cleanName := strings.TrimSpace(name)
	if cleanName == "" {
		return nil, ErrNotFound
	}
	t := &Topic{}
	err := r.db.QueryRowContext(ctx, "SELECT id, name, created_at FROM topics WHERE name = ? COLLATE NOCASE", cleanName).Scan(&t.ID, &t.Name, &t.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		err = r.db.QueryRowContext(ctx, "SELECT id, name, created_at FROM topics WHERE name LIKE ? ORDER BY LENGTH(name) ASC LIMIT 1", "%"+cleanName+"%").Scan(&t.ID, &t.Name, &t.CreatedAt)
	}
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("querying topic by name: %w", err)
	}
	return t, nil
}

func (r *SQLiteStorageEngine) ListTopics(ctx context.Context) ([]*Topic, error) {
	query := `
		SELECT t.id, t.name, t.created_at, COUNT(bt.book_id) AS book_count
		FROM topics t
		LEFT JOIN book_topics bt ON bt.topic_id = t.id
		GROUP BY t.id, t.name, t.created_at
		ORDER BY t.name COLLATE NOCASE ASC
	`
	rows, err := r.db.QueryContext(ctx, query)
	if err != nil {
		return nil, fmt.Errorf("listing topics: %w", err)
	}
	defer rows.Close()

	var topics []*Topic
	for rows.Next() {
		t := &Topic{}
		if err := rows.Scan(&t.ID, &t.Name, &t.CreatedAt, &t.BookCount); err != nil {
			return nil, fmt.Errorf("scanning topic: %w", err)
		}
		topics = append(topics, t)
	}
	return topics, rows.Err()
}

// --- Series ---

func (r *SQLiteStorageEngine) UpsertSeries(ctx context.Context, name string, description *string) (*Series, error) {
	trimmed := strings.TrimSpace(name)
	if trimmed == "" {
		return nil, fmt.Errorf("series name cannot be empty")
	}

	query := `
		INSERT INTO series (id, name, description, created_at)
		VALUES (?, ?, ?, CURRENT_TIMESTAMP)
		ON CONFLICT(name) DO UPDATE SET description = COALESCE(excluded.description, series.description)
		RETURNING id, name, description, created_at
	`
	s := &Series{}
	err := r.db.QueryRowContext(ctx, query, uuid.NewString(), trimmed, description).Scan(&s.ID, &s.Name, &s.Description, &s.CreatedAt)
	if err != nil {
		return nil, fmt.Errorf("upserting series: %w", err)
	}
	return s, nil
}

func (r *SQLiteStorageEngine) GetSeriesByID(ctx context.Context, id string) (*Series, error) {
	s := &Series{}
	err := r.db.QueryRowContext(ctx, "SELECT id, name, description, created_at FROM series WHERE id = ?", id).Scan(&s.ID, &s.Name, &s.Description, &s.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("querying series by id: %w", err)
	}
	return s, nil
}

func (r *SQLiteStorageEngine) GetSeriesByName(ctx context.Context, name string) (*Series, error) {
	cleanName := strings.TrimSpace(name)
	if cleanName == "" {
		return nil, ErrNotFound
	}
	s := &Series{}
	err := r.db.QueryRowContext(ctx, "SELECT id, name, description, created_at FROM series WHERE name = ? COLLATE NOCASE", cleanName).Scan(&s.ID, &s.Name, &s.Description, &s.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		err = r.db.QueryRowContext(ctx, "SELECT id, name, description, created_at FROM series WHERE name LIKE ? ORDER BY LENGTH(name) ASC LIMIT 1", "%"+cleanName+"%").Scan(&s.ID, &s.Name, &s.Description, &s.CreatedAt)
	}
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("querying series by name: %w", err)
	}
	return s, nil
}

func (r *SQLiteStorageEngine) ListSeries(ctx context.Context) ([]*Series, error) {
	query := `
		SELECT s.id, s.name, s.description, s.created_at, COUNT(bs.book_id) AS book_count, MIN(bs.book_id) AS cover_book_id
		FROM series s
		LEFT JOIN book_series bs ON bs.series_id = s.id
		GROUP BY s.id, s.name, s.description, s.created_at
		ORDER BY s.name COLLATE NOCASE ASC
	`
	rows, err := r.db.QueryContext(ctx, query)
	if err != nil {
		return nil, fmt.Errorf("listing series: %w", err)
	}
	defer rows.Close()

	var seriesList []*Series
	for rows.Next() {
		s := &Series{}
		var desc sql.NullString
		var coverBookID sql.NullString
		if err := rows.Scan(&s.ID, &s.Name, &desc, &s.CreatedAt, &s.BookCount, &coverBookID); err != nil {
			return nil, fmt.Errorf("scanning series: %w", err)
		}
		if desc.Valid {
			s.Description = &desc.String
		}
		if coverBookID.Valid {
			s.CoverBookID = &coverBookID.String
		}
		seriesList = append(seriesList, s)
	}
	return seriesList, rows.Err()
}

// --- Junction Links ---

func (r *SQLiteStorageEngine) LinkBookAuthor(ctx context.Context, bookID, authorID, role string) error {
	if role == "" {
		role = "author"
	}
	query := `
		INSERT INTO book_authors (book_id, author_id, role)
		VALUES (?, ?, ?)
		ON CONFLICT(book_id, author_id) DO UPDATE SET role = excluded.role
	`
	_, err := r.db.ExecContext(ctx, query, bookID, authorID, role)
	if err != nil {
		return fmt.Errorf("linking book to author: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) LinkBookGenre(ctx context.Context, bookID, genreID string) error {
	query := `
		INSERT INTO book_genres (book_id, genre_id)
		VALUES (?, ?)
		ON CONFLICT(book_id, genre_id) DO NOTHING
	`
	_, err := r.db.ExecContext(ctx, query, bookID, genreID)
	if err != nil {
		return fmt.Errorf("linking book to genre: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) LinkBookSeries(ctx context.Context, bookID, seriesID string, sequenceNumber *float64) error {
	query := `
		INSERT INTO book_series (book_id, series_id, sequence_number)
		VALUES (?, ?, ?)
		ON CONFLICT(book_id, series_id) DO UPDATE SET sequence_number = excluded.sequence_number
	`
	_, err := r.db.ExecContext(ctx, query, bookID, seriesID, sequenceNumber)
	if err != nil {
		return fmt.Errorf("linking book to series: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) GetBookAuthors(ctx context.Context, bookID string) ([]*Author, error) {
	query := `
		SELECT a.id, a.name, a.created_at
		FROM authors a
		JOIN book_authors ba ON a.id = ba.author_id
		WHERE ba.book_id = ?
		ORDER BY CASE WHEN LOWER(ba.role) = 'narrator' THEN 1 ELSE 0 END ASC, a.name COLLATE NOCASE ASC
	`
	rows, err := r.db.QueryContext(ctx, query, bookID)
	if err != nil {
		return nil, fmt.Errorf("getting book authors: %w", err)
	}
	defer rows.Close()

	var authors []*Author
	for rows.Next() {
		a := &Author{}
		if err := rows.Scan(&a.ID, &a.Name, &a.CreatedAt); err != nil {
			return nil, fmt.Errorf("scanning book author: %w", err)
		}
		authors = append(authors, a)
	}
	return authors, rows.Err()
}

func (r *SQLiteStorageEngine) GetBookGenres(ctx context.Context, bookID string) ([]*Genre, error) {
	query := `
		SELECT g.id, g.name, g.created_at
		FROM genres g
		JOIN book_genres bg ON g.id = bg.genre_id
		WHERE bg.book_id = ?
		ORDER BY g.name COLLATE NOCASE ASC
	`
	rows, err := r.db.QueryContext(ctx, query, bookID)
	if err != nil {
		return nil, fmt.Errorf("getting book genres: %w", err)
	}
	defer rows.Close()

	var genres []*Genre
	for rows.Next() {
		g := &Genre{}
		if err := rows.Scan(&g.ID, &g.Name, &g.CreatedAt); err != nil {
			return nil, fmt.Errorf("scanning book genre: %w", err)
		}
		genres = append(genres, g)
	}
	return genres, rows.Err()
}

func (r *SQLiteStorageEngine) UnlinkBookGenre(ctx context.Context, bookID, genreID string) error {
	_, err := r.db.ExecContext(ctx, "DELETE FROM book_genres WHERE book_id = ? AND genre_id = ?", bookID, genreID)
	if err != nil {
		return fmt.Errorf("unlinking book genre: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) LinkBookTopic(ctx context.Context, bookID, topicID string) error {
	query := `
		INSERT INTO book_topics (book_id, topic_id, created_at)
		VALUES (?, ?, CURRENT_TIMESTAMP)
		ON CONFLICT(book_id, topic_id) DO NOTHING
	`
	_, err := r.db.ExecContext(ctx, query, bookID, topicID)
	if err != nil {
		return fmt.Errorf("linking book topic: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) ClearBookAuthors(ctx context.Context, bookID string) error {
	_, err := r.db.ExecContext(ctx, "DELETE FROM book_authors WHERE book_id = ?", bookID)
	if err != nil {
		return fmt.Errorf("clearing book authors: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) ClearBookGenres(ctx context.Context, bookID string) error {
	_, err := r.db.ExecContext(ctx, "DELETE FROM book_genres WHERE book_id = ?", bookID)
	if err != nil {
		return fmt.Errorf("clearing book genres: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) ClearBookTopics(ctx context.Context, bookID string) error {
	_, err := r.db.ExecContext(ctx, "DELETE FROM book_topics WHERE book_id = ?", bookID)
	if err != nil {
		return fmt.Errorf("clearing book topics: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) ClearBookSeries(ctx context.Context, bookID string) error {
	_, err := r.db.ExecContext(ctx, "DELETE FROM book_series WHERE book_id = ?", bookID)
	if err != nil {
		return fmt.Errorf("clearing book series: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) UnlinkBookTopic(ctx context.Context, bookID, topicID string) error {
	_, err := r.db.ExecContext(ctx, "DELETE FROM book_topics WHERE book_id = ? AND topic_id = ?", bookID, topicID)
	if err != nil {
		return fmt.Errorf("unlinking book topic: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) GetBookTopics(ctx context.Context, bookID string) ([]*Topic, error) {
	query := `
		SELECT t.id, t.name, t.created_at
		FROM topics t
		JOIN book_topics bt ON bt.topic_id = t.id
		WHERE bt.book_id = ?
		ORDER BY t.name COLLATE NOCASE ASC
	`
	rows, err := r.db.QueryContext(ctx, query, bookID)
	if err != nil {
		return nil, fmt.Errorf("getting book topics: %w", err)
	}
	defer rows.Close()

	var topics []*Topic
	for rows.Next() {
		t := &Topic{}
		if err := rows.Scan(&t.ID, &t.Name, &t.CreatedAt); err != nil {
			return nil, fmt.Errorf("scanning book topic: %w", err)
		}
		topics = append(topics, t)
	}
	if topics == nil {
		topics = []*Topic{}
	}
	return topics, rows.Err()
}

func (r *SQLiteStorageEngine) PruneOrphanedGenres(ctx context.Context) (int, error) {
	res, err := r.db.ExecContext(ctx, "DELETE FROM genres WHERE id NOT IN (SELECT DISTINCT genre_id FROM book_genres)")
	if err != nil {
		return 0, fmt.Errorf("pruning orphaned genres: %w", err)
	}
	n, _ := res.RowsAffected()
	return int(n), nil
}

func (r *SQLiteStorageEngine) ReconcileAuthors(ctx context.Context) error {
	authors, err := r.ListAuthors(ctx)
	if err != nil {
		return fmt.Errorf("listing authors for reconciliation: %w", err)
	}

	// Group authors by normalized lookup key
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
			_, _ = r.db.ExecContext(ctx, "UPDATE authors SET name = ? WHERE id = ?", canonicalName, primary.ID)
			primary.Name = canonicalName
		}

		for _, secondary := range group {
			if secondary.ID == primary.ID {
				continue
			}

			rows, err := r.db.QueryContext(ctx, "SELECT book_id, role FROM book_authors WHERE author_id = ?", secondary.ID)
			if err == nil {
				type link struct{ bookID, role string }
				var links []link
				for rows.Next() {
					var l link
					if err := rows.Scan(&l.bookID, &l.role); err == nil {
						links = append(links, l)
					}
				}
				rows.Close()

				for _, l := range links {
					var count int
					_ = r.db.QueryRowContext(ctx, "SELECT COUNT(*) FROM book_authors WHERE book_id = ? AND author_id = ? AND role = ?", l.bookID, primary.ID, l.role).Scan(&count)
					if count > 0 {
						_, _ = r.db.ExecContext(ctx, "DELETE FROM book_authors WHERE book_id = ? AND author_id = ? AND role = ?", l.bookID, secondary.ID, l.role)
					} else {
						_, _ = r.db.ExecContext(ctx, "UPDATE book_authors SET author_id = ? WHERE book_id = ? AND author_id = ? AND role = ?", primary.ID, l.bookID, secondary.ID, l.role)
					}
				}
			}

			_, _ = r.db.ExecContext(ctx, "DELETE FROM authors WHERE id = ?", secondary.ID)
		}
	}

	_, _ = r.PruneOrphanedAuthors(ctx)
	return nil
}

func (r *SQLiteStorageEngine) PruneOrphanedAuthors(ctx context.Context) (int, error) {
	res, err := r.db.ExecContext(ctx, "DELETE FROM authors WHERE id NOT IN (SELECT DISTINCT author_id FROM book_authors) AND (photo_url IS NULL OR photo_url = '')")
	if err != nil {
		return 0, fmt.Errorf("pruning orphaned authors: %w", err)
	}
	n, _ := res.RowsAffected()
	return int(n), nil
}

func (r *SQLiteStorageEngine) GetBookSeries(ctx context.Context, bookID string) ([]*BookSeriesDetail, error) {
	query := `
		SELECT s.id, s.name, s.description, s.created_at, bs.sequence_number
		FROM series s
		JOIN book_series bs ON s.id = bs.series_id
		WHERE bs.book_id = ?
		ORDER BY bs.sequence_number ASC
	`
	rows, err := r.db.QueryContext(ctx, query, bookID)
	if err != nil {
		return nil, fmt.Errorf("getting book series: %w", err)
	}
	defer rows.Close()

	var seriesList []*BookSeriesDetail
	for rows.Next() {
		s := &BookSeriesDetail{}
		if err := rows.Scan(&s.ID, &s.Name, &s.Description, &s.CreatedAt, &s.SequenceNumber); err != nil {
			return nil, fmt.Errorf("scanning book series: %w", err)
		}
		seriesList = append(seriesList, s)
	}
	return seriesList, rows.Err()
}

// --- Chapters & Vectors ---

func (r *SQLiteStorageEngine) CreateChapter(ctx context.Context, c *Chapter) error {
	if c.ID == "" {
		c.ID = ulid.New()
	}
	if c.SourceFormat == "" {
		c.SourceFormat = "epub"
	}
	if c.CreatedAt.IsZero() {
		c.CreatedAt = time.Now().UTC()
	}

	query := `
		INSERT INTO chapters (id, book_id, book_file_id, source_format, chapter_index, title, summary, content_plain, href, page_width, page_height, page_spread, created_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
	`
	_, err := r.db.ExecContext(ctx, query,
		c.ID, c.BookID, c.BookFileID, c.SourceFormat, c.ChapterIndex, c.Title, c.Summary, c.ContentPlain,
		c.Href, c.PageWidth, c.PageHeight, c.PageSpread, c.CreatedAt,
	)
	if err != nil {
		return fmt.Errorf("creating chapter: %w", err)
	}
	return nil
}

func scanSQLiteChapter(scanner interface{ Scan(...any) error }) (*Chapter, error) {
	c := &Chapter{}
	var bookFileID, sourceFormat, href, pageSpread sql.NullString
	var pageWidth, pageHeight sql.NullInt64
	if err := scanner.Scan(
		&c.ID, &c.BookID, &bookFileID, &sourceFormat, &c.ChapterIndex, &c.Title, &c.Summary, &c.ContentPlain,
		&href, &pageWidth, &pageHeight, &pageSpread, &c.CreatedAt,
	); err != nil {
		return nil, err
	}
	if bookFileID.Valid {
		c.BookFileID = &bookFileID.String
	}
	if sourceFormat.Valid && sourceFormat.String != "" {
		c.SourceFormat = sourceFormat.String
	} else {
		c.SourceFormat = "epub"
	}
	if href.Valid {
		c.Href = &href.String
	}
	if pageWidth.Valid {
		w := int(pageWidth.Int64)
		c.PageWidth = &w
	}
	if pageHeight.Valid {
		h := int(pageHeight.Int64)
		c.PageHeight = &h
	}
	if pageSpread.Valid {
		c.PageSpread = &pageSpread.String
	}
	return c, nil
}

func (r *SQLiteStorageEngine) GetChaptersByBookID(ctx context.Context, bookID string) ([]*Chapter, error) {
	query := `
		SELECT id, book_id, book_file_id, source_format, chapter_index, title, summary, content_plain, href, page_width, page_height, page_spread, created_at
		FROM chapters
		WHERE book_id = ?
		ORDER BY chapter_index ASC
	`
	rows, err := r.db.QueryContext(ctx, query, bookID)
	if err != nil {
		return nil, fmt.Errorf("getting chapters by book id: %w", err)
	}
	defer rows.Close()

	var chapters []*Chapter
	for rows.Next() {
		c, err := scanSQLiteChapter(rows)
		if err != nil {
			return nil, fmt.Errorf("scanning chapter row: %w", err)
		}
		chapters = append(chapters, c)
	}
	return chapters, rows.Err()
}

func (r *SQLiteStorageEngine) GetChaptersByFormat(ctx context.Context, bookID string, sourceFormat string) ([]*Chapter, error) {
	query := `
		SELECT id, book_id, book_file_id, source_format, chapter_index, title, summary, content_plain, href, page_width, page_height, page_spread, created_at
		FROM chapters
		WHERE book_id = ? AND source_format = ?
		ORDER BY chapter_index ASC
	`
	rows, err := r.db.QueryContext(ctx, query, bookID, sourceFormat)
	if err != nil {
		return nil, fmt.Errorf("getting chapters by format: %w", err)
	}
	defer rows.Close()

	var chapters []*Chapter
	for rows.Next() {
		c, err := scanSQLiteChapter(rows)
		if err != nil {
			return nil, fmt.Errorf("scanning chapter row: %w", err)
		}
		chapters = append(chapters, c)
	}
	return chapters, rows.Err()
}

func (r *SQLiteStorageEngine) DeleteChaptersByFormat(ctx context.Context, bookID string, sourceFormat string) error {
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("starting delete chapters by format tx: %w", err)
	}
	defer tx.Rollback()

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
		WHERE chapter_id IN (
			SELECT id FROM chapters WHERE book_id = ? AND source_format = ?
		)
	`, bookID, sourceFormat); err != nil {
		return fmt.Errorf("deleting paragraphs by format: %w", err)
	}
	if _, err := tx.ExecContext(ctx, `
		DELETE FROM chapters WHERE book_id = ? AND source_format = ?
	`, bookID, sourceFormat); err != nil {
		return fmt.Errorf("deleting chapters by format: %w", err)
	}
	return tx.Commit()
}

func (r *SQLiteStorageEngine) DeleteChaptersByBookFileID(ctx context.Context, bookFileID string) error {
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("starting delete chapters by book file tx: %w", err)
	}
	defer tx.Rollback()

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
		WHERE chapter_id IN (
			SELECT id FROM chapters WHERE book_file_id = ?
		)
	`, bookFileID); err != nil {
		return fmt.Errorf("deleting paragraphs by book_file_id: %w", err)
	}
	if _, err := tx.ExecContext(ctx, `
		DELETE FROM chapters WHERE book_file_id = ?
	`, bookFileID); err != nil {
		return fmt.Errorf("deleting chapters by book_file_id: %w", err)
	}
	return tx.Commit()
}

func (r *SQLiteStorageEngine) GetBookSpine(ctx context.Context, bookID string) ([]*SpineItem, error) {
	query := `
		SELECT id, book_id, book_file_id, source_format, chapter_index, title, summary, href, page_width, page_height, page_spread
		FROM chapters
		WHERE book_id = ? AND source_format = 'epub'
		ORDER BY chapter_index ASC
	`
	rows, err := r.db.QueryContext(ctx, query, bookID)
	if err != nil {
		return nil, fmt.Errorf("getting book spine: %w", err)
	}
	defer rows.Close()

	var spine []*SpineItem
	for rows.Next() {
		item := &SpineItem{}
		var bookFileID, sourceFormat, href, pageSpread sql.NullString
		var pageWidth, pageHeight sql.NullInt64
		if err := rows.Scan(
			&item.ID, &item.BookID, &bookFileID, &sourceFormat, &item.ChapterIndex, &item.Title, &item.Summary,
			&href, &pageWidth, &pageHeight, &pageSpread,
		); err != nil {
			return nil, fmt.Errorf("scanning spine row: %w", err)
		}
		if bookFileID.Valid {
			item.BookFileID = &bookFileID.String
		}
		if sourceFormat.Valid && sourceFormat.String != "" {
			item.SourceFormat = sourceFormat.String
		} else {
			item.SourceFormat = "epub"
		}
		if href.Valid {
			item.Href = &href.String
		}
		if pageWidth.Valid {
			w := int(pageWidth.Int64)
			item.PageWidth = &w
		}
		if pageHeight.Valid {
			h := int(pageHeight.Int64)
			item.PageHeight = &h
		}
		if pageSpread.Valid {
			item.PageSpread = &pageSpread.String
		}
		spine = append(spine, item)
	}
	return spine, rows.Err()
}

func (r *SQLiteStorageEngine) GetChapterByID(ctx context.Context, id string) (*Chapter, error) {
	query := `
		SELECT id, book_id, book_file_id, source_format, chapter_index, title, summary, content_plain, href, page_width, page_height, page_spread, created_at
		FROM chapters WHERE id = ?
	`
	c, err := scanSQLiteChapter(r.db.QueryRowContext(ctx, query, id))
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("querying chapter by id: %w", err)
	}
	return c, nil
}

func (r *SQLiteStorageEngine) GetChapterByBookAndIndex(ctx context.Context, bookID string, chapterIndex int) (*Chapter, error) {
	query := `
		SELECT id, book_id, book_file_id, source_format, chapter_index, title, summary, content_plain, href, page_width, page_height, page_spread, created_at
		FROM chapters WHERE book_id = ? AND chapter_index = ?
	`
	c, err := scanSQLiteChapter(r.db.QueryRowContext(ctx, query, bookID, chapterIndex))
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("querying chapter by book and index: %w", err)
	}
	return c, nil
}

func (r *SQLiteStorageEngine) UpdateChapterSummary(ctx context.Context, chapterID string, summary string) error {
	query := `UPDATE chapters SET summary = ? WHERE id = ?`
	res, err := r.db.ExecContext(ctx, query, summary, chapterID)
	if err != nil {
		return fmt.Errorf("updating chapter summary: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking affected rows: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *SQLiteStorageEngine) UpdateChapterContent(ctx context.Context, chapterID string, contentPlain string) error {
	query := `UPDATE chapters SET content_plain = ? WHERE id = ?`
	res, err := r.db.ExecContext(ctx, query, contentPlain, chapterID)
	if err != nil {
		return fmt.Errorf("updating chapter content: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking affected rows: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *SQLiteStorageEngine) UpdateChapter(ctx context.Context, c *Chapter) error {
	query := `
		UPDATE chapters
		SET chapter_index = ?, title = ?, summary = ?, content_plain = ?, href = ?, page_width = ?, page_height = ?, page_spread = ?
		WHERE id = ?
	`
	res, err := r.db.ExecContext(ctx, query,
		c.ChapterIndex, c.Title, c.Summary, c.ContentPlain,
		c.Href, c.PageWidth, c.PageHeight, c.PageSpread, c.ID,
	)
	if err != nil {
		return fmt.Errorf("updating chapter: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking affected rows: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *SQLiteStorageEngine) GetUnindexedChapters(ctx context.Context, limit int) ([]*Chapter, error) {
	if limit <= 0 {
		limit = 50
	}
	query := `
		SELECT id, book_id, chapter_index, title, summary, content_plain, href, page_width, page_height, page_spread, created_at
		FROM chapters
		WHERE summary = ''
		ORDER BY created_at ASC, chapter_index ASC
		LIMIT ?
	`
	rows, err := r.db.QueryContext(ctx, query, limit)
	if err != nil {
		return nil, fmt.Errorf("getting unindexed chapters: %w", err)
	}
	defer rows.Close()

	var chapters []*Chapter
	for rows.Next() {
		c := &Chapter{}
		var href, pageSpread sql.NullString
		var pageWidth, pageHeight sql.NullInt64
		if err := rows.Scan(
			&c.ID, &c.BookID, &c.ChapterIndex, &c.Title, &c.Summary, &c.ContentPlain,
			&href, &pageWidth, &pageHeight, &pageSpread, &c.CreatedAt,
		); err != nil {
			return nil, fmt.Errorf("scanning unindexed chapter: %w", err)
		}
		if href.Valid {
			c.Href = &href.String
		}
		if pageWidth.Valid {
			w := int(pageWidth.Int64)
			c.PageWidth = &w
		}
		if pageHeight.Valid {
			h := int(pageHeight.Int64)
			c.PageHeight = &h
		}
		if pageSpread.Valid {
			c.PageSpread = &pageSpread.String
		}
		chapters = append(chapters, c)
	}
	return chapters, rows.Err()
}

func (r *SQLiteStorageEngine) InsertChapterVector(ctx context.Context, chapterID string, embedding []float32) error {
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

func (r *SQLiteStorageEngine) SearchVectorChapters(ctx context.Context, queryEmbedding []float32, filter SearchFilter) ([]*SearchHit, error) {
	return r.SearchVectorParagraphs(ctx, queryEmbedding, filter)
}

func (r *SQLiteStorageEngine) CountBooks(ctx context.Context, filter BookFilter) (int, error) {
	var conditions []string
	var args []interface{}

	if filter.AuthorID != nil {
		conditions = append(conditions, "b.id IN (SELECT book_id FROM book_authors WHERE author_id = ?)")
		args = append(args, *filter.AuthorID)
	}
	if filter.AuthorName != nil && strings.TrimSpace(*filter.AuthorName) != "" {
		conditions = append(conditions, "b.id IN (SELECT ba.book_id FROM book_authors ba JOIN authors a ON a.id = ba.author_id WHERE LOWER(a.name) LIKE ?)")
		args = append(args, "%"+strings.ToLower(strings.TrimSpace(*filter.AuthorName))+"%")
	}
	if filter.GenreID != nil {
		conditions = append(conditions, "b.id IN (SELECT book_id FROM book_genres WHERE genre_id = ?)")
		args = append(args, *filter.GenreID)
	}
	if filter.GenreName != nil && strings.TrimSpace(*filter.GenreName) != "" {
		conditions = append(conditions, "b.id IN (SELECT bg.book_id FROM book_genres bg JOIN genres g ON g.id = bg.genre_id WHERE LOWER(g.name) LIKE ?)")
		args = append(args, "%"+strings.ToLower(strings.TrimSpace(*filter.GenreName))+"%")
	}
	if filter.TopicID != nil {
		conditions = append(conditions, "b.id IN (SELECT book_id FROM book_topics WHERE topic_id = ?)")
		args = append(args, *filter.TopicID)
	}
	if filter.TopicName != nil && strings.TrimSpace(*filter.TopicName) != "" {
		conditions = append(conditions, "b.id IN (SELECT bt.book_id FROM book_topics bt JOIN topics t ON t.id = bt.topic_id WHERE LOWER(t.name) LIKE ?)")
		args = append(args, "%"+strings.ToLower(strings.TrimSpace(*filter.TopicName))+"%")
	}
	if filter.SeriesID != nil {
		conditions = append(conditions, "b.id IN (SELECT book_id FROM book_series WHERE series_id = ?)")
		args = append(args, *filter.SeriesID)
	}
	if filter.Title != nil && strings.TrimSpace(*filter.Title) != "" {
		conditions = append(conditions, "LOWER(b.title) LIKE ?")
		args = append(args, "%"+strings.ToLower(strings.TrimSpace(*filter.Title))+"%")
	}
	if filter.ISBN != nil && strings.TrimSpace(*filter.ISBN) != "" {
		clean := CleanISBNTerm(*filter.ISBN)
		term := "%" + clean + "%"
		conditions = append(conditions, "(LOWER(b.identifier) LIKE ? OR REPLACE(REPLACE(LOWER(b.identifier), '-', ''), ' ', '') LIKE ?)")
		args = append(args, term, term)
	}
	if filter.Search != nil && strings.TrimSpace(*filter.Search) != "" {
		term := "%" + strings.ToLower(strings.TrimSpace(*filter.Search)) + "%"
		clean := CleanISBNTerm(*filter.Search)
		if clean != "" && clean != strings.ToLower(strings.TrimSpace(*filter.Search)) {
			cleanTerm := "%" + clean + "%"
			conditions = append(conditions, "(LOWER(b.title) LIKE ? OR LOWER(b.description) LIKE ? OR LOWER(b.identifier) LIKE ? OR REPLACE(REPLACE(LOWER(b.identifier), '-', ''), ' ', '') LIKE ?)")
			args = append(args, term, term, term, cleanTerm)
		} else {
			conditions = append(conditions, "(LOWER(b.title) LIKE ? OR LOWER(b.description) LIKE ? OR LOWER(b.identifier) LIKE ?)")
			args = append(args, term, term, term)
		}
	}

	query := "SELECT COUNT(*) FROM books b"
	if len(conditions) > 0 {
		query += " WHERE " + strings.Join(conditions, " AND ")
	}

	var count int
	if err := r.db.QueryRowContext(ctx, query, args...).Scan(&count); err != nil {
		return 0, fmt.Errorf("counting books: %w", err)
	}
	return count, nil
}

// --- Users & Tokens ---

func (r *SQLiteStorageEngine) CreateUser(ctx context.Context, u *User) error {
	if u.ID == "" {
		u.ID = uuid.NewString()
	}
	if u.CreatedAt.IsZero() {
		u.CreatedAt = time.Now().UTC()
	}

	query := `
		INSERT INTO users (id, username, password_hash, created_at)
		VALUES (?, ?, ?, ?)
	`
	_, err := r.db.ExecContext(ctx, query, u.ID, u.Username, u.PasswordHash, u.CreatedAt)
	if err != nil {
		return fmt.Errorf("creating user: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) GetUserByUsername(ctx context.Context, username string) (*User, error) {
	query := `
		SELECT id, username, password_hash, created_at
		FROM users WHERE username = ?
	`
	u := &User{}
	err := r.db.QueryRowContext(ctx, query, username).Scan(&u.ID, &u.Username, &u.PasswordHash, &u.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("querying user by username: %w", err)
	}
	return u, nil
}

func (r *SQLiteStorageEngine) GetUserByID(ctx context.Context, id string) (*User, error) {
	query := `
		SELECT id, username, password_hash, created_at
		FROM users WHERE id = ?
	`
	u := &User{}
	err := r.db.QueryRowContext(ctx, query, id).Scan(&u.ID, &u.Username, &u.PasswordHash, &u.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("querying user by id: %w", err)
	}
	return u, nil
}

func (r *SQLiteStorageEngine) UpdateUserPassword(ctx context.Context, userID string, passwordHash string) error {
	query := `
		UPDATE users
		SET password_hash = ?
		WHERE id = ?
	`
	res, err := r.db.ExecContext(ctx, query, passwordHash, userID)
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

func (r *SQLiteStorageEngine) CreateAPIToken(ctx context.Context, t *APIToken) error {
	if t.ID == "" {
		t.ID = uuid.NewString()
	}
	if t.CreatedAt.IsZero() {
		t.CreatedAt = time.Now().UTC()
	}

	query := `
		INSERT INTO api_tokens (id, user_id, token_hash, name, created_at)
		VALUES (?, ?, ?, ?, ?)
	`
	_, err := r.db.ExecContext(ctx, query, t.ID, t.UserID, t.TokenHash, t.Name, t.CreatedAt)
	if err != nil {
		return fmt.Errorf("creating api token: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) GetAPITokenByHash(ctx context.Context, tokenHash string) (*APIToken, error) {
	query := `
		SELECT id, user_id, token_hash, name, created_at
		FROM api_tokens WHERE token_hash = ?
	`
	t := &APIToken{}
	err := r.db.QueryRowContext(ctx, query, tokenHash).Scan(&t.ID, &t.UserID, &t.TokenHash, &t.Name, &t.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("querying api token by hash: %w", err)
	}
	return t, nil
}

func (r *SQLiteStorageEngine) ListAPITokensByUserID(ctx context.Context, userID string) ([]*APIToken, error) {
	query := `
		SELECT id, user_id, token_hash, name, created_at
		FROM api_tokens
		WHERE user_id = ?
		ORDER BY created_at DESC
	`
	rows, err := r.db.QueryContext(ctx, query, userID)
	if err != nil {
		return nil, fmt.Errorf("listing api tokens: %w", err)
	}
	defer rows.Close()

	var tokens []*APIToken
	for rows.Next() {
		t := &APIToken{}
		if err := rows.Scan(&t.ID, &t.UserID, &t.TokenHash, &t.Name, &t.CreatedAt); err != nil {
			return nil, fmt.Errorf("scanning api token: %w", err)
		}
		tokens = append(tokens, t)
	}
	return tokens, rows.Err()
}

func (r *SQLiteStorageEngine) DeleteAPIToken(ctx context.Context, userID, tokenID string) error {
	res, err := r.db.ExecContext(ctx, "DELETE FROM api_tokens WHERE id = ? AND user_id = ?", tokenID, userID)
	if err != nil {
		return fmt.Errorf("deleting api token: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking delete token result: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

// --- Upload Jobs ---

func (r *SQLiteStorageEngine) CreateUploadJob(ctx context.Context, job *UploadJob) error {
	if job.ID == "" {
		job.ID = uuid.NewString()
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

	query := `
		INSERT INTO upload_jobs (id, filename, staged_path, status, metadata, has_cover, book_id, error_message, created_at, updated_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
	`
	_, err := r.db.ExecContext(ctx, query,
		job.ID, job.Filename, job.StagedPath, job.Status,
		job.Metadata, job.HasCover, job.BookID, job.ErrorMessage, job.CreatedAt, job.UpdatedAt,
	)
	if err != nil {
		return fmt.Errorf("creating upload job: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) GetUploadJob(ctx context.Context, id string) (*UploadJob, error) {
	query := `
		SELECT id, filename, staged_path, status, metadata, has_cover, book_id, error_message, created_at, updated_at
		FROM upload_jobs
		WHERE id = ?
	`
	j := &UploadJob{}
	var meta sql.NullString
	err := r.db.QueryRowContext(ctx, query, id).Scan(
		&j.ID, &j.Filename, &j.StagedPath, &j.Status,
		&meta, &j.HasCover, &j.BookID, &j.ErrorMessage, &j.CreatedAt, &j.UpdatedAt,
	)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("getting upload job: %w", err)
	}
	if meta.Valid {
		j.Metadata = &meta.String
	}
	return j, nil
}

func (r *SQLiteStorageEngine) UpdateUploadJobStatus(ctx context.Context, id string, status string, bookID *string, errMessage *string) error {
	now := time.Now().UTC()
	query := `
		UPDATE upload_jobs
		SET status = ?, book_id = ?, error_message = ?, updated_at = ?
		WHERE id = ?
	`
	res, err := r.db.ExecContext(ctx, query, status, bookID, errMessage, now, id)
	if err != nil {
		return fmt.Errorf("updating upload job status: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking update upload job result: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *SQLiteStorageEngine) UpdateUploadJobCommit(ctx context.Context, id string, status string, metadata *string) error {
	now := time.Now().UTC()
	query := `
		UPDATE upload_jobs
		SET status = ?, metadata = COALESCE(?, metadata), updated_at = ?
		WHERE id = ?
	`
	res, err := r.db.ExecContext(ctx, query, status, metadata, now, id)
	if err != nil {
		return fmt.Errorf("updating upload job commit: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking update upload job commit result: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *SQLiteStorageEngine) UpdateUploadJobCover(ctx context.Context, id string, hasCover bool) error {
	now := time.Now().UTC()
	query := `
		UPDATE upload_jobs
		SET has_cover = ?, updated_at = ?
		WHERE id = ?
	`
	res, err := r.db.ExecContext(ctx, query, hasCover, now, id)
	if err != nil {
		return fmt.Errorf("updating upload job cover: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking update upload job cover result: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *SQLiteStorageEngine) DeleteUploadJob(ctx context.Context, id string) error {
	query := `DELETE FROM upload_jobs WHERE id = ?`
	res, err := r.db.ExecContext(ctx, query, id)
	if err != nil {
		return fmt.Errorf("deleting upload job: %w", err)
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("checking delete upload job result: %w", err)
	}
	if rows == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *SQLiteStorageEngine) GetPendingUploadJobs(ctx context.Context, limit int) ([]*UploadJob, error) {
	if limit <= 0 {
		limit = 10
	}
	query := `
		SELECT id, filename, staged_path, status, metadata, has_cover, book_id, error_message, created_at, updated_at
		FROM upload_jobs
		WHERE status IN ('queued', 'processing')
		ORDER BY created_at ASC
		LIMIT ?
	`
	rows, err := r.db.QueryContext(ctx, query, limit)
	if err != nil {
		return nil, fmt.Errorf("querying pending upload jobs: %w", err)
	}
	defer rows.Close()

	var jobs []*UploadJob
	for rows.Next() {
		j := &UploadJob{}
		var meta sql.NullString
		if err := rows.Scan(&j.ID, &j.Filename, &j.StagedPath, &j.Status, &meta, &j.HasCover, &j.BookID, &j.ErrorMessage, &j.CreatedAt, &j.UpdatedAt); err != nil {
			return nil, fmt.Errorf("scanning upload job: %w", err)
		}
		if meta.Valid {
			j.Metadata = &meta.String
		}
		jobs = append(jobs, j)
	}
	return jobs, rows.Err()
}

func (r *SQLiteStorageEngine) ListUploadJobs(ctx context.Context, limit int, status ...string) ([]*UploadJob, error) {
	if limit <= 0 {
		limit = 20
	}
	var query string
	var args []any
	if len(status) > 0 && status[0] != "" {
		query = `
			SELECT id, filename, staged_path, status, metadata, has_cover, book_id, error_message, created_at, updated_at
			FROM upload_jobs
			WHERE status = ?
			ORDER BY created_at DESC
			LIMIT ?
		`
		args = []any{status[0], limit}
	} else {
		query = `
			SELECT id, filename, staged_path, status, metadata, has_cover, book_id, error_message, created_at, updated_at
			FROM upload_jobs
			ORDER BY created_at DESC
			LIMIT ?
		`
		args = []any{limit}
	}
	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("querying upload jobs: %w", err)
	}
	defer rows.Close()

	var jobs []*UploadJob
	for rows.Next() {
		j := &UploadJob{}
		var meta sql.NullString
		if err := rows.Scan(&j.ID, &j.Filename, &j.StagedPath, &j.Status, &meta, &j.HasCover, &j.BookID, &j.ErrorMessage, &j.CreatedAt, &j.UpdatedAt); err != nil {
			return nil, fmt.Errorf("scanning upload job: %w", err)
		}
		if meta.Valid {
			j.Metadata = &meta.String
		}
		jobs = append(jobs, j)
	}
	return jobs, rows.Err()
}

func (r *SQLiteStorageEngine) GetQueueStatus(ctx context.Context) (*QueueStatus, error) {
	status := &QueueStatus{}

	var totalParagraphs, pendingParagraphs int
	if err := r.db.QueryRowContext(ctx, "SELECT COUNT(*) FROM paragraphs").Scan(&totalParagraphs); err != nil {
		return nil, fmt.Errorf("counting total paragraphs: %w", err)
	}

	if totalParagraphs > 0 {
		query := `SELECT COUNT(*) FROM paragraphs WHERE is_embedded = 0`
		if err := r.db.QueryRowContext(ctx, query).Scan(&pendingParagraphs); err != nil {
			return nil, fmt.Errorf("counting pending paragraphs: %w", err)
		}
		status.TotalChapters = totalParagraphs
		status.PendingChapters = pendingParagraphs
		status.IndexedChapters = totalParagraphs - pendingParagraphs
		status.ProgressPercent = (float64(status.IndexedChapters) / float64(totalParagraphs)) * 100.0
	} else {
		// Fallback when no paragraphs have been chunked yet but chapters exist
		var totalChapters int
		if err := r.db.QueryRowContext(ctx, "SELECT COUNT(*) FROM chapters").Scan(&totalChapters); err != nil {
			return nil, fmt.Errorf("counting total chapters: %w", err)
		}
		status.TotalChapters = totalChapters
		if totalChapters > 0 {
			status.PendingChapters = totalChapters
			status.IndexedChapters = 0
			status.ProgressPercent = 0.0
		} else {
			status.ProgressPercent = 100.0
		}
	}

	// Pending uploads
	if err := r.db.QueryRowContext(ctx, "SELECT COUNT(*) FROM upload_jobs WHERE status IN ('queued', 'processing')").Scan(&status.PendingUploads); err != nil {
		return nil, fmt.Errorf("counting pending uploads: %w", err)
	}

	// Staged uploads awaiting review
	if err := r.db.QueryRowContext(ctx, "SELECT COUNT(*) FROM upload_jobs WHERE status = 'staged'").Scan(&status.StagedUploads); err != nil {
		return nil, fmt.Errorf("counting staged uploads: %w", err)
	}

	status.IsActive = status.PendingChapters > 0 || status.PendingUploads > 0

	return status, nil
}

func (r *SQLiteStorageEngine) CreateBookmark(ctx context.Context, bookmark *Bookmark) error {
	if bookmark.ID == "" {
		bookmark.ID = uuid.NewString()
	}
	if bookmark.Format == "" {
		bookmark.Format = "epub"
	}
	if bookmark.CreatedAt.IsZero() {
		bookmark.CreatedAt = time.Now()
	}

	query := `
		INSERT INTO bookmarks (id, book_id, chapter_id, format, book_file_id, page_number, location, title, progress, created_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
	`
	_, err := r.db.ExecContext(ctx, query,
		bookmark.ID,
		bookmark.BookID,
		bookmark.ChapterID,
		bookmark.Format,
		bookmark.BookFileID,
		bookmark.PageNumber,
		bookmark.Location,
		bookmark.Title,
		bookmark.Progress,
		bookmark.CreatedAt,
	)
	if err != nil {
		return fmt.Errorf("inserting bookmark: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) ListBookmarksByBookID(ctx context.Context, bookID string) ([]*Bookmark, error) {
	query := `
		SELECT id, book_id, chapter_id, format, book_file_id, page_number, location, title, progress, created_at
		FROM bookmarks
		WHERE book_id = ?
		ORDER BY created_at DESC
	`
	rows, err := r.db.QueryContext(ctx, query, bookID)
	if err != nil {
		return nil, fmt.Errorf("querying bookmarks: %w", err)
	}
	defer rows.Close()

	var bookmarks []*Bookmark
	for rows.Next() {
		b := &Bookmark{}
		var format sql.NullString
		if err := rows.Scan(&b.ID, &b.BookID, &b.ChapterID, &format, &b.BookFileID, &b.PageNumber, &b.Location, &b.Title, &b.Progress, &b.CreatedAt); err != nil {
			return nil, fmt.Errorf("scanning bookmark: %w", err)
		}
		if format.Valid && format.String != "" {
			b.Format = format.String
		} else {
			b.Format = "epub"
		}
		bookmarks = append(bookmarks, b)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterating bookmarks: %w", err)
	}
	if bookmarks == nil {
		bookmarks = []*Bookmark{}
	}
	return bookmarks, nil
}

func (r *SQLiteStorageEngine) DeleteBookmark(ctx context.Context, id string) error {
	res, err := r.db.ExecContext(ctx, "DELETE FROM bookmarks WHERE id = ?", id)
	if err != nil {
		return fmt.Errorf("deleting bookmark: %w", err)
	}
	n, _ := res.RowsAffected()
	if n == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *SQLiteStorageEngine) CreateHighlight(ctx context.Context, highlight *Highlight) error {
	if highlight.ID == "" {
		highlight.ID = uuid.NewString()
	}
	if highlight.Format == "" {
		highlight.Format = "epub"
	}
	if highlight.CreatedAt.IsZero() {
		highlight.CreatedAt = time.Now()
	}
	if highlight.Color == "" {
		highlight.Color = "yellow"
	}

	query := `
		INSERT INTO highlights (id, book_id, chapter_id, format, book_file_id, page_number, selected_text, note, color, start_offset, end_offset, start_paragraph, end_paragraph, location, created_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
	`
	_, err := r.db.ExecContext(ctx, query,
		highlight.ID,
		highlight.BookID,
		highlight.ChapterID,
		highlight.Format,
		highlight.BookFileID,
		highlight.PageNumber,
		highlight.SelectedText,
		highlight.Note,
		highlight.Color,
		highlight.StartOffset,
		highlight.EndOffset,
		highlight.StartParagraph,
		highlight.EndParagraph,
		highlight.Location,
		highlight.CreatedAt,
	)
	if err != nil {
		return fmt.Errorf("inserting highlight: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) ListHighlightsByBookID(ctx context.Context, bookID string) ([]*Highlight, error) {
	query := `
		SELECT id, book_id, chapter_id, format, book_file_id, page_number, selected_text, note, color, start_offset, end_offset, start_paragraph, end_paragraph, location, created_at
		FROM highlights
		WHERE book_id = ?
		ORDER BY created_at DESC
	`
	rows, err := r.db.QueryContext(ctx, query, bookID)
	if err != nil {
		return nil, fmt.Errorf("querying highlights: %w", err)
	}
	defer rows.Close()

	var highlights []*Highlight
	for rows.Next() {
		h := &Highlight{}
		var format sql.NullString
		if err := rows.Scan(
			&h.ID,
			&h.BookID,
			&h.ChapterID,
			&format,
			&h.BookFileID,
			&h.PageNumber,
			&h.SelectedText,
			&h.Note,
			&h.Color,
			&h.StartOffset,
			&h.EndOffset,
			&h.StartParagraph,
			&h.EndParagraph,
			&h.Location,
			&h.CreatedAt,
		); err != nil {
			return nil, fmt.Errorf("scanning highlight: %w", err)
		}
		if format.Valid && format.String != "" {
			h.Format = format.String
		} else {
			h.Format = "epub"
		}
		highlights = append(highlights, h)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterating highlights: %w", err)
	}
	if highlights == nil {
		highlights = []*Highlight{}
	}
	return highlights, nil
}

func (r *SQLiteStorageEngine) DeleteHighlight(ctx context.Context, id string) error {
	res, err := r.db.ExecContext(ctx, "DELETE FROM highlights WHERE id = ?", id)
	if err != nil {
		return fmt.Errorf("deleting highlight: %w", err)
	}
	n, _ := res.RowsAffected()
	if n == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *SQLiteStorageEngine) TransferBookmarksAndHighlights(ctx context.Context, fromBookID, toBookID string) error {
	_, err := r.db.ExecContext(ctx, "UPDATE bookmarks SET book_id = ? WHERE book_id = ?", toBookID, fromBookID)
	if err != nil {
		return fmt.Errorf("transferring bookmarks: %w", err)
	}
	_, err = r.db.ExecContext(ctx, "UPDATE highlights SET book_id = ? WHERE book_id = ?", toBookID, fromBookID)
	if err != nil {
		return fmt.Errorf("transferring highlights: %w", err)
	}
	return nil
}

// --- Paragraphs & Passage Retrieval ---

func (r *SQLiteStorageEngine) CreateParagraphs(ctx context.Context, paragraphs []*Paragraph) error {
	if len(paragraphs) == 0 {
		return nil
	}

	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("starting transaction: %w", err)
	}
	defer tx.Rollback()

	stmt, err := tx.PrepareContext(ctx, `
		INSERT INTO paragraphs (id, book_id, chapter_id, chapter_index, start_paragraph, end_paragraph, start_page, end_page, content, created_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
	`)
	if err != nil {
		return fmt.Errorf("preparing paragraph insert: %w", err)
	}
	defer stmt.Close()

	now := time.Now().UTC()
	for _, p := range paragraphs {
		if p.ID == "" {
			p.ID = ulid.New()
		}
		if p.CreatedAt.IsZero() {
			p.CreatedAt = now
		}
		_, err := stmt.ExecContext(ctx,
			p.ID,
			p.BookID,
			p.ChapterID,
			p.ChapterIndex,
			p.StartParagraph,
			p.EndParagraph,
			p.StartPage,
			p.EndPage,
			p.Content,
			p.CreatedAt,
		)
		if err != nil {
			return fmt.Errorf("inserting paragraph %s: %w", p.ID, err)
		}
	}

	if err := tx.Commit(); err != nil {
		return fmt.Errorf("committing paragraphs: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) GetParagraphsByBookID(ctx context.Context, bookID string) ([]*Paragraph, error) {
	query := `
		SELECT p.id, p.book_id, p.chapter_id, p.chapter_index, p.start_paragraph, p.end_paragraph, p.start_page, p.end_page, c.source_format, c.book_file_id, p.content, p.created_at
		FROM paragraphs p
		LEFT JOIN chapters c ON p.chapter_id = c.id
		WHERE p.book_id = ?
		ORDER BY p.chapter_index ASC, p.start_paragraph ASC
	`
	rows, err := r.db.QueryContext(ctx, query, bookID)
	if err != nil {
		return nil, fmt.Errorf("querying paragraphs by book ID: %w", err)
	}
	defer rows.Close()

	var paras []*Paragraph
	for rows.Next() {
		p := &Paragraph{}
		var sourceFormat sql.NullString
		if err := rows.Scan(&p.ID, &p.BookID, &p.ChapterID, &p.ChapterIndex, &p.StartParagraph, &p.EndParagraph, &p.StartPage, &p.EndPage, &sourceFormat, &p.BookFileID, &p.Content, &p.CreatedAt); err != nil {
			return nil, fmt.Errorf("scanning paragraph: %w", err)
		}
		if sourceFormat.Valid {
			p.SourceFormat = sourceFormat.String
		}
		paras = append(paras, p)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterating paragraphs: %w", err)
	}
	if paras == nil {
		paras = []*Paragraph{}
	}
	return paras, nil
}

func (r *SQLiteStorageEngine) GetParagraphsByChapterID(ctx context.Context, chapterID string) ([]*Paragraph, error) {
	query := `
		SELECT p.id, p.book_id, p.chapter_id, p.chapter_index, p.start_paragraph, p.end_paragraph, p.start_page, p.end_page, c.source_format, c.book_file_id, p.content, p.created_at
		FROM paragraphs p
		LEFT JOIN chapters c ON p.chapter_id = c.id
		WHERE p.chapter_id = ?
		ORDER BY p.start_paragraph ASC
	`
	rows, err := r.db.QueryContext(ctx, query, chapterID)
	if err != nil {
		return nil, fmt.Errorf("querying paragraphs by chapter ID: %w", err)
	}
	defer rows.Close()

	var paras []*Paragraph
	for rows.Next() {
		p := &Paragraph{}
		var sourceFormat sql.NullString
		if err := rows.Scan(&p.ID, &p.BookID, &p.ChapterID, &p.ChapterIndex, &p.StartParagraph, &p.EndParagraph, &p.StartPage, &p.EndPage, &sourceFormat, &p.BookFileID, &p.Content, &p.CreatedAt); err != nil {
			return nil, fmt.Errorf("scanning paragraph: %w", err)
		}
		if sourceFormat.Valid {
			p.SourceFormat = sourceFormat.String
		}
		paras = append(paras, p)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterating paragraphs: %w", err)
	}
	if paras == nil {
		paras = []*Paragraph{}
	}
	return paras, nil
}

func (r *SQLiteStorageEngine) GetUnindexedParagraphs(ctx context.Context, limit int) ([]*Paragraph, error) {
	if limit <= 0 {
		limit = 50
	}
	query := `
		SELECT id, book_id, chapter_id, chapter_index, start_paragraph, end_paragraph, start_page, end_page, content, created_at
		FROM paragraphs
		WHERE is_embedded = 0
		ORDER BY created_at ASC, chapter_index ASC, start_paragraph ASC
		LIMIT ?
	`
	rows, err := r.db.QueryContext(ctx, query, limit)
	if err != nil {
		return nil, fmt.Errorf("querying unindexed paragraphs: %w", err)
	}
	defer rows.Close()

	var paras []*Paragraph
	for rows.Next() {
		p := &Paragraph{}
		if err := rows.Scan(&p.ID, &p.BookID, &p.ChapterID, &p.ChapterIndex, &p.StartParagraph, &p.EndParagraph, &p.StartPage, &p.EndPage, &p.Content, &p.CreatedAt); err != nil {
			return nil, fmt.Errorf("scanning unindexed paragraph: %w", err)
		}
		paras = append(paras, p)
	}
	if paras == nil {
		paras = []*Paragraph{}
	}
	return paras, rows.Err()
}

func (r *SQLiteStorageEngine) DeleteParagraphsByBookID(ctx context.Context, bookID string) error {
	_, err := r.db.ExecContext(ctx, "DELETE FROM vec_paragraphs WHERE paragraph_id IN (SELECT id FROM paragraphs WHERE book_id = ?)", bookID)
	if err != nil {
		return fmt.Errorf("deleting vec_paragraphs by book ID: %w", err)
	}
	_, err = r.db.ExecContext(ctx, "DELETE FROM paragraphs WHERE book_id = ?", bookID)
	if err != nil {
		return fmt.Errorf("deleting paragraphs by book ID: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) InsertParagraphVectors(ctx context.Context, items []ParagraphVector) error {
	if len(items) == 0 {
		return nil
	}

	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("beginning transaction: %w", err)
	}
	defer tx.Rollback()

	delStmt, err := tx.PrepareContext(ctx, "DELETE FROM vec_paragraphs WHERE paragraph_id = ?")
	if err != nil {
		return fmt.Errorf("preparing delete stmt: %w", err)
	}
	defer delStmt.Close()

	insStmt, err := tx.PrepareContext(ctx, "INSERT INTO vec_paragraphs (paragraph_id, embedding) VALUES (?, ?)")
	if err != nil {
		return fmt.Errorf("preparing insert stmt: %w", err)
	}
	defer insStmt.Close()

	updStmt, err := tx.PrepareContext(ctx, "UPDATE paragraphs SET is_embedded = 1 WHERE id = ?")
	if err != nil {
		return fmt.Errorf("preparing update stmt: %w", err)
	}
	defer updStmt.Close()

	for _, item := range items {
		blob, err := sqlite_vec.SerializeFloat32(item.Embedding)
		if err != nil {
			return fmt.Errorf("serializing embedding: %w", err)
		}

		if _, err := delStmt.ExecContext(ctx, item.ParagraphID); err != nil {
			return fmt.Errorf("deleting existing paragraph vector: %w", err)
		}

		if _, err := insStmt.ExecContext(ctx, item.ParagraphID, blob); err != nil {
			return fmt.Errorf("inserting paragraph vector: %w", err)
		}

		if _, err := updStmt.ExecContext(ctx, item.ParagraphID); err != nil {
			return fmt.Errorf("updating paragraph is_embedded: %w", err)
		}
	}

	if err := tx.Commit(); err != nil {
		return fmt.Errorf("committing batch paragraph vectors: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) InsertParagraphVector(ctx context.Context, paragraphID string, embedding []float32) error {
	return r.InsertParagraphVectors(ctx, []ParagraphVector{{ParagraphID: paragraphID, Embedding: embedding}})
}

func (r *SQLiteStorageEngine) SearchVectorParagraphs(ctx context.Context, queryEmbedding []float32, filter SearchFilter) ([]*SearchHit, error) {
	blob, err := sqlite_vec.SerializeFloat32(queryEmbedding)
	if err != nil {
		return nil, fmt.Errorf("serializing query embedding: %w", err)
	}

	limit := filter.Limit
	if limit <= 0 {
		limit = 20
	}
	k := sqliteKNNLimit(limit, filter)

	filterClauses, filterArgs := buildSearchFilterClauses(filter)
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
		return nil, fmt.Errorf("executing vector paragraph search query: %w", err)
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
			return nil, fmt.Errorf("scanning search hit: %w", err)
		}
		if sourceFormat.Valid {
			hit.SourceFormat = sourceFormat.String
		}
		hit.Summary = hit.Content
		hits = append(hits, hit)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterating search hits: %w", err)
	}
	if hits == nil {
		hits = []*SearchHit{}
	}
	return hits, nil
}

func (r *SQLiteStorageEngine) SearchFTSParagraphs(ctx context.Context, queryText string, filter SearchFilter) ([]*SearchHit, error) {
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
		return nil, fmt.Errorf("executing FTS paragraph search query: %w", err)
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
			return nil, fmt.Errorf("scanning FTS search hit: %w", err)
		}
		if sourceFormat.Valid {
			hit.SourceFormat = sourceFormat.String
		}
		hit.Distance = rank
		hit.Summary = hit.Content
		hits = append(hits, hit)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterating FTS search hits: %w", err)
	}
	if hits == nil {
		hits = []*SearchHit{}
	}
	return hits, nil
}

func (r *SQLiteStorageEngine) BackfillParagraphs(ctx context.Context) (int, error) {
	query := `
		SELECT id, book_id, chapter_index, content_plain
		FROM chapters
		WHERE TRIM(content_plain) <> ''
		  AND id NOT IN (SELECT DISTINCT chapter_id FROM paragraphs)
		ORDER BY book_id ASC, chapter_index ASC
	`
	rows, err := r.db.QueryContext(ctx, query)
	if err != nil {
		return 0, fmt.Errorf("querying unmigrated chapters: %w", err)
	}
	defer rows.Close()

	type chInfo struct {
		id           string
		bookID       string
		chapterIndex int
		contentPlain string
	}

	var toChunk []chInfo
	for rows.Next() {
		var c chInfo
		if err := rows.Scan(&c.id, &c.bookID, &c.chapterIndex, &c.contentPlain); err != nil {
			return 0, fmt.Errorf("scanning chapter for backfill: %w", err)
		}
		toChunk = append(toChunk, c)
	}
	if err := rows.Err(); err != nil {
		return 0, fmt.Errorf("iterating chapters for backfill: %w", err)
	}

	totalBackfilled := 0
	for _, c := range toChunk {
		chunks := epub.ChunkChapterParagraphs(c.contentPlain, epub.DefaultMinChunkChars, epub.DefaultMaxChunkChars)
		if len(chunks) == 0 {
			continue
		}
		var paras []*Paragraph
		for _, chk := range chunks {
			paras = append(paras, &Paragraph{
				BookID:         c.bookID,
				ChapterID:      c.id,
				ChapterIndex:   c.chapterIndex,
				StartParagraph: chk.StartParagraph,
				EndParagraph:   chk.EndParagraph,
				Content:        chk.Content,
			})
		}
		if err := r.CreateParagraphs(ctx, paras); err != nil {
			return totalBackfilled, fmt.Errorf("creating paragraphs for chapter %s: %w", c.id, err)
		}
		totalBackfilled += len(paras)
	}

	return totalBackfilled, nil
}

// --- OAuth 2.0 ---

func (r *SQLiteStorageEngine) CreateOAuthClient(ctx context.Context, client *OAuthClient) error {
	if client.CreatedAt.IsZero() {
		client.CreatedAt = time.Now().UTC()
	}
	_, err := r.db.ExecContext(ctx, `
		INSERT INTO oauth_clients (id, client_secret, client_name, redirect_uris, grant_types, response_types, scope, created_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?)
	`, client.ID, client.ClientSecret, client.ClientName, client.RedirectURIs, client.GrantTypes, client.ResponseTypes, client.Scope, client.CreatedAt)
	if err != nil {
		return fmt.Errorf("creating oauth client: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) GetOAuthClientByID(ctx context.Context, id string) (*OAuthClient, error) {
	row := r.db.QueryRowContext(ctx, `
		SELECT id, client_secret, client_name, redirect_uris, grant_types, response_types, scope, created_at
		FROM oauth_clients WHERE id = ?
	`, id)
	client := new(OAuthClient)
	err := row.Scan(&client.ID, &client.ClientSecret, &client.ClientName, &client.RedirectURIs, &client.GrantTypes, &client.ResponseTypes, &client.Scope, &client.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("getting oauth client: %w", err)
	}
	return client, nil
}

func (r *SQLiteStorageEngine) CreateOAuthCode(ctx context.Context, code *OAuthCode) error {
	if code.CreatedAt.IsZero() {
		code.CreatedAt = time.Now().UTC()
	}
	_, err := r.db.ExecContext(ctx, `
		INSERT INTO oauth_codes (code, client_id, user_id, redirect_uri, code_challenge, code_challenge_method, scope, expires_at, created_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
	`, code.Code, code.ClientID, code.UserID, code.RedirectURI, code.CodeChallenge, code.CodeChallengeMethod, code.Scope, code.ExpiresAt, code.CreatedAt)
	if err != nil {
		return fmt.Errorf("creating oauth code: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) GetOAuthCode(ctx context.Context, codeStr string) (*OAuthCode, error) {
	row := r.db.QueryRowContext(ctx, `
		SELECT code, client_id, user_id, redirect_uri, code_challenge, code_challenge_method, scope, expires_at, created_at
		FROM oauth_codes WHERE code = ?
	`, codeStr)
	code := new(OAuthCode)
	err := row.Scan(&code.Code, &code.ClientID, &code.UserID, &code.RedirectURI, &code.CodeChallenge, &code.CodeChallengeMethod, &code.Scope, &code.ExpiresAt, &code.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("getting oauth code: %w", err)
	}
	return code, nil
}

func (r *SQLiteStorageEngine) DeleteOAuthCode(ctx context.Context, codeStr string) error {
	res, err := r.db.ExecContext(ctx, "DELETE FROM oauth_codes WHERE code = ?", codeStr)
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

func (r *SQLiteStorageEngine) CreateAudioChapters(ctx context.Context, chapters []*AudioChapter) error {
	if len(chapters) == 0 {
		return nil
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("starting tx: %w", err)
	}
	defer tx.Rollback()

	stmt, err := tx.PrepareContext(ctx, `
		INSERT INTO audio_chapters (id, book_id, chapter_index, title, start_offset_sec, duration_sec, created_at)
		VALUES (?, ?, ?, ?, ?, ?, ?)
	`)
	if err != nil {
		return fmt.Errorf("preparing audio chapter insert: %w", err)
	}
	defer stmt.Close()

	now := time.Now().UTC()
	for _, ch := range chapters {
		if ch.ID == "" {
			ch.ID = ulid.New()
		}
		if ch.CreatedAt.IsZero() {
			ch.CreatedAt = now
		}
		if _, err := stmt.ExecContext(ctx, ch.ID, ch.BookID, ch.ChapterIndex, ch.Title, ch.StartOffsetSec, ch.DurationSec, ch.CreatedAt); err != nil {
			return fmt.Errorf("inserting audio chapter: %w", err)
		}
	}
	return tx.Commit()
}

func (r *SQLiteStorageEngine) GetAudioChaptersByBookID(ctx context.Context, bookID string) ([]*AudioChapter, error) {
	query := `
		SELECT id, book_id, chapter_index, title, start_offset_sec, duration_sec, created_at
		FROM audio_chapters
		WHERE book_id = ?
		ORDER BY chapter_index ASC
	`
	rows, err := r.db.QueryContext(ctx, query, bookID)
	if err != nil {
		return nil, fmt.Errorf("querying audio chapters: %w", err)
	}
	defer rows.Close()

	var chapters []*AudioChapter
	for rows.Next() {
		ch := &AudioChapter{}
		if err := rows.Scan(&ch.ID, &ch.BookID, &ch.ChapterIndex, &ch.Title, &ch.StartOffsetSec, &ch.DurationSec, &ch.CreatedAt); err != nil {
			return nil, fmt.Errorf("scanning audio chapter: %w", err)
		}
		chapters = append(chapters, ch)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterating audio chapters: %w", err)
	}
	if chapters == nil {
		chapters = []*AudioChapter{}
	}
	return chapters, nil
}

func (r *SQLiteStorageEngine) DeleteAudioChaptersByBookID(ctx context.Context, bookID string) error {
	_, err := r.db.ExecContext(ctx, "DELETE FROM audio_chapters WHERE book_id = ?", bookID)
	if err != nil {
		return fmt.Errorf("deleting audio chapters: %w", err)
	}
	return nil
}

// --- Book Files ---

func (r *SQLiteStorageEngine) CreateBookFiles(ctx context.Context, files []*BookFile) error {
	if len(files) == 0 {
		return nil
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("starting tx: %w", err)
	}
	defer tx.Rollback()

	stmt, err := tx.PrepareContext(ctx, `
		INSERT INTO book_files (id, book_id, file_type, file_path, file_size_bytes, duration_seconds, bitrate_kbps, page_count, text_layer_status, mime_type, file_modified_at, created_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
	`)
	if err != nil {
		return fmt.Errorf("preparing book file insert: %w", err)
	}
	defer stmt.Close()

	now := time.Now().UTC()
	for _, f := range files {
		if f.ID == "" {
			f.ID = ulid.New()
		}
		if f.CreatedAt.IsZero() {
			f.CreatedAt = now
		}
		if _, err := stmt.ExecContext(ctx, f.ID, f.BookID, f.FileType, f.FilePath, f.FileSizeBytes, f.DurationSeconds, f.BitrateKbps, f.PageCount, f.TextLayerStatus, f.MimeType, f.FileModifiedAt, f.CreatedAt); err != nil {
			return fmt.Errorf("inserting book file: %w", err)
		}
	}
	return tx.Commit()
}

func (r *SQLiteStorageEngine) ReconcileBookFiles(ctx context.Context, bookID string, discovered []*BookFile) ([]*BookFile, error) {
	existing, err := r.GetBookFilesByBookID(ctx, bookID)
	if err != nil {
		return nil, fmt.Errorf("loading existing book files for reconcile: %w", err)
	}

	existingByPath := make(map[string]*BookFile, len(existing))
	for _, ef := range existing {
		existingByPath[ef.FilePath] = ef
	}

	seenPaths := make(map[string]bool, len(discovered))
	now := time.Now().UTC()

	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return nil, fmt.Errorf("starting reconcile book_files tx: %w", err)
	}
	defer tx.Rollback()

	result := make([]*BookFile, 0, len(discovered))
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
			if _, err := tx.ExecContext(ctx, `
				UPDATE book_files
				SET file_type = ?, file_size_bytes = ?, duration_seconds = ?, bitrate_kbps = ?, page_count = ?, text_layer_status = ?, mime_type = ?, file_modified_at = ?
				WHERE id = ?
			`, df.FileType, df.FileSizeBytes, df.DurationSeconds, df.BitrateKbps, df.PageCount, df.TextLayerStatus, df.MimeType, df.FileModifiedAt, df.ID); err != nil {
				return nil, fmt.Errorf("updating book_file %s: %w", df.ID, err)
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
		if _, err := tx.ExecContext(ctx, `
			INSERT INTO book_files (id, book_id, file_type, file_path, file_size_bytes, duration_seconds, bitrate_kbps, page_count, text_layer_status, mime_type, file_modified_at, created_at)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
		`, df.ID, df.BookID, df.FileType, df.FilePath, df.FileSizeBytes, df.DurationSeconds, df.BitrateKbps, df.PageCount, df.TextLayerStatus, df.MimeType, df.FileModifiedAt, df.CreatedAt); err != nil {
			return nil, fmt.Errorf("inserting reconciled book_file %s: %w", df.FilePath, err)
		}
		result = append(result, df)
	}

	// Remove book_files that no longer exist on disk (cleaning vec_paragraphs first).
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
			return nil, fmt.Errorf("cleaning vec_paragraphs for removed book_file %s: %w", ef.ID, err)
		}
		if _, err := tx.ExecContext(ctx, "DELETE FROM book_files WHERE id = ?", ef.ID); err != nil {
			return nil, fmt.Errorf("deleting removed book_file %s: %w", ef.ID, err)
		}
	}

	if err := tx.Commit(); err != nil {
		return nil, fmt.Errorf("committing reconcile book_files: %w", err)
	}
	return result, nil
}

func (r *SQLiteStorageEngine) UpdateBookFilePDFMetadata(ctx context.Context, fileID string, pageCount int, textLayerStatus string) error {
	var tls *string
	if strings.TrimSpace(textLayerStatus) != "" {
		s := strings.TrimSpace(textLayerStatus)
		tls = &s
	}
	res, err := r.db.ExecContext(ctx, `
		UPDATE book_files SET page_count = ?, text_layer_status = ? WHERE id = ?
	`, pageCount, tls, fileID)
	if err != nil {
		return fmt.Errorf("updating book file pdf metadata: %w", err)
	}
	n, _ := res.RowsAffected()
	if n == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *SQLiteStorageEngine) ReparentBookFiles(ctx context.Context, fromBookID, toBookID string) error {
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

	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("starting reparent book_files tx: %w", err)
	}
	defer tx.Rollback()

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

	return tx.Commit()
}

func (r *SQLiteStorageEngine) GetBookFilesByBookID(ctx context.Context, bookID string) ([]*BookFile, error) {
	query := `
		SELECT id, book_id, file_type, file_path, file_size_bytes, duration_seconds, bitrate_kbps, page_count, text_layer_status, mime_type, file_modified_at, created_at
		FROM book_files
		WHERE book_id = ?
		ORDER BY created_at ASC
	`
	rows, err := r.db.QueryContext(ctx, query, bookID)
	if err != nil {
		return nil, fmt.Errorf("querying book files: %w", err)
	}
	defer rows.Close()

	var files []*BookFile
	for rows.Next() {
		f := &BookFile{}
		var fileModAt sql.NullTime
		if err := rows.Scan(&f.ID, &f.BookID, &f.FileType, &f.FilePath, &f.FileSizeBytes, &f.DurationSeconds, &f.BitrateKbps, &f.PageCount, &f.TextLayerStatus, &f.MimeType, &fileModAt, &f.CreatedAt); err != nil {
			return nil, fmt.Errorf("scanning book file: %w", err)
		}
		if fileModAt.Valid {
			f.FileModifiedAt = &fileModAt.Time
		}
		files = append(files, f)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterating book files: %w", err)
	}
	if files == nil {
		files = []*BookFile{}
	}
	return files, nil
}

func (r *SQLiteStorageEngine) GetBookFileByID(ctx context.Context, id string) (*BookFile, error) {
	query := `
		SELECT id, book_id, file_type, file_path, file_size_bytes, duration_seconds, bitrate_kbps, page_count, text_layer_status, mime_type, file_modified_at, created_at
		FROM book_files
		WHERE id = ?
	`
	f := &BookFile{}
	var fileModAt sql.NullTime
	err := r.db.QueryRowContext(ctx, query, id).Scan(&f.ID, &f.BookID, &f.FileType, &f.FilePath, &f.FileSizeBytes, &f.DurationSeconds, &f.BitrateKbps, &f.PageCount, &f.TextLayerStatus, &f.MimeType, &fileModAt, &f.CreatedAt)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting book file by ID: %w", err)
	}
	if fileModAt.Valid {
		f.FileModifiedAt = &fileModAt.Time
	}
	return f, nil
}

func (r *SQLiteStorageEngine) GetBookFileByFilePath(ctx context.Context, filePath string) (*BookFile, error) {
	query := `
		SELECT id, book_id, file_type, file_path, file_size_bytes, duration_seconds, bitrate_kbps, page_count, text_layer_status, mime_type, file_modified_at, created_at
		FROM book_files
		WHERE file_path = ?
		LIMIT 1
	`
	f := &BookFile{}
	var fileModAt sql.NullTime
	err := r.db.QueryRowContext(ctx, query, filePath).Scan(
		&f.ID, &f.BookID, &f.FileType, &f.FilePath, &f.FileSizeBytes, &f.DurationSeconds, &f.BitrateKbps, &f.PageCount, &f.TextLayerStatus, &f.MimeType, &fileModAt, &f.CreatedAt,
	)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting book file by file path: %w", err)
	}
	if fileModAt.Valid {
		f.FileModifiedAt = &fileModAt.Time
	}
	return f, nil
}

func (r *SQLiteStorageEngine) DeleteBookFile(ctx context.Context, id string) error {
	_ = r.DeleteChaptersByBookFileID(ctx, id)
	res, err := r.db.ExecContext(ctx, "DELETE FROM book_files WHERE id = ?", id)
	if err != nil {
		return fmt.Errorf("deleting book file: %w", err)
	}
	affected, _ := res.RowsAffected()
	if affected == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *SQLiteStorageEngine) DeleteBookFilesByBookID(ctx context.Context, bookID string) error {
	_, err := r.db.ExecContext(ctx, "DELETE FROM book_files WHERE book_id = ?", bookID)
	if err != nil {
		return fmt.Errorf("deleting book files: %w", err)
	}
	return nil
}

// --- Audiobook Progress ---

func (r *SQLiteStorageEngine) UpsertAudiobookProgress(ctx context.Context, progress *AudiobookProgress) error {
	if progress.ID == "" {
		progress.ID = ulid.New()
	}
	now := time.Now().UTC()
	if progress.CreatedAt.IsZero() {
		progress.CreatedAt = now
	}
	progress.UpdatedAt = now

	query := `
		INSERT INTO audiobook_progress (id, book_id, user_id, position_seconds, speed, is_completed, created_at, updated_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT (book_id, user_id) DO UPDATE SET
			position_seconds = excluded.position_seconds,
			speed = excluded.speed,
			is_completed = excluded.is_completed,
			updated_at = excluded.updated_at
	`
	_, err := r.db.ExecContext(ctx, query,
		progress.ID,
		progress.BookID,
		progress.UserID,
		progress.PositionSeconds,
		progress.Speed,
		progress.IsCompleted,
		progress.CreatedAt,
		progress.UpdatedAt,
	)
	if err != nil {
		return fmt.Errorf("upserting audiobook progress: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) GetAudiobookProgress(ctx context.Context, bookID string, userID string) (*AudiobookProgress, error) {
	query := `
		SELECT id, book_id, user_id, position_seconds, speed, is_completed, created_at, updated_at
		FROM audiobook_progress
		WHERE book_id = ? AND user_id = ?
	`

	p := &AudiobookProgress{}
	err := r.db.QueryRowContext(ctx, query, bookID, userID).Scan(
		&p.ID,
		&p.BookID,
		&p.UserID,
		&p.PositionSeconds,
		&p.Speed,
		&p.IsCompleted,
		&p.CreatedAt,
		&p.UpdatedAt,
	)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting audiobook progress: %w", err)
	}
	return p, nil
}

func (r *SQLiteStorageEngine) DeleteAudiobookProgress(ctx context.Context, bookID string, userID string) error {
	query := `DELETE FROM audiobook_progress WHERE book_id = ? AND user_id = ?`
	_, err := r.db.ExecContext(ctx, query, bookID, userID)
	if err != nil {
		return fmt.Errorf("deleting audiobook progress: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) TransferAudiobookProgress(ctx context.Context, fromBookID, toBookID string) error {
	query := `
		SELECT id, book_id, user_id, position_seconds, speed, is_completed, created_at, updated_at
		FROM audiobook_progress
		WHERE book_id = ?
	`
	rows, err := r.db.QueryContext(ctx, query, fromBookID)
	if err != nil {
		return fmt.Errorf("querying audiobook progress to transfer: %w", err)
	}
	defer rows.Close()

	var fromProgress []*AudiobookProgress
	for rows.Next() {
		p := &AudiobookProgress{}
		if err := rows.Scan(&p.ID, &p.BookID, &p.UserID, &p.PositionSeconds, &p.Speed, &p.IsCompleted, &p.CreatedAt, &p.UpdatedAt); err != nil {
			return fmt.Errorf("scanning audiobook progress: %w", err)
		}
		fromProgress = append(fromProgress, p)
	}
	if err := rows.Err(); err != nil {
		return fmt.Errorf("iterating audiobook progress: %w", err)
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

func (r *SQLiteStorageEngine) GetPluginState(ctx context.Context, name string) (*PluginState, error) {
	query := `
		SELECT name, enabled, installed_version, cached_manifest_json, created_at, updated_at
		FROM plugins_state
		WHERE name = ?
	`
	st := &PluginState{}
	var enabledInt int
	err := r.db.QueryRowContext(ctx, query, name).Scan(
		&st.Name,
		&enabledInt,
		&st.InstalledVersion,
		&st.CachedManifestJSON,
		&st.CreatedAt,
		&st.UpdatedAt,
	)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting plugin state: %w", err)
	}
	st.Enabled = enabledInt != 0
	return st, nil
}

func (r *SQLiteStorageEngine) ListPluginStates(ctx context.Context) ([]*PluginState, error) {
	query := `
		SELECT name, enabled, installed_version, cached_manifest_json, created_at, updated_at
		FROM plugins_state
		ORDER BY name ASC
	`
	rows, err := r.db.QueryContext(ctx, query)
	if err != nil {
		return nil, fmt.Errorf("listing plugin states: %w", err)
	}
	defer rows.Close()

	var res []*PluginState
	for rows.Next() {
		st := &PluginState{}
		var enabledInt int
		if err := rows.Scan(
			&st.Name,
			&enabledInt,
			&st.InstalledVersion,
			&st.CachedManifestJSON,
			&st.CreatedAt,
			&st.UpdatedAt,
		); err != nil {
			return nil, fmt.Errorf("scanning plugin state: %w", err)
		}
		st.Enabled = enabledInt != 0
		res = append(res, st)
	}
	return res, rows.Err()
}

func (r *SQLiteStorageEngine) UpsertPluginState(ctx context.Context, state *PluginState) error {
	now := time.Now().UTC()
	if state.CreatedAt.IsZero() {
		state.CreatedAt = now
	}
	state.UpdatedAt = now
	if state.CachedManifestJSON == "" {
		state.CachedManifestJSON = "{}"
	}
	enabledInt := 0
	if state.Enabled {
		enabledInt = 1
	}

	query := `
		INSERT INTO plugins_state (name, enabled, installed_version, cached_manifest_json, created_at, updated_at)
		VALUES (?, ?, ?, ?, ?, ?)
		ON CONFLICT (name) DO UPDATE SET
			enabled = excluded.enabled,
			installed_version = excluded.installed_version,
			cached_manifest_json = excluded.cached_manifest_json,
			updated_at = excluded.updated_at
	`
	_, err := r.db.ExecContext(ctx, query,
		state.Name,
		enabledInt,
		state.InstalledVersion,
		state.CachedManifestJSON,
		state.CreatedAt,
		state.UpdatedAt,
	)
	if err != nil {
		return fmt.Errorf("upserting plugin state: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) DeletePluginState(ctx context.Context, name string) error {
	_, err := r.db.ExecContext(ctx, "DELETE FROM plugins_state WHERE name = ?", name)
	if err != nil {
		return fmt.Errorf("deleting plugin state: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) GetPluginUserConfig(ctx context.Context, userID, pluginName string) (*PluginUserConfig, error) {
	query := `
		SELECT id, user_id, plugin_name, config_json, created_at, updated_at
		FROM plugin_configs
		WHERE user_id = ? AND plugin_name = ?
	`
	cfg := &PluginUserConfig{}
	err := r.db.QueryRowContext(ctx, query, userID, pluginName).Scan(
		&cfg.ID,
		&cfg.UserID,
		&cfg.PluginName,
		&cfg.ConfigJSON,
		&cfg.CreatedAt,
		&cfg.UpdatedAt,
	)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting plugin user config: %w", err)
	}
	return cfg, nil
}

func (r *SQLiteStorageEngine) UpsertPluginUserConfig(ctx context.Context, cfg *PluginUserConfig) error {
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

	query := `
		INSERT INTO plugin_configs (id, user_id, plugin_name, config_json, created_at, updated_at)
		VALUES (?, ?, ?, ?, ?, ?)
		ON CONFLICT (user_id, plugin_name) DO UPDATE SET
			config_json = excluded.config_json,
			updated_at = excluded.updated_at
	`
	_, err := r.db.ExecContext(ctx, query,
		cfg.ID,
		cfg.UserID,
		cfg.PluginName,
		cfg.ConfigJSON,
		cfg.CreatedAt,
		cfg.UpdatedAt,
	)
	if err != nil {
		return fmt.Errorf("upserting plugin user config: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) DeletePluginUserConfig(ctx context.Context, userID, pluginName string) error {
	_, err := r.db.ExecContext(ctx, "DELETE FROM plugin_configs WHERE user_id = ? AND plugin_name = ?", userID, pluginName)
	if err != nil {
		return fmt.Errorf("deleting plugin user config: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) UpsertBookSource(ctx context.Context, src *BookSource) error {
	if src.ID == "" {
		src.ID = ulid.New()
	}
	now := time.Now().UTC()
	if src.CreatedAt.IsZero() {
		src.CreatedAt = now
	}
	src.UpdatedAt = now

	query := `
		INSERT INTO book_sources (id, plugin_name, external_id, upload_job_id, book_id, metadata_json, created_at, updated_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT (plugin_name, external_id) DO UPDATE SET
			upload_job_id = COALESCE(excluded.upload_job_id, book_sources.upload_job_id),
			book_id = COALESCE(excluded.book_id, book_sources.book_id),
			metadata_json = COALESCE(excluded.metadata_json, book_sources.metadata_json),
			updated_at = excluded.updated_at
	`
	_, err := r.db.ExecContext(ctx, query,
		src.ID,
		src.PluginName,
		src.ExternalID,
		src.UploadJobID,
		src.BookID,
		src.MetadataJSON,
		src.CreatedAt,
		src.UpdatedAt,
	)
	if err != nil {
		return fmt.Errorf("upserting book source: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) GetBookSourcesByExternalIDs(ctx context.Context, pluginName string, externalIDs []string) ([]*BookSource, error) {
	if len(externalIDs) == 0 {
		return nil, nil
	}
	placeholders := make([]string, len(externalIDs))
	args := make([]any, 0, len(externalIDs)+1)
	args = append(args, pluginName)
	for i, id := range externalIDs {
		placeholders[i] = "?"
		args = append(args, id)
	}
	query := fmt.Sprintf(`
		SELECT id, plugin_name, external_id, upload_job_id, book_id, metadata_json, created_at, updated_at
		FROM book_sources
		WHERE plugin_name = ? AND external_id IN (%s)
	`, strings.Join(placeholders, ","))
	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("querying book sources: %w", err)
	}
	defer rows.Close()

	var res []*BookSource
	for rows.Next() {
		src := &BookSource{}
		if err := rows.Scan(
			&src.ID,
			&src.PluginName,
			&src.ExternalID,
			&src.UploadJobID,
			&src.BookID,
			&src.MetadataJSON,
			&src.CreatedAt,
			&src.UpdatedAt,
		); err != nil {
			return nil, fmt.Errorf("scanning book source: %w", err)
		}
		res = append(res, src)
	}
	return res, rows.Err()
}

func (r *SQLiteStorageEngine) LinkBookSourceByUploadJob(ctx context.Context, uploadJobID, bookID string) error {
	now := time.Now().UTC()
	_, err := r.db.ExecContext(ctx,
		"UPDATE book_sources SET book_id = ?, updated_at = ? WHERE upload_job_id = ?",
		bookID, now, uploadJobID,
	)
	if err != nil {
		return fmt.Errorf("linking book source by upload job: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) DeleteUncommittedBookSourceByUploadJob(ctx context.Context, uploadJobID string) error {
	_, err := r.db.ExecContext(ctx,
		"DELETE FROM book_sources WHERE upload_job_id = ? AND book_id IS NULL",
		uploadJobID,
	)
	if err != nil {
		return fmt.Errorf("deleting uncommitted book source: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) GetRecapCache(ctx context.Context, bookID string, chapterIndex int, paragraphOffset int) (*RecapCacheEntry, error) {
	query := `
		SELECT book_id, chapter_index, paragraph_offset, content, created_at
		FROM recap_cache
		WHERE book_id = ? AND chapter_index = ? AND paragraph_offset = ?
	`
	entry := &RecapCacheEntry{}
	err := r.db.QueryRowContext(ctx, query, bookID, chapterIndex, paragraphOffset).Scan(
		&entry.BookID,
		&entry.ChapterIndex,
		&entry.ParagraphOffset,
		&entry.Content,
		&entry.CreatedAt,
	)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, fmt.Errorf("getting recap cache: %w", err)
	}
	return entry, nil
}

func (r *SQLiteStorageEngine) UpsertRecapCache(ctx context.Context, entry *RecapCacheEntry) error {
	if entry.CreatedAt.IsZero() {
		entry.CreatedAt = time.Now().UTC()
	}

	query := `
		INSERT INTO recap_cache (book_id, chapter_index, paragraph_offset, content, created_at)
		VALUES (?, ?, ?, ?, ?)
		ON CONFLICT (book_id, chapter_index, paragraph_offset) DO UPDATE SET
			content = excluded.content,
			created_at = excluded.created_at
	`
	_, err := r.db.ExecContext(ctx, query,
		entry.BookID,
		entry.ChapterIndex,
		entry.ParagraphOffset,
		entry.Content,
		entry.CreatedAt,
	)
	if err != nil {
		return fmt.Errorf("upserting recap cache: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) DeleteRecapCacheByBook(ctx context.Context, bookID string) error {
	if _, err := r.db.ExecContext(ctx, "DELETE FROM recap_cache WHERE book_id = ?", bookID); err != nil {
		return fmt.Errorf("deleting recap cache by book: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) DeleteExpiredStagedUploadJobs(ctx context.Context, olderThan time.Time) ([]*UploadJob, error) {
	rows, err := r.db.QueryContext(ctx, `
		SELECT id, filename, staged_path, status, metadata, has_cover, book_id, error_message, created_at, updated_at
		FROM upload_jobs
		WHERE status = 'staged' AND created_at < ?
	`, olderThan.UTC())
	if err != nil {
		return nil, fmt.Errorf("querying expired staged upload jobs: %w", err)
	}
	defer rows.Close()

	var expired []*UploadJob
	for rows.Next() {
		j := &UploadJob{}
		if err := rows.Scan(&j.ID, &j.Filename, &j.StagedPath, &j.Status, &j.Metadata, &j.HasCover, &j.BookID, &j.ErrorMessage, &j.CreatedAt, &j.UpdatedAt); err != nil {
			return nil, fmt.Errorf("scanning expired staged upload job: %w", err)
		}
		expired = append(expired, j)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterating expired staged upload jobs: %w", err)
	}
	if len(expired) == 0 {
		return []*UploadJob{}, nil
	}

	if _, err := r.db.ExecContext(ctx, "DELETE FROM upload_jobs WHERE status = 'staged' AND created_at < ?", olderThan.UTC()); err != nil {
		return nil, fmt.Errorf("deleting expired staged upload jobs: %w", err)
	}
	return expired, nil
}

// --- Unified Ebook / PDF Reading Progress ---

func (r *SQLiteStorageEngine) UpsertReadingProgress(ctx context.Context, progress *ReadingProgress) error {
	if progress.ID == "" {
		progress.ID = ulid.New()
	}
	if progress.Format == "" {
		progress.Format = "epub"
	}
	progress.UpdatedAt = time.Now().UTC()

	query := `
		INSERT INTO reading_progress (id, book_id, user_id, format, file_id, chapter_index, page_number, total_pages, progress, updated_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT (book_id, user_id, format) DO UPDATE SET
			file_id = excluded.file_id,
			chapter_index = excluded.chapter_index,
			page_number = excluded.page_number,
			total_pages = excluded.total_pages,
			progress = excluded.progress,
			updated_at = excluded.updated_at
	`
	_, err := r.db.ExecContext(ctx, query,
		progress.ID,
		progress.BookID,
		progress.UserID,
		progress.Format,
		progress.FileID,
		progress.ChapterIndex,
		progress.PageNumber,
		progress.TotalPages,
		progress.Progress,
		progress.UpdatedAt,
	)
	if err != nil {
		return fmt.Errorf("upserting reading progress: %w", err)
	}
	return nil
}

func (r *SQLiteStorageEngine) GetReadingProgress(ctx context.Context, userID, bookID string) ([]*ReadingProgress, error) {
	query := `
		SELECT id, book_id, user_id, format, file_id, chapter_index, page_number, total_pages, progress, updated_at
		FROM reading_progress
		WHERE user_id = ? AND book_id = ?
		ORDER BY updated_at DESC
	`
	rows, err := r.db.QueryContext(ctx, query, userID, bookID)
	if err != nil {
		return nil, fmt.Errorf("querying reading progress: %w", err)
	}
	defer rows.Close()

	var out []*ReadingProgress
	for rows.Next() {
		rp := &ReadingProgress{}
		if err := rows.Scan(&rp.ID, &rp.BookID, &rp.UserID, &rp.Format, &rp.FileID, &rp.ChapterIndex, &rp.PageNumber, &rp.TotalPages, &rp.Progress, &rp.UpdatedAt); err != nil {
			return nil, fmt.Errorf("scanning reading progress: %w", err)
		}
		out = append(out, rp)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterating reading progress: %w", err)
	}
	if out == nil {
		out = []*ReadingProgress{}
	}
	return out, nil
}

func (r *SQLiteStorageEngine) GetReadingProgressBatch(ctx context.Context, userID string, bookIDs []string) (map[string][]*ReadingProgress, error) {
	result := make(map[string][]*ReadingProgress)
	cleanIDs := nonEmptyStrings(bookIDs)
	if len(cleanIDs) == 0 {
		return result, nil
	}

	query := `
		SELECT id, book_id, user_id, format, file_id, chapter_index, page_number, total_pages, progress, updated_at
		FROM reading_progress
		WHERE user_id = ? AND book_id IN (` + placeholders(len(cleanIDs)) + `)
		ORDER BY updated_at DESC
	`
	args := make([]any, 0, 1+len(cleanIDs))
	args = append(args, userID)
	for _, id := range cleanIDs {
		args = append(args, id)
	}

	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("querying reading progress batch: %w", err)
	}
	defer rows.Close()

	for rows.Next() {
		rp := &ReadingProgress{}
		if err := rows.Scan(&rp.ID, &rp.BookID, &rp.UserID, &rp.Format, &rp.FileID, &rp.ChapterIndex, &rp.PageNumber, &rp.TotalPages, &rp.Progress, &rp.UpdatedAt); err != nil {
			return nil, fmt.Errorf("scanning reading progress batch: %w", err)
		}
		result[rp.BookID] = append(result[rp.BookID], rp)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterating reading progress batch: %w", err)
	}
	return result, nil
}

func (r *SQLiteStorageEngine) TransferReadingProgress(ctx context.Context, fromBookID, toBookID string) error {
	// Transfer rows that do not conflict with existing (toBookID, user_id, format), keeping the newer updated_at on conflict.
	rows, err := r.db.QueryContext(ctx, `
		SELECT id, user_id, format, file_id, chapter_index, page_number, total_pages, progress, updated_at
		FROM reading_progress
		WHERE book_id = ?
	`, fromBookID)
	if err != nil {
		return fmt.Errorf("querying source reading progress: %w", err)
	}
	defer rows.Close()

	var source []*ReadingProgress
	for rows.Next() {
		rp := &ReadingProgress{BookID: toBookID}
		if err := rows.Scan(&rp.ID, &rp.UserID, &rp.Format, &rp.FileID, &rp.ChapterIndex, &rp.PageNumber, &rp.TotalPages, &rp.Progress, &rp.UpdatedAt); err != nil {
			return fmt.Errorf("scanning source reading progress: %w", err)
		}
		source = append(source, rp)
	}
	if err := rows.Err(); err != nil {
		return fmt.Errorf("iterating source reading progress: %w", err)
	}

	for _, rp := range source {
		_, err := r.db.ExecContext(ctx, `
			INSERT INTO reading_progress (id, book_id, user_id, format, file_id, chapter_index, page_number, total_pages, progress, updated_at)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
			ON CONFLICT (book_id, user_id, format) DO UPDATE SET
				file_id = CASE WHEN excluded.updated_at > reading_progress.updated_at THEN excluded.file_id ELSE reading_progress.file_id END,
				chapter_index = CASE WHEN excluded.updated_at > reading_progress.updated_at THEN excluded.chapter_index ELSE reading_progress.chapter_index END,
				page_number = CASE WHEN excluded.updated_at > reading_progress.updated_at THEN excluded.page_number ELSE reading_progress.page_number END,
				total_pages = CASE WHEN excluded.updated_at > reading_progress.updated_at THEN excluded.total_pages ELSE reading_progress.total_pages END,
				progress = CASE WHEN excluded.updated_at > reading_progress.updated_at THEN excluded.progress ELSE reading_progress.progress END,
				updated_at = CASE WHEN excluded.updated_at > reading_progress.updated_at THEN excluded.updated_at ELSE reading_progress.updated_at END
		`, ulid.New(), toBookID, rp.UserID, rp.Format, rp.FileID, rp.ChapterIndex, rp.PageNumber, rp.TotalPages, rp.Progress, rp.UpdatedAt)
		if err != nil {
			return fmt.Errorf("transferring reading progress: %w", err)
		}
	}
	_, err = r.db.ExecContext(ctx, "DELETE FROM reading_progress WHERE book_id = ?", fromBookID)
	if err != nil {
		return fmt.Errorf("cleaning transferred reading progress: %w", err)
	}
	return nil
}


