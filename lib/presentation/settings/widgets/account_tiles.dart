import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/trending/trending_bloc.dart';
import 'package:fluxtube/core/enums.dart';
import 'package:fluxtube/core/services/futo_account_sync_service.dart';
import 'package:fluxtube/infrastructure/grayjay/grayjay_channel.dart';
import 'package:fluxtube/infrastructure/smarttube/smarttube_channel.dart';
import 'package:fluxtube/presentation/settings/widgets/settings_components.dart';
import 'package:url_launcher/url_launcher.dart';

/// Optional fallback login: FUTO (GrayJay) cookies complement OAuth2 TV and
/// power full YouTube Music (`WEB_REMIX`) sync inside KEVTUNE.
class GrayJayAccountTile extends StatefulWidget {
  const GrayJayAccountTile({
    super.key,
    required this.profileName,
    required this.serviceType,
  });

  final String profileName;
  final String serviceType;

  @override
  State<GrayJayAccountTile> createState() => _GrayJayAccountTileState();
}

class _GrayJayAccountTileState extends State<GrayJayAccountTile> {
  bool _loading = true;
  bool _loggedIn = false;

  bool get _feedFollowsLogin {
    return widget.serviceType == YouTubeServices.grayjay.name ||
        widget.serviceType == YouTubeServices.smarttube.name;
  }

  @override
  void initState() {
    super.initState();
    _refreshStatus();
  }

  Future<void> _refreshStatus() async {
    final status = await GrayJayChannel.getAuthStatus();
    if (!mounted) return;
    setState(() {
      _loggedIn = status;
      _loading = false;
    });
  }

