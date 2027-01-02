// ignore_for_file: public_member_api_docs, sort_constructors_first
import 'dart:async';
import 'dart:convert';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/application.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:injectable/injectable.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fluxtube/core/enums.dart';
import 'package:fluxtube/domain/core/failure/main_failure.dart';
import 'package:fluxtube/domain/home/home_services.dart';
import 'package:fluxtube/domain/home_recommendation/home_recommendation_service.dart';
import 'package:fluxtube/domain/search/models/newpipe/newpipe_search_resp.dart';
import 'package:fluxtube/domain/subscribes/models/subscribe.dart';
import 'package:fluxtube/domain/trending/models/invidious/invidious_trending_resp.dart';
import 'package:fluxtube/domain/trending/models/newpipe/newpipe_trending_resp.dart';
import 'package:fluxtube/domain/trending/trending_service.dart';

import '../../domain/trending/models/piped/trending_resp.dart';

part 'trending_bloc.freezed.dart';
part 'trending_event.dart';
part 'trending_state.dart';

@injectable
class TrendingBloc extends Bloc<TrendingEvent, TrendingState> {
  final SettingsBloc settingsBloc;
  final TrendingService trendingService;
  final HomeServices homeServices;
  final SubscribeBloc subscribeBloc;
  final HomeRecommendationService homeRecommendationService;
  StreamSubscription<SettingsState>? _settingsSubscription;

