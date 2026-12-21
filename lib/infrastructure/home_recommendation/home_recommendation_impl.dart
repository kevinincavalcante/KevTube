import 'dart:developer';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:dartz/dartz.dart';
import 'package:fluxtube/core/enums.dart';
import 'package:fluxtube/core/services/onboarding_interests_service.dart';
import 'package:fluxtube/domain/core/failure/main_failure.dart';
import 'package:fluxtube/domain/home_recommendation/home_recommendation_service.dart';
import 'package:fluxtube/domain/search/models/newpipe/newpipe_search_resp.dart';
import 'package:fluxtube/domain/search/search_service.dart';
import 'package:fluxtube/domain/trending/models/newpipe/newpipe_trending_resp.dart';
import 'package:fluxtube/domain/user_preferences/models/user_preferences.dart';
import 'package:fluxtube/domain/user_preferences/user_preferences_service.dart';
import 'package:fluxtube/infrastructure/grayjay/grayjay_channel.dart';
import 'package:fluxtube/infrastructure/smarttube/smarttube_channel.dart';
import 'package:injectable/injectable.dart';

@LazySingleton(as: HomeRecommendationService)
class HomeRecommendationImpl implements HomeRecommendationService {
  final UserPreferencesService userPreferencesService;
  final SearchService searchService;

  HomeRecommendationImpl(this.userPreferencesService, this.searchService);

  // SmartTube native Home pagination state. The engine hands back an
  // opaque continuation per page; page 1 (re)starts the walk, page 2+
  // (TrendingBloc LoadMorePersonalizedFeed) continues it. Seen ids guard
  // against shelf overlap between pages.
  String? _smartTubeHomeNextPage;
  bool _smartTubeHomeExhausted = false;
  bool _smartTubeHomeActive = false;
  final Set<String> _smartTubeHomeSeenIds = {};

  @override
  Future<Either<MainFailure, List<NewPipeSearchItem>>> getPersonalizedFeed({
    required String profileName,
    required String serviceType,
    int resultsPerQuery = 5,
    int queryLimit = 10,
    int page = 1,
  }) async {
    try {
      final stopwatch = Stopwatch()..start();

      // When an on-device engine is active and the user opted into YouTube
      // login, prefer their real personalized YouTube Home feed first. The
      // GrayJay engine (and its login) is present regardless of the selected
      // playback source - e.g. SmartTube only replaces stream resolution -
      // so this must not be gated on the GrayJay *service* alone.
      if (isOnDeviceYouTubeService(serviceType) &&
          await GrayJayChannel.getAuthStatus()) {
        final mapped = await _fetchOnDeviceHomeFeed(serviceType, page: page);
        if (mapped != null) return Right(mapped);
      }

      // SmartTube V2 runs searches natively over OkHttp (parallel-safe);
      // GrayJay runs inside a single-threaded QuickJS mutex so keep its limit low.
      final effectiveQueryLimit = serviceType == YouTubeServices.smarttube.name
          ? math.min(queryLimit, 4)
          : isOnDeviceYouTubeService(serviceType)
              ? math.min(queryLimit, 2)
              : queryLimit;
      final effectiveResultsPerQuery = isOnDeviceYouTubeService(serviceType)
          ? math.max(resultsPerQuery, 10)
          : resultsPerQuery;

      // Get recommended queries based on user history
      final queriesResult = await userPreferencesService.getRecommendedQueries(
        profileName: profileName,
        limit: effectiveQueryLimit,
      );

      final onboardingQueries =
          await OnboardingInterestsService.instance.getSelectedQueries();

      final queries = queriesResult.fold(
        (failure) {
          log('Failed to get recommended queries, using onboarding/defaults');
          if (onboardingQueries.isNotEmpty) {
            return onboardingQueries.take(effectiveQueryLimit).toList();
          }
          return DefaultTopic.defaultTopics
              .take(effectiveQueryLimit)
              .map((t) => t.keyword)
              .toList();
        },
        (queries) {
          if (onboardingQueries.isNotEmpty && queries.isEmpty) {
            return onboardingQueries.take(effectiveQueryLimit).toList();
          }
          if (onboardingQueries.isNotEmpty) {
            final combined = <String>[
              ...onboardingQueries,
              ...queries.where((q) => !onboardingQueries.contains(q)),
            ];
            return combined.take(effectiveQueryLimit).toList();
          }
          return queries.isEmpty
              ? DefaultTopic.defaultTopics
                  .take(effectiveQueryLimit)
                  .map((t) => t.keyword)
                  .toList()
              : queries;
        },
      );

      log('[Recommendation] Fetching personalized feed with ${queries.length} queries in parallel');

      // OPTIMIZATION: Fetch ALL queries in parallel
      final searchResults = await Future.wait(
        queries.map((query) => _searchForQuery(query, serviceType, effectiveResultsPerQuery)),
        eagerError: false,
      );

      // Combine and deduplicate results
      final allResults = <NewPipeSearchItem>[];
      final seenVideoIds = <String>{};

      for (final items in searchResults) {
        for (final item in items) {
          final videoId = _extractVideoId(item);
          if (!seenVideoIds.contains(videoId)) {
            seenVideoIds.add(videoId);
            allResults.add(item);
          }
        }
      }

      stopwatch.stop();
      log('[Recommendation] Fetched ${allResults.length} videos in ${stopwatch.elapsedMilliseconds}ms');

      // Smart shuffle: group by source query, then interleave
      _smartShuffle(allResults, searchResults);

      return Right(allResults);
    } catch (e) {
      log('Error in getPersonalizedFeed: $e');
      return const Left(MainFailure.clientFailure());
    }
  }

