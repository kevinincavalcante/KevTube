import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart'
    show
        Colors,
        FontWeight,
        Icon,
        Icons,
        Text,
        TextOverflow,
        TextStyle,
        Theme;
import 'package:fluxtube/core/operations/math_operations.dart';
import 'package:fluxtube/domain/trending/models/newpipe/newpipe_trending_resp.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:fluxtube/widgets/widgets.dart';
import 'package:go_router/go_router.dart';

class NewPipeTrendingVideoInfoCardWidget extends StatelessWidget {
  const NewPipeTrendingVideoInfoCardWidget({
    super.key,
    this.cardInfo,
    this.avatarUrlOverride,
    this.isSubscribed = false,
    this.subscribeRowVisible = true,
    this.onSubscribeTap,
    required this.channelId,
  });

  final String channelId;
  final NewPipeTrendingResp? cardInfo;
  final String? avatarUrlOverride;
  final bool isSubscribed;
  final bool subscribeRowVisible;
  final VoidCallback? onSubscribeTap;

  @override
  Widget build(BuildContext context) {
    final locals = S.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bool isMix = cardInfo?.type == 'MIX';
    final bool isPlaylist = isMix || cardInfo?.type == 'PLAYLIST';
    final bool isLive = !isPlaylist && (cardInfo?.isLive ?? false);
    final int? rawDuration = cardInfo?.duration;
    final bool hasDuration =
        !isPlaylist && !isLive && rawDuration != null && rawDuration > 0;
    final String? duration =
        isLive ? locals.live : (hasDuration ? formatDuration(rawDuration) : null);
    final String subtitle = [
      if ((cardInfo?.uploaderName ?? '').trim().isNotEmpty)
        cardInfo!.uploaderName!.trim(),
      'Playlist',
    ].join(' • ');

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (cardInfo?.thumbnailUrl != null &&
              cardInfo!.thumbnailUrl!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 9),
              child: Column(
                children: [
                  if (isPlaylist)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: Container(
                        height: 5,
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest
                              .withValues(alpha: 0.7),
                          borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(8),
                          ),
                        ),
                      ),
                    ),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: AspectRatio(
                      aspectRatio: 16 / 9,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ThumbnailImage(
                            url: cardInfo!.thumbnailUrl!,
                            fit: BoxFit.cover,
                          ),
                          if (isPlaylist)
                            Positioned(
                              bottom: 8,
                              right: 8,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.8),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 7, vertical: 3),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      isMix
                                          ? Icons.sensors_rounded
                                          : Icons.playlist_play_rounded,
                                      color: Colors.white,
                                      size: 13,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      isMix ? 'Mix' : 'Playlist',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          else if (duration != null)
                            Positioned(
                              bottom: 8,
                              right: 8,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: isLive
                                      ? scheme.error
                                      : Colors.black.withValues(alpha: 0.8),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 2.5),
                                child: Text(
                                  duration,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: isLive
                                        ? FontWeight.w700
                                        : FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: isPlaylist
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        cardInfo?.name ?? locals.noVideoTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 12,
                          height: 1.25,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  )
                : CompactVideoMetaRow(
                    title: cardInfo?.name ?? locals.noVideoTitle,
                    channelName:
                        subscribeRowVisible ? cardInfo?.uploaderName : null,
                    avatarUrl: (cardInfo?.uploaderAvatarUrl != null &&
                            cardInfo!.uploaderAvatarUrl!.trim().isNotEmpty)
                        ? cardInfo!.uploaderAvatarUrl
                        : avatarUrlOverride,
                    isVerified: cardInfo?.uploaderVerified == true,
                    views: cardInfo?.viewCount ?? 0,
                    uploadedDate: cardInfo?.uploadDate ?? locals.noUploadDate,
                    channelId: (channelId.isNotEmpty && channelId != 'unknown')
                        ? channelId
                        : null,
                    videoId: cardInfo?.videoId,
                    onChannelTap: !subscribeRowVisible
                        ? null
                        : () => context.goNamed(
                              'channel',
                              pathParameters: {'channelId': channelId},
                              queryParameters: {
                                'avatarUrl': cardInfo?.uploaderAvatarUrl,
                              },
                            ),
                  ),
          ),
        ],
      ),
    );
  }
}
