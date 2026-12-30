import 'dart:developer';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/application.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/enums.dart';
import 'package:fluxtube/core/services/onboarding_interests_service.dart';
import 'package:fluxtube/infrastructure/grayjay/grayjay_channel.dart';
import 'package:fluxtube/infrastructure/smarttube/smarttube_channel.dart';
import 'package:fluxtube/presentation/onboarding/interest_picker_sheet.dart';
import 'package:fluxtube/domain/saved/models/local_store.dart';
import 'package:fluxtube/domain/subscribes/models/subscribe.dart';
import 'package:fluxtube/domain/trending/models/newpipe/newpipe_trending_resp.dart';
import 'package:fluxtube/domain/watch/models/basic_info.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:fluxtube/infrastructure/newpipe/newpipe_channel.dart';
import 'package:fluxtube/presentation/home/widgets/personalized_feed_section.dart';
import 'package:fluxtube/presentation/main_navigation/main_navigation_layout.dart';
import 'package:fluxtube/presentation/trending/widgets/invidious/trending_videos_section.dart';
import 'package:fluxtube/presentation/trending/widgets/newpipe/home_video_info_card_widget.dart';
import 'package:fluxtube/presentation/trending/widgets/newpipe/trending_videos_section.dart';
import 'package:fluxtube/presentation/trending/widgets/piped/trending_videos_section.dart';
import 'package:fluxtube/widgets/widgets.dart';
import 'package:go_router/go_router.dart';

import 'widgets/widgets.dart';

class ScreenHome extends StatefulWidget {
  const ScreenHome({super.key});

  @override
  State<ScreenHome> createState() => _ScreenHomeState();
}

