/// A single downloadable file attached to a GitHub Release.
class UpdateAsset {
  final String name;
  final String downloadUrl;
  final int size;

  const UpdateAsset({
    required this.name,
    required this.downloadUrl,
    required this.size,
  });

  factory UpdateAsset.fromJson(Map<String, dynamic> json) => UpdateAsset(
        name: (json['name'] as String?) ?? '',
        downloadUrl: (json['browser_download_url'] as String?) ?? '',
        size: (json['size'] as num?)?.toInt() ?? 0,
      );
}

/// A newer release fetched from GitHub, ready to be shown in the
/// update-available dialog. Hand-written rather than JSON-serializable
/// codegen — the shape only ever comes from one place ([UpdateChecker]) and
/// this project's `build_runner` currently can't complete a build (see
/// `newpipe_chapter.dart`'s doc comment for why).
class UpdateInfo {
  final String version;
  final String releaseName;
  final String changelog;
  final String htmlUrl;
  final List<UpdateAsset> assets;

  const UpdateInfo({
    required this.version,
    required this.releaseName,
    required this.changelog,
    required this.htmlUrl,
    this.assets = const [],
  });

  /// Picks the best APK for [deviceAbis] (e.g. `app-arm64-v8a-release.apk`),
  /// falling back to the universal `app-release.apk`, then any `.apk` asset.
  UpdateAsset? pickApkAsset(List<String> deviceAbis) {
    final apks = assets
        .where((a) =>
            a.name.toLowerCase().endsWith('.apk') && a.downloadUrl.isNotEmpty)
        .toList();
    if (apks.isEmpty) return null;

    for (final abi in deviceAbis) {
      final target = 'app-${abi.toLowerCase()}-release.apk';
      final match =
          apks.where((a) => a.name.toLowerCase() == target).firstOrNull;
      if (match != null) return match;
    }

    final universal =
        apks.where((a) => a.name.toLowerCase() == 'app-release.apk').firstOrNull;
    if (universal != null) return universal;

    return apks.first;
  }

  factory UpdateInfo.fromGitHubRelease(Map<String, dynamic> json) {
    final tag = (json['tag_name'] as String?) ?? '';
    final rawAssets = json['assets'];
    final assets = <UpdateAsset>[];
    if (rawAssets is List) {
      for (final item in rawAssets) {
        if (item is Map<String, dynamic>) {
          final asset = UpdateAsset.fromJson(item);
          if (asset.name.isNotEmpty && asset.downloadUrl.isNotEmpty) {
            assets.add(asset);
          }
        }
      }
    }
    return UpdateInfo(
      version: tag.startsWith('v') ? tag.substring(1) : tag,
      releaseName: (json['name'] as String?)?.trim().isNotEmpty == true
          ? json['name'] as String
          : tag,
      changelog: (json['body'] as String?)?.trim() ?? '',
      htmlUrl: (json['html_url'] as String?) ?? '',
      assets: assets,
    );
  }
}
