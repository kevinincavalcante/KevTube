import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/settings/comment_translation_cubit.dart';
import 'package:fluxtube/application/settings/settings_bloc.dart';
import 'package:fluxtube/application/trending/trending_bloc.dart';
import 'package:fluxtube/core/enums.dart';
import 'package:fluxtube/core/services/comment_translation_service.dart';
import 'package:fluxtube/core/services/futo_account_sync_service.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:fluxtube/infrastructure/grayjay/grayjay_channel.dart';
import 'package:fluxtube/infrastructure/smarttube/smarttube_channel.dart';
import 'package:fluxtube/presentation/settings/widgets/settings_components.dart';
import 'package:url_launcher/url_launcher.dart';

List<DropdownMenuItem<String>> _getQualities(S locals) => [
  DropdownMenuItem(value: "144p", child: Text(locals.quality144p)),
  DropdownMenuItem(value: "240p", child: Text(locals.quality240p)),
  DropdownMenuItem(value: "360p", child: Text(locals.quality360p)),
  DropdownMenuItem(value: "480p", child: Text(locals.quality480p)),
  DropdownMenuItem(value: "720p", child: Text(locals.quality720p)),
  DropdownMenuItem(value: "1080p", child: Text(locals.quality1080p)),
  DropdownMenuItem(value: "1440p", child: Text(locals.quality1440p)),
];

List<DropdownMenuItem<YouTubeServices>> _getServices(S locals) {
  final services = <DropdownMenuItem<YouTubeServices>>[];

  // GrayJay (FUTO plugin) + NewPipe are Android-only
  if (Platform.isAndroid) {
    services.add(DropdownMenuItem(
      value: YouTubeServices.grayjay,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('GrayJay (FUTO)'),
          const SizedBox(width: 4),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
            decoration: BoxDecoration(
              color: Colors.green.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(4),
            ),
            child: const Text(
              '★',
              style: TextStyle(fontSize: 10, color: Colors.green),
            ),
          ),
        ],
      ),
    ));

    services.add(DropdownMenuItem(
      value: YouTubeServices.newpipe,
      child: Text(locals.serviceNewPipe),
    ));

    services.add(DropdownMenuItem(
      value: YouTubeServices.smarttube,
      child: const Text('SmartTube'),
    ));
  }

  // Piped and Explode are deliberately absent — see removedYouTubeServices.
  services.add(DropdownMenuItem(
    value: YouTubeServices.invidious,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(locals.serviceInvidious),
        const SizedBox(width: 4),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
          decoration: BoxDecoration(
            color: Colors.orange.withValues(alpha: 0.2),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            locals.serviceLimited,
            style: const TextStyle(fontSize: 10, color: Colors.orange),
          ),
        ),
      ],
    ),
  ));

  return services;
}

List<DropdownMenuItem<String>> _getVideoFitModes(S locals) => [
  DropdownMenuItem(value: "contain", child: Text(locals.videoFitContain)),
  DropdownMenuItem(value: "cover", child: Text(locals.videoFitCover)),
  DropdownMenuItem(value: "fill", child: Text(locals.videoFitFill)),
  DropdownMenuItem(value: "fitWidth", child: Text(locals.videoFitFitWidth)),
  DropdownMenuItem(value: "fitHeight", child: Text(locals.videoFitFitHeight)),
];

List<DropdownMenuItem<int>> _getSkipIntervals(S locals) => [
  DropdownMenuItem(value: 5, child: Text("5 ${locals.seconds}")),
  DropdownMenuItem(value: 10, child: Text("10 ${locals.seconds}")),
  DropdownMenuItem(value: 15, child: Text("15 ${locals.seconds}")),
  DropdownMenuItem(value: 30, child: Text("30 ${locals.seconds}")),
  DropdownMenuItem(value: 60, child: Text("60 ${locals.seconds}")),
];

