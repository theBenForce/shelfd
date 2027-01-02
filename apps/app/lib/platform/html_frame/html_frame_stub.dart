import 'package:flutter/widgets.dart';
import 'html_frame_models.dart';

export 'html_frame_models.dart';

bool get requiresNativeMediaCookie => false;

ReadalongFrameHighlight? _lastHighlight;
final Map<String, OnReadalongClick?> _clickCallbacks = {};
final Map<String, OnFrameAuthError?> _authErrorCallbacks = {};

ReadalongFrameHighlight? get lastReadalongHighlight => _lastHighlight;

String activeFragmentForViewKey(String viewKey) {
  final hl = _lastHighlight;
  if (hl == null || hl.fragmentId.isEmpty) return '';
  if (hl.targetViewKey != null && hl.targetViewKey != viewKey) return '';
  return hl.fragmentId;
}

void resetHtmlFrameHighlightsForTest() {
  _lastHighlight = null;
  _clickCallbacks.clear();
  _authErrorCallbacks.clear();
}

void simulateHtmlFrameReadalongClickForTest(
  String viewKey,
  String fragmentId, {
  double? relX,
  List<String>? candidateFragmentIds,
}) {
  _clickCallbacks[viewKey]?.call(fragmentId, relX, candidateFragmentIds);
}

void simulateHtmlFrameAuthErrorForTest(
  String viewKey, [
  int statusCode = 401,
]) {
  _authErrorCallbacks[viewKey]?.call(statusCode);
}

Future<void> seedHtmlAuthCookie({
  required String serverBaseUrl,
  required String mediaJwt,
}) async {}

Future<void> clearHtmlAuthCookies() async {}

void highlightHtmlFrame({
  String? targetViewKey,
  String? bookId,
  String? chapterHref,
  required String fragmentId,
  String activeClass = '-epub-media-overlay-active',
  String playbackActiveClass = '-epub-media-overlay-playing',
  bool playing = true,
}) {
  _lastHighlight = ReadalongFrameHighlight(
    targetViewKey: targetViewKey,
    bookId: bookId,
    chapterHref: chapterHref,
    fragmentId: fragmentId,
    activeClass: activeClass,
    playbackActiveClass: playbackActiveClass,
    playing: playing,
  );
}

class HtmlPageFrame extends StatefulWidget {
  final String slotId;
  final String viewKey;
  final String url;
  final double width;
  final double height;
  final int authEpoch;
  final OnReadalongClick? onReadalongClick;
  final OnToggleControls? onToggleControls;
  final OnPageTap? onPageTap;
  final OnSwipePage? onSwipePage;
  final OnPageDimensions? onPageDimensions;
  final OnFrameAuthError? onAuthError;

  const HtmlPageFrame({
    super.key,
    required this.slotId,
    required this.viewKey,
    required this.url,
    required this.width,
    required this.height,
    this.authEpoch = 0,
    this.onReadalongClick,
    this.onToggleControls,
    this.onPageTap,
    this.onSwipePage,
    this.onPageDimensions,
    this.onAuthError,
  });

  @override
  State<HtmlPageFrame> createState() => _HtmlPageFrameState();
}

class _HtmlPageFrameState extends State<HtmlPageFrame> {
  @override
  void initState() {
    super.initState();
    _clickCallbacks[widget.viewKey] = widget.onReadalongClick;
    _authErrorCallbacks[widget.viewKey] = widget.onAuthError;
  }

  @override
  void didUpdateWidget(covariant HtmlPageFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.viewKey != widget.viewKey) {
      _clickCallbacks.remove(oldWidget.viewKey);
      _authErrorCallbacks.remove(oldWidget.viewKey);
    }
    _clickCallbacks[widget.viewKey] = widget.onReadalongClick;
    _authErrorCallbacks[widget.viewKey] = widget.onAuthError;
  }

  @override
  void dispose() {
    _clickCallbacks.remove(widget.viewKey);
    _authErrorCallbacks.remove(widget.viewKey);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: Key('html-frame-${widget.viewKey}'),
      width: widget.width,
      height: widget.height,
      child: ColoredBox(
        color: const Color(0x00000000),
        child: Center(
          child: Text(
            widget.url,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 10, color: Color(0x00000000)),
          ),
        ),
      ),
    );
  }
}