  TrendingBloc(
    this.settingsBloc,
    this.trendingService,
    this.homeServices,
    this.subscribeBloc,
    this.homeRecommendationService,
  ) : super(TrendingState.initialize()) {
    _settingsSubscription = settingsBloc.stream.listen((settingsState) {
      if (settingsState.defaultRegion != state.lastUsedRegion) {
        final serviceType = settingsState.ytService;
        add(GetForcedTrendingData(
            serviceType: serviceType, region: settingsState.defaultRegion));
      }
    });
    // fetch trending videos - with smart caching
    on<GetTrendingData>((event, emit) async {
      // Check cache validity instead of just checking if data exists
      if (event.serviceType == YouTubeServices.invidious.name) {
        if (state.invidiousTrendingResult.isNotEmpty && state.isInvidiousTrendingCacheValid) {
          return emit(state);
        }
      } else if (isOnDeviceYouTubeService(event.serviceType)) {
        if (state.newPipeTrendingResult.isNotEmpty && state.isNewPipeTrendingCacheValid) {
          return emit(state);
        }
      } else {
        if (state.trendingResult.isNotEmpty && state.isTrendingCacheValid) {
          return emit(state);
        }
      }

      if (event.serviceType == YouTubeServices.invidious.name) {
        await _fetchInvidiousTrendingInfo(event, emit);
      } else if (isOnDeviceYouTubeService(event.serviceType)) {
        await _fetchNewPipeTrendingInfo(event, emit);
      } else {
        await _fetchPipedTrendingInfo(event, emit);
      }
    });

    //get new trending data when refresh
    on<GetForcedTrendingData>((event, emit) async {
      if (event.serviceType == YouTubeServices.invidious.name) {
        await _fetchInvidiousTrendingInfo(event, emit);
      } else if (isOnDeviceYouTubeService(event.serviceType)) {
        await _fetchNewPipeTrendingInfo(event, emit);
      } else {
        await _fetchPipedTrendingInfo(event, emit);
      }
    });

    // home feed call - with smart caching
    on<GetHomeFeedData>((event, emit) async {
      if (state.feedResult.isNotEmpty && state.isFeedCacheValid) {
        return emit(state);
      }

      //make loading
      emit(state.copyWith(fetchFeedStatus: ApiStatus.loading));

      final result =
          await homeServices.getHomeFeedData(channels: event.channels);

      final _state = result.fold(
          (MainFailure failure) =>
              state.copyWith(fetchFeedStatus: ApiStatus.error),
          (List<TrendingResp> resp) {
        subscribeBloc.add(SubscribeEvent.updateSubscribeOldList(
            subscribedChannels: event.channels));
        return state.copyWith(
            feedResult: resp,
            fetchFeedStatus: ApiStatus.loaded,
            feedLastFetched: DateTime.now());
      });
      emit(_state);
    });

    // get data when refresh
    on<GetForcedHomeFeedData>((event, emit) async {
      //make loading
      emit(state.copyWith(fetchFeedStatus: ApiStatus.loading));

      final result =
          await homeServices.getHomeFeedData(channels: event.channels);

      final _state = result.fold(
          (MainFailure failure) =>
              state.copyWith(fetchFeedStatus: ApiStatus.error),
          (List<TrendingResp> resp) {
        subscribeBloc.add(SubscribeEvent.updateSubscribeOldList(
            subscribedChannels: event.channels));
        return state.copyWith(
            feedResult: resp,
            fetchFeedStatus: ApiStatus.loaded,
            feedDisplayCount: 10); // Reset display count on refresh
      });
      emit(_state);
    });

    // NewPipe feed call - with smart caching
    on<GetNewPipeHomeFeedData>((event, emit) async {
      if (state.newPipeFeedResult.isNotEmpty && state.isNewPipeFeedCacheValid) {
        return emit(state);
      }

      //make loading
      emit(state.copyWith(fetchNewPipeFeedStatus: ApiStatus.loading));

      final result =
          await homeServices.getNewPipeHomeFeedData(channels: event.channels);

      final _state = result.fold(
          (MainFailure failure) =>
              state.copyWith(fetchNewPipeFeedStatus: ApiStatus.error),
          (List<NewPipeTrendingResp> resp) {
        subscribeBloc.add(SubscribeEvent.updateSubscribeOldList(
            subscribedChannels: event.channels));
        return state.copyWith(
            newPipeFeedResult: resp,
            fetchNewPipeFeedStatus: ApiStatus.loaded,
            newPipeFeedLastFetched: DateTime.now());
      });
      emit(_state);
    });

    // NewPipe get data when refresh
    on<GetForcedNewPipeHomeFeedData>((event, emit) async {
      //make loading
      emit(state.copyWith(fetchNewPipeFeedStatus: ApiStatus.loading));

      final result =
          await homeServices.getNewPipeHomeFeedData(channels: event.channels);

      final _state = result.fold(
          (MainFailure failure) =>
              state.copyWith(fetchNewPipeFeedStatus: ApiStatus.error),
          (List<NewPipeTrendingResp> resp) {
        subscribeBloc.add(SubscribeEvent.updateSubscribeOldList(
            subscribedChannels: event.channels));
        return state.copyWith(
            newPipeFeedResult: resp,
            fetchNewPipeFeedStatus: ApiStatus.loaded,
            newPipeFeedDisplayCount: 10); // Reset display count on refresh
      });
      emit(_state);
    });

    // Infinite scroll handlers
    on<LoadMoreFeed>((event, emit) async {
      if (state.isLoadingMoreFeed) return;
      final currentCount = state.feedDisplayCount;
      final totalCount = state.feedResult.length;
      if (currentCount >= totalCount) return; // Already showing all

      emit(state.copyWith(isLoadingMoreFeed: true));

      // Simulate small delay for smoother UX

      final newCount = (currentCount + 10).clamp(0, totalCount);
      emit(state.copyWith(
        feedDisplayCount: newCount,
        isLoadingMoreFeed: false,
      ));
    });

    on<LoadMoreTrending>((event, emit) async {
      if (state.isLoadingMoreTrending) return;
      final currentCount = state.trendingDisplayCount;
      final totalCount = state.trendingResult.length;
      if (currentCount >= totalCount) return;

      emit(state.copyWith(isLoadingMoreTrending: true));

      final newCount = (currentCount + 10).clamp(0, totalCount);
      emit(state.copyWith(
        trendingDisplayCount: newCount,
        isLoadingMoreTrending: false,
      ));
    });

    on<LoadMoreNewPipeFeed>((event, emit) async {
      if (state.isLoadingMoreNewPipeFeed) return;
      final currentCount = state.newPipeFeedDisplayCount;
      final totalCount = state.newPipeFeedResult.length;
      if (currentCount >= totalCount) return;

      emit(state.copyWith(isLoadingMoreNewPipeFeed: true));

      final newCount = (currentCount + 10).clamp(0, totalCount);
      emit(state.copyWith(
        newPipeFeedDisplayCount: newCount,
        isLoadingMoreNewPipeFeed: false,
      ));
    });

    on<LoadMoreNewPipeTrending>((event, emit) async {
      if (state.isLoadingMoreNewPipeTrending) return;
      final currentCount = state.newPipeTrendingDisplayCount;
      final totalCount = state.newPipeTrendingResult.length;
      if (currentCount >= totalCount) return;

      emit(state.copyWith(isLoadingMoreNewPipeTrending: true));

      final newCount = (currentCount + 10).clamp(0, totalCount);
      emit(state.copyWith(
        newPipeTrendingDisplayCount: newCount,
        isLoadingMoreNewPipeTrending: false,
      ));
    });

    on<LoadMoreInvidiousTrending>((event, emit) async {
      if (state.isLoadingMoreInvidiousTrending) return;
      final currentCount = state.invidiousTrendingDisplayCount;
      final totalCount = state.invidiousTrendingResult.length;
      if (currentCount >= totalCount) return;

      emit(state.copyWith(isLoadingMoreInvidiousTrending: true));

      final newCount = (currentCount + 10).clamp(0, totalCount);
      emit(state.copyWith(
        invidiousTrendingDisplayCount: newCount,
        isLoadingMoreInvidiousTrending: false,
      ));
    });

    on<ResetDisplayCounts>((event, emit) {
      emit(state.copyWith(
        feedDisplayCount: 10,
        trendingDisplayCount: 10,
        newPipeFeedDisplayCount: 10,
        newPipeTrendingDisplayCount: 10,
        invidiousTrendingDisplayCount: 10,
        personalizedFeedDisplayCount: 10,
      ));
    });

    // Personalized feed handlers - with smart caching
    on<GetPersonalizedFeed>((event, emit) async {
      if (state.personalizedFeedResult.isNotEmpty && state.isPersonalizedFeedCacheValid) {
        return emit(state);
      }
      // Cold start: hydrate from the disk cache so Home renders the last
      // feed immediately instead of a skeleton. Freshness follows the same
      // 30-minute rule as the in-memory cache - a stale entry renders now
      // and the fetch below refreshes it in the background.
      if (state.personalizedFeedResult.isEmpty) {
        final cached = await _loadFeedDiskCache();
        if (cached != null && cached.isNotEmpty && !emit.isDone) {
          final cachedAt = await _loadFeedDiskCacheTime();
          emit(state.copyWith(
            personalizedFeedResult: cached,
            fetchPersonalizedFeedStatus: ApiStatus.loaded,
            personalizedFeedDisplayCount: cached.length.clamp(0, 10),
            hasMorePersonalizedContent: true,
            personalizedFeedQueryOffset: 4,
            personalizedFeedLastFetched: cachedAt,
          ));
          if (state.isPersonalizedFeedCacheValid) return;
        }
      }
      await _fetchPersonalizedFeed(event, emit);
    });

    on<GetForcedPersonalizedFeed>((event, emit) async {
      await _fetchPersonalizedFeed(event, emit, isManualRefresh: true);
    });

    on<LoadMorePersonalizedFeed>((event, emit) async {
      if (state.isLoadingMorePersonalizedFeed ||
          !state.hasMorePersonalizedContent) {
        return;
      }

      emit(state.copyWith(isLoadingMorePersonalizedFeed: true));

      // Build set of existing video IDs for deduplication. Shorts use
      // /shorts/<id> URLs, which the old `split('v=')` turned into the
      // whole URL instead of an id.
      final existingVideoIds =
          state.personalizedFeedResult.map(_videoIdOf).where((id) => id.isNotEmpty).toSet();

      // Load more queries (fetch total queries including previous + 3 new ones)
      // Then filter out duplicates
      final result = await homeRecommendationService.getPersonalizedFeed(
        profileName: event.profileName,
        serviceType: event.serviceType,
        resultsPerQuery: 3,
        queryLimit: state.personalizedFeedQueryOffset +
            3, // Get all queries including new ones
        // Page 2+ continues the SmartTube native Home walk; the
        // search-accumulation path ignores `page` (it grows via
        // queryLimit above), so this is safe for every service.
        page: 2,
      );

      result.fold(
        (failure) {
          if (!emit.isDone) {
            emit(state.copyWith(
              isLoadingMorePersonalizedFeed: false,
              hasMorePersonalizedContent: false,
            ));
          }
        },
        (items) {
          // Filter out duplicates
          final uniqueItems = items.where((item) {
            final videoId = _videoIdOf(item);
            return !existingVideoIds.contains(videoId);
          }).toList();

          if (!emit.isDone) {
            final updatedList = [
              ...state.personalizedFeedResult,
              ...uniqueItems
            ];
            unawaited(_saveFeedDiskCache(updatedList));
            emit(state.copyWith(
              personalizedFeedResult: updatedList,
              personalizedFeedDisplayCount: updatedList.length,
              isLoadingMorePersonalizedFeed: false,
              hasMorePersonalizedContent: uniqueItems.isNotEmpty,
              personalizedFeedQueryOffset:
                  state.personalizedFeedQueryOffset + 3,
            ));
          }
        },
      );
    });
  }

