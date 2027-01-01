import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'package:web/web.dart' as web;
import 'pip_models.dart';

ReadalongPipBridge createReadalongPipBridge() => WebReadalongPipBridge();

class WebReadalongPipBridge implements ReadalongPipBridge {
  web.Window? _pipWindow;
  ReadalongPipSnapshot? _currentSnapshot;
  ReadalongPipCallbacks? _callbacks;

  web.HTMLImageElement? _coverEl;
  web.HTMLElement? _titleEl;
  web.HTMLElement? _subtitleEl;
  web.HTMLElement? _stageEl;
  web.HTMLIFrameElement? _iframeEl;
  web.HTMLElement? _reflowEl;
  web.HTMLElement? _progressFillEl;
  web.HTMLElement? _elapsedEl;
  web.HTMLElement? _durationEl;
  web.HTMLButtonElement? _playPauseBtn;
  web.HTMLButtonElement? _speedBtn;

  String? _lastPageUrl;
  String? _lastSegmentsKey;
  int _lastActiveSegmentIndex = -1;
  bool _disposed = false;

  JSObject? get _documentPipApi {
    try {
      if (!web.window.has('documentPictureInPicture')) return null;
      final api = web.window.getProperty<JSAny?>('documentPictureInPicture'.toJS);
      if (api == null || api.isUndefinedOrNull) return null;
      final obj = api as JSObject;
      return obj.has('requestWindow') ? obj : null;
    } catch (_) {
      return null;
    }
  }

  String _targetOriginForUrl(String? url) {
    if (url != null && url.isNotEmpty) {
      final parsed = Uri.tryParse(url);
      if (parsed != null && parsed.hasScheme && parsed.host.isNotEmpty) {
        final port = parsed.hasPort ? ':${parsed.port}' : '';
        return '${parsed.scheme}://${parsed.host}$port';
      }
    }
    return web.window.location.origin;
  }

  @override
  bool get isSupported => _documentPipApi != null;

  @override
  bool get isOpen => _pipWindow != null && !(_pipWindow!.closed);

  @override
  Future<bool> open(
    ReadalongPipSnapshot initial,
    ReadalongPipCallbacks callbacks,
  ) async {
    if (_disposed) return false;
    final pipApi = _documentPipApi;
    if (pipApi == null) return false;

    // requestWindow must run synchronously before any await to preserve user activation.
    final JSPromise<JSObject> requestPromise;
    try {
      requestPromise = pipApi.callMethod<JSPromise<JSObject>>(
        'requestWindow'.toJS,
        <String, Object>{'width': 460, 'height': 640}.jsify(),
      );
    } catch (_) {
      return false;
    }

    final web.Window pipWin;
    try {
      pipWin = (await requestPromise.toDart) as web.Window;
    } catch (_) {
      return false;
    }

    if (_disposed) {
      try {
        pipWin.close();
      } catch (_) {}
      return false;
    }

    _detachWindowRefs();
    _pipWindow = pipWin;
    _callbacks = callbacks;
    _currentSnapshot = initial;
    _buildDom(pipWin, initial);
    update(initial);
    return true;
  }

