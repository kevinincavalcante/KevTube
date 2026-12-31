import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/application.dart';
import 'package:fluxtube/core/enums.dart';
import 'package:fluxtube/core/services/futo_account_sync_service.dart';
import 'package:fluxtube/domain/search/models/newpipe/newpipe_search_resp.dart';
import 'package:fluxtube/domain/subscribes/models/subscribe.dart';
import 'package:fluxtube/domain/watch/models/basic_info.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:fluxtube/presentation/search/widgets/newpipe/home_video_info_card_widget.dart';
import 'package:fluxtube/widgets/shimmers/shimmer_home_video_card.dart';
import 'package:go_router/go_router.dart';

/// Personalized home feed (long-form videos only; Shorts live in their dock tab
/// and in search results).
class PersonalizedFeedSection extends StatefulWidget {
  const PersonalizedFeedSection({
    super.key,
    required this.trendingState,
    required this.locals,
    required this.settingsState,
    this.header,
  });

  final TrendingState trendingState;
  final S locals;
  final SettingsState settingsState;
  final Widget? header;

  @override
  State<PersonalizedFeedSection> createState() =>
      _PersonalizedFeedSectionState();
}

class _PersonalizedFeedSectionState extends State<PersonalizedFeedSection> {
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _syncRemoteSubscriptions();
  }

  Future<void> _syncRemoteSubscriptions() async {
    final before = FutoAccountSyncService.instance
        .refreshSubscribedChannelIds(ytService: widget.settingsState.ytService);
    final ids = await before;
    if (!mounted || ids.isEmpty) return;
    setState(() {});
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _dispatchLoadMore(BuildContext context) {
    BlocProvider.of<TrendingBloc>(context).add(
      TrendingEvent.loadMorePersonalizedFeed(
        profileName: widget.settingsState.currentProfile,
        serviceType: widget.settingsState.ytService,
      ),
    );
  }

  void _onScroll() {
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent * 0.8) {
      // Load more when 80% scrolled (earlier trigger)
      if (!widget.trendingState.isLoadingMorePersonalizedFeed &&
          widget.trendingState.hasMorePersonalizedContent) {
        _dispatchLoadMore(context);
      }
    }
  }

  /// A short first page (hero + ~5 cards) may fit entirely inside the
  /// viewport: maxScrollExtent stays 0, the scroll listener never gets a
  /// meaningful pixels value at the 80% threshold, and the feed looks
  /// stuck. Ask for the next page once the list is known to be non-scrollable.
  void _maybeLoadMoreIfNotScrollable() {
    if (!widget.trendingState.hasMorePersonalizedContent ||
        widget.trendingState.isLoadingMorePersonalizedFeed) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      if (position.pixels >= position.maxScrollExtent * 0.8) {
        _dispatchLoadMore(context);
      }
    });
  }

  void _openVideo(
      BuildContext context, String videoId, String channelId, dynamic video) {
    // Set video basic details for watch screen
    context.read<WatchBloc>().add(
          WatchEvent.setSelectedVideoBasicDetails(
            details: VideoBasicInfo(
              id: videoId,
              title: video.name,
              thumbnailUrl: video.thumbnailUrl,
              channelName: video.uploaderName,
              channelThumbnailUrl: video.uploaderAvatarUrl,
              channelId: channelId,
              uploaderVerified: video.uploaderVerified ?? false,
            ),
          ),
        );

    // Track video watch
    context.read<SavedBloc>().add(SavedEvent.trackVideoWatch(videoId: videoId));

    // The watch route requires a non-empty channelId segment. Items whose
    // source carries no channel (SmartTube TV hero items) would navigate
    // to /watch/<id> and die with a GoException "no routes" page; land on
    // a placeholder segment instead (subscribe state just reads as
    // not-subscribed for that one video).
    context.goNamed('watch', pathParameters: {
      'videoId': videoId,
      'channelId': channelId.isEmpty ? 'unknown' : channelId,
    });
  }

  @override
  Widget build(BuildContext context) {
    // Show shimmer while loading
    if (widget.trendingState.fetchPersonalizedFeedStatus == ApiStatus.loading) {
      return ListView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: 3,
        itemBuilder: (context, index) => const ShimmerHomeVideoInfoCard(),
      );
    }

    final items =
        widget.trendingState.personalizedFeedResult.cast<NewPipeSearchItem>();

    // Only show empty state if loaded and actually empty
    if (items.isEmpty &&
        widget.trendingState.fetchPersonalizedFeedStatus == ApiStatus.loaded) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20.0),
          child: Text(
            S.of(context).noVideosAvailable,
            style: Theme.of(context).textTheme.bodyLarge,
          ),
        ),
      );
    }

    // Show shimmer if still in initial state
    if (items.isEmpty) {
      return ListView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: 3,
        itemBuilder: (context, index) => const ShimmerHomeVideoInfoCard(),
      );
    }

    // Keep the Home feed strictly long-form and playable: Shorts live in their
    // dock tab, and members-only / paid videos can't be played directly.
    final videos = items
        .where((item) =>
            item.isShort != true &&
            !(item.url?.contains('/shorts/') ?? false) &&
            item.contentAvailability != 'MEMBERSHIP' &&
            item.contentAvailability != 'PAID')
        .toList();

    final shimmerRows =
        widget.trendingState.isLoadingMorePersonalizedFeed ? 2 : 0;

    _maybeLoadMoreIfNotScrollable();

    return CustomScrollView(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        if (widget.header != null)
          SliverToBoxAdapter(child: widget.header!),
        SliverPadding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          sliver: SliverList.separated(
            separatorBuilder: (_, __) => const SizedBox(height: 16),
            itemCount: videos.length + shimmerRows,
            itemBuilder: (context, index) {
              final contentIndex = index;

              // Shimmer loading cards at the end
              if (contentIndex >= videos.length) {
                return const ShimmerHomeVideoInfoCard();
              }

              final video = videos[contentIndex];
              final videoId = video.videoId ??
                  video.url?.split('v=').last.split('&').first ??
                  '';
              final channelId = video.uploaderUrl?.split('/').last ?? '';

              // Only a missing video id is fatal. TV hero/regular items can carry
              // no channelId (the engine omits uploaderUrl for those); dropping
              // them here silently shortened the page. `_openVideo` substitutes a
              // placeholder segment for the watch route instead.
              if (videoId.isEmpty) {
                return const SizedBox.shrink();
              }

              return BlocBuilder<SubscribeBloc, SubscribeState>(
                buildWhen: (p, c) =>
                    !identical(p.subscribedChannels, c.subscribedChannels),
                builder: (context, subscribeState) {
                  final matchedSub = channelId.isEmpty
                      ? null
                      : subscribeState.subscribedChannels
                          .where((channel) => channel.id == channelId)
                          .firstOrNull;
                  final isSubscribed = matchedSub != null ||
                      (channelId.isNotEmpty &&
                          FutoAccountSyncService.instance
                              .isChannelSubscribedRemote(channelId));

                  return GestureDetector(
                    key: ValueKey('personalized_$videoId'),
                    onTap: () => _openVideo(context, videoId, channelId, video),
                    child: NewPipeSearchVideoInfoCardWidget(
                      channelId: channelId.isEmpty ? 'unknown' : channelId,
                      cardInfo: video,
                      avatarUrlOverride: matchedSub?.avatarUrl,
                      isSubscribed: isSubscribed,
                      subscribeRowVisible: channelId.isNotEmpty ||
                          (video.uploaderName ?? '').trim().isNotEmpty,
                      onSubscribeTap: () {
                        // No channel id on the card (TV Home tiles without a menu):
                        // nothing to subscribe to, the button is hidden anyway.
                        if (channelId.isEmpty || channelId == 'unknown') return;
                        if (isSubscribed) {
                          context.read<SubscribeBloc>().add(
                                SubscribeEvent.deleteSubscribeInfo(
                                    id: channelId),
                              );
                        } else {
                          context.read<SubscribeBloc>().add(
                                SubscribeEvent.addSubscribe(
                                  channelInfo: Subscribe(
                                    id: channelId,
                                    channelName: video.uploaderName ?? '',
                                    avatarUrl: video.uploaderAvatarUrl,
                                    isVerified: video.uploaderVerified,
                                    profileName:
                                        widget.settingsState.currentProfile,
                                  ),
                                  profileName:
                                      widget.settingsState.currentProfile,
                                ),
                              );
                        }
                        FutoAccountSyncService.instance.syncSubscribeChannel(
                          channelId: channelId,
                          subscribe: !isSubscribed,
                          ytService: widget.settingsState.ytService,
                        );
                        setState(() {});
                      },
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}