  /// Stable id for dedupe across heterogeneous feed items (NewPipeSearchItem,
  /// TrendingResp). Shorts arrive as /shorts/{id}, everything else as ?v={id}.
  String _videoIdOf(dynamic item) {
    final url = item.url as String? ?? '';
    if (url.contains('/shorts/')) {
      return url.split('/shorts/').last.split('?').first.split('/').first;
    }
    return (item.videoId as String?) ?? url.split('v=').last.split('&').first;
  }

  // Tracks videos already shown in the Home personalized feed during this app
  // run so pull-to-refresh surfaces unseen videos first (MeeTube seenOnRefresh).
  // Does not touch SavedBloc / ContinueWatchingRow.
  final Set<String> _seenOnHomeRefresh = <String>{};

  Future<void> _fetchPersonalizedFeed(
    dynamic event,
    Emitter<TrendingState> emit, {
    bool isManualRefresh = false,
  }) async {
    // Keep the loaded status (and any disk-cached items on screen) during a
    // background refresh; only show the skeleton when there is nothing yet.
    if (state.personalizedFeedResult.isEmpty) {
      emit(state.copyWith(fetchPersonalizedFeedStatus: ApiStatus.loading));
    }

    if (isManualRefresh && state.personalizedFeedResult.isNotEmpty) {
      for (final existing in state.personalizedFeedResult) {
        final id = _videoIdOf(existing);
        if (id.isNotEmpty) _seenOnHomeRefresh.add(id);
      }
      // Cap growth across many refreshes in a long session.
      if (_seenOnHomeRefresh.length > 400) {
        _seenOnHomeRefresh.clear();
      }
    }

    // Initial load: fetch 4 queries worth of content
    final result = await homeRecommendationService.getPersonalizedFeed(
      profileName: event.profileName,
      serviceType: event.serviceType,
      resultsPerQuery: 3,
      queryLimit: 4,
      page: 1,
    );

    result.fold(
      (failure) {
        if (!emit.isDone) {
          emit(state.copyWith(
            fetchPersonalizedFeedStatus: ApiStatus.error,
          ));
        }
      },
      (items) {
        if (!emit.isDone) {
          var finalItems = items;
          if (isManualRefresh && _seenOnHomeRefresh.isNotEmpty) {
            final unseen = items.where((item) {
              final id = _videoIdOf(item);
              return id.isEmpty || !_seenOnHomeRefresh.contains(id);
            }).toList();
            if (unseen.length >= 3) {
              finalItems = unseen;
            } else {
              // Everything on this page was already seen — reset so Home never
              // turns sparse or blank.
              _seenOnHomeRefresh.clear();
            }
          }
          unawaited(_saveFeedDiskCache(finalItems));
          emit(state.copyWith(
            personalizedFeedResult: finalItems,
            fetchPersonalizedFeedStatus: ApiStatus.loaded,
            personalizedFeedDisplayCount: finalItems.length.clamp(0, 10),
            hasMorePersonalizedContent: true,
            personalizedFeedQueryOffset: 4, // Track that we've loaded 4 queries
            personalizedFeedLastFetched: DateTime.now(),
          ));
        }
      },
    );
  }

