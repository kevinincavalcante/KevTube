import 'dart:convert';
import 'dart:developer' as dev;
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:fluxtube/core/services/log_collector.dart';
import 'package:fluxtube/domain/channel/models/newpipe/newpipe_channel_resp.dart';
import 'package:fluxtube/domain/search/models/newpipe/newpipe_search_resp.dart';
import 'package:fluxtube/domain/trending/models/newpipe/newpipe_trending_resp.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_comments_resp.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_watch_resp.dart';
import 'package:fluxtube/infrastructure/grayjay/grayjay_channel.dart';
import 'package:fluxtube/infrastructure/smarttube/smarttube_channel.dart';

/// Platform channel for communicating with NewPipe Extractor on Android,
/// or strictly with the embedded GrayJay QuickJS engine when
/// [useGrayJayPrimary] is enabled (no automatic cross-engine fallback).
class NewPipeChannel {
  static const _channel = MethodChannel('com.fazilvk.fluxtube/newpipe');

  /// When true on Android, extraction routes strictly through FUTO's GrayJay
  /// plugin (without silently falling back to NewPipe Extractor).
  static bool useGrayJayPrimary = true;

  /// When true on Android, stream resolution (`getStreamInfo*`) routes
  /// through the SmartTube (MediaServiceCore) engine instead. Everything
  /// else (feed, search, comments, channels) keeps routing through GrayJay,
  /// so the FUTO login continues to drive those surfaces regardless of the
  /// selected playback source.
  static bool useSmartTubePlayback = true;
  static final Map<String, Future<NewPipeWatchResp>> _inFlightSmartTube = {};

  static bool _isGrayJayToken(String? token) =>
      token != null && token.startsWith('gj_page_');

  static Future<T> _route<T>(
    String opName,
    Future<T> Function() grayJayCall,
    Future<T> Function() newPipeCall,
  ) async {
    final sw = Stopwatch()..start();
    if (useGrayJayPrimary && Platform.isAndroid) {
      try {
        final result = await grayJayCall();
        sw.stop();
        LogCollector().log(
          '[KevTube] GrayJay $opName OK (${sw.elapsedMilliseconds}ms)',
          tag: 'GRAYJAY',
        );
        return result;
      } catch (e) {
        sw.stop();
        final msg = '[KevTube] GrayJay $opName failed (${sw.elapsedMilliseconds}ms): $e';
        dev.log(msg);
        LogCollector().log(msg, tag: 'GRAYJAY');
        rethrow;
      }
    }
    try {
      final result = await newPipeCall();
      sw.stop();
      LogCollector().log(
        '[KevTube] NewPipe $opName OK (${sw.elapsedMilliseconds}ms)',
        tag: 'NEWPIPE',
      );
      return result;
    } catch (e) {
      sw.stop();
      final msg = '[KevTube] NewPipe $opName failed (${sw.elapsedMilliseconds}ms): $e';
      dev.log(msg);
      LogCollector().log(msg, tag: 'NEWPIPE');
      rethrow;
    }
  }

  // Cache for stream URLs with TTL (5 minutes)
  static final Map<String, _CachedStreamInfo> _streamCache = {};
  static const _cacheTtl = Duration(minutes: 5);

