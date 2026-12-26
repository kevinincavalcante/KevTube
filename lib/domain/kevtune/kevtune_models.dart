class KevTuneAuthStatus {
  const KevTuneAuthStatus({
    required this.webSignedIn,
    required this.tvSignedIn,
    required this.mode,
  });

  final bool webSignedIn;
  final bool tvSignedIn;

  /// `'web'` (full YT Music cookies + SAPISIDHASH), `'tv'` (TV OAuth2 fallback),
  /// or `'anonymous'`.
  final String mode;

  factory KevTuneAuthStatus.fromJson(Map<String, dynamic> json) =>
      KevTuneAuthStatus(
        webSignedIn: json['webSignedIn'] == true,
        tvSignedIn: json['tvSignedIn'] == true,
        mode: (json['mode'] as String?) ?? 'anonymous',
      );

  static const anonymous = KevTuneAuthStatus(
    webSignedIn: false,
    tvSignedIn: false,
    mode: 'anonymous',
  );
}

class KevTuneItem {
  const KevTuneItem({
    required this.title,
    this.subtitle,
    this.art,
    this.videoId,
    this.playlistId,
    this.browseId,
    this.params,
    this.kind = kindCard,
    this.color = 0,
    this.round = false,
    this.explicit = false,
    this.duration,
    this.number = 0,
    this.artist,
    this.meta,
    this.saveId,
    this.saved = false,
    this.album,
    this.albumId,
    this.artistId,
    this.videoType,
  });

  static const int kindSong = 0;
  static const int kindCard = 1;
  static const int kindMood = 2;

  final String title;
  final String? subtitle;
  final String? art;
  final String? videoId;
  final String? playlistId;
  final String? browseId;
  final String? params;
  final int kind;
  final int color;
  final bool round;
  final bool explicit;
  final String? duration;
  final int number;
  final String? artist;
  final String? meta;
  final String? saveId;
  final bool saved;
  final String? album;
  final String? albumId;
  final String? artistId;
  final String? videoType;

  bool get isPlayable => videoId != null && videoId!.isNotEmpty;

  String get displayArtist {
    if (artist != null && artist!.isNotEmpty) return artist!;
    if (subtitle != null && subtitle!.isNotEmpty) return subtitle!;
    return 'KEVTUNE';
  }

  KevTuneItem copyWith({
    bool? saved,
    String? playlistId,
  }) =>
      KevTuneItem(
        title: title,
        subtitle: subtitle,
        art: art,
        videoId: videoId,
        playlistId: playlistId ?? this.playlistId,
        browseId: browseId,
        params: params,
        kind: kind,
        color: color,
        round: round,
        explicit: explicit,
        duration: duration,
        number: number,
        artist: artist,
        meta: meta,
        saveId: saveId,
        saved: saved ?? this.saved,
        album: album,
        albumId: albumId,
        artistId: artistId,
        videoType: videoType,
      );

  factory KevTuneItem.fromJson(Map<String, dynamic> json) => KevTuneItem(
        title: (json['title'] as String?) ?? '',
        subtitle: json['subtitle'] as String?,
        art: json['art'] as String?,
        videoId: json['videoId'] as String?,
        playlistId: json['playlistId'] as String?,
        browseId: json['browseId'] as String?,
        params: json['params'] as String?,
        kind: (json['kind'] as num?)?.toInt() ?? kindCard,
        color: (json['color'] as num?)?.toInt() ?? 0,
        round: json['round'] == true,
        explicit: json['explicit'] == true,
        duration: json['duration'] as String?,
        number: (json['number'] as num?)?.toInt() ?? 0,
        artist: json['artist'] as String?,
        meta: json['meta'] as String?,
        saveId: json['saveId'] as String?,
        saved: json['saved'] == true,
        album: json['album'] as String?,
        albumId: json['albumId'] as String?,
        artistId: json['artistId'] as String?,
        videoType: json['videoType'] as String?,
      );
}

