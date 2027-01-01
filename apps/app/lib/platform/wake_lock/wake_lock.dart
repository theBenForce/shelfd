import 'wake_lock_stub.dart'
    if (dart.library.js_interop) 'wake_lock_web.dart'
    if (dart.library.io) 'wake_lock_io.dart';

abstract class ScreenWakeLock {
  Future<void> setEnabled(bool enabled);

  void dispose() {}
}

class NoopScreenWakeLock implements ScreenWakeLock {
  @override
  Future<void> setEnabled(bool enabled) async {}

  @override
  void dispose() {}
}

ScreenWakeLock createScreenWakeLock() => createPlatformScreenWakeLock();
