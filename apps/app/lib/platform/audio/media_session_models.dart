import 'package:flutter/foundation.dart';
import '../../domain/book.dart';
import '../../domain/playback.dart';
import '../network/url_normalizer.dart';

/// Resolves relative cover paths against the server origin without attaching
/// query tokens on Web (same-origin requests rely on the HttpOnly cookie).
String? resolveAuthenticatedCoverUrl(
  Book book, {
  required String baseUrl,
  String? fallbackOrigin,
}) {
  final raw = book.coverUrl?.trim();
  if (raw == null || raw.isEmpty) return null;

  final effectiveOrigin = baseUrl.trim().isNotEmpty
      ? baseUrl.trim()
      : (fallbackOrigin?.trim() ?? '');

  var resolved = raw;
  if (resolved.startsWith('/') &&
      !resolved.startsWith('//') &&
      effectiveOrigin.isNotEmpty) {
    final cleanOrigin = effectiveOrigin.endsWith('/')
        ? effectiveOrigin.substring(0, effectiveOrigin.length - 1)
        : effectiveOrigin;
    resolved = '$cleanOrigin$resolved';
  }
  return Uri.tryParse(resolved)?.toString() ?? resolved;
}

Map<String, String>? resolveAuthenticatedArtworkHeaders({
  required String? artworkUrl,
  required String baseUrl,
  String? token,
  String? fallbackOrigin,
  bool isWeb = kIsWeb,
}) {
  if (isWeb || artworkUrl == null || artworkUrl.trim().isEmpty) return null;
  final cleanToken = token?.trim();
  if (cleanToken == null || cleanToken.isEmpty) return null;
  final effectiveOrigin = baseUrl.trim().isNotEmpty
      ? baseUrl.trim()
      : (fallbackOrigin?.trim() ?? '');
  if (effectiveOrigin.isEmpty ||
      !UrlNormalizer.isSameOrigin(effectiveOrigin, artworkUrl)) {
    return null;
  }
  return <String, String>{'Authorization': 'Bearer $cleanToken'};
}

class AudioMediaMetadata {
  final String id;
  final String title;
  final String artist;
  final String album;
  final String? artworkUrl;
  final Map<String, String>? artworkHeaders;
  final Duration? duration;
  final bool isReadalong;

  const AudioMediaMetadata({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    this.artworkUrl,
    this.artworkHeaders,
    this.duration,
    this.isReadalong = false,
  });

  Uri? get artworkUri {
    final url = artworkUrl;
    if (url == null || url.isEmpty) return null;
    return Uri.tryParse(url);
  }

  static AudioMediaMetadata fromBook({
    required Book book,
    required AudioPlaybackMode mode,
    required Duration duration,
    required String baseUrl,
    AudioChapter? activeChapter,
    String? token,
    String? fallbackOrigin,
    bool isWeb = kIsWeb,
  }) {
    final isReadalong = mode == AudioPlaybackMode.readalong;
    final chapterTitle = activeChapter?.title.trim() ?? '';
    final seriesName = book.series?.name.trim() ?? '';
    final seq = book.seriesSequence;
    final seriesLabel = seriesName.isEmpty
        ? ''
        : (seq == null
            ? seriesName
            : '$seriesName #${seq == seq.truncateToDouble() ? seq.toInt() : seq}');
    final album = chapterTitle.isNotEmpty
        ? chapterTitle
        : (seriesLabel.isNotEmpty
            ? seriesLabel
            : (isReadalong ? 'Read-Along' : 'Audiobook'));

    final coverUrl = resolveAuthenticatedCoverUrl(
      book,
      baseUrl: baseUrl,
      fallbackOrigin: fallbackOrigin,
    );
    final headers = resolveAuthenticatedArtworkHeaders(
      artworkUrl: coverUrl,
      baseUrl: baseUrl,
      token: token,
      fallbackOrigin: fallbackOrigin,
      isWeb: isWeb,
    );
    return AudioMediaMetadata(
      id: book.id,
      title: book.title,
      artist: book.authorDisplay.isNotEmpty ? book.authorDisplay : 'Shelfd',
      album: album,
      artworkUrl: coverUrl,
      artworkHeaders: headers,
      duration: duration > Duration.zero ? duration : null,
      isReadalong: isReadalong,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is AudioMediaMetadata &&
            other.id == id &&
            other.title == title &&
            other.artist == artist &&
            other.album == album &&
            other.artworkUrl == artworkUrl &&
            mapEquals(other.artworkHeaders, artworkHeaders) &&
            other.duration == duration &&
            other.isReadalong == isReadalong;
  }

  @override
  int get hashCode => Object.hash(
        id,
        title,
        artist,
        album,
        artworkUrl,
        artworkHeaders == null
            ? null
            : Object.hashAll(
                artworkHeaders!.entries.map((e) => Object.hash(e.key, e.value)),
              ),
        duration,
        isReadalong,
      );
}

class MediaSessionActionHandlers {
  final void Function()? onPlay;
  final void Function()? onPause;
  final void Function()? onStop;
  final void Function(Duration position)? onSeek;
  final void Function(int seconds)? onSkipForward;
  final void Function(int seconds)? onSkipBackward;
  final void Function()? onNextChapter;
  final void Function()? onPreviousChapter;

  const MediaSessionActionHandlers({
    this.onPlay,
    this.onPause,
    this.onStop,
    this.onSeek,
    this.onSkipForward,
    this.onSkipBackward,
    this.onNextChapter,
    this.onPreviousChapter,
  });
}

abstract class MediaSessionBridge {
  void bindHandlers(MediaSessionActionHandlers handlers);
  void updateMetadata(AudioMediaMetadata metadata);
  void updatePlaybackState({
    required AudioPlaybackStatus status,
    required Duration position,
    required Duration duration,
    required double speed,
  });
  void clear();
  void dispose();
}

class NoopMediaSessionBridge implements MediaSessionBridge {
  @override
  void bindHandlers(MediaSessionActionHandlers handlers) {}
  @override
  void updateMetadata(AudioMediaMetadata metadata) {}
  @override
  void updatePlaybackState({
    required AudioPlaybackStatus status,
    required Duration position,
    required Duration duration,
    required double speed,
  }) {}
  @override
  void clear() {}
  @override
  void dispose() {}
}
