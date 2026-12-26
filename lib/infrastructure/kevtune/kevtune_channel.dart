import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:fluxtube/domain/kevtune/kevtune_models.dart';

typedef KevTunePlaybackCallback = void Function({
  required String? videoId,
  required bool playing,
  required bool buffering,
  required int positionMs,
  required int durationMs,
  String? codec,
  int bitrateKbps,
  int sampleRateHz,
});

/// Platform channel for KEVTUNE (hybrid YouTube Music `WEB_REMIX` API +
/// dedicated Media3 audio-only ExoPlayer).
class KevTuneChannel {
  static const MethodChannel _channel =
      MethodChannel('com.fazilvk.fluxtube/kevtune');

  static bool _handlerRegistered = false;
  static KevTunePlaybackCallback? onPlaybackState;
  static void Function(String? videoId)? onTrackEnded;
  static void Function(String? videoId, String message)? onPlaybackError;
  // Network-recovery wait (MeetTube semantics): the engine keeps retrying and
  // resumes on its own; the UI shows a gentle "waiting" notice meanwhile.
  static void Function(String? videoId, String message)? onPlaybackWaiting;
  static void Function(String message)? onDebugLog;
  static void Function(String rawJson)? onDownloadsChanged;
  static void Function(String? videoId, String message)? onDownloadError;

  static void ensureCallbacksRegistered() {
    if (_handlerRegistered) return;
    _handlerRegistered = true;
    _channel.setMethodCallHandler((call) async {
      final args = call.arguments is Map
          ? call.arguments as Map<dynamic, dynamic>
          : null;
      switch (call.method) {
        case 'onPlaybackState':
          onPlaybackState?.call(
            videoId: args?['videoId'] as String?,
            playing: args?['playing'] == true,
            buffering: args?['buffering'] == true,
            positionMs: (args?['positionMs'] as num?)?.toInt() ?? 0,
            durationMs: (args?['durationMs'] as num?)?.toInt() ?? 0,
            codec: args?['codec'] as String?,
            bitrateKbps: (args?['bitrateKbps'] as num?)?.toInt() ?? 0,
            sampleRateHz: (args?['sampleRateHz'] as num?)?.toInt() ?? 0,
          );
        case 'onTrackEnded':
          onTrackEnded?.call(args?['videoId'] as String?);
        case 'onPlaybackError':
          onPlaybackError?.call(
            args?['videoId'] as String?,
            (args?['message'] as String?) ?? 'Playback error',
          );
        case 'onPlaybackWaiting':
          onPlaybackWaiting?.call(
            args?['videoId'] as String?,
            (args?['message'] as String?) ?? 'Waiting for the network…',
          );
        case 'onDebugLog':
          final msg = args?['message'] as String?;
          if (msg != null && msg.isNotEmpty) onDebugLog?.call(msg);
        case 'onDownloadsChanged':
          final raw = call.arguments as String?;
          if (raw != null && raw.isNotEmpty) onDownloadsChanged?.call(raw);
        case 'onDownloadError':
          onDownloadError?.call(
            args?['videoId'] as String?,
            (args?['message'] as String?) ?? 'Download error',
          );
      }
    });
  }

