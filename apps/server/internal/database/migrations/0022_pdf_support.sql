-- End-to-end PDF support & unified cross-device reading progress (SQLite)

ALTER TABLE book_files ADD COLUMN text_layer_status TEXT;

ALTER TABLE chapters ADD COLUMN book_file_id TEXT REFERENCES book_files(id) ON DELETE CASCADE;
ALTER TABLE chapters ADD COLUMN source_format TEXT NOT NULL DEFAULT 'epub';
CREATE INDEX IF NOT EXISTS idx_chapters_book_source_format ON chapters(book_id, source_format, chapter_index);

ALTER TABLE paragraphs ADD COLUMN start_page INTEGER;
ALTER TABLE paragraphs ADD COLUMN end_page INTEGER;

ALTER TABLE highlights ADD COLUMN format TEXT NOT NULL DEFAULT 'epub';
ALTER TABLE highlights ADD COLUMN book_file_id TEXT REFERENCES book_files(id) ON DELETE CASCADE;
ALTER TABLE highlights ADD COLUMN page_number INTEGER;

ALTER TABLE bookmarks ADD COLUMN format TEXT NOT NULL DEFAULT 'epub';
ALTER TABLE bookmarks ADD COLUMN book_file_id TEXT REFERENCES book_files(id) ON DELETE CASCADE;
ALTER TABLE bookmarks ADD COLUMN page_number INTEGER;
ALTER TABLE bookmarks ADD COLUMN location TEXT;

CREATE TABLE IF NOT EXISTS reading_progress (
    id TEXT PRIMARY KEY,
    book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    user_id TEXT NOT NULL DEFAULT '',
    format TEXT NOT NULL,
    file_id TEXT REFERENCES book_files(id) ON DELETE SET NULL,
    chapter_index INTEGER,
    page_number INTEGER,
    total_pages INTEGER,
    progress REAL NOT NULL DEFAULT 0,
    updated_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE(book_id, user_id, format)
);

CREATE INDEX IF NOT EXISTS idx_reading_progress_user_book ON reading_progress(user_id, book_id);