class _ScreenHomeState extends State<ScreenHome> {
  /// [HomeCategory.home] shows the existing personalized/subscription feed
  /// logic below unchanged; any other value replaces it with that kiosk
  /// category's videos, fetched directly (kiosks are a NewPipeExtractor-only
  /// concept, so this bypasses `TrendingBloc` entirely rather than
  /// stretching its Piped/Invidious-shaped state to fit).
  HomeChipItem? _selectedChip;
  HomeCategory get _selectedCategory =>
      _selectedChip?.type == HomeChipType.topic
          ? (_selectedChip?.category ?? HomeCategory.home)
          : HomeCategory.home;
  List<({String title, String token})> _ytChips = const [];
  bool _ytChipsLoaded = false;
  bool _kioskLoading = false;
  bool _chipLoadingMore = false;
  String? _chipNextPage;
  Object? _kioskError;
  List<NewPipeTrendingResp> _kioskVideos = [];
  int _subscribedLiveCount = 0;
  bool _tvSignedIn = false;
  bool _onboardingChecked = false;
  int _chipRequestId = 0;
  final ScrollController _chipScrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _chipScrollController.addListener(_onChipScroll);
  }

  @override
  void dispose() {
    _chipScrollController.removeListener(_onChipScroll);
    _chipScrollController.dispose();
    super.dispose();
  }

  void _onChipScroll() {
    if (_chipLoadingMore || _chipNextPage == null) return;
    if (_selectedChip?.type != HomeChipType.ytChip) return;
    if (!_chipScrollController.hasClients) return;
    final pos = _chipScrollController.position;
    if (pos.pixels >= pos.maxScrollExtent * 0.8) {
      _loadMoreYtChipFeed();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_onboardingChecked) {
      _onboardingChecked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _maybeShowOnboarding();
        _loadYtHomeChips();
      });
    }
  }

  Future<void> _loadYtHomeChips({bool force = false}) async {
    if (!mounted) return;
    if (_ytChipsLoaded && !force) return;
    final settingsState = context.read<SettingsBloc>().state;
    if (!isOnDeviceYouTubeService(settingsState.ytService)) return;
    _ytChipsLoaded = true;
    final chips = await SmartTubeChannel.getHomeChips();
    if (!mounted) return;
    setState(() {
      _ytChips = chips;
    });
  }

  Future<void> _loadMoreYtChipFeed() async {
    final token = _chipNextPage;
    final chip = _selectedChip;
    if (token == null || token.isEmpty || chip?.type != HomeChipType.ytChip) {
      return;
    }
    final reqId = _chipRequestId;
    setState(() => _chipLoadingMore = true);
    try {
      final (more, next) = await SmartTubeChannel.getHomeChipFeed(token);
      if (!mounted || reqId != _chipRequestId) return;
      final seen = _kioskVideos.map((v) => v.videoId ?? '').toSet();
      final deduped = more.where((v) {
        final id = v.videoId ?? '';
        return id.isNotEmpty && seen.add(id);
      });
      setState(() {
        _kioskVideos = [..._kioskVideos, ...deduped];
        _chipNextPage = next;
        _chipLoadingMore = false;
      });
    } catch (e) {
      debugPrint('[HomeChip] loadMore failed: $e');
      if (!mounted || reqId != _chipRequestId) return;
      setState(() => _chipLoadingMore = false);
    }
  }

  List<HomeChipItem> _buildChips(
    BuildContext context,
    S locals,
    List<LocalStoreVideoInfo> history,
  ) {
    final homeChip = HomeChipItem.home(context, locals);
    final seenLabels = <String>{homeChip.label.trim().toLowerCase()};
    final out = <HomeChipItem>[homeChip];

    void addUnique(HomeChipItem chip) {
      final key = chip.label.trim().toLowerCase();
      if (key.isEmpty || !seenLabels.add(key)) return;
      out.add(chip);
    }

    final topChannels = HomeChipItem.topChannelsFromHistory(history, max: 10);
    if (_ytChips.isNotEmpty) {
      // MeeTube behavior: YouTube Web's own personalized chips replace the
      // built-in fallback topics, followed by most-watched channels.
      for (final c in _ytChips) {
        addUnique(HomeChipItem.ytChip(title: c.title, token: c.token));
      }
      for (final ch in topChannels) {
        addUnique(ch);
      }
    } else {
      for (final ch in topChannels) {
        addUnique(ch);
      }
      for (final cat in HomeCategory.values) {
        if (cat == HomeCategory.home) continue;
        addUnique(HomeChipItem.topic(context, locals, cat));
      }
    }
    return out;
  }

  Future<void> _maybeShowOnboarding() async {
    if (!mounted) return;
    final settingsState = context.read<SettingsBloc>().state;
    if (!isOnDeviceYouTubeService(settingsState.ytService)) return;
    if (await OnboardingInterestsService.instance.isCompleted()) return;
    // Logged-in TV OAuth2 or FUTO users already have a real personalized YouTube feed.
    if (await SmartTubeChannel.getTvAuthStatus() ||
        await GrayJayChannel.getAuthStatus()) {
      return;
    }
    if (!mounted) return;
    final saved = await InterestPickerSheet.show(context);
    if (saved && mounted) {
      context.read<TrendingBloc>().add(TrendingEvent.getForcedPersonalizedFeed(
        profileName: settingsState.currentProfile,
        serviceType: settingsState.ytService,
      ));
    }
  }

  Future<void> _selectChip(
    HomeChipItem chip,
    SettingsState settingsState,
  ) async {
    final reqId = ++_chipRequestId;
    if (chip.isHome) {
      setState(() {
        _selectedChip = null;
        _kioskError = null;
        _chipNextPage = null;
        _chipLoadingMore = false;
      });
      return;
    }

    setState(() {
      _selectedChip = chip;
      _kioskLoading = true;
      _chipLoadingMore = false;
      _chipNextPage = null;
      _kioskError = null;
      _kioskVideos = [];
      _subscribedLiveCount = 0;
    });

    if (_chipScrollController.hasClients) {
      _chipScrollController.jumpTo(0);
    }

    try {
      List<NewPipeTrendingResp> videos = const [];
      int subLiveCount = 0;
      bool tvSignedIn = _tvSignedIn;
      String? nextPage;

      switch (chip.type) {
        case HomeChipType.home:
          return;
        case HomeChipType.ytChip:
          final res = await SmartTubeChannel.getHomeChipFeed(chip.token ?? '');
          videos = res.$1;
          nextPage = res.$2;
        case HomeChipType.channel:
          final cid = chip.channelId ?? '';
          final resp = await NewPipeChannel.getChannel(cid);
          final chName = resp.name?.trim().isNotEmpty == true
              ? resp.name
              : chip.label;
          final chUrl = 'https://www.youtube.com/channel/${resp.id ?? cid}';
          videos = (resp.videos ?? const [])
              .where((v) =>
                  v.isShort != true && !(v.url?.contains('/shorts/') ?? false))
              .map(
                (v) => NewPipeTrendingResp(
                  url: v.url,
                  name: v.name,
                  thumbnailUrl: v.thumbnailUrl,
                  type: v.type ?? 'STREAM',
                  uploaderName: (v.uploaderName?.trim().isNotEmpty == true)
                      ? v.uploaderName
                      : chName,
                  uploaderUrl: (v.uploaderUrl?.trim().isNotEmpty == true)
                      ? v.uploaderUrl
                      : chUrl,
                  uploaderAvatarUrl:
                      (v.uploaderAvatarUrl?.trim().isNotEmpty == true)
                          ? v.uploaderAvatarUrl
                          : resp.avatarUrl,
                  uploaderVerified: v.uploaderVerified ?? resp.isVerified,
                  duration: v.duration,
                  viewCount: v.viewCount,
                  uploadDate: v.uploadDate,
                  isLive: v.isLive,
                  isShort: false,
                  contentAvailability: v.contentAvailability,
                ),
              )
              .toList();
        case HomeChipType.topic:
          final category = chip.category ?? HomeCategory.home;
          tvSignedIn = await SmartTubeChannel.getTvAuthStatus();
          // Prefer authenticated YouTube TV OAuth2 topic feeds (matching
          // MeeTube's BrowseService2 FEtopics_live / FEtopics_gaming /
          // FEtopics_news) so the Live/News/Gaming tabs reflect the user's
          // account instead of an anonymous region-only kiosk.
          if (category.tvBrowseId != null && tvSignedIn) {
            try {
              final tvRes = await SmartTubeChannel.getTvTopicFeed(
                browseId: category.tvBrowseId!,
                includeSubscribedLive: category == HomeCategory.live,
              );
              videos = tvRes.videos;
              subLiveCount = tvRes.subscribedLiveCount;
              debugPrint(
                '[HomeCategory] TV feed ${category.tvBrowseId} OK: ${videos.length} videos (subLive=$subLiveCount)',
              );
            } catch (e) {
              debugPrint(
                '[HomeCategory] TV feed failed for ${category.name} (${category.tvBrowseId}): $e',
              );
            }
          }

          if (videos.isEmpty && category.kioskId != null) {
            videos = await NewPipeChannel.getTrending(
              settingsState.defaultRegion,
              kioskId: category.kioskId,
            );
          }
      }

      if (!mounted || reqId != _chipRequestId) return;
      setState(() {
        _kioskVideos = videos;
        _subscribedLiveCount = subLiveCount;
        _tvSignedIn = tvSignedIn;
        _chipNextPage = nextPage;
        _kioskLoading = false;
      });
    } catch (e) {
      debugPrint('[HomeChip] Failed to load ${chip.id} (${chip.label}): $e');
      if (!mounted || reqId != _chipRequestId) return;
      setState(() {
        _kioskError = e;
        _kioskLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final trendingBloc = BlocProvider.of<TrendingBloc>(context);
    final locals = S.of(context);

    return BlocBuilder<SettingsBloc, SettingsState>(
      buildWhen: (previous, current) =>
          previous.ytService != current.ytService ||
          previous.defaultRegion != current.defaultRegion ||
          previous.homeFeedMode != current.homeFeedMode,
      builder: (context, settingsState) {
        final isNewPipe =
            isOnDeviceYouTubeService(settingsState.ytService);
        // Dynamic chips / kiosks don't exist on Piped/Invidious, so switching
        // away from NewPipe mid-selection would leave a stuck chip selected.
        if (!isNewPipe && _selectedChip != null) {
          _selectedChip = null;
        }

        return Column(
          children: [
            // Clears the floating glass header — collapses in sync with it
            // via headerVisibleNotifier so content flows up to fill the
            // space when it hides, instead of leaving it empty.
            MainNavigationLayout.headerSpacer(context),
            if (isNewPipe) ...[
              AppSpacing.height8,
              BlocBuilder<SavedBloc, SavedState>(
                buildWhen: (p, c) =>
                    !identical(
                        p.localSavedHistoryVideos, c.localSavedHistoryVideos),
                builder: (context, savedState) {
                  final chips = _buildChips(
                    context,
                    locals,
                    savedState.localSavedHistoryVideos,
                  );
                  final selectedId = _selectedChip?.id ?? 'home';
                  return HomeCategoryRow(
                    chips: chips,
                    selectedId: selectedId,
                    onSelected: (chip) => _selectChip(chip, settingsState),
                  );
                },
              ),
              AppSpacing.height8,
            ],
            Expanded(
              child: _selectedChip != null
                  ? _buildKioskSection(context, locals)
                  : BlocBuilder<SubscribeBloc, SubscribeState>(
                      buildWhen: (previous, current) =>
                          previous.subscribedChannels.length !=
                          current.subscribedChannels.length,
                      builder: (context, subscribeState) {
                        if (subscribeState.subscribedChannels.isNotEmpty &&
                            subscribeState.oldList.length !=
                                subscribeState.subscribedChannels.length) {
                          log("oldList: ${subscribeState.oldList.length} & subscribedChannels: ${subscribeState.subscribedChannels.length}");
                          // For NewPipe, home stays as personalized feed - no refresh needed
                          // For other services, refresh the subscription feed on home
                          if (!isOnDeviceYouTubeService(
                              settingsState.ytService)) {
                            trendingBloc.add(GetForcedHomeFeedData(
                                channels: subscribeState.subscribedChannels));
                          }
                          BlocProvider.of<SubscribeBloc>(context).add(
                              SubscribeEvent.updateSubscribeOldList(
                                  subscribedChannels:
                                      subscribeState.subscribedChannels));
                        }
                        return BlocBuilder<TrendingBloc, TrendingState>(
                          buildWhen: (previous, current) {
                            return previous.fetchTrendingStatus !=
                                    current.fetchTrendingStatus ||
                                previous.fetchInvidiousTrendingStatus !=
                                    current.fetchInvidiousTrendingStatus ||
                                previous.fetchNewPipeTrendingStatus !=
                                    current.fetchNewPipeTrendingStatus ||
                                previous.fetchFeedStatus !=
                                    current.fetchFeedStatus ||
                                previous.fetchNewPipeFeedStatus !=
                                    current.fetchNewPipeFeedStatus ||
                                previous.newPipeFeedResult !=
                                    current.newPipeFeedResult ||
                                // Personalized feed state changes
                                previous.fetchPersonalizedFeedStatus !=
                                    current.fetchPersonalizedFeedStatus ||
                                previous.personalizedFeedResult !=
                                    current.personalizedFeedResult ||
                                previous.personalizedFeedDisplayCount !=
                                    current.personalizedFeedDisplayCount ||
                                previous.isLoadingMorePersonalizedFeed !=
                                    current.isLoadingMorePersonalizedFeed ||
                                previous.hasMorePersonalizedContent !=
                                    current.hasMorePersonalizedContent ||
                                // Pagination state changes
                                previous.feedDisplayCount !=
                                    current.feedDisplayCount ||
                                previous.isLoadingMoreFeed !=
                                    current.isLoadingMoreFeed ||
                                previous.newPipeFeedDisplayCount !=
                                    current.newPipeFeedDisplayCount ||
                                previous.isLoadingMoreNewPipeFeed !=
                                    current.isLoadingMoreNewPipeFeed ||
                                previous.trendingDisplayCount !=
                                    current.trendingDisplayCount ||
                                previous.isLoadingMoreTrending !=
                                    current.isLoadingMoreTrending ||
                                previous.newPipeTrendingDisplayCount !=
                                    current.newPipeTrendingDisplayCount ||
                                previous.isLoadingMoreNewPipeTrending !=
                                    current.isLoadingMoreNewPipeTrending ||
                                previous.invidiousTrendingDisplayCount !=
                                    current.invidiousTrendingDisplayCount ||
                                previous.isLoadingMoreInvidiousTrending !=
                                    current.isLoadingMoreInvidiousTrending;
                          },
                          builder: (context, trendingState) {
                            if (isOnDeviceYouTubeService(
                                settingsState.ytService)) {
                              return _buildNewPipeTrendingOrFeedSection(
                                trendingState,
                                locals,
                                context,
                                subscribeState,
                                trendingBloc,
                                settingsState,
                              );
                            } else if (settingsState.ytService ==
                                YouTubeServices.invidious.name) {
                              return _buildInvidiousTrendingOrFeedSection(
                                trendingState,
                                locals,
                                context,
                                subscribeState,
                                trendingBloc,
                                settingsState,
                              );
                            } else {
                              return _buildPipedTrendingOrFeedSection(
                                trendingState,
                                locals,
                                context,
                                subscribeState,
                                trendingBloc,
                                settingsState,
                              );
                            }
                          },
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildKioskSection(BuildContext context, S locals) {
    if (_kioskLoading && _kioskVideos.isEmpty) {
      return _padForNavBar(context, _buildLoadingList());
    }

    if (_kioskError != null && _kioskVideos.isEmpty) {
      return _padForNavBar(
        context,
        ErrorRetryWidget(
          lottie: 'assets/dog.zip',
          // Surfaces the actual extraction error (e.g. a specific kiosk
          // failing) instead of a generic message with no way to tell
          // which category broke or why.
          customMessage: _kioskError.toString(),
          onTap: () {
            final chip = _selectedChip;
            if (chip != null) {
              _selectChip(chip, context.read<SettingsBloc>().state);
            }
          },
        ),
      );
    }

    if (_kioskVideos.isEmpty) {
      return _padForNavBar(
        context,
        Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              _selectedCategory == HomeCategory.news && !_tvSignedIn
                  ? 'Conecte sua conta YouTube (TV OAuth2) para carregar o feed personalizado de Notícias.'
                  : locals.noVideosFound,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge,
            ),
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () async {
        final chip = _selectedChip;
        if (chip != null) {
          await _selectChip(chip, context.read<SettingsBloc>().state);
        }
      },
      child: _padForNavBar(
        context,
        BlocBuilder<SubscribeBloc, SubscribeState>(
          builder: (context, subscribeState) {
            final showSubLiveHeaders =
                _selectedCategory == HomeCategory.live &&
                    _subscribedLiveCount > 0;
            final extraRow = _chipLoadingMore ? 1 : 0;
            return ListView.separated(
              controller: _chipScrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              itemCount: _kioskVideos.length + extraRow,
              separatorBuilder: (context, index) => kHeightBox10,
              itemBuilder: (context, index) {
                if (index >= _kioskVideos.length) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Center(
                      child: SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  );
                }
                final video = _kioskVideos[index];
                final videoId = video.videoId ?? '';
                final channelId = video.uploaderUrl?.split('/').last ?? '';
                if (videoId.isEmpty || channelId.isEmpty) {
                  return const SizedBox.shrink();
                }

                final matchedSub = subscribeState.subscribedChannels
                    .where((channel) => channel.id == channelId)
                    .firstOrNull;
                final isSubscribed = matchedSub != null;
                final effectiveAvatar = (video.uploaderAvatarUrl != null &&
                        video.uploaderAvatarUrl!.trim().isNotEmpty)
                    ? video.uploaderAvatarUrl
                    : matchedSub?.avatarUrl;

                final card = GestureDetector(
                  key: ValueKey('kiosk_${_selectedChip?.id ?? "home"}_$videoId'),
                  onTap: () {
                    context.read<WatchBloc>().add(
                          WatchEvent.setSelectedVideoBasicDetails(
                            details: VideoBasicInfo(
                              id: videoId,
                              title: video.name,
                              thumbnailUrl: video.thumbnailUrl,
                              channelName: video.uploaderName,
                              channelThumbnailUrl: effectiveAvatar,
                              channelId: channelId,
                              uploaderVerified: video.uploaderVerified ?? false,
                            ),
                          ),
                        );
                    context.goNamed('watch', pathParameters: {
                      'videoId': videoId,
                      'channelId': channelId,
                    });
                  },
                  child: NewPipeTrendingVideoInfoCardWidget(
                    channelId: channelId,
                    cardInfo: video,
                    avatarUrlOverride: effectiveAvatar,
                    isSubscribed: isSubscribed,
                    onSubscribeTap: () {
                      if (isSubscribed) {
                        context.read<SubscribeBloc>().add(
                              SubscribeEvent.deleteSubscribeInfo(id: channelId),
                            );
                      } else {
                        context.read<SubscribeBloc>().add(
                              SubscribeEvent.addSubscribe(
                                channelInfo: Subscribe(
                                  id: channelId,
                                  channelName: video.uploaderName ??
                                      locals.noUploaderName,
                                  isVerified: video.uploaderVerified ?? false,
                                ),
                              ),
                            );
                      }
                    },
                  ),
                );

                if (showSubLiveHeaders && index == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const _LiveSectionHeader(
                        icon: Icons.sensors_rounded,
                        label: 'Ao vivo nos seus canais',
                      ),
                      card,
                    ],
                  );
                }
                if (showSubLiveHeaders && index == _subscribedLiveCount) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const _LiveSectionHeader(
                        icon: Icons.explore_outlined,
                        label: 'Recomendadas para você',
                      ),
                      card,
                    ],
                  );
                }
                return card;
              },
            );
          },
        ),
      ),
    );
  }

  /// Keeps scrolling content clear of the floating bottom nav pill.
  Widget _padForNavBar(BuildContext context, Widget child) {
    return Padding(
      padding: EdgeInsets.only(
          bottom: MainNavigationLayout.navPadding(context).bottom),
      child: child,
    );
  }

  Widget _buildPipedTrendingOrFeedSection(
      TrendingState trendingState,
      S locals,
      BuildContext context,
      SubscribeState subscribeState,
      TrendingBloc trendingBloc,
      SettingsState settingsState) {
    final homeFeedMode = settingsState.homeFeedMode;

    // Always fetch trending data if not available
    if (trendingState.trendingResult.isEmpty &&
        !(trendingState.fetchTrendingStatus == ApiStatus.error)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        trendingBloc.add(TrendingEvent.getTrendingData(
            serviceType: settingsState.ytService,
            region: settingsState.defaultRegion));
      });
    }

    if (trendingState.fetchTrendingStatus == ApiStatus.loading ||
        trendingState.fetchTrendingStatus == ApiStatus.initial) {
      return _padForNavBar(context, _buildLoadingList());
    }

    // Trending Only mode - always show trending
    if (homeFeedMode == HomeFeedMode.trendingOnly.name) {
      return _padForNavBar(
        context,
        _buildErrorOrTrendingSection(
          context,
          trendingState,
          locals,
          settingsState,
        ),
      );
    }

    // Feed Only mode - show feed or empty state
    if (homeFeedMode == HomeFeedMode.feedOnly.name) {
      if (trendingState.fetchFeedStatus == ApiStatus.loading) {
        return _padForNavBar(context, _buildLoadingList());
      }
      if (trendingState.feedResult.isEmpty) {
        return _padForNavBar(
            context, _buildEmptySubscriptionState(context, locals));
      }
      return _buildFeedSection(
        context,
        trendingState,
        locals,
        subscribeState,
        trendingBloc,
      );
    }

    // Auto mode (feedOrTrending) - show feed if available, otherwise trending
    if (trendingState.fetchFeedStatus == ApiStatus.loading) {
      return _padForNavBar(context, _buildLoadingList());
    }

    if (trendingState.feedResult.isEmpty ||
        trendingState.fetchFeedStatus == ApiStatus.error) {
      log("Feed Error or empty - showing trending");
      return _buildErrorOrTrendingSection(
        context,
        trendingState,
        locals,
        settingsState,
      );
    }

    return _buildFeedSection(
      context,
      trendingState,
      locals,
      subscribeState,
      trendingBloc,
    );
  }

  Widget _buildNewPipeTrendingOrFeedSection(
    TrendingState trendingState,
    S locals,
    BuildContext context,
    SubscribeState subscribeState,
    TrendingBloc trendingBloc,
    SettingsState settingsState,
  ) {
    // For NewPipe, always use personalized feed on home screen
    // (Subscription feed is available via subscriptions tab)

    // Fetch personalized feed if not already loaded
    if (trendingState.personalizedFeedResult.isEmpty &&
        trendingState.fetchPersonalizedFeedStatus == ApiStatus.initial) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        trendingBloc.add(TrendingEvent.getPersonalizedFeed(
          profileName: settingsState.currentProfile,
          serviceType: settingsState.ytService,
        ));
      });
    }

    if (trendingState.fetchPersonalizedFeedStatus == ApiStatus.loading ||
        trendingState.fetchPersonalizedFeedStatus == ApiStatus.initial) {
      return _padForNavBar(context, _buildLoadingList());
    }

    // If personalized feed fails or is empty, fall back to trending
    if (trendingState.fetchPersonalizedFeedStatus == ApiStatus.error ||
        (trendingState.personalizedFeedResult.isEmpty &&
            trendingState.fetchPersonalizedFeedStatus == ApiStatus.loaded)) {
      log("Personalized feed error/empty - falling back to trending");
      // Fetch trending as fallback
      if (trendingState.newPipeTrendingResult.isEmpty &&
          trendingState.fetchNewPipeTrendingStatus != ApiStatus.loading) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          trendingBloc.add(TrendingEvent.getTrendingData(
              serviceType: settingsState.ytService,
              region: settingsState.defaultRegion));
        });
      }
      // Wrap with RefreshIndicator to allow retrying personalized feed
      return RefreshIndicator(
        onRefresh: () async {
          _loadYtHomeChips(force: true);
          trendingBloc.add(TrendingEvent.getForcedPersonalizedFeed(
            profileName: settingsState.currentProfile,
            serviceType: settingsState.ytService,
          ));
        },
        child: _padForNavBar(
          context,
          _buildErrorOrTrendingSection(
            context,
            trendingState,
            locals,
            settingsState,
          ),
        ),
      );
    }

    // Show personalized feed
    return RefreshIndicator(
      onRefresh: () async {
        _loadYtHomeChips(force: true);
        trendingBloc.add(TrendingEvent.getForcedPersonalizedFeed(
          profileName: settingsState.currentProfile,
          serviceType: settingsState.ytService,
        ));
      },
      child: _padForNavBar(
        context,
        PersonalizedFeedSection(
          trendingState: trendingState,
          locals: locals,
          settingsState: settingsState,
          header: const ContinueWatchingRow(),
        ),
      ),
    );
  }

  Widget _buildInvidiousTrendingOrFeedSection(
    TrendingState trendingState,
    S locals,
    BuildContext context,
    SubscribeState subscribeState,
    TrendingBloc trendingBloc,
    SettingsState settingsState,
  ) {
    final homeFeedMode = settingsState.homeFeedMode;

    // Always fetch trending data if not available
    if (trendingState.invidiousTrendingResult.isEmpty &&
        !(trendingState.fetchInvidiousTrendingStatus == ApiStatus.error)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        trendingBloc.add(TrendingEvent.getTrendingData(
            serviceType: settingsState.ytService,
            region: settingsState.defaultRegion));
      });
    }

    if (trendingState.fetchInvidiousTrendingStatus == ApiStatus.loading ||
        trendingState.fetchInvidiousTrendingStatus == ApiStatus.initial) {
      return _padForNavBar(context, _buildLoadingList());
    }

    // Trending Only mode - always show trending
    if (homeFeedMode == HomeFeedMode.trendingOnly.name) {
      return _padForNavBar(
        context,
        _buildErrorOrTrendingSection(
          context,
          trendingState,
          locals,
          settingsState,
        ),
      );
    }

    // Feed Only mode - show feed or empty state
    if (homeFeedMode == HomeFeedMode.feedOnly.name) {
      if (trendingState.fetchFeedStatus == ApiStatus.loading) {
        return _padForNavBar(context, _buildLoadingList());
      }
      if (trendingState.feedResult.isEmpty) {
        return _padForNavBar(
            context, _buildEmptySubscriptionState(context, locals));
      }
      return _buildFeedSection(
        context,
        trendingState,
        locals,
        subscribeState,
        trendingBloc,
      );
    }

    // Auto mode (feedOrTrending) - show feed if available, otherwise trending
    if (trendingState.fetchFeedStatus == ApiStatus.loading) {
      return _padForNavBar(context, _buildLoadingList());
    }

    if (trendingState.feedResult.isEmpty ||
        trendingState.fetchFeedStatus == ApiStatus.error) {
      return _buildErrorOrTrendingSection(
        context,
        trendingState,
        locals,
        settingsState,
      );
    }

    return _buildFeedSection(
      context,
      trendingState,
      locals,
      subscribeState,
      trendingBloc,
    );
  }

  Widget _buildLoadingList() {
    return ListView.separated(
      separatorBuilder: (context, index) => kHeightBox10,
      itemBuilder: (context, index) {
        return const ShimmerHomeVideoInfoCard();
      },
      itemCount: 10,
    );
  }

  Widget _buildErrorOrTrendingSection(
    BuildContext context,
    TrendingState trendingState,
    S locals,
    SettingsState settingsState,
  ) {
    // NewPipe / GrayJay error handling
    if (isOnDeviceYouTubeService(settingsState.ytService)) {
      if (trendingState.fetchNewPipeTrendingStatus == ApiStatus.error ||
          trendingState.newPipeTrendingResult.isEmpty) {
        return ErrorRetryWidget(
          lottie: 'assets/dog.zip',
          onTap: () => BlocProvider.of<TrendingBloc>(context).add(
            TrendingEvent.getForcedTrendingData(
                serviceType: settingsState.ytService,
                region: settingsState.defaultRegion),
          ),
        );
      }
    } else if (settingsState.ytService == YouTubeServices.invidious.name) {
      if (trendingState.fetchInvidiousTrendingStatus == ApiStatus.error ||
          trendingState.invidiousTrendingResult.isEmpty) {
        return ErrorRetryWidget(
          lottie: 'assets/dog.zip',
          onTap: () => BlocProvider.of<TrendingBloc>(context).add(
            TrendingEvent.getForcedTrendingData(
                serviceType: settingsState.ytService,
                region: settingsState.defaultRegion),
          ),
        );
      }
    } else {
      if (trendingState.fetchTrendingStatus == ApiStatus.error ||
          trendingState.trendingResult.isEmpty) {
        return ErrorRetryWidget(
          lottie: 'assets/dog.zip',
          onTap: () => BlocProvider.of<TrendingBloc>(context).add(
            TrendingEvent.getForcedTrendingData(
                serviceType: settingsState.ytService,
                region: settingsState.defaultRegion),
          ),
        );
      }
    }

    // Return appropriate trending section
    if (isOnDeviceYouTubeService(settingsState.ytService)) {
      return NewPipeTrendingVideosSection(
        locals: locals,
        state: trendingState,
        header: const ContinueWatchingRow(),
      );
    } else if (settingsState.ytService == YouTubeServices.invidious.name) {
      return InvidiousTrendingVideosSection(
        locals: locals,
        state: trendingState,
        header: const ContinueWatchingRow(),
      );
    }

    return TrendingVideosSection(
      locals: locals,
      state: trendingState,
      header: const ContinueWatchingRow(),
    );
  }

  Widget _buildFeedSection(
    BuildContext context,
    TrendingState trendingState,
    S locals,
    SubscribeState subscribeState,
    TrendingBloc trendingBloc,
  ) {
    return RefreshIndicator(
      onRefresh: () async {
        trendingBloc.add(TrendingEvent.getForcedHomeFeedData(
          channels: subscribeState.subscribedChannels,
        ));
      },
      child: _padForNavBar(
        context,
        FeedVideoSection(
          trendingState: trendingState,
          locals: locals,
          subscribeState: subscribeState,
          header: const ContinueWatchingRow(),
        ),
      ),
    );
  }

  Widget _buildEmptySubscriptionState(BuildContext context, S locals) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.subscriptions_outlined,
              size: 64,
              color: Theme.of(context)
                  .colorScheme
                  .onSurface
                  .withValues(alpha: 0.5),
            ),
            kHeightBox20,
            Text(
              locals.noSubscriptions,
              style: Theme.of(context).textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            kHeightBox10,
            Text(
              locals.noSubscriptionsHint,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context)
                        .colorScheme
                        .onSurface
                        .withValues(alpha: 0.6),
                  ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _LiveSectionHeader extends StatelessWidget {
  const _LiveSectionHeader({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.sm,
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.error),
          const SizedBox(width: 8),
          Text(
            label,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
          ),
        ],
      ),
    );
  }
}
