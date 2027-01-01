import 'dart:async';

import 'package:fluxtube/domain/subscribes/models/subscribe.dart';
import 'package:fluxtube/infrastructure/smarttube/smarttube_channel.dart';
import 'package:fluxtube/widgets/thumbnail_image.dart';

/// Dart-side façade over the native persistent channel-avatar cache/lookup
/// (`ChannelAvatarResolver.kt`). Cards with a missing avatar URL ask this
/// service lazily once they are bound; the native side dedupes, persists and
/// reuses related-video avatars, so one lookup warms the whole visible page.
class ChannelAvatarService {
  ChannelAvatarService._();

  static final ChannelAvatarService instance = ChannelAvatarService._();

  final Map<String, String> _cache = {};
  final Map<String, Future<String?>> _inFlight = {};
  final Set<String> _pushed = {};
  final Set<String> _seededSubscriptions = {};

  static String? _id(String? channelId) {
    final id = (channelId ?? '').trim();
    return id.startsWith('UC') ? id : null;
  }

  static String? _nameKey(String? name) {
    final clean = (name ?? '').trim().toLowerCase();
    return clean.isEmpty ? null : clean;
  }

  static String _cacheKey({String? id, String? name}) {
    if (id != null) return 'id:$id';
    return 'name:$name';
  }

  String? cached({String? channelId, String? name}) {
    final id = _id(channelId);
    final nameKey = _nameKey(name);
    if (id != null) {
      final hit = _cache['id:$id'];
      if (hit != null) return hit;
    }
    if (nameKey != null) return _cache['name:$nameKey'];
    return null;
  }

  /// Stores a known avatar URL in memory (and persists it to the native cache
  /// once per session) so other cards/next launches hit the cache.
  String? remember({String? channelId, String? name, String? url}) {
    final normalized = normalizeAvatarUrl(url ?? '');
    if (normalized.isEmpty) return null;
    final id = _id(channelId);
    final nameKey = _nameKey(name);
    if (id == null && nameKey == null) return normalized;
    if (id != null) _cache['id:$id'] = normalized;
    if (nameKey != null) _cache['name:$nameKey'] = normalized;
    final pushKey = '${id ?? ''}|${nameKey ?? ''}|$normalized';
    if (_pushed.add(pushKey)) {
      unawaited(
        SmartTubeChannel.putChannelAvatar(
          channelId: id,
          name: (name ?? '').trim().isEmpty ? null : name!.trim(),
          url: normalized,
        ),
      );
    }
    return normalized;
  }

  /// Seeds the persistent cache from the locally stored subscribed channels.
  void seedSubscriptions(List<Subscribe> subscriptions) {
    final entries = <Map<String, String?>>[];
    for (final sub in subscriptions) {
      final url = normalizeAvatarUrl(sub.avatarUrl ?? '');
      if (url.isEmpty) continue;
      final id = _id(sub.id);
      final name = sub.channelName.trim();
      final nameKey = _nameKey(name);
      if (id != null) _cache['id:$id'] = url;
      if (nameKey != null) _cache['name:$nameKey'] = url;
      final dedupe = '${id ?? ''}|${nameKey ?? ''}|$url';
      if (!_seededSubscriptions.add(dedupe)) continue;
      entries.add({
        'channelId': id,
        'name': name.isEmpty ? null : name,
        'url': url,
      });
    }
    if (entries.isNotEmpty) {
      unawaited(SmartTubeChannel.seedChannelAvatars(entries));
    }
  }

  /// Returns the cached avatar or performs one lazy lookup. Concurrent calls
  /// for the same channel share the same future. Returns null when nothing was
  /// found right now; the caller may try again on a later bind.
  Future<String?> resolve({
    String? channelId,
    String? name,
    String? videoId,
  }) async {
    final id = _id(channelId);
    final cleanName = (name ?? '').trim();
    final nameKey = _nameKey(cleanName);
    final keyId = _cacheKey(id: id, name: nameKey);
    final cachedUrl = cached(channelId: id, name: cleanName);
    if (cachedUrl != null) return cachedUrl;
    if (id == null && nameKey == null) return null;

    final existing = _inFlight[keyId];
    if (existing != null) return existing;

    final future = _resolveRemote(
      id: id,
      name: cleanName.isEmpty ? null : cleanName,
      nameKey: nameKey,
      videoId: videoId,
    );
    _inFlight[keyId] = future;
    try {
      return await future;
    } finally {
      _inFlight.remove(keyId);
    }
  }

  Future<String?> _resolveRemote({
    required String? id,
    required String? name,
    required String? nameKey,
    required String? videoId,
  }) async {
    try {
      final raw = await SmartTubeChannel.fetchChannelAvatar(
        channelId: id,
        name: name,
        videoId: videoId,
      );
      if (raw == null) return null;
      final url = normalizeAvatarUrl(raw);
      if (url.isEmpty) return null;
      if (id != null) _cache['id:$id'] = url;
      if (nameKey != null) _cache['name:$nameKey'] = url;
      _pushed.add('${id ?? ''}|${nameKey ?? ''}|$url');
      return url;
    } catch (_) {
      // Non-Android platforms / missing plugin / bridge error: treat as no
      // answer so the caller can retry later.
      return null;
    }
  }
}
