import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/data/storage/app_storage.dart';

void main() {
  test('recovers cleanly from Keystore PlatformException on hydrate', () async {
    SharedPreferences.setMockInitialValues({
      'shelfd_server_url': 'https://books.example.com',
    });
    final prefs = await SharedPreferences.getInstance();
    final vault = InMemorySecureTokenVault()..throwPlatformExceptionOnRead = true;
    final storage = AppStorage(prefs, vault: vault);

    await storage.hydrateSecrets();
    expect(storage.authToken, isNull);
    expect(storage.serverUrl, 'https://books.example.com');
  });

  test('isolates caches by server+user scope, evicts LRU chapters, and wipes on logout', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final vault = InMemorySecureTokenVault();
    final storage = AppStorage(prefs, vault: vault);
    await storage.setAuthCredentials(token: 'shelfd_tok', tokenId: 'tid-1');
    await storage.setThemeMode('sepia');
    await storage.setSavedUsername('alice');
    await storage.savePkceVerifier('state-1', 'verifier-1');

    final scopeA = AppStorage.computeScopeKey('https://a.example', 'u1');
    final scopeB = AppStorage.computeScopeKey('https://a.example', 'u2');
    expect(scopeA, isNot(scopeB));

    await storage.saveCachedChapter(
      scopeKey: scopeA,
      bookId: 'b1',
      chapterIndex: 1,
      json: {'title': 'Alice Ch1'},
    );
    expect(
      storage.getCachedChapter(scopeKey: scopeB, bookId: 'b1', chapterIndex: 1),
      isNull,
    );

    // Insert beyond LRU bound to verify oldest chapter eviction.
    for (var i = 2; i <= AppStorage.maxCachedChapters + 2; i++) {
      await storage.saveCachedChapter(
        scopeKey: scopeA,
        bookId: 'b1',
        chapterIndex: i,
        json: {'title': 'Ch $i'},
      );
    }
    expect(
      storage.getCachedChapter(scopeKey: scopeA, bookId: 'b1', chapterIndex: 1),
      isNull,
    );
    expect(
      storage.getCachedChapter(
        scopeKey: scopeA,
        bookId: 'b1',
        chapterIndex: AppStorage.maxCachedChapters + 2,
      )?['title'],
      'Ch ${AppStorage.maxCachedChapters + 2}',
    );

    await storage.saveReadingProgress(
      scopeKey: scopeA,
      bookId: 'b1',
      format: 'epub',
      progress: 0.4,
      chapterIndex: 3,
    );
    await storage.saveCachedHighlights(
      scopeKey: scopeA,
      bookId: 'b1',
      highlights: [
        {'id': 'h1'},
      ],
    );
    await storage.saveAudioProgress(
      scopeKey: scopeA,
      bookId: 'b1',
      positionSeconds: 42.0,
      speed: 1.5,
    );

    await storage.clearAuthSession();
    expect(storage.authToken, isNull);
    expect(vault.entries, isEmpty);
    expect(storage.consumePkceVerifier('state-1'), isNull);
    expect(
      storage.getReadingProgress(scopeKey: scopeA, bookId: 'b1', format: 'epub'),
      isNull,
    );
    expect(storage.getCachedHighlights(scopeKey: scopeA, bookId: 'b1'), isNull);
    expect(storage.getAudioProgress(scopeKey: scopeA, bookId: 'b1'), isNull);
    expect(storage.getAudioSpeed(scopeKey: scopeA, bookId: 'b1'), isNull);
    // Preserves non-sensitive appearance preferences and remembered username.
    expect(storage.themeMode, 'sepia');
    expect(storage.savedUsername, 'alice');
  });
}
