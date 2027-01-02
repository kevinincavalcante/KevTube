import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:fluxtube/core/services/log_collector.dart';
import 'package:fluxtube/domain/channel/models/newpipe/newpipe_channel_resp.dart';
import 'package:fluxtube/domain/search/models/newpipe/newpipe_search_resp.dart';
import 'package:fluxtube/domain/trending/models/newpipe/newpipe_trending_resp.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_comments_resp.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_live_chat_resp.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_watch_resp.dart';

/// Channel to the SmartTube (MediaServiceCore) engine.
///
/// Stream info (player), the live chat and the comments panels route here
/// when the SmartTube service is selected; feed, home, search, channels and
/// the FUTO login keep going through the GrayJay channel.
class SmartTubeChannel {
  static const _channel = MethodChannel('com.fazilvk.fluxtube/smarttube');

  static Future<NewPipeWatchResp> getStreamInfo(String videoId) async {
    final raw = await _channel.invokeMethod<String>(
      'getStreamInfo',
      {'id': videoId},
    );
    if (raw == null) throw Exception('Null response from SmartTube getStreamInfo');
    _logClient(videoId, raw);
    return _decodeJson(raw, NewPipeWatchResp.fromJson);
  }

  static Future<NewPipeWatchResp> getStreamInfoFast(String videoId) async {
    final raw = await _channel.invokeMethod<String>(
      'getStreamInfoFast',
      {'id': videoId},
    );
    if (raw == null) throw Exception('Null response from SmartTube getStreamInfoFast');
    _logClient(videoId, raw);
    return _decodeJson(raw, NewPipeWatchResp.fromJson);
  }

  /// The engine stamps the issuing client (and whether the FUTO login
  /// cookies were applied) into its JSON; surfacing both in the in-app
  /// console makes client-bound media rejections (HTTP 403 on every
  /// format of one client) and signed-out fallbacks diagnosable without
  /// logcat.
  static void _logClient(String videoId, String raw) {
    final match = RegExp(r'"client":"([^"]+)"').firstMatch(raw);
    if (match != null) {
      final signedIn = RegExp(r'"signedIn":(true|false)').firstMatch(raw);
      final attempts = RegExp(r'"attempts":"([^"]*)"').firstMatch(raw);
      LogCollector().log(
        '[KevTube] SmartTube resolved $videoId via client=${match.group(1)} '
        'signedIn=${signedIn?.group(1) ?? "?"} '
        'attempts=${attempts?.group(1) ?? "?"}',
        tag: 'SMARTTUBE',
      );
    }
  }

  /// First live-chat page for [videoId] (resolves the chat continuation
  /// from the watch page engine-side).
  static Future<LiveChatPage> getLiveChatStart(String videoId) async {
    final raw = await _channel.invokeMethod<String>(
      'getLiveChatStart',
      {'id': videoId},
    );
    if (raw == null) throw Exception('Null response from SmartTube getLiveChatStart');
    return _decodeJson(raw, LiveChatPage.fromJson);
  }

  /// Next live-chat page for an opaque continuation token.
  static Future<LiveChatPage> getLiveChat(String continuation) async {
    final raw = await _channel.invokeMethod<String>(
      'getLiveChat',
      {'continuation': continuation},
    );
    if (raw == null) throw Exception('Null response from SmartTube getLiveChat');
    return _decodeJson(raw, LiveChatPage.fromJson);
  }

  /// First comment page for [videoId], or the next page when [continuation]
  /// is set (tokens are engine-local: only feed SmartTube continuations
  /// back into this method).
  static Future<NewPipeCommentsResp> getComments(
    String videoId, {
    String? continuation,
  }) async {
    final raw = await _channel.invokeMethod<String>(
      'getComments',
      {'id': videoId, 'continuation': continuation},
    );
    if (raw == null) throw Exception('Null response from SmartTube getComments');
    return _decodeJson(raw, NewPipeCommentsResp.fromJson);
  }

  /// Replies for a token taken from a SmartTube comment's `repliesPage`.
  static Future<NewPipeCommentsResp> getCommentReplies(String replyKey) async {
    final raw = await _channel.invokeMethod<String>(
      'getCommentReplies',
      {'repliesPage': replyKey},
    );
    if (raw == null) {
      throw Exception('Null response from SmartTube getCommentReplies');
    }
    return _decodeJson(raw, NewPipeCommentsResp.fromJson);
  }

