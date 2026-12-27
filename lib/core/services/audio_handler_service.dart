import 'dart:async';
import 'dart:developer';

import 'package:audio_service/audio_service.dart';
import 'package:fluxtube/core/services/exoplayer_notification_bridge.dart';

/// Media session (notification / lock screen controls) for the native
/// ExoPlayer. The player pushes its state in via [updateExternalPlaybackState];
/// session commands are forwarded to it through [ExoPlayerNotificationBridge].
class FluxTubeAudioHandler extends BaseAudioHandler with SeekHandler {
  MediaItem? _currentMediaItem;
  bool _playing = false;
  bool _buffering = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _speed = 1.0;

  Future<void> Function()? _onPlay;
  Future<void> Function()? _onPause;
  Future<void> Function()? _onStop;
  Future<void> Function(Duration position)? _onSeek;
  Future<void> Function()? _onSkipNext;
  Future<void> Function()? _onSkipPrevious;
  bool _exclusiveExternalControls = false;

  void _publishState() {
    if (_currentMediaItem == null) return;

    playbackState.add(PlaybackState(
      controls: [
        if (_onSkipPrevious != null)
          MediaControl.skipToPrevious
        else
          MediaControl.rewind,
        if (_playing) MediaControl.pause else MediaControl.play,
        if (_onSkipNext != null)
          MediaControl.skipToNext
        else
          MediaControl.fastForward,
        MediaControl.stop,
      ],
      systemActions: const {
        MediaAction.play,
        MediaAction.pause,
        MediaAction.stop,
        MediaAction.seek,
        MediaAction.seekForward,
        MediaAction.seekBackward,
        MediaAction.fastForward,
        MediaAction.rewind,
        MediaAction.skipToNext,
        MediaAction.skipToPrevious,
      },
      androidCompactActionIndices: const [0, 1, 2],
      processingState:
          _buffering ? AudioProcessingState.buffering : AudioProcessingState.ready,
      playing: _playing,
      updatePosition: _position,
      bufferedPosition: _position,
      speed: _speed,
    ));
  }

  /// Callbacks so the visible player widget can mirror session commands.
  void configureExternalControls({
    Future<void> Function()? play,
    Future<void> Function()? pause,
    Future<void> Function()? stop,
    Future<void> Function(Duration position)? seek,
    Future<void> Function()? skipNext,
    Future<void> Function()? skipPrevious,
    bool exclusive = false,
  }) {
    _onPlay = play;
    _onPause = pause;
    _onStop = stop;
    _onSeek = seek;
    _onSkipNext = skipNext;
    _onSkipPrevious = skipPrevious;
    _exclusiveExternalControls = exclusive;
  }

  Future<void> setExternalMediaItem({
    required String id,
    required String title,
    required String artist,
    String? artUri,
    Duration? duration,
  }) async {
    _currentMediaItem = MediaItem(
      id: id,
      title: title,
      artist: artist,
      artUri: artUri != null && artUri.isNotEmpty ? Uri.tryParse(artUri) : null,
      duration: duration ?? _duration,
      playable: true,
    );
    mediaItem.add(_currentMediaItem);
    _publishState();
  }

  /// Kept for callers that predate the native-only player; same as
  /// [setExternalMediaItem].
  Future<void> setMediaItem({
    required String id,
    required String title,
    required String artist,
    String? artUri,
    Duration? duration,
  }) =>
      setExternalMediaItem(
        id: id,
        title: title,
        artist: artist,
        artUri: artUri,
        duration: duration,
      );

  Future<void> updateExternalPlaybackState({
    required bool playing,
    required Duration position,
    required Duration duration,
    required bool buffering,
    double speed = 1.0,
  }) async {
    _playing = playing;
    _position = position;
    _duration = duration;
    _buffering = buffering;
    _speed = speed;

    if (_currentMediaItem != null &&
        duration.inMilliseconds > 0 &&
        _currentMediaItem!.duration != duration) {
      _currentMediaItem = _currentMediaItem!.copyWith(duration: duration);
      mediaItem.add(_currentMediaItem);
    }

    _publishState();
  }

