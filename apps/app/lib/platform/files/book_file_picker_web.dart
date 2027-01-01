import 'dart:async';
import 'dart:js_interop';
import 'package:web/web.dart' as web;
import 'book_file_picker_base.dart';

bool isDirectoryPath(String path) => false;

Future<List<PickedBookFile>> scanPathForBooks(String path) async => const [];

String _stem(String name) {
  final dot = name.lastIndexOf('.');
  return (dot > 0 ? name.substring(0, dot) : name).toLowerCase();
}

Future<List<PickedBookFile>> pickBookFiles() {
  final completer = Completer<List<PickedBookFile>>();
  final input = web.document.createElement('input') as web.HTMLInputElement
    ..type = 'file'
    ..accept = '.epub,.pdf,.m4b,.mp3,.m4a,.flac'
    ..multiple = true;
  input.style.display = 'none';
  web.document.body?.appendChild(input);

  void finish(List<PickedBookFile> files) {
    input.remove();
    if (!completer.isCompleted) completer.complete(files);
  }

  input.addEventListener(
    'change',
    (web.Event _) {
      final list = input.files;
      final out = <PickedBookFile>[];
      if (list != null) {
        for (var i = 0; i < list.length; i++) {
          final file = list.item(i);
          if (file != null && isSupportedBookFile(file.name)) {
            out.add(PickedBookFile(name: file.name, webBlob: file));
          }
        }
      }
      finish(out);
    }.toJS,
  );
  input.addEventListener('cancel', ((web.Event _) => finish(const [])).toJS);
  input.click();
  return completer.future;
}

Future<List<PickedBookFile>> pickFolderForBooks() {
  final completer = Completer<List<PickedBookFile>>();
  final input = web.document.createElement('input') as web.HTMLInputElement
    ..type = 'file'
    ..multiple = true;
  input.setAttribute('webkitdirectory', '');
  input.setAttribute('directory', '');
  input.style.display = 'none';
  web.document.body?.appendChild(input);

  void finish(List<PickedBookFile> files) {
    input.remove();
    if (!completer.isCompleted) completer.complete(files);
  }

  input.addEventListener(
    'change',
    (web.Event _) {
      final list = input.files;
      if (list == null || list.length == 0) {
        finish(const []);
        return;
      }
      final byFolder = <String, List<web.File>>{};
      for (var i = 0; i < list.length; i++) {
        final file = list.item(i);
        if (file == null) continue;
        final rel = file.webkitRelativePath;
        final folder =
            rel.contains('/') ? rel.substring(0, rel.lastIndexOf('/')) : '';
        byFolder.putIfAbsent(folder, () => []).add(file);
      }
      final out = <PickedBookFile>[];
      for (final files in byFolder.values) {
        final books = files.where((f) => isSupportedBookFile(f.name)).toList();
        final covers =
            files.where((f) => isSupportedCoverFile(f.name)).toList();
        for (final book in books) {
          final stem = _stem(book.name);
          web.File? cover;
          for (final c in covers) {
            if (_stem(c.name) == stem) {
              cover = c;
              break;
            }
          }
          cover ??= covers.cast<web.File?>().firstWhere(
                (c) => _stem(c!.name) == 'cover' || _stem(c.name) == 'folder',
                orElse: () => null,
              );
          cover ??= covers.length == 1 ? covers.first : null;
          out.add(PickedBookFile(
            name: book.name,
            webBlob: book,
            coverName: cover?.name,
            coverWebBlob: cover,
          ));
        }
      }
      finish(out);
    }.toJS,
  );
  input.addEventListener('cancel', ((web.Event _) => finish(const [])).toJS);
  input.click();
  return completer.future;
}

Future<List<int>> _readWebFileBytes(web.File file) async {
  final buffer = await file.arrayBuffer().toDart;
  return buffer.toDart.asUint8List();
}

Future<PickedBookFile?> pickSingleFile({List<String>? allowedExtensions}) {
  final completer = Completer<PickedBookFile?>();
  final input = web.document.createElement('input') as web.HTMLInputElement
    ..type = 'file';
  if (allowedExtensions != null && allowedExtensions.isNotEmpty) {
    input.accept = allowedExtensions
        .map((e) => e.startsWith('.') ? e : '.$e')
        .join(',');
  }
  input.style.display = 'none';
  web.document.body?.appendChild(input);

  void finish(PickedBookFile? file) {
    input.remove();
    if (!completer.isCompleted) completer.complete(file);
  }

  input.addEventListener(
    'change',
    (web.Event _) {
      final file = input.files?.item(0);
      finish(
        file == null
            ? null
            : PickedBookFile(
                name: file.name,
                webBlob: file,
                length: () async => file.size,
                readBytes: () => _readWebFileBytes(file),
              ),
      );
    }.toJS,
  );
  input.addEventListener('cancel', ((web.Event _) => finish(null)).toJS);
  input.click();
  return completer.future;
}