  /// Whether comment writes (create/reply/rate/delete via MediaServiceCore,
  /// backed by the complementary FUTO WebSession cookies) are available.
  static Future<({bool signedIn, bool canCreate})> getCommentWriteStatus(
    String videoId,
  ) async {
    try {
      final raw = await _channel.invokeMethod<String>(
        'getCommentWriteStatus',
        {'id': videoId},
      );
      if (raw == null) return (signedIn: false, canCreate: false);
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return (
        signedIn: map['signedIn'] == true,
        canCreate: map['canCreate'] == true,
      );
    } catch (_) {
      return (signedIn: false, canCreate: false);
    }
  }

  /// Posts a new top-level comment using MediaServiceCore (same as LiTube).
  static Future<NewPipeComment?> createComment({
    required String videoId,
    required String text,
  }) async {
    final raw = await _channel.invokeMethod<String>(
      'createComment',
      {'id': videoId, 'text': text},
    );
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final commentMap = map['comment'] as Map<String, dynamic>?;
    return commentMap != null ? NewPipeComment.fromJson(commentMap) : null;
  }

  /// Replies to [parentCommentId] using MediaServiceCore (same as LiTube).
  static Future<NewPipeComment?> replyToComment({
    required String videoId,
    required String parentCommentId,
    required String text,
  }) async {
    final raw = await _channel.invokeMethod<String>(
      'replyToComment',
      {'id': videoId, 'parentId': parentCommentId, 'text': text},
    );
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final commentMap = map['comment'] as Map<String, dynamic>?;
    return commentMap != null ? NewPipeComment.fromJson(commentMap) : null;
  }

  /// Deletes a comment owned by the signed-in user.
  static Future<bool> deleteComment(String commentId) async {
    final ok = await _channel.invokeMethod<bool>(
      'deleteComment',
      {'commentId': commentId},
    );
    return ok == true;
  }

  /// Rates a comment: `'LIKE'`, `'UNLIKE'`, `'DISLIKE'`, or `'UNDISLIKE'`.
  static Future<bool> rateComment({
    required String commentId,
    required String vote,
  }) async {
    final ok = await _channel.invokeMethod<bool>(
      'rateComment',
      {'commentId': commentId, 'vote': vote},
    );
    return ok == true;
  }

  /// Native InnerTube Home feed via SmartTube V2 (`loadHome(HOME)`).
  /// One page of the native SmartTube Home feed plus its continuation
  /// token (`st:`-prefixed, engine-local). Pass [continuation] back for
  /// the next page. Previously the token was dropped here, which capped
  /// the home feed at its first page forever.
  static Future<(List<NewPipeTrendingResp>, String?)> getHomeFeed({
    String? continuation,
  }) async {
    final raw = await _channel.invokeMethod<String>(
      'getHomeFeed',
      {'continuation': continuation},
    );
    if (raw == null) return (<NewPipeTrendingResp>[], null);
    final json = jsonDecode(raw) as Map<String, dynamic>;
    final videos = json['videos'] as List<dynamic>?;
    if (videos == null) return (<NewPipeTrendingResp>[], null);
    return (
      videos
          .map((v) => NewPipeTrendingResp.fromJson(v as Map<String, dynamic>))
          .toList(),
      json['nextPage'] as String?,
    );
  }