List<DropdownMenuItem<double>> _getSubtitleSizes(S locals) => [
  DropdownMenuItem(value: 24.0, child: Text(locals.subtitleSizeSmall)),
  DropdownMenuItem(value: 32.0, child: Text(locals.subtitleSizeMedium)),
  DropdownMenuItem(value: 42.0, child: Text(locals.subtitleSizeLarge)),
  DropdownMenuItem(value: 54.0, child: Text(locals.subtitleSizeExtraLarge)),
];

class VideoSettingsSection extends StatelessWidget {
  const VideoSettingsSection({super.key});

  @override
  Widget build(BuildContext context) {
    final locals = S.of(context);
    final scheme = Theme.of(context).colorScheme;

    return BlocBuilder<SettingsBloc, SettingsState>(
      builder: (context, state) {
        return SettingsSectionCard(
          title: locals.video,
          children: [
            SettingsActionTile(
              icon: Icons.hd_outlined,
              title: locals.defaultQuality,
              trailing: DropdownButton(
                value: state.defaultQuality,
                underline: const SizedBox.shrink(),
                dropdownColor: scheme.surfaceContainerHigh,
                items: _getQualities(locals),
                onChanged: (quality) => context.read<SettingsBloc>().add(
                    SettingsEvent.getDefaultQuality(quality: quality.toString())),
              ),
            ),
            SettingsActionTile(
              icon: Icons.network_cell_outlined,
              title: locals.youtubeService,
              trailing: DropdownButton(
                value: YouTubeServices.values.firstWhere((e) => e.name == state.ytService),
                underline: const SizedBox.shrink(),
                dropdownColor: scheme.surfaceContainerHigh,
                items: _getServices(locals),
                onChanged: (service) {
                  if (service == null) return;
                  final oldService = state.ytService;
                  context.read<SettingsBloc>().add(SettingsEvent.setYTService(service: service));

                  // Only fetch instances for services that need them (not GrayJay/NewPipe)
                  if (!service.isOnDevice) {
                    if (service == YouTubeServices.invidious) {
                      context.read<SettingsBloc>().add(SettingsEvent.fetchInvidiousInstances());
                    } else {
                      context.read<SettingsBloc>().add(SettingsEvent.fetchPipedInstances());
                    }
                  }

                  if (oldService != service.name) {
                    final serviceName = switch (service) {
                      YouTubeServices.grayjay => 'GrayJay (FUTO)',
                      YouTubeServices.newpipe => locals.serviceNewPipe,
                      YouTubeServices.smarttube => 'SmartTube (MediaServiceCore)',
                      YouTubeServices.piped => locals.servicePiped,
                      YouTubeServices.invidious => locals.serviceInvidious,
                      YouTubeServices.explode => locals.serviceExplode,
                    };
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('Switched to $serviceName'),
                        duration: const Duration(seconds: 2),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  }
                },
              ),
            ),
            _ProviderNote(
              text: state.ytService == YouTubeServices.grayjay.name
                  ? 'GrayJay (FUTO) runs strictly on-device (no automatic fallback to NewPipe).'
                  : state.ytService == YouTubeServices.smarttube.name
                      ? 'SmartTube resolves playback, comments and live chat on-device; Home, search and your FUTO login feed stay on GrayJay.'
                      : state.ytService == YouTubeServices.newpipe.name
                          ? 'NewPipe extracts on-device anonymously. YouTube sometimes blocks anonymous playback from an IP (LOGIN_REQUIRED); during a block, playback falls back to SmartTube automatically.'
                          : state.ytService == YouTubeServices.invidious.name
                          ? locals.serviceInvidiousNote
                          : locals.serviceRemovedNote,
            ),
            // Primary login: SmartTube TV OAuth2 drives playback, personalized
            // Home feed, playlists, subscriptions and history regardless of
            // which on-device service is selected.
            if (Platform.isAndroid)
              _SmartTubeTvAccountTile(
                profileName: state.currentProfile,
                serviceType: state.ytService,
              ),
            // Optional fallback login: FUTO (GrayJay) cookies act as a
            // complement when TV OAuth2 is signed out or fails.
            if (Platform.isAndroid)
              _GrayJayAccountTile(
                profileName: state.currentProfile,
                serviceType: state.ytService,
              ),
            SettingsActionTile(
              icon: Icons.aspect_ratio_outlined,
              title: locals.videoFit,
              trailing: DropdownButton(
                value: state.videoFitMode,
                underline: const SizedBox.shrink(),
                dropdownColor: scheme.surfaceContainerHigh,
                items: _getVideoFitModes(locals),
                onChanged: (fitMode) {
                  if (fitMode == null) return;
                  context.read<SettingsBloc>().add(SettingsEvent.setVideoFitMode(fitMode: fitMode));
                },
              ),
            ),
            SettingsActionTile(
              icon: Icons.fast_forward_outlined,
              title: locals.skipInterval,
              subtitle: locals.skipIntervalDescription,
              trailing: DropdownButton(
                value: state.skipInterval,
                underline: const SizedBox.shrink(),
                dropdownColor: scheme.surfaceContainerHigh,
                items: _getSkipIntervals(locals),
                onChanged: (interval) {
                  if (interval == null) return;
                  context.read<SettingsBloc>().add(SettingsEvent.setSkipInterval(seconds: interval));
                },
              ),
            ),
            SettingsActionTile(
              icon: Icons.subtitles_outlined,
              title: locals.subtitleSize,
              subtitle: locals.subtitleSizeDescription,
              trailing: DropdownButton(
                value: state.subtitleSize,
                underline: const SizedBox.shrink(),
                dropdownColor: scheme.surfaceContainerHigh,
                items: _getSubtitleSizes(locals),
                onChanged: (size) {
                  if (size == null) return;
                  context.read<SettingsBloc>().add(SettingsEvent.setSubtitleSize(size: size));
                },
              ),
            ),
            SettingsSwitchTile(
              icon: CupertinoIcons.play,
              title: locals.hlsPlayer,
              subtitle: locals.enableHlsPlayerDescription,
              value: state.isHlsPlayer,
              onChanged: (_) => context.read<SettingsBloc>().add(SettingsEvent.toggleHlsPlayer()),
            ),
            SettingsSwitchTile(
              icon: Icons.history,
              title: locals.history,
              subtitle: locals.disableVideoHistory,
              value: !state.isHistoryVisible,
              onChanged: (_) =>
                  context.read<SettingsBloc>().add(SettingsEvent.toggleHistoryVisibility()),
            ),
            SettingsSwitchTile(
              icon: CupertinoIcons.hand_thumbsdown,
              title: locals.retrieveDislikes,
              subtitle: locals.retrieveDislikeCounts,
              value: state.isDislikeVisible,
              onChanged: (_) =>
                  context.read<SettingsBloc>().add(SettingsEvent.toggleDislikeVisibility()),
            ),
            SettingsSwitchTile(
              icon: Icons.picture_in_picture_alt_outlined,
              title: locals.disablePipPlayer,
              value: state.isPipDisabled,
              onChanged: (_) => context.read<SettingsBloc>().add(SettingsEvent.togglePipPlayer()),
            ),
            // Auto PiP - only available on Android
            if (Platform.isAndroid && !state.isPipDisabled)
              SettingsSwitchTile(
                icon: Icons.home_outlined,
                title: locals.autoPip,
                subtitle: locals.autoPipDescription,
                value: state.isAutoPipEnabled,
                onChanged: (_) => context.read<SettingsBloc>().add(SettingsEvent.toggleAutoPip()),
              ),
            // On-device comment translation (ML Kit, Android only)
            if (Platform.isAndroid)
              BlocBuilder<CommentTranslationCubit, bool>(
                builder: (context, enabled) {
                  final strings = commentTranslationStringsFor(
                      Localizations.localeOf(context).languageCode);
                  return SettingsSwitchTile(
                    icon: Icons.translate,
                    title: strings.settingTitle,
                    subtitle: strings.settingDescription,
                    value: enabled,
                    onChanged: (_) =>
                        context.read<CommentTranslationCubit>().toggle(),
                  );
                },
              ),
            SettingsSwitchTile(
              icon: CupertinoIcons.doc_text_search,
              title: locals.searchHistoryEnabled,
              subtitle: locals.searchHistoryEnabledDescription,
              value: state.isSearchHistoryEnabled,
              onChanged: (_) =>
                  context.read<SettingsBloc>().add(SettingsEvent.toggleSearchHistoryEnabled()),
            ),
            if (state.isSearchHistoryEnabled)
              SettingsSwitchTile(
                icon: CupertinoIcons.eye,
                title: locals.showSearchHistory,
                subtitle: locals.showSearchHistoryDescription,
                value: state.isSearchHistoryVisible,
                onChanged: (_) => context
                    .read<SettingsBloc>()
                    .add(SettingsEvent.toggleSearchHistoryVisibility()),
              ),
          ],
        );
      },
    );
  }
}