  /// Maps one SmartTube home page, dropping ids already seen on earlier
  /// pages of the walk (shelves repeat items across continuations).
  List<NewPipeSearchItem> _mapSmartTubeHomeItems(
      List<NewPipeTrendingResp> items) {
    final mapped = <NewPipeSearchItem>[];
    for (final v in items) {
      final url = v.url ?? '';
      final id = url.contains('/shorts/')
          ? url.split('/').last
          : url.split('v=').last.split('&').first;
      if (id.isEmpty || !_smartTubeHomeSeenIds.add(id)) continue;
      mapped.add(NewPipeSearchItem(
        url: v.url,
        name: v.name,
        thumbnailUrl: v.thumbnailUrl,
        type: v.type ?? 'STREAM',
        uploaderName: v.uploaderName,
        uploaderUrl: v.uploaderUrl,
        uploaderAvatarUrl: v.uploaderAvatarUrl,
        uploaderVerified: v.uploaderVerified,
        duration: v.duration,
        viewCount: v.viewCount,
        uploadDate: v.uploadDate,
        isLive: v.isLive,
        isShort: v.isShort,
        contentAvailability: v.contentAvailability,
      ));
    }
    return mapped;
  }

  /// Tries SmartTube native Home browse first (no QuickJS mutex), falling
  /// back to GrayJay when SmartTube fails or returns empty. Page 1 starts
  /// (or restarts) the SmartTube continuation walk; page 2+ continues it.
  Future<List<NewPipeSearchItem>?> _fetchOnDeviceHomeFeed(
    String serviceType, {
    int page = 1,
  }) async {
    if (serviceType == YouTubeServices.smarttube.name) {
      try {
        // Continuation walk (page 2+ from LoadMorePersonalizedFeed): keep
        // fetching while pages yield only already-seen items (shelf
        // overlap), but never loop unboundedly on a stuck token.
        if (page > 1 && _smartTubeHomeActive) {
          if (_smartTubeHomeExhausted || _smartTubeHomeNextPage == null) {
            return const [];
          }
          var items = <NewPipeSearchItem>[];
          var hops = 0;
          while (items.isEmpty && !_smartTubeHomeExhausted && hops < 3) {
            hops++;
            final (pageItems, next) = await SmartTubeChannel.getHomeFeed(
                continuation: _smartTubeHomeNextPage);
            _smartTubeHomeNextPage = next;
            if (next == null) _smartTubeHomeExhausted = true;
            items = _mapSmartTubeHomeItems(pageItems);
          }
          log('[Recommendation] SmartTube home continuation -> ${items.length} new items');
          return items;
        }
        final (stItems, next) = await SmartTubeChannel.getHomeFeed();
        if (stItems.isNotEmpty) {
          debugPrint('[KevTube] SmartTube getHomeFeed() OK (${stItems.length} items)');
          _smartTubeHomeActive = true;
          _smartTubeHomeNextPage = next;
          _smartTubeHomeExhausted = next == null;
          _smartTubeHomeSeenIds.clear();
          return _mapSmartTubeHomeItems(stItems);
        }
        _smartTubeHomeActive = false;
        debugPrint('[KevTube] SmartTube getHomeFeed() returned 0 items; falling back to GrayJay');
      } catch (e) {
        debugPrint('[KevTube] SmartTube getHomeFeed() failed; falling back to GrayJay: $e');
        if (page > 1 && _smartTubeHomeActive) {
          _smartTubeHomeExhausted = true;
          return const [];
        }
        _smartTubeHomeActive = false;
      }
    }

    try {
      // The GrayJay binding exposes no home continuation: page 2+ ends the
      // walk here (empty success -> bloc marks no-more-content) instead of
      // refetching the identical first page just to dedupe it away.
      if (page > 1) return const [];
      var homeItems = await GrayJayChannel.getHomeFeed();
      if (homeItems.isEmpty) {
        debugPrint('[KevTube] GrayJay getHomeFeed() returned 0 items, retrying once...');
        homeItems = await GrayJayChannel.getHomeFeed();
      }
      if (homeItems.isNotEmpty) {
        debugPrint('[KevTube] GrayJay getHomeFeed() OK (${homeItems.length} items)');
        return homeItems
            .map((v) => NewPipeSearchItem(
                  url: v.url,
                  name: v.name,
                  thumbnailUrl: v.thumbnailUrl,
                  type: v.type ?? 'STREAM',
                  uploaderName: v.uploaderName,
                  uploaderUrl: v.uploaderUrl,
                  uploaderAvatarUrl: v.uploaderAvatarUrl,
                  uploaderVerified: v.uploaderVerified,
                  duration: v.duration,
                  viewCount: v.viewCount,
                  uploadDate: v.uploadDate,
                  isLive: v.isLive,
                  isShort: v.isShort,
                  contentAvailability: v.contentAvailability,
                ))
            .toList();
      }
      debugPrint('[KevTube] GrayJay getHomeFeed() still empty after retry; using local feed');
    } catch (e) {
      debugPrint('[KevTube] GrayJay getHomeFeed() failed: $e');
      log('[Recommendation] GrayJay getHomeFeed failed, falling back to local feed: $e');
    }
    return null;
  }

