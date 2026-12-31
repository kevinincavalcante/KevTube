import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:fluxtube/core/operations/math_operations.dart';
import 'package:fluxtube/domain/search/models/newpipe/newpipe_search_resp.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:fluxtube/widgets/widgets.dart';
import 'package:go_router/go_router.dart';

/// Content availability badge widget for members-only, paid, or upcoming videos
class ContentAvailabilityBadge extends StatelessWidget {
  const ContentAvailabilityBadge({
    super.key,
    required this.availability,
  });

  final String availability;

  @override
  Widget build(BuildContext context) {
    // Only show badge for restricted content
    if (availability == 'AVAILABLE' || availability == 'UNKNOWN') {
      return const SizedBox.shrink();
    }

    IconData icon;
    Color bgColor;
    String label;

    switch (availability) {
      case 'MEMBERSHIP':
        icon = CupertinoIcons.person_2_fill;
        bgColor = Colors.purple;
        label = 'Members';
        break;
      case 'PAID':
        icon = CupertinoIcons.money_dollar_circle_fill;
        bgColor = Colors.orange;
        label = 'Paid';
        break;
      case 'UPCOMING':
        icon = CupertinoIcons.clock_fill;
        bgColor = Colors.blue;
        label = 'Upcoming';
        break;
      default:
        return const SizedBox.shrink();
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: bgColor.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: Colors.white),
          const SizedBox(width: 4),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 10,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class NewPipeSearchVideoInfoCardWidget extends StatelessWidget {
  const NewPipeSearchVideoInfoCardWidget({
    super.key,
    this.cardInfo,
    this.avatarUrlOverride,
    this.isSubscribed = false,
    this.subscribeRowVisible = true,
    this.onSubscribeTap,
    required this.channelId,
  });

  final String channelId;
  final NewPipeSearchItem? cardInfo;
  final String? avatarUrlOverride;
  final bool isSubscribed;
  final bool subscribeRowVisible;
  final VoidCallback? onSubscribeTap;

  @override
  Widget build(BuildContext context) {
    final locals = S.of(context);
    final bool isLive = cardInfo?.isLive ?? false;
    final int? rawDuration = cardInfo?.duration;
    final bool hasDuration = !isLive && rawDuration != null && rawDuration > 0;
    final String? durationLabel =
        isLive ? locals.live : (hasDuration ? formatDuration(rawDuration) : null);
    final thumbnailUrl = cardInfo?.thumbnailUrl;
    final canOpenChannel = channelId.isNotEmpty && channelId != 'unknown';
    final effectiveAvatarUrl =
        (cardInfo?.uploaderAvatarUrl != null &&
                cardInfo!.uploaderAvatarUrl!.trim().isNotEmpty)
            ? cardInfo!.uploaderAvatarUrl
            : avatarUrlOverride;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (thumbnailUrl != null && thumbnailUrl.isNotEmpty)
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
                        url: thumbnailUrl,
                        fit: BoxFit.cover,
                      ),
                      // Duration / Live badge (bottom right) — never render
                      // "Live" for unknown (-1/null) duration when !isLive.
                      if (durationLabel != null)
                        Positioned(
                          bottom: 8,
                          right: 8,
                          child: Container(
                            decoration: BoxDecoration(
                              color: isLive
                                  ? Theme.of(context).colorScheme.error
                                  : Colors.black.withValues(alpha: 0.8),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2.5),
                            child: Text(
                              durationLabel,
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight:
                                    isLive ? FontWeight.w700 : FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      // Content availability badge (top left)
                      if (cardInfo?.contentAvailability != null)
                        Positioned(
                          top: 8,
                          left: 8,
                          child: ContentAvailabilityBadge(
                            availability: cardInfo!.contentAvailability!,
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
              avatarUrl: subscribeRowVisible ? effectiveAvatarUrl : null,
              isVerified: cardInfo?.uploaderVerified == true,
              views: cardInfo?.viewCount ?? -1,
              uploadedDate: cardInfo?.uploadDate ?? locals.noUploadDate,
              channelId: canOpenChannel ? channelId : null,
              videoId: cardInfo?.videoId,
              onChannelTap: !canOpenChannel
                  ? null
                  : () => context.goNamed(
                        'channel',
                        pathParameters: {'channelId': channelId},
                        queryParameters: {
                          'avatarUrl': effectiveAvatarUrl,
                        },
                      ),
            ),
          ),
        ],
      ),
    );
  }
}