  /// Check if NewPipe Extractor is available on this platform.
  /// Returns true on Android, false on iOS/other platforms.
  static Future<bool> get isAvailable async {
    if (!Platform.isAndroid) {
      return false;
    }
    try {
      final result = await _channel.invokeMethod<bool>('isAvailable');
      return result ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// YouTube intermittently blocks *anonymous* watch access from an IP:
  /// NewPipeExtractor then fails every stream request with
  /// `SignInConfirmNotBotException` (`LOGIN_REQUIRED: "Sign in to confirm
  /// that you're not a bot"`), while search/suggestions keep working and
  /// the PoToken-minting engines (GrayJay, SmartTube) are unaffected on
  /// the same IP. When that specific block is detected, playback falls
  /// back to the SmartTube engine for [_newPipeBotBlockTtl] instead of
  /// failing every video; the fallback is logged (NEWPIPE tag) and the
  /// NewPipe route is retried again once the window expires.
  static const _newPipeBotBlockTtl = Duration(minutes: 10);
  static DateTime? _newPipeBotBlockedUntil;

  static bool get _newPipeBotBlocked {
    final until = _newPipeBotBlockedUntil;
    return until != null && DateTime.now().isBefore(until);
  }

  static bool _isNewPipeBotBlock(Object e) {
    final msg = e.toString();
    return msg.contains('LOGIN_REQUIRED') ||
        msg.contains('SignInConfirmNotBot') ||
        msg.contains('not a bot');
  }

  static void _logNewPipeBotFallback(String videoId) {
    LogCollector().log(
      '[KevTube] NewPipe bot-blocked (LOGIN_REQUIRED) for $videoId; '
      'using SmartTube playback fallback',
      tag: 'NEWPIPE',
    );
  }

  static Future<NewPipeWatchResp> _newPipeStreamInfoWithFallback(
    String opName,
    String videoId, {
    required bool fast,
  }) async {
    if (_newPipeBotBlocked) {
      _logNewPipeBotFallback(videoId);
      return _smartTubeStreamInfo(opName, videoId, fast: fast);
    }
    final sw = Stopwatch()..start();
    try {
      final resp = fast
          ? await _getNewPipeStreamInfoFast(videoId)
          : await _getNewPipeStreamInfo(videoId);
      sw.stop();
      LogCollector().log(
        '[KevTube] NewPipe $opName OK (${sw.elapsedMilliseconds}ms)',
        tag: 'NEWPIPE',
      );
      return resp;
    } catch (e) {
      sw.stop();
      final msg =
          '[KevTube] NewPipe $opName failed (${sw.elapsedMilliseconds}ms): $e';
      dev.log(msg);
      LogCollector().log(msg, tag: 'NEWPIPE');
      if (!_isNewPipeBotBlock(e)) {
        rethrow;
      }
      _newPipeBotBlockedUntil = DateTime.now().add(_newPipeBotBlockTtl);
      _logNewPipeBotFallback(videoId);
      try {
        return await _smartTubeStreamInfo(opName, videoId, fast: fast);
      } catch (_) {
        throw Exception(
          "YouTube temporarily blocked anonymous NewPipe playback from this IP "
          '(LOGIN_REQUIRED: "Sign in to confirm that you\'re not a bot"). '
          'Wait a while, switch network (Wi-Fi / mobile data), or select '
          'the SmartTube or GrayJay service in Settings.',
        );
      }
    }
  }

  /// Get video stream info including metadata and stream URLs
  static Future<NewPipeWatchResp> getStreamInfo(String videoId) async {
    if (useSmartTubePlayback && Platform.isAndroid) {
      return _smartTubeStreamInfo('getStreamInfo($videoId)', videoId, fast: false);
    }
    if (!useGrayJayPrimary && Platform.isAndroid) {
      return _newPipeStreamInfoWithFallback(
        'getStreamInfo($videoId)',
        videoId,
        fast: false,
      );
    }
    return _route(
      'getStreamInfo($videoId)',
      () async {
        final resp = await GrayJayChannel.getStreamInfo(videoId);
        if ((resp.videoStreams?.isEmpty ?? true) &&
            (resp.videoOnlyStreams?.isEmpty ?? true) &&
            (resp.hlsUrl == null || resp.hlsUrl!.isEmpty) &&
            (resp.dashMpdUrl == null || resp.dashMpdUrl!.isEmpty)) {
          throw Exception('GrayJay returned no playable streams');
        }
        _streamCache[videoId] = _CachedStreamInfo(resp, DateTime.now());
        return resp;
      },
      () => _getNewPipeStreamInfo(videoId),
    );
  }

  static Future<NewPipeWatchResp> _getNewPipeStreamInfo(String videoId) async {
    try {
      final result = await _channel.invokeMethod<String>(
        'getStreamInfo',
        {'id': videoId},
      );
      if (result == null) {
        throw PlatformException(
          code: 'NULL_RESULT',
          message: 'No data returned from NewPipe Extractor',
        );
      }
      final resp = await _decodeJson(result, NewPipeWatchResp.fromJson);
      // Cache the result
      _streamCache[videoId] = _CachedStreamInfo(resp, DateTime.now());
      return resp;
    } on PlatformException catch (e) {
      throw Exception('Failed to get stream info: ${e.message}');
    }
  }

  /// Get video stream info fast (essential data only - no related videos).
  /// Use this for faster initial playback. Fetches related videos separately.
  /// Falls back to regular getStreamInfo if fast method is not available.
  static Future<NewPipeWatchResp> getStreamInfoFast(String videoId) async {
    // Check cache first
    final cached = _streamCache[videoId];
    if (cached != null && !cached.isExpired(_cacheTtl)) {
      return cached.data;
    }

    if (useSmartTubePlayback && Platform.isAndroid) {
      return _smartTubeStreamInfo('getStreamInfoFast($videoId)', videoId,
          fast: true);
    }

    if (!useGrayJayPrimary && Platform.isAndroid) {
      return _newPipeStreamInfoWithFallback(
        'getStreamInfoFast($videoId)',
        videoId,
        fast: true,
      );
    }

    return _route(
      'getStreamInfoFast($videoId)',
      () async {
        final resp = await GrayJayChannel.getStreamInfoFast(videoId);
        if ((resp.videoStreams?.isEmpty ?? true) &&
            (resp.videoOnlyStreams?.isEmpty ?? true) &&
            (resp.hlsUrl == null || resp.hlsUrl!.isEmpty) &&
            (resp.dashMpdUrl == null || resp.dashMpdUrl!.isEmpty)) {
          throw Exception('GrayJay returned no playable streams');
        }
        _streamCache[videoId] = _CachedStreamInfo(resp, DateTime.now());
        return resp;
      },
      () => _getNewPipeStreamInfoFast(videoId),
    );
  }

  /// Stream resolution through the SmartTube (MediaServiceCore) engine,
  /// with the same playable-stream validation and caching as the other
  /// routes. Throws on failure. Also used as the logged fallback when
  /// NewPipe hits YouTube's anonymous-IP bot block (see
  /// [_newPipeStreamInfoWithFallback]).
  static Future<NewPipeWatchResp> _smartTubeStreamInfo(
      String opName, String videoId,
      {required bool fast}) async {
    final existing = _inFlightSmartTube[videoId];
    if (existing != null) {
      return existing;
    }
    final future = _fetchSmartTubeStreamInfo(opName, videoId, fast: fast);
    _inFlightSmartTube[videoId] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightSmartTube[videoId], future)) {
        _inFlightSmartTube.remove(videoId);
      }
    }
  }

  static Future<NewPipeWatchResp> _fetchSmartTubeStreamInfo(
      String opName, String videoId,
      {required bool fast}) async {
    const maxAttempts = 2;
    Object? lastError;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      final sw = Stopwatch()..start();
      try {
        final resp = fast
            ? await SmartTubeChannel.getStreamInfoFast(videoId)
            : await SmartTubeChannel.getStreamInfo(videoId);
        if ((resp.videoStreams?.isEmpty ?? true) &&
            (resp.videoOnlyStreams?.isEmpty ?? true) &&
            (resp.hlsUrl == null || resp.hlsUrl!.isEmpty) &&
            (resp.dashMpdUrl == null || resp.dashMpdUrl!.isEmpty)) {
          throw Exception('SmartTube returned no playable streams');
        }
        _streamCache[videoId] = _CachedStreamInfo(resp, DateTime.now());
        sw.stop();
        LogCollector().log(
          '[KevTube] SmartTube $opName OK (attempt $attempt, ${sw.elapsedMilliseconds}ms)',
          tag: 'SMARTTUBE',
        );
        return resp;
      } catch (e) {
        sw.stop();
        lastError = e;
        final msg =
            '[KevTube] SmartTube $opName failed (attempt $attempt/$maxAttempts, ${sw.elapsedMilliseconds}ms): $e';
        dev.log(msg);
        LogCollector().log(msg, tag: 'SMARTTUBE');
        if (attempt < maxAttempts) {
          await Future.delayed(const Duration(milliseconds: 350));
        }
      }
    }

    // Automatic fallback when SmartTube fails both attempts (e.g. cold-start
    // identity/cipher hiccup or transient 404): try GrayJay, then NewPipe.
    if (useGrayJayPrimary && Platform.isAndroid) {
      try {
        LogCollector().log(
          '[KevTube] SmartTube $opName exhausted retries; falling back to GrayJay',
          tag: 'SMARTTUBE',
        );
        final resp = fast
            ? await GrayJayChannel.getStreamInfoFast(videoId)
            : await GrayJayChannel.getStreamInfo(videoId);
        if ((resp.videoStreams?.isNotEmpty ?? false) ||
            (resp.videoOnlyStreams?.isNotEmpty ?? false) ||
            (resp.hlsUrl?.isNotEmpty ?? false) ||
            (resp.dashMpdUrl?.isNotEmpty ?? false)) {
          _streamCache[videoId] = _CachedStreamInfo(resp, DateTime.now());
          return resp;
        }
      } catch (e) {
        LogCollector().log(
          '[KevTube] GrayJay fallback for $opName failed: $e',
          tag: 'GRAYJAY',
        );
      }
    }

    throw lastError ?? Exception('SmartTube $opName failed');
  }

  static Future<NewPipeWatchResp> _getNewPipeStreamInfoFast(String videoId) async {
    try {
      final result = await _channel.invokeMethod<String>(
        'getStreamInfoFast',
        {'id': videoId},
      );
      if (result == null) {
        throw PlatformException(
          code: 'NULL_RESULT',
          message: 'No data returned from NewPipe Extractor',
        );
      }
      final resp = await _decodeJson(result, NewPipeWatchResp.fromJson);
      // Cache the result
      _streamCache[videoId] = _CachedStreamInfo(resp, DateTime.now());
      return resp;
    } on MissingPluginException {
      // Fall back to regular getStreamInfo if fast method is not available
      // This can happen if native code hasn't been rebuilt
      return _getNewPipeStreamInfo(videoId);
    } on PlatformException catch (e) {
      throw Exception('Failed to get stream info: ${e.message}');
    }
  }

  /// Get cached stream info if available and not expired
  static NewPipeWatchResp? getCachedStreamInfo(String videoId) {
    final cached = _streamCache[videoId];
    if (cached != null && !cached.isExpired(_cacheTtl)) {
      return cached.data;
    }
    return null;
  }

  /// Pre-fetch stream info for a video (e.g., from thumbnails)
  static Future<void> prefetchStreamInfo(String videoId) async {
    // Check if already cached
    final cached = _streamCache[videoId];
    if (cached != null && !cached.isExpired(_cacheTtl)) {
      return;
    }

    try {
      await getStreamInfoFast(videoId);
    } catch (_) {
      // Silently fail for prefetch - it's just an optimization
    }
  }

  /// Clear expired cache entries
  static void clearExpiredCache() {
    _streamCache.removeWhere((_, cached) => cached.isExpired(_cacheTtl));
  }

  /// Clear all cache
  static void clearCache() {
    _streamCache.clear();
  }

  /// Get trending videos for a specific region.
  ///
  /// [kioskId], when given, picks a specific YouTube kiosk category instead
  /// of the extractor's default one — see [HomeCategory] for the exact ids.
  static Future<List<NewPipeTrendingResp>> getTrending(
    String region, {
    String? kioskId,
  }) async {
    try {
      final result = await _channel.invokeMethod<String>(
        'getTrending',
        {
          'region': region,
          if (kioskId != null) 'kioskId': kioskId,
        },
      );
      if (result == null) {
        throw PlatformException(
          code: 'NULL_RESULT',
          message: 'No data returned from NewPipe Extractor',
        );
      }
      final json = jsonDecode(result) as Map<String, dynamic>;
      final videos = json['videos'] as List<dynamic>?;
      if (videos == null) return [];
      return videos
          .map((v) => NewPipeTrendingResp.fromJson(v as Map<String, dynamic>))
          .toList();
    } on PlatformException catch (e) {
      throw Exception('Failed to get trending: ${e.message}');
    }
  }

  static bool _isSmartTubeToken(String? token) =>
      token != null && token.startsWith('st:');

  /// Search for videos, channels, or playlists
  static Future<NewPipeSearchResp> search({
    required String query,
    required String filter,
    String? nextPage,
  }) async {
    if ((useSmartTubePlayback && Platform.isAndroid) &&
        (nextPage == null || _isSmartTubeToken(nextPage))) {
      final sw = Stopwatch()..start();
      try {
        final resp = await SmartTubeChannel.search(
          query: query,
          filter: filter,
          nextPage: nextPage,
        );
        sw.stop();
        LogCollector().log(
          '[KevTube] SmartTube search($query) OK (${sw.elapsedMilliseconds}ms)',
          tag: 'SMARTTUBE',
        );
        return resp;
      } catch (e) {
        sw.stop();
        LogCollector().log(
          '[KevTube] SmartTube search($query) failed (${sw.elapsedMilliseconds}ms): $e; falling back',
          tag: 'SMARTTUBE',
        );
        if (nextPage != null) rethrow;
      }
    }
    if (nextPage != null && !_isGrayJayToken(nextPage)) {
      return _newPipeSearch(query: query, filter: filter, nextPage: nextPage);
    }
    return _route(
      'search($query)',
      () => GrayJayChannel.search(query: query, filter: filter, nextPage: nextPage),
      () => _newPipeSearch(query: query, filter: filter, nextPage: nextPage),
    );
  }

  static Future<NewPipeSearchResp> _newPipeSearch({
    required String query,
    required String filter,
    String? nextPage,
  }) async {
    try {
      final result = await _channel.invokeMethod<String>(
        'search',
        {
          'query': query,
          'filter': filter,
          if (nextPage != null) 'nextPage': nextPage,
        },
      );
      if (result == null) {
        throw PlatformException(
          code: 'NULL_RESULT',
          message: 'No data returned from NewPipe Extractor',
        );
      }
      return await _decodeJson(result, NewPipeSearchResp.fromJson);
    } on PlatformException catch (e) {
      throw Exception('Failed to search: ${e.message}');
    }
  }

  /// Get search suggestions for autocomplete
  static Future<List<String>> getSearchSuggestions(String query) async {
    if (useSmartTubePlayback && Platform.isAndroid) {
      final sw = Stopwatch()..start();
      try {
        final suggestions = await SmartTubeChannel.getSearchSuggestions(query);
        sw.stop();
        LogCollector().log(
          '[KevTube] SmartTube getSearchSuggestions($query) OK (${sw.elapsedMilliseconds}ms)',
          tag: 'SMARTTUBE',
        );
        return suggestions;
      } catch (e) {
        sw.stop();
        LogCollector().log(
          '[KevTube] SmartTube getSearchSuggestions($query) failed (${sw.elapsedMilliseconds}ms): $e; falling back',
          tag: 'SMARTTUBE',
        );
      }
    }
    return _route(
      'getSearchSuggestions',
      () => GrayJayChannel.getSearchSuggestions(query),
      () async {
        try {
          final result = await _channel.invokeMethod<String>(
            'getSearchSuggestions',
            {'query': query},
          );
          if (result == null) return [];
          final json = jsonDecode(result) as List<dynamic>;
          return json.map((s) => s.toString()).toList();
        } on PlatformException catch (e) {
          throw Exception('Failed to get suggestions: ${e.message}');
        }
      },
    );
  }

  /// Get channel info and videos
  /// Channel pages with the SmartTube service selected go straight to the
  /// NewPipe Extractor. The GrayJay plugin builds channel pages from the
  /// YouTube HTML with English-only parsers: it requests the page with
  /// PREF hl=en (so the server serves creator-provided English title
  /// variants), cannot parse localized counts ("111 mil" → 111), and its
  /// tabs call previously broke on typed values (now fixed). Channel data
  /// is public, so the logged FUTO session adds nothing there, and the
  /// extractor follows the device locale (pt-BR).
  static bool get _channelViaExtractor =>
      useSmartTubePlayback && Platform.isAndroid;

  /// MeetTube-style header enrichment: the @handle, the localized subscriber
  /// line, the video-count line and the short bio, from one anonymous InnerTube
  /// WEB browse. Returns null on any failure - the header then falls back to
  /// the extractor's raw data.
  static Future<NewPipeChannelHeaderInfo?> getChannelHeaderInfo(
    String channelId,
  ) async {
    try {
      final result = await _channel.invokeMethod<String>(
        'getChannelHeaderInfo',
        {'channelId': channelId},
      );
      if (result == null) return null;
      final json = jsonDecode(result) as Map<String, dynamic>;
      return NewPipeChannelHeaderInfo.fromJson(json);
    } catch (e) {
      LogCollector().log(
        '[KevTube] NewPipe getChannelHeaderInfo($channelId) failed: $e',
        tag: 'NEWPIPE',
      );
      return null;
    }
  }

  static Future<NewPipeChannelResp> getChannel(String channelId) async {
    if (_channelViaExtractor) {
      final sw = Stopwatch()..start();
      try {
        final result = await _channel.invokeMethod<String>(
          'getChannel',
          {'id': channelId},
        );
        if (result == null) {
          throw PlatformException(
            code: 'NULL_RESULT',
            message: 'No data returned from NewPipe Extractor',
          );
        }
        final resp =
            await _decodeJson(result, NewPipeChannelResp.fromJson);
        sw.stop();
        LogCollector().log(
          '[KevTube] NewPipe getChannel($channelId) OK (${sw.elapsedMilliseconds}ms)',
          tag: 'NEWPIPE',
        );
        return resp;
      } catch (e) {
        sw.stop();
        LogCollector().log(
          '[KevTube] NewPipe getChannel($channelId) failed (${sw.elapsedMilliseconds}ms): $e; using GrayJay fallback',
          tag: 'NEWPIPE',
        );
      }
    }
    return _route(
      'getChannel($channelId)',
      () => GrayJayChannel.getChannel(channelId),
      () async {
        try {
          final result = await _channel.invokeMethod<String>(
            'getChannel',
            {'id': channelId},
          );
          if (result == null) {
            throw PlatformException(
              code: 'NULL_RESULT',
              message: 'No data returned from NewPipe Extractor',
            );
          }
          return await _decodeJson(result, NewPipeChannelResp.fromJson);
        } on PlatformException catch (e) {
          throw Exception('Failed to get channel: ${e.message}');
        }
      },
    );
  }

  /// Get comments for a video
  /// Comments. With the SmartTube service selected they come from the
  /// SmartTube engine — the same source as the live chat — falling back to
  /// GrayJay when it fails. Without SmartTube, GrayJay-primary routing
  /// applies as before.
  static Future<NewPipeCommentsResp> getComments(String videoId) async {
    if (useSmartTubePlayback && Platform.isAndroid) {
      final sw = Stopwatch()..start();
      try {
        final resp = await SmartTubeChannel.getComments(videoId);
        sw.stop();
        LogCollector().log(
          '[KevTube] SmartTube getComments($videoId) OK (${sw.elapsedMilliseconds}ms)',
          tag: 'SMARTTUBE',
        );
        return resp;
      } catch (e) {
        sw.stop();
        final msg =
            '[KevTube] SmartTube getComments($videoId) failed (${sw.elapsedMilliseconds}ms): $e; using GrayJay fallback';
        dev.log(msg);
        LogCollector().log(msg, tag: 'SMARTTUBE');
      }
    }
    return _route(
      'getComments($videoId)',
      () => GrayJayChannel.getComments(videoId),
      () async {
        try {
          final result = await _channel.invokeMethod<String>(
            'getComments',
            {'id': videoId},
          );
          if (result == null) {
            throw PlatformException(
              code: 'NULL_RESULT',
              message: 'No data returned from NewPipe Extractor',
            );
          }
          return await _decodeJson(result, NewPipeCommentsResp.fromJson);
        } on PlatformException catch (e) {
          throw Exception('Failed to get comments: ${e.message}');
        }
      },
    );
  }

  /// Get more comments (pagination). Continuation tokens are engine-local:
  /// GrayJay tokens (`gj_page_*`) only work in GrayJay, SmartTube/innertube
  /// tokens only in SmartTube. With SmartTube selected, non-GrayJay tokens
  /// route there; the NewPipe extractor stays as a last resort for
  /// non-SmartTube services. There is no GrayJay fallback here because a
  /// SmartTube continuation cannot be replayed against GrayJay.
  static Future<NewPipeCommentsResp> getMoreComments({
    required String videoId,
    required String nextPage,
  }) async {
    if (_isGrayJayToken(nextPage)) {
      return GrayJayChannel.getMoreComments(videoId: videoId, nextPage: nextPage);
    }
    if (useSmartTubePlayback && Platform.isAndroid) {
      final sw = Stopwatch()..start();
      try {
        final resp =
            await SmartTubeChannel.getComments(videoId, continuation: nextPage);
        sw.stop();
        LogCollector().log(
          '[KevTube] SmartTube getMoreComments($videoId) OK (${sw.elapsedMilliseconds}ms)',
          tag: 'SMARTTUBE',
        );
        return resp;
      } catch (e) {
        sw.stop();
        final msg =
            '[KevTube] SmartTube getMoreComments($videoId) failed (${sw.elapsedMilliseconds}ms): $e';
        dev.log(msg);
        LogCollector().log(msg, tag: 'SMARTTUBE');
      }
    }
    try {
      final result = await _channel.invokeMethod<String>(
        'getMoreComments',
        {
          'id': videoId,
          'nextPage': nextPage,
        },
      );
      if (result == null) {
        throw PlatformException(
          code: 'NULL_RESULT',
          message: 'No data returned from NewPipe Extractor',
        );
      }
      return await _decodeJson(result, NewPipeCommentsResp.fromJson);
    } on PlatformException catch (e) {
      throw Exception('Failed to get more comments: ${e.message}');
    }
  }

  /// Get comment replies. Same token rules as [getMoreComments]: the token
  /// decides the engine, SmartTube tokens route through SmartTube when that
  /// service is selected.
  static Future<NewPipeCommentsResp> getCommentReplies({
    required String videoId,
    required String repliesPage,
  }) async {
    if (_isGrayJayToken(repliesPage)) {
      return GrayJayChannel.getCommentReplies(repliesPage: repliesPage);
    }
    if (useSmartTubePlayback && Platform.isAndroid) {
      final sw = Stopwatch()..start();
      try {
        final resp = await SmartTubeChannel.getCommentReplies(repliesPage);
        sw.stop();
        LogCollector().log(
          '[KevTube] SmartTube getCommentReplies($videoId) OK (${sw.elapsedMilliseconds}ms)',
          tag: 'SMARTTUBE',
        );
        return resp;
      } catch (e) {
        sw.stop();
        final msg =
            '[KevTube] SmartTube getCommentReplies($videoId) failed (${sw.elapsedMilliseconds}ms): $e';
        dev.log(msg);
        LogCollector().log(msg, tag: 'SMARTTUBE');
      }
    }
    try {
      final result = await _channel.invokeMethod<String>(
        'getCommentReplies',
        {
          'id': videoId,
          'repliesPage': repliesPage,
        },
      );
      if (result == null) {
        throw PlatformException(
          code: 'NULL_RESULT',
          message: 'No data returned from NewPipe Extractor',
        );
      }
      return await _decodeJson(result, NewPipeCommentsResp.fromJson);
    } on PlatformException catch (e) {
      throw Exception('Failed to get comment replies: ${e.message}');
    }
  }

  /// Get channel tab content (shorts, playlists, etc.) by tab URL
  static Future<NewPipeChannelResp> getChannelTab(
    String tabUrl, {
    String? tabId,
    List<String>? contentFilters,
  }) async {
    if (_channelViaExtractor) {
      final sw = Stopwatch()..start();
      try {
        final result = await _channel.invokeMethod<String>(
          'getChannelTab',
          {
            'url': tabUrl,
            if (tabId != null) 'id': tabId,
            if (contentFilters != null) 'contentFilters': contentFilters,
          },
        );
        if (result == null) {
          throw PlatformException(
            code: 'NULL_RESULT',
            message: 'No data returned from NewPipe Extractor',
          );
        }
        final resp =
            await _decodeJson(result, NewPipeChannelResp.fromJson);
        sw.stop();
        LogCollector().log(
          '[KevTube] NewPipe getChannelTab($tabId) OK (${sw.elapsedMilliseconds}ms)',
          tag: 'NEWPIPE',
        );
        return resp;
      } catch (e) {
        sw.stop();
        LogCollector().log(
          '[KevTube] NewPipe getChannelTab($tabId) failed (${sw.elapsedMilliseconds}ms): $e; using GrayJay fallback',
          tag: 'NEWPIPE',
        );
      }
    }
    return _route(
      'getChannelTab($tabId)',
      () => GrayJayChannel.getChannelTab(tabUrl, tabId: tabId),
      () async {
        try {
          final result = await _channel.invokeMethod<String>(
            'getChannelTab',
            {
              'url': tabUrl,
              if (tabId != null) 'id': tabId,
              if (contentFilters != null) 'contentFilters': contentFilters,
            },
          );
          if (result == null) {
            throw PlatformException(
              code: 'NULL_RESULT',
              message: 'No data returned from NewPipe Extractor',
            );
          }
          return await _decodeJson(result, NewPipeChannelResp.fromJson);
        } on PlatformException catch (e) {
          throw Exception('Failed to get channel tab: ${e.message}');
        }
      },
    );
  }

  /// Get more channel tab content (pagination)
  static Future<NewPipeChannelResp> getChannelTabWithPagination(
    String tabUrl, {
    required String nextPage,
    String? tabId,
    List<String>? contentFilters,
  }) async {
    if (_isGrayJayToken(nextPage)) {
      return GrayJayChannel.getChannelTab(tabUrl, tabId: tabId, nextPage: nextPage);
    }
    if (_channelViaExtractor) {
      final sw = Stopwatch()..start();
      try {
        final result = await _channel.invokeMethod<String>(
          'getChannelTab',
          {
            'url': tabUrl,
            if (tabId != null) 'id': tabId,
            if (contentFilters != null) 'contentFilters': contentFilters,
            'nextPage': nextPage,
          },
        );
        if (result == null) {
          throw PlatformException(
            code: 'NULL_RESULT',
            message: 'No data returned from NewPipe Extractor',
          );
        }
        final resp =
            await _decodeJson(result, NewPipeChannelResp.fromJson);
        sw.stop();
        LogCollector().log(
          '[KevTube] NewPipe getChannelTab($tabId) page OK (${sw.elapsedMilliseconds}ms)',
          tag: 'NEWPIPE',
        );
        return resp;
      } catch (e) {
        sw.stop();
        LogCollector().log(
          '[KevTube] NewPipe getChannelTab($tabId) page failed (${sw.elapsedMilliseconds}ms): $e',
          tag: 'NEWPIPE',
        );
      }
    }
    try {
      final result = await _channel.invokeMethod<String>(
        'getChannelTab',
        {
          'url': tabUrl,
          if (tabId != null) 'id': tabId,
          if (contentFilters != null) 'contentFilters': contentFilters,
          'nextPage': nextPage,
        },
      );
      if (result == null) {
        throw PlatformException(
          code: 'NULL_RESULT',
          message: 'No data returned from NewPipe Extractor',
        );
      }
      return await _decodeJson(result, NewPipeChannelResp.fromJson);
    } on PlatformException catch (e) {
      throw Exception('Failed to get more channel tab content: ${e.message}');
    }
  }
}

/// Cache entry for stream info with timestamp
class _CachedStreamInfo {
  final NewPipeWatchResp data;
  final DateTime timestamp;

  _CachedStreamInfo(this.data, this.timestamp);

  bool isExpired(Duration ttl) {
    return DateTime.now().difference(timestamp) > ttl;
  }
}

/// Stream/channel/comment payloads can run to hundreds of KB; decoding them on
/// the UI isolate shows up as dropped frames when a screen opens.
Future<T> _decodeJson<T>(
    String raw, T Function(Map<String, dynamic>) fromJson) {
  if (raw.length < 32 * 1024) {
    return Future.value(fromJson(jsonDecode(raw) as Map<String, dynamic>));
  }
  return Isolate.run(() => fromJson(jsonDecode(raw) as Map<String, dynamic>));
}
