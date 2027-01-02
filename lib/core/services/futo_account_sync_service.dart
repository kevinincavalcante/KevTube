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
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_related.dart';
import 'package:fluxtube/infrastructure/grayjay/grayjay_channel.dart';
import 'package:fluxtube/infrastructure/newpipe/newpipe_channel.dart';
import 'package:fluxtube/infrastructure/smarttube/smarttube_channel.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

/// Account sync service supporting **SmartTube TV OAuth2** as the primary
/// session and **FUTO (GrayJay) cookies** as an optional fallback:
/// - Reads (subscriptions, history, playlists): try TV OAuth2 first, falling
///   back to FUTO cookies when OAuth2 is signed out or fails.
/// - Writes (edit playlist, create playlist, subscribe/unsubscribe): strictly
///   use TV OAuth2 whenever it is signed in (avoiding silent cross-account
///   writes); only fall back to FUTO when TV OAuth2 is signed out.
class FutoAccountSyncService {
  FutoAccountSyncService._();
  static final FutoAccountSyncService instance = FutoAccountSyncService._();

  static const _newPipeChannel = MethodChannel('com.fazilvk.fluxtube/newpipe');
  static const _ytHistorySyncPrefKey = 'youtube_history_sync_enabled';
  bool? _ytHistorySyncEnabledCache;

  bool _syncingSubs = false;
  bool _syncingHistory = false;
  bool _loadingPlaylists = false;
  List<FutoPlaylistSummary> _cachedPlaylists = [];

  Future<bool> isYoutubeHistorySyncEnabled() async {
    final cached = _ytHistorySyncEnabledCache;
    if (cached != null) return cached;
    final prefs = await SharedPreferences.getInstance();
    final enabled = prefs.getBool(_ytHistorySyncPrefKey) ?? true;
    _ytHistorySyncEnabledCache = enabled;
    return enabled;
  }

