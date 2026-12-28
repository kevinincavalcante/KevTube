import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:fluxtube/core/player/global_player_controller.dart';
import 'package:url_launcher/url_launcher.dart';

/// Renders a video description with selectable text, clickable URLs, and
/// clickable chapter/time shortcuts that seek the active player.
class DescriptionRichText extends StatefulWidget {
  const DescriptionRichText({
    super.key,
    required this.text,
    this.durationSeconds,
  });

  final String text;

  /// Video length in seconds. When positive, timestamps beyond this value
  /// stay plain text (matching YouTube / MeeTube behavior).
  final int? durationSeconds;

  @override
  State<DescriptionRichText> createState() => _DescriptionRichTextState();
}

class _DescriptionRichTextState extends State<DescriptionRichText> {
  static final RegExp _urlPattern = RegExp(
    r'https?://[^\s<>\[\]]+',
    caseSensitive: false,
  );
  // Matches "1:23", "00:11:34", "1:02:03" while rejecting invalid seconds (e.g. 12:99).
  static final RegExp _timestampPattern = RegExp(
    r'\b(?:(\d{1,2}):)?(\d{1,2}):([0-5]\d)\b',
  );

  late List<_DescriptionSegment> _segments;
  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void initState() {
    super.initState();
    _rebuildSegments();
  }

  @override
  void didUpdateWidget(covariant DescriptionRichText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.durationSeconds != widget.durationSeconds) {
      _rebuildSegments();
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  void _rebuildSegments() {
    _disposeRecognizers();
    final decoded = _decodeDescription(widget.text);
    final urlMatches = _urlPattern.allMatches(decoded).toList();
    final candidates = <_RawMatch>[];

    for (final match in urlMatches) {
      candidates.add(_RawMatch(
        start: match.start,
        end: match.end,
        text: match.group(0)!,
        kind: _SegmentKind.url,
      ));
    }

    final maxDuration = widget.durationSeconds ?? 0;
    for (final match in _timestampPattern.allMatches(decoded)) {
      final overlapsUrl = candidates.any(
        (m) => match.start < m.end && match.end > m.start,
      );
      if (overlapsUrl) continue;

      final hours = int.tryParse(match.group(1) ?? '') ?? 0;
      final minutes = int.tryParse(match.group(2) ?? '') ?? 0;
      final seconds = int.tryParse(match.group(3) ?? '') ?? 0;
      final totalSeconds = hours * 3600 + minutes * 60 + seconds;
      if (maxDuration > 0 && totalSeconds > maxDuration) continue;

      candidates.add(_RawMatch(
        start: match.start,
        end: match.end,
        text: match.group(0)!,
        kind: _SegmentKind.timestamp,
        seekSeconds: totalSeconds,
      ));
    }

    candidates.sort((a, b) => a.start.compareTo(b.start));

    final segments = <_DescriptionSegment>[];
    int lastEnd = 0;

    for (final match in candidates) {
      if (match.start < lastEnd) continue;
      if (match.start > lastEnd) {
        segments.add(_DescriptionSegment(
          text: decoded.substring(lastEnd, match.start),
          kind: _SegmentKind.text,
        ));
      }

      TapGestureRecognizer? recognizer;
      if (match.kind == _SegmentKind.url) {
        final url = match.text;
        recognizer = TapGestureRecognizer()..onTap = () => _launchUrl(url);
        _recognizers.add(recognizer);
      } else if (match.kind == _SegmentKind.timestamp) {
        final target = Duration(seconds: match.seekSeconds ?? 0);
        recognizer = TapGestureRecognizer()
          ..onTap = () => GlobalPlayerController().seekTo(target);
        _recognizers.add(recognizer);
      }

      segments.add(_DescriptionSegment(
        text: match.text,
        kind: match.kind,
        recognizer: recognizer,
      ));
      lastEnd = match.end;
    }

    if (lastEnd < decoded.length) {
      segments.add(_DescriptionSegment(
        text: decoded.substring(lastEnd),
        kind: _SegmentKind.text,
      ));
    }

    _segments = segments;
  }

  static String _decodeDescription(String text) {
    return text
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&nbsp;', ' ')
        .replaceAll(RegExp(r'<br\s*/?>'), '\n')
        .replaceAll(RegExp(r'<[^>]*>'), '');
  }

  Future<void> _launchUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri != null && await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final defaultStyle = theme.textTheme.bodyMedium;
    final linkStyle = defaultStyle?.copyWith(
      color: theme.colorScheme.primary,
      decoration: TextDecoration.none,
    );
    final timestampStyle = linkStyle?.copyWith(
      fontWeight: FontWeight.w500,
    );

    return SelectableText.rich(
      TextSpan(
        children: [
          for (final segment in _segments)
            TextSpan(
              text: segment.text,
              style: switch (segment.kind) {
                _SegmentKind.text => defaultStyle,
                _SegmentKind.url => linkStyle,
                _SegmentKind.timestamp => timestampStyle,
              },
              recognizer: segment.recognizer,
            ),
        ],
      ),
    );
  }
}

enum _SegmentKind { text, url, timestamp }

class _RawMatch {
  const _RawMatch({
    required this.start,
    required this.end,
    required this.text,
    required this.kind,
    this.seekSeconds,
  });

  final int start;
  final int end;
  final String text;
  final _SegmentKind kind;
  final int? seekSeconds;
}

class _DescriptionSegment {
  const _DescriptionSegment({
    required this.text,
    required this.kind,
    this.recognizer,
  });

  final String text;
  final _SegmentKind kind;
  final TapGestureRecognizer? recognizer;
}
