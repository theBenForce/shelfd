import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui_web' as ui_web;
import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;
import 'html_frame_models.dart';

export 'html_frame_models.dart';

bool get requiresNativeMediaCookie => false;

final Set<String> _registeredViewTypes = <String>{};
final Map<String, _WebFrameRecord> _mountedFrames = <String, _WebFrameRecord>{};
JSFunction? _windowMessageListener;
ReadalongFrameHighlight? _lastHighlight;

class _WebFrameRecord {
  final String slotId;
  String viewKey;
  String url;
  String expectedOrigin;
  Object? activeOwner;
  web.HTMLIFrameElement? iframe;
  OnReadalongClick? onReadalongClick;
  OnToggleControls? onToggleControls;
  OnPageTap? onPageTap;
  OnSwipePage? onSwipePage;
  OnPageDimensions? onPageDimensions;
  OnFrameAuthError? onAuthError;

  _WebFrameRecord({
    required this.slotId,
    required this.viewKey,
    required this.url,
    required this.expectedOrigin,
  });
}

String _resolveOrigin(String url) {
  final parsed = Uri.tryParse(url);
  if (parsed != null && parsed.hasScheme && parsed.host.isNotEmpty) {
    final port = parsed.hasPort ? ':${parsed.port}' : '';
    return '${parsed.scheme}://${parsed.host}$port';
  }
  return web.window.location.origin;
}

ReadalongFrameHighlight? get lastReadalongHighlight => _lastHighlight;

String activeFragmentForViewKey(String viewKey) {
  final hl = _lastHighlight;
  if (hl == null || hl.fragmentId.isEmpty) return '';
  if (hl.targetViewKey != null && hl.targetViewKey != viewKey) return '';
  return hl.fragmentId;
}

void resetHtmlFrameHighlightsForTest() {
  _lastHighlight = null;
  _mountedFrames.clear();
}

void simulateHtmlFrameReadalongClickForTest(
  String viewKey,
  String fragmentId, {
  double? relX,
  List<String>? candidateFragmentIds,
}) {
  for (final record in _mountedFrames.values) {
    if (record.viewKey == viewKey) {
      record.onReadalongClick?.call(fragmentId, relX, candidateFragmentIds);
      return;
    }
  }
}

void simulateHtmlFrameAuthErrorForTest(
  String viewKey, [
  int statusCode = 401,
]) {
  for (final record in _mountedFrames.values) {
    if (record.viewKey == viewKey) {
      record.onAuthError?.call(statusCode);
      return;
    }
  }
}

Future<void> seedHtmlAuthCookie({
  required String serverBaseUrl,
  required String mediaJwt,
}) async {}

Future<void> clearHtmlAuthCookies() async {}

void _ensureMessageListener() {
  if (_windowMessageListener != null) return;
  _windowMessageListener = (web.Event rawEvent) {
    final event = rawEvent as web.MessageEvent;
    final sourceWin = event.source;
    if (sourceWin == null) return;

    _WebFrameRecord? matched;
    for (final record in _mountedFrames.values) {
      final iframe = record.iframe;
      if (iframe != null && iframe.isConnected && iframe.contentWindow == sourceWin) {
        matched = record;
        break;
      }
    }
    if (matched == null) return;
    if (matched.expectedOrigin.isNotEmpty && event.origin != matched.expectedOrigin) {
      return;
    }

    final data = event.data;
    if (data == null || data.isUndefinedOrNull) return;
    try {
      final obj = data as JSObject;
      if (!obj.has('type')) return;
      final typeAny = obj.getProperty<JSAny?>('type'.toJS);
      if (typeAny == null || !typeAny.isA<JSString>()) return;
      final type = (typeAny as JSString).toDart;

      double? parseRelX() {
        final relXAny = obj.getProperty<JSAny?>('relX'.toJS);
        return (relXAny != null && relXAny.isA<JSNumber>())
            ? (relXAny as JSNumber).toDartDouble
            : null;
      }

      if (type == 'shelfd:readalong-click') {
        final ids = <String>[];
        final seen = <String>{};
        void addId(String raw) {
          final t = raw.trim();
          if (t.isNotEmpty && seen.add(t)) ids.add(t);
        }

        final fragAny = obj.getProperty<JSAny?>('fragmentId'.toJS);
        if (fragAny != null && fragAny.isA<JSString>()) {
          addId((fragAny as JSString).toDart);
        }
        final idsAny = obj.getProperty<JSAny?>('fragmentIds'.toJS);
        if (idsAny != null && !idsAny.isUndefinedOrNull) {
          final list = idsAny.dartify();
          if (list is List) {
            for (final item in list) {
              if (item != null) addId(item.toString());
            }
          }
        }
        final relX = parseRelX();
        if (ids.isNotEmpty && matched.onReadalongClick != null) {
          matched.onReadalongClick!(ids.first, relX, ids);
        } else if (relX != null && matched.onPageTap != null) {
          matched.onPageTap!(relX);
        } else {
          matched.onToggleControls?.call();
        }
      } else if (type == 'shelfd:toggle-controls' || type == 'shelfd:page-tap') {
        final relX = parseRelX();
        if (relX != null && matched.onPageTap != null) {
          matched.onPageTap!(relX);
        } else {
          matched.onToggleControls?.call();
        }
      } else if (type == 'shelfd:swipe') {
        final dirAny = obj.getProperty<JSAny?>('direction'.toJS);
        if (dirAny != null && dirAny.isA<JSString>()) {
          final dir = (dirAny as JSString).toDart;
          if (dir == 'next') matched.onSwipePage?.call(1);
          if (dir == 'prev') matched.onSwipePage?.call(-1);
        }
      } else if (type == 'shelfd:page-dimensions') {
        final wAny = obj.getProperty<JSAny?>('width'.toJS);
        final hAny = obj.getProperty<JSAny?>('height'.toJS);
        if (wAny != null &&
            wAny.isA<JSNumber>() &&
            hAny != null &&
            hAny.isA<JSNumber>()) {
          final w = (wAny as JSNumber).toDartDouble;
          final h = (hAny as JSNumber).toDartDouble;
          if (w > 0 && h > 0) matched.onPageDimensions?.call(w, h);
        }
      }
    } catch (_) {}
  }.toJS;
  web.window.addEventListener('message', _windowMessageListener);
}

