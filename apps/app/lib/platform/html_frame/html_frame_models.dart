import 'package:flutter/foundation.dart';

typedef OnReadalongClick = void Function(
  String fragmentId, [
  double? relX,
  List<String>? candidateFragmentIds,
]);
typedef OnToggleControls = VoidCallback;
typedef OnPageTap = void Function(double relX);
typedef OnSwipePage = void Function(int delta);
typedef OnPageDimensions = void Function(double width, double height);
typedef OnFrameAuthError = void Function(int statusCode);

class ReadalongFrameHighlight {
  final String? targetViewKey;
  final String? bookId;
  final String? chapterHref;
  final String fragmentId;
  final String activeClass;
  final String playbackActiveClass;
  final bool playing;

  const ReadalongFrameHighlight({
    this.targetViewKey,
    this.bookId,
    this.chapterHref,
    required this.fragmentId,
    this.activeClass = '-epub-media-overlay-active',
    this.playbackActiveClass = '-epub-media-overlay-playing',
    this.playing = true,
  });
}
