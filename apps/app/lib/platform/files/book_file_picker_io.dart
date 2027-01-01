import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'book_file_picker_base.dart';

bool isDirectoryPath(String path) {
  try {
    return FileSystemEntity.typeSync(path) == FileSystemEntityType.directory;
  } catch (_) {
    return false;
  }
}

String _basename(File file) => file.uri.pathSegments.isNotEmpty
    ? file.uri.pathSegments.last
    : file.path.split(Platform.pathSeparator).last;

String _stem(String name) {
  final dot = name.lastIndexOf('.');
  return (dot > 0 ? name.substring(0, dot) : name).toLowerCase();
}

File? _findMatchingCover(String bookFilename, List<File> coverFiles) {
  if (coverFiles.isEmpty) return null;
  final stem = _stem(bookFilename);
  for (final c in coverFiles) {
    if (_stem(_basename(c)) == stem) return c;
  }
  for (final c in coverFiles) {
    final cStem = _stem(_basename(c));
    if (cStem == 'cover' || cStem == 'folder') return c;
  }
  return coverFiles.length == 1 ? coverFiles.first : null;
}

PickedBookFile _toPickedFile(File bookFile, File? cover) {
  return PickedBookFile(
    name: _basename(bookFile),
    path: bookFile.path,
    openRead: () => bookFile.openRead(),
    length: () => bookFile.length(),
    readBytes: () => bookFile.readAsBytes(),
    coverName: cover != null ? _basename(cover) : null,
    readCoverBytes: cover != null ? () => cover.readAsBytes() : null,
  );
}

Future<List<PickedBookFile>> scanPathForBooks(String path) async {
  final results = <PickedBookFile>[];
  try {
    final type = FileSystemEntity.typeSync(path);
    if (type == FileSystemEntityType.directory) {
      final entities =
          Directory(path).listSync(recursive: true, followLinks: false);
      final byDir = <String, List<File>>{};
      for (final entity in entities) {
        if (entity is File) {
          byDir.putIfAbsent(entity.parent.path, () => []).add(entity);
        }
      }
      for (final files in byDir.values) {
        final books = files.where((f) => isSupportedBookFile(f.path)).toList();
        final covers = files.where((f) => isSupportedCoverFile(f.path)).toList();
        for (final book in books) {
          results.add(
            _toPickedFile(book, _findMatchingCover(_basename(book), covers)),
          );
        }
      }
    } else if (type == FileSystemEntityType.file && isSupportedBookFile(path)) {
      final file = File(path);
      File? cover;
      try {
        if (file.parent.existsSync()) {
          final siblings = file.parent
              .listSync(followLinks: false)
              .whereType<File>()
              .where((f) => isSupportedCoverFile(f.path))
              .toList();
          cover = _findMatchingCover(_basename(file), siblings);
        }
      } catch (_) {}
      results.add(_toPickedFile(file, cover));
    }
  } catch (_) {}
  return results;
}

Future<List<PickedBookFile>> pickBookFiles() async {
  final result = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: ['epub', 'pdf', 'm4b', 'mp3', 'm4a', 'flac'],
  );
  if (result.isEmpty) return const [];
  final picked = <PickedBookFile>[];
  for (final f in result) {
    if (!isSupportedBookFile(f.name)) continue;
    final path = f.path;
    if (path != null && path.isNotEmpty) {
      final file = File(path);
      picked.add(PickedBookFile(
        name: f.name,
        path: path,
        openRead: () => file.openRead(),
        length: () => file.length(),
        readBytes: () => f.readAsBytes(),
      ));
    } else {
      picked.add(PickedBookFile(name: f.name, readBytes: () => f.readAsBytes()));
    }
  }
  return picked;
}

Future<List<PickedBookFile>> pickFolderForBooks() async {
  final dirPath = await FilePicker.getDirectoryPath();
  if (dirPath == null || dirPath.trim().isEmpty) return const [];
  return scanPathForBooks(dirPath);
}

Future<PickedBookFile?> pickSingleFile({
  List<String>? allowedExtensions,
}) async {
  final f = await FilePicker.pickFile(
    type: allowedExtensions != null && allowedExtensions.isNotEmpty
        ? FileType.custom
        : FileType.any,
    allowedExtensions: allowedExtensions,
  );
  if (f == null) return null;
  final path = f.path;
  if (path != null && path.isNotEmpty) {
    final file = File(path);
    return PickedBookFile(
      name: f.name,
      path: path,
      openRead: () => file.openRead(),
      length: () => file.length(),
      readBytes: () => f.readAsBytes(),
    );
  }
  return PickedBookFile(name: f.name, readBytes: () => f.readAsBytes());
}
