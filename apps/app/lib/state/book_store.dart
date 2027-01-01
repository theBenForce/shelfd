import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../domain/book.dart';
import 'session_controller.dart';

class BookStoreNotifier extends Notifier<Map<String, Book>> {
  @override
  Map<String, Book> build() {
    ref.watch(activeScopeKeyProvider);
    return const {};
  }

  void upsert(Book book) {
    if (book.id.isEmpty) return;
    state = {...state, book.id: book};
  }

  void upsertAll(Iterable<Book> books) {
    if (books.isEmpty) return;
    final next = Map<String, Book>.of(state);
    for (final book in books) {
      if (book.id.isNotEmpty) next[book.id] = book;
    }
    state = next;
  }

  void patchProgress({
    required String bookId,
    required String format,
    required double progress,
    int? chapterIndex,
    int? pageNumber,
    int? totalPages,
  }) {
    final existing = state[bookId];
    if (existing == null) return;
    final nextMap = Map<String, BookReadingProgress>.of(
      existing.readingProgressByFormat,
    );
    nextMap[format.toLowerCase()] = BookReadingProgress(
      format: format.toLowerCase(),
      chapterIndex: chapterIndex,
      pageNumber: pageNumber,
      totalPages: totalPages,
      progress: progress.clamp(0.0, 1.0),
      updatedAt: DateTime.now().toUtc(),
    );
    state = {
      ...state,
      bookId: existing.copyWith(
        readingProgress: progress.clamp(0.0, 1.0),
        readingProgressByFormat: nextMap,
      ),
    };
  }

  void removeBook(String bookId) {
    if (!state.containsKey(bookId)) return;
    final next = Map<String, Book>.of(state)..remove(bookId);
    state = next;
  }
}

final bookStoreProvider =
    NotifierProvider<BookStoreNotifier, Map<String, Book>>(
  BookStoreNotifier.new,
);
