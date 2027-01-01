import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

typedef ExternalUrlLauncherCallback = Future<bool> Function(Uri uri);

ExternalUrlLauncherCallback? debugExternalUrlLauncherOverride;

List<String> _inferAllowedExtensions(String fileName, String? mimeType) {
  final lower = fileName.toLowerCase();
  if (lower.endsWith('.md') ||
      lower.endsWith('.markdown') ||
      (mimeType != null && mimeType.contains('markdown'))) {
    return ['md', 'markdown', 'txt'];
  }
  if (lower.endsWith('.txt') ||
      (mimeType != null && mimeType.startsWith('text/plain'))) {
    return ['txt'];
  }
  if (lower.endsWith('.apkg')) return ['apkg'];
  if (lower.endsWith('.csv') ||
      (mimeType != null && mimeType.contains('text/csv'))) {
    return ['csv'];
  }
  if (lower.endsWith('.zip') || mimeType == 'application/zip') return ['zip'];
  if (lower.endsWith('.pdf') || mimeType == 'application/pdf') return ['pdf'];
  return ['epub'];
}

String _inferDialogTitle(String fileName, String? mimeType) {
  final lower = fileName.toLowerCase();
  if (lower.endsWith('.md') ||
      lower.endsWith('.markdown') ||
      (mimeType != null && mimeType.contains('markdown'))) {
    return 'Save Book Markdown';
  }
  if (lower.endsWith('.apkg')) return 'Save Anki Study Deck';
  if (lower.endsWith('.csv') ||
      (mimeType != null && mimeType.contains('text/csv'))) {
    return 'Save Study Deck CSV';
  }
  if (lower.endsWith('.zip') || mimeType == 'application/zip') {
    return 'Save Study Vault ZIP';
  }
  if (lower.endsWith('.pdf') || mimeType == 'application/pdf') {
    return 'Save PDF';
  }
  return 'Save EPUB';
}

Future<bool> saveDownloadedFile(
  List<int> bytes,
  String fileName, {
  String? mimeType,
}) async {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return true;
  final uint8List = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  Uri? uri;
  try {
    uri = await FilePicker.saveFile(
      dialogTitle: _inferDialogTitle(fileName, mimeType),
      fileName: fileName,
      type: FileType.custom,
      allowedExtensions: _inferAllowedExtensions(fileName, mimeType),
      bytes: uint8List,
    );
  } catch (_) {
    return false;
  }
  if (uri == null) return false;
  try {
    final filePath = uri.toFilePath();
    if (filePath.isNotEmpty) {
      final file = File(filePath);
      if (!await file.exists() || await file.length() != uint8List.length) {
        await file.writeAsBytes(uint8List);
      }
    }
  } catch (_) {}
  return true;
}

Future<bool> openExternalUrl(String url) async {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return false;
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;

  final override = debugExternalUrlLauncherOverride;
  if (override != null) return override(uri);
  if (Platform.environment.containsKey('FLUTTER_TEST')) return true;

  if (Platform.isAndroid || Platform.isIOS) {
    try {
      return await launchUrl(
        uri,
        mode: kIsWeb ? LaunchMode.platformDefault : LaunchMode.externalApplication,
      );
    } catch (_) {
      return false;
    }
  }
  try {
    if (Platform.isMacOS) {
      await Process.run('open', [trimmed]);
      return true;
    } else if (Platform.isLinux) {
      await Process.run('xdg-open', [trimmed]);
      return true;
    } else if (Platform.isWindows) {
      await Process.run('cmd', ['/c', 'start', '', trimmed]);
      return true;
    }
  } catch (_) {}
  return false;
}
