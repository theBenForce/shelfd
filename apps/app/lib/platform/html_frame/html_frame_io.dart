import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import '../device_pairing.dart';
import 'html_frame_models.dart';
import 'html_frame_stub.dart' as stub;

export 'html_frame_models.dart';

const int _maxSlotControllers = 2;
final LinkedHashMap<String, _SlotWebViewEntry> _slotControllers =
    LinkedHashMap<String, _SlotWebViewEntry>();

Future<void> _cookieOpChain = Future<void>.value();
int _cookieSeedRevision = 0;

Future<T> _runSerializedCookieOp<T>(Future<T> Function() action) {
  final completer = Completer<T>();
  _cookieOpChain = _cookieOpChain.catchError((_) {}).then((_) async {
    try {
      completer.complete(await action());
    } catch (e, st) {
      completer.completeError(e, st);
    }
  });
  return completer.future;
}

@visibleForTesting
final Set<Factory<OneSequenceGestureRecognizer>> webViewGestureRecognizers = {
  Factory<EagerGestureRecognizer>(EagerGestureRecognizer.new),
};

ReadalongFrameHighlight? _lastHighlight;

bool shouldUseHtmlViewStubForCurrentEnvironment() {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return true;
  if (!Platform.isAndroid && !Platform.isIOS) return true;
  return WebViewPlatform.instance == null;
}

bool get requiresNativeMediaCookie => !shouldUseHtmlViewStubForCurrentEnvironment();

ReadalongFrameHighlight? get lastReadalongHighlight =>
    shouldUseHtmlViewStubForCurrentEnvironment()
        ? stub.lastReadalongHighlight
        : _lastHighlight;

String activeFragmentForViewKey(String viewKey) {
  if (shouldUseHtmlViewStubForCurrentEnvironment()) {
    return stub.activeFragmentForViewKey(viewKey);
  }
  final hl = _lastHighlight;
  if (hl == null || hl.fragmentId.isEmpty) return '';
  if (hl.targetViewKey != null && hl.targetViewKey != viewKey) return '';
  return hl.fragmentId;
}

void resetHtmlFrameHighlightsForTest() {
  _lastHighlight = null;
  stub.resetHtmlFrameHighlightsForTest();
}

void simulateHtmlFrameReadalongClickForTest(
  String viewKey,
  String fragmentId, {
  double? relX,
  List<String>? candidateFragmentIds,
}) {
  if (shouldUseHtmlViewStubForCurrentEnvironment()) {
    stub.simulateHtmlFrameReadalongClickForTest(
      viewKey,
      fragmentId,
      relX: relX,
      candidateFragmentIds: candidateFragmentIds,
    );
    return;
  }
  for (final entry in _slotControllers.values) {
    if (entry.viewKey == viewKey) {
      entry.onReadalongClick?.call(fragmentId, relX, candidateFragmentIds);
      return;
    }
  }
}

void simulateHtmlFrameAuthErrorForTest(
  String viewKey, [
  int statusCode = 401,
]) {
  if (shouldUseHtmlViewStubForCurrentEnvironment()) {
    stub.simulateHtmlFrameAuthErrorForTest(viewKey, statusCode);
    return;
  }
  for (final entry in _slotControllers.values) {
    if (entry.viewKey == viewKey) {
      entry.onAuthError?.call(statusCode);
      return;
    }
  }
}

Future<void> seedHtmlAuthCookie({
  required String serverBaseUrl,
  required String mediaJwt,
}) async {
  if (shouldUseHtmlViewStubForCurrentEnvironment()) return;
  final trimmedBase = serverBaseUrl.trim();
  final trimmedJwt = mediaJwt.trim();
  if (trimmedBase.isEmpty || trimmedJwt.isEmpty) return;
  final uri = Uri.tryParse(trimmedBase);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return;

  await _runSerializedCookieOp(() async {
    final isSecure = uri.scheme.toLowerCase() == 'https';
    final origin = '${uri.scheme}://${uri.authority}';
    final cookieHeader =
        'shelfd_token=${Uri.encodeComponent(trimmedJwt)}; Path=/; HttpOnly; SameSite=Lax${isSecure ? '; Secure' : ''}';

    if (Platform.isAndroid) {
      final bridge = DevicePairingBridge();
      bool applied = false;
      try {
        applied =
            await bridge.setWebViewCookie(url: origin, cookie: cookieHeader);
      } finally {
        bridge.dispose();
      }
      if (!applied) {
        try {
          await WebViewCookieManager().setCookie(
            WebViewCookie(
              name: 'shelfd_token',
              value: trimmedJwt,
              domain: uri.host,
              path: '/',
            ),
          );
        } catch (_) {
          throw StateError(
            'Failed to apply HttpOnly media cookie on Android WebView.',
          );
        }
      }
      _cookieSeedRevision++;
      return;
    }

    await WebViewCookieManager().setCookie(
      WebViewCookie(
        name: 'shelfd_token',
        value: trimmedJwt,
        domain: uri.host,
        path: '/',
      ),
    );
    _cookieSeedRevision++;
  });
}