  Future<void> setYoutubeHistorySyncEnabled(bool enabled) async {
    _ytHistorySyncEnabledCache = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_ytHistorySyncPrefKey, enabled);
  }

  /// Reports playback start and watch-time progress back to the signed-in TV
  /// OAuth2 YouTube account when the user has history sync enabled.
  Future<void> reportWatchProgress({
    required String videoId,
    required double positionSec,
    required double durationSec,
    bool isStart = false,
    String state = 'playing',
  }) async {
    if (!Platform.isAndroid || videoId.length != 11) return;
    if (!await isYoutubeHistorySyncEnabled()) return;
    if (!await _isTvLoggedIn()) return;
    await SmartTubeChannel.reportPlaybackHistory(
      videoId: videoId,
      positionSec: positionSec,
      durationSec: durationSec,
      isStart: isStart,
      state: state,
    );
  }

  bool _isSupportedService(String ytService) =>
      Platform.isAndroid &&
      (ytService == YouTubeServices.grayjay.name ||
          ytService == YouTubeServices.smarttube.name);

  final Set<String> _sessionLikedIds = {};
  final Set<String> _remoteSubscribedIds = {};
  bool _remoteSubsLoaded = false;
  bool _loadingRemoteSubs = false;

  bool isChannelSubscribedRemote(String channelId) =>
      _remoteSubscribedIds.contains(channelId);

  /// Fast single-call refresh of all subscribed channel IDs from OAuth2/FUTO
  /// without firing per-channel `getChannel` requests. Lets Home cards and
  /// Watch screens immediately show `Subscribed ✓`.
  Future<Set<String>> refreshSubscribedChannelIds({
    required String ytService,
    bool forceRefresh = false,
  }) async {
    if (!_isSupportedService(ytService)) return _remoteSubscribedIds;
    if (_remoteSubsLoaded && !forceRefresh) return _remoteSubscribedIds;
    if (_loadingRemoteSubs) return _remoteSubscribedIds;

    _loadingRemoteSubs = true;
    try {
      List<String> urls = const [];
      if (await _isTvLoggedIn()) {
        try {
          urls = await SmartTubeChannel.getUserSubscriptions();
        } catch (e) {
          LogCollector().log(
            'TV OAuth2 refreshSubscribedChannelIds failed: $e',
            tag: 'TV_SYNC',
          );
        }
      }
      if (urls.isEmpty && await _isFutoLoggedIn()) {
        urls = await GrayJayChannel.getUserSubscriptions();
      }
      final ids = <String>{};
      for (final raw in urls) {
        final cid = _extractChannelId(raw);
        if (cid.isNotEmpty) ids.add(cid);
      }
      if (ids.isNotEmpty) {
        _remoteSubscribedIds
          ..clear()
          ..addAll(ids);
        _remoteSubsLoaded = true;
      }
      LogCollector().log(
        'Remote subscribed IDs refreshed: count=${_remoteSubscribedIds.length}',
        tag: 'TV_SYNC',
      );
      return _remoteSubscribedIds;
    } catch (_) {
      return _remoteSubscribedIds;
    } finally {
      _loadingRemoteSubs = false;
    }
  }

  bool isVideoLikedInSession(String videoId) =>
      _sessionLikedIds.contains(videoId);

  Future<bool> isTvLoggedIn() => _isTvLoggedIn();

  Future<bool> _isTvLoggedIn() async {
    if (!Platform.isAndroid) return false;
    try {
      return await SmartTubeChannel.getTvAuthStatus();
    } catch (_) {
      return false;
    }
  }

  Future<bool> _isFutoLoggedIn() async {
    if (!Platform.isAndroid) return false;
    try {
      return await GrayJayChannel.getAuthStatus();
    } catch (_) {
      return false;
    }
  }

  Future<bool> isLoggedIn() async {
    if (!Platform.isAndroid) return false;
    return (await _isTvLoggedIn()) || (await _isFutoLoggedIn());
  }

  void invalidatePlaylistCache() {
    _cachedPlaylists = [];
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

  Future<int> syncSubscriptions(BuildContext context, {int maxNew = 200}) async {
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
      List<String> urls = const [];
      if (await _isTvLoggedIn()) {
        try {
          urls = await SmartTubeChannel.getUserSubscriptions();
        } catch (e) {
          LogCollector().log(
            'TV OAuth2 subscriptions fetch failed, trying FUTO fallback: $e',
            tag: 'TV_SYNC',
          );
        }
      }
      if (urls.isEmpty && await _isFutoLoggedIn()) {
        urls = await GrayJayChannel.getUserSubscriptions();
      }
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
      final imported = <Subscribe>[];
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
            imported.add(sub);
            added++;
          }
        }
      }

      // One bulk emission: a single list swap instead of one bloc event per
      // channel, so the subscriptions screen does not blink channel-by-channel
      // and the Home feed refresh fires once, not once per import.
      if (imported.isNotEmpty && context.mounted) {
        subscribeBloc.add(SubscribeEvent.addSubscribeBulk(
          channels: imported,
          profileName: profileName,
        ));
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
      var items = <NewPipeRelatedStream>[];
      if (await _isTvLoggedIn()) {
        try {
          final tvResp = await SmartTubeChannel.getUserHistory();
          items = tvResp.videos ?? const [];
        } catch (e) {
          LogCollector().log(
            'TV OAuth2 history fetch failed, trying FUTO fallback: $e',
            tag: 'TV_SYNC',
          );
        }
      }
      if (items.isEmpty && await _isFutoLoggedIn()) {
        final futoResp = await GrayJayChannel.getUserHistory();
        items = futoResp.videos ?? const [];
      }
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
      // 1) Primary: SmartTube TV OAuth2 (fast single-call summary fetch).
      if (await _isTvLoggedIn()) {
        try {
          final rawSummaries =
              await SmartTubeChannel.getUserPlaylistSummaries();
          final tvSummaries = <FutoPlaylistSummary>[];
          for (final item in rawSummaries) {
            final id = (item['id'] as String?)?.trim() ?? '';
            final title = (item['title'] as String?)?.trim() ?? '';
            final thumb = item['thumbnailUrl'] as String?;
            final count = (item['videoCount'] as num?)?.toInt() ?? 0;
            if (id.isNotEmpty && title.isNotEmpty && count > 0) {
              tvSummaries.add(FutoPlaylistSummary(
                id: id,
                title: title,
                thumbnailUrl: thumb,
                videoCount: count,
              ));
            }
          }
          if (tvSummaries.isNotEmpty) {
            _cachedPlaylists = tvSummaries;
            LogCollector().log(
              'TV OAuth2 playlists loaded: visible=${tvSummaries.length}',
              tag: 'TV_SYNC',
            );
            return tvSummaries;
          }
        } catch (e) {
          LogCollector().log(
            'TV OAuth2 playlists load failed, trying FUTO fallback: $e',
            tag: 'TV_SYNC',
          );
        }
      }

      // 2) Fallback: FUTO (GrayJay) cookie session.
      if (!await _isFutoLoggedIn()) return _cachedPlaylists;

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
  /// (`WL` or a user `PL...` list). Uses SmartTube TV OAuth2 as primary;
  /// falls back to FUTO (GrayJay) cookies ONLY when TV OAuth2 is signed out
  /// (so writes never mix two different Google accounts).
  Future<bool> syncSaveToPlaylist({
    required String videoId,
    required String playlistId,
    required bool add,
    required String ytService,
  }) async {
    if (!_isSupportedService(ytService)) return false;
    final tvLoggedIn = await _isTvLoggedIn();
    if (tvLoggedIn) {
      try {
        final ok = await SmartTubeChannel.editPlaylistVideo(
          playlistId: playlistId,
          videoId: videoId,
          add: add,
        );
        LogCollector().log(
          'TV OAuth2 playlist $playlistId ${add ? "add" : "remove"}($videoId) -> ok=$ok',
          tag: 'TV_SYNC',
        );
        if (ok) _cachedPlaylists = [];
        return ok;
      } catch (e) {
        LogCollector().log(
          'TV OAuth2 playlist $playlistId ${add ? "add" : "remove"}($videoId) failed: $e',
          tag: 'TV_SYNC',
        );
        return false;
      }
    }
    if (!await _isFutoLoggedIn()) return false;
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
    if (await _isTvLoggedIn()) {
      try {
        final id = await SmartTubeChannel.createPlaylist(
          title: title,
          videoId: videoId,
        );
        LogCollector().log(
          'TV OAuth2 playlist create("$title") -> id=$id',
          tag: 'TV_SYNC',
        );
        if (id != null) _cachedPlaylists = [];
        return id;
      } catch (e) {
        LogCollector().log(
          'TV OAuth2 playlist create("$title") failed: $e',
          tag: 'TV_SYNC',
        );
        return null;
      }
    }
    if (!await _isFutoLoggedIn()) return null;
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

  /// Deletes a user-owned YouTube playlist via SmartTube TV OAuth2.
  /// Built-in playlists (`WL`, `LL`, etc.) cannot be deleted.
  Future<bool> deleteUserPlaylist({
    required String playlistId,
    required String ytService,
  }) async {
    final cleanId = playlistId.replaceFirst(RegExp(r'^VL'), '').trim();
    if (!_isSupportedService(ytService)) return false;
    if (cleanId.length < 5 || cleanId == 'WL' || cleanId == 'LL') return false;
    if (!await _isTvLoggedIn()) return false;
    try {
      final ok = await SmartTubeChannel.deletePlaylist(cleanId);
      LogCollector().log(
        'TV OAuth2 playlist delete($cleanId) -> ok=$ok',
        tag: 'TV_SYNC',
      );
      if (ok) _cachedPlaylists = [];
      return ok;
    } catch (e) {
      LogCollector().log(
        'TV OAuth2 playlist delete($cleanId) failed: $e',
        tag: 'TV_SYNC',
      );
      return false;
    }
  }

  /// Likes or unlikes [videoId] on YouTube via SmartTube TV OAuth2.
  Future<bool> syncLikeVideo({
    required String videoId,
    required bool like,
    required String ytService,
  }) async {
    if (!_isSupportedService(ytService)) return false;
    if (!await _isTvLoggedIn()) return false;
    try {
      final ok = await SmartTubeChannel.setLike(
        videoId: videoId,
        like: like,
      );
      if (ok) {
        if (like) {
          _sessionLikedIds.add(videoId);
        } else {
          _sessionLikedIds.remove(videoId);
        }
      }
      LogCollector().log(
        'TV OAuth2 ${like ? "like" : "removelike"}($videoId) -> ok=$ok',
        tag: 'TV_SYNC',
      );
      return ok;
    } catch (e) {
      LogCollector().log(
        'TV OAuth2 ${like ? "like" : "removelike"}($videoId) failed: $e',
        tag: 'TV_SYNC',
      );
      return false;
    }
  }

  Future<void> syncSubscribeChannel({
    required String channelId,
    required bool subscribe,
    required String ytService,
  }) async {
    if (subscribe) {
      _remoteSubscribedIds.add(channelId);
    } else {
      _remoteSubscribedIds.remove(channelId);
    }
    if (!_isSupportedService(ytService)) return;
    if (await _isTvLoggedIn()) {
      try {
        final ok = await SmartTubeChannel.setSubscribed(
          channelId: channelId,
          subscribe: subscribe,
        );
        LogCollector().log(
          'TV OAuth2 ${subscribe ? "subscribe" : "unsubscribe"}($channelId) -> ok=$ok',
          tag: 'TV_SYNC',
        );
      } catch (e) {
        LogCollector().log(
          'TV OAuth2 ${subscribe ? "subscribe" : "unsubscribe"}($channelId) failed: $e',
          tag: 'TV_SYNC',
        );
      }
      return;
    }
    if (!await _isFutoLoggedIn()) return;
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
