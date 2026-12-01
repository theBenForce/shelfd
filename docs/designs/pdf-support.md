# End-to-End PDF Support for Shelfd and Shelf

*   **Author:** Ben Force
*   **Status:** Proposed
*   **Date:** 2026-11-29

---

## Overview

Shelfd (`apps/server`, the self-hosted Go ebook and audiobook server) and Shelf (`apps/app`, the Flutter client shipped as a bundled Web dashboard and an Android application under `com.justwriteapps.shelfd`) currently index, stream, and render reflowable EPUBs, fixed-layout (`pre-paginated`) EPUBs, and multi-format audiobooks (`.m4b`, `.m4a`, `.mp3`, `.flac`). Self-hosted libraries shared with [Audiobookshelf](https://www.audiobookshelf.org/) also contain standalone PDF books, academic papers, technical manuals, dual-format `EPUB + PDF` folders, and audiobook companion PDFs (such as fantasy maps, reference booklets, and liner notes). Today, standalone PDFs fail ingestion during library scans, `.pdf` uploads are rejected, and companion PDFs can only be exported as raw file downloads.

This design adds PDF ingestion, search indexing, byte-range streaming, and in-app reading across Shelfd and Shelf while keeping shared `/library` directories free of generated sidecar files and keeping idle Go daemon memory below `50 MB`. Shelfd accepts `.pdf` files during `/library` scans and streaming uploads up to `2 GiB`, enforcing one deterministic `epub > audiobook > pdf` primary-file precedence rule per book directory. Server-side PDF metadata extraction, pixel-bounded page-1 cover rendering (`/data/covers/<book_id>.jpg`), outline partitioning, and per-page text extraction run inside a short-lived WebAssembly PDFium child process with zero host filesystem mounts so child memory mappings are reclaimed on exit. Extracted PDF text populates format-tagged chapters and page-numbered paragraphs for semantic search, keyword search, Book Chat, Synoptic Studio, study decks, NotebookLM exports, and Model Context Protocol (MCP) tools, while scanned image-only PDFs record explicit text-layer status without stalling background queues. Across Web and Android, a dual-dialect reading-progress table synchronizes both `epub` and `pdf` reading positions, and a `pdfrx`-powered PDF reader streams pages progressively over authenticated HTTP byte ranges with normalized text highlights and a two-state `Original` / `Dark OLED` page toggle.

---

## The Problem

People who host Shelfd for technical textbooks, research papers, TTRPG manuals, Calibre dual-format folders, or audiobooks with companion booklets cannot upload, search, or read PDFs inside Shelf. Supporting PDFs fails across four layers of the current stack:

1.  **Broken standalone PDF scanning, lexical scan-order bugs, and delete-and-recreate `book_files` sync.** The directory scanner classifies `.pdf` as primary media, yet the ingester passes every non-audiobook file into the EPUB ZIP parser and fails on every standalone PDF. In multi-file folders, alphabetical directory traversal leaves folders misclassified when a companion `.pdf` sorts before an `.m4b` or `.epub`, while attaching audio to a non-EPUB ebook forces `book_type = "ebook"` and writes sidecar covers into `/library`. In addition, every rescan deletes and recreates all `book_files` rows with fresh ULIDs and null page counts, which would cascade-delete foreign-keyed PDF chapters or annotations.
2.  **Rejected `.pdf` uploads, client upload RAM spikes, and daemon memory/sidecar hazards.** Both the Flutter upload pickers and the Go multipart upload endpoint reject `.pdf` files, and the Flutter client buffers entire files in memory before upload (`4–6 GiB` on a `2 GiB` manual) while the server disables socket read deadlines during streaming uploads. Unlike EPUBs (which bundle a cover image), rendering page 1 of a PDF and decoding CMap/CIDFont text requires a full PDF engine; running WebAssembly PDFium inside the long-lived `shelfd` daemon retains `~256 MB` of monotonic Go/WASM heap, mounts host `"/"` into WASI by default, and violates Audiobookshelf coexistence if cover handlers write generated `cover.jpg` files into `/library`, while running full-book PDF extraction synchronously inside HTTP commit requests exceeds `60s–100s` reverse-proxy read timeouts.
3.  **Format-blind chapter collisions, oversized PDF paragraphs, and silent scanned-PDF failures.** The `chapters` and `paragraphs` tables lack format, file, and page-span attribution. Indexing PDF sections into a dual `EPUB + PDF` book overwrites EPUB spine entries or duplicates search hits, while indexing companion PDF sections into an `Audiobook + Companion PDF` book populates the EPUB spine and causes read-along endpoints to generate interpolated timestamps across companion PDF pages. Furthermore, splitting paragraphs solely on `"\n\n"` produces multi-thousand-token blocks on line-wrapped PDFs that exceed `512`-token local embedding models. Broken PDF CMaps also emit `\x00` bytes that abort PostgreSQL `UTF8` transactions, and scanned PDFs without embedded text leave background indexing status stuck at `0%`.
4.  **No in-app PDF reader, unexposed CORS byte-range headers, 1-year `.wasm` caching, and device-local reading progress.** Shelf has no PDF viewer widget, `BookDetailView` offers only raw file export on PDFs, and reader routes mount only reflowable or fixed-layout EPUB views. Cross-origin Web deployments omit HTTP byte-range headers from CORS configuration (forcing full-file downloads instead of incremental range reads) while serving unhashed `.wasm` assets as `immutable` for 1 year. Finally, ebook reading progress lives only in device-local browser/app storage (and is never persisted by reflowable `ReaderView`), preventing reading position sync across Web and Android.

---

## Goals

*   **Deterministic multi-format ingestion and sidecar-clean `/library` storage:** Ingest standalone PDFs, dual `EPUB + PDF` folders, and `Audiobook + Companion PDF` folders under one `epub > audiobook > pdf` precedence rule across scan, upload, audio attachment, file deletion, and book merging, reconciling `book_files` rows in place without writing generated sidecars into `/library` or mutating `.pdf` files.
*   **Fault-isolated `< 50 MB` idle daemon footprint and non-blocking PDF commits:** Run WebAssembly PDFium inside a short-lived, zero-filesystem-mount child process with separate interactive staging and batch extraction lanes, bounded child memory and output sizes, and asynchronous background upload-commit execution so daemon memory stays below `50 MB` and HTTP requests do not time out behind reverse proxies.
*   **Page-attributed search/AI indexing, UTF-8 byte-bounded chunks, and explicit scanned-PDF handling:** Partition PDF outlines (or fixed `20`-page fallback windows) into non-empty format-tagged chapters and `<= 1,000`-UTF-8-byte page-numbered paragraphs for `p. N` / `pp. N–M` citations across Search, Synoptic Studio, Book Chat, study decks, NotebookLM, and MCP tools, while recording `text_layer_status` so scanned PDFs finish indexing cleanly at `100%`.
*   **Unified cross-device reading progress and CORS HTTP byte-range delivery:** Persist `epub` and `pdf` reading positions per user in SQLite and PostgreSQL with batched catalog hydration and one-time local-storage migration, expose HTTP byte-range and conditional headers across CORS, and serve `.wasm` and `.mjs` Web worker assets with `must-revalidate` cache headers.
*   **Cross-platform `pdfrx` reader on air-gapped Web and 16 KB-aligned Android:** Deliver progressive byte-range PDF rendering, continuous scroll and two-page spreads, outline and page-jump navigation, in-PDF text search, page bookmarks, 60fps normalized highlights with notes, a decoupled `Original` / `Dark OLED` page toggle, companion audio controls, and automatic native disk-cache purge on sign-out or session expiry.

---

## Non-Goals

*   Mutating `.pdf` files on disk to embed XMP metadata, replacement covers, or PDF `/Annot` highlight objects.
*   Freehand stylus ink drawing, polygon/shape markup, or interactive PDF form (`AcroForm` / `XFA`) filling.
*   Bundling server-side Optical Character Recognition (OCR) engines (such as Tesseract or vision models) inside `shelfd` or the `runtime-minimal` container stage for scanned image-only PDFs.
*   Synthesizing Synchronized Multimedia Integration Language (SMIL) word-level or paragraph-level read-along audio timelines across PDF pages.
*   Maintaining a secondary `PDF.js` WebView viewer stack alongside `pdfrx`, or rewriting existing reflowable `ReaderView` Markdown layout and `FixedLayoutReader` SMIL `WebView` engines.
*   Full offline "Pin to Device" catalog download management beyond `pdfrx`'s bounded native byte-range block cache and direct `.pdf` file export.

---

## Open Questions

None.

---

## Critical User Journeys (CUJs)

### CUJ 1: Streaming Upload and Sidecar-Clean Ingestion of Digital and Scanned PDFs

*   **Given:** A self-hosted Shelfd instance sharing `/library` with Audiobookshelf and a signed-in user on Web or Android with a `350 MB` born-digital textbook PDF and an `80 MB` scanned archival PDF.
*   **When:** The user selects or drops both `.pdf` files in the upload view (or scans `/library`), reviews the staged metadata, page count, and rendered page-1 cover preview, and confirms import.
*   **Then:** Client uploads stream without buffering full files in memory while the server validates `%PDF-` headers within the configured upload byte limit. Confirming a staged PDF enqueues background extraction (`HTTP 202`) so large cross-volume copies and multi-hundred-page parses never trip reverse-proxy timeouts. Once processed, the PDF resides at `/library/<Author>/<Title>/<Title>.pdf`, any newly rendered cover resides at `/data/covers/<book_id>.jpg` with zero generated files in `/library`, the digital textbook is searchable with page-attributed passages (`text_layer_status = 'full'`), and the scanned PDF completes at `100%` queue status (`text_layer_status = 'none'`).

### CUJ 2: Deterministic Coexistence Across Dual `EPUB + PDF` Folders and Audiobook Companion PDFs

*   **Given:** One `/library` folder contains both `Designing Data-Intensive Applications.epub` and `Designing Data-Intensive Applications.pdf`, and a second folder contains `00-World-Map.pdf` alongside `01-Book.m4b`.
*   **When:** Shelfd scans `/library` (or a user attaches audio to an existing standalone PDF) and opens both books in the catalog and player views.
*   **Then:** Directory reconciliation and upload attachment enforce `epub > audiobook > pdf` regardless of lexical filename or upload order while preserving existing `book_files` IDs across rescans. The dual-format book remains primary `epub` (indexing only EPUB chapters to avoid duplicate search hits, while offering **Read EPUB**, **Read PDF**, and an in-reader `EPUB | PDF` switcher). The audiobook remains `book_type = 'audiobook'` without rendering as an EPUB or synthesizing interpolated read-along timestamps, indexes `00-World-Map.pdf` for search, and exposes **Open Companion PDF** / **View PDF** alongside docked audio playback controls.

### CUJ 3: Progressive Byte-Range Reading, Normalized Highlights, Dark OLED Mode, and Cross-Device Progress Sync

*   **Given:** A user opens a `400 MB`, `650`-page technical PDF on Web (`--no-web-resources-cdn`), jumps via the outline drawer to page `240`, highlights a two-column passage with a note, toggles `Dark OLED` page mode, and later opens the same book on Android.
*   **When:** The PDF reader mounts on Web (lazy-loading local `pdfium.wasm` on first open) and later mounts on Android (`16 KB`-aligned native `libpdfium.so`).
*   **Then:** The viewer fetches `HEAD` and `206 Partial Content` byte ranges over authenticated, CORS-exposed stream requests so pages `1` and `240` render without downloading the entire `400 MB` file. Toggling `Dark OLED` darkens page backgrounds while preserving chart hues and leaving highlight overlays untinted without resetting scroll or zoom, multi-column highlights paint at 60fps at identical normalized positions on Web and Android, and server-synced `pdf` reading progress resumes Android at page `240` independently of any `epub` progress on the same book.

### CUJ 4: Page-Accurate Semantic Search, Book Chat, Study Decks, and MCP Agent Access

*   **Given:** A digital PDF with embedded text and a scanned PDF (`text_layer_status = 'none'`) are in the catalog, and a user or connected MCP client queries the library.
*   **When:** The user runs hybrid search or Synoptic Studio, opens **Chat with Book**, triggers **Send to NotebookLM** or **Export Study Deck**, and an MCP client invokes library search and chapter-reading tools.
*   **Then:** Search results, Synoptic Studio citation chips, Book Chat citations, Markdown/Anki study cards, and MCP responses for the digital PDF cite exact page spans (`p. 42` or `pp. 42–44`) that open the PDF reader directly at page `42`. PDF study-deck requests cap synchronous LLM extraction at `<= 5` sections per request (leaving full-book EPUB study exports unchanged), and text-dependent actions on scanned PDFs surface explicit `pdf_no_text_layer` errors or disabled states while still allowing Markdown export of user-created highlights and notes.

---

## Technical Plan (Architecture)

### 1. System Architecture & Data Flows

```mermaid
flowchart TD
  subgraph Ingestion["Upload and Library Scan Pipeline"]
    UP["Streaming Upload (POST /api/v1/books/upload and /stage) or /library Walk"]
    VAL["First-1024B %PDF- Check, LimitReader (2 GiB), Sliding Timeout, and Ranker (epub > audiobook > pdf)"]
    CHILD["Ephemeral Child: shelfd -internal-parse-pdf (go-pdfium v1.19.0 + wazero, empty FSConfig, 2-Lane Slots)"]
    HYG["UTF-8 Sanitization, /Outlines + 20-Page Fallback, max 1000-Byte Chunker, and text_layer_status"]
  end

  subgraph Storage["Shelfd Persistence and Asset Storage"]
    COV["/data/covers/{book_id}.jpg or In-Place /library Sibling Cover (zero generated sidecars)"]
    CACHE["/data/cache/pdfium-wasm-{go}-v1.19.0-{arch} (wazero AOT cache)"]
    DB["SQLite and PostgreSQL (books, book_files, chapters, paragraphs, highlights, bookmarks, reading_progress)"]
    VEC["sqlite-vec Embeddings and FTS5 Index (source_format and start_page..end_page)"]
  end

  subgraph Delivery["HTTP Streaming, AI, and Static Web Serving"]
    RANGE["GET and HEAD /api/v1/books/{id}/files/{fileId}/stream (206 Range + quoted ETag + CORS Expose-Headers)"]
    PROG["GET and POST /api/v1/books/{id}/progress (Unified epub and pdf sync)"]
    AI["Book Chat, Synoptic, Recaps, Study Decks, NotebookLM, and MCP Tools (p. N citations)"]
    SPA["SPAHandler web.go (must-revalidate on *.wasm, *.mjs, and assets/packages/*.js)"]
  end

  subgraph Client["Shelf Flutter Client (Web and Android com.justwriteapps.shelfd)"]
    DISP["BookReaderDispatcher (/books/:bookId/read?format=pdf&fileId={id}&page={N})"]
    PDFRX["PdfReaderView (pdfrx ^3.2.0, preferRangeAccess: true, Bearer header)"]
    SHARED["reader/shared/ + MiniPlayerBar + ScreenWakeLock (KindleSelectionToolbar, Note Sheets)"]
    UX["60fps pagePaintCallbacks (Normalized PdfRects) + Original / Dark OLED Toggle"]
  end

  UP --> VAL
  VAL --> CHILD
  CHILD --> CACHE
  CHILD --> COV
  CHILD --> HYG
  HYG --> DB
  DB --> VEC
  DB --> AI
  DB --> RANGE
  DB --> PROG
  SPA --> PDFRX
  DISP --> PDFRX
  PDFRX --> SHARED
  PDFRX --> UX
  PDFRX --> RANGE
  PDFRX --> PROG
```

### 2. Multi-Format Catalog Precedence & Dual-Dialect Schema

*   **Deterministic Precedence (`epub > audiobook > pdf`) Across Scan, Upload, Delete, and Merge:**
    *   Enforce a single format-priority ranking (`epub > audiobook > pdf > other`) across directory scanning, upload ingestion, audio attachment, file deletion, and book merging:
        *   **Standalone PDF:** `BookType = "ebook"` and `Layout = "pdf"` (distinct from `"pre-paginated"` so pre-paginated EPUB HTML endpoints never attempt ZIP opening on a PDF), with `FilePath` pointing to the `.pdf`. Read-along capability checks require an `.epub` (`Layout != "pdf"`).
        *   **Dual `EPUB + PDF`:** `BookType = "ebook"`, `Layout` from the EPUB, `FilePath` on the `.epub`, and the `.pdf` tracked in `book_files`. Only the `.epub` populates `chapters` and `paragraphs`. Promoting a standalone PDF folder to `epub` deletes prior `'pdf'` chapters, vectors, and recap cache entries; deleting the last `.epub` cleans EPUB chapters, vectors, and recap cache entries, promotes the remaining `.pdf` to `Layout = "pdf"`, and indexes that `.pdf`.
        *   **`Audiobook + Companion PDF` (including attaching audio onto a standalone PDF):** `BookType = "audiobook"`, `FilePath` on the audio track, and companion `.pdf` files tracked in `book_files` and indexed into `'pdf'` `chapters` (with `chapter_index` sequenced monotonically past any existing chapters) and `paragraphs`. Attaching audio to an existing standalone PDF promotes the book to `BookType = "audiobook"` without writing sidecar covers into `/library`.
    *   Reconcile `book_files` rows in place by `(book_id, file_path)` so unchanged files retain their ULIDs, `page_count`, and `text_layer_status` across rescans while pre-existing PDF stubs (`page_count IS NULL` or `text_layer_status IS NULL`) backfill automatically. When merging two books that both contain PDFs, remap foreign-key references from duplicate `book_files` rows onto the surviving `book_files` row before deleting the duplicate book, and explicitly clean `sqlite-vec` virtual-table rows whenever chapters are deleted by file or format.
*   **Additive Dual-Dialect Schema (`SQLite` and `PostgreSQL`):**
    *   Extend `book_files` with nullable `text_layer_status` (`'full' | 'partial' | 'none'`), `chapters` with `book_file_id` (`ON DELETE CASCADE`) and `source_format` (`'epub' | 'pdf'`), and `paragraphs` with nullable 1-based `start_page` and `end_page`. Filter `GetBookSpine` and read-along responses strictly to `source_format = 'epub'`; note that `GetBook` already returns `spine` (EPUB reading order) separately from `chapters` (all chapter metadata, reused by `RecapService` and client chapter pickers).
    *   Keep `highlights` and `bookmarks` book-scoped (matching Shelfd's existing annotation model without partial multi-tenancy), adding `format`, `book_file_id` (`ON DELETE CASCADE`), `page_number`, and `bookmarks.location`.
    *   Add a composite-keyed `reading_progress` table (`UNIQUE(book_id, user_id, format)`) matching `audiobook_progress`'s per-user model, paired with `GET`/`POST /api/v1/books/{id}/progress`, single-query batched `ListBooks` hydration, one-time lazy migration from legacy `SharedPreferences`, and `MergeBooks` transfer.

### 3. Subprocess-Isolated Server PDF Engine & Text Indexing Pipeline

*   **Two-Lane Ephemeral `shelfd -internal-parse-pdf` Child Process:**
    *   `shelfd` intercepts `-internal-parse-pdf` at process entry before opening database or HTTP resources, executing pure-Go WebAssembly PDFium (`klippa-app/go-pdfium v1.19.0` on `wazero`) with an empty WASI filesystem configuration, an OS-allowlist subprocess environment, and a versioned AOT compilation cache under `/data/cache/pdfium-wasm-*`.
    *   Because `wazero` allocates WASM linear memory on the Go heap (`256 MiB` ceiling for full extraction; `128 MiB` for metadata-only), the child sets a `384 MiB` Go soft memory limit (`< 450 MiB` worst-case child RSS) so the Go garbage collector does not thrash once linear memory exceeds `96 MiB`. Full extraction writes bounded output (`<= 32 MiB`) to a temporary result file and the parent ingester inserts `paragraphs` one chapter at a time so daemon RAM stays `< 50 MB`.
    *   The parent `Runner` maintains two independent `1`-slot execution lanes: a fast `--metadata-only` lane (`30s` timeout, `+20s` on cold AOT cache miss) for `POST /api/v1/books/upload/stage` (extracting sanitized `/Info`/XMP metadata, `page_count`, and a `<= 1200x1600` JPEG page-1 cover directly to `<jobID>.cover` when no custom cover exists) and a `1`-slot batch lane (`180s` timeout) for `UploadWorker`, `/library` scans, and background reparses. Confirming a staged PDF in `CommitUploadJob` persists the confirmed metadata onto the upload job, transitions it to `"queued"` on `UploadWorker`, and returns `202 Accepted` (`Book? == null` on the client until SSE completion), avoiding reverse-proxy timeouts on large cross-mount copies and full-book parses.
*   **Sidecar-Clean Cover Persistence, Deterministic Text Partitioning, and UTF-8 Byte-Bounded Chunks:**
    *   Consolidate server cover persistence into one format-aware helper: `/library` scans reference pre-existing sibling `/library/.../cover.*` files in place without rendering page 1, newly rendered or uploaded PDF covers write solely to `/data/covers/<book_id><ext>` without touching `/library`, companion PDF attachments preserve any existing primary book cover, and `DownloadBook` / `UpdateBookMetadata` guard against `.epub`-only assumptions on PDF-backed books.
    *   Flatten nested `/Outlines` (and partition `/Outlines`-absent PDFs or leading front-matter pages in fixed `20`-page windows) into non-overlapping leaf spans encoded as `Href = "page=<startPage>-<endPage>"`. Sanitize per-page text by stripping `\x00` and invalid UTF-8 and normalizing line endings while preserving paragraph and code-line breaks, skipping pages with zero non-whitespace runes or `> 30%` `\uFFFD` characters. Define `text_layer_status` deterministically across full extraction: `'none'` when `validPages == 0`, `'full'` when `validPages == totalPages`, and `'partial'` when `0 < validPages < totalPages`, inserting `'pdf'` `chapters` rows **only when extracted `content_plain` is non-empty** so scanned PDFs naturally produce zero chapters and zero paragraphs without stalling indexing queues.
    *   Cap paragraph splitting at `<= 1,000` UTF-8 bytes on valid rune boundaries (with defense-in-depth `<= 1,000`-byte truncation in `Worker.ProcessBatch`) so English, LaTeX, and 3-byte CJK chunks fit `512`-token local embedding models without swallowing provider `HTTP 400` configuration errors. Guard `ExportBookMarkdown` (`422 pdf_no_text_layer` only when both PDF chapters and user highlights are empty), `plugins/notebooklm` (prior to browser `client_handoff`), `ChatBook` (`systemPrompt`), and PDF `ExportStudyDeck` (`<= 5` sections per synchronous PDF export, leaving EPUB defaults unchanged).

### 4. Streaming Uploads, CORS Byte-Range Delivery, & Air-Gapped Web Serving

*   **Streaming Upload Boundaries and Scoped External Downloads:**
    *   Enforce `SHELFD_STORAGE_MAX_UPLOAD_BYTES` (default `2 GiB` via `io.LimitReader`), `%PDF-` header verification within the first `1,024` bytes, and a sliding `60s` per-read socket idle deadline in `parseStreamingBookUpload` (closing stalled connections without a global upload semaphore), while lazily pruning uncommitted `staged` artifacts older than `24h` during `StageUploadBook`.
    *   Generalize companion matching (`MatchExistingBookForCompanion`) across existing EPUB and audiobook entries (`attach_to_book_id` / `force_separate_book`). Stream client uploads from disk/blob handles without `readAsBytes()`, and hand off external `.pdf` downloads via `MintBookMediaToken` with an optional `60s` TTL (`CastScopeAllowsRequest` extended to `/download` and `/files/{fileId}/download`).
*   **Authenticated HTTP Byte-Range Streaming and Static WASM Caching:**
    *   Harden `AudiobookHandler.StreamBookFile` (`GET` and `HEAD /api/v1/books/{id}/files/{fileId}/stream`) with `resolveStoredPath` containment checks, RFC 7232 double-quoted `ETag`, and `Cache-Control: private, max-age=86400, no-transform`. Expose HTTP range and conditional headers in `CORSMiddleware`, and configure `SPAHandler` (`web.go`) to register `.mjs` (`text/javascript`) and serve `.wasm`, `.mjs`, and `assets/packages/*.js` with `Cache-Control: public, max-age=0, must-revalidate`.

### 5. Cross-Platform `pdfrx` Reader, Normalized Highlights, & Dark OLED Mode

*   **`pdfrx` Platform Isolation, Lazy Web WASM Load, and Shared Reader Chrome:**
    *   Isolate `pdfrx: ^3.2.0` (`sdk: ^3.14.0`) inside `apps/app/lib/ui/features/reader/pdf/` behind an injectable viewport adapter seam so headless Linux `flutter test` suites run without `dart:ffi` `libpdfium.so` loads. Configure `512 MiB` native byte-range block caching on IO (purged on sign-out and `401` session expiry) and keep startup initialization a no-op on Web so `pdfrx`'s bundled local `pdfium.wasm` asset loads lazily when `PdfReaderView` opens.
    *   Expose `has_pdf` and `text_layer_status` on catalog list items alongside hydrated `Book` detail fields (`filePath`, `chapters`, `hasPdf`, `hasExtractableText`), routing all reader paths through `BookReaderDispatcher` (with an `EPUB | PDF` switcher on dual-format books) and sharing extracted `KindleSelectionToolbar`, highlight/note sheets, `MiniPlayerBar`, and existing `screenWakeLockProvider`.
*   **Progressive Viewport, Normalized `PdfRect` Highlights, and 2-State `Original` / `Dark OLED` Toggle:**
    *   `PdfReaderView` streams PDF byte ranges with `Authorization: Bearer` headers (no query-string session tokens), supporting vertical scroll, two-page facing spreads, zoom/pan, hierarchical outlines, page jump, client-mapped `Previously On` recaps, and in-PDF text search.
    *   Selected text fragments convert into normalized `[0..1]` PDF page-box coordinates painted synchronously at 60fps in `pagePaintCallbacks` and tapped via `onGeneralTap` to view or delete notes, while a 1-tap toolbar toggle switches `pageImageColorFilter` between `Original` (`null` default) and an inline hue-preserving `Dark OLED` `4x5` color matrix without re-rasterizing pages, tinting highlights, or losing scroll/zoom state.

---

## Alternatives Considered

### Alternative A: Pure-Go `pdfcpu` + `ledongthuc/pdf` on the Go Server

*   **Pros:** Compiles as pure Go (`+7.9 MB` stripped binary delta and `~3.7 MB` peak Go heap measured on a synthetic multi-page PDF fixture under Go `1.25.0` `linux/amd64`) with zero WebAssembly startup cost.
*   **Cons:** Neither library can rasterize PDF vector graphics, embedded fonts, or typeset pages into page-1 JPEG cover thumbnails, and `ledongthuc/pdf` fails on many PDF 1.5+ compressed object streams (`/ObjStm`) and complex CIDFont / `ToUnicode` CMap tables common in academic papers and textbooks.
*   **Reason for Rejection:** PDF support requires server-side page-1 cover rendering when no sibling `cover.*` file exists in `/library` and accurate CMap text extraction across PDF 1.7+ files without pairing two partial PDF libraries.

### Alternative B: OS `poppler-utils` (`pdftotext` and `pdftoppm`) CLI Subprocesses

*   **Pros:** Adds `0 MB` to the Go binary, uses mature Poppler rendering and text extraction tools, and reclaims child OS RSS on subprocess exit.
*   **Cons:** Adds `poppler-utils`, `libpoppler`, `libcairo2`, `libfreetype6`, and `liblcms2` `apt` packages to both `runtime-minimal` and `runtime-plugins` `Dockerfile` stages, carries GPL-2.0 / GPL-3.0 licensing, and requires every developer machine and CI runner executing `go test ./...` to install host Poppler binaries.
*   **Reason for Rejection:** Running `klippa-app/go-pdfium` inside a self-re-exec `shelfd -internal-parse-pdf` child process reclaims child OS RSS inside a permissive (`MIT / Apache-2.0 / BSD-3-Clause`, non-copyleft) Go binary with zero additional host or container `apt` dependencies beyond `libsqlite3`.

### Alternative C: Cgo `go-fitz` (MuPDF) Native Bindings

*   **Pros:** Fast native C rendering and text extraction in a single library call.
*   **Cons:** MuPDF is licensed under AGPL-3.0 copyleft, adds `25 MB+` of static C/C++ library weight, and complicates multi-architecture (`linux/amd64`, `linux/arm64`, macOS) Cgo cross-compilation alongside `sqlite-vec`.
*   **Reason for Rejection:** AGPL-3.0 licensing and multi-arch C/C++ Cgo cross-compilation overhead make `go-fitz` unsuitable for Shelfd.

### Alternative D: Long-Lived In-Process `go-pdfium` (`wazero`) Pool Inside the Main `shelfd` Daemon Process

*   **Pros:** Avoids `~15–40 ms` `exec.CommandContext` child process spawn and result-file serialization per newly ingested PDF.
*   **Cons:** Inspecting `go-pdfium v1.19.0` (`webassembly/webassembly.go`) and running a local Go `1.25.0` `linux/amd64` probe showed that `FSConfig == nil` mounts the host root filesystem `"/"` into WASI, request methods omit `context.Context` preemption, parsing a single PDF grows `runtime.MemStats.HeapSys` to `~256 MB` whose linear memory lingers in the parent Go heap scavenger, and a container cgroup OOM during a malformed page render kills the entire `shelfd` server rather than failing a single job.
*   **Reason for Rejection:** Self-re-exec `shelfd -internal-parse-pdf` preserves `< 50 MB` idle daemon RAM per [ADR-0022](../decisions/0022-out-of-process-plugin-system-and-catalog-importers.md), enforces zero WASI host mounts, preempts hung loops on context expiry, and contains cgroup OOM kills to the disposable child process.

### Alternative E: Native Browser `<iframe>` or Secondary `PDF.js` Viewer Inside `html_view.dart`

*   **Pros:** Reuses browser or `WebView` HTML rendering without adding native `libpdfium.so` or `pdfium.wasm` assets.
*   **Cons:** Native browser `<iframe>` PDF plugins fail or trigger external file downloads on Android `WebView` and expose zero APIs for Shelf's highlights, spread modes, or `Dark OLED` page filter; maintaining a self-hosted `PDF.js` viewer inside `FixedLayoutReader`'s `buildHtmlFrame` alongside `pdfrx` duplicates text-selection, coordinate-mapping, search, and caching stacks across Web and Android.
*   **Reason for Rejection:** A local prototype build on Flutter `3.50.0` / Dart `3.14.0` validated that `pdfrx ^3.2.0` builds with `--no-web-resources-cdn` (emitting local package WASM assets with zero CDN URLs) and passes Android's `0x4000` (16 KB) ELF `LOAD` alignment check across `arm64-v8a` and `x86_64`, avoiding duplicate viewer maintenance.

### Alternative F: Character-Offset-Only Highlight Locators (`pdf:p.<page>:<startChar>-<endChar>`) or Bookmark-Only PDF Annotations

*   **Pros:** Character-offset strings avoid storing bounding-box arrays; bookmark-only annotations skip text-selection coordinate math altogether.
*   **Cons:** PDF pages store positioned glyph runs rather than canonical linear text, so character offsets alone shift across two-column papers, ligatures, and PDFium updates (requiring async `loadStructuredText()` before painting highlights), whereas bookmark-only annotations drop per-line multi-column text highlighting and AI passage lookup on textbooks and papers.
*   **Reason for Rejection:** `pdfrx 3.2.0`'s `enumerateFragmentBoundingRects()` computes exact per-line `PdfRect` boxes at selection time, allowing normalized `[0..1]` rects (`~150–250` JSON bytes) plus character spans and quote context to render synchronously at 60fps in `pagePaintCallbacks` without coordinate shifts across PDFium upgrades.

### Alternative G: PDF-Only Server `reading_progress` Leaving EPUB Progress in `SharedPreferences`

*   **Pros:** Scopes database and client progress changes to `PdfReaderView` without touching existing EPUB progress code paths.
*   **Cons:** Reflowable `ReaderView` currently never persists reading progress to the server and `BookRepository` overwrites fetched `Book` models from device-local `SharedPreferences`, creating split-brain hydration on `Dual EPUB + PDF` books and leaving EPUB progress unsynced across Web and Android.
*   **Reason for Rejection:** Keying `reading_progress` by `UNIQUE(book_id, user_id, format)` unifies cross-device sync for both `epub` and `pdf` using one composite-keyed table and one-time lazy backfill from legacy `SharedPreferences`.

### Alternative H: Unifying `ReaderView`, `FixedLayoutReader`, and `PdfReaderView` Into One Monolithic Reader Widget

*   **Pros:** Consolidates every reader route under a single `StatefulWidget` class.
*   **Cons:** Rewriting 3,000+ lines of working reflowable Markdown pagination and fixed-layout SMIL `WebView` synchronization introduces regression risk across unrelated EPUB and read-along features.
*   **Reason for Rejection:** Routing through `BookReaderDispatcher` with shared selection-toolbar and note-sheet widgets under `apps/app/lib/ui/features/reader/shared/` (while reusing `MiniPlayerBar` and `screenWakeLockProvider`) shares common reader chrome without destabilizing existing EPUB engines.

---

## Non-Functional Requirements

*   **Security & Privacy:**
    *   **Zero WASI Host Filesystem & Secret Exposure:** `shelfd -internal-parse-pdf` must configure an empty `wazero` filesystem (never `nil`) so PDFium WASM cannot read host paths, and the parent process must supply only an OS-allowlist child environment (`PATH`, `HOME`, `TMPDIR`, `TZ`, `LANG`, `LC_ALL`).
    *   **Upload Stream & Subprocess Memory Bounds:** `parseStreamingBookUpload` must enforce `SHELFD_STORAGE_MAX_UPLOAD_BYTES` (default `2 GiB`, `HTTP 413`), `%PDF-` header validation within the first `1,024` bytes, and a sliding `60s` per-read socket idle timeout. Child PDFium processes must cap cover rendering at `1200x1600` pixels (`<= 7.7 MB` RGBA buffer), cap WASM linear memory at `128 MiB` (`--metadata-only`) / `256 MiB` (`ParseFull`) with a `384 MiB` Go soft memory limit (`< 450 MiB` worst-case child RSS), bound serialized result files to `<= 32 MiB`, and enforce `30s (+20s cold)` / `180s` execution timeouts.
    *   **Authenticated PDF Byte-Range & Cache Isolation:** `StreamBookFile` must enforce `AuthMiddleware` (`Authorization: Bearer` or book-scoped `cast:media:<bookID>` token, omitting `?token=` from `PdfViewer.uri` URLs), cap external download handoff tokens to `60s`, validate paths via `resolveStoredPath`, set `Cache-Control: private, max-age=86400, no-transform`, and never write generated sidecars into `/library`. Native `pdfrx` block caches (`512 MiB` max) and user-scoped local progress caches must be purged on sign-out and `401` session expiry.
    *   **Android Manifest & Binary Constraints:** Adding `pdfrx ^3.2.0` must introduce zero `android.permission.CAMERA` entries and pass CI's `readelf -lW` `>= 0x4000` (16 KB) ELF `LOAD` alignment check across all bundled `.so` libraries (`libpdfium.so` and `libpdfrx_pdfium_gate.so`) on `arm64-v8a` and `x86_64`.
*   **Performance, Cost, & Resource Footprint:**
    *   **Binary & Bundle Size Delta:** Prototype builds on `linux/amd64` (Go `1.25.0`, Flutter `3.50.0`) measured a `~9.5 MB` stripped Go server binary increase (`klippa-app/go-pdfium v1.19.0`), `~5.14 MB` of lazy-loaded Flutter Web static assets (`pdfium.wasm` + worker JS), and `~6.3 MB` in the Android `.aab` (`arm64-v8a` `libpdfium.so`), with zero new Docker `apt` packages in `runtime-minimal` or `runtime-plugins`.
    *   **Daemon Memory & Latency Budgets:** Idle `shelfd` daemon RAM stays `< 50 MB` because `-internal-parse-pdf` exits after each PDF and `Ingester` inserts paragraphs per chapter; warm cached WASM instantiation targets `< 100 ms` (`~97 ms` page-1 JPEG render measured on a `linux/amd64` Go `1.25.0` synthetic PDF fixture); `--metadata-only` upload staging targets `< 300 ms`; and `PdfReaderView` renders arbitrary pages of multi-hundred-MB PDFs via `256 KiB` `206 Partial Content` byte-range fetches without full-file buffering.
    *   **Database & LLM Token Budgets:** `ListBooks` hydrates `reading_progress` in `1` batched SQL query per page (`0` N+1 queries) and `BuildBookListItem` reuses a single `GetBookFilesByBookID` query per book; `ChunkChapterParagraphs` and `ChunkPagedParagraphs` cap every chunk at `<= 1,000` UTF-8 bytes (`<= ~250` English tokens or `<= ~333` 3-byte CJK runes, fitting `512`-token local and `8,192`-token cloud embedding models); scanned PDFs (`validPages == 0`) insert zero chapters and consume `0` embedding tokens; and synchronous `ExportStudyDeck` caps `'pdf'` study-deck generation at `<= 5` sections per request.
*   **Rollout, Phasing, & Rollback:**
    *   Implementation proceeds in 5 sequential, independently compilable and testable phases (Database & Subprocess PDF Engine -> Scanner, Ingester, & Streaming Upload/Range APIs -> Flutter Models, Streaming Upload Client, & Progress Sync -> `pdfrx` Reader, Highlights, & Catalog UI -> Live-Server E2E & CI Verification).
    *   All SQLite (`0022_pdf_support.sql`) and PostgreSQL (`0018_pdf_support.sql`) schema migrations are additive (`ADD COLUMN` with defaults and `CREATE TABLE IF NOT EXISTS`), preserving pure-EPUB and pure-audiobook rows across container image rollbacks. Rolling back to a pre-PDF container image after indexing PDFs causes standalone PDF rows (`Layout = "pdf"`) to log ZIP errors on `/library` rescans and open as empty/plain-text entries in pre-PDF `ReaderView`, while companion PDF `'pdf'` rows in `chapters` would surface in pre-PDF `GetBookSpine` / read-along queries unless an operator runs `DELETE FROM chapters WHERE source_format = 'pdf'` or restores a pre-upgrade database backup prior to rollback.

---

## Risks & Mitigations

*   **Multi-Column, Footnote, & Mathematical Formula Reading-Order Misordering in Extracted Text:**
    *   *Risk:* PDFium's `FPDFText_GetText` extracts text in content-stream / layout order, which can interleave sidebars, footnotes, or dense LaTeX math symbols in two-column academic papers, degrading RAG summary prose even though visual rendering in `pdfrx` is exact.
    *   *Mitigation:* `\x00` and invalid UTF-8 sanitization, `> 30%` `\uFFFD` garbled-page filtering, and `<= 1,000`-UTF-8-byte chunk boundaries contain layout noise to single page-attributed chunks (`p. N`), while clicking any search or chat citation opens `PdfReaderView` directly to the visually rendered page.
*   **Reverse-Proxy Compression, Read Timeouts, or Rate-Limiting on PDF Uploads and Range Streams:**
    *   *Risk:* Misconfigured reverse proxies (Nginx/Traefik/Cloudflare) that apply dynamic gzip/brotli encoding strip `Content-Length` and break `206` byte-range offsets, tiny range requests can trip Traefik rate-limit bursts (`burst=100` in `docker-compose.yml`), and cross-mount `/data` -> `/library` `EXDEV` copies (`2x` transient disk usage up to `4 GiB` on a `2 GiB` upload) plus `180s` full-text extraction exceed `60s–100s` proxy read timeouts if run synchronously on HTTP `POST`.
    *   *Mitigation:* `StreamBookFile` emits `Cache-Control: private, max-age=86400, no-transform` alongside RFC 7232 double-quoted `ETag` and `Accept-Ranges: bytes` headers, `PdfReaderView` fetches `256 KiB` range blocks (`4–8x` fewer requests), and `CommitUploadJob` enqueues confirmed PDF jobs onto `UploadWorker` (`202 Accepted`) so cross-mount `.tmp` copies and `ParseFull` execute asynchronously off the HTTP request connection.
*   **Cold-Start WASM Compilation Latency on Low-Power ARM64 Hardware:**
    *   *Risk:* Compiling `go-pdfium`'s WASM module before the AOT cache exists takes `~4.2s` on a `linux/amd64` server VM (Go `1.25.0`) and multi-second cold compilation on low-power ARM64 NAS CPUs.
    *   *Mitigation:* Persist `wazero`'s AOT compilation cache under `<cache-dir>/pdfium-wasm-<go>-v1.19.0-<arch>` across child invocations and container restarts so compilation runs once per Shelfd/Go upgrade, add `+20s` cold-cache headroom onto `--metadata-only`'s `30s` staging timeout on cache miss, and isolate `--metadata-only` on its own `1`-slot channel so batch scans cannot block interactive staging.
*   **Tone Compression on Full-Bleed Color Photographs Under `Dark OLED` Filter:**
    *   *Risk:* Any linear `4x5` color matrix that maps white (`#FFFFFF`) to dark `#161412` while preserving hue compresses shadow/highlight dynamic range on photographic artbooks and magazines.
    *   *Mitigation:* Default `shelfd_pdf_color_mode` to `Original` (`null` bitmap filter, decoupled from dark `AppShell` chrome) and expose a 1-tap toolbar toggle between `Original` and `Dark OLED` that switches `pageImageColorFilter` at canvas paint time without re-rasterizing pages or losing scroll/zoom position.
*   **Shared-Mount Disk Pressure From Abandoned Staged Uploads:**
    *   *Risk:* Abandoned browser tabs staging `1–2 GiB` PDFs via `POST /api/v1/books/upload/stage` without confirming import, or stalled mobile upload connections, could hold open descriptors or accumulate files on `/data`.
    *   *Mitigation:* Enforce a sliding `60s` per-read idle timeout in `parseStreamingBookUpload`, delete staged files on `DELETE /api/v1/books/upload/jobs/{id}` or worker completion, and lazily prune uncommitted `staged` jobs and `/data/uploads/<jobID>*` files older than `24h` whenever `StageUploadBook` runs.

---

## Additional Resources

*   [android-release-self-hosted-sign-in.md](./android-release-self-hosted-sign-in.md) — Android `.aab` 16 KB ELF alignment gate, `Authorization: Bearer` native media headers, and book-scoped `cast:media:<bookID>` JWT design.
*   [TECHNICAL_DESIGN_DOCUMENT.md](../TECHNICAL_DESIGN_DOCUMENT.md) — Core Shelfd storage, ingestion, and MCP server architecture.
*   [audiobook-support-plan.md](../audiobook-support-plan.md) — Multi-file `book_files` table (`0013_audiobook_support.sql`) and audiobook HTTP byte-range streaming design (`StreamBookFile` lives in `apps/server/internal/api/audiobooks.go`).
*   [0003-storage-decoupling-audiobookshelf-compatibility.md](../decisions/0003-storage-decoupling-audiobookshelf-compatibility.md) — Shared `/library` sidecar-clean Audiobookshelf coexistence guarantee.
*   [0010-single-container-docker-and-homelab-deployment.md](../decisions/0010-single-container-docker-and-homelab-deployment.md) — Single-container packaging and memory constraints.
*   [0022-out-of-process-plugin-system-and-catalog-importers.md](../decisions/0022-out-of-process-plugin-system-and-catalog-importers.md) — Precedent for isolating heavy runtime sandboxes outside the long-lived Go daemon process.

---

## Future Improvements

*   **Out-of-Process OCR & Vision Plugin Hook for Scanned PDFs:** Expose `book_files` rows with `text_layer_status IN ('none', 'partial')` to optional out-of-process `@thebenforce/shelfd-plugin-sdk` OCR/vision plugins (such as external Surya, Marker, or cloud vision endpoints) to backfill `chapters` and `paragraphs` without bloating `runtime-minimal`.
*   **Layout-Aware Header/Footer Stripping & Additional Page Tint Presets:** Evaluate bounding-box-aware running-header/footer suppression and optional warm paper tint presets (`Bone` / `Sepia`) if user feedback on scanned/typeset PDFs demonstrates demand beyond `Original` and `Dark OLED`.
*   **PDF Annotation Export Sidecar & Standard `/Annot` Copy Download:** Offer an optional "Export Annotated PDF Copy" download stream that stamps saved `highlights` and `bookmarks` onto a downloaded copy while keeping `/library` originals untouched.
*   **Table-Aware & LaTeX-Preserving Structured Extraction:** Use glyph bounding-box geometry to reconstruct Markdown tables and display math blocks for technical study-deck generation.

---

## Detailed Implementation Plan

The implementation is partitioned into 5 sequential, independently compilable and testable phases. Every step lists its exact repository-relative target files with `(Create)` or `(Modify)`.

### Phase 1: Dual-Dialect Schema, Repository Storage Layer, & Subprocess `go-pdfium` Engine

#### 1. Go Module Dependencies & Container Build Cache

*   **Target Files:**
    *   `apps/server/go.mod` (`Modify`)
    *   `apps/server/go.sum` (`Modify`)
    *   `Dockerfile` (`Modify`)
*   **Type / Scope:** `go-pdfium` + `wazero` Dependencies & Docker Layer Caching
*   **Proposed Changes:**
    *   Add `github.com/klippa-app/go-pdfium v1.19.0` and `github.com/tetratelabs/wazero` (compatible with `go 1.25.0`) to `apps/server/go.mod` and `apps/server/go.sum`.
    *   In Stage 1 (`builder`) of `Dockerfile`, add `github.com/tetratelabs/wazero` and `github.com/klippa-app/go-pdfium/webassembly` to the cached dependency pre-compile step so Docker builds cache the embedded PDFium WebAssembly module alongside `sqlite-vec`. Keep `runtime-minimal` and `runtime-plugins` `apt-get` package lists unchanged.

#### 2. Server Configuration & Upload Byte Limit

*   **Target Files:**
    *   `apps/server/internal/config/config.go` (`Modify`)
    *   `apps/server/internal/config/config_test.go` (`Modify`)
    *   `config.example.yaml` (`Modify`)
    *   `.env.example` (`Modify`)
*   **Type / Scope:** `StorageConfig.MaxUploadBytes` Configuration
*   **Proposed Changes:**
    *   Add `MaxUploadBytes int64` (`yaml:"max_upload_bytes"`, default `2147483648` / `2 GiB`) to `StorageConfig` in `config.go`, bound to `SHELFD_STORAGE_MAX_UPLOAD_BYTES` when positive.
    *   Document `storage.max_upload_bytes` / `SHELFD_STORAGE_MAX_UPLOAD_BYTES` and `.pdf` upload support in `config.example.yaml` and `.env.example`, and add env-override unit tests in `config_test.go`.

#### 3. Additive SQLite & PostgreSQL Schema Migrations

*   **Target Files:**
    *   `apps/server/internal/database/migrations/0022_pdf_support.sql` (`Create`)
    *   `apps/server/internal/database/migrations_pg/0018_pdf_support.sql` (`Create`)
    *   `apps/server/internal/database/migrations_test.go` (`Modify`)
*   **Type / Scope:** Dual-Dialect Database DDL
*   **Proposed Changes:**
    *   Add `text_layer_status TEXT` to `book_files`.
    *   Add `book_file_id TEXT REFERENCES book_files(id) ON DELETE CASCADE` and `source_format TEXT NOT NULL DEFAULT 'epub'` to `chapters`, plus composite index `idx_chapters_book_source_format ON chapters(book_id, source_format, chapter_index)`.
    *   Add `start_page INTEGER` and `end_page INTEGER` to `paragraphs`.
    *   Add `format TEXT NOT NULL DEFAULT 'epub'`, `book_file_id TEXT REFERENCES book_files(id) ON DELETE CASCADE`, and `page_number INTEGER` to both `highlights` and `bookmarks`, plus `location TEXT` to `bookmarks` (keeping `highlights` and `bookmarks` book-scoped with zero `user_id` column).
    *   Create `reading_progress` (`id TEXT PRIMARY KEY`, `book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE`, `user_id TEXT NOT NULL DEFAULT ''`, `format TEXT NOT NULL`, `file_id TEXT REFERENCES book_files(id) ON DELETE SET NULL`, `chapter_index INTEGER`, `page_number INTEGER`, `total_pages INTEGER`, `progress REAL NOT NULL DEFAULT 0`, `updated_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP`, `UNIQUE(book_id, user_id, format)`) with index `idx_reading_progress_user_book ON reading_progress(user_id, book_id)`.
    *   In `migrations_test.go`, verify SQLite `:memory:` migration execution and static column/table DDL parity between `migrations/0022_pdf_support.sql` and `migrations_pg/0018_pdf_support.sql`.

#### 4. Repository Models, In-Place `book_files` Reconciliation, Vector Cleanup, & Companion Matching

*   **Target Files:**
    *   `apps/server/internal/repository/models.go` (`Modify`)
    *   `apps/server/internal/repository/storage.go` (`Modify`)
    *   `apps/server/internal/repository/sqlite.go` (`Modify`)
    *   `apps/server/internal/repository/bun.go` (`Modify`)
    *   `apps/server/internal/repository/readalong_match.go` (`Modify`)
    *   `apps/server/internal/repository/sqlite_test.go` (`Modify`)
    *   `apps/server/internal/repository/postgres_test.go` (`Modify`)
    *   `apps/server/internal/repository/readalong_match_test.go` (`Modify`)
*   **Type / Scope:** SQLite & PostgreSQL (`uptrace/bun`) Persistence Layer
*   **Proposed Changes:**
    *   `models.go`: Add `ReadingProgress` struct; add `TextLayerStatus` to `BookFile`; add `BookFileID` and `SourceFormat` to `Chapter` and `SpineItem`; add `StartPage`, `EndPage`, `SourceFormat`, and `BookFileID` to `Paragraph` and `SearchHit`; add `Format`, `BookFileID`, and `PageNumber` to `Highlight` and `Bookmark` (plus `Location` on `Bookmark`).
    *   `storage.go`, `sqlite.go`, & `bun.go`:
        *   Update `GetBookByDirectory` ordering to enforce `epub > audiobook > pdf`.
        *   Add `ReconcileBookFiles(ctx, bookID, discovered)` diffing existing `book_files` rows by `(book_id, file_path)`: preserve `id`, `page_count`, and `text_layer_status` when `(file_size_bytes, file_modified_at)` match, update modified rows in place, insert new rows with pre-assigned ULIDs, and delete only removed paths (explicitly deleting matching `vec_paragraphs`, `paragraphs`, and `chapters` first).
        *   Add `UpdateBookFilePDFMetadata(ctx, fileID, pageCount, textLayerStatus)`, `DeleteChaptersByBookFileID(ctx, bookFileID)`, and `DeleteChaptersByFormat(ctx, bookID, sourceFormat)`—each explicitly deleting matching `vec_paragraphs` (`sqlite-vec` `vec0` virtual table rows on SQLite), `paragraphs`, and `chapters`—plus `GetChaptersByFormat(ctx, bookID, sourceFormat)`.
        *   Add `ReparentBookFiles(ctx, fromBookID, toBookID)` for `MergeBooks`: move non-colliding `book_files` rows to `toBookID` preserving their `id` ULIDs, and when a duplicate PDF collides with an existing `(toBookID, format = 'pdf')` row, remap `highlights.book_file_id`, `bookmarks.book_file_id`, and `reading_progress.file_id` onto the surviving `toBookID` PDF `book_files.id` and call `DeleteChaptersByBookFileID` on the duplicate row before deleting it.
        *   Filter `GetBookSpine` to `WHERE book_id = ? AND source_format = 'epub'`.
        *   Add `DeleteExpiredStagedUploadJobs(ctx, olderThan)` returning deleted `StagedPath` / `ID` values for lazy disk cleanup in `StageUploadBook`.
        *   Add `UpsertReadingProgress`, `GetReadingProgress(ctx, userID, bookID)`, `GetReadingProgressBatch(ctx, userID, bookIDs)` (single `IN (...)` query for `ListBooks`), and `TransferReadingProgress(ctx, fromBookID, toBookID)`.
        *   Update book-scoped `ListHighlightsByBookID`, `CreateHighlight`, `DeleteHighlight`, `ListBookmarksByBookID`, `CreateBookmark`, and `DeleteBookmark` to persist and return `format`, `book_file_id`, `page_number`, and `bookmarks.location`.
        *   Update `SearchVectorParagraphs` and `SearchFTSParagraphs` `SELECT` lists in both `sqlite.go` and `bun.go` to populate `p.start_page`, `p.end_page`, `c.source_format`, and `c.book_file_id` on `SearchHit`.
    *   `readalong_match.go`: Generalize `MatchBookForReadalong` into `MatchExistingBookForCompanion(ctx, repo, title, authors, allowedBookTypes)` (retaining `MatchBookForReadalong` as a wrapper) matching both `ebook` and `audiobook` catalog entries.
    *   Add unit and integration coverage in `sqlite_test.go`, `postgres_test.go` (executed via `SHELFD_TEST_POSTGRES_URL`, `TEST_POSTGRES_DSN`, or reachable local PostgreSQL on `localhost:5432`), and `readalong_match_test.go`.

#### 5. UTF-8 Byte-Bounded Paragraph Splitter & Page-Span Provenance

*   **Target Files:**
    *   `apps/server/internal/epub/chunker.go` (`Modify`)
    *   `apps/server/internal/epub/chunker_test.go` (`Modify`)
*   **Type / Scope:** `<= 1,000`-UTF-8-Byte Chunker & Page Provenance
*   **Proposed Changes:**
    *   Update `ChunkChapterParagraphs` so any paragraph exceeding `maxBytes` (`1,000` UTF-8 bytes) is recursively split on sentence boundaries (`. `, `? `, `! `, `.\n`), then whitespace word boundaries, and finally valid UTF-8 rune boundaries (`<= 1,000` UTF-8 bytes, fitting `512`-token local and `8,192`-token cloud embedding models across English, LaTeX, and 3-byte CJK runes).
    *   Add `ChunkPagedParagraphs(pages []PagedText, minBytes, maxBytes int)` preserving `(StartPage, EndPage)` across multi-page paragraph merges while stripping `\x00` bytes and invalid UTF-8 sequences.
    *   Add tests in `chunker_test.go` covering `100,000`-byte newline-wrapped blocks without `"\n\n"`, 3-byte CJK UTF-8 rune-boundary splits at `<= 1,000` bytes, `\x00` stripping, and multi-page `(StartPage, EndPage)` tracking.

#### 6. Two-Lane Subprocess `go-pdfium` Engine, Cover Renderer, Outline Partitioner, & UTF-8 Hygiene

*   **Target Files:**
    *   `apps/server/internal/pdf/parser.go` (`Create`)
    *   `apps/server/internal/pdf/subprocess.go` (`Create`)
    *   `apps/server/internal/pdf/hygiene.go` (`Create`)
    *   `apps/server/internal/pdf/outlines.go` (`Create`)
    *   `apps/server/internal/pdf/pdf_test.go` (`Create`)
    *   `apps/server/internal/plugins/host.go` (`Modify`)
    *   `apps/server/cmd/server/main.go` (`Modify`)
    *   `apps/server/cmd/server/main_test.go` (`Modify`)
*   **Type / Scope:** Isolated `-internal-parse-pdf` Subprocess & PDF Extraction Engine
*   **Proposed Changes:**
    *   `main.go`, `main_test.go`, & `plugins/host.go`: Intercept `-internal-parse-pdf` at the beginning of `main()`, invoking `pdf.RunInternalCLI` and exiting before opening database or HTTP listeners. Export `plugins.BuildCleanSubprocessEnv()` from `plugins/host.go` (`PATH`, `HOME`, `TMPDIR`, `TZ`, `LANG`, `LC_ALL` allowlist) for reuse by `internal/pdf`.
    *   `parser.go`: Implement `RunInternalCLI` (`--input`, `--cover-out`, `--result-out`, `--cache-dir`, `--metadata-only`):
        *   Apply a `384 MiB` Go soft memory limit (`debug.SetMemoryLimit`) so `wazero`'s Go-heap WASM linear-memory slice (`128 MiB` / `2,048` pages for `--metadata-only`; `256 MiB` / `4,096` pages for full extraction) never triggers Go GC CPU-limiter thrashing while keeping worst-case child RSS `< 450 MiB`.
        *   Initialize `wazero` compilation cache at `<cache-dir>/pdfium-wasm-<goVersion>-v1.19.0-<goarch>` (falling back to `os.TempDir()` or in-memory compilation if unwritable), and configure `go-pdfium` WebAssembly initialization with an empty WASI filesystem config and context-done termination enabled.
        *   Open documents via streaming `FileReader`, map password errors (`FPDF_ERR_PASSWORD`) to `ErrPasswordProtected`, sanitize placeholder `/Info` and XMP titles (`"Microsoft Word - *"`, `"Untitled"`, raw `.pdf` filenames), and render page 1 within an aspect-preserving `1200x1600` pixel box (`quality = 85` JPEG) when `--cover-out` is provided.
        *   When `--metadata-only` is set (used by `StageUploadBook`), extract only document metadata, `page_count`, and optional `--cover-out` without reading body pages; otherwise extract all pages and write bounded JSON (`<= 32 MiB` hard cap) to `--result-out`.
    *   `subprocess.go`: Implement `Runner` in the parent daemon with two independent `1`-slot concurrency channels—one `1`-slot interactive lane for `ParseMetadataOnly` (`30s` execution deadline started after slot acquisition, `+20s` when `<cache-dir>` misses on first compile) and one `1`-slot batch lane for `ParseFull` (`180s` execution deadline)—invoking `exec.CommandContext` with `plugins.BuildCleanSubprocessEnv()`, reading `--result-out` under a `32 MiB` `io.LimitReader`, and pruning stale `pdfium-wasm-*` sibling cache directories on startup.
    *   `outlines.go` & `hygiene.go`: Flatten nested `/Outlines` into non-overlapping 1-based leaf page spans subdivided into `<= 20`-page sections, partitioning `/Outlines`-absent PDFs and any leading front-matter pages before the first outline entry into fixed `20`-page windows (`Pages 1–20`, `Pages 21–40`, ...) with `Href = "page=<startPage>-<endPage>"`. In `hygiene.go`, strip `\x00` bytes and invalid UTF-8 sequences, normalize `\r\n` and `\r` to `\n`, trim trailing horizontal spaces per line while preserving `\n\n` paragraph breaks and single `\n` code lines, skip pages with zero non-whitespace runes or `> 30%` `\uFFFD` replacement characters, and classify document `TextLayerStatus` as `'none'` when `validPages == 0`, `'full'` when `validPages == totalPages`, and `'partial'` when `0 < validPages < totalPages`.
    *   `pdf_test.go`: Test digital multi-page PDFs, `/Outlines` + `/Outlines`-absent `20`-page fallback (`Href = "page=<start>-<end>"`), `--metadata-only` isolation under concurrent `ParseFull`, `1200x1600` cover bounding on poster-sized pages, password-protected PDFs, hybrid 1-cover-page + digital/scanned-body `TextLayerStatus` (`'none' | 'partial' | 'full'`), `> 30%` `\uFFFD` CMap pages, code-block newline preservation, clean child env allowlist, and context cancellation.

*   **Phase 1 Checkpoint:** `pnpm --filter @shelfd/server lint && pnpm --filter @shelfd/server test`

---

### Phase 2: Multi-Format Directory Reconciliation, Upload Queue, Byte-Range Streaming, AI/MCP Citations, & Static WASM Caching

#### 7. Multi-Format Directory Reconciliation & Sidecar-Clean PDF Ingestion

*   **Target Files:**
    *   `apps/server/internal/scanner/covers.go` (`Create`)
    *   `apps/server/internal/scanner/scanner.go` (`Modify`)
    *   `apps/server/internal/scanner/ingester.go` (`Modify`)
    *   `apps/server/internal/scanner/scanner_test.go` (`Modify`)
    *   `apps/server/internal/scanner/multifile_test.go` (`Modify`)
*   **Type / Scope:** `epub > audiobook > pdf` Directory Reconciliation, Cover Helper, & PDF Ingester
*   **Proposed Changes:**
    *   `covers.go`: Centralize format-aware cover persistence (`PersistBookCover` and `ResolveExistingLibraryCover`) shared by `scanner`, `worker`, and `api`: reference pre-existing sibling `/library/<bookDirRel>/cover.<ext>` files in place (`CoverPath = "<bookDirRel>/cover.<ext>"`, skipping PDF page-1 rendering), write newly rendered or uploaded covers for PDF-backed books and `PDF + Audio` books exclusively to `/data/covers/<book_id><ext>` (`CoverPath = "covers/<book_id><ext>"`) without touching `/library`, and preserve any non-empty primary `CoverPath` when attaching companion files.
    *   `scanner.go`: Add `FormatPriority(fileType string) int` (`epub = 3`, `audiobook = 2`, `pdf = 1`, `other = 0`) and sort `Scanner.Scan()` output per directory by descending `FormatPriority` then natural filename order.
    *   `ingester.go`:
        *   Route `fileType == "pdf"` in `SyncFile` to `importNewPDF` / `updateModifiedPDF` (`Book.BookType = "ebook"`, `Book.Layout = "pdf"`), inserting `'pdf'` `chapters` rows **only when extracted `content_plain` is non-empty** and chunking/inserting `paragraphs` one chapter at a time (never accumulating whole-book `allParagraphs` in memory).
        *   Enforce `epub > audiobook > pdf` promotion and demotion: promoting to `epub` calls `DeleteChaptersByFormat(ctx, bookID, "pdf")` and `DeleteRecapCacheByBook(ctx, bookID)`; demoting when an `.epub` or audio track is removed updates `BookType = "ebook"`, `Layout = "pdf"`, and `FilePath` to the surviving `.pdf`, calls `DeleteChaptersByFormat(ctx, bookID, "epub")` and `DeleteRecapCacheByBook(ctx, bookID)`, and indexes the surviving `.pdf`.
        *   Update `AttachReadalongAudio` so attaching audio to an existing standalone PDF (`book.Layout == "pdf"` with no `.epub` in `book_files`) promotes the book to `BookType = "audiobook"`, `Layout = "reflowable"`, `FilePath = relAudioPath`, and stores covers via `PersistBookCover` in `/data/covers/` without writing `cover.jpg` into `/library`.
        *   Route `ReparseBookChapters` on standalone and companion `.pdf` files through `DeleteChaptersByBookFileID` + `DeleteRecapCacheByBook` + `pdfRunner.ParseFull`.
        *   Update `syncBookFiles` to call `repo.ReconcileBookFiles` (accepting pre-parsed `(PageCount, TextLayerStatus)` from `importNewPDF` / `SaveUpload` so newly committed PDFs are parsed once). For unparsed or modified companion `.pdf` rows (`page_count == nil` or `text_layer_status == nil`), run `pdfRunner.ParseFull`, call `UpdateBookFilePDFMetadata`, and—when the book has no `.epub`—insert non-empty companion `'pdf'` `chapters` (`book_file_id = bf.ID`, offsetting `chapter_index` monotonically past `maxExistingChapterIndex`) and per-chapter `paragraphs`. Prefer `os.Rename` with `EXDEV` streaming `.tmp` copy fallback in `SaveUpload`.
    *   Update `scanner_test.go` and `multifile_test.go` covering standalone PDF, `00-Map.pdf` + `01-Track.m4b`, `AttachReadalongAudio` onto standalone PDF (`audiobook` promotion + zero `/library` sidecars), multi-companion-PDF `chapter_index` sequencing, `EPUB + PDF` promotion/demotion + `vec_paragraphs`/`recap_cache` cleanup, in-place `ReconcileBookFiles` ULID preservation, sibling `/library/.../cover.*` in-place reuse, and legacy `page_count = NULL` stub backfill.

#### 8. Asynchronous PDF `UploadWorker` Execution & Byte-Safe `Worker.ProcessBatch` Truncation

*   **Target Files:**
    *   `apps/server/internal/worker/upload_worker.go` (`Modify`)
    *   `apps/server/internal/worker/worker.go` (`Modify`)
    *   `apps/server/internal/worker/upload_worker_test.go` (`Modify`)
    *   `apps/server/internal/worker/worker_test.go` (`Modify`)
*   **Type / Scope:** Background Upload & Vector Indexing Workers
*   **Proposed Changes:**
    *   `upload_worker.go`:
        *   Convert `epub / audio` dispatch in `ProcessNext` into an exhaustive `epub | audiobook | pdf` switch and align author path sanitization on `scanner.SanitizeAuthorSegment(author)`.
        *   Honor confirmed `CommitUploadRequest` JSON stored in `job.Metadata` (when queued from `CommitUploadJob`), applying `Title`, `Authors`, `Series`, `SequenceNumber`, `Description`, `Publisher`, `Language`, `Genres`, `AttachToBookID`, and `ForceSeparateBook`, persisting `<jobID>.cover` via `scanner.PersistBookCover` (`/data/covers/<book_id><ext>` for PDFs, preserving existing `matchedBook.CoverPath` on companion attachment), cleaning up `job.StagedPath` and `<jobID>.cover`, and calling `w.chapterWorker.Trigger()` (Shelfd's existing `*worker.Worker` embedding/summary worker) whenever an EPUB or a PDF with non-empty chapters completes.
    *   `worker.go`: Add defense-in-depth rune-safe truncation capping `texts[i]` at `<= 1,000` UTF-8 bytes before calling `GenerateBatchEmbeddings` in `ProcessBatch`, keeping existing error handling (`is_embedded` stays `false` on any provider error so misconfigured models never silently mark unembedded rows `is_embedded = true`).
    *   Add unit tests in `upload_worker_test.go` and `worker_test.go` covering direct `/upload` and `job.Metadata`-backed `/upload/jobs/{id}/commit` PDF processing, companion PDF attachment cover preservation, `/data/covers` isolation, and `<= 1,000`-UTF-8-byte truncation in `ProcessBatch`.

#### 9. CORS Byte-Range Headers, `StreamBookFile` Hardening, Scoped Download Token TTL, & WASM Cache Headers

*   **Target Files:**
    *   `apps/server/internal/api/auth.go` (`Modify`)
    *   `apps/server/internal/api/middleware.go` (`Modify`)
    *   `apps/server/internal/api/web.go` (`Modify`)
    *   `apps/server/internal/api/audiobooks.go` (`Modify`)
    *   `apps/server/internal/api/router.go` (`Modify`)
    *   `apps/server/internal/api/web_test.go` (`Modify`)
    *   `apps/server/internal/api/audiobooks_test.go` (`Modify`)
    *   `apps/server/internal/api/cast_media_test.go` (`Modify`)
*   **Type / Scope:** HTTP Streaming, CORS, Media-Token Scope/TTL, & Static Asset Caching
*   **Proposed Changes:**
    *   `auth.go` & `middleware.go`: Accept an optional JSON `ttl_seconds` field (clamped to `[60, 7200]`, defaulting to `bookMediaTokenTTL` on empty body) in `AuthHandler.MintBookMediaToken`. Add `Range, If-Range, If-None-Match, If-Modified-Since` to fallback `Access-Control-Allow-Headers` and `Accept-Ranges, Content-Range, Content-Length, ETag, Last-Modified` to `Access-Control-Expose-Headers` in `CORSMiddleware`. Extend `CastScopeAllowsRequest` to permit `GET` and `HEAD` on `/api/v1/books/<bookID>/download` and `/api/v1/books/<bookID>/files/<fileID>/download` alongside `/files/<fileID>/stream`.
    *   `audiobooks.go`: Share `inferBookFileMimeType` across `books.go` and `audiobooks.go`, harden `AudiobookHandler.resolveFilePath` using `resolveStoredPath(h.libraryDir, h.dataDir, ...)` containment checks, and emit an RFC 7232 ASCII double-quoted `ETag` (derived from file size and modification timestamp) and `Cache-Control: private, max-age=86400, no-transform` headers in `StreamBookFile` prior to `http.ServeContent`.
    *   `web.go`: Register `.mjs` (`text/javascript`) in `init()`, and update `setCacheHeaders` so all `.wasm` and `.mjs` files (plus `assets/packages/*.js` relative to `absWebDir`) emit `Cache-Control: public, max-age=0, must-revalidate` instead of 1-year `immutable`.
    *   `router.go`: Register `GET` and `POST /api/v1/books/{id}/progress` and wire `MaxUploadBytes`, `uploadWorker`, and `pdf.Runner` into `BookHandler`.
    *   Add unit/HTTP tests in `web_test.go`, `audiobooks_test.go`, and `cast_media_test.go`.

#### 10. Streaming `.pdf` Uploads, Async PDF Commit, Sidecar-Clean Handlers, Progress Sync, & PDF Study Cap

*   **Target Files:**
    *   `apps/server/internal/api/books.go` (`Modify`)
    *   `apps/server/internal/api/metadata.go` (`Modify`)
    *   `apps/server/internal/api/utilities.go` (`Modify`)
    *   `apps/server/internal/api/study.go` (`Modify`)
    *   `apps/server/internal/api/books_test.go` (`Modify`)
    *   `apps/server/internal/api/metadata_test.go` (`Modify`)
    *   `apps/server/internal/api/book_files_test.go` (`Modify`)
    *   `apps/server/internal/api/readalong_test.go` (`Modify`)
    *   `apps/server/internal/api/utilities_test.go` (`Modify`)
    *   `apps/server/internal/api/study_test.go` (`Modify`)
*   **Type / Scope:** REST Book, Cover, Merge, & Study Endpoints
*   **Proposed Changes:**
    *   `books.go` (`parseStreamingBookUpload`, `StageUploadBook`, & `CommitUploadJob`):
        *   Accept `.pdf` in `parseStreamingBookUpload`: replace infinite `SetReadDeadline(time.Time{})` with a sliding `60s` per-read idle deadline (`http.ResponseController.SetReadDeadline`), wrap `"file"` in `io.LimitReader(part, maxUploadBytes+1)` (`HTTP 413`), and verify `%PDF-` within the first `1,024` bytes before streaming the stitched reader to disk.
        *   In `StageUploadBook`, lazily prune uncommitted `staged` jobs and `/data/uploads/<jobID>*` files older than `24h` (`DeleteExpiredStagedUploadJobs`), run `pdfRunner.ParseMetadataOnly` (writing page-1 JPEG directly to `<jobID>.cover` when `!hasCover`), map `pdf.ErrPasswordProtected` to `HTTP 422` (`{"error":"PDF is password-protected","code":"pdf_password_protected"}`), and return `page_count` and companion `matched_book` on `StagedMetadataDTO` (without preview `text_layer_status`).
        *   In `CommitUploadJob`, accept `attach_to_book_id *string` and `force_separate_book bool` on `CommitUploadRequest`; for `.pdf` jobs, serialize the confirmed `CommitUploadRequest` into `job.Metadata`, set `job.Status = "queued"`, call `h.uploadWorker.Trigger()`, and return `HTTP 202 Accepted` (`{"status":"queued","job_id":job.ID}`).
    *   `books.go` & `metadata.go` (Catalog DTOs, Covers, Downloads, Delete, & Progress):
        *   In `BuildBookListItem`, fetch `files, _ := repo.GetBookFilesByBookID(ctx, b.ID)` once up front, pass `files` into `resolveReadalongStatus` (requiring `b.Layout != "pdf"` and an `.epub` before reporting read-along support), and populate `has_pdf` and `text_layer_status` on `BookListItem` plus `GetReadingProgressBatch` hydration on `ListBooks` and `reading_progress_by_format` on `GetBook`.
        *   Route `UploadBookCover`, `UpdateBookMetadata`, `MetadataHandler.FetchBookCover`, and `MetadataHandler.FetchJobCover` through `scanner.PersistBookCover` so PDF-backed books store covers in `/data/covers/<book_id><ext>` and metadata in SQL without writing `cover.*` to `/library` or calling `epub.UpdateCover` / `epub.UpdateMetadata`.
        *   Update `DownloadBook` via `inferBookFileMimeType` to serve `.pdf` + `application/pdf` on standalone PDFs; guard `compileBookMarkdown` (`ExportBookMarkdown`) on non-`.epub` books against `epub.Open` and return `HTTP 422` (`{"error":"Scanned PDF has no embedded text layer","code":"pdf_no_text_layer"}`) only when a PDF has zero extracted chapters *and* zero user highlights; filter `buildReadalongResponse` to `source_format = 'epub'`; implement full `epub > audiobook > pdf` transitions, `DeleteChaptersByBookFileID` / `DeleteChaptersByFormat`, `DeleteRecapCacheByBook`, and surviving-PDF indexing in `DeleteBookFile`; and run PDF `ReparseBook` asynchronously via `jobs.Manager` when backgrounded.
        *   Add `GetReadingProgress` / `UpdateReadingProgress` (`format` in `{'epub','pdf'}`, `progress` in `[0,1]`, `page_number >= 1`), validate `CreateHighlight` (`0 <= left < right <= 1` and `0 <= bottom < top <= 1` in PDF bottom-left page coordinates, location JSON `<= 64 KiB`), append a 1-line `text_layer_status == 'none'` notice to `ChatBook`'s `systemPrompt`, and copy `source_format`, `book_file_id`, `start_page`, and `end_page` onto `api.BookCitation` in `ChatBook`.
    *   `utilities.go`: Call `ReparentBookFiles`, `TransferReadingProgress`, and `DeleteRecapCacheByBook` in `MergeBooks` before `DeleteBook(dup.ID)`, enforcing `epub > audiobook > pdf` primary selection.
    *   `study.go`: When target chapters have `source_format == 'pdf'`, enforce `len(chapter_indices) <= 5` (defaulting to the first `5` `'pdf'` chapters when omitted) and return `HTTP 422` (`pdf_no_text_layer`) when `text_layer_status == 'none'`, leaving existing full-book EPUB study-deck exports unchanged.
    *   Add unit and integration tests across `books_test.go`, `metadata_test.go`, `book_files_test.go`, `readalong_test.go`, `utilities_test.go`, and `study_test.go`.

#### 11. Page-Numbered Citations Across AI, Synoptic Studio, Study Exports, MCP, & NotebookLM

*   **Target Files:**
    *   `apps/server/internal/ai/tools.go` (`Modify`)
    *   `apps/server/internal/ai/chat_agent.go` (`Modify`)
    *   `apps/server/internal/ai/synoptic.go` (`Modify`)
    *   `apps/server/internal/api/synoptic.go` (`Modify`)
    *   `apps/server/internal/mcp/tools.go` (`Modify`)
    *   `apps/server/internal/study/extractor.go` (`Modify`)
    *   `apps/server/internal/study/markdown.go` (`Modify`)
    *   `apps/server/internal/study/anki.go` (`Modify`)
    *   `apps/server/internal/ai/chat_agent_test.go` (`Modify`)
    *   `apps/server/internal/ai/synoptic_test.go` (`Modify`)
    *   `apps/server/internal/api/synoptic_test.go` (`Modify`)
    *   `apps/server/internal/mcp/mcp_test.go` (`Modify`)
    *   `apps/server/internal/study/study_test.go` (`Modify`)
    *   `plugins/notebooklm/src/index.ts` (`Modify`)
    *   `plugins/notebooklm/test/notebooklm.test.mjs` (`Modify`)
*   **Type / Scope:** Page Citations, Scanned-PDF Agent Signals, & NotebookLM Guard
*   **Proposed Changes:**
    *   Propagate `source_format`, `book_file_id`, `start_page`, and `end_page` and format PDF citations as `p. <start_page>` / `pp. <start_page>–<end_page>` across `ai/tools.go` (`ai.BookCitation`), `ai/chat_agent.go`, `ai/synoptic.go`, `api/synoptic.go`, `study/extractor.go` (`StudyConcept`, `StudyCard`), `study/markdown.go`, `study/anki.go`, and `mcp/tools.go`.
    *   Expose `page_count`, `text_layer_status`, and PDF section page spans (`Href = "page=<start>-<end>"`) in MCP `get_book_metadata` and `read_chapter_content`, returning `pdf_no_text_layer` when `text_layer_status == 'none'`.
    *   Keep `mediaTypes: ["ebook"]` in `plugins/notebooklm/src/index.ts`, checking `GET /api/v1/books/${bookId}` inside `resolveBookTitleAndFileName` (before `client_handoff` or `/markdown` fetch) so books with zero extractable chapters and zero highlights reject with `pdf_no_text_layer`.

*   **Phase 2 Checkpoint:** `pnpm --filter @shelfd/server lint && pnpm --filter @shelfd/server test && pnpm --filter @shelfd/plugin-notebooklm test`

---

### Phase 3: Flutter Data Models, Streaming Upload Client, Progress Sync, & `pdfrx` Platform Foundation

#### 12. Flutter SDK Constraint & `pdfrx` Dependency

*   **Target Files:**
    *   `apps/app/pubspec.yaml` (`Modify`)
    *   `apps/app/pubspec.lock` (`Modify`)
*   **Type / Scope:** Dart `^3.14.0` Constraint & `pdfrx ^3.2.0`
*   **Proposed Changes:**
    *   Update `environment.sdk` from `^3.12.2` to `^3.14.0` and add `pdfrx: ^3.2.0` (`pdfrx_engine ^0.10.0`, `pdfium_flutter ^0.4.4`). Keep `name: shelf` unchanged.

#### 13. Platform-Conditional `pdfrx` Initialization & Native Disk Cache Purge

*   **Target Files:**
    *   `apps/app/lib/platform/pdf_cache.dart` (`Create`)
    *   `apps/app/lib/platform/pdf_cache_io.dart` (`Create`)
    *   `apps/app/lib/platform/pdf_cache_stub.dart` (`Create`)
    *   `apps/app/lib/platform/pdf_cache_web.dart` (`Create`)
    *   `apps/app/lib/main.dart` (`Modify`)
*   **Type / Scope:** Native Cache Policy & Lazy Web WASM Loading
*   **Proposed Changes:**
    *   On native IO (`pdf_cache_io.dart`), call `pdfrxFlutterInitialize()`, configure `Pdfrx.diskCachePolicy` (`maxBytes: 512 * 1024 * 1024`, `maxEntries: 512`, `maxAge: Duration(days: 14)`), and implement `purgePdfDiskCache()` deleting `<tempDir>/pdfrx.http-cache.v1`.
    *   On Web (`pdf_cache_web.dart`), keep startup initialization a no-op so `pdfrx 3.2.0`'s bundled local `assets/packages/pdfrx/assets/pdfium.wasm` lazy-loads only when `PdfReaderView` mounts. Invoke `initPdfPlatform()` from `main.dart`.

#### 14. Typed Format Capabilities, Hydrated `Book` Fields, Normalized `PdfHighlightLocation`, & Citation Models

*   **Target Files:**
    *   `apps/app/lib/data/models/reading_progress.dart` (`Create`)
    *   `apps/app/lib/data/models/audiobook.dart` (`Modify`)
    *   `apps/app/lib/data/models/book.dart` (`Modify`)
    *   `apps/app/lib/data/models/chapter.dart` (`Modify`)
    *   `apps/app/lib/data/models/highlight.dart` (`Modify`)
    *   `apps/app/lib/data/models/bookmark.dart` (`Modify`)
    *   `apps/app/lib/data/models/search_result.dart` (`Modify`)
    *   `apps/app/lib/data/models/book_chat.dart` (`Modify`)
    *   `apps/app/lib/data/models/synoptic.dart` (`Modify`)
    *   `apps/app/lib/data/models/upload_job.dart` (`Modify`)
*   **Type / Scope:** Flutter Domain Models
*   **Proposed Changes:**
    *   `reading_progress.dart`: Define `BookReadingProgress` (`format`, `fileId`, `chapterIndex`, `pageNumber`, `totalPages`, `progress`, `updatedAt`).
    *   `audiobook.dart`, `book.dart`, & `chapter.dart`:
        *   Add `textLayerStatus` to `BookFile` in `audiobook.dart`.
        *   Add `filePath`, `hasPdf` (list-level `json['has_pdf']` fallback or `files.any((f) => f.format == 'pdf') || isStandalonePdf`), `textLayerStatus`, `chapters`, and `readingProgressByFormat` (`fromJson`, `toJson`, `copyWith`) to `Book` in `book.dart`. Define `isStandalonePdf` (`layout == 'pdf'`), `hasReadableEpub` (`!isAudiobook && !isStandalonePdf || files.any((f) => f.format == 'epub')`), `hasExtractableText` (`hasReadableEpub || (hasPdf && effectivePdfTextLayerStatus != 'none')`), `primaryPdfFile` (matching `filePath` when `isStandalonePdf`, else first natural-sorted `pdf` `BookFile`), and gate `canReadAlong` / `inferredReadalong` on `hasReadableEpub` (`layout != 'pdf'`).
        *   Add `sourceFormat`, `bookFileId`, and `startPage` / `endPage` getters (parsed from `Href = "page=<startPage>-<endPage>"`) on `Chapter` in `chapter.dart`.
    *   `highlight.dart` & `bookmark.dart`: Add `format`, `bookFileId`, `pageNumber`, and `location` fields plus typed `PdfHighlightLocation` (`v`, `page`, `startChar`, `endChar`, `prefix`, `suffix`, and `rects` serialized as `[left, bottom, right, top]` in normalized `[0..1]` PDF bottom-left page coordinates where `0 <= left < right <= 1` and `0 <= bottom < top <= 1`; note that `pdfrx`'s `PdfRect(left * page.width, top * page.height, right * page.width, bottom * page.height)` constructor takes `top` as its second positional argument).
    *   `search_result.dart`, `book_chat.dart`, `synoptic.dart`, & `upload_job.dart`: Parse `sourceFormat`, `bookFileId`, `startPage`, and `endPage` (falling back `SemanticSearchHit.summary` to `content` when empty, and formatting PDF `SynopticCitation.chipLabel` as `p. N` / `pp. N–M`). In `upload_job.dart`, branch `'No author/title found in PDF metadata'` vs `'EPUB'` when `bookType == 'pdf'` and expose a shared `StagedUploadJob.formatDestinationPreview()` helper handling `.pdf`, `.epub`, and audiobook paths.

#### 15. Streaming Upload Transport, Async `202` Commit Handling, `60s` Download Tokens, & User-Scoped Progress Sync

*   **Target Files:**
    *   `apps/app/lib/platform/upload_stream.dart` (`Create`)
    *   `apps/app/lib/platform/upload_stream_stub.dart` (`Create`)
    *   `apps/app/lib/platform/upload_stream_web.dart` (`Create`)
    *   `apps/app/lib/ui/core/file_saver/file_saver_io.dart` (`Modify`)
    *   `apps/app/lib/ui/core/file_saver/file_saver_web.dart` (`Modify`)
    *   `apps/app/lib/data/services/storage_service.dart` (`Modify`)
    *   `apps/app/lib/data/services/api_service.dart` (`Modify`)
    *   `apps/app/lib/data/repositories/auth_repository.dart` (`Modify`)
    *   `apps/app/lib/data/repositories/book_repository.dart` (`Modify`)
    *   `apps/app/lib/data/repositories/reader_repository.dart` (`Modify`)
    *   `apps/app/lib/ui/state/providers.dart` (`Modify`)
    *   `apps/app/lib/ui/state/upload_provider.dart` (`Modify`)
*   **Type / Scope:** Client Services, Repositories, & Auth/Upload State
*   **Proposed Changes:**
    *   `upload_stream*.dart`, `api_service.dart`, `book_repository.dart`, & `upload_provider.dart`:
        *   Stream IO uploads via `XFile.openRead()` + `await XFile.length()` into `http.MultipartFile('file', stream, length)`, and stream Web uploads via native `web.Blob` `FormData` `XMLHttpRequest` (`onProgress` callbacks) without `readAsBytes()`, surfacing upload failures on `UploadState.error` and branching `'PDF'` vs `'EPUB'` warning copy in `upload_provider.dart`.
        *   Update `ApiService.commitUploadJob` and `BookRepository.commitUpload` to return `Future<Book?>` (`Book` on `HTTP 201 Created`, `null` on `HTTP 202 Accepted`) so `UploadNotifier` removes the staged job, refreshes `queueProvider`, skips inserting a blank `Book` when `book == null`, and relies on SSE `EventBookAdded` on worker completion.
    *   `api_service.dart` & `file_saver_*.dart`: Add `{bool includeQueryToken = true}` (`false` for `PdfViewer.uri`) to `getBookFileStreamUrl`, support `.pdf` (`application/pdf`) in `file_saver_io.dart` and `file_saver_web.dart`, and download `.pdf` files by calling `mintBookMediaToken(bookId, ttlSeconds: 60)` and launching `openExternalUrl` with `?token=<book_media_jwt>` instead of buffering `response.bodyBytes`.
    *   `storage_service.dart`, `auth_repository.dart`, `book_repository.dart`, `reader_repository.dart`, & `providers.dart`:
        *   Persist `shelfd_saved_user_id` in `StorageService` across `AuthRepository.checkInitialAuth`, `login`, and `pairWithUri` (restoring it in `AuthNotifier.checkAuth` instead of hardcoding `User(id: 'current')`), resolving active user scope internally inside `StorageService` (`getSavedUserId() ?? getSavedUsername() ?? 'anonymous'`) so `BookRepository` and `ReaderRepository` constructors remain unchanged.
        *   Add `getReadingProgress` / `saveReadingProgress` (`GET`/`POST /api/v1/books/{id}/progress`), cache under `shelfd_progress_${userScope}_${format}_$bookId` plus `shelfd_pdf_color_mode` (`'original' | 'dark'`), extract a single `_hydrateBookProgress` helper in `BookRepository` called by `getBooksPage`, `getBookDetail`, `updateBookMetadata`, and `mergeBooks` (preserving non-zero server `readingProgress` / `readingProgressByFormat` instead of overwriting with `0.0`), lazily backfill and delete legacy `shelfd_progress_<bookId>` once when server `'epub'` `updatedAt` is null, and purge both `shelfd_progress_*` keys and `purgePdfDiskCache()` on `clearAuthToken()`, `AuthNotifier.logout()`, and `AuthNotifier.handleUnauthorized()`.

#### 16. Flutter Data, Streaming Upload, & Progress Migration Unit Tests

*   **Target Files:**
    *   `apps/app/test/data/models/models_test.dart` (`Modify`)
    *   `apps/app/test/data/models/book_chat_test.dart` (`Modify`)
    *   `apps/app/test/data/services/storage_service_test.dart` (`Modify`)
    *   `apps/app/test/data/services/api_service_test.dart` (`Modify`)
    *   `apps/app/test/data/repositories/repositories_test.dart` (`Modify`)
    *   `apps/app/test/ui/state/upload_provider_test.dart` (`Modify`)
*   **Type / Scope:** Flutter Data & State Unit Suite
*   **Proposed Changes:**
    *   Test `Book` capability getters (`isStandalonePdf`, `hasPdf`, `hasReadableEpub`, `hasExtractableText`, `canReadAlong == false` on `PDF + Audio`), `BookListItem` `has_pdf`/`text_layer_status` parsing, and `Chapter` `Href = "page=<start>-<end>"` helpers; `PdfHighlightLocation` `[left, bottom, right, top]` <-> `PdfRect` round-tripping; `commitUploadJob` returning `null` on `202 Accepted` vs `Book` on `201`; `mintBookMediaToken(ttlSeconds: 60)`; `shelfd_saved_user_id` stability across reload; `_hydrateBookProgress` across `getBooksPage` / `getBookDetail` / `updateBookMetadata` / `mergeBooks`; one-time legacy `SharedPreferences` progress backfill; and `purgePdfDiskCache()` + prefix purge on `logout()` and `401` `handleUnauthorized()`.

*   **Phase 3 Checkpoint:** `pnpm --filter @shelfd/app lint && pnpm --filter @shelfd/app test`

---

### Phase 4: `PdfReaderView`, Shared Reader Chrome, Normalized Highlights, `Dark OLED` Toggle, & Catalog/Upload UI

#### 17. Unified `BookReaderDispatcher` & Shared Reader Chrome Extraction

*   **Target Files:**
    *   `apps/app/lib/ui/features/reader/shared/book_reader_dispatcher.dart` (`Create`)
    *   `apps/app/lib/ui/features/reader/shared/kindle_selection_toolbar.dart` (`Create`)
    *   `apps/app/lib/ui/features/reader/shared/reader_highlight_sheets.dart` (`Create`)
    *   `apps/app/lib/ui/features/reader/reader_view.dart` (`Modify`)
    *   `apps/app/lib/ui/features/reader/fixed_layout_reader.dart` (`Modify`)
    *   `apps/app/lib/ui/router.dart` (`Modify`)
*   **Type / Scope:** Reader Routing, Shared Annotation Chrome, & Cross-Device EPUB Progress
*   **Proposed Changes:**
    *   Extract `KindleSelectionToolbar`, `ReaderAddNoteSheet`, and `ReaderExistingHighlightSheet` (view + delete) into `reader/shared/` using semantic `ShelfdColors` tokens (avoiding legacy `AppTokens.bone*` constants), and add `export 'shared/kindle_selection_toolbar.dart';` in `reader_view.dart` so existing `reader_view.dart` callers compile unchanged.
    *   Wire `3s`-debounced server `saveReadingProgress(format: 'epub')` (flushed on chapter switch, page settle, pause, and `dispose()`) into both `ReaderView` and `FixedLayoutReader`.
    *   Update `/books/:bookId/read`, `/books/:bookId/read/:chapterIdentifier`, and `/books/:bookId/:chapterIdentifier` in `router.dart` to parse `?format=pdf|epub&fileId=<id>&page=<N>&chapter=<idx>` and mount `BookReaderDispatcher` (preserving `state.uri.query` across legacy `/book/...` and `/reader/...` redirects), awaiting `bookDetailProvider` `files` hydration on direct loads and displaying an `EPUB | PDF` header switcher whenever both formats exist.

#### 18. `PdfReaderView`, `PdfViewportAdapter` Seam, 60fps Highlight Overlay, Outline/Search Drawer, & `Dark OLED` Toggle

*   **Target Files:**
    *   `apps/app/lib/ui/features/reader/pdf/pdf_reader_view.dart` (`Create`)
    *   `apps/app/lib/ui/features/reader/pdf/pdf_highlight_locator.dart` (`Create`)
    *   `apps/app/lib/ui/features/reader/pdf/pdf_outline_drawer.dart` (`Create`)
    *   `apps/app/lib/ui/features/recap/previously_on_sheet.dart` (`Modify`)
*   **Type / Scope:** `pdfrx` Reader View, Headless Test Seam, & Overlays
*   **Proposed Changes:**
    *   `pdf_reader_view.dart`:
        *   Define a lightweight `PdfViewportAdapter` interface encapsulating viewer widget mounting, page/spread state, outline loading, in-PDF text search sessions, and selected-text bounding-rect queries, backed in production by `PdfViewer.uri` against `getBookFileStreamUrl(book.id, pdfFile.id, includeQueryToken: false)` (`preferRangeAccess: true`, `useProgressiveLoading: true`, `256 KiB` range blocks, origin-checked `Authorization: Bearer` headers) and injectable in widget tests so headless Linux `flutter test` runs without `dart:ffi` `libpdfium.so`.
        *   Enable `ref.read(screenWakeLockProvider).setEnabled(true)` while active; support continuous vertical scroll (`SequentialPagesLayout`), single-page and two-page facing spreads (`FacingPagesLayout(coverPage: true)`), pinch/double-tap/Ctrl+wheel/keyboard zoom and navigation, `PdfViewerScrollThumb`, page bookmarks, `3s`-debounced `saveReadingProgress(format: 'pdf')` + `initialPageNumber` resume, in-PDF text search (showing `"Scanned PDF — text search unavailable"` when `textLayerStatus == 'none'`), a 1-tap toolbar toggle between `Original` (`pageImageColorFilter: null` default) and an inline hue-preserving `Dark OLED` `4x5` luminance-inversion + `180°` hue-rotation `ColorFilter.matrix` persisted under `shelfd_pdf_color_mode` (`'original' | 'dark'`), and docked `MiniPlayerBar` when `audioPlayerProvider` is active.
    *   `pdf_highlight_locator.dart`: Convert selected fragment `PdfRect` boxes into normalized `[left, bottom, right, top]` `[0..1]` coordinates inside `buildContextMenu` to mount `KindleSelectionToolbar`, reconstruct `PdfRect(left * page.width, top * page.height, right * page.width, bottom * page.height)` in `pagePaintCallbacks` to paint saved highlights at 60fps via `toRectInDocument` (untinted by `pageImageColorFilter`), and hit-test taps in `onGeneralTap` to open `ReaderExistingHighlightSheet`.
    *   `pdf_outline_drawer.dart` & `previously_on_sheet.dart`: Render nested `PdfOutlineNode` hierarchy, direct page-number jump input, and `Previously On` recap launcher (mapping `currentPage` client-side via `Book.chapters` to the last completed PDF `chapterIndex` with `startPage < currentPage`, hiding the button when zero `'pdf'` chapters exist, and passing optional `ceilingLabel: 'Up to Page $currentPage'` to `showPreviouslyOnSheet` while preserving default `'Up to Chapter $ceilingChapter'` and `Key('previously_on_ceiling_badge')`).

#### 19. Catalog Detail CTAs, Synoptic/Search Page Deep-Links, & Streaming `.pdf` Upload Pickers

*   **Target Files:**
    *   `apps/app/lib/ui/features/book_detail/book_detail_view.dart` (`Modify`)
    *   `apps/app/lib/ui/features/book_detail/edit_book_metadata_dialog.dart` (`Modify`)
    *   `apps/app/lib/ui/features/book_detail/study_deck_export_dialog.dart` (`Modify`)
    *   `apps/app/lib/ui/features/audiobook/audiobook_player_view.dart` (`Modify`)
    *   `apps/app/lib/ui/features/search/search_view.dart` (`Modify`)
    *   `apps/app/lib/ui/features/search/synoptic_studio_view.dart` (`Modify`)
    *   `apps/app/lib/ui/features/upload/uploads_view.dart` (`Modify`)
    *   `apps/app/lib/ui/features/upload/upload_drop_target.dart` (`Modify`)
    *   `apps/app/lib/ui/features/upload/upload_review_dialog.dart` (`Modify`)
    *   `apps/app/lib/ui/features/upload/directory_scanner_io.dart` (`Modify`)
    *   `apps/app/lib/ui/features/upload/directory_scanner_stub.dart` (`Modify`)
    *   `apps/app/lib/ui/features/upload/directory_scanner_web.dart` (`Modify`)
*   **Type / Scope:** Catalog, Search, Synoptic Studio, & Upload Views
*   **Proposed Changes:**
    *   `book_detail_view.dart`, `edit_book_metadata_dialog.dart`, & `audiobook_player_view.dart`:
        *   Render **Read PDF** (`Key('read_hero_button')`) on standalone PDFs, **Read EPUB** + **Read PDF** on dual-format books, **Open Companion PDF** / header **View PDF** icon on `Audiobook + Companion PDF` books, `Read` (`read_file_button_`) + `Export` actions on PDF `book_files` rows (showing page count and `Scanned PDF` badge when `textLayerStatus == 'none'`), and `PDF • Page N` deep-links on bookmarks/highlights/chat citations.
        *   Update `_hasEbook` / plugin target checks in both `_runBookPluginAction` and `_buildExportMenuItems` to pass `hasEpub: book.hasExtractableText`, update `_formatBookFormat`, `_resolveBookFiles`, and `Previously On` `ceilingChapter` (`book.chapters` fallback when `book.spine.isEmpty`), preserve `Key('menu_item_download_epub')` on EPUBs, and render `'Save Metadata'` on non-EPUB PDFs while preserving exact `'Save & Sync EPUB'` on EPUB books in `edit_book_metadata_dialog.dart`.
    *   `study_deck_export_dialog.dart`, `search_view.dart`, & `synoptic_studio_view.dart`:
        *   Populate `StudyDeckExportDialog`'s `chapter_indices` checklist from `Book.chapters` (capping selection at `<= 5` sections when `book.isStandalonePdf` or chapters have `sourceFormat == 'pdf'`).
        *   Route PDF hits (`p. N` / `pp. N–M`) in `SearchView` (`'Read PDF at p. N →'`, preserving `'Read Chapter at this passage →'` on EPUB hits) and `SynopticStudioView` to `/books/:id/read?format=pdf&fileId=<fid>&page=<startPage>`, and disable scan-only PDFs (`!book.hasExtractableText`) with a `'No text layer'` hint in `SynopticStudioView`.
    *   `uploads_view.dart`, `upload_drop_target.dart`, `upload_review_dialog.dart`, & `directory_scanner_*.dart`:
        *   Add `'.pdf'` to `supportedBookExtensions` across `directory_scanner_io.dart`, `directory_scanner_stub.dart`, and `directory_scanner_web.dart`; stream `XFile` handles on IO and native `web.Blob` handles across Web file picker, `webkitdirectory` folder scan, and HTML5 `drop` (`DataTransfer.files`) without `readAsBytes()` or `arrayBuffer()`.
        *   Use `StagedUploadJob.formatDestinationPreview()` in both `uploads_view.dart` and `upload_review_dialog.dart`, display PDF `page_count` and the companion attachment / `force_separate_book` toggle when `matchedBook` is present, and show a `"PDF queued for background processing"` snackbar when `commitUploadJob` returns `null` (`HTTP 202`).

#### 20. Flutter Widget Tests & Synchronized Go Static Source-Contract Checks

*   **Target Files:**
    *   `apps/app/test/ui/features/reader/pdf_reader_view_test.dart` (`Create`)
    *   `apps/app/test/ui/tactile_scriptorium_e2e_test.dart` (`Modify`)
    *   `apps/app/test/ui/features/reader_view_test.dart` (`Modify`)
    *   `apps/app/test/ui/features/fixed_layout_reader_test.dart` (`Modify`)
    *   `apps/app/test/ui/features/book_detail_view_test.dart` (`Modify`)
    *   `apps/app/test/ui/features/audiobook_player_view_test.dart` (`Modify`)
    *   `apps/app/test/ui/features/search_view_test.dart` (`Modify`)
    *   `apps/app/test/ui/features/synoptic_studio_view_test.dart` (`Modify`)
    *   `apps/app/test/ui/features/uploads_view_test.dart` (`Modify`)
    *   `apps/app/test/ui/features/upload_review_dialog_test.dart` (`Modify`)
    *   `apps/app/test/ui/features/directory_scanner_test.dart` (`Modify`)
    *   `apps/app/test/ui/features/study_deck_export_dialog_test.dart` (`Modify`)
    *   `apps/app/test/ui/router_test.dart` (`Modify`)
    *   `apps/server/internal/api/ui_e2e_test.go` (`Modify`)
*   **Type / Scope:** Widget Test Coverage & Static Source-Contract Synchronization
*   **Proposed Changes:**
    *   Verify `BookReaderDispatcher` routing (including `/books/:bookId/:chapterIdentifier`, legacy query-preserving redirects, and `EPUB | PDF` switcher); `PdfReaderView` via fake `PdfViewportAdapter` (page progress debounce, spread toggle, outline jump, `Previously On` `Up to Page N` badge and zero-chapter hiding, search bar, normalized highlight creation/view/delete, and 1-tap `Original` / `Dark OLED` toggle); `BookDetailView` and `AudiobookPlayerView` companion PDF actions and `Scanned PDF` states; `SearchView` and `SynopticStudioView` `p. N` deep-links and scan-only disabling; and `.pdf` picker/drop + `202` queued commit snackbar handling.
    *   Shelfd's Go test suite in `apps/server/internal/api/ui_e2e_test.go` statically inspects Flutter `.dart` source files for required widget keys, class definitions, strings, and `ShelfdColors` token usage (`T5_01` forbids legacy `AppTokens.bone*` / `0xFF7C3AED` across `lib/ui/features/`). Update `F08_T1_04` and `F10_T1_04` in `ui_e2e_test.go` and `F10-T1-01` in `tactile_scriptorium_e2e_test.dart` alongside Phase 4 for `reader/shared/kindle_selection_toolbar.dart` and `.pdf`-inclusive dropzone copy, plus test `SPAHandler` `.wasm`/`.mjs` `must-revalidate` headers against a `t.TempDir()` fixture.

*   **Phase 4 Checkpoint:** `pnpm lint && pnpm test && pnpm turbo run build:web`

---

### Phase 5: Live-Server E2E Suite, CI WASM/ELF Assertions, & Documentation

#### 21. Live Go-Server End-to-End PDF Integration Suite

*   **Target Files:**
    *   `apps/app/test_live/pdf_support_e2e_test.dart` (`Create`)
*   **Type / Scope:** Live-Server End-to-End Verification (`test_live/*_test.dart`)
*   **Proposed Changes:**
    *   Against a live `shelfd` binary (spawning `../server/dist/shelfd` on an ephemeral `127.0.0.1` port when `SHELFD_LIVE_URL` is unset, automatically discovered by `pnpm --filter @shelfd/app test:live`), verify:
        1. Streaming stage and `202 Accepted` async commit of a multi-page digital PDF and a scanned zero-text PDF (`text_layer_status = 'none'` completing at `100%` queue status with `422 pdf_no_text_layer` on empty Markdown export and `200` once a user highlight note is added).
        2. `/data/covers/<book_id>.jpg` cover rendering with zero `cover.*` sidecars written into `/library`, in-place sibling `/library/.../cover.*` reuse, and stable `book_files` ULIDs across repeat `/api/v1/library/scan` runs.
        3. `HEAD` and `206 Partial Content` byte-range streaming on `/api/v1/books/{id}/files/{fileId}/stream` with CORS-exposed `Content-Range`, `Content-Length`, and quoted `ETag` headers.
        4. `Audiobook + Companion PDF` (`00-Map.pdf` + `01-Track.m4b`) precedence and searchability without interpolated read-along timelines, plus `DeleteBookFile` `.epub` removal promoting and indexing a sibling `.pdf`.
        5. Cross-device `(book_id, user_id, format)` progress sync across `'epub'` and `'pdf'` plus normalized PDF highlight persistence across rescans.

#### 22. CI Static WASM / Native `.so` Assertions & User Documentation

*   **Target Files:**
    *   `.github/workflows/ci.yml` (`Modify`)
    *   `README.md` (`Modify`)
*   **Type / Scope:** Pull-Request CI Verification Gates & User Documentation
*   **Proposed Changes:**
    *   `ci.yml`: After `pnpm turbo run build:web` (`--no-web-resources-cdn`), assert `apps/app/build/web/assets/packages/pdfrx/assets/pdfium.wasm` exists locally with zero external CDN references; after `pnpm --filter @shelfd/app build:aab --debug`, assert `libpdfium.so` and `libpdfrx_pdfium_gate.so` are present inside `app-debug.aab` alongside the existing merged-manifest (`! grep -q 'android.permission.CAMERA'`) and `readelf -lW` `>= 0x4000` (16 KB) ELF `LOAD` alignment gates.
    *   `README.md`: Document standalone PDF, dual-format `EPUB + PDF`, and audiobook companion PDF workflows, `SHELFD_STORAGE_MAX_UPLOAD_BYTES`, and sidecar-clean `/data/covers` behavior.

*   **Phase 5 Checkpoint:** `pnpm --filter @shelfd/server build && pnpm turbo run build:web && pnpm lint && pnpm test && pnpm --filter @shelfd/plugin-notebooklm test && pnpm --filter @shelfd/app test:live && pnpm --filter @shelfd/app build:aab --debug`

---

### Verification Plan

*   **Compilation & Packaging:**
    *   Standalone Go server: `pnpm --filter @shelfd/server build`
    *   Built-in NotebookLM plugin: `pnpm --filter @shelfd/plugin-notebooklm test`
    *   Air-gapped Flutter Web bundle: `pnpm turbo run build:web` (invoking `flutter build web --release --no-web-resources-cdn` and asserting `apps/app/build/web/assets/packages/pdfrx/assets/pdfium.wasm` exists locally with zero external CDN URLs)
    *   Android App Bundle & 16 KB ELF gate: `pnpm --filter @shelfd/app build:aab --debug`, asserting zero `android.permission.CAMERA` entries in merged `AndroidManifest.xml`, presence of `libpdfium.so` and `libpdfrx_pdfium_gate.so`, and `>= 0x4000` `LOAD` alignment via `readelf -lW` across all `arm64-v8a` and `x86_64` `.so` files.
*   **Unit & Widget Tests:**
    *   Go server unit & integration suite (SQLite FTS5 + `sqlite-vec` + SQLite/PostgreSQL DDL parity + `-internal-parse-pdf` subprocess, including `413` upload-limit, `422` `pdf_password_protected` / `pdf_no_text_layer`, and child memory-cap tests in `books_test.go` and `pdf_test.go`; live PostgreSQL repository tests run via `SHELFD_TEST_POSTGRES_URL`, `TEST_POSTGRES_DSN`, or a reachable local `localhost:5432` PostgreSQL instance): `pnpm --filter @shelfd/server test`
    *   Flutter unit & widget suite: `pnpm --filter @shelfd/app test`
*   **Static Analysis & Linting:**
    *   `pnpm lint` (`go vet -tags sqlite_fts5 ./...` and `flutter analyze --no-fatal-infos --no-fatal-warnings`)
*   **Live-Server E2E Verification:**
    *   `pnpm --filter @shelfd/app test:live` verifying streaming `.pdf` upload and `202` async commit, zero `/library` sidecars, in-place `book_files` ULID stability across rescans, `epub > audiobook > pdf` directory precedence, `206` CORS byte-range streaming with quoted `ETag`, normalized PDF highlights, unified `epub`/`pdf` progress sync, and scanned-PDF `100%` queue completion.