  Future<void> clearMedia() async {
    _currentMediaItem = null;
    _onPlay = null;
    _onPause = null;
    _onStop = null;
    _onSeek = null;
    mediaItem.add(null);
    playbackState.add(PlaybackState(
      processingState: AudioProcessingState.idle,
      playing: false,
    ));
  }

  @override
  Future<void> play() async {
    if (!_exclusiveExternalControls) {
      await ExoPlayerNotificationBridge.instance.play();
    }
    await _onPlay?.call();
    _playing = true;
    _publishState();
  }

  @override
  Future<void> pause() async {
    if (!_exclusiveExternalControls) {
      await ExoPlayerNotificationBridge.instance.pause();
    }
    await _onPause?.call();
    _playing = false;
    _publishState();
  }

  @override
  Future<void> stop() async {
    if (!_exclusiveExternalControls) {
      await ExoPlayerNotificationBridge.instance.stop();
    }
    await _onStop?.call();
    await clearMedia();
  }

  @override
  Future<void> skipToNext() async {
    await _onSkipNext?.call();
  }

  @override
  Future<void> skipToPrevious() async {
    await _onSkipPrevious?.call();
  }

  @override
  Future<void> onTaskRemoved() async {
    // User swiped the app away from Recents: they meant "close", not
    // "minimize". The audio_service plugin forwards the task-removed
    // event here, but its default implementation is a no-op - and the
    // foreground mediaPlayback service keeps the shared ExoPlayer
    // audible after the task is gone. Stop playback (same path as the
    // notification stop button) so closing the app silences it.
    // Minimizing via the home gesture does not fire this event, so
    // background playback with notification controls is unaffected.
    log('[AudioHandler] Task removed by user - stopping playback');
    await stop();
  }

  @override
  Future<void> seek(Duration position) async {
    if (!_exclusiveExternalControls) {
      await ExoPlayerNotificationBridge.instance.seek(position);
    }
    await _onSeek?.call(position);
    _position = position;
    _publishState();
  }

  @override
  Future<void> fastForward() async {
    _position = await ExoPlayerNotificationBridge.instance
        .seekBy(const Duration(seconds: 10));
    _publishState();
  }

  @override
  Future<void> rewind() async {
    _position = await ExoPlayerNotificationBridge.instance
        .seekBy(const Duration(seconds: -10));
    _publishState();
  }

  @override
  Future<void> setSpeed(double speed) async {
    _speed = speed;
    _publishState();
  }
}

FluxTubeAudioHandler? _audioHandler;
bool _initializationAttempted = false;
bool _isInitializing = false;

/// Initialize the audio service. Returns null on failure (non-fatal: the app
/// just runs without notification controls).
Future<FluxTubeAudioHandler?> initAudioService() async {
  if (_audioHandler != null) return _audioHandler;
  if (_initializationAttempted) return null;

  if (_isInitializing) {
    while (_isInitializing) {
      await Future.delayed(const Duration(milliseconds: 50));
    }
    return _audioHandler;
  }

  _isInitializing = true;
  _initializationAttempted = true;

  try {
    _audioHandler = await AudioService.init(
      builder: () => FluxTubeAudioHandler(),
      config: AudioServiceConfig(
        androidNotificationChannelId: 'com.fazilvk.fluxtube.audio',
        androidNotificationChannelName: 'FluxTube Playback',
        androidNotificationChannelDescription: 'Media playback controls',
        androidNotificationOngoing: false,
        // Keep the foreground service alive across brief non-playing states
        // (buffering, track transitions, network retries); dropping it lets
        // Android Doze/OEM freezers throttle background transitions and risks
        // ForegroundServiceStartNotAllowedException when resuming on API 31+.
        androidStopForegroundOnPause: false,
        androidNotificationIcon: 'drawable/ic_notification',
        fastForwardInterval: const Duration(seconds: 10),
        rewindInterval: const Duration(seconds: 10),
      ),
    );
    return _audioHandler;
  } catch (e) {
    log('[AudioHandler] Audio service initialization failed (non-fatal): $e');
    return null;
  } finally {
    _isInitializing = false;
  }
}

Future<FluxTubeAudioHandler?> ensureAudioServiceInitialized() async {
  if (_audioHandler != null) return _audioHandler;
  return initAudioService();
}

FluxTubeAudioHandler? getAudioHandler() => _audioHandler;