  void _buildDom(web.Window pipWin, ReadalongPipSnapshot initial) {
    final doc = pipWin.document;
    final head = doc.head;
    if (head != null) {
      head.textContent = '';
      final style = doc.createElement('style') as web.HTMLStyleElement
        ..textContent = _pipStyles;
      head.appendChild(style);
    }
    doc.title =
        initial.bookTitle.isNotEmpty ? initial.bookTitle : 'Shelfd Read-Along';

    final body = doc.body;
    if (body == null) return;
    body.textContent = '';

    final root = doc.createElement('div') as web.HTMLElement
      ..className = 'pip-root';
    final header = doc.createElement('header') as web.HTMLElement
      ..className = 'pip-header';
    final cover = doc.createElement('img') as web.HTMLImageElement
      ..className = 'pip-cover'
      ..alt = '';
    final meta = doc.createElement('div') as web.HTMLElement
      ..className = 'pip-meta';
    final title = doc.createElement('div') as web.HTMLElement
      ..className = 'pip-title';
    final subtitle = doc.createElement('div') as web.HTMLElement
      ..className = 'pip-subtitle';
    _coverEl = cover;
    _titleEl = title;
    _subtitleEl = subtitle;
    meta
      ..appendChild(title)
      ..appendChild(subtitle);
    header
      ..appendChild(cover)
      ..appendChild(meta);

    final stage = doc.createElement('main') as web.HTMLElement
      ..className = 'pip-stage';
    _stageEl = stage;
    if (initial.isFixedLayout) {
      _mountFixedStage(doc, stage);
    } else {
      _mountReflowStage(doc, stage);
    }

    final footer = doc.createElement('footer') as web.HTMLElement
      ..className = 'pip-footer';
    final progressTrack = doc.createElement('div') as web.HTMLElement
      ..className = 'pip-progress-track';
    final progressFill = doc.createElement('div') as web.HTMLElement
      ..className = 'pip-progress-fill';
    progressTrack.appendChild(progressFill);
    _progressFillEl = progressFill;
    progressTrack.addEventListener(
      'click',
      (web.Event event) {
        final snap = _currentSnapshot;
        if (snap == null || snap.duration <= Duration.zero) return;
        final rect = progressTrack.getBoundingClientRect();
        if (rect.width <= 0) return;
        final frac =
            (((event as web.MouseEvent).clientX - rect.left) / rect.width)
                .clamp(0.0, 1.0);
        _callbacks?.onSeek(
          Duration(milliseconds: (snap.duration.inMilliseconds * frac).round()),
        );
      }.toJS,
    );

    final timesRow = doc.createElement('div') as web.HTMLElement
      ..className = 'pip-times';
    final elapsed = doc.createElement('span') as web.HTMLElement
      ..className = 'pip-time';
    final duration = doc.createElement('span') as web.HTMLElement
      ..className = 'pip-time';
    _elapsedEl = elapsed;
    _durationEl = duration;
    timesRow
      ..appendChild(elapsed)
      ..appendChild(duration);

    final controls = doc.createElement('div') as web.HTMLElement
      ..className = 'pip-controls';
    final skipBack = doc.createElement('button') as web.HTMLButtonElement
      ..className = 'pip-btn'
      ..type = 'button'
      ..textContent = '-15s';
    skipBack.addEventListener(
      'click',
      ((web.Event _) => _callbacks?.onSkipBackward()).toJS,
    );
    final playPause = doc.createElement('button') as web.HTMLButtonElement
      ..className = 'pip-btn pip-btn-primary'
      ..type = 'button';
    playPause.addEventListener(
      'click',
      ((web.Event _) => _callbacks?.onTogglePlayPause()).toJS,
    );
    final skipFwd = doc.createElement('button') as web.HTMLButtonElement
      ..className = 'pip-btn'
      ..type = 'button'
      ..textContent = '+30s';
    skipFwd.addEventListener(
      'click',
      ((web.Event _) => _callbacks?.onSkipForward()).toJS,
    );
    final speedBtn = doc.createElement('button') as web.HTMLButtonElement
      ..className = 'pip-btn pip-btn-speed'
      ..type = 'button';
    speedBtn.addEventListener(
      'click',
      ((web.Event _) => _callbacks?.onCycleSpeed()).toJS,
    );
    _playPauseBtn = playPause;
    _speedBtn = speedBtn;
    controls
      ..appendChild(skipBack)
      ..appendChild(playPause)
      ..appendChild(skipFwd)
      ..appendChild(speedBtn);

    footer
      ..appendChild(progressTrack)
      ..appendChild(timesRow)
      ..appendChild(controls);
    root
      ..appendChild(header)
      ..appendChild(stage)
      ..appendChild(footer);
    body.appendChild(root);

    pipWin.addEventListener(
      'message',
      ((web.Event event) => _handleWindowMessage(event as web.MessageEvent)).toJS,
    );
    pipWin.addEventListener(
      'pagehide',
      ((web.Event _) {
        final onClosed = _callbacks?.onClosed;
        _detachWindowRefs();
        onClosed?.call();
      }).toJS,
    );
  }

