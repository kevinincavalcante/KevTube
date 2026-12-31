import 'package:flutter/material.dart';
import 'package:fluxtube/widgets/thumbnail_image.dart';
import 'package:fluxtube/core/animations/animations.dart';
import 'package:fluxtube/core/colors.dart';
import 'package:fluxtube/core/kev_theme.dart';
import 'package:fluxtube/core/operations/math_operations.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:go_router/go_router.dart';
import 'common_video_description_widget.dart';

String? _videoIdFromUrl(String? url) {
  if (url == null || url.trim().isEmpty) return null;
  final uri = Uri.tryParse(url);
  if (uri == null) return null;
  return uri.queryParameters['v'] ?? uri.pathSegments.lastOrNull;
}

/// Compact, minimalist video card widget for home, trending, and search screens.
class HomeVideoInfoCardWidget extends StatelessWidget {
  const HomeVideoInfoCardWidget({
    super.key,
    this.cardInfo,
    this.isSubscribed = false,
    this.subscribeRowVisible = true,
    this.onSubscribeTap,
    this.onTap,
    this.isLive = false,
    required this.channelId,
    this.index = 0,
  });

  final String channelId;
  final dynamic cardInfo;
  final bool isSubscribed;
  final bool subscribeRowVisible;
  final VoidCallback? onSubscribeTap;
  final VoidCallback? onTap;
  final bool isLive;
  final int index;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final locals = S.of(context);
    final int? rawDuration = cardInfo?.duration;
    final bool hasDuration = !isLive && rawDuration != null && rawDuration > 0;
    final String? duration =
        isLive ? locals.live : (hasDuration ? formatDuration(rawDuration) : null);

    return AnimatedListItem(
      index: index,
      child: ScaleTap(
        scaleDown: 0.985,
        enableHaptic: false,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 16:9 thumbnail
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (cardInfo?.thumbnail != null)
                        ThumbnailImage(url: cardInfo!.thumbnail!)
                      else
                        ColoredBox(
                          color: isDark
                              ? KevTheme.surfaceElevated
                              : AppColors.surfaceVariant,
                        ),
                      if (duration != null)
                        Positioned(
                          bottom: 8,
                          right: 8,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2.5,
                            ),
                            decoration: BoxDecoration(
                              color: isLive
                                  ? KevTheme.accent
                                  : Colors.black.withValues(alpha: 0.8),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              duration,
                              style: TextStyle(
                                color: kWhiteColor,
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
              const SizedBox(height: 9),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: CompactVideoMetaRow(
                  title: cardInfo?.title ?? locals.noVideoTitle,
                  channelName: cardInfo?.uploaderName ?? locals.noUploaderName,
                  avatarUrl: cardInfo?.uploaderAvatar,
                  isVerified: cardInfo?.uploaderVerified == true,
                  views: cardInfo?.views ?? 0,
                  uploadedDate: cardInfo?.uploadedDate ?? locals.noUploadDate,
                  channelId: (channelId.isEmpty || channelId == 'unknown')
                      ? null
                      : channelId,
                  videoId: _videoIdFromUrl(cardInfo?.url as String?),
                  onChannelTap: (channelId.isEmpty || channelId == 'unknown')
                      ? null
                      : () => context.goNamed(
                            'channel',
                            pathParameters: {'channelId': channelId},
                            queryParameters: {
                              'avatarUrl': cardInfo?.uploaderAvatar
                            },
                          ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
