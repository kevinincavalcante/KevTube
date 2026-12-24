import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/services/onboarding_interests_service.dart';
import 'package:fluxtube/infrastructure/grayjay/grayjay_channel.dart';
import 'package:fluxtube/infrastructure/smarttube/smarttube_channel.dart';
import 'package:url_launcher/url_launcher.dart';

/// First-install onboarding wizard:
/// 1. (Android) Recommended **YouTube OAuth2** sign-in via
///    `https://yt.be/activate` so the user lands directly on their
///    personalized Home feed, playlists, subscriptions, likes and protected
///    playback.
/// 2. If skipped, falls through to the existing interest-topic picker.
class InterestPickerSheet extends StatefulWidget {
  const InterestPickerSheet({super.key});

  /// Returns `true` if the user connected OAuth2 OR saved interest topics.
  static Future<bool> show(BuildContext context) async {
    final result = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Colors.transparent,
      builder: (_) => const InterestPickerSheet(),
    );
    return result == true;
  }

  @override
  State<InterestPickerSheet> createState() => _InterestPickerSheetState();
}

class _InterestPickerSheetState extends State<InterestPickerSheet> {
  static const String _activateUrl = 'https://yt.be/activate';

  final Set<String> _selected = {};
  bool _saving = false;

  // Step 0: recommended OAuth2 sign-in (Android only)
  // Step 1: fallback topic picker
  late int _step = Platform.isAndroid ? 0 : 1;

