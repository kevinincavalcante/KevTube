import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:fluxtube/domain/channel/models/newpipe/newpipe_channel_resp.dart';
import 'package:fluxtube/domain/search/models/newpipe/newpipe_search_resp.dart';
import 'package:fluxtube/domain/trending/models/newpipe/newpipe_trending_resp.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_comments_resp.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_watch_resp.dart';

/// Platform channel for communicating with the embedded GrayJay YouTube plugin
/// (QuickJS) on Android, including optional YouTube WebView login.
class GrayJayChannel {
  static const _channel = MethodChannel('com.fazilvk.fluxtube/grayjay');

  static Future<bool> get isAvailable async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('isAvailable') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<bool> getAuthStatus() async {
    if (!Platform.isAndroid) return false;
    try {
      final raw = await _channel.invokeMethod<String>('getAuthStatus');
      if (raw == null) return false;
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return map['isLoggedIn'] == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> startLogin() async {
    if (!Platform.isAndroid) return false;
    final ok = await _channel.invokeMethod<bool>('startLogin');
    return ok == true;
  }

  static Future<bool> logout() async {
    if (!Platform.isAndroid) return false;
    final ok = await _channel.invokeMethod<bool>('logout');
    return ok == true;
  }

  static Future<List<NewPipeTrendingResp>> getHomeFeed() async {
    final raw = await _channel.invokeMethod<String>('getHomeFeed');
    if (raw == null) return [];
    final json = jsonDecode(raw) as Map<String, dynamic>;
    final videos = json['videos'] as List<dynamic>?;
    if (videos == null) return [];
    return videos
        .map((v) => NewPipeTrendingResp.fromJson(v as Map<String, dynamic>))
        .toList();
  }

  static Future<NewPipeChannelResp> getShorts({String? nextPage}) async {
    final raw = await _channel.invokeMethod<String>(
      'getShorts',
      {if (nextPage != null) 'nextPage': nextPage},
    );
    if (raw == null) throw Exception('Null response from GrayJay getShorts');
    return _decodeJson(raw, NewPipeChannelResp.fromJson);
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

  static Future<NewPipeChannelResp> getUserHistory() async {
    final raw = await _channel.invokeMethod<String>('getUserHistory');
    if (raw == null) return NewPipeChannelResp(videos: []);
    return _decodeJson(raw, NewPipeChannelResp.fromJson);
  }

  /// Fetches a playlist (including private playlists and `WL` Watch Later)
  /// using the authenticated FUTO YouTube cookies.
  static Future<String?> getAuthenticatedPlaylist(String playlistId) async {
    return _channel.invokeMethod<String>(
      'getAuthenticatedPlaylist',
      {'id': playlistId},
    );
  }

  /// Adds or removes [videoId] in a YouTube account playlist (e.g. `WL` or
  /// a user `PL...` playlist) via authenticated InnerTube.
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

  /// Creates a private YouTube playlist in the signed-in FUTO account.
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

  /// Subscribes or unsubscribes [channelId] in the signed-in FUTO account.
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

  static Future<NewPipeWatchResp> getStreamInfo(String videoId) async {
    final raw = await _channel.invokeMethod<String>(
      'getStreamInfo',
      {'id': videoId},
    );
    if (raw == null) throw Exception('Null response from GrayJay getStreamInfo');
    return _decodeJson(raw, NewPipeWatchResp.fromJson);
  }

  static Future<NewPipeWatchResp> getStreamInfoFast(String videoId) async {
    final raw = await _channel.invokeMethod<String>(
      'getStreamInfoFast',
      {'id': videoId},
    );
    if (raw == null) throw Exception('Null response from GrayJay getStreamInfoFast');
    return _decodeJson(raw, NewPipeWatchResp.fromJson);
  }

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
    if (raw == null) throw Exception('Null response from GrayJay search');
    return _decodeJson(raw, NewPipeSearchResp.fromJson);
  }

  static Future<List<String>> getSearchSuggestions(String query) async {
    final raw = await _channel.invokeMethod<String>(
      'getSearchSuggestions',
      {'query': query},
    );
    if (raw == null) return [];
    final json = jsonDecode(raw) as List<dynamic>;
    return json.map((s) => s.toString()).toList();
  }

  static Future<NewPipeChannelResp> getChannel(String channelId) async {
    final raw = await _channel.invokeMethod<String>(
      'getChannel',
      {'id': channelId},
    );
    if (raw == null) throw Exception('Null response from GrayJay getChannel');
    return _decodeJson(raw, NewPipeChannelResp.fromJson);
  }

  static Future<NewPipeChannelResp> getChannelTab(
    String tabUrl, {
    String? tabId,
    String? nextPage,
  }) async {
    final raw = await _channel.invokeMethod<String>(
      'getChannelTab',
      {
        'url': tabUrl,
        if (tabId != null) 'id': tabId,
        if (nextPage != null) 'nextPage': nextPage,
      },
    );
    if (raw == null) throw Exception('Null response from GrayJay getChannelTab');
    return _decodeJson(raw, NewPipeChannelResp.fromJson);
  }

  static Future<NewPipeCommentsResp> getComments(String videoId) async {
    final raw = await _channel.invokeMethod<String>(
      'getComments',
      {'id': videoId},
    );
    if (raw == null) throw Exception('Null response from GrayJay getComments');
    return _decodeJson(raw, NewPipeCommentsResp.fromJson);
  }

  static Future<NewPipeCommentsResp> getMoreComments({
    required String videoId,
    required String nextPage,
  }) async {
    final raw = await _channel.invokeMethod<String>(
      'getMoreComments',
      {
        'id': videoId,
        'nextPage': nextPage,
      },
    );
    if (raw == null) throw Exception('Null response from GrayJay getMoreComments');
    return _decodeJson(raw, NewPipeCommentsResp.fromJson);
  }

  static Future<NewPipeCommentsResp> getCommentReplies({
    required String repliesPage,
  }) async {
    final raw = await _channel.invokeMethod<String>(
      'getCommentReplies',
      {'repliesPage': repliesPage},
    );
    if (raw == null) throw Exception('Null response from GrayJay getCommentReplies');
    return _decodeJson(raw, NewPipeCommentsResp.fromJson);
  }
}

Future<T> _decodeJson<T>(
    String raw, T Function(Map<String, dynamic>) fromJson) {
  if (raw.length < 32 * 1024) {
    return Future.value(fromJson(jsonDecode(raw) as Map<String, dynamic>));
  }
  return Isolate.run(() => fromJson(jsonDecode(raw) as Map<String, dynamic>));
}
