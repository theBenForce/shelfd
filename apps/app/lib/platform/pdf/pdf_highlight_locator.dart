import 'package:flutter/widgets.dart';
import 'package:pdfrx/pdfrx.dart';
import '../../domain/annotations.dart';

class PdfHighlightLocator {
  const PdfHighlightLocator._();

  /// Converts selected fragment [PdfRect]s (bottom-left PDF page coordinates)
  /// into normalized `[left, bottom, right, top]` rects in `[0..1]`.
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
            PdfHighlightRect(left: left, bottom: bottom, right: right, top: top),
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

  /// Extracts all line bounding rects across multi-line PDF selection ranges.
  static List<PdfRect> rectsFromRanges(List<PdfPageTextRange> ranges) {
    final rects = <PdfRect>[];
    for (final range in ranges) {
      final lineRects = range.enumerateFragmentBoundingRects();
      if (lineRects.isNotEmpty) {
        for (final entry in lineRects) {
          rects.add(entry.bounds);
        }
      } else {
        rects.add(range.bounds);
      }
    }
    return rects;
  }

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

  static void paintPageHighlights({
    required Canvas canvas,
    required Rect pageRect,
    required PdfPage page,
    required List<Highlight> highlights,
    required Color Function(HighlightTone tone) resolveColor,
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
        ..color = resolveColor(hl.tone)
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