  /// Search for a single query - used for parallel execution
  Future<List<NewPipeSearchItem>> _searchForQuery(
      String query, String serviceType, int resultsPerQuery) async {
    try {
      if (!isOnDeviceYouTubeService(serviceType)) {
        return [];
      }

      final result = await searchService.getNewPipeSearchResult(
        query: query,
        filter: '',
      );

      return await result.fold(
        (failure) {
          log('Search failed for query: $query');
          return <NewPipeSearchItem>[];
        },
        (searchResp) {
          return searchResp.items
                  ?.where((item) => item.type == "STREAM")
                  .take(resultsPerQuery)
                  .toList() ??
              [];
        },
      );
    } catch (e) {
      log('Error searching for query "$query": $e');
      return [];
    }
  }

  /// Extract video ID from search item
  String _extractVideoId(NewPipeSearchItem item) {
    return item.videoId ??
        item.url?.split('v=').last.split('&').first ??
        '${item.name}_${item.uploaderName}'; // Fallback to title+uploader
  }

  /// Smart shuffle: interleave results from different queries for variety
  void _smartShuffle(
      List<NewPipeSearchItem> allResults, List<List<NewPipeSearchItem>> queryResults) {
    if (allResults.isEmpty || queryResults.isEmpty) return;

    // Create interleaved order
    final interleaved = <NewPipeSearchItem>[];
    final maxLen = queryResults.map((r) => r.length).reduce(math.max);

    for (int i = 0; i < maxLen; i++) {
      for (final queryList in queryResults) {
        if (i < queryList.length) {
          interleaved.add(queryList[i]);
        }
      }
    }

    // Add slight randomization within groups of 3-5
    final random = math.Random();
    for (int i = 0; i < interleaved.length - 1; i += 3) {
      final end = math.min(i + 5, interleaved.length);
      final sublist = interleaved.sublist(i, end);
      sublist.shuffle(random);
      for (int j = 0; j < sublist.length; j++) {
        interleaved[i + j] = sublist[j];
      }
    }

    // Update original list
    allResults.clear();
    // Deduplicate while adding back
    final seen = <String>{};
    for (final item in interleaved) {
      final id = _extractVideoId(item);
      if (!seen.contains(id)) {
        seen.add(id);
        allResults.add(item);
      }
    }
  }

  @override
  Future<Either<MainFailure, List<NewPipeSearchItem>>> getDefaultFeed({
    required String serviceType,
    int limit = 20,
  }) async {
    try {
      final stopwatch = Stopwatch()..start();

      // When an on-device engine is active and the user opted into YouTube
      // login, prefer their real personalized YouTube Home feed first. The
      // GrayJay engine (and its login) is present regardless of the selected
      // playback source - e.g. SmartTube only replaces stream resolution -
      // so this must not be gated on the GrayJay *service* alone.
      if (isOnDeviceYouTubeService(serviceType) &&
          await GrayJayChannel.getAuthStatus()) {
        final mapped = await _fetchOnDeviceHomeFeed(serviceType);
        if (mapped != null) return Right(mapped);
      }

      // Use default trending topics (fewer on-device due to single-threaded QuickJS mutex)
      final topicCount = isOnDeviceYouTubeService(serviceType) ? 2 : 5;
      final perTopic = isOnDeviceYouTubeService(serviceType) ? 10 : 4;
      final topics = DefaultTopic.defaultTopics.take(topicCount).toList();

      log('[Recommendation] Fetching default feed with ${topics.length} topics in parallel');

      // OPTIMIZATION: Fetch ALL topics in parallel
      final searchResults = await Future.wait(
        topics.map((topic) => _searchForQuery(topic.keyword, serviceType, perTopic)),
        eagerError: false,
      );

      // Combine and deduplicate results
      final allResults = <NewPipeSearchItem>[];
      final seenVideoIds = <String>{};

      for (final items in searchResults) {
        for (final item in items) {
          final videoId = _extractVideoId(item);
          if (!seenVideoIds.contains(videoId)) {
            seenVideoIds.add(videoId);
            allResults.add(item);
          }
        }
      }

      stopwatch.stop();
      log('[Recommendation] Fetched ${allResults.length} default videos in ${stopwatch.elapsedMilliseconds}ms');

      // Smart shuffle for variety
      _smartShuffle(allResults, searchResults);

      return Right(allResults.take(limit).toList());
    } catch (e) {
      log('Error in getDefaultFeed: $e');
      return const Left(MainFailure.clientFailure());
    }
  }
}
