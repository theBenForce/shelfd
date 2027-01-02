import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../domain/annotations.dart';
import '../domain/book.dart';
import '../domain/discovery.dart';
import '../domain/reader.dart';
import 'book_store.dart';
import 'session_controller.dart';

class BookDetailState {
  final Book? book;
  final bool isLoading;
  final bool isSaving;
  final String? errorMessage;

  const BookDetailState({
    this.book,
    this.isLoading = false,
    this.isSaving = false,
    this.errorMessage,
  });

  BookDetailState copyWith({
    Book? book,
    bool? isLoading,
    bool? isSaving,
    String? errorMessage,
    bool clearError = false,
  }) {
    return BookDetailState(
      book: book ?? this.book,
      isLoading: isLoading ?? this.isLoading,
      isSaving: isSaving ?? this.isSaving,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class BookDetailController extends Notifier<BookDetailState> {
  final String bookId;

  BookDetailController(this.bookId);

  @override
  BookDetailState build() {
    ref.watch(activeScopeKeyProvider);
    final cached = ref.read(bookStoreProvider)[bookId];
    Future.microtask(() {
      if (ref.mounted) unawaited(refresh());
    });
    return BookDetailState(book: cached, isLoading: true);
  }

  Future<void> refresh() async {
    if (!ref.mounted) return;
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final book = await ref.read(catalogApiProvider).getBook(bookId);
      if (!ref.mounted) return;
      ref.read(bookStoreProvider.notifier).upsert(book);
      state = BookDetailState(book: book, isLoading: false);
    } catch (e) {
      if (!ref.mounted) return;
      state = state.copyWith(isLoading: false, errorMessage: e.toString());
    }
  }

  Future<Bookmark> createBookmark({
    required String title,
    String? chapterId,
    String format = 'epub',
    String? bookFileId,
    int? pageNumber,
    String? location,
    double progress = 0.0,
  }) async {
    final created = await ref.read(readerApiProvider).createBookmark(
          bookId,
          chapterId: chapterId,
          format: format,
          bookFileId: bookFileId,
          pageNumber: pageNumber,
          location: location,
          title: title,
          progress: progress,
        );
    if (!ref.mounted) return created;
    final book = state.book;
    if (book != null) {
      final updated = book.copyWith(bookmarks: [created, ...book.bookmarks]);
      ref.read(bookStoreProvider.notifier).upsert(updated);
      state = state.copyWith(book: updated);
    }
    return created;
  }

  Future<void> deleteBookmark(String bookmarkId) async {
    await ref.read(readerApiProvider).deleteBookmark(bookmarkId, bookId: bookId);
    if (!ref.mounted) return;
    final book = state.book;
    if (book != null) {
      final updated = book.copyWith(
        bookmarks: book.bookmarks.where((b) => b.id != bookmarkId).toList(),
      );
      ref.read(bookStoreProvider.notifier).upsert(updated);
      state = state.copyWith(book: updated);
    }
  }

  Future<Highlight> createHighlight({
    String? chapterId,
    String format = 'epub',
    String? bookFileId,
    int? pageNumber,
    required String selectedText,
    String? note,
    String color = 'yellow',
    int? startOffset,
    int? endOffset,
    int? startParagraph,
    int? endParagraph,
    String? location,
  }) async {
    final created = await ref.read(readerApiProvider).createHighlight(
          bookId,
          chapterId: chapterId,
          format: format,
          bookFileId: bookFileId,
          pageNumber: pageNumber,
          selectedText: selectedText,
          note: note,
          color: color,
          startOffset: startOffset,
          endOffset: endOffset,
          startParagraph: startParagraph,
          endParagraph: endParagraph,
          location: location,
        );
    if (!ref.mounted) return created;
    final book = state.book;
    if (book != null) {
      final updated = book.copyWith(highlights: [created, ...book.highlights]);
      ref.read(bookStoreProvider.notifier).upsert(updated);
      state = state.copyWith(book: updated);
    }
    return created;
  }

  Future<void> deleteHighlight(String highlightId) async {
    await ref
        .read(readerApiProvider)
        .deleteHighlight(highlightId, bookId: bookId);
    if (!ref.mounted) return;
    final book = state.book;
    if (book != null) {
      final updated = book.copyWith(
        highlights: book.highlights.where((h) => h.id != highlightId).toList(),
      );
      ref.read(bookStoreProvider.notifier).upsert(updated);
      state = state.copyWith(book: updated);
    }
  }

  Future<Book> updateMetadata(Map<String, dynamic> metadata) async {
    state = state.copyWith(isSaving: true, clearError: true);
    try {
      final updated =
          await ref.read(catalogApiProvider).updateBookMetadata(bookId, metadata);
      if (!ref.mounted) return updated;
      ref.read(bookStoreProvider.notifier).upsert(updated);
      state = state.copyWith(book: updated, isSaving: false);
      return updated;
    } catch (e) {
      if (ref.mounted) {
        state = state.copyWith(isSaving: false, errorMessage: e.toString());
      }
      rethrow;
    }
  }

  Future<Book> uploadCover(List<int> bytes, String filename) async {
    state = state.copyWith(isSaving: true, clearError: true);
    try {
      final updated = await ref
          .read(catalogApiProvider)
          .uploadBookCover(bookId, bytes: bytes, filename: filename);
      if (!ref.mounted) return updated;
      ref.read(bookStoreProvider.notifier).upsert(updated);
      state = state.copyWith(book: updated, isSaving: false);
      return updated;
    } catch (e) {
      if (ref.mounted) {
        state = state.copyWith(isSaving: false, errorMessage: e.toString());
      }
      rethrow;
    }
  }

  Future<Book> fetchCover(String url) async {
    state = state.copyWith(isSaving: true, clearError: true);
    try {
      final updated = await ref.read(catalogApiProvider).fetchBookCover(bookId, url);
      if (!ref.mounted) return updated;
      ref.read(bookStoreProvider.notifier).upsert(updated);
      state = state.copyWith(book: updated, isSaving: false);
      return updated;
    } catch (e) {
      if (ref.mounted) {
        state = state.copyWith(isSaving: false, errorMessage: e.toString());
      }
      rethrow;
    }
  }

  Future<void> deleteFile(String fileId) async {
    await ref.read(catalogApiProvider).deleteBookFile(bookId, fileId);
    if (ref.mounted) await refresh();
  }

  Future<void> reparse() async {
    await ref.read(catalogApiProvider).reparseBook(bookId);
    if (ref.mounted) await refresh();
  }

  Future<ReadalongManifest?> regenerateReadalong() async {
    final manifest =
        await ref.read(readerApiProvider).regenerateBookReadalong(bookId);
    if (ref.mounted) await refresh();
    return manifest;
  }
}

final bookDetailControllerProvider = NotifierProvider.autoDispose
    .family<BookDetailController, BookDetailState, String>(
  BookDetailController.new,
);

class BookChatState {
  final List<BookChatMessage> messages;
  final bool isSending;
  final String? errorMessage;

  const BookChatState({
    this.messages = const [],
    this.isSending = false,
    this.errorMessage,
  });
}

class BookChatController extends Notifier<BookChatState> {
  final String bookId;

  BookChatController(this.bookId);

  @override
  BookChatState build() {
    ref.watch(activeScopeKeyProvider);
    return const BookChatState();
  }

  Future<void> sendMessage(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || state.isSending) return;
    final history = state.messages;
    final userMsg = BookChatMessage(role: 'user', content: trimmed);
    state = BookChatState(messages: [...history, userMsg], isSending: true);
    try {
      final res = await ref
          .read(searchApiProvider)
          .chatWithBook(bookId, message: trimmed, history: history);
      if (!ref.mounted) return;
      final assistant = BookChatMessage(
        role: 'assistant',
        content: res.reply,
        citations: res.citations,
      );
      state = BookChatState(
        messages: [...history, userMsg, assistant],
        isSending: false,
      );
    } catch (e) {
      if (!ref.mounted) return;
      state = BookChatState(
        messages: [...history, userMsg],
        isSending: false,
        errorMessage: e.toString(),
      );
    }
  }
}

final bookChatControllerProvider = NotifierProvider.autoDispose
    .family<BookChatController, BookChatState, String>(
  BookChatController.new,
);

typedef RecapArgs = ({String bookId, int chapterIndex, int paragraphOffset});

final bookRecapProvider =
    FutureProvider.autoDispose.family<BookRecap, RecapArgs>((ref, args) {
  return ref.watch(searchApiProvider).generateRecap(
        args.bookId,
        chapterIndex: args.chapterIndex,
        paragraphOffset: args.paragraphOffset,
      );
});
