import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/application.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/widgets/thumbnail_image.dart';
import 'package:fluxtube/core/player/global_player_controller.dart';
import 'package:fluxtube/core/services/futo_account_sync_service.dart';
import 'package:fluxtube/domain/subscribes/models/subscribe.dart';
import 'package:fluxtube/domain/watch/models/basic_info.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_collaborator.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_watch_resp.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:fluxtube/widgets/common_video_description_widget.dart';
import 'package:go_router/go_router.dart';

class NewPipeChannelInfoSection extends StatelessWidget {
  const NewPipeChannelInfoSection({
    super.key,
    required this.watchInfo,
    required this.locals,
    required this.state,
    this.fallbackInfo,
    this.inline = false,
  });

  final NewPipeWatchResp watchInfo;
  final S locals;
  final WatchState state;

  /// Tap-time details (channel name/avatar/id/verified) known before the
  /// watch payload arrives, so the channel row can render while the stream
  /// is still resolving on a cold start and as a safety fallback if the
  /// watch response omits owner fields (e.g. collaborator videos).
  final VideoBasicInfo? fallbackInfo;

  /// When true, renders only the compact avatar (single or dual for collabs)
  /// + Subscribe pill so it can sit inline inside the horizontal action bar.
  final bool inline;

  @override
  Widget build(BuildContext context) {
    return Visibility(
      visible: !state.isTapComments,
      child: BlocBuilder<SubscribeBloc, SubscribeState>(
        builder: (context, subscribeState) {
          final collabs = watchInfo.collaborators ?? const [];
          final primaryCollab = collabs.isNotEmpty ? collabs.first : null;
          final secondaryCollab = collabs.length > 1 ? collabs[1] : null;
          final fallback = fallbackInfo;

          final channelId = _nonEmpty(primaryCollab?.id) ??
              _extractChannelId(watchInfo.uploaderUrl) ??
              _nonEmpty(fallback?.channelId);
          if (channelId == null) return const SizedBox();

          final bool isSubscribed =
              _isChannelSubscribed(subscribeState, channelId);
          final channelName = _nonEmpty(primaryCollab?.name) ??
              _nonEmpty(watchInfo.uploaderName) ??
              _nonEmpty(fallback?.channelName);
          final avatarUrl = _nonEmpty(primaryCollab?.avatarUrl) ??
              _nonEmpty(watchInfo.uploaderAvatarUrl) ??
              _nonEmpty(fallback?.channelThumbnailUrl);
          // Use OR instead of `??` so an explicit `false` from SmartTube
          // doesn't wipe out a `true` verified badge carried in from the feed.
          final isVerified = (primaryCollab?.verified ?? false) ||
              (watchInfo.uploaderVerified == true) ||
              (fallback?.uploaderVerified == true);

          void onChannelTap() {
            if (collabs.length > 1) {
              _showCollaboratorsSheet(context, collabs);
              return;
            }
            _openChannel(context, channelId, avatarUrl);
          }

          void onSubTap() => _toggleSubscribe(
                context: context,
                channelId: channelId,
                channelName: channelName ?? locals.noUploaderName,
                avatarUrl: avatarUrl,
                isVerified: isVerified,
                isSubscribed: isSubscribed,
              );

          if (inline) {
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                GestureDetector(
                  onTap: onChannelTap,
                  child: _buildInlineAvatar(
                    context: context,
                    primaryUrl: avatarUrl,
                    secondaryUrl: secondaryCollab?.avatarUrl,
                    fallbackLabel: channelName ?? '',
                    extraCount: collabs.length > 1 ? collabs.length - 1 : 0,
                  ),
                ),
                const SizedBox(width: 8),
                SubscribePillButton(
                  subscribed: isSubscribed,
                  onTap: onSubTap,
                ),
              ],
            );
          }

          return GestureDetector(
            onTap: onChannelTap,
            child: SubscribeRowWidget(
              radius: 20,
              subscribed: isSubscribed,
              uploaderUrl: avatarUrl,
              secondaryAvatarUrl: secondaryCollab?.avatarUrl,
              extraChannelCount: collabs.length > 1 ? collabs.length - 1 : 0,
              subcount: watchInfo.uploaderSubscriberCount?.toString(),
              uploader: channelName ?? locals.noUploaderName,
              isVerified: isVerified,
              onSubscribeTap: onSubTap,
            ),
          );
        },
      ),
    );
  }

  Widget _buildInlineAvatar({
    required BuildContext context,
    required String? primaryUrl,
    required String? secondaryUrl,
    required String fallbackLabel,
    required int extraCount,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    const diameter = 34.0;
    final hasDual = secondaryUrl != null && secondaryUrl.trim().isNotEmpty;

    Widget circle(String? raw, double size, String label, {bool ring = false}) {
      final normalized =
          raw != null && raw.trim().isNotEmpty ? normalizeImageUrl(raw.trim()) : '';
      final fallback = Container(
        width: size,
        height: size,
        color: scheme.surfaceContainerHigh,
        alignment: Alignment.center,
        child: Text(
          label.isNotEmpty ? label.characters.first.toUpperCase() : '?',
          style: theme.textTheme.labelMedium?.copyWith(
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
      return Container(
        width: size,
        height: size,
        decoration: ring
            ? BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: theme.scaffoldBackgroundColor,
                  width: 1.5,
                ),
              )
            : null,
        child: ClipOval(
          child: normalized.isNotEmpty
              ? CachedNetworkImage(
                  imageUrl: normalized,
                  width: size,
                  height: size,
                  fit: BoxFit.cover,
                  placeholder: (_, __) => fallback,
                  errorWidget: (_, __, ___) => fallback,
                )
              : fallback,
        ),
      );
    }

    if (!hasDual) {
      return circle(primaryUrl, diameter, fallbackLabel);
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: diameter * 1.55,
          height: diameter,
          child: Stack(
            alignment: Alignment.centerLeft,
            children: [
              Positioned(
                left: diameter * 0.55,
                child: circle(secondaryUrl, diameter * 0.9, '+', ring: true),
              ),
              Positioned(
                left: 0,
                child: circle(primaryUrl, diameter * 0.9, fallbackLabel,
                    ring: true),
              ),
            ],
          ),
        ),
        if (extraCount > 0) ...[
          const SizedBox(width: 4),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHigh,
              borderRadius: AppRadius.borderFull,
            ),
            child: Text(
              '+$extraCount',
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w700,
                fontSize: 10.5,
              ),
            ),
          ),
        ],
      ],
    );
  }

  void _openChannel(
    BuildContext context,
    String channelId,
    String? avatarUrl,
  ) {
    final settingsState = context.read<SettingsBloc>().state;
    if (!settingsState.isPipDisabled) {
      GlobalPlayerController().enterPipMode();
      BlocProvider.of<WatchBloc>(context).add(WatchEvent.togglePip(value: true));
    }
    context.pushNamed(
      'channel',
      pathParameters: {'channelId': channelId},
      queryParameters: {
        if (avatarUrl != null && avatarUrl.isNotEmpty) 'avatarUrl': avatarUrl,
      },
    );
  }

  void _toggleSubscribe({
    required BuildContext context,
    required String channelId,
    required String channelName,
    required String? avatarUrl,
    required bool isVerified,
    required bool isSubscribed,
  }) {
    final ytService = context.read<SettingsBloc>().state.ytService;
    if (isSubscribed) {
      BlocProvider.of<SubscribeBloc>(context)
          .add(SubscribeEvent.deleteSubscribeInfo(id: channelId));
    } else {
      BlocProvider.of<SubscribeBloc>(context).add(
        SubscribeEvent.addSubscribe(
          channelInfo: Subscribe(
            id: channelId,
            channelName: channelName,
            isVerified: isVerified,
            avatarUrl: avatarUrl,
          ),
        ),
      );
    }
    FutoAccountSyncService.instance.syncSubscribeChannel(
      channelId: channelId,
      subscribe: !isSubscribed,
      ytService: ytService,
    );
  }

  void _showCollaboratorsSheet(
    BuildContext context,
    List<NewPipeCollaborator> collabs,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: scheme.surfaceContainerLow,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.lg,
          ),
          child: BlocBuilder<SubscribeBloc, SubscribeState>(
            builder: (ctx, subscribeState) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: AppSpacing.lg),
                    decoration: BoxDecoration(
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Text(
                  'Colaboradores',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                AppSpacing.height12,
                for (final collab in collabs)
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.md),
                    child: GestureDetector(
                      onTap: collab.id.isEmpty
                          ? null
                          : () {
                              Navigator.pop(sheetContext);
                              _openChannel(context, collab.id, collab.avatarUrl);
                            },
                      child: SubscribeRowWidget(
                        radius: 22,
                        uploader: collab.name,
                        uploaderUrl: collab.avatarUrl,
                        subtitleText: collab.subtitle,
                        isVerified: collab.verified,
                        subscribed: collab.id.isNotEmpty &&
                            _isChannelSubscribed(subscribeState, collab.id),
                        onSubscribeTap: collab.id.isEmpty
                            ? null
                            : () => _toggleSubscribe(
                                  context: context,
                                  channelId: collab.id,
                                  channelName: collab.name,
                                  avatarUrl: collab.avatarUrl,
                                  isVerified: collab.verified,
                                  isSubscribed: _isChannelSubscribed(
                                    subscribeState,
                                    collab.id,
                                  ),
                                ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  bool _isChannelSubscribed(SubscribeState subscribeState, String channelId) =>
      subscribeState.channelInfo?.id == channelId ||
      subscribeState.subscribedChannels.any((c) => c.id == channelId) ||
      FutoAccountSyncService.instance.isChannelSubscribedRemote(channelId);

  String? _nonEmpty(String? value) {
    final trimmed = value?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  String? _extractChannelId(String? uploaderUrl) {
    if (uploaderUrl == null) return null;
    final uri = Uri.tryParse(uploaderUrl);
    if (uri != null && uri.pathSegments.isNotEmpty) {
      final channelIndex = uri.pathSegments.indexOf('channel');
      if (channelIndex != -1 && channelIndex + 1 < uri.pathSegments.length) {
        return uri.pathSegments[channelIndex + 1];
      }
    }
    return null;
  }
}
