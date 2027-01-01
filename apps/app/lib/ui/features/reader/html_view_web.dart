import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui_web' as ui_web;
import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;
import 'html_view_models.dart';

export 'html_view_models.dart';

bool get requiresNativeMediaCookie => false;

final Set<String> _registeredViews = <String>{};
final Map<String, web.HTMLIFrameElement> _activeIframes = <String, web.HTMLIFrameElement>{};
final Map<String, String> _iframeViewKeys = <String, String>{};
final Map<String, OnReadalongClick?> _readalongClickCallbacks = <String, OnReadalongClick?>{};
final Map<String, OnToggleControls?> _toggleControlsCallbacks = <String, OnToggleControls?>{};
final Map<String, OnPageTap?> _pageTapCallbacks = <String, OnPageTap?>{};
final Map<String, OnSwipePage?> _swipePageCallbacks = <String, OnSwipePage?>{};
final Map<String, OnPageDimensions?> _pageDimensionsCallbacks = <String, OnPageDimensions?>{};
bool _windowMessageListenerAttached = false;
ReadalongFrameHighlight? _lastHighlight;

ReadalongFrameHighlight? get lastReadalongHighlight => _lastHighlight;

String activeFragmentForViewKey(String viewKey) {
  final hl = _lastHighlight;
  if (hl == null || hl.fragmentId.isEmpty) return '';
  if (hl.targetViewKey != null && hl.targetViewKey != viewKey) return '';
  return hl.fragmentId;
}

void resetHtmlFrameHighlightsForTest() {
  _lastHighlight = null;
  _readalongClickCallbacks.clear();
}

void simulateHtmlFrameReadalongClickForTest(
  String viewKey,
  String fragmentId, {
  double? relX,
  List<String>? candidateFragmentIds,
}) {
  _readalongClickCallbacks[viewKey]?.call(
    fragmentId,
    relX,
    candidateFragmentIds,
  );
}

Future<void> seedHtmlAuthCookie({
  required String serverBaseUrl,
  required String mediaJwt,
}) async {}

Future<void> clearHtmlAuthCookies() async {}

void _ensureWindowMessageListener() {
  if (_windowMessageListenerAttached) return;
  _windowMessageListenerAttached = true;
  web.window.addEventListener(
    'message',
    (web.Event rawEvent) {
      final event = rawEvent as web.MessageEvent;
      final data = event.data;
      if (data == null || data.isUndefinedOrNull) return;
      try {
        final obj = data as JSObject;
        if (!obj.has('type')) return;
        final typeAny = obj.getProperty<JSAny?>('type'.toJS);
        if (typeAny == null || !typeAny.isA<JSString>()) return;
        final type = (typeAny as JSString).toDart;

        String? matchedViewKey;
        final sourceWin = event.source;
        if (sourceWin != null) {
          for (final entry in _activeIframes.entries) {
            if (entry.value.isConnected && entry.value.contentWindow == sourceWin) {
              matchedViewKey = _iframeViewKeys[entry.key];
              break;
            }
          }
          if (matchedViewKey == null) {
            for (final entry in _activeIframes.entries) {
              if (entry.value.contentWindow == sourceWin) {
                matchedViewKey = _iframeViewKeys[entry.key];
                break;
              }
            }
          }
        }
        if (matchedViewKey == null) return;

        double? parseRelX() {
          final relXAny = obj.getProperty<JSAny?>('relX'.toJS);
          if (relXAny != null && relXAny.isA<JSNumber>()) {
            return (relXAny as JSNumber).toDartDouble;
          }
          return null;
        }

        if (type == 'shelfd:readalong-click') {
          final fragAny = obj.getProperty<JSAny?>('fragmentId'.toJS);
          final idsAny = obj.getProperty<JSAny?>('fragmentIds'.toJS);
          final relX = parseRelX();
          final candidateIds = <String>[];
          final seenIds = <String>{};
          void addId(String raw) {
            final trimmed = raw.trim();
            if (trimmed.isNotEmpty && seenIds.add(trimmed)) {
              candidateIds.add(trimmed);
            }
          }
          if (fragAny != null && fragAny.isA<JSString>()) {
            addId((fragAny as JSString).toDart);
          }
          if (idsAny != null && !idsAny.isUndefinedOrNull) {
            final dartified = idsAny.dartify();
            if (dartified is List) {
              for (final item in dartified) {
                if (item != null) addId(item.toString());
              }
            }
          }
          final primaryId = candidateIds.isNotEmpty ? candidateIds.first : '';
          final clickCb = _readalongClickCallbacks[matchedViewKey];
          if (primaryId.isNotEmpty && clickCb != null) {
            clickCb(primaryId, relX, candidateIds);
          } else {
            final pageTap = _pageTapCallbacks[matchedViewKey];
            if (relX != null && pageTap != null) {
              pageTap(relX);
            } else {
              _toggleControlsCallbacks[matchedViewKey]?.call();
            }
          }
        } else if (type == 'shelfd:toggle-controls') {
          final relX = parseRelX();
          final pageTap = _pageTapCallbacks[matchedViewKey];
          if (relX != null && pageTap != null) {
            pageTap(relX);
          } else {
            _toggleControlsCallbacks[matchedViewKey]?.call();
          }
        } else if (type == 'shelfd:swipe') {
          final dirAny = obj.getProperty<JSAny?>('direction'.toJS);
          if (dirAny != null && dirAny.isA<JSString>()) {
            final dir = (dirAny as JSString).toDart;
            if (dir == 'next') {
              _swipePageCallbacks[matchedViewKey]?.call(1);
            } else if (dir == 'prev') {
              _swipePageCallbacks[matchedViewKey]?.call(-1);
            }
          }
        } else if (type == 'shelfd:page-dimensions') {
          final wAny = obj.getProperty<JSAny?>('width'.toJS);
          final hAny = obj.getProperty<JSAny?>('height'.toJS);
          if (wAny != null && wAny.isA<JSNumber>() && hAny != null && hAny.isA<JSNumber>()) {
            final w = (wAny as JSNumber).toDartDouble;
            final h = (hAny as JSNumber).toDartDouble;
            if (w > 0 && h > 0) {
              _pageDimensionsCallbacks[matchedViewKey]?.call(w, h);
            }
          }
        }
      } catch (_) {}
    }.toJS,
  );
}

