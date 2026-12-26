import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:fluxtube/domain/kevtune/kevtune_models.dart';
import 'package:fluxtube/infrastructure/kevtune/kevtune_channel.dart';

/// Optional album metadata supplied when downloading an album page so every
/// track stays grouped cleanly in original track order.
class KevTuneAlbumDownloadContext {
  const KevTuneAlbumDownloadContext({
    required this.album,
    this.albumId,
    this.albumArtist,
    this.albumArt,
  });

  final String album;
  final String? albumId;
  final String? albumArtist;
  final String? albumArt;
}

/// Optional playlist metadata supplied when downloading a playlist page so
/// downloaded tracks stay grouped under that playlist without duplicating files.
class KevTunePlaylistDownloadContext {
  const KevTunePlaylistDownloadContext({
    required this.id,
    required this.title,
    this.art,
  });

  final String id;
  final String title;
  final String? art;
}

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
  List<KevTuneDownloadPlaylist> _playlists = const [];
  bool _loaded = false;
  String? _lastError;

  List<KevTuneDownloadItem> get items => _items;
  Set<String> get activeIds => _activeIds;
  List<KevTuneDownloadPlaylist> get playlists => _playlists;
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

  /// Downloaded albums grouped cleanly like MeeTube (`MeeTuneDownloads`),
  /// with tracks sorted by original track number.
  List<KevTuneDownloadGroup> get albumGroups {
    final buckets = <String, List<KevTuneDownloadItem>>{};
    final meta = <String, ({String title, String? artist, String? art})>{};

    for (final item in _items) {
      final albumName = item.album?.trim();
      if (albumName == null || albumName.isEmpty) continue;
      final artistName = (item.albumArtist?.trim().isNotEmpty == true)
          ? item.albumArtist!.trim()
          : item.cleanArtist;
      final key = (item.albumId != null && item.albumId!.trim().isNotEmpty)
          ? item.albumId!.trim()
          : '${albumName.toLowerCase()}__${artistName.toLowerCase()}';
      buckets.putIfAbsent(key, () => []).add(item);
      final prev = meta[key];
      if (prev == null) {
        meta[key] = (
          title: albumName,
          artist: artistName,
          art: item.albumArt?.isNotEmpty == true ? item.albumArt : item.art,
        );
      } else if ((prev.art == null || prev.art!.isEmpty) &&
          (item.art?.isNotEmpty == true || item.albumArt?.isNotEmpty == true)) {
        meta[key] = (
          title: prev.title,
          artist: prev.artist,
          art: item.albumArt?.isNotEmpty == true ? item.albumArt : item.art,
        );
      }
    }

    final groups = <KevTuneDownloadGroup>[];
    for (final entry in buckets.entries) {
      final tracks = [...entry.value]..sort((a, b) {
          final ta = a.trackNumber > 0 ? a.trackNumber : 1 << 20;
          final tb = b.trackNumber > 0 ? b.trackNumber : 1 << 20;
          if (ta != tb) return ta.compareTo(tb);
          return a.title.toLowerCase().compareTo(b.title.toLowerCase());
        });
      final info = meta[entry.key]!;
      final total = tracks.fold<int>(0, (s, t) => s + t.sizeBytes);
      final latest = tracks.fold<int>(
        0,
        (m, t) => t.downloadedAtMs > m ? t.downloadedAtMs : m,
      );
      groups.add(
        KevTuneDownloadGroup(
          id: entry.key,
          type: KevTuneDownloadGroupType.album,
          title: info.title,
          artist: info.artist,
          art: info.art ?? tracks.firstOrNull?.art,
          tracks: tracks,
          totalBytes: total,
          updatedAtMs: latest,
        ),
      );
    }
    groups.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return groups;
  }

  /// Downloaded tracks grouped by normalized artist name.
  List<KevTuneDownloadGroup> get artistGroups {
    final buckets = <String, List<KevTuneDownloadItem>>{};
    final displayNames = <String, String>{};

    for (final item in _items) {
      final name = item.cleanArtist;
      final key = name.toLowerCase();
      buckets.putIfAbsent(key, () => []).add(item);
      displayNames.putIfAbsent(key, () => name);
    }

    final groups = <KevTuneDownloadGroup>[];
    for (final entry in buckets.entries) {
      final tracks = entry.value;
      final total = tracks.fold<int>(0, (s, t) => s + t.sizeBytes);
      final latest = tracks.fold<int>(
        0,
        (m, t) => t.downloadedAtMs > m ? t.downloadedAtMs : m,
      );
      final art = tracks
          .map((t) => t.art)
          .firstWhere((u) => u != null && u.isNotEmpty, orElse: () => null);
      groups.add(
        KevTuneDownloadGroup(
          id: entry.key,
          type: KevTuneDownloadGroupType.artist,
          title: displayNames[entry.key]!,
          art: art,
          tracks: tracks,
          totalBytes: total,
          updatedAtMs: latest,
        ),
      );
    }
    groups.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return groups;
  }

  /// Downloaded playlists whose tracks are still present offline.
  List<KevTuneDownloadGroup> get playlistGroups {
    final byId = <String, KevTuneDownloadItem>{
      for (final item in _items) item.videoId: item,
    };
    final groups = <KevTuneDownloadGroup>[];
    for (final pl in _playlists) {
      final tracks = <KevTuneDownloadItem>[];
      final seen = <String>{};
      for (final tid in pl.trackIds) {
        if (!seen.add(tid)) continue;
        final found = byId[tid];
        if (found != null) tracks.add(found);
      }
      if (tracks.isEmpty) continue;
      final total = tracks.fold<int>(0, (s, t) => s + t.sizeBytes);
      groups.add(
        KevTuneDownloadGroup(
          id: pl.id,
          type: KevTuneDownloadGroupType.playlist,
          title: pl.title,
          art: (pl.art != null && pl.art!.isNotEmpty)
              ? pl.art
              : tracks.first.art,
          tracks: tracks,
          totalBytes: total,
          updatedAtMs: pl.updatedAtMs,
        ),
      );
    }
    groups.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return groups;
  }

  bool isDownloaded(String? videoId) =>
      videoId != null && _downloadedIds.contains(videoId);

  bool isDownloading(String? videoId) =>
      videoId != null && _activeIds.contains(videoId);

  bool areAllDownloaded(Iterable<KevTuneItem> tracks) {
    final playable =
        tracks.where((t) => t.videoId != null && t.videoId!.isNotEmpty);
    if (playable.isEmpty) return false;
    return playable.every((t) => _downloadedIds.contains(t.videoId));
  }

  bool isAnyDownloading(Iterable<KevTuneItem> tracks) {
    return tracks
        .any((t) => t.videoId != null && _activeIds.contains(t.videoId));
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

  Future<int> downloadTracks(
    Iterable<KevTuneItem> tracks, {
    KevTuneAlbumDownloadContext? albumContext,
    KevTunePlaylistDownloadContext? playlistContext,
  }) async {
    final payload = <Map<String, dynamic>>[];
    final trackIds = <String>[];
    var idx = 0;
    for (final item in tracks) {
      idx++;
      final vid = item.videoId;
      if (vid == null || vid.isEmpty) continue;
      trackIds.add(vid);
      // Skip tracks already downloading, but DO send already-downloaded tracks
      // when albumContext or playlistContext is provided so native can backfill
      // album tags or link them to the playlist without re-downloading audio.
      if (_activeIds.contains(vid)) continue;
      if (_downloadedIds.contains(vid) &&
          albumContext == null &&
          playlistContext == null) {
        continue;
      }
      final trackNumber = item.number > 0
          ? item.number
          : (albumContext != null ? idx : 0);
      final album = albumContext?.album ?? item.album;
      final albumId = albumContext?.albumId ?? item.albumId;
      final albumArtist = albumContext?.albumArtist;
      final albumArt = albumContext?.albumArt;
      payload.add({
        'videoId': vid,
        'title': item.title,
        'artist': item.displayArtist,
        if (album != null && album.isNotEmpty) 'album': album,
        if (albumId != null && albumId.isNotEmpty) 'albumId': albumId,
        if (albumArtist != null && albumArtist.isNotEmpty)
          'albumArtist': albumArtist,
        if (albumArt != null && albumArt.isNotEmpty) 'albumArt': albumArt,
        if (trackNumber > 0) 'trackNumber': trackNumber,
        if (item.art != null) 'art': item.art,
        if (item.duration != null) 'duration': item.duration,
      });
    }
    Map<String, dynamic>? playlistPayload;
    if (playlistContext != null && trackIds.isNotEmpty) {
      playlistPayload = {
        'id': playlistContext.id,
        'title': playlistContext.title,
        if (playlistContext.art != null && playlistContext.art!.isNotEmpty)
          'art': playlistContext.art,
        'trackIds': trackIds,
      };
    }
    if (payload.isEmpty && playlistPayload == null) return 0;
    _lastError = null;
    return KevTuneChannel.enqueueDownloads(payload, playlist: playlistPayload);
  }

  Future<bool> removeDownload(String videoId) {
    return KevTuneChannel.removeDownload(videoId);
  }

  Future<int> removeDownloads(Iterable<String> videoIds) {
    final unique = videoIds.where((id) => id.isNotEmpty).toSet().toList();
    if (unique.isEmpty) return Future.value(0);
    return KevTuneChannel.removeDownloads(unique);
  }

  Future<bool> unlinkPlaylist(String playlistId) {
    return KevTuneChannel.unlinkDownloadPlaylist(playlistId);
  }

  Future<void> removeTracks(Iterable<KevTuneItem> tracks) async {
    final ids = tracks
        .map((t) => t.videoId)
        .whereType<String>()
        .where((vid) =>
            vid.isNotEmpty &&
            (_downloadedIds.contains(vid) || _activeIds.contains(vid)))
        .toList();
    if (ids.isEmpty) return;
    await removeDownloads(ids);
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
    _playlists = state.playlists;
    notifyListeners();
  }
}
