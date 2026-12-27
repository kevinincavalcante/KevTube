import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show Colors, Theme;
import 'package:fluxtube/core/constants.dart';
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
      padding: const EdgeInsets.only(top: 5, left: 20, right: 20, bottom: 10),
      child: Column(
        children: [
          // Same fix as the search card: DecorationImage.onError could not
          // replace a failed thumbnail, leaving a 230dp empty rectangle in
          // the trending list. Only reserve the box when there is a URL,
          // and let ThumbnailImage show its placeholder/icon on errors.
          if (cardInfo?.thumbnailUrl != null &&
              cardInfo!.thumbnailUrl!.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              width: double.infinity,
              height: 230,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ThumbnailImage(
                      url: cardInfo!.thumbnailUrl!,
                      fit: BoxFit.cover,
                      width: double.infinity,
                      height: 230,
                    ),
                    if (duration != null)
                      Align(
                        alignment: const Alignment(0.85, 0.85),
                        child: Container(
                          color: isLive ? scheme.error : Colors.black87,
                          padding: const EdgeInsets.only(right: 5, left: 5),
                          child: Text(
                            duration,
                            style: const TextStyle(color: Colors.white),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(right: 12, left: 12),
            child: Column(
              children: [
                // * caption row
                CaptionRowWidget(
                  caption: cardInfo?.name ?? locals.noVideoTitle,
                ),

                kHeightBox5,

                // * views row
                ViewRowWidget(
                  views: cardInfo?.viewCount ?? 0,
                  uploadedDate: cardInfo?.uploadDate ?? locals.noUploadDate,
                ),

                kHeightBox10,

                // * channel info row
                subscribeRowVisible
                    ? GestureDetector(
                        onTap: () =>
                            context.goNamed('channel', pathParameters: {
                          'channelId': channelId
                        }, queryParameters: {
                          'avatarUrl': cardInfo?.uploaderAvatarUrl,
                        }),
                        child: SubscribeRowWidget(
                          uploaderUrl: (cardInfo?.uploaderAvatarUrl != null &&
                                  cardInfo!.uploaderAvatarUrl!.trim().isNotEmpty)
                              ? cardInfo!.uploaderAvatarUrl
                              : avatarUrlOverride,
                          uploader: cardInfo?.uploaderName ?? locals.noUploaderName,
                          isVerified: cardInfo?.uploaderVerified,
                          subscribed: isSubscribed,
                          onSubscribeTap: onSubscribeTap,
                        ),
                      )
                    : const SizedBox(),
              ],
            ),
          )
        ],
      ),
    );
  }
}
