@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shelf/ui/features/reader/html_view_io.dart';

void main() {
  test('buildViewportFitScript enforces fixed scroll-lock CSS and touch/wheel guards', () {
    final script = buildViewportFitScript(800, 1200);

    expect(script, contains('enforceScrollLock'));
    expect(script, contains('position: fixed !important'));
    expect(script, contains("setProperty('position', 'fixed', 'important')"));
    expect(script, contains('overflow: clip !important'));
    expect(script, contains("setProperty('overflow', 'clip', 'important')"));
    expect(script, contains('touch-action: none !important'));
    expect(script, contains('overscroll-behavior: none !important'));
    expect(script, contains("'touchmove'"));
    expect(script, contains('ev.preventDefault()'));
    expect(script, contains("'wheel'"));
    expect(script, contains('__shelfdResetScroll'));

    // Scroll lock must also run after window.__shelfdFitPage(tw, th) on newer servers
    const fitPageHook = 'window.__shelfdFitPage(tw, th);\n    enforceScrollLock();';
    expect(script, contains(fitPageHook));
  });
}
