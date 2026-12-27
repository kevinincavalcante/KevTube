import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/application.dart';
import 'package:fluxtube/core/colors.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/enums.dart';
import 'package:fluxtube/domain/search/models/newpipe/newpipe_search_resp.dart';
import 'package:fluxtube/domain/subscribes/models/subscribe.dart';
import 'package:fluxtube/domain/watch/models/basic_info.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:fluxtube/presentation/shorts/screen_shorts.dart';
import 'package:fluxtube/widgets/widgets.dart';
import 'package:go_router/go_router.dart';

import 'home_video_info_card_widget.dart';

class NewPipeSearchResultSection extends StatefulWidget {
  const NewPipeSearchResultSection({
    super.key,
    required this.locals,
    required this.state,
    required this.searchQuery,
    this.filter = "all",
    this.onFilterSelected,
  });

  final S locals;
  final SearchState state;
  final String searchQuery;
  final String filter;
  final ValueChanged<String>? onFilterSelected;

  @override
  State<NewPipeSearchResultSection> createState() =>
      _NewPipeSearchResultSectionState();
}

class _NewPipeSearchResultSectionState
    extends State<NewPipeSearchResultSection> {
  static const int _leadRegularCount = 2;

  late ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scrollController.position.pixels ==
            _scrollController.position.maxScrollExtent &&
        !(widget.state.fetchMoreNewPipeSearchResultStatus ==
            ApiStatus.loading) &&
        !widget.state.isMoreNewPipeFetchCompleted) {
      BlocProvider.of<SearchBloc>(context).add(SearchEvent.getMoreSearchResult(
        query: widget.searchQuery,
        filter: widget.filter,
        nextPage: widget.state.newPipeSearchResult?.nextPage,
        serviceType: YouTubeServices.grayjay.name,
      ));
    }
  }

  bool _isShortItem(NewPipeSearchItem item) {
    if (item.type != 'STREAM') return false;
    return item.isShort == true || (item.url?.contains('/shorts/') ?? false);
  }

  List<ShortItem> _toShortItems(List<NewPipeSearchItem> shorts) {
    return shorts.map((s) {
      final url = s.url ?? '';
      final videoId = url.contains('/shorts/')
          ? url.split('/shorts/').last.split('?').first.split('/').first
          : s.videoId ?? url.split('v=').last.split('&').first;
      return ShortItem(
        id: videoId,
        title: s.name,
        thumbnailUrl: s.thumbnailUrl,
        uploaderName: s.uploaderName,
        uploaderAvatar: s.uploaderAvatarUrl,
        uploaderId: s.uploaderUrl?.split('/').last,
        viewCount: s.viewCount,
        duration: s.duration,
        uploaderVerified: s.uploaderVerified,
      );
    }).toList();
  }

  Widget _buildRegularItem(
    BuildContext context,
    NewPipeSearchItem result,
    SubscribeState subscribeState,
  ) {
    if (result.type == "CHANNEL") {
      final channelId = result.channelId ?? result.url?.split("/").last ?? '';
      final isSubscribed = subscribeState.subscribedChannels
          .any((channel) => channel.id == channelId);
      return ChannelWidget(
        key: ValueKey('channel_$channelId'),
        channelName: result.name,
        isVerified: result.isVerified,
        subscriberCount: result.subscriberCount,
        thumbnail: result.thumbnailUrl,
        isSubscribed: isSubscribed,
        channelId: channelId,
        locals: widget.locals,
      );
    } else if (result.type == "PLAYLIST") {
      final playlistId = result.url?.split('=').last ?? '';
      return PlaylistWidget(
        key: ValueKey('playlist_$playlistId'),
        playlistId: playlistId,
        title: result.name,
        thumbnail: result.thumbnailUrl,
        videoCount: result.streamCount,
        uploaderName: result.uploaderName,
        uploaderAvatar: result.uploaderAvatarUrl,
        onTap: () {
          context.goNamed('playlist', pathParameters: {
            'playlistId': playlistId,
          });
        },
      );
    } else if (result.type == "STREAM") {
      final videoId =
          result.videoId ?? result.url?.split('v=').last.split('&').first ?? '';
      final channelId = result.uploaderUrl?.split("/").last ?? '';

      // TV-shaped results can carry no channelId (the engine omits
      // uploaderUrl for those). Use the same placeholder as the home feed
      // instead of dropping the card and leaving an orphan gap.
      if (videoId.isEmpty) {
        return const SizedBox.shrink();
      }
      final routeChannelId = channelId.isEmpty ? 'unknown' : channelId;

      final isSubscribed = channelId.isNotEmpty &&
          subscribeState.subscribedChannels
              .any((channel) => channel.id == channelId);
      return GestureDetector(
        key: ValueKey('video_$videoId'),
        onTap: () {
          BlocProvider.of<WatchBloc>(context).add(
            WatchEvent.setSelectedVideoBasicDetails(
              details: VideoBasicInfo(
                id: videoId,
                title: result.name,
                thumbnailUrl: result.thumbnailUrl,
                channelName: result.uploaderName,
                channelThumbnailUrl: result.uploaderAvatarUrl,
                channelId: routeChannelId,
                uploaderVerified: result.uploaderVerified,
              ),
            ),
          );
          context.goNamed('watch', pathParameters: {
            'videoId': videoId,
            'channelId': routeChannelId,
          });
        },
        child: NewPipeSearchVideoInfoCardWidget(
          channelId: routeChannelId,
          cardInfo: result,
          isSubscribed: isSubscribed,
          subscribeRowVisible: channelId.isNotEmpty,
          onSubscribeTap: () {
            if (isSubscribed) {
              BlocProvider.of<SubscribeBloc>(context)
                  .add(SubscribeEvent.deleteSubscribeInfo(id: routeChannelId));
            } else {
              BlocProvider.of<SubscribeBloc>(context).add(
                SubscribeEvent.addSubscribe(
                  channelInfo: Subscribe(
                    id: routeChannelId,
                    channelName:
                        result.uploaderName ?? widget.locals.noUploaderName,
                    isVerified: result.uploaderVerified ?? false,
                  ),
                ),
              );
            }
          },
        ),
      );
    }
    return const SizedBox.shrink();
  }

  @override
  Widget build(BuildContext context) {
    final isLoadingMore =
        widget.state.fetchMoreNewPipeSearchResultStatus == ApiStatus.loading;
    final filter = widget.filter.toLowerCase();
    final isShortsOnly = filter == 'shorts';
    final isVideosOnly = filter == 'videos';

    return BlocBuilder<SubscribeBloc, SubscribeState>(
      buildWhen: (previous, current) =>
          previous.subscribedChannels != current.subscribedChannels,
      builder: (context, subscribeState) {
        final items = widget.state.newPipeSearchResult?.items ?? [];

        // Keep only results this screen can actually draw. Items with an
        // unknown type or no usable id used to become SizedBox.shrink(),
        // which still consumes a 12px separator -> orphan gaps in the list.
        final renderable = items.where((item) {
          final url = item.url ?? '';
          if (item.type == 'CHANNEL' || item.type == 'PLAYLIST') {
            return url.isNotEmpty;
          }
          if (item.type == 'STREAM') {
            final id = url.contains('/shorts/')
                ? url.split('/shorts/').last.split('?').first.split('/').first
                : item.videoId ?? url.split('v=').last.split('&').first;
            return id.length == 11;
          }
          return false;
        }).toList();

        // Separate shorts from regular items
        final shorts = renderable.where(_isShortItem).toList();
        final regularItems =
            renderable.where((item) => !_isShortItem(item)).toList();
        final shortItems = _toShortItems(shorts);

        // Dedicated Shorts tab: 2-column vertical grid (matching meetube-ref).
        if (isShortsOnly) {
          if (shortItems.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.xl),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      CupertinoIcons.play_rectangle,
                      size: 40,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    AppSpacing.height12,
                    Text(
                      'Nenhum Short encontrado nesta pesquisa.',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                    ),
                    if (widget.onFilterSelected != null) ...[
                      AppSpacing.height12,
                      TextButton(
                        onPressed: () => widget.onFilterSelected!('all'),
                        child: Text(widget.locals.filterAll),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }

          return CustomScrollView(
            controller: _scrollController,
            scrollCacheExtent: const ScrollCacheExtent.pixels(500),
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                  vertical: AppSpacing.sm,
                ),
                sliver: SliverGrid.builder(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                    childAspectRatio: 9 / 15,
                  ),
                  itemCount: shortItems.length,
                  itemBuilder: (context, index) {
                    return _ShortCard(
                      short: shortItems[index],
                      fillParent: true,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => ScreenShorts(
                            shorts: shortItems,
                            initialIndex: index,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              if (isLoadingMore)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    child: cIndicator(context),
                  ),
                ),
            ],
          );
        }

        // In "Tudo", keep the top full results first for better relevance
        // (matching meetube-ref), then show the Shorts shelf, then the rest
        // under a clear "Vídeos" header. In "Vídeos", hide Shorts completely.
        final showShortsShelf = !isVideosOnly && shortItems.isNotEmpty;
        final leadCount = showShortsShelf
            ? regularItems.length.clamp(0, _leadRegularCount)
            : regularItems.length;
        final leadItems = regularItems.sublist(0, leadCount);
        final restItems = regularItems.sublist(leadCount);

        return CustomScrollView(
          controller: _scrollController,
          scrollCacheExtent: const ScrollCacheExtent.pixels(500),
          slivers: [
            if (leadItems.isNotEmpty)
              SliverList.separated(
                separatorBuilder: (_, __) => const SizedBox(height: 12),
                itemCount: leadItems.length,
                itemBuilder: (context, index) =>
                    _buildRegularItem(context, leadItems[index], subscribeState),
              ),

            if (showShortsShelf)
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(
                    top: leadItems.isNotEmpty ? AppSpacing.md : 0,
                  ),
                  child: _ShortsSection(
                    shorts: shortItems,
                    locals: widget.locals,
                    onSeeAll: widget.onFilterSelected != null
                        ? () => widget.onFilterSelected!('shorts')
                        : null,
                  ),
                ),
              ),

            if (showShortsShelf && restItems.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.lg,
                    AppSpacing.xs,
                    AppSpacing.lg,
                    AppSpacing.sm,
                  ),
                  child: Text(
                    widget.locals.filterVideos,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                ),
              ),

            if (restItems.isNotEmpty)
              SliverList.separated(
                separatorBuilder: (_, __) => const SizedBox(height: 12),
                itemCount: restItems.length,
                itemBuilder: (context, index) =>
                    _buildRegularItem(context, restItems[index], subscribeState),
              ),

            if (isLoadingMore)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  child: cIndicator(context),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Horizontal shorts section for search results
class _ShortsSection extends StatelessWidget {
  const _ShortsSection({
    required this.shorts,
    required this.locals,
    this.onSeeAll,
  });

  final List<ShortItem> shorts;
  final S locals;
  final VoidCallback? onSeeAll;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.sm,
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  CupertinoIcons.play_rectangle_fill,
                  color: AppColors.primary,
                  size: 18,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                locals.shorts,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              const Spacer(),
              if (onSeeAll != null && shorts.length > 2)
                TextButton(
                  onPressed: onSeeAll,
                  style: TextButton.styleFrom(
                    padding:
                        const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    'Ver tudo',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
        ),

        // Horizontal shorts list
        SizedBox(
          height: 200,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            itemCount: shorts.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (context, index) {
              final short = shorts[index];
              return _ShortCard(
                short: short,
                onTap: () => _openShorts(context, index),
              );
            },
          ),
        ),
        AppSpacing.height12,
      ],
    );
  }

  void _openShorts(BuildContext context, int index) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => ScreenShorts(
          shorts: shorts,
          initialIndex: index,
        ),
      ),
    );
  }
}

