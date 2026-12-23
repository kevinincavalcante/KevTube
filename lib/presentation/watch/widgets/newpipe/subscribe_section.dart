import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/application.dart';
import 'package:fluxtube/core/player/global_player_controller.dart';
import 'package:fluxtube/core/services/futo_account_sync_service.dart';
import 'package:fluxtube/domain/subscribes/models/subscribe.dart';
import 'package:fluxtube/domain/watch/models/basic_info.dart';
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
  });

  final NewPipeWatchResp watchInfo;
  final S locals;
  final WatchState state;

  /// Tap-time details (channel name/avatar/id/verified) known before the
  /// watch payload arrives, so the channel row can render while the stream
  /// is still resolving on a cold start instead of showing a skeleton.
  final VideoBasicInfo? fallbackInfo;

  @override
  Widget build(BuildContext context) {
    return Visibility(
      visible: !state.isTapComments,
      child: BlocBuilder<SubscribeBloc, SubscribeState>(
        builder: (context, subscribeState) {
          final fallback = fallbackInfo;
          final fallbackChannelId = fallback?.channelId;
          final String? channelId =
              _extractChannelId(watchInfo.uploaderUrl) ??
                  (fallbackChannelId != null && fallbackChannelId.isNotEmpty
                      ? fallbackChannelId
                      : null);
          if (channelId == null) return const SizedBox();

          final bool isSubscribed = subscribeState.channelInfo?.id == channelId ||
              subscribeState.subscribedChannels.any((c) => c.id == channelId) ||
              FutoAccountSyncService.instance
                  .isChannelSubscribedRemote(channelId);
          final channelName =
              watchInfo.uploaderName ?? fallback?.channelName;
          final avatarUrl =
              watchInfo.uploaderAvatarUrl ?? fallback?.channelThumbnailUrl;
          final isVerified =
              watchInfo.uploaderVerified ?? fallback?.uploaderVerified ?? false;

          return GestureDetector(
            onTap: () {
              // Enable PiP mode when navigating away from watch screen
              final settingsState = context.read<SettingsBloc>().state;
              if (!settingsState.isPipDisabled) {
                GlobalPlayerController().enterPipMode();
                BlocProvider.of<WatchBloc>(context)
                    .add(WatchEvent.togglePip(value: true));
              }
              context.pushNamed('channel', pathParameters: {
                'channelId': channelId,
              }, queryParameters: {
                'avatarUrl': avatarUrl,
              });
            },
            child: SubscribeRowWidget(
              subscribed: isSubscribed,
              uploaderUrl: avatarUrl,
              subcount: watchInfo.uploaderSubscriberCount?.toString(),
              uploader: channelName ?? locals.noUploaderName,
              isVerified: isVerified,
              onSubscribeTap: () {
                final ytService = context.read<SettingsBloc>().state.ytService;
                if (isSubscribed) {
                  BlocProvider.of<SubscribeBloc>(context)
                      .add(SubscribeEvent.deleteSubscribeInfo(id: channelId));
                } else {
                  BlocProvider.of<SubscribeBloc>(context).add(
                      SubscribeEvent.addSubscribe(
                          channelInfo: Subscribe(
                              id: channelId,
                              channelName:
                                  channelName ?? locals.noUploaderName,
                              isVerified: isVerified,
                              avatarUrl: avatarUrl)));
                }
                // Mirror Subscribe/Unsubscribe to the signed-in FUTO YouTube account.
                FutoAccountSyncService.instance.syncSubscribeChannel(
                  channelId: channelId,
                  subscribe: !isSubscribed,
                  ytService: ytService,
                );
              },
            ),
          );
        },
      ),
    );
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
