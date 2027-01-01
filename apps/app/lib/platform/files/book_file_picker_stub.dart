import 'book_file_picker_base.dart';

bool isDirectoryPath(String path) => false;

Future<List<PickedBookFile>> scanPathForBooks(String path) async => const [];

Future<List<PickedBookFile>> pickBookFiles() async => const [];

Future<List<PickedBookFile>> pickFolderForBooks() async => const [];

Future<PickedBookFile?> pickSingleFile({
  List<String>? allowedExtensions,
}) async =>
    null;