  void _mountFixedStage(web.Document doc, web.HTMLElement stage) {
    stage.textContent = '';
    _reflowEl = null;
    final iframe = doc.createElement('iframe') as web.HTMLIFrameElement
      ..id = 'shelfd-pip-frame'
      ..className = 'pip-iframe';
    iframe
      ..setAttribute('frameBorder', '0')
      ..setAttribute('scrolling', 'no')
      ..addEventListener(
        'load',
        ((web.Event _) {
          final snap = _currentSnapshot;
          if (snap != null) _postHighlight(snap);
        }).toJS,
      );
    stage.appendChild(iframe);
    _iframeEl = iframe;
  }

  void _mountReflowStage(web.Document doc, web.HTMLElement stage) {
    stage.textContent = '';
    _iframeEl = null;
    final container = doc.createElement('div') as web.HTMLElement
      ..className = 'pip-reflow';
    stage.appendChild(container);
    _reflowEl = container;
  }

  void _handleWindowMessage(web.MessageEvent event) {
    final iframe = _iframeEl;
    if (iframe == null || event.source != iframe.contentWindow) return;
    final expectedOrigin = _targetOriginForUrl(_lastPageUrl);
    if (expectedOrigin.isNotEmpty && event.origin != expectedOrigin) return;

    final data = event.data;
    if (data == null || data.isUndefinedOrNull) return;
    try {
      final obj = data as JSObject;
      if (!obj.has('type')) return;
      final type = obj.getProperty<JSAny?>('type'.toJS);
      if (type == null || !type.isA<JSString>()) return;
      if ((type as JSString).toDart != 'shelfd:readalong-click') return;

      final ids = <String>[];
      final seen = <String>{};
      void addId(String raw) {
        final t = raw.trim();
        if (t.isNotEmpty && seen.add(t)) ids.add(t);
      }

      final fragVal = obj.getProperty<JSAny?>('fragmentId'.toJS);
      if (fragVal != null && fragVal.isA<JSString>()) {
        addId((fragVal as JSString).toDart);
      }
      final idsVal = obj.getProperty<JSAny?>('fragmentIds'.toJS);
      if (idsVal != null && !idsVal.isUndefinedOrNull) {
        final list = idsVal.dartify();
        if (list is List) {
          for (final item in list) {
            if (item != null) addId(item.toString());
          }
        }
      }
      final snap = _currentSnapshot;
      if (snap == null || ids.isEmpty) return;
      for (final cid in ids) {
        for (final seg in snap.segments) {
          if (seg.fragmentId == cid) {
            final beginMs = (seg.globalBegin * 1000.0).ceil();
            _callbacks?.onSeek(Duration(milliseconds: beginMs < 0 ? 0 : beginMs));
            return;
          }
        }
      }
    } catch (_) {}
  }

  void _postHighlight(ReadalongPipSnapshot snapshot) {
    final iframe = _iframeEl;
    if (iframe == null) return;
    final payload = <String, Object?>{
      'type': 'shelfd:readalong-highlight',
      'bookId': snapshot.bookId,
      'chapterHref': snapshot.chapterHref,
      'fragmentId': snapshot.fragmentId,
      'activeClass': snapshot.activeClass,
      'playbackActiveClass': snapshot.playbackActiveClass,
      'playing': snapshot.isPlaying,
    }.jsify();
    final targetOrigin = _targetOriginForUrl(snapshot.pageUrl ?? _lastPageUrl);
    try {
      iframe.contentWindow?.postMessage(payload, targetOrigin.toJS);
    } catch (_) {}
  }

