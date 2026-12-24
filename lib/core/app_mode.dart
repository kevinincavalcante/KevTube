import 'package:flutter/foundation.dart';

/// Top-level experience switch toggled by tapping the KEVTUBE / KEVTUNE logo
/// in the floating app bar.
enum AppMode {
  video,
  music,
}

final ValueNotifier<AppMode> appModeNotifier = ValueNotifier(AppMode.video);

void toggleAppMode() {
  appModeNotifier.value =
      appModeNotifier.value == AppMode.video ? AppMode.music : AppMode.video;
}
