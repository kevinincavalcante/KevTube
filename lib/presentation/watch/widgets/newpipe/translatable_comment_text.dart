import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/settings/comment_translation_cubit.dart';
import 'package:fluxtube/core/services/comment_translation_service.dart';

/// Wraps comment text with an on-demand "Translate" button (ML Kit,
/// on-device). The language is detected once per comment; a button only
/// appears when the comment is in a supported language different from the
/// app locale. Tapping it downloads the language-pair models if needed
/// and swaps in the translation, with a way back to the original text.
///
/// When the feature is disabled in settings (or off Android), the original
/// content renders untouched.
class TranslatableCommentText extends StatefulWidget {
  const TranslatableCommentText({
    super.key,
    required this.text,
    required this.builder,
  });

  final String text;

  /// Builds the comment content for the text that should be displayed
  /// (original or translated).
  final Widget Function(BuildContext context, String displayText) builder;

  @override
  State<TranslatableCommentText> createState() =>
      _TranslatableCommentTextState();
}

class _TranslatableCommentTextState extends State<TranslatableCommentText> {
  String? _sourceCode;
  String? _translatedText;
  bool _showTranslated = false;
  bool _busy = false;
  bool _detectDone = false;
  bool _detectRunning = false;

  CommentTranslationService get _service => CommentTranslationService.instance;

  String? get _targetCode {
    final code = Localizations.localeOf(context).languageCode.toLowerCase();
    return _service.languageForCode(code)?.bcpCode;
  }

  Future<void> _detect() async {
    if (_detectRunning || !mounted) return;
    _detectRunning = true;
    try {
      if (widget.text.trim().length < 20) {
        if (mounted) setState(() => _detectDone = true);
        return;
      }
      final code = await _service.detectLanguage(widget.text);
      if (!mounted) return;
      final target = _targetCode;
      setState(() {
        _detectDone = true;
        _sourceCode =
            (code != null && target != null && code != target) ? code : null;
      });
    } catch (_) {
      if (mounted) setState(() => _detectDone = true);
    } finally {
      _detectRunning = false;
    }
  }

  Future<void> _onTranslateTap() async {
    final source = _sourceCode;
    final target = _targetCode;
    if (source == null || target == null || _busy) return;
    setState(() => _busy = true);
    try {
      final translated = await _service.translate(widget.text, source, target);
      if (!mounted) return;
      setState(() {
        _translatedText = translated;
        _showTranslated = true;
        _busy = false;
      });
    } catch (_) {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _languageLabel(String code) {
    final name = _service.languageForCode(code)?.name ?? code;
    if (name.isEmpty) return name;
    return '${name[0].toUpperCase()}${name.substring(1)}';
  }

  @override
  Widget build(BuildContext context) {
    final enabled = context.watch<CommentTranslationCubit>().state &&
        Platform.isAndroid;

    if (enabled && !_detectDone && !_detectRunning) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _detect());
    }

    final displayText = (enabled && _showTranslated && _translatedText != null)
        ? _translatedText!
        : widget.text;
    final content = widget.builder(context, displayText);

    if (!enabled || _sourceCode == null) return content;

    final strings = commentTranslationStringsFor(
        Localizations.localeOf(context).languageCode);
    final theme = Theme.of(context);
    final mutedColor = theme.colorScheme.onSurfaceVariant;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        content,
        const SizedBox(height: 4),
        if (_showTranslated)
          Row(
            children: [
              Icon(Icons.check_circle_outline, size: 13, color: mutedColor),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  '${strings.translatedFrom} ${_languageLabel(_sourceCode!)}',
                  style: TextStyle(fontSize: 11, color: mutedColor),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(
                onPressed: () => setState(() => _showTranslated = false),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  strings.showOriginal,
                  style: TextStyle(fontSize: 11, color: mutedColor),
                ),
              ),
            ],
          )
        else
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy ? null : _onTranslateTap,
              icon: _busy
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.translate, size: 14),
              label: Text(strings.translateButton),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 28),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
      ],
    );
  }
}
