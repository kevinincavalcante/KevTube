import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show Colors, Theme;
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
    final scheme = Theme.of(context).colorScheme;
    final bool isLive = cardInfo?.isLive ?? false;
    final int? rawDuration = cardInfo?.duration;
    final bool hasDuration = !isLive && rawDuration != null && rawDuration > 0;
    final String? duration =
        isLive ? locals.live : (hasDuration ? formatDuration(rawDuration) : null);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (cardInfo?.thumbnailUrl != null &&
              cardInfo!.thumbnailUrl!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 9),
              child: ClipRRect(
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
                      if (duration != null)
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
                                fontWeight:
                                    isLive ? FontWeight.w700 : FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: CompactVideoMetaRow(
              title: cardInfo?.name ?? locals.noVideoTitle,
              channelName: subscribeRowVisible ? cardInfo?.uploaderName : null,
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
