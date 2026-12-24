import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Top-level experience switch toggled by tapping the KEVTUBE / KEVTUNE logo
/// in the floating app bar.
enum AppMode {
  video,
  music,
}

/// User preference for which mode opens when the app launches.
enum StartupAppMode {
  video,
  music,
  lastUsed,
}

const _kStartupModeKey = 'app_startup_mode';
const _kLastUsedModeKey = 'app_last_used_mode';

final ValueNotifier<AppMode> appModeNotifier = ValueNotifier(AppMode.video);
final ValueNotifier<StartupAppMode> startupAppModeNotifier =
    ValueNotifier(StartupAppMode.video);

/// Loads the saved startup mode and applies it before [runApp] so the app
/// opens straight into KEVTUBE or KEVTUNE with no visual flash.
Future<void> initAppMode() async {
  final prefs = await SharedPreferences.getInstance();
  final rawStartup = prefs.getString(_kStartupModeKey);
  final startup = switch (rawStartup) {
    'music' => StartupAppMode.music,
    'last_used' => StartupAppMode.lastUsed,
    _ => StartupAppMode.video,
  };
  startupAppModeNotifier.value = startup;

  switch (startup) {
    case StartupAppMode.video:
      appModeNotifier.value = AppMode.video;
    case StartupAppMode.music:
      appModeNotifier.value = AppMode.music;
    case StartupAppMode.lastUsed:
      final last = prefs.getString(_kLastUsedModeKey);
      appModeNotifier.value = last == 'music' ? AppMode.music : AppMode.video;
  }
}

Future<void> setStartupAppMode(StartupAppMode mode) async {
  startupAppModeNotifier.value = mode;
  final prefs = await SharedPreferences.getInstance();
  final encoded = switch (mode) {
    StartupAppMode.video => 'video',
    StartupAppMode.music => 'music',
    StartupAppMode.lastUsed => 'last_used',
  };
  await prefs.setString(_kStartupModeKey, encoded);
}

void setAppMode(AppMode mode) {
  appModeNotifier.value = mode;
  SharedPreferences.getInstance().then(
    (prefs) => prefs.setString(
      _kLastUsedModeKey,
      mode == AppMode.music ? 'music' : 'video',
    ),
  );
}

void toggleAppMode() {
  setAppMode(
    appModeNotifier.value == AppMode.video ? AppMode.music : AppMode.video,
  );
}