void _postHighlight(_WebFrameRecord record, ReadalongFrameHighlight hl) {
  final iframe = record.iframe;
  if (iframe == null || !iframe.isConnected) return;
  final isTarget = hl.fragmentId.isNotEmpty &&
      (hl.targetViewKey == null || hl.targetViewKey == record.viewKey);
  final payload = <String, Object?>{
    'type': 'shelfd:readalong-highlight',
    'bookId': hl.bookId ?? '',
    'chapterHref': isTarget ? (hl.chapterHref ?? '') : '',
    'fragmentId': isTarget ? hl.fragmentId : '',
    'activeClass': hl.activeClass,
    'playbackActiveClass': hl.playbackActiveClass,
    'playing': isTarget ? hl.playing : false,
  }.jsify();
  final targetOrigin = record.expectedOrigin.isNotEmpty
      ? record.expectedOrigin
      : web.window.location.origin;
  try {
    iframe.contentWindow?.postMessage(payload, targetOrigin.toJS);
  } catch (_) {}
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
  for (final record in _mountedFrames.values) {
    _postHighlight(record, hl);
  }
}

class HtmlPageFrame extends StatefulWidget {
  final String slotId;
  final String viewKey;
  final String url;
  final double width;
  final double height;
  final int authEpoch;
  final OnReadalongClick? onReadalongClick;
  final OnToggleControls? onToggleControls;
  final OnPageTap? onPageTap;
  final OnSwipePage? onSwipePage;
  final OnPageDimensions? onPageDimensions;
  final OnFrameAuthError? onAuthError;

  const HtmlPageFrame({
    super.key,
    required this.slotId,
    required this.viewKey,
    required this.url,
    required this.width,
    required this.height,
    this.authEpoch = 0,
    this.onReadalongClick,
    this.onToggleControls,
    this.onPageTap,
    this.onSwipePage,
    this.onPageDimensions,
    this.onAuthError,
  });

  @override
  State<HtmlPageFrame> createState() => _HtmlPageFrameState();
}

class _HtmlPageFrameState extends State<HtmlPageFrame> {
  late final String _viewType;
  late final _WebFrameRecord _record;

  @override
  void initState() {
    super.initState();
    _ensureMessageListener();
    _viewType = 'shelfd-html-slot-${widget.slotId}';
    _record = _mountedFrames[widget.slotId] ??
        _WebFrameRecord(
          slotId: widget.slotId,
          viewKey: widget.viewKey,
          url: widget.url,
          expectedOrigin: _resolveOrigin(widget.url),
        );
    _syncRecord();
    _mountedFrames[widget.slotId] = _record;

    if (_registeredViewTypes.add(_viewType)) {
      ui_web.platformViewRegistry.registerViewFactory(
        _viewType,
        (int _) {
          final current = _mountedFrames[widget.slotId];
          final iframe =
              web.document.createElement('iframe') as web.HTMLIFrameElement;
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
              final rec = _mountedFrames[widget.slotId];
              final hl = _lastHighlight;
              if (rec != null && hl != null) _postHighlight(rec, hl);
            }.toJS,
          );
          if (current != null) {
            current.iframe = iframe;
            if (current.url.isNotEmpty) {
              iframe.src = current.url;
            }
          }
          return iframe;
        },
      );
    } else if (_record.iframe != null && _record.iframe!.src != widget.url) {
      _record.iframe!.src = widget.url;
    }
  }

  void _syncRecord() {
    _record.activeOwner = this;
    _record.url = widget.url;
    _record.viewKey = widget.viewKey;
    _record.expectedOrigin = _resolveOrigin(widget.url);
    _record.onReadalongClick = widget.onReadalongClick;
    _record.onToggleControls = widget.onToggleControls;
    _record.onPageTap = widget.onPageTap;
    _record.onSwipePage = widget.onSwipePage;
    _record.onPageDimensions = widget.onPageDimensions;
    _record.onAuthError = widget.onAuthError;
  }

  @override
  void didUpdateWidget(covariant HtmlPageFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncRecord();
    final iframe = _record.iframe;
    if (iframe != null &&
        (oldWidget.url != widget.url ||
            oldWidget.authEpoch != widget.authEpoch)) {
      iframe.src = widget.url;
    }
  }

  @override
  void dispose() {
    if (identical(_record.activeOwner, this)) {
      _record.activeOwner = null;
      _record.iframe = null;
      final current = _mountedFrames[widget.slotId];
      if (identical(current, _record)) {
        _mountedFrames.remove(widget.slotId);
      }
    }
    if (_mountedFrames.isEmpty && _windowMessageListener != null) {
      web.window.removeEventListener('message', _windowMessageListener);
      _windowMessageListener = null;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: Key('html-frame-${widget.slotId}'),
      width: widget.width,
      height: widget.height,
      child: HtmlElementView(
        key: ValueKey<String>(_viewType),
        viewType: _viewType,
      ),
    );
  }
}