  Future<void> _fetchPipedTrendingInfo(dynamic event, Emitter<TrendingState> emit) async {
    emit(state.copyWith(fetchTrendingStatus: ApiStatus.loading));

    final result = await trendingService.getTrendingData(
        region: event.region ?? settingsBloc.state.defaultRegion);

    final _state = result.fold(
        (MainFailure failure) =>
            state.copyWith(fetchTrendingStatus: ApiStatus.error),
        (List<TrendingResp> resp) => state.copyWith(
            trendingResult: resp,
            fetchTrendingStatus: ApiStatus.loaded,
            trendingLastFetched: DateTime.now()));
    emit(_state);
  }

  Future<void> _fetchInvidiousTrendingInfo(dynamic event, Emitter<TrendingState> emit) async {
    emit(state.copyWith(fetchInvidiousTrendingStatus: ApiStatus.loading));

    final result = await trendingService.getInvidiousTrendingData(
        region: settingsBloc.state.defaultRegion);
    final _state = result.fold(
        (MainFailure failure) =>
            state.copyWith(fetchInvidiousTrendingStatus: ApiStatus.error),
        (List<InvidiousTrendingResp> resp) => state.copyWith(
            invidiousTrendingResult: resp,
            fetchInvidiousTrendingStatus: ApiStatus.loaded,
            invidiousTrendingLastFetched: DateTime.now()));
    emit(_state);
  }

