import 'package:flutter/services.dart';

/// Portrait plus both landscape orientations. Reverse portrait (phone held
/// upside down) is intentionally excluded so the UI never flips 180°.
const List<DeviceOrientation> kAllowedOrientations = [
  DeviceOrientation.portraitUp,
  DeviceOrientation.landscapeLeft,
  DeviceOrientation.landscapeRight,
];

Future<void> applyAllowedOrientations() =>
    SystemChrome.setPreferredOrientations(kAllowedOrientations);
