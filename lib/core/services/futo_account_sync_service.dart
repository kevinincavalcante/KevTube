import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/application.dart';
import 'package:fluxtube/core/enums.dart';
import 'package:fluxtube/core/services/log_collector.dart';
import 'package:fluxtube/domain/saved/models/local_store.dart';
import 'package:fluxtube/domain/subscribes/models/subscribe.dart';
import 'package:fluxtube/infrastructure/grayjay/grayjay_channel.dart';
import 'package:fluxtube/infrastructure/newpipe/newpipe_channel.dart';

class FutoPlaylistSummary {
  final String id;
  final String title;
  final String? thumbnailUrl;
  final int videoCount;

  const FutoPlaylistSummary({
    required this.id,
    required this.title,
    this.thumbnailUrl,
    this.videoCount = 0,
  });
}

/// Phase 1 read-only sync from the logged-in FUTO (GrayJay) YouTube session:
/// - Subscriptions -> merged into SubscribeBloc (local profile store)
/// - History -> merged into SavedBloc (local profile store)
/// - Playlists -> loaded for display in the Library Playlists tab
class FutoAccountSyncService {
  FutoAccountSyncService._();
  static final FutoAccountSyncService instance = FutoAccountSyncService._();

  static const _newPipeChannel = MethodChannel('com.fazilvk.fluxtube/newpipe');

  bool _syncingSubs = false;
  bool _syncingHistory = false;
  bool _loadingPlaylists = false;
  List<FutoPlaylistSummary> _cachedPlaylists = [];

  bool _isSupportedService(String ytService) =>
      Platform.isAndroid &&
      (ytService == YouTubeServices.grayjay.name ||
          ytService == YouTubeServices.smarttube.name);

  Future<bool> isLoggedIn() async {
    if (!Platform.isAndroid) return false;
    try {
      return await GrayJayChannel.getAuthStatus();
    } catch (_) {
      return false;
    }
  }

  String _extractChannelId(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final uri = Uri.tryParse(trimmed);
    if (uri != null) {
      final segs = uri.pathSegments;
      final chIdx = segs.indexOf('channel');
      if (chIdx != -1 && chIdx + 1 < segs.length) {
        return segs[chIdx + 1];
      }
      final handle = segs.firstWhere(
        (s) => s.startsWith('@'),
        orElse: () => '',
      );
      if (handle.isNotEmpty) return handle;
    }
    return trimmed;
  }

  String _extractPlaylistId(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final uri = Uri.tryParse(trimmed);
    if (uri != null) {
      final list = uri.queryParameters['list'];
      if (list != null && list.isNotEmpty) return list;
    }
    return trimmed;
  }

  String _extractVideoId(String? url) {
    if (url == null || url.isEmpty) return '';
    final uri = Uri.tryParse(url);
    if (uri != null) {
      final v = uri.queryParameters['v'];
      if (v != null && v.isNotEmpty) return v;
      final segs = uri.pathSegments;
      final shortsIdx = segs.indexOf('shorts');
      if (shortsIdx != -1 && shortsIdx + 1 < segs.length) {
        return segs[shortsIdx + 1];
      }
      if (uri.host.contains('youtu.be') && segs.isNotEmpty) {
        return segs.first;
      }
    }
    return url.split('=').last;
  }

  Future<int> syncSubscriptions(BuildContext context, {int maxNew = 25}) async {
    if (_syncingSubs) return 0;
    final settingsState = context.read<SettingsBloc>().state;
    if (!_isSupportedService(settingsState.ytService)) return 0;
    if (!await isLoggedIn()) return 0;
    if (!context.mounted) return 0;

    _syncingSubs = true;
    final profileName = settingsState.currentProfile;
    final subscribeBloc = context.read<SubscribeBloc>();
    final existingIds =
        subscribeBloc.state.subscribedChannels.map((c) => c.id).toSet();

    try {
      final urls = await GrayJayChannel.getUserSubscriptions();
      final missingIds = <String>[];
      for (final rawUrl in urls) {
        final id = _extractChannelId(rawUrl);
        if (id.isNotEmpty && !existingIds.contains(id) && !missingIds.contains(id)) {
          missingIds.add(id);
        }
      }
      final targets = missingIds.take(maxNew).toList();
      if (targets.isEmpty) {
        LogCollector().log(
          'FUTO subscriptions already up to date (remote=${urls.length}, local=${existingIds.length})',
          tag: 'FUTO_SYNC',
        );
        return 0;
      }

      var added = 0;
      const chunkSize = 4;
      for (var i = 0; i < targets.length; i += chunkSize) {
        final chunk = targets.skip(i).take(chunkSize).toList();
        final resolved = await Future.wait(chunk.map((id) async {
          try {
            final info = await NewPipeChannel.getChannel(id);
            final realId = (info.id != null && info.id!.isNotEmpty) ? info.id! : id;
            return Subscribe(
              id: realId,
              channelName: (info.name != null && info.name!.isNotEmpty) ? info.name! : id,
              isVerified: info.isVerified,
              avatarUrl: info.avatarUrl,
              profileName: profileName,
            );
          } catch (_) {
            return Subscribe(
              id: id,
              channelName: id,
              profileName: profileName,
            );
          }
        }));

        if (!context.mounted) break;
        for (final sub in resolved) {
          if (existingIds.add(sub.id)) {
            subscribeBloc.add(SubscribeEvent.addSubscribe(
              channelInfo: sub,
              profileName: profileName,
            ));
            added++;
          }
        }
      }

      LogCollector().log(
        'FUTO subscriptions synced: added=$added (remote=${urls.length})',
        tag: 'FUTO_SYNC',
      );
      return added;
    } catch (e) {
      LogCollector().log('FUTO subscriptions sync failed: $e', tag: 'FUTO_SYNC');
      return 0;
    } finally {
      _syncingSubs = false;
    }
  }