void _postHighlightToIframe(
  String iframeViewKey,
  web.HTMLIFrameElement iframe,
  ReadalongFrameHighlight hl,
) {
  final isTarget = hl.fragmentId.isNotEmpty &&
      (hl.targetViewKey == null || hl.targetViewKey == iframeViewKey);
  final payload = <String, Object?>{
    'type': 'shelfd:readalong-highlight',
    'bookId': hl.bookId ?? '',
    'chapterHref': isTarget ? (hl.chapterHref ?? '') : '',
    'fragmentId': isTarget ? hl.fragmentId : '',
    'activeClass': hl.activeClass,
    'playbackActiveClass': hl.playbackActiveClass,
    'playing': isTarget ? hl.playing : false,
  }.jsify();

  try {
    iframe.contentWindow?.postMessage(payload, '*'.toJS);
  } catch (_) {}
}

Widget buildHtmlFrame({
  required String viewKey,
  required String url,
  required double width,
  required double height,
  OnReadalongClick? onReadalongClick,
  OnToggleControls? onToggleControls,
  OnPageTap? onPageTap,
  OnSwipePage? onSwipePage,
  OnPageDimensions? onPageDimensions,
}) {
  _ensureWindowMessageListener();
  _readalongClickCallbacks[viewKey] = onReadalongClick;
  _toggleControlsCallbacks[viewKey] = onToggleControls;
  _pageTapCallbacks[viewKey] = onPageTap;
  _swipePageCallbacks[viewKey] = onSwipePage;
  _pageDimensionsCallbacks[viewKey] = onPageDimensions;

  final uniqueKey = '${viewKey}_${url.hashCode}';
  _iframeViewKeys[uniqueKey] = viewKey;
  if (!_registeredViews.contains(uniqueKey)) {
    _registeredViews.add(uniqueKey);
    ui_web.platformViewRegistry.registerViewFactory(
      uniqueKey,
      (int id) {
        final iframe = web.document.createElement('iframe') as web.HTMLIFrameElement;
        iframe.src = url;
        iframe.style.border = 'none';
        iframe.style.width = '100%';
        iframe.style.height = '100%';
        iframe.style.overflow = 'hidden';
        iframe.style.setProperty('touch-action', 'none');
        iframe.style.setProperty('overscroll-behavior', 'none');
        iframe.setAttribute('scrolling', 'no');
        iframe.setAttribute('frameBorder', '0');
        iframe.addEventListener(
          'load',
          (web.Event _) {
            final hl = _lastHighlight;
            if (hl != null) {
              _postHighlightToIframe(viewKey, iframe, hl);
            }
          }.toJS,
        );
        _activeIframes[uniqueKey] = iframe;
        _iframeViewKeys[uniqueKey] = viewKey;
        return iframe;
      },
    );
  } else {
    final existing = _activeIframes[uniqueKey];
    if (existing != null && existing.src != url) {
      existing.src = url;
    }
  }

  return SizedBox(
    width: width,
    height: height,
    child: HtmlElementView(
      key: ValueKey(uniqueKey),
      viewType: uniqueKey,
    ),
  );
}

void highlightHtmlFrame({
  String? targetViewKey,
  String? bookId,
  String? chapterHref,
  required String fragmentId,
  String activeClass = '-epub-media-overlay-active',
  String playbackActiveClass = '-epub-media-overlay-playing',
  bool playing = true,
}) {
  final hl = ReadalongFrameHighlight(
    targetViewKey: targetViewKey,
    bookId: bookId,
    chapterHref: chapterHref,
    fragmentId: fragmentId,
    activeClass: activeClass,
    playbackActiveClass: playbackActiveClass,
    playing: playing,
  );
  _lastHighlight = hl;

  for (final entry in _activeIframes.entries) {
    final iframeViewKey = _iframeViewKeys[entry.key] ?? '';
    _postHighlightToIframe(iframeViewKey, entry.value, hl);
  }
}
