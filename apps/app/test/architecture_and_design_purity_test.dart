import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final appDir = _resolveAppDir();
  final libDir = Directory('${appDir.path}${Platform.pathSeparator}lib');

  test('lib directory layout stays locked to the five-layer architecture', () {
    expect(
      _entryNames(libDir),
      equals({'main.dart', 'domain', 'platform', 'data', 'state', 'ui'}),
      reason:
          'Keep apps/app/lib limited to main.dart, domain, platform, data, state, and ui.',
    );

    final dataDir = Directory('${libDir.path}${Platform.pathSeparator}data');
    expect(
      _entryNames(dataDir),
      equals({'api', 'http', 'storage'}),
      reason: 'Keep apps/app/lib/data limited to api, http, and storage.',
    );

    final uiDir = Directory('${libDir.path}${Platform.pathSeparator}ui');
    expect(
      _entryNames(uiDir),
      equals({'router.dart', 'design', 'features'}),
      reason: 'Keep apps/app/lib/ui limited to router.dart, design, and features.',
    );
  });

  test('imports follow the strict five-layer one-way dependency graph', () {
    final importRe = RegExp(
      "^\\s*(?:import|export)\\s+['\"]([^'\"]+)['\"]",
      multiLine: true,
    );
    const forbiddenImports = <String, List<String>>{
      'domain': ['platform', 'data', 'state', 'ui'],
      'platform': ['data', 'state', 'ui'],
      'data': ['state', 'ui'],
      'state': ['ui'],
    };

    final violations = <String>[];
    for (final file in _dartFiles(libDir)) {
      final rel = _relativePath(appDir, file);
      final layer = _resolveLayer(libDir, file);
      final src = file.readAsStringSync();

      for (final match in importRe.allMatches(src)) {
        final imp = match.group(1)!;
        if (layer == 'domain' && imp.startsWith('package:flutter/')) {
          violations.add('$rel imports Flutter package $imp in pure domain/.');
          continue;
        }
        if (layer == 'ui') {
          if (imp.startsWith('package:http/')) {
            violations.add(
              '$rel imports $imp directly from ui/. Move network calls into data/api and state/.',
            );
            continue;
          }
          final targetRel = _resolveTargetRelativeToLib(libDir, file, imp);
          if (targetRel != null && targetRel.startsWith('data/api/')) {
            violations.add(
              '$rel imports $imp directly from ui/. Read API data through a controller in lib/state/.',
            );
            continue;
          }
        }

        final disallowed = forbiddenImports[layer];
        if (disallowed == null) continue;
        final targetRel = _resolveTargetRelativeToLib(libDir, file, imp);
        if (targetRel == null) continue;
        final targetLayer = targetRel.split('/').first;
        if (disallowed.contains(targetLayer)) {
          violations.add(
            '$rel (layer $layer) imports $imp (layer $targetLayer).',
          );
        }
      }
    }

    expect(
      violations,
      isEmpty,
      reason: violations.join('\n'),
    );
  });

  test('UI uses Tactile Scriptorium ShelfdColors tokens without raw colors or legacy labels', () {
    const bannedGlobalTokens = <String>[
      'obsidianBackground',
      'obsidianSurface',
      'obsidianContainer',
      'amberAccent',
      'amberGlow',
      'Homelab NAS - Connected',
    ];
    final hexColorRe = RegExp(r'\bColor\s*\(\s*0x');
    final rgbColorRe = RegExp(r'\bColor\.(fromARGB|fromRGBO)\b');
    final swatchRe = RegExp(r'\bColors\.([A-Za-z0-9_]+)');
    final rawChipRe = RegExp(
      "\\b(ChoiceChip|FilterChip|ActionChip|InputChip|Chip)\\s*\\(",
    );

    final violations = <String>[];
    for (final file in _dartFiles(libDir)) {
      final rel = _relativePath(appDir, file);
      final src = file.readAsStringSync();

      for (final token in bannedGlobalTokens) {
        if (src.contains(token)) {
          violations.add(
            '$rel contains banned legacy token "$token". Use context.shelfdColors and live server state.',
          );
        }
      }

      final isFeatureOrRouter =
          rel.startsWith('lib/ui/features/') || rel == 'lib/ui/router.dart';
      if (!isFeatureOrRouter) continue;

      if (hexColorRe.hasMatch(src)) {
        violations.add(
          '$rel contains a raw Color(0x...) literal. Use context.shelfdColors from lib/ui/design/tokens.dart.',
        );
      }
      if (rgbColorRe.hasMatch(src)) {
        violations.add(
          '$rel contains Color.fromARGB or Color.fromRGBO. Use context.shelfdColors from lib/ui/design/tokens.dart.',
        );
      }
      for (final match in swatchRe.allMatches(src)) {
        final name = match.group(1)!;
        if (name != 'transparent' && name != 'white') {
          violations.add(
            '$rel uses Colors.$name. Use context.shelfdColors from lib/ui/design/tokens.dart.',
          );
        }
      }
      if (rawChipRe.hasMatch(src)) {
        violations.add(
          '$rel uses a raw Material chip widget. Use FilterPillsRow, ShelfdFilterChip, or ShelfdActionChip from lib/ui/design/primitives.dart.',
        );
      }
    }

    expect(
      violations,
      isEmpty,
      reason: violations.join('\n'),
    );
  });

  test('state controllers scheduling microtasks guard disposal with ref.mounted or ref.onDispose', () {
    final stateDir = Directory('${libDir.path}${Platform.pathSeparator}state');
    final violations = <String>[];
    for (final file in _dartFiles(stateDir)) {
      final rel = _relativePath(appDir, file);
      final src = file.readAsStringSync();
      if (!src.contains('Future.microtask(')) continue;
      if (!src.contains('ref.mounted') && !src.contains('ref.onDispose')) {
        violations.add(
          '$rel schedules Future.microtask without ref.mounted or ref.onDispose disposal guards.',
        );
      }
    }

    expect(
      violations,
      isEmpty,
      reason: violations.join('\n'),
    );
  });
}

