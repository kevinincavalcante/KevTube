import 'package:flutter/material.dart';
import 'package:fluxtube/widgets/thumbnail_image.dart';
import 'package:fluxtube/core/animations/animations.dart';
import 'package:fluxtube/core/colors.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/kev_theme.dart';
import 'package:fluxtube/core/operations/math_operations.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:go_router/go_router.dart';
import 'common_video_description_widget.dart';

/// Video card widget for home, trending, and search screens.
/// Uses elevation-by-contrast (`KevTheme.surface` + subtle 1px hairline border)
/// instead of heavy shadows or blur for smooth scrolling and visual cohesion
/// with KEVTUNE.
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
    final isLiveVideo = isLive;

    return AnimatedListItem(
      index: index,
      child: ScaleTap(
        scaleDown: 0.98,
        enableHaptic: false,
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.only(
            top: AppSpacing.xs,
            left: AppSpacing.lg,
            right: AppSpacing.lg,
            bottom: AppSpacing.md,
          ),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: isDark
                ? KevTheme.surface
                : theme.colorScheme.surfaceContainerLow,
            borderRadius: KevTheme.borderCard,
            border: Border.all(
              color: isDark
                  ? KevTheme.borderSubtle
                  : Colors.black.withValues(alpha: 0.06),
              width: 1,
            ),
          ),
          child: Column(
            children: [
              // Thumbnail container
              Container(
                width: double.infinity,
                height: 204,
                color: isDark
                    ? KevTheme.surfaceElevated
                    : AppColors.surfaceVariant,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // Thumbnail image
                    if (cardInfo?.thumbnail != null)
                      ThumbnailImage(url: cardInfo!.thumbnail!),

                    // Duration badge
                    if (duration != null)
                      Positioned(
                        bottom: AppSpacing.sm,
                        right: AppSpacing.sm,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: isLiveVideo
                                ? KevTheme.accent
                                : Colors.black.withValues(alpha: 0.78),
                            borderRadius: AppRadius.borderFull,
                          ),
                          child: Text(
                            duration,
                            style: TextStyle(
                              color: kWhiteColor,
                              fontSize: 11,
                              fontWeight:
                                  isLiveVideo ? FontWeight.w700 : FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),

              // Video info section
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  AppSpacing.sm + 2,
                  AppSpacing.md,
                  AppSpacing.md,
                ),
                child: Column(
                  children: [
                    // Title
                    CaptionRowWidget(
                      caption: cardInfo?.title ?? locals.noVideoTitle,
                    ),

                    AppSpacing.height4,

                    // Views and date
                    ViewRowWidget(
                      views: cardInfo?.views ?? 0,
                      uploadedDate:
                          cardInfo?.uploadedDate ?? locals.noUploadDate,
                    ),

                    AppSpacing.height8,

                    // Channel info row
                    if (subscribeRowVisible)
                      ScaleTap(
                        onTap: () => context.goNamed(
                          'channel',
                          pathParameters: {'channelId': channelId},
                          queryParameters: {
                            'avatarUrl': cardInfo?.uploaderAvatar
                          },
                        ),
                        enableHaptic: false,
                        child: SubscribeRowWidget(
                          uploaderUrl: cardInfo?.uploaderAvatar ?? '',
                          uploader:
                              cardInfo?.uploaderName ?? locals.noUploaderName,
                          isVerified: cardInfo.uploaderVerified,
                          subscribed: isSubscribed,
                          onSubscribeTap: onSubscribeTap,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
