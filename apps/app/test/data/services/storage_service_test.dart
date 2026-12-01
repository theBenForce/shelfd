import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/data/services/storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('StorageService Tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('saves and retrieves server connection credentials', () async {
      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(prefs);

      expect(storage.getServerUrl(), isNull);
      expect(storage.getAuthToken(), isNull);

      await storage.saveServerConnection('http://192.168.1.50:8080', 'token-1234', username: 'bforce');
      expect(storage.getServerUrl(), 'http://192.168.1.50:8080');
      expect(storage.getAuthToken(), 'token-1234');
      expect(storage.getSavedUsername(), 'bforce');

      await storage.saveSavedUsername('newuser');
      expect(storage.getSavedUsername(), 'newuser');

      await storage.clearServerConnection();
      expect(storage.getServerUrl(), isNull);
      expect(storage.getAuthToken(), isNull);
      // Saved username is preserved across server disconnects
      expect(storage.getSavedUsername(), 'newuser');
    });

    test('reading settings persistence defaults and updates', () async {
      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(prefs);

      expect(storage.getThemeMode(), 'bone');
      expect(storage.getFontSize(), 18.0);
      expect(storage.getLineHeight(), 1.6);
      expect(storage.getFontFamily(), 'serif');

      await storage.saveThemeMode('sepia');
      await storage.saveFontSize(22.0);
      await storage.saveLineHeight(1.8);
      await storage.saveFontFamily('sans');

      expect(storage.getThemeMode(), 'sepia');
      expect(storage.getFontSize(), 22.0);
      expect(storage.getLineHeight(), 1.8);
      expect(storage.getFontFamily(), 'sans');
    });

    test('chapter cache and book progress', () async {
      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(prefs);

      await storage.saveReadingProgress('book-1', 0.45);
      expect(storage.getReadingProgress('book-1'), 0.45);
      expect(storage.getReadingProgress('book-unknown'), 0.0);

      await storage.cacheChapter('book-1', 3, 'Chapter three content');
      expect(storage.getCachedChapter('book-1', 3), 'Chapter three content');
      expect(storage.getCachedChapter('book-1', 4), isNull);
      expect(storage.getCachedChapterData('book-1', 3), isNull);

      await storage.cacheChapterData('book-1', '01M22YCE6D6GZJAXZC8A39AVKE', {
        'id': '01M22YCE6D6GZJAXZC8A39AVKE',
        'book_id': 'book-1',
        'chapter_index': 5,
        'title': 'Chapter 5: Demographic Threat',
        'content': 'Chapter 5 text content',
      });
      final cachedData = storage.getCachedChapterData('book-1', '01M22YCE6D6GZJAXZC8A39AVKE');
      expect(cachedData, isNotNull);
      expect(cachedData!['title'], 'Chapter 5: Demographic Threat');
      expect(cachedData['chapter_index'], 5);
      expect(storage.getCachedChapter('book-1', '01M22YCE6D6GZJAXZC8A39AVKE'), 'Chapter 5 text content');
    });

    test('persists shelfd_saved_user_id, user-scoped format progress, pdf color mode, and purges on clearAuthToken', () async {
      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(prefs);

      expect(storage.getPdfColorMode(), 'original');
      await storage.savePdfColorMode('dark');
      expect(storage.getPdfColorMode(), 'dark');

      await storage.saveServerConnection(
        'http://localhost:8080',
        'tok-1',
        username: 'alice',
        userId: 'user-ulid-1',
      );
      expect(storage.getSavedUserId(), 'user-ulid-1');
      expect(storage.activeUserScope, 'user-ulid-1');

      await storage.saveReadingProgress('book-1', 0.4, format: 'epub');
      await storage.saveReadingProgress('book-1', 0.75, format: 'pdf');
      expect(storage.getReadingProgress('book-1', format: 'epub'), 0.4);
      expect(storage.getReadingProgress('book-1', format: 'pdf'), 0.75);
      expect(prefs.getDouble('shelfd_progress_user-ulid-1_epub_book-1'), 0.4);
      expect(prefs.getDouble('shelfd_progress_user-ulid-1_pdf_book-1'), 0.75);

      // Simulate reload with fresh StorageService instance over same SharedPreferences
      final reloaded = StorageService(prefs);
      expect(reloaded.getSavedUserId(), 'user-ulid-1');
      expect(reloaded.getReadingProgress('book-1', format: 'pdf'), 0.75);

      // clearAuthToken must purge all shelfd_progress_* keys and saved user ID
      await reloaded.clearAuthToken();
      expect(reloaded.getSavedUserId(), isNull);
      expect(prefs.getKeys().where((k) => k.startsWith('shelfd_progress_')), isEmpty);
    });
  });
}