  static Future<KevTuneAuthStatus> getAuthStatus() async {
    try {
      final raw = await _channel.invokeMethod<String>('getAuthStatus');
      if (raw == null) return KevTuneAuthStatus.anonymous;
      return KevTuneAuthStatus.fromJson(
          jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return KevTuneAuthStatus.anonymous;
    }
  }

  static Future<KevTuneHomePage> getHome({
    String? params,
    String? continuation,
  }) async {
    final raw = await _channel.invokeMethod<String>('getHome', {
      if (params != null) 'params': params,
      if (continuation != null) 'continuation': continuation,
    });
    if (raw == null) return const KevTuneHomePage();
    return KevTuneHomePage.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  static Future<List<KevTuneShelf>> getExplore() async {
    final raw = await _channel.invokeMethod<String>('getExplore');
    if (raw == null) return const [];
    final json = jsonDecode(raw) as Map<String, dynamic>;
    return (json['shelves'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(KevTuneShelf.fromJson)
        .toList();
  }

  static Future<KevTuneLibraryResult> getLibrary() async {
    final raw = await _channel.invokeMethod<String>('getLibrary');
    if (raw == null) {
      return const KevTuneLibraryResult(mode: 'anonymous', shelves: []);
    }
    return KevTuneLibraryResult.fromJson(
        jsonDecode(raw) as Map<String, dynamic>);
  }

  static Future<List<KevTuneShelf>> browse(
    String browseId, {
    String? params,
  }) async {
    final page = await browsePage(browseId, params: params);
    return page.shelves;
  }

  /// Fetches page 1 of a playlist/album/artist page plus an optional
  /// continuation token for InterTune-style incremental scrolling.
  static Future<KevTuneBrowsePage> browsePage(
    String browseId, {
    String? params,
  }) async {
    final raw = await _channel.invokeMethod<String>('browse', {
      'browseId': browseId,
      if (params != null) 'params': params,
    });
    if (raw == null) return const KevTuneBrowsePage();
    final json = jsonDecode(raw) as Map<String, dynamic>;
    return KevTuneBrowsePage.fromJson(json);
  }

  /// Fetches the next incremental chunk of playlist items.
  static Future<KevTuneContinuationPage> browseContinuation(    String continuation,
  ) async {
    final raw = await _channel.invokeMethod<String>('browseContinuation', {
      'continuation': continuation,
    });
    if (raw == null) return const KevTuneContinuationPage();
    final json = jsonDecode(raw) as Map<String, dynamic>;
    return KevTuneContinuationPage.fromJson(json);
  }

  static Future<List<KevTuneShelf>> search(
    String query, {
    String filter = 'all',
  }) async {
    final raw = await _channel.invokeMethod<String>('search', {
      'query': query,
      'filter': filter,
    });
    if (raw == null) return const [];
    final json = jsonDecode(raw) as Map<String, dynamic>;
    return (json['shelves'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(KevTuneShelf.fromJson)
        .toList();
  }

  static Future<KevTuneSuggestions> getSuggestions(String input) async {
    final raw = await _channel.invokeMethod<String>('getSuggestions', {
      'input': input,
    });
    if (raw == null) return const KevTuneSuggestions();
    return KevTuneSuggestions.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  static Future<List<KevTuneItem>> getRadio(
    String videoId, {
    String? playlistId,
  }) async {
    final raw = await _channel.invokeMethod<String>('getRadio', {
      'videoId': videoId,
      if (playlistId != null) 'playlistId': playlistId,
    });
    if (raw == null) return const [];
    final json = jsonDecode(raw) as Map<String, dynamic>;
    return (json['items'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(KevTuneItem.fromJson)
        .toList();
  }

  static Future<KevTuneLyrics> getLyrics(
    String videoId, {
    String? title,
    String? artist,
    int durationSec = 0,
  }) async {
    final raw = await _channel.invokeMethod<String>('getLyrics', {
      'videoId': videoId,
      if (title != null && title.isNotEmpty) 'title': title,
      if (artist != null && artist.isNotEmpty) 'artist': artist,
      if (durationSec > 0) 'durationSec': durationSec,
    });
    if (raw == null) return const KevTuneLyrics(available: false);
    return KevTuneLyrics.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  static Future<bool> deletePlaylist(String playlistId) async {
    return await _channel.invokeMethod<bool>('deletePlaylist', {
          'playlistId': playlistId,
        }) ??
        false;
  }

  static Future<bool> isLiked(String videoId) async {
    try {
      return await _channel.invokeMethod<bool>('isLiked', {
            'videoId': videoId,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> rate(String videoId, String action) async {
    return await _channel.invokeMethod<bool>('rate', {
          'videoId': videoId,
          'action': action,
        }) ??
        false;
  }

  static Future<bool> savePlaylist(String playlistId, bool save) async {
    return await _channel.invokeMethod<bool>('savePlaylist', {
          'playlistId': playlistId,
          'save': save,
        }) ??
        false;
  }

  /// Account-linked favorite: subscribes/unsubscribes the artist's channel on
  /// the signed-in YouTube Music account (mirrors the YT Music app both ways).
  static Future<bool> subscribeChannel(
    String channelId,
    bool subscribe,
  ) async {
    return await _channel.invokeMethod<bool>('subscribeChannel', {
          'channelId': channelId,
          'subscribe': subscribe,
        }) ??
        false;
  }

  // --- Offline downloads ---

  static Future<KevTuneDownloadsState> getDownloads() async {
    ensureCallbacksRegistered();
    final raw = await _channel.invokeMethod<String>('getDownloads');
    if (raw == null) return const KevTuneDownloadsState();
    return KevTuneDownloadsState.fromJson(
      jsonDecode(raw) as Map<String, dynamic>,
    );
  }

  static Future<int> enqueueDownloads(
    List<Map<String, dynamic>> tracks, {
    Map<String, dynamic>? playlist,
  }) async {
    ensureCallbacksRegistered();
    return await _channel.invokeMethod<int>(
          'enqueueDownloads',
          {
            'tracksJson': jsonEncode(tracks),
            if (playlist != null) 'playlistJson': jsonEncode(playlist),
          },
        ) ??
        0;
  }

  static Future<bool> removeDownload(String videoId) async {
    ensureCallbacksRegistered();
    return await _channel.invokeMethod<bool>(
          'removeDownload',
          {'videoId': videoId},
        ) ??
        false;
  }

  static Future<int> removeDownloads(List<String> videoIds) async {
    ensureCallbacksRegistered();
    return await _channel.invokeMethod<int>(
          'removeDownloads',
          {'videoIdsJson': jsonEncode(videoIds)},
        ) ??
        0;
  }

  static Future<bool> unlinkDownloadPlaylist(String playlistId) async {
    ensureCallbacksRegistered();
    return await _channel.invokeMethod<bool>(
          'unlinkDownloadPlaylist',
          {'playlistId': playlistId},
        ) ??
        false;
  }

  // --- Audio playback ---

  static Future<void> play(String videoId) async {
    ensureCallbacksRegistered();
    await _channel.invokeMethod<bool>('play', {'videoId': videoId});
  }

  /// Read-ahead preload of the next track into the native disk cache so track
  /// transitions start instantly (MeeTube-style `MeeTuneSongCache`).
  static Future<void> preload(String? videoId) async {
    try {
      await _channel.invokeMethod<bool>('preload', {'videoId': videoId});
    } catch (_) {
      // Best-effort optimization.
    }
  }

  static Future<void> resume() async {
    await _channel.invokeMethod<bool>('resume');
  }

  static Future<void> pause() async {
    await _channel.invokeMethod<bool>('pause');
  }

  static Future<void> stop() async {
    await _channel.invokeMethod<bool>('stop');
  }

  static Future<void> seekTo(int positionMs) async {
    await _channel.invokeMethod<bool>('seekTo', {'positionMs': positionMs});
  }

  static Future<void> setSpeed(double speed) async {
    await _channel.invokeMethod<bool>('setSpeed', {'speed': speed});
  }

  static Future<void> setLooping(bool looping) async {
    await _channel.invokeMethod<bool>('setLooping', {'looping': looping});
  }
}