class KevTuneShelf {
  const KevTuneShelf({
    this.title,
    this.strapline,
    this.items = const [],
    this.moreBrowseId,
    this.moreParams,
    this.header = false,
    this.top = false,
  });

  final String? title;
  final String? strapline;
  final List<KevTuneItem> items;
  final String? moreBrowseId;
  final String? moreParams;
  final bool header;
  final bool top;

  bool get allSongs =>
      items.isNotEmpty && items.every((i) => i.kind == KevTuneItem.kindSong);

  bool get allMoods =>
      items.isNotEmpty && items.every((i) => i.kind == KevTuneItem.kindMood);

  factory KevTuneShelf.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] as List<dynamic>? ?? const [];
    return KevTuneShelf(
      title: json['title'] as String?,
      strapline: json['strapline'] as String?,
      items: rawItems
          .whereType<Map<String, dynamic>>()
          .map(KevTuneItem.fromJson)
          .toList(),
      moreBrowseId: json['moreBrowseId'] as String?,
      moreParams: json['moreParams'] as String?,
      header: json['header'] == true,
      top: json['top'] == true,
    );
  }
}

class KevTuneChip {
  const KevTuneChip({required this.title, required this.params});

  final String title;
  final String params;

  factory KevTuneChip.fromJson(Map<String, dynamic> json) => KevTuneChip(
        title: (json['title'] as String?) ?? '',
        params: (json['params'] as String?) ?? '',
      );
}

class KevTuneHomePage {
  const KevTuneHomePage({
    this.shelves = const [],
    this.chips = const [],
    this.nextPage,
  });

  final List<KevTuneShelf> shelves;
  final List<KevTuneChip> chips;
  final String? nextPage;