  /// Personalized YouTube Web Home filter chips (`Música`, `Mixes`,
  /// `Notícias`, etc.) from `FEwhat_to_watch` using the user's web session
  /// cookies. Returns `[]` when no web session is active.
  static Future<List<({String title, String token})>> getHomeChips() async {
    try {
      final raw = await _channel.invokeMethod<String>('getHomeChips');
      if (raw == null) return const [];
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final chips = json['chips'] as List<dynamic>?;
      if (chips == null) return const [];
      final out = <({String title, String token})>[];
      for (final c in chips) {
        if (c is! Map<String, dynamic>) continue;
        final title = (c['title'] as String?)?.trim() ?? '';
        final token = (c['token'] as String?)?.trim() ?? '';
        if (title.isNotEmpty && token.isNotEmpty) {
          out.add((title: title, token: token));
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// Loads or paginates a YouTube Web Home filter chip feed for [continuation].
  static Future<(List<NewPipeTrendingResp>, String?)> getHomeChipFeed(
    String continuation, {
    bool includeMixes = false,
  }) async {
    final raw = await _channel.invokeMethod<String>(
      'getHomeChipFeed',
      {
        'continuation': continuation,
        'includeMixes': includeMixes,
      },
    );
    if (raw == null) return (<NewPipeTrendingResp>[], null);
    final json = jsonDecode(raw) as Map<String, dynamic>;
    final videos = json['videos'] as List<dynamic>?;
    if (videos == null) return (<NewPipeTrendingResp>[], null);
    return (
      videos
          .map((v) => NewPipeTrendingResp.fromJson(v as Map<String, dynamic>))
          .toList(),
      json['nextPage'] as String?,
    );
  }

  /// Native InnerTube Shorts feed via SmartTube V2 (`loadHome(SHORTS)`).
  /// Continuation tokens returned by this call carry the `st:` prefix.
  static Future<NewPipeChannelResp> getShorts({String? nextPage}) async {
    final raw = await _channel.invokeMethod<String>(
      'getShorts',
      {if (nextPage != null) 'nextPage': nextPage},
    );
    if (raw == null) throw Exception('Null response from SmartTube getShorts');
    return _decodeJson(raw, NewPipeChannelResp.fromJson);
  }

  /// Authenticated Shorts feed via SmartTube TV OAuth2 (TV `FEsubscriptions`
  /// + `default` Shorts + infinite `reel_watch_sequence`).
  /// Continuation tokens returned by this call carry the `tv:` prefix.
  static Future<NewPipeChannelResp> getTvShorts({String? nextPage}) async {
    final raw = await _channel.invokeMethod<String>(
      'getTvShorts',
      {if (nextPage != null) 'nextPage': nextPage},
    );
    if (raw == null) {
      throw Exception('Null response from SmartTube getTvShorts');
    }
    return _decodeJson(raw, NewPipeChannelResp.fromJson);
  }

  /// Fast native InnerTube search via SmartTube V2 (`loadSearchLight`).
  /// Continuation tokens returned by this call carry the `st:` prefix.
  static Future<NewPipeSearchResp> search({
    required String query,
    required String filter,
    String? nextPage,
  }) async {
    final raw = await _channel.invokeMethod<String>(
      'search',
      {
        'query': query,
        'filter': filter,
        if (nextPage != null) 'nextPage': nextPage,
      },
    );
    if (raw == null) {
      throw Exception('Null response from SmartTube search');
    }
    return _decodeJson(raw, NewPipeSearchResp.fromJson);
  }

  /// Returns the signed-in Google account's YouTube search history
  /// (via TV OAuth2 `clients1.google.com` or Web cookies), or `[]` when
  /// signed out. Never falls back to anonymous trending queries.
  static Future<List<String>> getAccountSearchHistory() async {
    try {
      final raw = await _channel.invokeMethod<String>('getAccountSearchHistory');
      if (raw == null) return [];
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .map((s) => s.toString())
          .where((s) => s.trim().isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// Fast direct autocomplete suggestions via signed-in suggest / `suggestqueries.google.com`.
  static Future<List<String>> getSearchSuggestions(String query) async {
    final raw = await _channel.invokeMethod<String>(
      'getSearchSuggestions',
      {'query': query},
    );
    if (raw == null) return [];
    final decoded = jsonDecode(raw) as List<dynamic>;
    return decoded.map((s) => s.toString()).toList();
  }

  /// True when a SmartTube TV OAuth2 refresh token is stored on-device.
  static Future<bool> getTvAuthStatus() async {
    try {
      return await _channel.invokeMethod<bool>('getTvAuthStatus') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Starts YouTube TV OAuth2 device-code login (`youtube.com/activate`).
  static Future<TvDeviceCode> startTvLogin() async {
    final raw = await _channel.invokeMethod<String>('startTvLogin');
    if (raw == null) throw Exception('Null response from SmartTube startTvLogin');
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return TvDeviceCode(
      userCode: map['userCode'] as String,
      deviceCode: map['deviceCode'] as String,
      verificationUrl:
          (map['verificationUrl'] as String?) ?? 'https://www.google.com/device',
      intervalSec: (map['intervalSec'] as num?)?.toInt() ?? 5,
      expiresInSec: (map['expiresInSec'] as num?)?.toInt() ?? 1800,
    );
  }

  /// Single non-blocking poll for device-code authorization.
  /// Returns `'authorized'`, `'pending'`, `'slow_down'`, `'expired'`, `'denied'` or `'error'`.
  static Future<String> pollTvLogin(String deviceCode) async {
    final raw = await _channel.invokeMethod<String>(
      'pollTvLogin',
      {'deviceCode': deviceCode},
    );
    if (raw == null) return 'error';
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (map['status'] as String?) ?? 'error';
  }

  static Future<void> logoutTv() async {
    await _channel.invokeMethod<bool>('logoutTv');
  }

  /// Personalized YouTube TV Home feed (`browseId: "default"`) authenticated
  /// via SmartTube TV OAuth2. Continuation tokens carry the `tv:` prefix.
  static Future<(List<NewPipeTrendingResp>, String?)> getTvHomeFeed({
    String? continuation,
  }) async {
    final raw = await _channel.invokeMethod<String>(
      'getTvHomeFeed',
      {if (continuation != null) 'continuation': continuation},
    );
    if (raw == null) return (<NewPipeTrendingResp>[], null);
    final json = jsonDecode(raw) as Map<String, dynamic>;
    final videos = json['videos'] as List<dynamic>?;
    if (videos == null) return (<NewPipeTrendingResp>[], null);
    return (
      videos
          .map((v) => NewPipeTrendingResp.fromJson(v as Map<String, dynamic>))
          .toList(),
      json['nextPage'] as String?,
    );
  }

  /// Personalized YouTube TV topic feed (`FEtopics_live`, `FEtopics_gaming`,
  /// `FEtopics_news`) authenticated via SmartTube TV OAuth2.
  /// When [includeSubscribedLive] is true, active live streams from the
  /// user's subscriptions come first (`subscribedLiveCount` indicates how many).
  static Future<({List<NewPipeTrendingResp> videos, int subscribedLiveCount})>
      getTvTopicFeed({
    required String browseId,
    bool includeSubscribedLive = false,
  }) async {
    final raw = await _channel.invokeMethod<String>(
      'getTvTopicFeed',
      {
        'browseId': browseId,
        'includeSubscribedLive': includeSubscribedLive,
      },
    );
    if (raw == null) return (videos: <NewPipeTrendingResp>[], subscribedLiveCount: 0);
    final json = jsonDecode(raw) as Map<String, dynamic>;
    final list = json['videos'] as List<dynamic>? ?? const [];
    final subCount = (json['subscribedLiveCount'] as num?)?.toInt() ?? 0;
    return (
      videos: list
          .map((v) => NewPipeTrendingResp.fromJson(v as Map<String, dynamic>))
          .toList(),
      subscribedLiveCount: subCount,
    );
  }

  static Future<List<String>> getUserSubscriptions() async {
    final raw = await _channel.invokeMethod<String>('getUserSubscriptions');
    if (raw == null) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    return list.map((e) => e.toString()).toList();
  }

  static Future<List<String>> getUserPlaylists() async {
    final raw = await _channel.invokeMethod<String>('getUserPlaylists');
    if (raw == null) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    return list.map((e) => e.toString()).toList();
  }

  /// Fast playlist list directly from `FEplaylist_aggregation` (+ `WL`/`LL`).
  static Future<List<Map<String, dynamic>>> getUserPlaylistSummaries() async {
    final raw = await _channel.invokeMethod<String>('getUserPlaylistSummaries');
    if (raw == null) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    return list.whereType<Map<String, dynamic>>().toList();
  }

  static Future<NewPipeChannelResp> getUserHistory() async {
    final raw = await _channel.invokeMethod<String>('getUserHistory');
    if (raw == null) return NewPipeChannelResp(videos: []);
    return _decodeJson(raw, NewPipeChannelResp.fromJson);
  }

  static Future<String?> getAuthenticatedPlaylist(String playlistId) async {
    return _channel.invokeMethod<String>(
      'getAuthenticatedPlaylist',
      {'id': playlistId},
    );
  }

  static Future<List<Map<String, dynamic>>> getPlaylistsForVideo(
    String videoId,
  ) async {
    final raw = await _channel.invokeMethod<String>(
      'getPlaylistsForVideo',
      {'videoId': videoId},
    );
    if (raw == null) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    return list.whereType<Map<String, dynamic>>().toList();
  }

  static Future<bool> editPlaylistVideo({
    required String playlistId,
    required String videoId,
    required bool add,
  }) async {
    final ok = await _channel.invokeMethod<bool>(
      'editPlaylistVideo',
      {
        'playlistId': playlistId,
        'videoId': videoId,
        'add': add,
      },
    );
    return ok == true;
  }

  static Future<String?> createPlaylist({
    required String title,
    String? videoId,
  }) async {
    return _channel.invokeMethod<String>(
      'createPlaylist',
      {
        'title': title,
        if (videoId != null) 'videoId': videoId,
      },
    );
  }

  static Future<bool> deletePlaylist(String playlistId) async {
    final ok = await _channel.invokeMethod<bool>(
      'deletePlaylist',
      {'playlistId': playlistId},
    );
    return ok == true;
  }

  static Future<bool> setSubscribed({
    required String channelId,
    required bool subscribe,
  }) async {
    final ok = await _channel.invokeMethod<bool>(
      'setSubscribed',
      {
        'channelId': channelId,
        'subscribe': subscribe,
      },
    );
    return ok == true;
  }

  static Future<bool> setLike({
    required String videoId,
    required bool like,
  }) async {
    final ok = await _channel.invokeMethod<bool>(
      'setLike',
      {
        'videoId': videoId,
        'like': like,
      },
    );
    return ok == true;
  }

  /// Synchronous persistent-cache read for a channel avatar (native
  /// SharedPreferences-backed [ChannelAvatarResolver]).
  static Future<String?> getCachedChannelAvatar({
    String? channelId,
    String? name,
  }) async {
    try {
      return await _channel.invokeMethod<String>(
        'getCachedChannelAvatar',
        {
          'channelId': channelId,
          'name': name,
        },
      );
    } catch (_) {
      return null;
    }
  }

  /// Lazy channel avatar lookup: returns the cached URL, or performs one
  /// anonymous video-page / channel-search lookup and persists the result.
  /// Returns null when there is no answer right now (retry on a later bind).
  static Future<String?> fetchChannelAvatar({
    String? channelId,
    String? name,
    String? videoId,
  }) async {
    final raw = await _channel.invokeMethod<String>(
      'fetchChannelAvatar',
      {
        'channelId': channelId,
        'name': name,
        'videoId': videoId,
      },
    );
    if (raw == null || raw.isEmpty) return null;
    return raw;
  }

  /// Stores a known avatar URL in the persistent cache (by channel id/name).
  static Future<void> putChannelAvatar({
    String? channelId,
    String? name,
    required String url,
  }) async {
    try {
      await _channel.invokeMethod<bool>(
        'putChannelAvatar',
        {
          'channelId': channelId,
          'name': name,
          'url': url,
        },
      );
    } catch (_) {
      // Non-Android platforms / missing plugin: cache is optional.
    }
  }

  /// Batch-seeds the persistent avatar cache (e.g. from subscribed channels).
  static Future<void> seedChannelAvatars(
    List<Map<String, String?>> entries,
  ) async {
    if (entries.isEmpty) return;
    try {
      await _channel.invokeMethod<int>(
        'seedChannelAvatars',
        {'entries': entries},
      );
    } catch (_) {
      // Non-Android platforms / missing plugin: cache is optional.
    }
  }

  /// Reports playback start and watch-time progress back to the signed-in TV
  /// OAuth2 YouTube account (`videostatsPlaybackUrl` / `videostatsWatchtimeUrl`).
  static Future<bool> reportPlaybackHistory({
    required String videoId,
    required double positionSec,
    required double durationSec,
    bool isStart = false,
    String state = 'playing',
  }) async {
    try {
      return await _channel.invokeMethod<bool>(
            'reportPlaybackHistory',
            {
              'videoId': videoId,
              'positionSec': positionSec,
              'durationSec': durationSec,
              'isStart': isStart,
              'state': state,
            },
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }
}

class TvDeviceCode {
  final String userCode;
  final String deviceCode;
  final String verificationUrl;
  final int intervalSec;
  final int expiresInSec;

  const TvDeviceCode({
    required this.userCode,
    required this.deviceCode,
    required this.verificationUrl,
    required this.intervalSec,
    required this.expiresInSec,
  });
}

Future<T> _decodeJson<T>(
    String raw, T Function(Map<String, dynamic>) fromJson) {
  if (raw.length < 32 * 1024) {
    return Future.value(fromJson(jsonDecode(raw) as Map<String, dynamic>));
  }
  return Isolate.run(() => fromJson(jsonDecode(raw) as Map<String, dynamic>));
}
