-- End-to-end PDF support & unified cross-device reading progress (PostgreSQL)

ALTER TABLE book_files ADD COLUMN IF NOT EXISTS text_layer_status TEXT;

ALTER TABLE chapters ADD COLUMN IF NOT EXISTS book_file_id TEXT REFERENCES book_files(id) ON DELETE CASCADE;
ALTER TABLE chapters ADD COLUMN IF NOT EXISTS source_format TEXT NOT NULL DEFAULT 'epub';
CREATE INDEX IF NOT EXISTS idx_chapters_book_source_format ON chapters(book_id, source_format, chapter_index);

ALTER TABLE paragraphs ADD COLUMN IF NOT EXISTS start_page INTEGER;
ALTER TABLE paragraphs ADD COLUMN IF NOT EXISTS end_page INTEGER;

ALTER TABLE highlights ADD COLUMN IF NOT EXISTS format TEXT NOT NULL DEFAULT 'epub';
ALTER TABLE highlights ADD COLUMN IF NOT EXISTS book_file_id TEXT REFERENCES book_files(id) ON DELETE CASCADE;
ALTER TABLE highlights ADD COLUMN IF NOT EXISTS page_number INTEGER;

ALTER TABLE bookmarks ADD COLUMN IF NOT EXISTS format TEXT NOT NULL DEFAULT 'epub';
ALTER TABLE bookmarks ADD COLUMN IF NOT EXISTS book_file_id TEXT REFERENCES book_files(id) ON DELETE CASCADE;
ALTER TABLE bookmarks ADD COLUMN IF NOT EXISTS page_number INTEGER;
ALTER TABLE bookmarks ADD COLUMN IF NOT EXISTS location TEXT;

CREATE TABLE IF NOT EXISTS reading_progress (
    id TEXT PRIMARY KEY,
    book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    user_id TEXT NOT NULL DEFAULT '',
    format TEXT NOT NULL,
    file_id TEXT REFERENCES book_files(id) ON DELETE SET NULL,
    chapter_index INTEGER,
    page_number INTEGER,
    total_pages INTEGER,
    progress DOUBLE PRECISION NOT NULL DEFAULT 0,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE(book_id, user_id, format)
);

CREATE INDEX IF NOT EXISTS idx_reading_progress_user_book ON reading_progress(user_id, book_id);
