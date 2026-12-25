import 'package:flutter/services.dart';

/// App-level task lifecycle helpers.
class AppLifecycle {
  static const _channel = MethodChannel('com.fazilvk.fluxtube/lifecycle');

  /// Spotify-style "minimize": moves the whole task to the background while
  /// the activity (and its Flutter state) stays alive. Foreground playback
  /// keeps running with sound and the media notification keeps its controls;
  /// swiping the app away stops it through the task-removed path.
  static Future<void> minimize() async {
    try {
      await _channel.invokeMethod('minimizeApp');
    } on MissingPluginException {
      // Engine without the native channel: finish the activity instead.
      await SystemNavigator.pop();
    } on PlatformException {
      await SystemNavigator.pop();
    }
  }
}