Directory _resolveAppDir() {
  final cwd = Directory.current;
  if (File('${cwd.path}${Platform.pathSeparator}pubspec.yaml').existsSync() &&
      Directory('${cwd.path}${Platform.pathSeparator}lib').existsSync()) {
    return cwd;
  }
  final nested = Directory(
    '${cwd.path}${Platform.pathSeparator}apps${Platform.pathSeparator}app',
  );
  if (nested.existsSync()) {
    return nested;
  }
  throw StateError('Unable to locate apps/app directory from ${cwd.path}.');
}

Set<String> _entryNames(Directory dir) {
  return dir
      .listSync(followLinks: false)
      .map((entity) => entity.uri.pathSegments.where((s) => s.isNotEmpty).last)
      .toSet();
}

Iterable<File> _dartFiles(Directory dir) sync* {
  for (final entity in dir.listSync(recursive: true, followLinks: false)) {
    if (entity is File && entity.path.endsWith('.dart')) {
      yield entity;
    }
  }
}

String _relativePath(Directory root, File file) {
  final rootPath = root.absolute.path.replaceAll('\\', '/');
  final filePath = file.absolute.path.replaceAll('\\', '/');
  final prefix = rootPath.endsWith('/') ? rootPath : '$rootPath/';
  return filePath.startsWith(prefix) ? filePath.substring(prefix.length) : filePath;
}

String _resolveLayer(Directory libDir, File file) {
  final rel = _relativePath(libDir, file);
  final parts = rel.split('/');
  return parts.length < 2 ? '' : parts.first;
}

String? _resolveTargetRelativeToLib(
  Directory libDir,
  File sourceFile,
  String imp,
) {
  if (imp.startsWith('package:shelf/')) {
    return imp.substring('package:shelf/'.length);
  }
  if (imp.startsWith('package:') || imp.startsWith('dart:')) {
    return null;
  }
  final resolved = File(
    '${sourceFile.parent.path}${Platform.pathSeparator}$imp',
  ).uri.normalizePath().toFilePath();
  final libPath = libDir.absolute.path.replaceAll('\\', '/');
  final normResolved = resolved.replaceAll('\\', '/');
  final prefix = libPath.endsWith('/') ? libPath : '$libPath/';
  if (!normResolved.startsWith(prefix)) {
    return null;
  }
  return normResolved.substring(prefix.length);
}