  bool _startingLogin = false;
  TvDeviceCode? _deviceCode;
  Timer? _pollTimer;
  bool _polling = false;
  int _intervalSec = 5;
  String? _loginStatus;
  String? _loginError;

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _startUnifiedLogin() async {
    setState(() {
      _startingLogin = true;
      _loginError = null;
      _loginStatus = null;
    });
    try {
      final ok = await GrayJayChannel.startLogin();
      if (!mounted) return;
      if (ok) {
        await OnboardingInterestsService.instance.markSkipped();
        if (mounted) Navigator.of(context).pop(true);
        return;
      }
      setState(() => _startingLogin = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _startingLogin = false;
        _loginError = e.toString();
      });
    }
  }

  Future<void> _startOAuthLogin() async {
    setState(() {
      _startingLogin = true;
      _loginError = null;
      _loginStatus = null;
    });
    try {
      final code = await SmartTubeChannel.startTvLogin();
      if (!mounted) return;
      setState(() {
        _deviceCode = code;
        _intervalSec = code.intervalSec;
        _startingLogin = false;
        _loginStatus = OnboardingInterestsService.instance.isPortuguese
            ? 'Aguardando aprovação no navegador...'
            : 'Waiting for approval in your browser...';
      });
      _schedulePoll();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _startingLogin = false;
        _loginError = e.toString();
      });
    }
  }

  void _schedulePoll() {
    _pollTimer?.cancel();
    _pollTimer = Timer(Duration(seconds: _intervalSec), _pollOnce);
  }

  Future<void> _pollOnce() async {
    final code = _deviceCode;
    if (!mounted || _polling || code == null) return;
    _polling = true;
    final pt = OnboardingInterestsService.instance.isPortuguese;
    try {
      final status = await SmartTubeChannel.pollTvLogin(code.deviceCode);
      if (!mounted) return;
      switch (status) {
        case 'authorized':
          _pollTimer?.cancel();
          await OnboardingInterestsService.instance.markSkipped();
          if (mounted) Navigator.of(context).pop(true);
          return;
        case 'slow_down':
          _intervalSec = (_intervalSec + 2).clamp(2, 15);
          _schedulePoll();
          return;
        case 'pending':
          _schedulePoll();
          return;
        case 'expired':
          setState(() {
            _loginStatus = pt
                ? 'Código expirado. Toque em tentar novamente.'
                : 'Code expired. Tap to try again.';
            _deviceCode = null;
          });
          return;
        case 'denied':
          setState(() {
            _loginStatus = pt
                ? 'Acesso negado. Você pode tentar novamente ou continuar sem conta.'
                : 'Access denied. Try again or continue without signing in.';
            _deviceCode = null;
          });
          return;
        default:
          _schedulePoll();
          return;
      }
    } catch (_) {
      if (mounted) _schedulePoll();
    } finally {
      _polling = false;
    }
  }

  Future<void> _openActivateUrl() async {
    final uri = Uri.parse(_activateUrl);
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final service = OnboardingInterestsService.instance;
    final pt = service.isPortuguese;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final height = MediaQuery.sizeOf(context).height;

    return Container(
      constraints: BoxConstraints(maxHeight: height * 0.88),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: _step == 0
            ? _buildOAuthStep(theme, colorScheme, pt)
            : _buildTopicsStep(service, theme, colorScheme, pt),
      ),
    );
  }

  Widget _buildOAuthStep(
    ThemeData theme,
    ColorScheme colorScheme,
    bool pt,
  ) {
    final code = _deviceCode;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, AppSpacing.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: colorScheme.onSurfaceVariant.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  pt ? 'RECOMENDADO' : 'RECOMMENDED',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colorScheme.onPrimaryContainer,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            pt ? 'Conecte sua conta YouTube' : 'Connect your YouTube account',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            pt
                ? 'Um único login conecta o KEVTUBE (vídeos, inscrições, playlists e chat) e o KEVTUNE (música, mixes e biblioteca do YouTube Music).'
                : 'One single sign-in connects both KEVTUBE (videos, subscriptions, playlists and chat) and KEVTUNE (YouTube Music library and mixes).',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (code == null) ...[
                  _BenefitRow(
                    icon: Icons.home_outlined,
                    text: pt
                        ? 'Feed Home personalizado de verdade'
                        : 'Real personalized Home feed',
                  ),
                  const SizedBox(height: 8),
                  _BenefitRow(
                    icon: Icons.playlist_play_rounded,
                    text: pt
                        ? 'Suas playlists, Assistir mais tarde e histórico'
                        : 'Your playlists, Watch Later and history',
                  ),
                  const SizedBox(height: 8),
                  _BenefitRow(
                    icon: Icons.music_note_rounded,
                    text: pt
                        ? 'Um único login libera vídeos e música (KevTube + KevTune)'
                        : 'One login unlocks both video and music (KevTube + KevTune)',
                  ),
                ] else ...[
                  Text(
                    pt
                        ? 'Abra $_activateUrl e digite este código:'
                        : 'Open $_activateUrl and enter this code:',
                    style: theme.textTheme.bodyMedium,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      vertical: 14,
                      horizontal: 12,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.surface,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: SelectableText(
                      code.userCode,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: 2.5,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            Clipboard.setData(
                              ClipboardData(text: code.userCode),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  pt ? 'Código copiado!' : 'Code copied!',
                                ),
                                duration: const Duration(seconds: 2),
                                behavior: SnackBarBehavior.floating,
                              ),
                            );
                          },
                          icon: const Icon(Icons.copy, size: 18),
                          label: Text(pt ? 'Copiar código' : 'Copy code'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _openActivateUrl,
                          icon: const Icon(Icons.open_in_browser, size: 18),
                          label: const Text('yt.be/activate'),
                        ),
                      ),
                    ],
                  ),
                  if (_loginStatus != null) ...[
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        const SizedBox(width: 10),
                        Flexible(
                          child: Text(
                            _loginStatus!,
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
                if (_loginError != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _loginError!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.error,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 18),
          if (code == null) ...[
            FilledButton.icon(
              onPressed: _startingLogin ? null : _startUnifiedLogin,
              icon: _startingLogin
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.login_rounded),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              label: Text(
                pt
                    ? 'Entrar com Google (Login único)'
                    : 'Sign in with Google (One-step)',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: _startingLogin ? null : _startOAuthLogin,
              child: Text(
                pt
                    ? 'Prefiro usar apenas código no navegador (OAuth2 TV)'
                    : 'Use browser code only (TV OAuth2)',
              ),
            ),
          ],
          const SizedBox(height: 8),
          TextButton(
            onPressed: () {
              _pollTimer?.cancel();
              setState(() => _step = 1);
            },
            child: Text(
              pt
                  ? 'Agora não, escolher interesses'
                  : 'Not now, pick interests',
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopicsStep(
    OnboardingInterestsService service,
    ThemeData theme,
    ColorScheme colorScheme,
    bool pt,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 12),
        Container(
          width: 40,
          height: 4,
          decoration: BoxDecoration(
            color: colorScheme.onSurfaceVariant.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      service.detectedRegionLabel,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.onPrimaryContainer,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (Platform.isAndroid) ...[
                    const Spacer(),
                    TextButton.icon(
                      onPressed: () => setState(() => _step = 0),
                      icon: const Icon(Icons.arrow_back, size: 16),
                      label: Text(pt ? 'Voltar ao login' : 'Back to sign-in'),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 12),
              Text(
                pt
                    ? 'O que você gosta de assistir?'
                    : 'What do you like to watch?',
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                pt
                    ? 'Escolha alguns assuntos para personalizar seu primeiro feed.'
                    : 'Pick a few topics to tailor your first feed.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
            child: Wrap(
              spacing: 10,
              runSpacing: 10,
              children: OnboardingInterestsService.topics.map((topic) {
                final selected = _selected.contains(topic.id);
                return FilterChip(
                  selected: selected,
                  showCheckmark: false,
                  avatar: Icon(
                    topic.icon,
                    size: 18,
                    color: selected
                        ? colorScheme.onPrimary
                        : colorScheme.onSurfaceVariant,
                  ),
                  label: Text(
                    topic.label(pt),
                    style: TextStyle(
                      fontWeight:
                          selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected
                          ? colorScheme.onPrimary
                          : colorScheme.onSurface,
                    ),
                  ),
                  selectedColor: colorScheme.primary,
                  backgroundColor: colorScheme.surfaceContainerHigh,
                  side: BorderSide(
                    color: selected
                        ? colorScheme.primary
                        : colorScheme.outlineVariant.withValues(alpha: 0.4),
                  ),
                  shape: const StadiumBorder(),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 10,
                  ),
                  onSelected: (value) {
                    setState(() {
                      if (value) {
                        _selected.add(topic.id);
                      } else {
                        _selected.remove(topic.id);
                      }
                    });
                  },
                );
              }).toList(),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, AppSpacing.lg),
          child: Row(
            children: [
              TextButton(
                onPressed: _saving
                    ? null
                    : () async {
                        await service.markSkipped();
                        if (mounted) Navigator.of(context).pop(false);
                      },
                child: Text(pt ? 'Pular' : 'Skip'),
              ),
              const Spacer(),
              FilledButton(
                onPressed: (_selected.isEmpty || _saving)
                    ? null
                    : () async {
                        setState(() => _saving = true);
                        await service.saveSelection(_selected.toList());
                        if (mounted) Navigator.of(context).pop(true);
                      },
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 28,
                    vertical: 14,
                  ),
                ),
                child: Text(
                  pt
                      ? 'Continuar (${_selected.length})'
                      : 'Continue (${_selected.length})',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _BenefitRow extends StatelessWidget {
  const _BenefitRow({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 18, color: colorScheme.primary),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w500,
                ),
          ),
        ),
      ],
    );
  }
}
