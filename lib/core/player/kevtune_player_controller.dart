import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:fluxtube/core/services/audio_handler_service.dart';
import 'package:fluxtube/core/services/log_collector.dart';
import 'package:fluxtube/domain/kevtune/kevtune_models.dart';
import 'package:fluxtube/infrastructure/kevtune/kevtune_channel.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum KevTuneRepeatMode { off, all, one }

/// Global music playback & queue controller for KEVTUNE.
class KevTunePlayerController extends ChangeNotifier {
  static final KevTunePlayerController _instance =
      KevTunePlayerController._internal();
  factory KevTunePlayerController() => _instance;

  KevTunePlayerController._internal() {
    KevTuneChannel.ensureCallbacksRegistered();
    KevTuneChannel.onPlaybackState = _handleNativeState;
    KevTuneChannel.onTrackEnded = _handleTrackEnded;
    KevTuneChannel.onPlaybackError = _handlePlaybackError;
    KevTuneChannel.onPlaybackWaiting = _handlePlaybackWaiting;
    KevTuneChannel.onDebugLog = (msg) => LogCollector().log(msg, tag: 'KEVTUNE');
  }

  final List<KevTuneItem> _queue = [];
  int _currentIndex = -1;
  bool _isPlaying = false;
  bool _isBuffering = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _shuffle = false;
  KevTuneRepeatMode _repeat = KevTuneRepeatMode.off;
  double _speed = 1.0;
  String? _error;
  /// Network-recovery notice from the engine ("Sem internet. A música volta
  /// sozinha…"): cleared as soon as real playback state arrives.
  String? _waitingMessage;
  String? _audioCodec;
  int _audioBitrateKbps = 0;
  int _audioSampleRateHz = 0;

  final Map<String, bool> _likedCache = {};
  final Map<String, KevTuneLyrics> _lyricsCache = {};
  final Set<String> _fetchingLyrics = {};
  final Set<String> _fetchingRadioFor = {};
  int? _pendingShuffleIndex;
  String? _lastPreloadedVideoId;

  static const _historyKey = 'kevtune_play_history';
  static const _maxHistory = 20;

