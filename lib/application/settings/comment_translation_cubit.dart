import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Toggle for on-device (ML Kit) comment translation.
///
/// Deliberately kept outside the main SettingsState freezed union (no
/// codegen churn for a single feature flag) and persisted directly in
/// SharedPreferences. Defaults to enabled: translation only runs when the
/// user taps "Translate" on a comment, and everything happens on-device.
class CommentTranslationCubit extends Cubit<bool> {
  CommentTranslationCubit() : super(true) {
    unawaited(_load());
  }

  static const _key = 'comment_translation_enabled';

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!isClosed) emit(prefs.getBool(_key) ?? true);
  }

  Future<void> toggle() async {
    final next = !state;
    emit(next);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_key, next);
  }
}
