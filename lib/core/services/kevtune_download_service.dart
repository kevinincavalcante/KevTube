import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:fluxtube/domain/kevtune/kevtune_models.dart';
import 'package:fluxtube/infrastructure/kevtune/kevtune_channel.dart';

/// Reactive singleton tracking KEVTUNE offline music downloads across the
/// full player, album/playlist detail pages, song menus, and Library.
class KevTuneDownloadService extends ChangeNotifier {
  static final KevTuneDownloadService _instance =
      KevTuneDownloadService._internal();
  factory KevTuneDownloadService() => _instance;

  KevTuneDownloadService._internal() {
    KevTuneChannel.ensureCallbacksRegistered();
    KevTuneChannel.onDownloadsChanged = _applyRawJson;
    KevTuneChannel.onDownloadError = (vid, msg) {
      _lastError = msg;
      notifyListeners();
    };
  }

  List<KevTuneDownloadItem> _items = const [];
  Set<String> _downloadedIds = const {};
  Set<String> _activeIds = const {};
  bool _loaded = false;
  String? _lastError;

  List<KevTuneDownloadItem> get items => _items;
  Set<String> get activeIds => _activeIds;
  int get count => _items.length;
  String? get lastError => _lastError;

  int get totalBytes =>
      _items.fold<int>(0, (sum, item) => sum + item.sizeBytes);

  String get totalSizeLabel {
    final mb = totalBytes / (1024 * 1024);
    if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(2)} GB';
    if (mb >= 1) return '${mb.toStringAsFixed(1)} MB';
    final kb = (totalBytes / 1024).round();
    return kb > 0 ? '$kb KB' : '';
  }

  bool isDownloaded(String? videoId) =>
      videoId != null && _downloadedIds.contains(videoId);

  bool isDownloading(String? videoId) =>
      videoId != null && _activeIds.contains(videoId);

  bool areAllDownloaded(Iterable<KevTuneItem> tracks) {
    final playable = tracks.where((t) => t.videoId != null && t.videoId!.isNotEmpty);
    if (playable.isEmpty) return false;
    return playable.every((t) => _downloadedIds.contains(t.videoId));
  }

  bool isAnyDownloading(Iterable<KevTuneItem> tracks) {
    return tracks.any((t) => t.videoId != null && _activeIds.contains(t.videoId));
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    await refresh();
  }

  Future<void> refresh() async {
    try {
      final state = await KevTuneChannel.getDownloads();
      _applyState(state);
      _loaded = true;
    } catch (_) {
      // Best effort.
    }
  }

  Future<int> downloadTrack(KevTuneItem item) => downloadTracks([item]);

  Future<int> downloadTracks(Iterable<KevTuneItem> tracks) async {
    final payload = <Map<String, dynamic>>[];
    for (final item in tracks) {
      final vid = item.videoId;
      if (vid == null || vid.isEmpty) continue;
      if (_downloadedIds.contains(vid) || _activeIds.contains(vid)) continue;
      payload.add({
        'videoId': vid,
        'title': item.title,
        'artist': item.displayArtist,
        if (item.album != null) 'album': item.album,
        if (item.art != null) 'art': item.art,
        if (item.duration != null) 'duration': item.duration,
      });
    }
    if (payload.isEmpty) return 0;
    _lastError = null;
    return KevTuneChannel.enqueueDownloads(payload);
  }

  Future<bool> removeDownload(String videoId) {
    return KevTuneChannel.removeDownload(videoId);
  }

  Future<void> removeTracks(Iterable<KevTuneItem> tracks) async {
    for (final item in tracks) {
      final vid = item.videoId;
      if (vid != null &&
          vid.isNotEmpty &&
          (_downloadedIds.contains(vid) || _activeIds.contains(vid))) {
        await KevTuneChannel.removeDownload(vid);
      }
    }
  }

  void _applyRawJson(String raw) {
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      _applyState(KevTuneDownloadsState.fromJson(json));
      _loaded = true;
    } catch (_) {
      // Ignore malformed payload.
    }
  }

  void _applyState(KevTuneDownloadsState state) {
    _items = state.items;
    _downloadedIds = state.items.map((e) => e.videoId).toSet();
    _activeIds = state.activeIds;
    notifyListeners();
  }
}
