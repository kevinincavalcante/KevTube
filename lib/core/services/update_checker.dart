import 'dart:developer' as dev;
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fluxtube/core/settings.dart';
import 'package:fluxtube/domain/update/update_info.dart';
import 'package:fluxtube/infrastructure/database/database.dart';
import 'package:fluxtube/presentation/settings/utils/launch_url.dart';
import 'package:fluxtube/widgets/update_available_dialog.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Checks GitHub Releases for a newer FluxTube build than the one currently
/// installed.
///
/// Two entry points share the same fetch/compare logic but show the result
/// differently:
///  * [checkOnStartup] — silent, throttled, skipped entirely once the user
///    has picked "Never show again". Shows a 3-button dialog (Later / Update
///    / Never show again) when a newer release exists, says nothing otherwise.
///  * [checkManually] — always hits the network, ignores the throttle and the
///    "never show again" flag (an explicit tap is explicit consent), and
///    always gives feedback — the 2-button dialog (Close / Download) when
///    there's an update, a snackbar when the app is already current.
enum UpdateInstallStatus {
  launchedInstaller,
  needsPermission,
  noAsset,
  installFailed,
}

class UpdateChecker {
  static final UpdateChecker _instance = UpdateChecker._();
  factory UpdateChecker() => _instance;
  UpdateChecker._();

  // This fork's own releases (kevinincavalcante/KevTube), NOT the upstream
  // author's mu-fazil-vk/fluxtube this code was inherited from - checking
  // upstream here either never finds KevTube builds or, worse, offers an
  // upstream FluxTube build as an "update".
  static const _repo = 'kevinincavalcante/KevTube';
  static const _minCheckInterval = Duration(hours: 12);
  static const _updaterChannel = MethodChannel('com.fazilvk.fluxtube/updater');

