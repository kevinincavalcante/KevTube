import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_live_chat_resp.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_watch_resp.dart';

/// Playback-only channel to the SmartTube (MediaServiceCore) engine.
///
/// Feed, search, comments, channels and the FUTO login keep going through
/// the GrayJay channel; this channel only resolves stream info for the
/// player when the SmartTube service is selected.
class SmartTubeChannel {
  static const _channel = MethodChannel('com.fazilvk.fluxtube/smarttube');

  static Future<NewPipeWatchResp> getStreamInfo(String videoId) async {
    final raw = await _channel.invokeMethod<String>(
      'getStreamInfo',
      {'id': videoId},
    );
    if (raw == null) throw Exception('Null response from SmartTube getStreamInfo');
    return _decodeJson(raw, NewPipeWatchResp.fromJson);
  }

  static Future<NewPipeWatchResp> getStreamInfoFast(String videoId) async {
    final raw = await _channel.invokeMethod<String>(
      'getStreamInfoFast',
      {'id': videoId},
    );
    if (raw == null) throw Exception('Null response from SmartTube getStreamInfoFast');
    return _decodeJson(raw, NewPipeWatchResp.fromJson);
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
}

Future<T> _decodeJson<T>(
    String raw, T Function(Map<String, dynamic>) fromJson) {
  if (raw.length < 32 * 1024) {
    return Future.value(fromJson(jsonDecode(raw) as Map<String, dynamic>));
  }
  return Isolate.run(() => fromJson(jsonDecode(raw) as Map<String, dynamic>));
}