  @override
  void update(ReadalongPipSnapshot snapshot) {
    if (!isOpen) return;
    _currentSnapshot = snapshot;
    final doc = _pipWindow!.document;
    final nextTitle =
        snapshot.bookTitle.isNotEmpty ? snapshot.bookTitle : 'Shelfd Read-Along';
    if (doc.title != nextTitle) doc.title = nextTitle;
    _titleEl?.textContent = snapshot.bookTitle;
    _subtitleEl?.textContent = snapshot.chapterTitle.isNotEmpty
        ? snapshot.chapterTitle
        : snapshot.authorDisplay;

    final coverEl = _coverEl;
    if (coverEl != null) {
      final url = snapshot.coverUrl;
      if (url != null && url.isNotEmpty) {
        if (coverEl.src != url) coverEl.src = url;
        coverEl.style.display = 'block';
      } else {
        coverEl.style.display = 'none';
      }
    }

    final stage = _stageEl;
    if (stage != null) {
      if (snapshot.isFixedLayout) {
        if (_iframeEl == null) {
          _lastPageUrl = null;
          _mountFixedStage(doc, stage);
        }
        final pageUrl = snapshot.pageUrl;
        if (pageUrl != null && pageUrl.isNotEmpty && pageUrl != _lastPageUrl) {
          _lastPageUrl = pageUrl;
          _iframeEl!.src = pageUrl;
        }
        _postHighlight(snapshot);
      } else {
        if (_reflowEl == null) {
          _lastSegmentsKey = null;
          _lastActiveSegmentIndex = -1;
          _mountReflowStage(doc, stage);
        }
        _updateReflowSegments(doc, snapshot);
      }
    }

    final frac = snapshot.duration.inMilliseconds > 0
        ? (snapshot.position.inMilliseconds / snapshot.duration.inMilliseconds)
            .clamp(0.0, 1.0)
        : 0.0;
    _progressFillEl?.style.width = '${(frac * 100).toStringAsFixed(2)}%';
    _elapsedEl?.textContent = _formatDuration(snapshot.position);
    _durationEl?.textContent = _formatDuration(snapshot.duration);
    _playPauseBtn
      ?..textContent = snapshot.isPlaying ? 'Pause' : 'Play'
      ..setAttribute(
        'aria-label',
        snapshot.isPlaying ? 'Pause playback' : 'Play playback',
      );
    final fixed = snapshot.speed.toStringAsFixed(2);
    _speedBtn?.textContent = fixed.endsWith('0')
        ? '${snapshot.speed.toStringAsFixed(1)}x'
        : '${fixed}x';
  }

  void _updateReflowSegments(web.Document doc, ReadalongPipSnapshot snapshot) {
    final container = _reflowEl;
    if (container == null) return;
    final key = snapshot.segments.isEmpty
        ? 'empty'
        : '${snapshot.segments.length}:${snapshot.segments.first.chapterIndex}:${snapshot.segments.first.fragmentId}:${snapshot.segments.first.globalBegin}';
    if (key != _lastSegmentsKey) {
      _lastSegmentsKey = key;
      _lastActiveSegmentIndex = -1;
      container.textContent = '';
      if (snapshot.segments.isEmpty) {
        container.appendChild(
          doc.createElement('p') as web.HTMLElement
            ..className = 'pip-empty'
            ..textContent = 'No synced text available for this section.',
        );
      } else {
        for (var i = 0; i < snapshot.segments.length; i++) {
          final seg = snapshot.segments[i];
          final p = doc.createElement('p') as web.HTMLElement
            ..className = 'seg'
            ..textContent = seg.text;
          p.setAttribute('data-idx', '$i');
          final beginMs = (seg.globalBegin * 1000).ceil();
          p.addEventListener(
            'click',
            ((web.Event _) =>
                    _callbacks?.onSeek(Duration(milliseconds: beginMs)))
                .toJS,
          );
          container.appendChild(p);
        }
      }
    }
    final activeIdx = snapshot.activeSegmentIndex;
    if (activeIdx != _lastActiveSegmentIndex) {
      if (_lastActiveSegmentIndex >= 0) {
        container
            .querySelector('p.seg[data-idx="$_lastActiveSegmentIndex"]')
            ?.classList
            .remove('active');
      }
      _lastActiveSegmentIndex = activeIdx;
      if (activeIdx >= 0) {
        final nextEl = container.querySelector('p.seg[data-idx="$activeIdx"]');
        if (nextEl != null) {
          nextEl.classList.add('active');
          try {
            (nextEl as JSObject).callMethod<JSAny?>(
              'scrollIntoView'.toJS,
              <String, Object>{'behavior': 'smooth', 'block': 'center'}.jsify(),
            );
          } catch (_) {}
        }
      }
    }
  }

