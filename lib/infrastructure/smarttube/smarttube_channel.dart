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

  /// Fast direct autocomplete suggestions via `suggestqueries.google.com`.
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