  final _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 10),
    headers: {'Accept': 'application/vnd.github+json'},
  ));

  final _downloadDio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 20),
    receiveTimeout: const Duration(minutes: 10),
    followRedirects: true,
    maxRedirects: 8,
  ));

  AppDatabase get _db => AppDatabase.instance;

  Future<void> checkOnStartup(BuildContext context) async {
    try {
      final neverShow = await _db.getSetting(updateCheckNeverShowKey);
      if (neverShow == 'true') return;
      if (!await _throttleElapsed()) return;

      final info = await _fetchNewerRelease();
      await _stampCheck();
      if (info == null || !context.mounted) return;

      await showUpdateAvailableDialog(context,
          info: info, showThreeButtons: true);
    } catch (e) {
      dev.log('startup check failed: $e', name: 'UpdateChecker');
    }
  }

  Future<void> checkManually(BuildContext context) async {
    UpdateInfo? info;
    String? error;
    try {
      info = await _fetchNewerRelease();
      await _stampCheck();
    } catch (e) {
      error = e.toString();
      dev.log('manual check failed: $e', name: 'UpdateChecker');
    }

    if (!context.mounted) return;

    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text("Couldn't check for updates. Try again later.")),
      );
      return;
    }

    if (info == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("You're on the latest version.")),
      );
      return;
    }

    await showUpdateAvailableDialog(context,
        info: info, showThreeButtons: false);
  }

  Future<void> neverShowAgain() =>
      _db.setSetting(updateCheckNeverShowKey, 'true');

  Future<void> openRelease(String htmlUrl) =>
      urlLaunch(htmlUrl, openInBrowser: true);

  /// Downloads the best matching APK for this device directly into the app's
  /// private `cacheDir/updates/` folder. Returns the local file path, or
  /// `null` if no APK asset is attached or the platform isn't Android.
  Future<String?> downloadUpdateApk({
    required UpdateInfo info,
    required void Function(double progress, int received, int total) onProgress,
    CancelToken? cancelToken,
  }) async {
    if (!Platform.isAndroid) return null;

    final rawAbis =
        await _updaterChannel.invokeListMethod<String>('getDeviceAbis');
    final abis = rawAbis ?? const <String>[];
    final asset = info.pickApkAsset(abis);
    if (asset == null) return null;

    final updatesDirPath =
        await _updaterChannel.invokeMethod<String>('getUpdatesDir');
    if (updatesDirPath == null || updatesDirPath.isEmpty) {
      throw Exception('Could not access updates cache directory');
    }

    final dir = Directory(updatesDirPath);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    // Remove stale APKs so cacheDir doesn't accumulate old builds.
    await for (final entity in dir.list()) {
      if (entity is File && entity.path.toLowerCase().endsWith('.apk')) {
        try {
          await entity.delete();
        } catch (_) {}
      }
    }

    final safeVersion = info.version.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final savePath = '${dir.path}/kevtube-$safeVersion.apk';
    final expectedTotal = asset.size > 0 ? asset.size : -1;

    await _downloadDio.download(
      asset.downloadUrl,
      savePath,
      cancelToken: cancelToken,
      deleteOnError: true,
      onReceiveProgress: (received, total) {
        final effectiveTotal = total > 0 ? total : expectedTotal;
        final progress = effectiveTotal > 0
            ? (received / effectiveTotal).clamp(0.0, 1.0)
            : 0.0;
        onProgress(progress, received, effectiveTotal);
      },
    );

    return savePath;
  }

  /// Hands a downloaded APK to Android's system package installer, asking the
  /// user for "Install unknown apps" permission first when not yet granted.
  Future<UpdateInstallStatus> installApk(String apkPath) async {
    if (!Platform.isAndroid) return UpdateInstallStatus.noAsset;
    final allowed =
        await _updaterChannel.invokeMethod<bool>('canInstallPackages') ?? false;
    if (!allowed) {
      await _updaterChannel.invokeMethod<bool>('openInstallSettings');
      return UpdateInstallStatus.needsPermission;
    }
    final ok = await _updaterChannel.invokeMethod<bool>(
          'installApk',
          {'path': apkPath},
        ) ??
        false;
    return ok
        ? UpdateInstallStatus.launchedInstaller
        : UpdateInstallStatus.installFailed;
  }

  Future<UpdateInfo?> _fetchNewerRelease() async {
    final response =
        await _dio.get('https://api.github.com/repos/$_repo/releases/latest');
    final data = response.data;
    if (data is! Map<String, dynamic>) return null;

    final info = UpdateInfo.fromGitHubRelease(data);
    if (info.version.isEmpty || info.htmlUrl.isEmpty) return null;

    final packageInfo = await PackageInfo.fromPlatform();
    final currentVersion = packageInfo.version;
    final rawBuild = int.tryParse(packageInfo.buildNumber) ?? 0;
    // Split-APK builds add per-ABI versionCode offsets (multiples of 1000:
    // armeabi-v7a +1000, arm64-v8a +2000, x86_64 +4000) on top of the
    // stamped run number - verified on a real split APK: run 77 shipped
    // as versionCode 2077. Strip the offset so buildNumber compares
    // against the tag's -run-N. (Only breaks if run numbers reach 1000,
    // where it fails open to prompting.)
    final currentBuild = rawBuild >= 1000 ? rawBuild % 1000 : rawBuild;
    return _isNewer(info.version, currentVersion, currentBuild) ? info : null;
  }

  Future<bool> _throttleElapsed() async {
    final raw = await _db.getSetting(updateCheckLastCheckKey);
    final last = DateTime.tryParse(raw ?? '');
    if (last == null) return true;
    return DateTime.now().difference(last) >= _minCheckInterval;
  }

  Future<void> _stampCheck() =>
      _db.setSetting(updateCheckLastCheckKey, DateTime.now().toIso8601String());

  /// Compares a release tag against the installed build.
  ///
  /// Release tags look like `0.10.3-18-run-68` (pubspec `0.10.3+18` with the
  /// `+` turned into `-`, plus the workflow run number), and the release
  /// workflow stamps that same run number into the APK as `--build-number`,
  /// so [PackageInfo.buildNumber] of a current install IS its run number.
  /// Compare core version (`0.10.3`) first; on a tie, compare the effective
  /// build: the tag's `-run-N` when present, else its `-N` segment, else 0 -
  /// against the installed build number. Installs predating the workflow
  /// stamp carry the static pubspec build (18), so they prompt once and
  /// then compare exactly. Tags without any build segment fall back to
  /// core-only comparison (the previous behavior).
  static bool _isNewer(String remote, String localVersion, int localBuild) {
    final remoteParsed = _parseRemote(remote);
    final localParts = _numericParts(localVersion);
    final remoteParts = remoteParsed.core;
    final length = remoteParts.length > localParts.length
        ? remoteParts.length
        : localParts.length;
    for (var i = 0; i < length; i++) {
      final r = i < remoteParts.length ? remoteParts[i] : 0;
      final l = i < localParts.length ? localParts[i] : 0;
      if (r != l) return r > l;
    }
    return remoteParsed.effectiveBuild > localBuild;
  }

  static ({List<int> core, int effectiveBuild}) _parseRemote(String remote) {
    final match =
        RegExp(r'^(\d+(?:\.\d+)*)(?:-(\d+))?(?:-run-(\d+))?').firstMatch(remote);
    if (match == null) {
      return (core: _numericParts(remote), effectiveBuild: 0);
    }
    final core = _numericParts(match.group(1)!);
    final run = match.group(3);
    final build = match.group(2);
    final effectiveBuild =
        (run != null ? int.tryParse(run) : null) ??
            (build != null ? int.tryParse(build) : null) ??
            0;
    return (core: core, effectiveBuild: effectiveBuild);
  }

  static List<int> _numericParts(String version) {
    final core = version.split(RegExp(r'[-+]')).first;
    return core.split('.').map((p) => int.tryParse(p) ?? 0).toList();
  }
}