Future<void> clearHtmlAuthCookies() async {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return;
  await _runSerializedCookieOp(() async {
    _slotControllers.clear();
    _cookieSeedRevision++;
    if (Platform.isAndroid) {
      final bridge = DevicePairingBridge();
      try {
        await bridge.clearWebViewCookies();
      } finally {
        bridge.dispose();
      }
    }
    if ((Platform.isAndroid || Platform.isIOS) &&
        WebViewPlatform.instance != null) {
      try {
        await WebViewCookieManager().clearCookies();
      } catch (_) {}
    }
  });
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
  if (shouldUseHtmlViewStubForCurrentEnvironment()) {
    stub.highlightHtmlFrame(
      targetViewKey: targetViewKey,
      bookId: bookId,
      chapterHref: chapterHref,
      fragmentId: fragmentId,
      activeClass: activeClass,
      playbackActiveClass: playbackActiveClass,
      playing: playing,
    );
    return;
  }
  for (final entry in _slotControllers.values) {
    entry.applyHighlight(hl);
  }
}

@visibleForTesting
String buildViewportFitScript(double targetWidth, double targetHeight) {
  final tw = targetWidth.toStringAsFixed(2);
  final th = targetHeight.toStringAsFixed(2);
  // Preserves scroll-lock, eager touch gesture bridging, and ancestor+elementsFromPoint ID walks.
  return '''
(function(tw, th) {
  if (!document || !document.documentElement) return;
  function resetScroll(ev) {
    try { if (window.scrollX !== 0 || window.scrollY !== 0) window.scrollTo(0, 0); } catch (_) {}
    if (document.documentElement) { document.documentElement.scrollTop = 0; document.documentElement.scrollLeft = 0; }
    if (document.body) { document.body.scrollTop = 0; document.body.scrollLeft = 0; }
    if (ev && ev.target && ev.target.nodeType === 1) { ev.target.scrollTop = 0; ev.target.scrollLeft = 0; }
  }
  function enforceScrollLock() {
    if (!document.getElementById('shelfd-scroll-lock')) {
      var stEl = document.createElement('style');
      stEl.id = 'shelfd-scroll-lock';
      stEl.textContent =
        'html { position: fixed !important; inset: 0 !important; width: 100% !important; height: 100% !important; overflow: hidden !important; overflow: clip !important; overscroll-behavior: none !important; touch-action: none !important; }' +
        'body { position: fixed !important; overflow: hidden !important; overflow: clip !important; overscroll-behavior: none !important; touch-action: none !important; }' +
        '* { touch-action: none !important; overscroll-behavior: none !important; }';
      var parent = document.head || document.documentElement;
      if (parent) parent.appendChild(stEl);
    }
    var ds = document.documentElement.style;
    ds.setProperty('position', 'fixed', 'important');
    ds.setProperty('inset', '0', 'important');
    ds.setProperty('width', '100%', 'important');
    ds.setProperty('height', '100%', 'important');
    ds.setProperty('overflow', 'clip', 'important');
    ds.setProperty('overscroll-behavior', 'none', 'important');
    ds.setProperty('touch-action', 'none', 'important');
    if (document.body) {
      var bs = document.body.style;
      bs.setProperty('position', 'fixed', 'important');
      bs.setProperty('overflow', 'clip', 'important');
      bs.setProperty('overscroll-behavior', 'none', 'important');
      bs.setProperty('touch-action', 'none', 'important');
    }
    if (!window.__shelfdScrollLockInstalled) {
      window.__shelfdScrollLockInstalled = true;
      var slSx = 0, slSy = 0, slSt = 0;
      document.addEventListener('touchstart', function(ev) {
        if (!ev.touches || ev.touches.length !== 1) return;
        slSx = ev.touches[0].clientX; slSy = ev.touches[0].clientY; slSt = Date.now();
      }, { passive: true });
      document.addEventListener('touchmove', function(ev) {
        if (ev.touches && ev.touches.length > 1) { if (ev.cancelable) ev.preventDefault(); return; }
        if (!slSt || !ev.touches || ev.touches.length !== 1) return;
        if (Math.abs(ev.touches[0].clientX - slSx) > 10 || Math.abs(ev.touches[0].clientY - slSy) > 10) {
          if (ev.cancelable) ev.preventDefault();
        }
      }, { passive: false });
      document.addEventListener('touchend', function() { slSt = 0; }, { passive: true });
      document.addEventListener('touchcancel', function() { slSt = 0; }, { passive: true });
      document.addEventListener('wheel', function(ev) { if (ev.cancelable) ev.preventDefault(); }, { passive: false });
      window.addEventListener('scroll', resetScroll, true);
      document.addEventListener('scroll', resetScroll, true);
    }
    resetScroll();
  }
  if (!window.__shelfdGestureBridgeInstalled) {
    window.__shelfdGestureBridgeInstalled = true;
    var sx = 0, sy = 0, st = 0, moved = false, lastSwipe = 0, lastDrag = 0;
    var post = function(p) {
      if (window.ShelfdBridge && typeof window.ShelfdBridge.postMessage === 'function') {
        try { window.ShelfdBridge.postMessage(JSON.stringify(p)); } catch (_) {}
      }
    };
    var nodeId = function(el) {
      if (!el || el.nodeType !== 1) return '';
      return String(el.id || (el.getAttribute ? (el.getAttribute('xml:id') || el.getAttribute('data-shelfd-readalong-id')) : '') || '').trim();
    };
    var collectIds = function(target, x, y) {
      var ids = [], seen = Object.create(null);
      var walk = function(el) {
        var n = el && el.nodeType === 1 ? el : (el ? el.parentElement : null);
        while (n && n !== document.body && n !== document.documentElement) {
          var id = nodeId(n);
          if (id && !seen[id]) { seen[id] = true; ids.push(id); }
          n = n.parentElement;
        }
      };
      walk(target);
      if (typeof document.elementsFromPoint === 'function') {
        try {
          var stack = document.elementsFromPoint(x, y);
          for (var i = 0; i < stack.length; i++) walk(stack[i]);
        } catch (_) {}
      }
      return ids;
    };
    document.addEventListener('touchstart', function(ev) {
      if (!ev.touches || ev.touches.length !== 1) return;
      sx = ev.touches[0].clientX; sy = ev.touches[0].clientY; st = Date.now(); moved = false;
    }, { passive: true });
    document.addEventListener('touchmove', function(ev) {
      if (ev.touches && ev.touches.length > 1) { if (ev.cancelable) ev.preventDefault(); return; }
      if (!st || !ev.touches || ev.touches.length !== 1) return;
      var dx = ev.touches[0].clientX - sx, dy = ev.touches[0].clientY - sy;
      if (Math.abs(dx) > 10 || Math.abs(dy) > 10) { if (ev.cancelable) ev.preventDefault(); }
      if (Math.abs(dx) > 12 || Math.abs(dy) > 12) moved = true;
    }, { passive: false });
    document.addEventListener('touchend', function(ev) {
      if (!ev.changedTouches || ev.changedTouches.length !== 1 || !st) return;
      var dx = ev.changedTouches[0].clientX - sx, dy = ev.changedTouches[0].clientY - sy, dt = Date.now() - st;
      st = 0;
      if (moved || Math.abs(dx) > 16 || Math.abs(dy) > 16) lastDrag = Date.now();
      moved = false;
      if (Math.abs(dx) >= 40 && Math.abs(dx) > Math.abs(dy) * 1.3 && dt < 800) {
        lastSwipe = Date.now();
        post({ type: 'shelfd:swipe', direction: dx < 0 ? 'next' : 'prev' });
      }
    }, { passive: true });
    document.addEventListener('touchcancel', function() { st = 0; moved = false; }, { passive: true });
    document.addEventListener('click', function(ev) {
      if (Date.now() - lastSwipe < 350 || Date.now() - lastDrag < 350) return;
      var el = ev.target && ev.target.nodeType === 1 ? ev.target : (ev.target ? ev.target.parentElement : null);
      var vw = window.innerWidth || document.documentElement.clientWidth || 1;
      var relX = Math.max(0, Math.min(1, ev.clientX / vw));
      var ids = collectIds(el, ev.clientX, ev.clientY);
      if (ids.length > 0) {
        post({ type: 'shelfd:readalong-click', fragmentId: ids[0], fragmentIds: ids, relX: relX });
        return;
      }
      var sel = window.getSelection ? String(window.getSelection()).trim() : '';
      if (sel.length > 0) return;
      if (el && el.closest && el.closest('a, button, input, select, textarea, audio, video, [data-shelfd-readalong-id]')) return;
      post({ type: 'shelfd:page-tap', relX: relX });
    }, true);
  }
  window.__shelfdTargetWidth = tw;
  window.__shelfdTargetHeight = th;
  if (typeof window.__shelfdFitPage === 'function') {
    window.__shelfdFitPage(tw, th);
    enforceScrollLock();
    return;
  }
  var root = document.documentElement;
  var savedW = parseFloat(root.getAttribute('data-shelfd-dw') || '0');
  var savedH = parseFloat(root.getAttribute('data-shelfd-dh') || '0');
  var metas = document.querySelectorAll('meta[name="viewport"]');
  for (var i = 0; i < metas.length; i++) {
    var content = metas[i].getAttribute('content') || '';
    if (savedW <= 0 || savedH <= 0) {
      var wm = content.match(/width\\s*=\\s*(\\d+)/i);
      var hm = content.match(/height\\s*=\\s*(\\d+)/i);
      if (wm && hm) { savedW = parseFloat(wm[1]); savedH = parseFloat(hm[1]); }
    }
    metas[i].setAttribute('content', 'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no');
  }
  if (savedW > 0 && savedH > 0 && document.body) {
    root.setAttribute('data-shelfd-dw', String(savedW));
    root.setAttribute('data-shelfd-dh', String(savedH));
    var scale = Math.min(tw / savedW, th / savedH);
    var ox = Math.max(0, (tw - savedW * scale) / 2);
    var oy = Math.max(0, (th - savedH * scale) / 2);
    var s = document.body.style;
    s.setProperty('width', savedW + 'px', 'important');
    s.setProperty('height', savedH + 'px', 'important');
    s.setProperty('position', 'fixed', 'important');
    s.setProperty('left', ox + 'px', 'important');
    s.setProperty('top', oy + 'px', 'important');
    s.setProperty('transform-origin', '0 0', 'important');
    s.setProperty('transform', 'scale(' + scale + ')', 'important');
    s.setProperty('overflow', 'clip', 'important');
    if (window.ShelfdBridge && typeof window.ShelfdBridge.postMessage === 'function') {
      try {
        window.ShelfdBridge.postMessage(JSON.stringify({
          type: 'shelfd:page-dimensions', width: Math.round(savedW), height: Math.round(savedH)
        }));
      } catch (_) {}
    }
  }
  enforceScrollLock();
})($tw, $th);
''';
}

