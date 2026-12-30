import 'package:dio/dio.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:flutter/material.dart';
import 'package:fluxtube/core/animations/animations.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/services/update_checker.dart';
import 'package:fluxtube/domain/update/update_info.dart';

/// Shows the "update available" popup.
///
/// [showThreeButtons] switches between the two call sites' button sets:
///  * `false` (manual "Check for Updates" tap) — Close / Download.
///  * `true` (automatic startup check) — Later / Update / Never show again,
///    the last styled as a destructive action since it's a permanent opt-out.
Future<void> showUpdateAvailableDialog(
  BuildContext context, {
  required UpdateInfo info,
  required bool showThreeButtons,
}) {
  return showGeneralDialog(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Update available',
    barrierColor: Colors.black.withValues(alpha: 0.6),
    transitionDuration: AppAnimations.medium,
    pageBuilder: (context, animation, secondaryAnimation) {
      return _UpdateAvailableDialog(
          info: info, showThreeButtons: showThreeButtons);
    },
    transitionBuilder: (context, animation, secondaryAnimation, child) {
      final curved =
          CurvedAnimation(parent: animation, curve: AppAnimations.bounceCurve);
      return FadeTransition(
        opacity: animation,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.85, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class _UpdateAvailableDialog extends StatefulWidget {
  const _UpdateAvailableDialog(
      {required this.info, required this.showThreeButtons});

  final UpdateInfo info;
  final bool showThreeButtons;

  @override
  State<_UpdateAvailableDialog> createState() => _UpdateAvailableDialogState();
}

enum _UpdatePhase {
  idle,
  downloading,
  needsPermission,
  readyToInstall,
  failed,
}

class _UpdateAvailableDialogState extends State<_UpdateAvailableDialog> {
  _UpdatePhase _phase = _UpdatePhase.idle;
  double _progress = 0;
  int _received = 0;
  int _total = -1;
  String? _downloadedPath;
  String? _errorMessage;
  CancelToken? _cancelToken;

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  Future<void> _startDownloadAndInstall() async {
    if (_downloadedPath != null) {
      await _triggerInstall(_downloadedPath!);
      return;
    }

    final token = CancelToken();
    setState(() {
      _phase = _UpdatePhase.downloading;
      _progress = 0;
      _received = 0;
      _total = -1;
      _errorMessage = null;
      _cancelToken = token;
    });

    try {
      final path = await UpdateChecker().downloadUpdateApk(
        info: widget.info,
        cancelToken: token,
        onProgress: (progress, received, total) {
          if (!mounted) return;
          setState(() {
            _progress = progress;
            _received = received;
            _total = total;
          });
        },
      );
      if (!mounted) return;
      if (path == null) {
        Navigator.of(context).pop();
        await UpdateChecker().openRelease(widget.info.htmlUrl);
        return;
      }
      _downloadedPath = path;
      await _triggerInstall(path);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        if (!mounted) return;
        setState(() {
          _phase = _UpdatePhase.idle;
          _cancelToken = null;
        });
        return;
      }
      if (!mounted) return;
      setState(() {
        _phase = _UpdatePhase.failed;
        _errorMessage = 'Falha ao baixar a atualização.';
        _cancelToken = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _phase = _UpdatePhase.failed;
        _errorMessage = 'Falha ao baixar a atualização.';
        _cancelToken = null;
      });
    }
  }

  Future<void> _triggerInstall(String path) async {
    final status = await UpdateChecker().installApk(path);
    if (!mounted) return;
    switch (status) {
      case UpdateInstallStatus.launchedInstaller:
        setState(() {
          _phase = _UpdatePhase.readyToInstall;
          _cancelToken = null;
        });
      case UpdateInstallStatus.needsPermission:
        setState(() {
          _phase = _UpdatePhase.needsPermission;
          _cancelToken = null;
        });
      case UpdateInstallStatus.noAsset:
        Navigator.of(context).pop();
        await UpdateChecker().openRelease(widget.info.htmlUrl);
      case UpdateInstallStatus.installFailed:
        setState(() {
          _phase = _UpdatePhase.failed;
          _errorMessage = 'Não foi possível abrir o instalador do Android.';
          _cancelToken = null;
        });
    }
  }

  void _cancelDownload() {
    _cancelToken?.cancel();
  }

  static String _formatMb(int bytes) {
    if (bytes <= 0) return '0,0 MB';
    final mb = bytes / (1024 * 1024);
    return '${mb.toStringAsFixed(1).replaceAll('.', ',')} MB';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final info = widget.info;

    return PopScope(
      canPop: _phase != _UpdatePhase.downloading,
      child: Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xl, vertical: AppSpacing.xxl),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 420),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh,
            borderRadius: AppRadius.borderXl,
            border:
                Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
            boxShadow: [
              BoxShadow(
                color: scheme.primary.withValues(alpha: 0.18),
                blurRadius: 40,
                spreadRadius: -8,
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.xxl,
                    AppSpacing.xxl, AppSpacing.xxl, AppSpacing.lg),
                child: Column(
                  children: [
                    _AnimatedBadge(color: scheme.primary),
                    AppSpacing.height16,
                    Text(
                      S.of(context).updateAvailable,
                      style: theme.textTheme.titleLarge
                          ?.copyWith(fontWeight: FontWeight.w800),
                      textAlign: TextAlign.center,
                    ),
                    AppSpacing.height4,
                    Text(
                      info.releaseName.isNotEmpty
                          ? info.releaseName
                          : 'v${info.version}',
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: scheme.onSurfaceVariant),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
              if (info.changelog.isNotEmpty &&
                  _phase == _UpdatePhase.idle)
                Flexible(
                  child: Container(
                    margin:
                        const EdgeInsets.symmetric(horizontal: AppSpacing.xxl),
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    constraints: const BoxConstraints(maxHeight: 260),
                    decoration: BoxDecoration(
                      color:
                          scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                      borderRadius: AppRadius.borderLg,
                    ),
                    child: Scrollbar(
                      child: SingleChildScrollView(
                        child: _ChangelogText(text: info.changelog),
                      ),
                    ),
                  ),
                ),
              if (_phase == _UpdatePhase.downloading)
                Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xxl, vertical: AppSpacing.md),
                  child: Column(
                    children: [
                      ClipRRect(
                        borderRadius: AppRadius.borderFull,
                        child: LinearProgressIndicator(
                          value: _total > 0 ? _progress : null,
                          minHeight: 8,
                        ),
                      ),
                      AppSpacing.height8,
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            _total > 0
                                ? '${(_progress * 100).round()}%'
                                : 'Baixando...',
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurface,
                            ),
                          ),
                          Text(
                            _total > 0
                                ? '${_formatMb(_received)} / ${_formatMb(_total)}'
                                : _formatMb(_received),
                            style: theme.textTheme.bodySmall
                                ?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              if (_phase == _UpdatePhase.needsPermission)
                Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xxl, vertical: AppSpacing.sm),
                  child: Text(
                    'Permita "Instalar apps desconhecidos" para o KevTube nas configurações e depois toque em Instalar.',
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: scheme.onSurfaceVariant),
                    textAlign: TextAlign.center,
                  ),
                ),
              if (_phase == _UpdatePhase.readyToInstall)
                Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xxl, vertical: AppSpacing.sm),
                  child: Text(
                    'Download concluído! Conclua a instalação na tela do Android.',
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: scheme.onSurfaceVariant),
                    textAlign: TextAlign.center,
                  ),
                ),
              if (_phase == _UpdatePhase.failed)
                Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xxl, vertical: AppSpacing.sm),
                  child: Text(
                    _errorMessage ?? 'Falha ao atualizar.',
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: scheme.error),
                    textAlign: TextAlign.center,
                  ),
                ),
              Padding(
                padding: const EdgeInsets.all(AppSpacing.xxl),
                child: _buildActions(context, scheme),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActions(BuildContext context, ColorScheme scheme) {
    switch (_phase) {
      case _UpdatePhase.idle:
        return widget.showThreeButtons
            ? _ThreeButtonRow(
                info: widget.info,
                onPrimary: _startDownloadAndInstall,
              )
            : _TwoButtonRow(
                info: widget.info,
                onPrimary: _startDownloadAndInstall,
              );
      case _UpdatePhase.downloading:
        return SizedBox(
          width: double.infinity,
          child: TextButton(
            onPressed: _cancelDownload,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              foregroundColor: scheme.onSurfaceVariant,
            ),
            child: const Text('Cancelar'),
          ),
        );
      case _UpdatePhase.needsPermission:
      case _UpdatePhase.readyToInstall:
        return Row(
          children: [
            Expanded(
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                  foregroundColor: scheme.onSurfaceVariant,
                ),
                child: Text(S.of(context).close),
              ),
            ),
            AppSpacing.width12,
            Expanded(
              flex: 2,
              child: ScaleTap(
                onTap: () {
                  final path = _downloadedPath;
                  if (path != null) _triggerInstall(path);
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: AppRadius.borderFull,
                  ),
                  child: Text(
                    _phase == _UpdatePhase.needsPermission
                        ? 'Instalar'
                        : 'Instalar novamente',
                    style: TextStyle(
                      color: scheme.onPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      case _UpdatePhase.failed:
        return Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    style: TextButton.styleFrom(
                      padding:
                          const EdgeInsets.symmetric(vertical: AppSpacing.md),
                      foregroundColor: scheme.onSurfaceVariant,
                    ),
                    child: Text(S.of(context).close),
                  ),
                ),
                AppSpacing.width12,
                Expanded(
                  flex: 2,
                  child: ScaleTap(
                    onTap: _startDownloadAndInstall,
                    child: Container(
                      padding:
                          const EdgeInsets.symmetric(vertical: AppSpacing.md),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: scheme.primary,
                        borderRadius: AppRadius.borderFull,
                      ),
                      child: Text(
                        'Tentar novamente',
                        style: TextStyle(
                          color: scheme.onPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            AppSpacing.height8,
            TextButton(
              onPressed: () {
                Navigator.of(context).pop();
                UpdateChecker().openRelease(widget.info.htmlUrl);
              },
              child: const Text('Abrir no navegador'),
            ),
          ],
        );
    }
  }
}

class _AnimatedBadge extends StatefulWidget {
  const _AnimatedBadge({required this.color});

  final Color color;

  @override
  State<_AnimatedBadge> createState() => _AnimatedBadgeState();
}

class _AnimatedBadgeState extends State<_AnimatedBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 2),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final glow = 0.25 + (_controller.value * 0.25);
        return Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: widget.color.withValues(alpha: 0.15),
            boxShadow: [
              BoxShadow(
                  color: widget.color.withValues(alpha: glow),
                  blurRadius: 24,
                  spreadRadius: 2),
            ],
          ),
          child: Icon(Icons.rocket_launch_rounded,
              color: widget.color, size: AppIconSize.xl),
        );
      },
    );
  }
}

