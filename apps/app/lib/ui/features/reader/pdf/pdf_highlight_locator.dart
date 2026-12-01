import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';
import '../../../../data/models/highlight.dart';

class PdfHighlightLocator {
  const PdfHighlightLocator._();

  /// Converts selected fragment [PdfRect]s (bottom-left PDF page coordinates,
  /// where `PdfRect(left, top, right, bottom)` has `bottom < top`) into
  /// normalized `[left, bottom, right, top]` coordinates in `[0..1]`.
  static PdfHighlightLocation buildLocation({
    required int pageNumber,
    required double pageWidth,
    required double pageHeight,
    required List<PdfRect> pdfRects,
    int? startChar,
    int? endChar,
    String? prefix,
    String? suffix,
  }) {
    final normalized = <PdfHighlightRect>[];
    if (pageWidth > 0 && pageHeight > 0) {
      for (final rect in pdfRects) {
        final left = (rect.left / pageWidth).clamp(0.0, 1.0);
        final right = (rect.right / pageWidth).clamp(0.0, 1.0);
        final bottom = (rect.bottom / pageHeight).clamp(0.0, 1.0);
        final top = (rect.top / pageHeight).clamp(0.0, 1.0);
        if (left < right && bottom < top) {
          normalized.add(
            PdfHighlightRect(
              left: left,
              bottom: bottom,
              right: right,
              top: top,
            ),
          );
        }
      }
    }
    return PdfHighlightLocation(
      v: 1,
      page: pageNumber,
      startChar: startChar,
      endChar: endChar,
      prefix: prefix,
      suffix: suffix,
      rects: normalized,
    );
  }

  /// Reconstructs [PdfRect]s (`PdfRect(left, top, right, bottom)`) from a
  /// normalized [PdfHighlightLocation].
  static List<PdfRect> toPagePdfRects(
    PdfHighlightLocation location, {
    required double pageWidth,
    required double pageHeight,
  }) {
    if (pageWidth <= 0 || pageHeight <= 0) return const [];
    return location.rects
        .map(
          (r) => PdfRect(
            r.left * pageWidth,
            r.top * pageHeight,
            r.right * pageWidth,
            r.bottom * pageHeight,
          ),
        )
        .toList();
  }

  /// Paints saved PDF highlights for [page] directly inside `pagePaintCallbacks`
  /// so they render at 60fps untinted by any `pageImageColorFilter`.
  static void paintPageHighlights({
    required Canvas canvas,
    required Rect pageRect,
    required PdfPage page,
    required List<Highlight> highlights,
    String? bookFileId,
  }) {
    final pageHighlights = highlightsForPage(
      highlights,
      pageNumber: page.pageNumber,
      bookFileId: bookFileId,
    );
    if (pageHighlights.isEmpty) return;

    for (final hl in pageHighlights) {
      final loc = hl.pdfLocation;
      if (loc == null || loc.rects.isEmpty) continue;
      final paint = Paint()
        ..color = hl.highlightColor.cardColor.withValues(alpha: 0.42)
        ..style = PaintingStyle.fill;
      final pdfRects = toPagePdfRects(
        loc,
        pageWidth: page.width,
        pageHeight: page.height,
      );
      for (final pdfRect in pdfRects) {
        final canvasRect = pdfRect.toRectInDocument(
          page: page,
          pageRect: pageRect,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(canvasRect, const Radius.circular(2)),
          paint,
        );
      }
    }
  }

  /// Filters [highlights] down to PDF highlights belonging to [pageNumber] and
  /// optionally matching [bookFileId].
  static List<Highlight> highlightsForPage(
    List<Highlight> highlights, {
    required int pageNumber,
    String? bookFileId,
  }) {
    return highlights.where((h) {
      if (h.format != 'pdf') return false;
      final hlPage = h.pageNumber ?? h.pdfLocation?.page;
      if (hlPage != pageNumber) return false;
      if (bookFileId != null &&
          bookFileId.isNotEmpty &&
          h.bookFileId != null &&
          h.bookFileId!.isNotEmpty &&
          h.bookFileId != bookFileId) {
        return false;
      }
      return true;
    }).toList();
  }

  /// Hit-tests a normalized `[0..1]` bottom-left PDF point against saved PDF
  /// highlights on [pageNumber].
  static Highlight? hitTestNormalizedPoint({
    required List<Highlight> highlights,
    required int pageNumber,
    required double normalizedX,
    required double normalizedY,
    String? bookFileId,
  }) {
    final pageHighlights = highlightsForPage(
      highlights,
      pageNumber: pageNumber,
      bookFileId: bookFileId,
    );
    for (final hl in pageHighlights.reversed) {
      final loc = hl.pdfLocation;
      if (loc == null) continue;
      for (final r in loc.rects) {
        if (normalizedX >= r.left &&
            normalizedX <= r.right &&
            normalizedY >= r.bottom &&
            normalizedY <= r.top) {
          return hl;
        }
      }
    }
    return null;
  }

  /// Hit-tests a document-space [documentOffset] inside [pageRect] for [page].
  static Highlight? hitTestDocumentOffset({
    required List<Highlight> highlights,
    required PdfPage page,
    required Rect pageRect,
    required Offset documentOffset,
    String? bookFileId,
  }) {
    if (!pageRect.contains(documentOffset) ||
        pageRect.width <= 0 ||
        pageRect.height <= 0) {
      return null;
    }
    final normalizedX = (documentOffset.dx - pageRect.left) / pageRect.width;
    // Flip Y from top-left canvas space to bottom-left PDF space.
    final normalizedY =
        1.0 - ((documentOffset.dy - pageRect.top) / pageRect.height);
    return hitTestNormalizedPoint(
      highlights: highlights,
      pageNumber: page.pageNumber,
      normalizedX: normalizedX,
      normalizedY: normalizedY,
      bookFileId: bookFileId,
    );
  }
}