class _SlotWebViewEntry {
  final String slotId;
  final WebViewController controller;
  Object? activeOwner;
  String viewKey;
  String loadedUrl;
  int loadedCookieRevision;
  int loadedAuthEpoch;
  bool hasError = false;
  double targetWidth;
  double targetHeight;
  OnReadalongClick? onReadalongClick;
  OnToggleControls? onToggleControls;
  OnPageTap? onPageTap;
  OnSwipePage? onSwipePage;
  OnPageDimensions? onPageDimensions;
  OnFrameAuthError? onAuthError;

  _SlotWebViewEntry({
    required this.slotId,
    required this.controller,
    this.activeOwner,
    required this.viewKey,
    required this.loadedUrl,
    required this.loadedCookieRevision,
    required this.loadedAuthEpoch,
    required this.targetWidth,
    required this.targetHeight,
  });

  void applyViewportFit() {
    if (targetWidth <= 0 || targetHeight <= 0) return;
    controller
        .runJavaScript(buildViewportFitScript(targetWidth, targetHeight))
        .catchError((_) {});
  }

  void applyHighlight(ReadalongFrameHighlight hl) {
    final isTarget = hl.fragmentId.isNotEmpty &&
        (hl.targetViewKey == null || hl.targetViewKey == viewKey);
    final effectiveFrag = isTarget ? hl.fragmentId : '';
    final effectivePlaying = isTarget && hl.playing;
    controller
        .runJavaScript(
          'if (window.__shelfdHighlightReadalong) { '
          'window.__shelfdHighlightReadalong('
          '${jsonEncode(effectiveFrag)}, '
          '${jsonEncode(hl.activeClass)}, '
          '${jsonEncode(hl.playbackActiveClass)}, '
          '${effectivePlaying ? 'true' : 'false'}'
          '); }',
        )
        .catchError((_) {});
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
  _SlotWebViewEntry? _entry;

  @override
  void initState() {
    super.initState();
    if (!shouldUseHtmlViewStubForCurrentEnvironment()) {
      _entry = _acquireSlotEntry();
    }
  }

  @override
  void didUpdateWidget(covariant HtmlPageFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    final entry = _entry;
    if (entry == null) return;
    _syncCallbacks(entry);
    final sizeChanged = (oldWidget.width - widget.width).abs() > 0.5 ||
        (oldWidget.height - widget.height).abs() > 0.5;
    entry.targetWidth = widget.width;
    entry.targetHeight = widget.height;
    final needsReload = widget.url.isNotEmpty &&
        (entry.loadedUrl != widget.url ||
            entry.loadedAuthEpoch != widget.authEpoch ||
            entry.loadedCookieRevision != _cookieSeedRevision);
    if (needsReload) {
      entry.loadedUrl = widget.url;
      entry.loadedAuthEpoch = widget.authEpoch;
      entry.loadedCookieRevision = _cookieSeedRevision;
      entry.hasError = false;
      final parsed = Uri.tryParse(widget.url);
      if (parsed != null && parsed.hasScheme) entry.controller.loadRequest(parsed);
    } else if (sizeChanged) {
      entry.applyViewportFit();
    }
  }

  @override
  void dispose() {
    final entry = _entry;
    if (entry != null && identical(entry.activeOwner, this)) {
      entry.activeOwner = null;
      entry.onReadalongClick = null;
      entry.onToggleControls = null;
      entry.onPageTap = null;
      entry.onSwipePage = null;
      entry.onPageDimensions = null;
      entry.onAuthError = null;
    }
    super.dispose();
  }

  void _syncCallbacks(_SlotWebViewEntry entry) {
    entry.viewKey = widget.viewKey;
    entry.onReadalongClick = widget.onReadalongClick;
    entry.onToggleControls = widget.onToggleControls;
    entry.onPageTap = widget.onPageTap;
    entry.onSwipePage = widget.onSwipePage;
    entry.onPageDimensions = widget.onPageDimensions;
    entry.onAuthError = widget.onAuthError;
  }

  _SlotWebViewEntry _acquireSlotEntry() {
    final candidate = _slotControllers[widget.slotId];
    if (candidate != null && candidate.activeOwner == null) {
      final existing = _slotControllers.remove(widget.slotId)!;
      existing.activeOwner = this;
      _syncCallbacks(existing);
      final sizeChanged = (existing.targetWidth - widget.width).abs() > 0.5 ||
          (existing.targetHeight - widget.height).abs() > 0.5;
      existing.targetWidth = widget.width;
      existing.targetHeight = widget.height;
      _slotControllers[widget.slotId] = existing;
      final needsReload = widget.url.isNotEmpty &&
          (existing.loadedUrl != widget.url ||
              existing.loadedCookieRevision != _cookieSeedRevision ||
              existing.loadedAuthEpoch != widget.authEpoch ||
              existing.hasError);
      if (needsReload) {
        existing.loadedUrl = widget.url;
        existing.loadedCookieRevision = _cookieSeedRevision;
        existing.loadedAuthEpoch = widget.authEpoch;
        existing.hasError = false;
        final parsed = Uri.tryParse(widget.url);
        if (parsed != null && parsed.hasScheme) {
          existing.controller.loadRequest(parsed);
        }
      } else if (sizeChanged) {
        existing.applyViewportFit();
      }
      return existing;
    }

    while (_slotControllers.length >= _maxSlotControllers) {
      final idleKey = _slotControllers.entries
          .where((e) => e.value.activeOwner == null)
          .map((e) => e.key)
          .firstOrNull;
      _slotControllers.remove(idleKey ?? _slotControllers.keys.first);
    }

    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFFFFFFFF));
    controller.setOverScrollMode(WebViewOverScrollMode.never).catchError((_) {});
    controller.setOnScrollPositionChange((ScrollPositionChange change) {
      if (change.x != 0 || change.y != 0) {
        controller.scrollTo(0, 0).catchError((_) {});
      }
    }).catchError((_) {});