  factory KevTuneHomePage.fromJson(Map<String, dynamic> json) => KevTuneHomePage(
        shelves: (json['shelves'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(KevTuneShelf.fromJson)
            .toList(),
        chips: (json['chips'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(KevTuneChip.fromJson)
            .where((c) => c.title.isNotEmpty && c.params.isNotEmpty)
            .toList(),
        nextPage: json['nextPage'] as String?,
      );
}

class KevTuneBrowsePage {
  const KevTuneBrowsePage({
    this.shelves = const [],
    this.chips = const [],
    this.continuation,
  });

  final List<KevTuneShelf> shelves;
  final List<KevTuneChip> chips;
  final String? continuation;

  factory KevTuneBrowsePage.fromJson(Map<String, dynamic> json) =>
      KevTuneBrowsePage(
        shelves: (json['shelves'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(KevTuneShelf.fromJson)
            .toList(),
        chips: (json['chips'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(KevTuneChip.fromJson)
            .where((c) => c.title.isNotEmpty && c.params.isNotEmpty)
            .toList(),
        continuation: json['continuation'] as String?,
      );
}

class KevTuneContinuationPage {
  const KevTuneContinuationPage({
    this.items = const [],
    this.continuation,
  });

  final List<KevTuneItem> items;
  final String? continuation;

  factory KevTuneContinuationPage.fromJson(Map<String, dynamic> json) =>
      KevTuneContinuationPage(
        items: (json['items'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(KevTuneItem.fromJson)
            .toList(),
        continuation: json['continuation'] as String?,
      );
}

class KevTuneDownloadItem {
  const KevTuneDownloadItem({
    required this.videoId,
    required this.title,
    required this.artist,
    this.album,
    this.art,
    this.duration,
    this.sizeBytes = 0,
    this.codec,
    this.bitrateKbps = 0,
    this.sampleRate = 0,
    this.downloadedAtMs = 0,
  });

  final String videoId;
  final String title;
  final String artist;
  final String? album;
  final String? art;
  final String? duration;
  final int sizeBytes;
  final String? codec;
  final int bitrateKbps;
  final int sampleRate;
  final int downloadedAtMs;

  KevTuneItem toKevTuneItem() => KevTuneItem(
        videoId: videoId,
        title: title,
        subtitle: artist,
        artist: artist,
        album: album,
        art: art,
        duration: duration,
        kind: KevTuneItem.kindSong,
      );

  String get formattedSize {
    if (sizeBytes <= 0) return '';
    final mb = sizeBytes / (1024 * 1024);
    if (mb >= 1) return '${mb.toStringAsFixed(1)} MB';
    final kb = (sizeBytes / 1024).round();
    return '$kb KB';
  }

  factory KevTuneDownloadItem.fromJson(Map<String, dynamic> json) =>
      KevTuneDownloadItem(
        videoId: (json['videoId'] as String?) ?? '',
        title: (json['title'] as String?) ?? '',
        artist: (json['artist'] as String?) ?? 'KEVTUNE',
        album: json['album'] as String?,
        art: json['art'] as String?,
        duration: json['duration'] as String?,
        sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
        codec: json['codec'] as String?,
        bitrateKbps: (json['bitrateKbps'] as num?)?.toInt() ?? 0,
        sampleRate: (json['sampleRate'] as num?)?.toInt() ?? 0,
        downloadedAtMs: (json['downloadedAtMs'] as num?)?.toInt() ?? 0,
      );
}

class KevTuneDownloadsState {
  const KevTuneDownloadsState({
    this.items = const [],
    this.activeIds = const {},
  });

  final List<KevTuneDownloadItem> items;
  final Set<String> activeIds;

  factory KevTuneDownloadsState.fromJson(Map<String, dynamic> json) =>
      KevTuneDownloadsState(
        items: (json['items'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(KevTuneDownloadItem.fromJson)
            .where((e) => e.videoId.isNotEmpty)
            .toList(),
        activeIds: (json['activeIds'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toSet(),
      );
}

class KevTuneLibraryResult {
  const KevTuneLibraryResult({
    required this.mode,
    required this.shelves,
  });

  final String mode;
  final List<KevTuneShelf> shelves;

  factory KevTuneLibraryResult.fromJson(Map<String, dynamic> json) =>
      KevTuneLibraryResult(
        mode: (json['mode'] as String?) ?? 'anonymous',
        shelves: (json['shelves'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(KevTuneShelf.fromJson)
            .toList(),
      );
}

class KevTuneSuggestions {
  const KevTuneSuggestions({
    this.words = const [],
    this.items = const [],
  });

  final List<String> words;
  final List<KevTuneItem> items;

  factory KevTuneSuggestions.fromJson(Map<String, dynamic> json) =>
      KevTuneSuggestions(
        words: (json['words'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList(),
        items: (json['items'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(KevTuneItem.fromJson)
            .toList(),
      );
}

class KevTuneLyricLine {
  const KevTuneLyricLine({
    required this.timeMs,
    required this.text,
  });

  final int timeMs;
  final String text;

  factory KevTuneLyricLine.fromJson(Map<String, dynamic> json) =>
      KevTuneLyricLine(
        timeMs: (json['timeMs'] as num?)?.toInt() ?? 0,
        text: (json['text'] as String?) ?? '',
      );
}

class KevTuneLyrics {
  const KevTuneLyrics({
    required this.available,
    this.synced = false,
    this.syncedLines = const [],
    this.text,
    this.source,
  });

  final bool available;
  final bool synced;
  final List<KevTuneLyricLine> syncedLines;
  final String? text;
  final String? source;

  bool get isSynced => synced && syncedLines.isNotEmpty;

  factory KevTuneLyrics.fromJson(Map<String, dynamic> json) => KevTuneLyrics(
        available: json['available'] == true,
        synced: json['synced'] == true,
        syncedLines: (json['syncedLines'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(KevTuneLyricLine.fromJson)
            .toList(),
        text: json['text'] as String?,
        source: json['source'] as String?,
      );
}