  String _formatDuration(Duration d) {
    final secs = d.inSeconds < 0 ? 0 : d.inSeconds;
    final h = secs ~/ 3600;
    final mm = ((secs % 3600) ~/ 60).toString().padLeft(2, '0');
    final ss = (secs % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  void _detachWindowRefs() {
    _pipWindow = null;
    _coverEl = null;
    _titleEl = null;
    _subtitleEl = null;
    _stageEl = null;
    _iframeEl = null;
    _reflowEl = null;
    _progressFillEl = null;
    _elapsedEl = null;
    _durationEl = null;
    _playPauseBtn = null;
    _speedBtn = null;
    _lastPageUrl = null;
    _lastSegmentsKey = null;
    _lastActiveSegmentIndex = -1;
  }

  @override
  void close() {
    final win = _pipWindow;
    _detachWindowRefs();
    if (win != null && !win.closed) {
      try {
        win.close();
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _callbacks = null;
    _currentSnapshot = null;
    close();
  }
}

const String _pipStyles = '''
* { box-sizing: border-box; margin: 0; padding: 0; }
html, body { width: 100%; height: 100%; background: #161412; color: #EDE7DF; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; overflow: hidden; }
.pip-root { display: flex; flex-direction: column; width: 100%; height: 100%; }
.pip-header { display: flex; align-items: center; gap: 10px; padding: 10px 14px; background: #1E1B18; border-bottom: 1px solid #332E29; flex-shrink: 0; }
.pip-cover { width: 32px; height: 44px; border-radius: 4px; object-fit: cover; flex-shrink: 0; background: #292521; }
.pip-meta { min-width: 0; flex: 1; }
.pip-title { font-size: 13px; font-weight: 600; color: #EDE7DF; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.pip-subtitle { font-size: 11px; color: #BDB3A7; margin-top: 2px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.pip-stage { flex: 1; min-height: 0; position: relative; background: #161412; }
.pip-iframe { width: 100%; height: 100%; border: 0; display: block; background: #FFFFFF; }
.pip-reflow { width: 100%; height: 100%; overflow-y: auto; padding: 16px 18px; line-height: 1.65; font-family: Georgia, serif; font-size: 16px; }
.pip-reflow .seg { padding: 6px 8px; margin-bottom: 6px; border-radius: 6px; cursor: pointer; color: #BDB3A7; }
.pip-reflow .seg:hover { background: #292521; }
.pip-reflow .seg.active { background: #3A261B; color: #EDE7DF; }
.pip-empty { color: #8C8277; font-size: 13px; text-align: center; margin-top: 32px; }
.pip-footer { padding: 10px 14px 12px; background: #1E1B18; border-top: 1px solid #332E29; flex-shrink: 0; }
.pip-progress-track { width: 100%; height: 6px; background: #322D28; border-radius: 999px; cursor: pointer; overflow: hidden; }
.pip-progress-fill { height: 100%; width: 0%; background: #D98A5F; border-radius: 999px; }
.pip-times { display: flex; justify-content: space-between; margin-top: 5px; font-family: ui-monospace, monospace; font-size: 11px; color: #BDB3A7; }
.pip-controls { display: flex; align-items: center; justify-content: center; gap: 8px; margin-top: 8px; }
.pip-btn { appearance: none; border: 1px solid #332E29; background: #292521; color: #EDE7DF; border-radius: 999px; padding: 6px 12px; font-size: 12px; font-weight: 500; cursor: pointer; }
.pip-btn:hover { background: #322D28; }
.pip-btn-primary { background: #D98A5F; border-color: #D98A5F; color: #161412; font-weight: 600; min-width: 72px; }
.pip-btn-speed { font-family: ui-monospace, monospace; min-width: 54px; }
''';
