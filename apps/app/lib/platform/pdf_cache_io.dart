import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';

bool _pdfPlatformInitialized = false;

Future<void> initPdfPlatform() async {
  if (_pdfPlatformInitialized) return;
  _pdfPlatformInitialized = true;
  try {
    pdfrxFlutterInitialize();
    Pdfrx.diskCachePolicy = const PdfDiskCachePolicy(
      maxBytes: 512 * 1024 * 1024,
      maxEntries: 512,
      maxAge: Duration(days: 14),
    );
  } catch (e) {
    debugPrint('pdfrx initialization failed: $e');
  }
}

Future<void> purgePdfDiskCache() async {
  try {
    final cacheDir = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}pdfrx.http-cache.v1',
    );
    if (await cacheDir.exists()) {
      await cacheDir.delete(recursive: true);
    }
  } catch (e) {
    debugPrint('Failed to purge pdfrx disk cache: $e');
  }
}