  Future<int> syncHistory(BuildContext context, {int maxNew = 30}) async {
    if (_syncingHistory) return 0;
    final settingsState = context.read<SettingsBloc>().state;
    if (!_isSupportedService(settingsState.ytService)) return 0;
    if (!await isLoggedIn()) return 0;
    if (!context.mounted) return 0;

    _syncingHistory = true;
    final profileName = settingsState.currentProfile;
    final savedBloc = context.read<SavedBloc>();
    final existingHistoryIds =
        savedBloc.state.localSavedHistoryVideos.map((v) => v.id).toSet();
    final existingSavedIds =
        savedBloc.state.localSavedVideos.map((v) => v.id).toSet();

    try {
      final resp = await GrayJayChannel.getUserHistory();
      final items = resp.videos ?? const [];
      var added = 0;
      for (final item in items.take(maxNew)) {
        final id = _extractVideoId(item.url);
        if (id.isEmpty || existingHistoryIds.contains(id)) continue;
        existingHistoryIds.add(id);
        final uploaderId = item.uploaderUrl != null
            ? _extractChannelId(item.uploaderUrl!)
            : null;
        savedBloc.add(SavedEvent.addVideoInfo(
          videoInfo: LocalStoreVideoInfo(
            id: id,
            title: item.name,
            views: item.viewCount,
            thumbnail: item.thumbnailUrl,
            uploadedDate: item.uploadDate,
            uploaderName: item.uploaderName,
            uploaderId: uploaderId,
            uploaderAvatar: item.uploaderAvatarUrl,
            uploaderVerified: item.uploaderVerified,
            duration: item.duration,
            isLive: item.isLive,
            isHistory: true,
            isSaved: existingSavedIds.contains(id),
            time: DateTime.now(),
            profileName: profileName,
          ),
          profileName: profileName,
        ));
        added++;
      }
      LogCollector().log(
        'FUTO history synced: added=$added (remote=${items.length})',
        tag: 'FUTO_SYNC',
      );
      return added;
    } catch (e) {
      LogCollector().log('FUTO history sync failed: $e', tag: 'FUTO_SYNC');
      return 0;
    } finally {
      _syncingHistory = false;
    }
  }