  Future<void> _fetchNewPipeTrendingInfo(dynamic event, Emitter<TrendingState> emit) async {
    emit(state.copyWith(fetchNewPipeTrendingStatus: ApiStatus.loading));

    final result = await trendingService.getNewPipeTrendingData(
        region: settingsBloc.state.defaultRegion);
    final _state = result.fold(
        (MainFailure failure) =>
            state.copyWith(fetchNewPipeTrendingStatus: ApiStatus.error),
        (List<NewPipeTrendingResp> resp) => state.copyWith(
            newPipeTrendingResult: resp,
            fetchNewPipeTrendingStatus: ApiStatus.loaded,
            lastUsedRegion: settingsBloc.state.defaultRegion,
            newPipeTrendingLastFetched: DateTime.now()));
    emit(_state);
  }

  // --- Personalized feed disk cache ---------------------------------------
  // The in-memory cache dies with the process, so every cold start showed
  // a skeleton until GrayJay answered. Persist the last feed locally and
  // hydrate from it on start (see GetPersonalizedFeed handler).
  static const _feedCacheKey = 'personalized_feed_cache_v1';
  static const _feedCacheTsKey = 'personalized_feed_cache_ts_v1';

  Future<List<NewPipeSearchItem>?> _loadFeedDiskCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_feedCacheKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw) as List<dynamic>;
      final items = decoded
          .map((e) => NewPipeSearchItem.fromJson(e as Map<String, dynamic>))
          .toList();
      return items.isEmpty ? null : items;
    } catch (_) {
      return null;
    }
  }

  Future<DateTime?> _loadFeedDiskCacheTime() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_feedCacheTsKey);
      return raw == null ? null : DateTime.tryParse(raw);
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveFeedDiskCache(List<dynamic> items) async {
    try {
      final typed = items.whereType<NewPipeSearchItem>().take(40).toList();
      if (typed.isEmpty) return;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          _feedCacheKey, jsonEncode(typed.map((e) => e.toJson()).toList()));
      await prefs.setString(
          _feedCacheTsKey, DateTime.now().toIso8601String());
    } catch (_) {
      // Best-effort cache: failures must never break the feed.
      return;
    }
  }

  @override
  Future<void> close() {
    _settingsSubscription?.cancel();
    return super.close();
  }
}