  /// Persists the most recently played tracks locally so Explore can build
  /// MeeTune-style "Because you played" shelves even without a Web login.
  Future<void> _recordHistory(KevTuneItem item) async {
    final vid = item.videoId?.trim() ?? '';
    if (vid.length != 11) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final existing = _decodeHistory(prefs.getString(_historyKey));
      existing.removeWhere((e) => e.videoId == vid);
      existing.insert(0, item);
      if (existing.length > _maxHistory) {
        existing.removeRange(_maxHistory, existing.length);
      }
      final encoded = jsonEncode([
        for (final e in existing)
          {
            'title': e.title,
            if (e.subtitle != null) 'subtitle': e.subtitle,
            if (e.art != null) 'art': e.art,
            'videoId': e.videoId,
            if (e.artist != null) 'artist': e.artist,
            if (e.duration != null) 'duration': e.duration,
            'kind': e.kind,
          },
      ]);
      await prefs.setString(_historyKey, encoded);
    } catch (_) {
      // Best-effort history persistence.
    }
  }

  Future<List<KevTuneItem>> loadRecentHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return _decodeHistory(prefs.getString(_historyKey));
    } catch (_) {
      return const [];
    }
  }

  static List<KevTuneItem> _decodeHistory(String? raw) {
    if (raw == null || raw.isEmpty) return [];
    final decoded = jsonDecode(raw);
    if (decoded is! List) return [];
    return decoded
        .whereType<Map<String, dynamic>>()
        .map(KevTuneItem.fromJson)
        .where((e) => (e.videoId ?? '').length == 11)
        .toList();
  }

  List<KevTuneItem> get queue => List.unmodifiable(_queue);
  int get currentIndex => _currentIndex;
  KevTuneItem? get currentTrack =>
      _currentIndex >= 0 && _currentIndex < _queue.length
          ? _queue[_currentIndex]
          : null;
  bool get hasTrack => currentTrack != null;
  bool get isPlaying => _isPlaying;
  bool get isBuffering => _isBuffering;
  Duration get position => _position;
  Duration get duration => _duration;
  bool get shuffle => _shuffle;
  KevTuneRepeatMode get repeat => _repeat;
  double get speed => _speed;
  String? get error => _error;
  String? get audioCodec => _audioCodec;
  int get audioBitrateKbps => _audioBitrateKbps;
  int get audioSampleRateHz => _audioSampleRateHz;

  /// Index of the currently sung line in [KevTuneLyrics.syncedLines], or -1.
  int activeLyricIndex(String? videoId, Duration pos) {
    final lyrics = lyricsFor(videoId);
    if (lyrics == null || !lyrics.isSynced) return -1;
    final ms = pos.inMilliseconds;
    final lines = lyrics.syncedLines;
    var active = -1;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].timeMs <= ms + 150) {
        active = i;
      } else {
        break;
      }
    }
    return active;
  }

  /// Currently sung lyric line when synced, or first non-empty line otherwise,
  /// for the MeeTune-style live preview under the player title.
  String? firstLyricLine(String? videoId) {
    final lyrics = lyricsFor(videoId);
    if (lyrics == null || !lyrics.available) return null;
    if (lyrics.isSynced) {
      final idx = activeLyricIndex(videoId, _position);
      if (idx >= 0 && idx < lyrics.syncedLines.length) {
        return lyrics.syncedLines[idx].text;
      }
      return lyrics.syncedLines.first.text;
    }
    final text = lyrics.text;
    if (text == null || text.isEmpty) return null;
    for (final raw in text.split('\n')) {
      final line = raw.trim();
      if (line.isNotEmpty) return line;
    }
    return null;
  }

  /// Formatted technical audio readout (e.g. `157 kbps · 48 kHz · Stereo`).
  String get audioSpecLabel {
    final parts = <String>[];
    if (_audioBitrateKbps > 0) parts.add('$_audioBitrateKbps kbps');
    if (_audioSampleRateHz > 0) {
      final khz = _audioSampleRateHz / 1000.0;
      parts.add('${khz == khz.roundToDouble() ? khz.toInt() : khz.toStringAsFixed(1)} kHz');
    }
    if (parts.isNotEmpty) parts.add('Stereo');
    return parts.join('  ·  ');
  }

  bool isTrackLiked(String? videoId) =>
      videoId != null ? (_likedCache[videoId] ?? false) : false;

  KevTuneLyrics? lyricsFor(String? videoId) =>
      videoId != null ? _lyricsCache[videoId] : null;

  bool isLoadingLyrics(String? videoId) =>
      videoId != null && _fetchingLyrics.contains(videoId);

  Future<void> playItem(
    KevTuneItem item, {
    List<KevTuneItem>? queueContext,
    bool autoRadio = true,
  }) async {
    final vid = item.videoId;
    if (vid == null || vid.isEmpty) return;

    _error = null;
    _waitingMessage = null;
    if (queueContext != null && queueContext.isNotEmpty) {
      final playable = queueContext.where((e) => e.isPlayable).toList();
      _queue
        ..clear()
        ..addAll(playable);
      final idx = _queue.indexWhere((e) => e.videoId == vid);
      if (idx >= 0) {
        _currentIndex = idx;
      } else {
        _queue.insert(0, item);
        _currentIndex = 0;
      }
    } else {
      final existingIdx = _queue.indexWhere((e) => e.videoId == vid);
      if (existingIdx >= 0) {
        _currentIndex = existingIdx;
      } else {
        _queue
          ..clear()
          ..add(item);
        _currentIndex = 0;
      }
    }

    _position = Duration.zero;
    _duration = Duration.zero;
    _audioCodec = null;
    _audioBitrateKbps = 0;
    _audioSampleRateHz = 0;
    _pendingShuffleIndex = null;
    _isBuffering = true;
    _isPlaying = false;
    notifyListeners();

    await KevTuneChannel.play(vid);
    unawaited(_recordHistory(item));
    unawaited(_ensureAndSyncMediaSession(item));
    unawaited(_refreshLikeStatus(vid));
    unawaited(loadLyrics(
      vid,
      title: item.title,
      artist: item.artist ?? item.subtitle,
      durationSec: _parseDurationSec(item.duration),
    ));

    if (autoRadio && (_queue.length <= 2 || _currentIndex >= _queue.length - 1)) {
      unawaited(_loadRadioFor(vid, item.playlistId));
    }
    unawaited(_schedulePreloadNext());
  }

  int? _resolveNextIndex({bool pickShuffleIfMissing = false}) {
    if (_queue.isEmpty || _repeat == KevTuneRepeatMode.one) return null;
    if (_shuffle && _queue.length > 1) {
      final pending = _pendingShuffleIndex;
      if (pending != null &&
          pending >= 0 &&
          pending < _queue.length &&
          pending != _currentIndex) {
        return pending;
      }
      if (!pickShuffleIfMissing) return null;
      final rng = Random();
      int nextIdx;
      do {
        nextIdx = rng.nextInt(_queue.length);
      } while (nextIdx == _currentIndex);
      _pendingShuffleIndex = nextIdx;
      return nextIdx;
    }
    if (_currentIndex + 1 < _queue.length) return _currentIndex + 1;
    if (_repeat == KevTuneRepeatMode.all) return 0;
    return null;
  }

  Future<void> _schedulePreloadNext() async {
    final nextIdx = _resolveNextIndex(pickShuffleIfMissing: true);
    final nextVid = (nextIdx != null && nextIdx < _queue.length)
        ? _queue[nextIdx].videoId
        : null;
    if (nextVid == _lastPreloadedVideoId) return;
    _lastPreloadedVideoId = nextVid;
    await KevTuneChannel.preload(nextVid);
  }

  Future<void> _loadRadioFor(String videoId, String? playlistId) async {
    if (!_fetchingRadioFor.add(videoId)) return;
    try {
      final items = await KevTuneChannel.getRadio(
        videoId,
        playlistId: playlistId,
      );
      final existingIds = _queue.map((e) => e.videoId).toSet();
      var added = false;
      for (final r in items) {
        if (r.isPlayable && existingIds.add(r.videoId)) {
          _queue.add(r);
          added = true;
        }
      }
      if (added) {
        notifyListeners();
        unawaited(_schedulePreloadNext());
      }
    } catch (_) {
      // Radio is best-effort.
    } finally {
      _fetchingRadioFor.remove(videoId);
    }
  }

  Future<void> loadLyrics(
    String videoId, {
    String? title,
    String? artist,
    int durationSec = 0,
  }) async {
    if (_lyricsCache.containsKey(videoId) || !_fetchingLyrics.add(videoId)) {
      return;
    }
    notifyListeners();
    try {
      final track = currentTrack?.videoId == videoId ? currentTrack : null;
      final res = await KevTuneChannel.getLyrics(
        videoId,
        title: title ?? track?.title,
        artist: artist ?? track?.artist ?? track?.subtitle,
        durationSec: durationSec > 0
            ? durationSec
            : (_duration.inSeconds > 0
                ? _duration.inSeconds
                : _parseDurationSec(track?.duration)),
      );
      _lyricsCache[videoId] = res;
    } catch (_) {
      _lyricsCache[videoId] = const KevTuneLyrics(available: false);
    } finally {
      _fetchingLyrics.remove(videoId);
      notifyListeners();
    }
  }

  int _parseDurationSec(String? raw) {
    if (raw == null || raw.isEmpty) return 0;
    final parts = raw.trim().split(':').map(int.tryParse).toList();
    if (parts.any((p) => p == null)) return 0;
    if (parts.length == 2) return (parts[0]! * 60) + parts[1]!;
    if (parts.length == 3) {
      return (parts[0]! * 3600) + (parts[1]! * 60) + parts[2]!;
    }
    return 0;
  }

  Future<void> _refreshLikeStatus(String videoId) async {
    final liked = await KevTuneChannel.isLiked(videoId);
    _likedCache[videoId] = liked;
    notifyListeners();
  }

  Future<bool> toggleLike() async {
    final track = currentTrack;
    final vid = track?.videoId;
    if (vid == null) return false;
    final current = _likedCache[vid] ?? false;
    final target = !current;
    _likedCache[vid] = target;
    notifyListeners();
    try {
      await KevTuneChannel.rate(vid, target ? 'like' : 'removelike');
      return true;
    } catch (e) {
      _likedCache[vid] = current;
      _error = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<void> togglePlayPause() async {
    final track = currentTrack;
    if (track == null) return;
    if (_isPlaying) {
      await KevTuneChannel.pause();
    } else if (_error != null) {
      // Retry resolving the current track when the user taps Play after an error.
      await playItem(track, queueContext: _queue, autoRadio: false);
    } else {
      _bindMediaSession();
      await KevTuneChannel.resume();
    }
  }

  Future<void> pause() async {
    if (!hasTrack) return;
    await KevTuneChannel.pause();
  }

  Future<void> stop() async {
    _pendingShuffleIndex = null;
    _lastPreloadedVideoId = null;
    await KevTuneChannel.stop();
    _queue.clear();
    _currentIndex = -1;
    _isPlaying = false;
    _isBuffering = false;
    _position = Duration.zero;
    _duration = Duration.zero;
    _error = null;
    notifyListeners();
  }

  Future<void> seekTo(Duration target) async {
    _position = target;
    notifyListeners();
    await KevTuneChannel.seekTo(target.inMilliseconds);
  }

  Future<void> setSpeed(double newSpeed) async {
    _speed = newSpeed;
    notifyListeners();
    await KevTuneChannel.setSpeed(newSpeed);
  }

  void toggleShuffle() {
    _shuffle = !_shuffle;
    _pendingShuffleIndex = null;
    _lastPreloadedVideoId = null;
    notifyListeners();
    unawaited(_schedulePreloadNext());
  }

  Future<void> cycleRepeat() async {
    _repeat = switch (_repeat) {
      KevTuneRepeatMode.off => KevTuneRepeatMode.all,
      KevTuneRepeatMode.all => KevTuneRepeatMode.one,
      KevTuneRepeatMode.one => KevTuneRepeatMode.off,
    };
    await KevTuneChannel.setLooping(_repeat == KevTuneRepeatMode.one);
    notifyListeners();
    unawaited(_schedulePreloadNext());
  }

  Future<void> skipNext() async {
    if (_queue.isEmpty) return;
    final nextIdx = _resolveNextIndex(pickShuffleIfMissing: true);
    if (nextIdx == null) return;
    _pendingShuffleIndex = null;
    await playItem(_queue[nextIdx], queueContext: _queue, autoRadio: true);
  }

  Future<void> skipPrevious() async {
    if (_queue.isEmpty) return;
    if (_position.inSeconds > 4) {
      await seekTo(Duration.zero);
      return;
    }
    if (_currentIndex > 0) {
      await playItem(
        _queue[_currentIndex - 1],
        queueContext: _queue,
        autoRadio: false,
      );
    } else {
      await seekTo(Duration.zero);
    }
  }

  Future<void> playQueueIndex(int index) async {
    if (index < 0 || index >= _queue.length) return;
    await playItem(_queue[index], queueContext: _queue, autoRadio: true);
  }

  void _handleNativeState({
    required String? videoId,
    required bool playing,
    required bool buffering,
    required int positionMs,
    required int durationMs,
    String? codec,
    int bitrateKbps = 0,
    int sampleRateHz = 0,
  }) {
    final track = currentTrack;
    if (videoId == null || track == null || videoId != track.videoId) return;
    _isPlaying = playing;
    _isBuffering = buffering;
    _position = Duration(milliseconds: positionMs);
    if (durationMs > 0) {
      _duration = Duration(milliseconds: durationMs);
    }
    if (codec != null && codec.isNotEmpty) _audioCodec = codec;
    if (bitrateKbps > 0) _audioBitrateKbps = bitrateKbps;
    if (sampleRateHz > 0) _audioSampleRateHz = sampleRateHz;
    if (playing) {
      _error = null;
      _waitingMessage = null;
    }
    notifyListeners();

    final handler = getAudioHandler();
    if (handler != null) {
      unawaited(handler.updateExternalPlaybackState(
        playing: _isPlaying,
        position: _position,
        duration: _duration,
        buffering: _isBuffering,
        speed: _speed,
      ));
    }
  }

  /// The engine lost the network mid-track and is now retrying on its own:
  /// show the gentle waiting notice instead of a hard error.
  void _handlePlaybackWaiting(String? videoId, String message) {
    if (videoId != null && currentTrack?.videoId != videoId) return;
    _isBuffering = true;
    _isPlaying = false;
    _error = null;
    _waitingMessage = message;
    notifyListeners();

    final handler = getAudioHandler();
    if (handler != null) {
      unawaited(handler.updateExternalPlaybackState(
        playing: false,
        position: _position,
        duration: _duration,
        buffering: true,
        speed: _speed,
      ));
    }
  }

  String? get waitingMessage => _waitingMessage;

  void _handleTrackEnded(String? videoId) {
    if (_repeat == KevTuneRepeatMode.one) return;
    unawaited(skipNext());
  }

  void _handlePlaybackError(String? videoId, String message) {
    if (videoId != null && currentTrack?.videoId != videoId) return;
    _isBuffering = false;
    _isPlaying = false;
    _waitingMessage = null;
    _error = message;
    LogCollector().log(
      'Playback error (${videoId ?? "?"}): $message',
      tag: 'KEVTUNE',
    );
    notifyListeners();

    final handler = getAudioHandler();
    if (handler != null) {
      unawaited(handler.updateExternalPlaybackState(
        playing: false,
        position: _position,
        duration: _duration,
        buffering: false,
        speed: _speed,
      ));
    }
  }

  Future<void> _ensureAndSyncMediaSession(KevTuneItem item) async {
    final handler = await ensureAudioServiceInitialized();
    if (handler == null) return;
    handler.configureExternalControls(
      play: () => KevTuneChannel.resume(),
      pause: () => KevTuneChannel.pause(),
      stop: stop,
      seek: seekTo,
      skipNext: skipNext,
      skipPrevious: skipPrevious,
      exclusive: true,
    );
    await handler.setExternalMediaItem(
      id: item.videoId ?? '',
      title: item.title,
      artist: item.displayArtist,
      artUri: item.art,
    );
  }

  void _bindMediaSession() {
    final handler = getAudioHandler();
    if (handler == null) return;
    handler.configureExternalControls(
      play: () => KevTuneChannel.resume(),
      pause: () => KevTuneChannel.pause(),
      stop: stop,
      seek: seekTo,
      skipNext: skipNext,
      skipPrevious: skipPrevious,
      exclusive: true,
    );
  }
}
