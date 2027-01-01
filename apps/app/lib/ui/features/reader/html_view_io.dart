import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import '../../../platform/qr_scanner_service.dart';
import 'html_view_models.dart';
import 'html_view_stub.dart' as stub;

export 'html_view_models.dart';

const int _maxLiveWebViewControllers = 2;
final LinkedHashMap<String, _ManagedWebViewEntry> _liveControllers =
    LinkedHashMap<String, _ManagedWebViewEntry>();

@visibleForTesting
final Set<Factory<OneSequenceGestureRecognizer>> webViewGestureRecognizers =
    <Factory<OneSequenceGestureRecognizer>>{
  Factory<EagerGestureRecognizer>(EagerGestureRecognizer.new),
};

ReadalongFrameHighlight? _lastHighlight;

bool shouldUseHtmlViewStubForCurrentEnvironment() {
  if (Platform.environment.containsKey('FLUTTER_TEST')) {
    return true;
  }
  if (!Platform.isAndroid && !Platform.isIOS) {
    return true;
  }
  if (WebViewPlatform.instance == null) {
    return true;
  }
  return false;
}

bool get requiresNativeMediaCookie =>
    !shouldUseHtmlViewStubForCurrentEnvironment();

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
  _liveControllers[viewKey]?.onReadalongClick?.call(
    fragmentId,
    relX,
    candidateFragmentIds,
  );
}

Future<void> seedHtmlAuthCookie({
  required String serverBaseUrl,
  required String mediaJwt,
}) async {
  if (shouldUseHtmlViewStubForCurrentEnvironment()) {
    return;
  }
  final trimmedBase = serverBaseUrl.trim();
  final trimmedJwt = mediaJwt.trim();
  if (trimmedBase.isEmpty || trimmedJwt.isEmpty) {
    return;
  }
  final uri = Uri.tryParse(trimmedBase);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    return;
  }

  final isSecure = uri.scheme.toLowerCase() == 'https';
  final origin = '${uri.scheme}://${uri.authority}';
  final cookieHeader =
      'shelfd_token=${Uri.encodeComponent(trimmedJwt)}; Path=/; HttpOnly; SameSite=Lax${isSecure ? '; Secure' : ''}';

  if (Platform.isAndroid) {
    final applied = await QrScannerService().setWebViewCookie(
      url: origin,
      cookie: cookieHeader,
    );
    if (!applied) {
      throw StateError('Failed to apply HttpOnly media cookie on Android WebView.');
    }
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
}

