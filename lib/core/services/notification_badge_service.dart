import 'dart:async';
import 'dart:developer' as dev;

import 'package:flutter/foundation.dart';
import 'package:fluxtube/infrastructure/grayjay/grayjay_channel.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Tracks the unread YouTube notification count for the bell badge in the
/// KEVTUBE header.
///
/// The inbox endpoint is relatively expensive (Web cookies + SAPISIDHASH), so
/// the count is cached in SharedPreferences and refreshed at most once per
/// [_minRefreshInterval] unless [refresh] is forced. The notifications screen
/// feeds the service its locally-read keys and freshly loaded pages so the
/// badge stays in sync without extra network calls.
class NotificationBadgeService {
  NotificationBadgeService._();

  static final NotificationBadgeService instance = NotificationBadgeService._();

  static const readPrefsKey = 'kevtube_read_notifications';
  static const _unreadPrefsKey = 'kevtube_unread_notification_keys';
  static const _lastFetchPrefsKey = 'kevtube_notifications_last_fetch';
  static const _maxStoredKeys = 300;
  static const _minRefreshInterval = Duration(minutes: 5);

  final ValueNotifier<int> unreadCount = ValueNotifier<int>(0);

  final Set<String> _readKeys = {};
  final Set<String> _unreadKeys = {};
  DateTime? _lastFetch;
  bool _loaded = false;
  bool _refreshing = false;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      _readKeys
        ..clear()
        ..addAll(prefs.getStringList(readPrefsKey) ?? const []);
      _unreadKeys
        ..clear()
        ..addAll(prefs.getStringList(_unreadPrefsKey) ?? const []);
      _lastFetch =
          DateTime.tryParse(prefs.getString(_lastFetchPrefsKey) ?? '');
      _recompute();
    } catch (_) {
      // Best-effort cache: badge simply starts hidden.
    }
  }

  void _recompute() {
    _unreadKeys.removeAll(_readKeys);
    final count = _unreadKeys.length;
    if (unreadCount.value != count) unreadCount.value = count;
  }

  /// Refreshes the unread count from YouTube's inbox (throttled).
  Future<void> refresh({bool force = false}) async {
    await ensureLoaded();
    if (_refreshing) return;
    if (!force &&
        _lastFetch != null &&
        DateTime.now().difference(_lastFetch!) < _minRefreshInterval) {
      return;
    }
    _refreshing = true;
    try {
      final page = await GrayJayChannel.getNotifications();
      _lastFetch = DateTime.now();
      _unreadKeys.clear();
      if (!page.needsWebLogin) {
        for (final item in page.items) {
          if (item.unread && !_readKeys.contains(item.readKey)) {
            _unreadKeys.add(item.readKey);
          }
        }
      }
      _recompute();
      await _persistState();
    } catch (e) {
      dev.log('notification badge refresh failed: $e',
          name: 'NotificationBadge');
    } finally {
      _refreshing = false;
    }
  }

  /// Called by the notifications screen after every (re)load so the badge
  /// reflects exactly what is displayed and doesn't trigger another fetch.
  Future<void> applyLoadedItems(
    Iterable<YouTubeNotificationItem> items, {
    bool reset = false,
  }) async {
    await ensureLoaded();
    if (reset) _unreadKeys.clear();
    for (final item in items) {
      if (item.unread && !_readKeys.contains(item.readKey)) {
        _unreadKeys.add(item.readKey);
      } else if (!item.unread) {
        _unreadKeys.remove(item.readKey);
      }
    }
    _lastFetch = DateTime.now();
    _recompute();
    await _persistState();
  }

  /// Syncs the locally-read keys (mark one / mark all as read) and recomputes
  /// the badge immediately without a network round-trip.
  Future<void> syncReadKeys(Iterable<String> readKeys) async {
    await ensureLoaded();
    _readKeys
      ..clear()
      ..addAll(readKeys);
    _recompute();
    await _persistState(persistRead: true);
  }

  Future<void> _persistState({bool persistRead = false}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (persistRead) {
        await prefs.setStringList(
          readPrefsKey,
          _trimmed(_readKeys),
        );
      }
      await prefs.setStringList(
        _unreadPrefsKey,
        _trimmed(_unreadKeys),
      );
      if (_lastFetch != null) {
        await prefs.setString(
          _lastFetchPrefsKey,
          _lastFetch!.toIso8601String(),
        );
      }
    } catch (_) {
      // Best-effort local cache.
    }
  }

  static List<String> _trimmed(Set<String> keys) {
    final list = keys.toList();
    if (list.length <= _maxStoredKeys) return list;
    return list.sublist(list.length - _maxStoredKeys);
  }
}