/// A tiny, non-exhaustive renderer for GitHub release notes: `#`/`##`
/// headings, `-`/`*` bullets, `**bold**` spans, plain paragraphs otherwise.
/// A full CommonMark parser would be overkill for something this
/// structurally simple, and hand-rolling it keeps the styling exactly on the
/// app's own design tokens instead of a package's default stylesheet.
class _ChangelogText extends StatelessWidget {
  const _ChangelogText({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final lines = text.split('\n').where((l) => l.trim().isNotEmpty).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final rawLine in lines) ...[
          _buildLine(rawLine.trim(), theme, scheme),
          AppSpacing.height4,
        ],
      ],
    );
  }

  Widget _buildLine(String line, ThemeData theme, ColorScheme scheme) {
    if (line.startsWith('#')) {
      final heading = line.replaceFirst(RegExp(r'^#+\s*'), '');
      return Padding(
        padding:
            const EdgeInsets.only(top: AppSpacing.xs, bottom: AppSpacing.xxs),
        child: _richBold(
          heading,
          theme.textTheme.titleSmall
              ?.copyWith(fontWeight: FontWeight.w800, color: scheme.onSurface),
        ),
      );
    }
    if (line.startsWith('- ') || line.startsWith('* ')) {
      return Padding(
        padding: const EdgeInsets.only(left: AppSpacing.xs),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('•  ',
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: scheme.primary)),
            Expanded(
              child: _richBold(
                line.substring(2),
                theme.textTheme.bodyMedium
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      );
    }
    return _richBold(line,
        theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant));
  }

  Widget _richBold(String line, TextStyle? baseStyle) {
    final spans = <TextSpan>[];
    final pattern = RegExp(r'\*\*(.+?)\*\*');
    var last = 0;
    for (final match in pattern.allMatches(line)) {
      if (match.start > last) {
        spans.add(TextSpan(text: line.substring(last, match.start)));
      }
      spans.add(TextSpan(
        text: match.group(1),
        style: const TextStyle(fontWeight: FontWeight.w700),
      ));
      last = match.end;
    }
    if (last < line.length) spans.add(TextSpan(text: line.substring(last)));
    return Text.rich(TextSpan(style: baseStyle, children: spans));
  }
}