  Future<void> _handleSignIn() async {
    setState(() => _loading = true);
    try {
      final ok = await GrayJayChannel.startLogin();
      FutoAccountSyncService.instance.invalidatePlaylistCache();
      await _refreshStatus();
      if (!mounted) return;
      if (ok) {
        if (_feedFollowsLogin) {
          context.read<TrendingBloc>().add(
                TrendingEvent.getForcedPersonalizedFeed(
                  profileName: widget.profileName,
                  serviceType: widget.serviceType,
                ),
              );
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _feedFollowsLogin
                  ? 'Signed in to YouTube. Home feed personalized!'
                  : 'Signed in to YouTube. (The ${_serviceName(widget.serviceType)} feed is anonymous.)',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Login error: $e'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _handleSignOut() async {
    setState(() => _loading = true);
    await GrayJayChannel.logout();
    FutoAccountSyncService.instance.invalidatePlaylistCache();
    await _refreshStatus();
    if (!mounted) return;
    if (_feedFollowsLogin) {
      context.read<TrendingBloc>().add(
            TrendingEvent.getForcedPersonalizedFeed(
              profileName: widget.profileName,
              serviceType: widget.serviceType,
            ),
          );
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Signed out of YouTube account.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SettingsActionTile(
      icon: _loggedIn ? Icons.verified_user_outlined : Icons.person_outline,
      title: 'Login Web (YouTube / YT Music)',
      subtitle: _loading
          ? 'Verificando sessão...'
          : _loggedIn
              ? 'Conectado — sincronização completa no KevTune e fallback Web'
              : 'Opcional: use a mesma conta Google para sincronizar o YT Music',
      trailing: _loading
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : TextButton(
              onPressed: _loggedIn ? _handleSignOut : _handleSignIn,
              child: Text(_loggedIn ? 'Sair' : 'Entrar'),
            ),
    );
  }

  static String _serviceName(String service) {
    if (service == YouTubeServices.grayjay.name) return 'GrayJay (FUTO)';
    if (service == YouTubeServices.smarttube.name) return 'SmartTube';
    if (service == YouTubeServices.newpipe.name) return 'NewPipe';
    if (service == YouTubeServices.invidious.name) return 'Invidious';
    return service;
  }
}

/// Primary login: SmartTube TV OAuth2 drives playback, personalized Home feed,
/// playlists, subscriptions, search history, and watch history.
class SmartTubeTvAccountTile extends StatefulWidget {
  const SmartTubeTvAccountTile({
    super.key,
    required this.profileName,
    required this.serviceType,
  });

  final String profileName;
  final String serviceType;

  @override
  State<SmartTubeTvAccountTile> createState() => _SmartTubeTvAccountTileState();
}

class _SmartTubeTvAccountTileState extends State<SmartTubeTvAccountTile> {
  bool _loading = true;
  bool _loggedIn = false;

  @override
  void initState() {
    super.initState();
    _refreshStatus();
  }

  Future<void> _refreshStatus() async {
    final status = await SmartTubeChannel.getTvAuthStatus();
    if (!mounted) return;
    setState(() {
      _loggedIn = status;
      _loading = false;
    });
  }

  void _refreshFeed() {
    if (!mounted) return;
    if (isOnDeviceYouTubeService(widget.serviceType)) {
      context.read<TrendingBloc>().add(
            TrendingEvent.getForcedPersonalizedFeed(
              profileName: widget.profileName,
              serviceType: widget.serviceType,
            ),
          );
    }
  }

  Future<void> _handleSignIn() async {
    setState(() => _loading = true);
    try {
      final code = await SmartTubeChannel.startTvLogin();
      if (!mounted) return;
      setState(() => _loading = false);
      final authorized = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => _TvLoginDialog(code: code),
      );
      FutoAccountSyncService.instance.invalidatePlaylistCache();
      await _refreshStatus();
      if (!mounted) return;
      if (authorized == true) {
        _refreshFeed();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'YouTube OAuth2 conectado! Feed, playlists, inscrições e player prontos.',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('TV Login error: $e'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _handleSignOut() async {
    setState(() => _loading = true);
    await SmartTubeChannel.logoutTv();
    FutoAccountSyncService.instance.invalidatePlaylistCache();
    await _refreshStatus();
    if (!mounted) return;
    _refreshFeed();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Conta YouTube OAuth2 desconectada.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SettingsActionTile(
      icon: _loggedIn ? Icons.verified_user_rounded : Icons.tv_rounded,
      title: 'Conta YouTube (OAuth2)',
      subtitle: _loading
          ? 'Verificando sessão...'
          : _loggedIn
              ? 'Conectado — feed, playlists, inscrições e playback ativos'
              : 'Recomendado: login por código (yt.be/activate)',
      trailing: _loading
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : TextButton(
              onPressed: _loggedIn ? _handleSignOut : _handleSignIn,
              child: Text(_loggedIn ? 'Sair' : 'Entrar'),
            ),
    );
  }
}

class _TvLoginDialog extends StatefulWidget {
  const _TvLoginDialog({required this.code});

  final TvDeviceCode code;

  @override
  State<_TvLoginDialog> createState() => _TvLoginDialogState();
}

class _TvLoginDialogState extends State<_TvLoginDialog> {
  Timer? _timer;
  bool _polling = false;
  late int _intervalSec;
  String _statusText = 'Waiting for approval in your browser...';

  @override
  void initState() {
    super.initState();
    _intervalSec = widget.code.intervalSec;
    _schedulePoll();
  }

  void _schedulePoll() {
    _timer?.cancel();
    _timer = Timer(Duration(seconds: _intervalSec), _pollOnce);
  }

  Future<void> _pollOnce() async {
    if (!mounted || _polling) return;
    _polling = true;
    try {
      final status = await SmartTubeChannel.pollTvLogin(widget.code.deviceCode);
      if (!mounted) return;
      switch (status) {
        case 'authorized':
          Navigator.of(context).pop(true);
          return;
        case 'slow_down':
          _intervalSec = (_intervalSec + 2).clamp(2, 15);
          _schedulePoll();
          return;
        case 'pending':
          _schedulePoll();
          return;
        case 'expired':
          setState(() => _statusText = 'Code expired. Cancel and try again.');
          return;
        case 'denied':
          setState(() => _statusText = 'Access denied. Cancel and try again.');
          return;
        default:
          setState(() => _statusText = 'Waiting... ($status)');
          _schedulePoll();
          return;
      }
    } catch (_) {
      if (mounted) _schedulePoll();
    } finally {
      _polling = false;
    }
  }

  Future<void> _openActivationUrl() async {
    final uri = Uri.parse('https://yt.be/activate');
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('SmartTube TV Sign-In'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Abra https://yt.be/activate e digite este código:',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
            ),
            child: SelectableText(
              widget.code.userCode,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    letterSpacing: 2.0,
                  ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: widget.code.userCode));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Code copied!'),
                        duration: Duration(seconds: 2),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  },
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text('Copy code'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _openActivationUrl,
                  icon: const Icon(Icons.open_in_browser, size: 18),
                  label: const Text('Open'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _statusText,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

/// Optional privacy toggle controlling whether KevTube reports watched videos
/// and progress back to the signed-in YouTube OAuth2 account.
class YouTubeHistorySyncTile extends StatefulWidget {
  const YouTubeHistorySyncTile({super.key});

  @override
  State<YouTubeHistorySyncTile> createState() => _YouTubeHistorySyncTileState();
}

class _YouTubeHistorySyncTileState extends State<YouTubeHistorySyncTile> {
  bool _enabled = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final enabled =
        await FutoAccountSyncService.instance.isYoutubeHistorySyncEnabled();
    if (!mounted) return;
    setState(() => _enabled = enabled);
  }

  Future<void> _toggle(bool value) async {
    setState(() => _enabled = value);
    await FutoAccountSyncService.instance.setYoutubeHistorySyncEnabled(value);
  }

  @override
  Widget build(BuildContext context) {
    return SettingsSwitchTile(
      icon: Icons.history_toggle_off_rounded,
      title: 'Sincronizar histórico no YouTube',
      subtitle: 'Informa vídeos assistidos e progresso à sua conta OAuth2',
      value: _enabled,
      onChanged: _toggle,
    );
  }
}
