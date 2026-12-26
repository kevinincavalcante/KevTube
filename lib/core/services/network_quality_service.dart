import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persists separate default video qualities for **Wi-Fi** and **Mobile Data**
/// (each supporting `'auto'` or an explicit resolution like `'720p'` / `'1080p'`),
/// matching MeeTube's connection-aware quality settings without needing new
/// Freezed fields or third-party connectivity plugins.
class NetworkQualityService extends ChangeNotifier {
  static final NetworkQualityService _instance =
      NetworkQualityService._internal();
  factory NetworkQualityService() => _instance;
  NetworkQualityService._internal();

  static const _channel = MethodChannel('com.fazilvk.fluxtube/smarttube');
  static const _prefWifiKey = 'kevtube_wifi_quality';
  static const _prefMobileKey = 'kevtube_mobile_quality';

  static const List<String> wifiOptions = [
    'auto',
    '360p',
    '480p',
    '720p',
    '1080p',
    '1440p',
    '2160p',
  ];

  static const List<String> mobileOptions = [
    'auto',
    '144p',
    '240p',
    '360p',
    '480p',
    '720p',
    '1080p',
  ];

  String _wifiQuality = 'auto';
  String _mobileQuality = 'auto';
  bool _loaded = false;
  String _lastNetworkType = 'other';

  String get wifiQuality => _wifiQuality;
  String get mobileQuality => _mobileQuality;
  String get lastNetworkType => _lastNetworkType;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedWifi = prefs.getString(_prefWifiKey);
      final savedMobile = prefs.getString(_prefMobileKey);
      if (savedWifi != null && wifiOptions.contains(savedWifi)) {
        _wifiQuality = savedWifi;
      }
      if (savedMobile != null && mobileOptions.contains(savedMobile)) {
        _mobileQuality = savedMobile;
      }
      _loaded = true;
      notifyListeners();
    } catch (_) {
      _loaded = true;
    }
  }

  Future<void> setWifiQuality(String value) async {
    if (!wifiOptions.contains(value)) return;
    _wifiQuality = value;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefWifiKey, value);
    } catch (_) {}
  }

  Future<void> setMobileQuality(String value) async {
    if (!mobileOptions.contains(value)) return;
    _mobileQuality = value;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefMobileKey, value);
    } catch (_) {}
  }

  /// Queries Android's `ConnectivityManager` (`wifi`, `mobile`, `offline`, `other`).
  Future<String> refreshNetworkType() async {
    if (!Platform.isAndroid) return 'other';
    try {
      final type = await _channel.invokeMethod<String>('getNetworkType');
      _lastNetworkType = type ?? 'other';
    } catch (_) {
      _lastNetworkType = 'other';
    }
    return _lastNetworkType;
  }

  /// Synchronous lookup using the last known network type.
  /// Returns `'Auto'` when the active network is set to `'auto'`, or the
  /// configured resolution otherwise (falling back to [fallbackDefault]).
  String effectiveQualitySync(String fallbackDefault) {
    final chosen = switch (_lastNetworkType) {
      'wifi' => _wifiQuality,
      'mobile' => _mobileQuality,
      _ => 'auto',
    };
    if (chosen == 'auto') return fallbackDefault;
    return chosen;
  }

  /// Async helper to refresh the network type before picking a video stream.
  Future<String> resolveEffectiveQuality(String fallbackDefault) async {
    await ensureLoaded();
    await refreshNetworkType();
    return effectiveQualitySync(fallbackDefault);
  }
}
