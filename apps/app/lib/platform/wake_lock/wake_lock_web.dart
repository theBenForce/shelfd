import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'package:web/web.dart' as web;
import 'wake_lock.dart';

class _WebScreenWakeLock implements ScreenWakeLock {
  bool _desiredEnabled = false;
  bool _disposed = false;
  JSObject? _sentinel;
  JSFunction? _visibilityListener;
  JSFunction? _releaseListener;

  void _ensureVisibilityListener() {
    if (_visibilityListener != null) return;
    _visibilityListener = (web.Event _) {
      if (!_disposed &&
          _desiredEnabled &&
          web.document.visibilityState == 'visible') {
        _acquire();
      }
    }.toJS;
    web.document.addEventListener('visibilitychange', _visibilityListener);
  }

  void _detachReleaseListener(JSObject sentinel) {
    final listener = _releaseListener;
    _releaseListener = null;
    if (listener == null) return;
    try {
      sentinel.callMethod<JSAny?>(
        'removeEventListener'.toJS,
        'release'.toJS,
        listener,
      );
    } catch (_) {}
  }

  Future<void> _acquire() async {
    if (_disposed || !_desiredEnabled || _sentinel != null) return;
    try {
      final nav = web.window.navigator as JSObject;
      if (!nav.has('wakeLock')) return;
      final wakeLock = nav.getProperty<JSAny?>('wakeLock'.toJS);
      if (wakeLock == null || !wakeLock.isA<JSObject>()) return;
      final promise = (wakeLock as JSObject).callMethod<JSPromise<JSAny?>>(
        'request'.toJS,
        'screen'.toJS,
      );
      final sentinel = await promise.toDart;
      if (sentinel == null || !sentinel.isA<JSObject>()) return;
      final obj = sentinel as JSObject;
      if (_disposed || !_desiredEnabled) {
        try {
          obj.callMethod<JSAny?>('release'.toJS);
        } catch (_) {}
        return;
      }
      _sentinel = obj;
      final listener = (web.Event _) {
        if (identical(_sentinel, obj)) {
          _sentinel = null;
          _releaseListener = null;
        }
      }.toJS;
      _releaseListener = listener;
      obj.callMethod<JSAny?>('addEventListener'.toJS, 'release'.toJS, listener);
    } catch (_) {}
  }

  Future<void> _release() async {
    final sentinel = _sentinel;
    _sentinel = null;
    if (sentinel == null) return;
    _detachReleaseListener(sentinel);
    try {
      final promise = sentinel.callMethod<JSAny?>('release'.toJS);
      if (promise != null && promise.isA<JSPromise<JSAny?>>()) {
        await (promise as JSPromise<JSAny?>).toDart;
      }
    } catch (_) {}
  }

  @override
  Future<void> setEnabled(bool enabled) async {
    if (_disposed || _desiredEnabled == enabled) return;
    _desiredEnabled = enabled;
    if (enabled) {
      _ensureVisibilityListener();
      await _acquire();
    } else {
      await _release();
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _desiredEnabled = false;
    final vis = _visibilityListener;
    _visibilityListener = null;
    if (vis != null) {
      web.document.removeEventListener('visibilitychange', vis);
    }
    _release();
  }
}

ScreenWakeLock createPlatformScreenWakeLock() => _WebScreenWakeLock();