Future<void> clearHtmlAuthCookies() async {
  if (Platform.environment.containsKey('FLUTTER_TEST')) {
    return;
  }
  if (Platform.isAndroid) {
    await QrScannerService().clearWebViewCookies();
  }
  if ((Platform.isAndroid || Platform.isIOS) && WebViewPlatform.instance != null) {
    try {
      await WebViewCookieManager().clearCookies();
    } catch (_) {}
  }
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
  if (shouldUseHtmlViewStubForCurrentEnvironment()) {
    return stub.buildHtmlFrame(
      viewKey: viewKey,
      url: url,
      width: width,
      height: height,
      onReadalongClick: onReadalongClick,
      onToggleControls: onToggleControls,
      onPageTap: onPageTap,
      onSwipePage: onSwipePage,
      onPageDimensions: onPageDimensions,
    );
  }

  return SizedBox(
    key: Key('html-frame-$viewKey'),
    width: width,
    height: height,
    child: _NativeEpubWebViewFrame(
      key: ValueKey<String>(viewKey),
      viewKey: viewKey,
      url: url,
      width: width,
      height: height,
      onReadalongClick: onReadalongClick,
      onToggleControls: onToggleControls,
      onPageTap: onPageTap,
      onSwipePage: onSwipePage,
      onPageDimensions: onPageDimensions,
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

  for (final entry in _liveControllers.values) {
    entry.applyHighlight(hl);
  }
}

@visibleForTesting
String buildViewportFitScript(double targetWidth, double targetHeight) {
  final tw = targetWidth.toStringAsFixed(2);
  final th = targetHeight.toStringAsFixed(2);
  // Normalizes legacy fixed-pixel viewport metas from older servers and supplies
  // the exact Flutter logical box when WebView layout dimensions settle asynchronously.
  return '''
(function(tw, th) {
  if (!document || !document.documentElement) return;
  function resetScroll(ev) {
    try {
      if (window.scrollX !== 0 || window.scrollY !== 0) {
        window.scrollTo(0, 0);
      }
    } catch (_) {}
    if (document.documentElement) {
      if (document.documentElement.scrollTop !== 0) document.documentElement.scrollTop = 0;
      if (document.documentElement.scrollLeft !== 0) document.documentElement.scrollLeft = 0;
    }
    if (document.body) {
      if (document.body.scrollTop !== 0) document.body.scrollTop = 0;
      if (document.body.scrollLeft !== 0) document.body.scrollLeft = 0;
    }
    if (ev && ev.target && ev.target.nodeType === 1) {
      if (ev.target.scrollTop !== 0) ev.target.scrollTop = 0;
      if (ev.target.scrollLeft !== 0) ev.target.scrollLeft = 0;
    }
  }
  window.__shelfdResetScroll = resetScroll;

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
    var docStyle = document.documentElement.style;
    docStyle.setProperty('position', 'fixed', 'important');
    docStyle.setProperty('inset', '0', 'important');
    docStyle.setProperty('width', '100%', 'important');
    docStyle.setProperty('height', '100%', 'important');
    docStyle.setProperty('overflow', 'hidden', 'important');
    docStyle.setProperty('overflow', 'clip', 'important');
    docStyle.setProperty('overscroll-behavior', 'none', 'important');
    docStyle.setProperty('touch-action', 'none', 'important');
    if (document.body) {
      var bStyle = document.body.style;
      bStyle.setProperty('position', 'fixed', 'important');
      bStyle.setProperty('overflow', 'hidden', 'important');
      bStyle.setProperty('overflow', 'clip', 'important');
      bStyle.setProperty('overscroll-behavior', 'none', 'important');
      bStyle.setProperty('touch-action', 'none', 'important');
    }
    if (!window.__shelfdScrollLockInstalled) {
      window.__shelfdScrollLockInstalled = true;
      var slSx = 0, slSy = 0, slSt = 0;
      document.addEventListener('touchstart', function(ev) {
        if (!ev.touches || ev.touches.length !== 1) return;
        slSx = ev.touches[0].clientX;
        slSy = ev.touches[0].clientY;
        slSt = Date.now();
      }, { passive: true });
      document.addEventListener('touchmove', function(ev) {
        if (ev.touches && ev.touches.length > 1) {
          if (ev.cancelable) ev.preventDefault();
          return;
        }
        if (!slSt || !ev.touches || ev.touches.length !== 1) return;
        var dx = ev.touches[0].clientX - slSx;
        var dy = ev.touches[0].clientY - slSy;
        if (Math.abs(dx) > 10 || Math.abs(dy) > 10) {
          if (ev.cancelable) ev.preventDefault();
        }
      }, { passive: false });
      document.addEventListener('touchend', function() {
        slSt = 0;
      }, { passive: true });
      document.addEventListener('touchcancel', function() {
        slSt = 0;
      }, { passive: true });
      document.addEventListener('wheel', function(ev) {
        if (ev.cancelable) ev.preventDefault();
      }, { passive: false });
      window.addEventListener('scroll', resetScroll, true);
      document.addEventListener('scroll', resetScroll, true);
    }
    resetScroll();
  }

  if (!window.__shelfdGestureBridgeInstalled) {
    window.__shelfdGestureBridgeInstalled = true;
    var sx = 0, sy = 0, st = 0, touchMoved = false, lastSwipe = 0, lastDrag = 0;
    var postBridge = function(payload) {
      if (window.ShelfdBridge && typeof window.ShelfdBridge.postMessage === 'function') {
        try { window.ShelfdBridge.postMessage(JSON.stringify(payload)); } catch (_) {}
      }
    };
    var getNodeId = function(el) {
      if (!el || el.nodeType !== 1) return '';
      var raw = el.id || (el.getAttribute ? (el.getAttribute('xml:id') || el.getAttribute('data-shelfd-readalong-id')) : '') || '';
      return String(raw).trim();
    };
    var collectCandidateIds = function(targetEl, clientX, clientY) {
      var ids = [];
      var seen = Object.create(null);
      var pushAncestors = function(startEl) {
        var node = startEl && startEl.nodeType === 1 ? startEl : (startEl ? startEl.parentElement : null);
        while (node && node !== document.body && node !== document.documentElement) {
          var id = getNodeId(node);
          if (id && !seen[id]) {
            seen[id] = true;
            ids.push(id);
          }
          node = node.parentElement;
        }
      };
      pushAncestors(targetEl);
      if (typeof document.elementsFromPoint === 'function' && typeof clientX === 'number' && typeof clientY === 'number') {
        try {
          var stack = document.elementsFromPoint(clientX, clientY);
          for (var i = 0; i < stack.length; i++) {
            pushAncestors(stack[i]);
          }
        } catch (_) {}
      }
      return ids;
    };
    document.addEventListener('touchstart', function(ev) {
      if (!ev.touches || ev.touches.length !== 1) return;
      sx = ev.touches[0].clientX;
      sy = ev.touches[0].clientY;
      st = Date.now();
      touchMoved = false;
    }, { passive: true });
    document.addEventListener('touchmove', function(ev) {
      if (ev.touches && ev.touches.length > 1) {
        if (ev.cancelable) ev.preventDefault();
        return;
      }
      if (!st || !ev.touches || ev.touches.length !== 1) return;
      var dx = ev.touches[0].clientX - sx;
      var dy = ev.touches[0].clientY - sy;
      if (Math.abs(dx) > 10 || Math.abs(dy) > 10) {
        if (ev.cancelable) ev.preventDefault();
      }
      if (Math.abs(dx) > 12 || Math.abs(dy) > 12) {
        touchMoved = true;
      }
    }, { passive: false });
    document.addEventListener('touchend', function(ev) {
      if (!ev.changedTouches || ev.changedTouches.length !== 1 || !st) return;
      var dx = ev.changedTouches[0].clientX - sx;
      var dy = ev.changedTouches[0].clientY - sy;
      var dt = Date.now() - st;
      st = 0;
      if (touchMoved || Math.abs(dx) > 16 || Math.abs(dy) > 16) {
        lastDrag = Date.now();
      }
      touchMoved = false;
      if (Math.abs(dx) >= 40 && Math.abs(dx) > Math.abs(dy) * 1.3 && dt < 800) {
        lastSwipe = Date.now();
        postBridge({ type: 'shelfd:swipe', direction: dx < 0 ? 'next' : 'prev' });
      }
    }, { passive: true });
    document.addEventListener('touchcancel', function() {
      st = 0;
      touchMoved = false;
    }, { passive: true });
    document.addEventListener('click', function(ev) {
      if (Date.now() - lastSwipe < 350 || Date.now() - lastDrag < 350) return;
      var sel = window.getSelection ? String(window.getSelection()).trim() : '';
      var el = ev.target && ev.target.nodeType === 1 ? ev.target : (ev.target ? ev.target.parentElement : null);
      var vw = window.innerWidth || (document.documentElement ? document.documentElement.clientWidth : 0) || 1;
      var relX = Math.max(0, Math.min(1, ev.clientX / vw));
      var candidateIds = collectCandidateIds(el, ev.clientX, ev.clientY);
      if (candidateIds.length > 0) {
        postBridge({
          type: 'shelfd:readalong-click',
          fragmentId: candidateIds[0],
          fragmentIds: candidateIds,
          relX: relX
        });
        return;
      }
      if (sel.length > 0) return;
      if (el && el.closest && el.closest('a, button, input, select, textarea, audio, video, [data-shelfd-readalong-id]')) return;
      postBridge({ type: 'shelfd:page-tap', relX: relX });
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
      if (wm && hm) {
        savedW = parseFloat(wm[1]);
        savedH = parseFloat(hm[1]);
      }
    }
    metas[i].setAttribute('content', 'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no');
  }
  if (!document.body) {
    enforceScrollLock();
    return;
  }
  if (savedW <= 0 || savedH <= 0) {
    var bs = document.body.getAttribute('style') || '';
    var bwm = bs.match(/(?:^|[;\\s])width\\s*:\\s*([0-9.]+)\\s*px/i);
    var bhm = bs.match(/(?:^|[;\\s])height\\s*:\\s*([0-9.]+)\\s*px/i);
    if (bwm && bhm) {
      savedW = parseFloat(bwm[1]);
      savedH = parseFloat(bhm[1]);
    }
  }
  if (savedW <= 0 || savedH <= 0) {
    var svg = document.querySelector('svg[viewBox]');
    if (svg) {
      var vb = (svg.getAttribute('viewBox') || '').trim().split(/[\\s,]+/);
      if (vb.length === 4) {
        savedW = parseFloat(vb[2]);
        savedH = parseFloat(vb[3]);
      }
    }
  }
  if (savedW <= 0 || savedH <= 0) {
    var sw = document.body.scrollWidth || 0;
    var sh = document.body.scrollHeight || 0;
    if (sw > tw + 8 || sh > th + 8) {
      savedW = Math.max(sw, tw);
      savedH = Math.max(sh, th);
    }
  }
  if (savedW > 0 && savedH > 0) {
    root.setAttribute('data-shelfd-dw', String(savedW));
    root.setAttribute('data-shelfd-dh', String(savedH));
    var scale = Math.min(tw / savedW, th / savedH);
    var ox = Math.max(0, (tw - savedW * scale) / 2);
    var oy = Math.max(0, (th - savedH * scale) / 2);
    root.style.setProperty('position', 'fixed', 'important');
    root.style.setProperty('inset', '0', 'important');
    root.style.setProperty('width', '100%', 'important');
    root.style.setProperty('height', '100%', 'important');
    root.style.setProperty('overflow', 'hidden', 'important');
    root.style.setProperty('overflow', 'clip', 'important');
    var style = document.body.style;
    style.setProperty('width', savedW + 'px', 'important');
    style.setProperty('height', savedH + 'px', 'important');
    style.setProperty('position', 'fixed', 'important');
    style.setProperty('left', ox + 'px', 'important');
    style.setProperty('top', oy + 'px', 'important');
    style.setProperty('transform-origin', '0 0', 'important');
    style.setProperty('transform', 'scale(' + scale + ')', 'important');
    style.setProperty('overflow', 'hidden', 'important');
    style.setProperty('overflow', 'clip', 'important');
    if (window.ShelfdBridge && typeof window.ShelfdBridge.postMessage === 'function') {
      try {
        window.ShelfdBridge.postMessage(JSON.stringify({
          type: 'shelfd:page-dimensions',
          width: Math.round(savedW),
          height: Math.round(savedH)
        }));
      } catch (_) {}
    }
  }
  enforceScrollLock();
})($tw, $th);
''';
}

class _ManagedWebViewEntry {
  final String viewKey;
  final WebViewController controller;
  String loadedUrl;
  double targetWidth;
  double targetHeight;
  OnReadalongClick? onReadalongClick;
  OnToggleControls? onToggleControls;
  OnPageTap? onPageTap;
  OnSwipePage? onSwipePage;
  OnPageDimensions? onPageDimensions;

  _ManagedWebViewEntry({
    required this.viewKey,
    required this.controller,
    required this.loadedUrl,
    required this.targetWidth,
    required this.targetHeight,
    this.onReadalongClick,
    this.onToggleControls,
    this.onPageTap,
    this.onSwipePage,
    this.onPageDimensions,
  });

  void applyViewportFit() {
    if (targetWidth <= 0 || targetHeight <= 0) return;
    final script = buildViewportFitScript(targetWidth, targetHeight);
    controller.runJavaScript(script).catchError((_) {});
  }

  void applyHighlight(ReadalongFrameHighlight hl) {
    final isTarget = hl.fragmentId.isNotEmpty &&
        (hl.targetViewKey == null || hl.targetViewKey == viewKey);
    final effectiveFragment = isTarget ? hl.fragmentId : '';
    final effectivePlaying = isTarget ? hl.playing : false;

    final script =
        'if (window.__shelfdHighlightReadalong) { '
        'window.__shelfdHighlightReadalong('
        '${jsonEncode(effectiveFragment)}, '
        '${jsonEncode(hl.activeClass)}, '
        '${jsonEncode(hl.playbackActiveClass)}, '
        '${effectivePlaying ? 'true' : 'false'}'
        '); }';
    controller.runJavaScript(script).catchError((_) {});
  }
}

class _NativeEpubWebViewFrame extends StatefulWidget {
  final String viewKey;
  final String url;
  final double width;
  final double height;
  final OnReadalongClick? onReadalongClick;
  final OnToggleControls? onToggleControls;
  final OnPageTap? onPageTap;
  final OnSwipePage? onSwipePage;
  final OnPageDimensions? onPageDimensions;

  const _NativeEpubWebViewFrame({
    super.key,
    required this.viewKey,
    required this.url,
    required this.width,
    required this.height,
    this.onReadalongClick,
    this.onToggleControls,
    this.onPageTap,
    this.onSwipePage,
    this.onPageDimensions,
  });

  @override
  State<_NativeEpubWebViewFrame> createState() => _NativeEpubWebViewFrameState();
}

class _NativeEpubWebViewFrameState extends State<_NativeEpubWebViewFrame> {
  late _ManagedWebViewEntry _entry;

  @override
  void initState() {
    super.initState();
    _entry = _acquireControllerEntry();
  }

  @override
  void didUpdateWidget(covariant _NativeEpubWebViewFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    _entry.onReadalongClick = widget.onReadalongClick;
    _entry.onToggleControls = widget.onToggleControls;
    _entry.onPageTap = widget.onPageTap;
    _entry.onSwipePage = widget.onSwipePage;
    _entry.onPageDimensions = widget.onPageDimensions;
    final sizeChanged = (oldWidget.width - widget.width).abs() > 0.5 ||
        (oldWidget.height - widget.height).abs() > 0.5;
    _entry.targetWidth = widget.width;
    _entry.targetHeight = widget.height;
    if (_entry.loadedUrl != widget.url && widget.url.isNotEmpty) {
      _entry.loadedUrl = widget.url;
      final parsed = Uri.tryParse(widget.url);
      if (parsed != null && parsed.hasScheme) {
        _entry.controller.loadRequest(parsed);
      }
    } else if (sizeChanged) {
      _entry.applyViewportFit();
    }
  }

  @override
  void dispose() {
    _liveControllers.remove(widget.viewKey);
    super.dispose();
  }

  _ManagedWebViewEntry _acquireControllerEntry() {
    final existing = _liveControllers.remove(widget.viewKey);
    if (existing != null) {
      existing.onReadalongClick = widget.onReadalongClick;
      existing.onToggleControls = widget.onToggleControls;
      existing.onPageTap = widget.onPageTap;
      existing.onSwipePage = widget.onSwipePage;
      existing.onPageDimensions = widget.onPageDimensions;
      final sizeChanged = (existing.targetWidth - widget.width).abs() > 0.5 ||
          (existing.targetHeight - widget.height).abs() > 0.5;
      existing.targetWidth = widget.width;
      existing.targetHeight = widget.height;
      _liveControllers[widget.viewKey] = existing;
      if (existing.loadedUrl != widget.url) {
        existing.loadedUrl = widget.url;
        final parsed = Uri.tryParse(widget.url);
        if (parsed != null && parsed.hasScheme) {
          existing.controller.loadRequest(parsed);
        }
      } else if (sizeChanged) {
        existing.applyViewportFit();
      }
      return existing;
    }

    while (_liveControllers.length >= _maxLiveWebViewControllers) {
      _liveControllers.remove(_liveControllers.keys.first);
    }

    final controller = WebViewController();
    controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    controller.setBackgroundColor(Colors.white);
    controller.setOverScrollMode(WebViewOverScrollMode.never).catchError((_) {});
    controller.setOnScrollPositionChange((ScrollPositionChange change) {
      if (change.x != 0 || change.y != 0) {
        controller.scrollTo(0, 0).catchError((_) {});
      }
    }).catchError((_) {});

    final platformController = controller.platform;
    if (platformController is AndroidWebViewController) {
      platformController.setUseWideViewPort(false);
      platformController.enableZoom(false);
      platformController.setTextZoom(100);
      platformController.setVerticalScrollBarEnabled(false);
      platformController.setHorizontalScrollBarEnabled(false);
      platformController.setAllowFileAccess(false);
      platformController.setAllowContentAccess(false);
    }

    late final _ManagedWebViewEntry created;
    int lastFallbackPageTapMs = 0;
    controller.addJavaScriptChannel(
      'ShelfdBridge',
      onMessageReceived: (JavaScriptMessage msg) {
        try {
          final decoded = jsonDecode(msg.message);
          if (decoded is! Map<String, dynamic>) return;
          final type = decoded['type']?.toString() ?? '';
          final relX = (decoded['relX'] as num?)?.toDouble();
          if (type == 'shelfd:readalong-click') {
            final candidateIds = <String>[];
            final seenIds = <String>{};
            void addId(String raw) {
              final trimmed = raw.trim();
              if (trimmed.isNotEmpty && seenIds.add(trimmed)) {
                candidateIds.add(trimmed);
              }
            }
            final rawFrag = decoded['fragmentId'];
            if (rawFrag != null) addId(rawFrag.toString());
            final rawIds = decoded['fragmentIds'];
            if (rawIds is List) {
              for (final item in rawIds) {
                if (item != null) addId(item.toString());
              }
            }
            final primaryId = candidateIds.isNotEmpty ? candidateIds.first : '';
            final cb = created.onReadalongClick;
            if (cb != null && primaryId.isNotEmpty) {
              cb(primaryId, relX, candidateIds);
            } else if (relX != null && created.onPageTap != null) {
              created.onPageTap!(relX);
            } else {
              created.onToggleControls?.call();
            }
          } else if (type == 'shelfd:page-tap') {
            lastFallbackPageTapMs = DateTime.now().millisecondsSinceEpoch;
            if (relX != null && created.onPageTap != null) {
              created.onPageTap!(relX);
            } else {
              created.onToggleControls?.call();
            }
          } else if (type == 'shelfd:toggle-controls') {
            if (relX == null &&
                DateTime.now().millisecondsSinceEpoch - lastFallbackPageTapMs < 150) {
              return;
            }
            if (relX != null && created.onPageTap != null) {
              created.onPageTap!(relX);
            } else {
              created.onToggleControls?.call();
            }
          } else if (type == 'shelfd:swipe') {
            final direction = decoded['direction']?.toString() ?? '';
            if (direction == 'next') {
              created.onSwipePage?.call(1);
            } else if (direction == 'prev') {
              created.onSwipePage?.call(-1);
            }
          } else if (type == 'shelfd:page-dimensions') {
            final w = (decoded['width'] as num?)?.toDouble() ?? 0;
            final h = (decoded['height'] as num?)?.toDouble() ?? 0;
            if (w > 0 && h > 0) {
              created.onPageDimensions?.call(w, h);
            }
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
          if (hl != null) {
            created.applyHighlight(hl);
          }
        },
        onNavigationRequest: (NavigationRequest request) {
          if (request.url == created.loadedUrl || request.url == 'about:blank') {
            return NavigationDecision.navigate;
          }
          return NavigationDecision.prevent;
        },
      ),
    );

    created = _ManagedWebViewEntry(
      viewKey: widget.viewKey,
      controller: controller,
      loadedUrl: widget.url,
      targetWidth: widget.width,
      targetHeight: widget.height,
      onReadalongClick: widget.onReadalongClick,
      onToggleControls: widget.onToggleControls,
      onPageTap: widget.onPageTap,
      onSwipePage: widget.onSwipePage,
      onPageDimensions: widget.onPageDimensions,
    );
    _liveControllers[widget.viewKey] = created;

    final parsed = Uri.tryParse(widget.url);
    if (parsed != null && parsed.hasScheme) {
      controller.loadRequest(parsed);
    }

    return created;
  }

  @override
  Widget build(BuildContext context) {
    return WebViewWidget(
      controller: _entry.controller,
      gestureRecognizers: webViewGestureRecognizers,
    );
  }
}