/// Full-width provider status note under the service picker — collapsed to
/// two lines so it doesn't crowd the settings list, expandable on tap.
class _ProviderNote extends StatefulWidget {
  const _ProviderNote({required this.text});

  final String text;

  @override
  State<_ProviderNote> createState() => _ProviderNoteState();
}

class _ProviderNoteState extends State<_ProviderNote> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: () => setState(() => _expanded = !_expanded),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(CupertinoIcons.info_circle,
                size: 16, color: scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: AnimatedSize(
                duration: const Duration(milliseconds: 200),
                alignment: Alignment.topCenter,
                child: Text(
                  widget.text,
                  maxLines: _expanded ? null : 2,
                  overflow:
                      _expanded ? TextOverflow.visible : TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.35,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GrayJayAccountTile extends StatefulWidget {
  const _GrayJayAccountTile({
    required this.profileName,
    required this.serviceType,
  });

  final String profileName;
  final String serviceType;

  @override
  State<_GrayJayAccountTile> createState() => _GrayJayAccountTileState();
}

class _GrayJayAccountTileState extends State<_GrayJayAccountTile> {
  bool _loading = true;
  bool _loggedIn = false;

  /// The GrayJay engine's login session powers the personalized feed only
  /// where that engine drives the feed: GrayJay and SmartTube. NewPipe and
  /// Invidious are anonymous by design, so signing in there changes nothing
  /// about the feed (and the feed-refresh below is skipped).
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
      title: 'FUTO / GrayJay Login (Fallback opcional)',
      subtitle: _loading
          ? 'Checking session...'
          : _loggedIn
              ? 'Conectado — usado como fallback caso o OAuth2 não esteja ativo'
              : 'Opcional: use a mesma conta Google do login OAuth2 para manter tudo sincronizado',
      trailing: _loading
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : TextButton(
              onPressed: _loggedIn ? _handleSignOut : _handleSignIn,
              child: Text(_loggedIn ? 'Sign out' : 'Sign in'),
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

class _SmartTubeTvAccountTile extends StatefulWidget {
  final String profileName;
  final String serviceType;

  const _SmartTubeTvAccountTile({
    required this.profileName,
    required this.serviceType,
  });

  @override
  State<_SmartTubeTvAccountTile> createState() => _SmartTubeTvAccountTileState();
}

class _SmartTubeTvAccountTileState extends State<_SmartTubeTvAccountTile> {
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
      title: 'YouTube Account (OAuth2)',
      subtitle: _loading
          ? 'Checking session...'
          : _loggedIn
              ? 'Conectado — feed, playlists, inscrições e playback ativos'
              : 'Recomendado: login por código (youtube.com/activate)',
      trailing: _loading
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : TextButton(
              onPressed: _loggedIn ? _handleSignOut : _handleSignIn,
              child: Text(_loggedIn ? 'Sign out' : 'Sign in'),
            ),
    );
  }
}

class _TvLoginDialog extends StatefulWidget {
  final TvDeviceCode code;

  const _TvLoginDialog({required this.code});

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
    final uri = Uri.tryParse(widget.code.verificationUrl);
    if (uri != null) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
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
            'Open ${widget.code.verificationUrl} and enter this code:',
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