    final platform = controller.platform;
    if (platform is AndroidWebViewController) {
      platform
        ..setUseWideViewPort(false)
        ..enableZoom(false)
        ..setTextZoom(100)
        ..setVerticalScrollBarEnabled(false)
        ..setHorizontalScrollBarEnabled(false)
        ..setAllowFileAccess(false)
        ..setAllowContentAccess(false);
    }

    final created = _SlotWebViewEntry(
      slotId: widget.slotId,
      controller: controller,
      activeOwner: this,
      viewKey: widget.viewKey,
      loadedUrl: widget.url,
      loadedCookieRevision: _cookieSeedRevision,
      loadedAuthEpoch: widget.authEpoch,
      targetWidth: widget.width,
      targetHeight: widget.height,
    );
    _syncCallbacks(created);

    controller.addJavaScriptChannel(
      'ShelfdBridge',
      onMessageReceived: (JavaScriptMessage msg) {
        try {
          final decoded = jsonDecode(msg.message);
          if (decoded is! Map<String, dynamic>) return;
          final type = decoded['type']?.toString() ?? '';
          final relX = (decoded['relX'] as num?)?.toDouble();
          if (type == 'shelfd:readalong-click') {
            final ids = <String>[];
            final seen = <String>{};
            void addId(String raw) {
              final t = raw.trim();
              if (t.isNotEmpty && seen.add(t)) ids.add(t);
            }

            if (decoded['fragmentId'] != null) {
              addId(decoded['fragmentId'].toString());
            }
            if (decoded['fragmentIds'] is List) {
              for (final item in decoded['fragmentIds'] as List) {
                if (item != null) addId(item.toString());
              }
            }
            if (ids.isNotEmpty && created.onReadalongClick != null) {
              created.onReadalongClick!(ids.first, relX, ids);
            } else if (relX != null && created.onPageTap != null) {
              created.onPageTap!(relX);
            } else {
              created.onToggleControls?.call();
            }
          } else if (type == 'shelfd:page-tap' ||
              type == 'shelfd:toggle-controls') {
            if (relX != null && created.onPageTap != null) {
              created.onPageTap!(relX);
            } else {
              created.onToggleControls?.call();
            }
          } else if (type == 'shelfd:swipe') {
            final dir = decoded['direction']?.toString() ?? '';
            if (dir == 'next') created.onSwipePage?.call(1);
            if (dir == 'prev') created.onSwipePage?.call(-1);
          } else if (type == 'shelfd:page-dimensions') {
            final w = (decoded['width'] as num?)?.toDouble() ?? 0;
            final h = (decoded['height'] as num?)?.toDouble() ?? 0;
            if (w > 0 && h > 0) created.onPageDimensions?.call(w, h);
          }
        } catch (_) {}
      },
    );