class _TwoButtonRow extends StatelessWidget {
  const _TwoButtonRow({required this.info, required this.onPrimary});

  final UpdateInfo info;
  final VoidCallback onPrimary;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Expanded(
          child: TextButton(
            onPressed: () => Navigator.of(context).pop(),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              foregroundColor: scheme.onSurfaceVariant,
            ),
            child: Text(S.of(context).close),
          ),
        ),
        AppSpacing.width12,
        Expanded(
          flex: 2,
          child: ScaleTap(
            onTap: onPrimary,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                  color: scheme.primary, borderRadius: AppRadius.borderFull),
              child: Text(
                S.of(context).download,
                style: TextStyle(
                    color: scheme.onPrimary, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ThreeButtonRow extends StatelessWidget {
  const _ThreeButtonRow({required this.info, required this.onPrimary});

  final UpdateInfo info;
  final VoidCallback onPrimary;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                  foregroundColor: scheme.onSurfaceVariant,
                ),
                child: Text(S.of(context).later),
              ),
            ),
            AppSpacing.width12,
            Expanded(
              flex: 2,
              child: ScaleTap(
                onTap: onPrimary,
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                      color: scheme.primary,
                      borderRadius: AppRadius.borderFull),
                  child: Text(
                    S.of(context).update,
                    style: TextStyle(
                        color: scheme.onPrimary, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ),
          ],
        ),
        AppSpacing.height8,
        TextButton.icon(
          onPressed: () {
            Navigator.of(context).pop();
            UpdateChecker().neverShowAgain();
          },
          style: TextButton.styleFrom(foregroundColor: scheme.error),
          icon: Icon(Icons.warning_amber_rounded,
              size: AppIconSize.sm, color: scheme.error),
          label: Text(S.of(context).neverShowAgain),
        ),
      ],
    );
  }
}