  Future<List<FutoPlaylistSummary>> loadUserPlaylists({
    required String ytService,
    bool forceRefresh = false,
  }) async {
    if (!_isSupportedService(ytService)) return const [];
    if (!forceRefresh && _cachedPlaylists.isNotEmpty) return _cachedPlaylists;
    if (_loadingPlaylists) return _cachedPlaylists;
    if (!await isLoggedIn()) return const [];

    _loadingPlaylists = true;
    try {
      final urls = await GrayJayChannel.getUserPlaylists();
      final ids = <String>[];
      for (final rawUrl in urls) {
        final id = _extractPlaylistId(rawUrl);
        if (id.isNotEmpty && !ids.contains(id)) ids.add(id);
      }

      final summaries = <FutoPlaylistSummary>[];
      var skipped = 0;
      final targets = ids.take(20).toList();
      const chunkSize = 4;
      for (var i = 0; i < targets.length; i += chunkSize) {
        final chunk = targets.skip(i).take(chunkSize).toList();
        final resolved = await Future.wait(chunk.map((id) async {
          Map<String, dynamic>? map;
          // Prefer authenticated InnerTube for WL (Watch Later) and any
          // playlist that fails unauthenticated NewPipe extraction (private).
          if (id == 'WL') {
            try {
              final raw = await GrayJayChannel.getAuthenticatedPlaylist(id);
              if (raw != null && raw.isNotEmpty) {
                map = jsonDecode(raw) as Map<String, dynamic>;
              }
            } catch (e) {
              LogCollector().log(
                'FUTO auth playlist WL failed: $e',
                tag: 'FUTO_SYNC',
              );
            }
          }
          if (map == null) {
            try {
              final raw = await _newPipeChannel.invokeMethod<String>(
                'getPlaylist',
                {'id': id},
              );
              if (raw != null && raw.isNotEmpty) {
                map = jsonDecode(raw) as Map<String, dynamic>;
              }
            } catch (_) {
              // Private playlist: retry with authenticated FUTO cookies.
              try {
                final raw = await GrayJayChannel.getAuthenticatedPlaylist(id);
                if (raw != null && raw.isNotEmpty) {
                  map = jsonDecode(raw) as Map<String, dynamic>;
                }
              } catch (e) {
                LogCollector().log(
                  'FUTO auth playlist $id failed: $e',
                  tag: 'FUTO_SYNC',
                );
              }
            }
          }
          if (map == null) return null;
          final title = (map['name'] as String?)?.trim();
          final thumb = map['thumbnailUrl'] as String?;
          final count = (map['streamCount'] as num?)?.toInt() ??
              (map['videos'] as List<dynamic>? ?? const []).length;
          if (count <= 0 || title == null || title.isEmpty) {
            LogCollector().log(
              'FUTO playlist $id skipped: title="$title" count=$count',
              tag: 'FUTO_SYNC',
            );
            return null;
          }
          return FutoPlaylistSummary(
            id: id,
            title: title,
            thumbnailUrl: thumb,
            videoCount: count,
          );
        }));
        for (final item in resolved) {
          if (item != null) {
            summaries.add(item);
          } else {
            skipped++;
          }
        }
      }

      _cachedPlaylists = summaries;
      LogCollector().log(
        'FUTO playlists loaded: visible=${summaries.length}, hidden=$skipped',
        tag: 'FUTO_SYNC',
      );
      return summaries;
    } catch (e) {
      LogCollector().log('FUTO playlists load failed: $e', tag: 'FUTO_SYNC');
      return _cachedPlaylists;
    } finally {
      _loadingPlaylists = false;
    }
  }

  /// Adds/removes [videoId] in any signed-in YouTube account playlist
  /// (`WL` or a user `PL...` list). The account write goes through the
  /// authenticated FUTO cookie session (SAPISIDHASH), the same identity
  /// that personalizes the SmartTube home feed - NOT the TV OAuth2 token,
  /// which only resolves streams.
  Future<bool> syncSaveToPlaylist({
    required String videoId,
    required String playlistId,
    required bool add,
    required String ytService,
  }) async {
    if (!_isSupportedService(ytService)) return false;
    if (!await isLoggedIn()) return false;
    try {
      final ok = await GrayJayChannel.editPlaylistVideo(
        playlistId: playlistId,
        videoId: videoId,
        add: add,
      );
      LogCollector().log(
        'FUTO playlist $playlistId ${add ? "add" : "remove"}($videoId) -> ok=$ok',
        tag: 'FUTO_SYNC',
      );
      // Playlist video counts shown in the picker are now stale.
      if (ok) _cachedPlaylists = [];
      return ok;
    } catch (e) {
      LogCollector().log(
        'FUTO playlist $playlistId ${add ? "add" : "remove"}($videoId) failed: $e',
        tag: 'FUTO_SYNC',
      );
      return false;
    }
  }

  /// Creates a private YouTube playlist in the signed-in account and
  /// optionally drops [videoId] into it in the same request.
  Future<String?> createUserPlaylist({
    required String title,
    required String ytService,
    String? videoId,
  }) async {
    if (!_isSupportedService(ytService)) return null;
    if (!await isLoggedIn()) return null;
    try {
      final id = await GrayJayChannel.createPlaylist(
        title: title,
        videoId: videoId,
      );
      LogCollector().log(
        'FUTO playlist create("$title") -> id=$id',
        tag: 'FUTO_SYNC',
      );
      if (id != null) _cachedPlaylists = [];
      return id;
    } catch (e) {
      LogCollector().log(
        'FUTO playlist create("$title") failed: $e',
        tag: 'FUTO_SYNC',
      );
      return null;
    }
  }

  Future<void> syncSaveToWatchLater({
    required String videoId,
    required bool save,
    required String ytService,
  }) async {
    await syncSaveToPlaylist(
      videoId: videoId,
      playlistId: 'WL',
      add: save,
      ytService: ytService,
    );
  }

  Future<void> syncSubscribeChannel({
    required String channelId,
    required bool subscribe,
    required String ytService,
  }) async {
    if (!_isSupportedService(ytService)) return;
    if (!await isLoggedIn()) return;
    try {
      final ok = await GrayJayChannel.setSubscribed(
        channelId: channelId,
        subscribe: subscribe,
      );
      LogCollector().log(
        'FUTO ${subscribe ? "subscribe" : "unsubscribe"}($channelId) -> ok=$ok',
        tag: 'FUTO_SYNC',
      );
    } catch (e) {
      LogCollector().log(
        'FUTO ${subscribe ? "subscribe" : "unsubscribe"}($channelId) failed: $e',
        tag: 'FUTO_SYNC',
      );
    }
  }
}