/// Individual short card for search results
class _ShortCard extends StatelessWidget {
  const _ShortCard({
    required this.short,
    required this.onTap,
    this.fillParent = false,
  });

  final ShortItem short;
  final VoidCallback onTap;
  final bool fillParent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: fillParent ? null : 120,
        height: fillParent ? null : 200,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.1),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Thumbnail
              if (short.thumbnailUrl != null)
                ThumbnailImage.small(
                  url: short.thumbnailUrl!,
                  fit: BoxFit.cover,
                  errorWidget: (_, __, ___) => Container(
                    color: isDark
                        ? AppColors.surfaceVariantDark
                        : AppColors.surfaceVariant,
                  ),
                )
              else
                Container(
                  color: isDark
                      ? AppColors.surfaceVariantDark
                      : AppColors.surfaceVariant,
                ),

              // Gradient overlay
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: Container(
                  height: 80,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        kBlackColor.withValues(alpha: 0.8),
                      ],
                    ),
                  ),
                ),
              ),

              // Shorts badge
              Positioned(
                top: 8,
                right: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        CupertinoIcons.play_rectangle_fill,
                        color: kWhiteColor,
                        size: 10,
                      ),
                      const SizedBox(width: 2),
                      Text(
                        S.of(context).shortBadge.toUpperCase(),
                        style: TextStyle(
                          color: kWhiteColor,
                          fontSize: 8,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // Title at bottom
              Positioned(
                bottom: 8,
                left: 8,
                right: 8,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (short.title != null)
                      Text(
                        short.title!,
                        style: const TextStyle(
                          color: kWhiteColor,
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          height: 1.2,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    if (short.uploaderName != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        short.uploaderName!,
                        style: TextStyle(
                          color: kWhiteColor.withValues(alpha: 0.7),
                          fontSize: 9,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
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
