import 'dart:async';

class PickedBookFile {
  final String name;
  final String? path;
  final List<int>? bytes;
  final Future<List<int>> Function()? readBytes;
  final Stream<List<int>> Function()? openRead;
  final Future<int> Function()? length;
  final Object? webBlob;
  final String? coverName;
  final List<int>? coverBytes;
  final Future<List<int>> Function()? readCoverBytes;
  final Object? coverWebBlob;

  const PickedBookFile({
    required this.name,
    this.path,
    this.bytes,
    this.readBytes,
    this.openRead,
    this.length,
    this.webBlob,
    this.coverName,
    this.coverBytes,
    this.readCoverBytes,
    this.coverWebBlob,
  });
}

const Set<String> kSupportedBookExtensions = {
  '.epub',
  '.pdf',
  '.m4b',
  '.mp3',
  '.m4a',
  '.flac',
};

const Set<String> kSupportedCoverExtensions = {
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
};

bool isSupportedBookFile(String path) {
  final lower = path.toLowerCase();
  return kSupportedBookExtensions.any(lower.endsWith);
}

bool isSupportedCoverFile(String path) {
  final lower = path.toLowerCase();
  return kSupportedCoverExtensions.any(lower.endsWith);
}

String _baseStem(String filename) {
  final dot = filename.lastIndexOf('.');
  return (dot > 0 ? filename.substring(0, dot) : filename).toLowerCase();
}

List<PickedBookFile> matchLooseFilesWithCovers(
  List<PickedBookFile> books,
  List<PickedBookFile> covers,
) {
  if (covers.isEmpty) return books;
  final out = <PickedBookFile>[];
  for (final book in books) {
    if (book.coverName != null ||
        book.coverBytes != null ||
        book.readCoverBytes != null ||
        book.coverWebBlob != null) {
      out.add(book);
      continue;
    }
    final stem = _baseStem(book.name);
    PickedBookFile? cover;
    for (final c in covers) {
      if (_baseStem(c.name) == stem) {
        cover = c;
        break;
      }
    }
    cover ??= covers.cast<PickedBookFile?>().firstWhere(
          (c) =>
              _baseStem(c!.name) == 'cover' || _baseStem(c.name) == 'folder',
          orElse: () => null,
        );
    cover ??= covers.length == 1 ? covers.first : null;
    if (cover == null) {
      out.add(book);
    } else {
      out.add(PickedBookFile(
        name: book.name,
        path: book.path,
        bytes: book.bytes,
        readBytes: book.readBytes,
        openRead: book.openRead,
        length: book.length,
        webBlob: book.webBlob,
        coverName: cover.name,
        coverBytes: cover.bytes,
        readCoverBytes: cover.readBytes,
        coverWebBlob: cover.webBlob,
      ));
    }
  }
  return out;
}