    controller.setNavigationDelegate(
      NavigationDelegate(
        onPageFinished: (_) {
          created.applyViewportFit();
          created.controller.scrollTo(0, 0).catchError((_) {});
          final hl = _lastHighlight;
          if (hl != null) created.applyHighlight(hl);
        },
        onHttpError: (HttpResponseError error) {
          final status = error.response?.statusCode ?? 0;
          if (status == 401 || status == 403) {
            final reqUri = error.request?.uri;
            if (reqUri == null ||
                reqUri.toString() == created.loadedUrl ||
                reqUri.path.endsWith('/html')) {
              created.hasError = true;
              created.onAuthError?.call(status);
            }
          }
        },
        onWebResourceError: (WebResourceError error) {
          if (error.isForMainFrame ?? true) {
            created.hasError = true;
          }
        },
        onNavigationRequest: (NavigationRequest req) {
          if (req.url == created.loadedUrl || req.url == 'about:blank') {
            return NavigationDecision.navigate;
          }
          return NavigationDecision.prevent;
        },
      ),
    );

    _slotControllers[widget.slotId] = created;
    final parsed = Uri.tryParse(widget.url);
    if (parsed != null && parsed.hasScheme) controller.loadRequest(parsed);
    return created;
  }

  @override
  Widget build(BuildContext context) {
    final entry = _entry;
    if (entry == null) {
      return stub.HtmlPageFrame(
        slotId: widget.slotId,
        viewKey: widget.viewKey,
        url: widget.url,
        width: widget.width,
        height: widget.height,
        authEpoch: widget.authEpoch,
        onReadalongClick: widget.onReadalongClick,
        onToggleControls: widget.onToggleControls,
        onPageTap: widget.onPageTap,
        onSwipePage: widget.onSwipePage,
        onPageDimensions: widget.onPageDimensions,
        onAuthError: widget.onAuthError,
      );
    }
    return SizedBox(
      key: Key('html-frame-${widget.slotId}'),
      width: widget.width,
      height: widget.height,
      child: WebViewWidget(
        controller: entry.controller,
        gestureRecognizers: webViewGestureRecognizers,
      ),
    );
  }
}
