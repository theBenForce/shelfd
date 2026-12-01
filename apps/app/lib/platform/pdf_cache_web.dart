// On Web, startup initialization is intentionally a no-op so pdfrx 3.2.0's
// bundled local assets/packages/pdfrx/assets/pdfium.wasm lazy-loads only when
// PdfReaderView mounts.

Future<void> initPdfPlatform() async {}

Future<void> purgePdfDiskCache() async {}
