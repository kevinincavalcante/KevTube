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
    this.wide = false,
    this.explicit = false,
    this.duration,
    this.number = 0,
    this.artist,
    this.meta,
    this.saveId,
    this.saved = false,
    this.subscribed = false,
    this.description,
    this.subscribers,
    this.monthlyListeners,
    this.radioPlaylistId,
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
  final bool wide;
  final bool explicit;
  final String? duration;
  final int number;
  final String? artist;
  final String? meta;
  final String? saveId;
  final bool saved;
  final String? description;
  final String? subscribers;
  final String? monthlyListeners;
  final String? radioPlaylistId;
  final String? album;
  final String? albumId;
  final String? artistId;
  final String? videoType;

  /// Account-linked artist subscription (from the artist page's header
  /// subscribe button): drives the favorite heart on the artist page.
  final bool subscribed;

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
        wide: wide,
        explicit: explicit,
        duration: duration,
        number: number,
        artist: artist,
        meta: meta,
        saveId: saveId,
        saved: saved ?? this.saved,
        subscribed: subscribed,
        description: description,
        subscribers: subscribers,
        monthlyListeners: monthlyListeners,
        radioPlaylistId: radioPlaylistId,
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
        wide: json['wide'] == true,
        explicit: json['explicit'] == true,
        duration: json['duration'] as String?,
        number: (json['number'] as num?)?.toInt() ?? 0,
        artist: json['artist'] as String?,
        meta: json['meta'] as String?,
        saveId: json['saveId'] as String?,
        saved: json['saved'] == true,
        subscribed: json['subscribed'] == true,
        description: json['description'] as String?,
        subscribers: json['subscribers'] as String?,
        monthlyListeners: json['monthlyListeners'] as String?,
        radioPlaylistId: json['radioPlaylistId'] as String?,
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
    this.description,
    this.items = const [],
    this.moreBrowseId,
    this.moreParams,
    this.header = false,
    this.top = false,
  });

  final String? title;
  final String? strapline;
  final String? description;
  final List<KevTuneItem> items;
  final String? moreBrowseId;
  final String? moreParams;
  final bool header;
  final bool top;

  bool get allSongs =>
      items.isNotEmpty && items.every((i) => i.kind == KevTuneItem.kindSong);

  bool get allMoods =>
      items.isNotEmpty && items.every((i) => i.kind == KevTuneItem.kindMood);

  bool get hasWideItems =>
      items.isNotEmpty && items.any((i) => i.wide);

  bool get isDescription =>
      description != null && description!.trim().isNotEmpty;

  factory KevTuneShelf.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] as List<dynamic>? ?? const [];
    return KevTuneShelf(
      title: json['title'] as String?,
      strapline: json['strapline'] as String?,
      description: json['description'] as String?,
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
    this.albumId,
    this.albumArtist,
    this.albumArt,
    this.trackNumber = 0,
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
  final String? albumId;
  final String? albumArtist;
  final String? albumArt;
  final int trackNumber;
  final String? art;
  final String? duration;
  final int sizeBytes;
  final String? codec;
  final int bitrateKbps;
  final int sampleRate;
  final int downloadedAtMs;

  /// Normalized primary artist name (strips play counts after `•` and `- Topic`).
  String get cleanArtist {
    final raw = artist.split('•').first.trim();
    final cleaned = raw.replaceFirst(RegExp(r'\s*-\s*Topic$'), '').trim();
    return cleaned.isEmpty ? 'KEVTUNE' : cleaned;
  }

  KevTuneItem toKevTuneItem() => KevTuneItem(
        videoId: videoId,
        title: title,
        subtitle: cleanArtist,
        artist: cleanArtist,
        album: album,
        albumId: albumId,
        number: trackNumber,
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
        albumId: json['albumId'] as String?,
        albumArtist: json['albumArtist'] as String?,
        albumArt: json['albumArt'] as String?,
        trackNumber: (json['trackNumber'] as num?)?.toInt() ?? 0,
        art: json['art'] as String?,
        duration: json['duration'] as String?,
        sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
        codec: json['codec'] as String?,
        bitrateKbps: (json['bitrateKbps'] as num?)?.toInt() ?? 0,
        sampleRate: (json['sampleRate'] as num?)?.toInt() ?? 0,
        downloadedAtMs: (json['downloadedAtMs'] as num?)?.toInt() ?? 0,
      );
}

class KevTuneDownloadPlaylist {
  const KevTuneDownloadPlaylist({
    required this.id,
    required this.title,
    this.art,
    this.trackIds = const [],
    this.updatedAtMs = 0,
  });

  final String id;
  final String title;
  final String? art;
  final List<String> trackIds;
  final int updatedAtMs;

  factory KevTuneDownloadPlaylist.fromJson(Map<String, dynamic> json) =>
      KevTuneDownloadPlaylist(
        id: (json['id'] as String?) ?? '',
        title: (json['title'] as String?) ?? 'Playlist',
        art: json['art'] as String?,
        trackIds: (json['trackIds'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .where((e) => e.isNotEmpty)
            .toList(),
        updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      );
}

enum KevTuneDownloadGroupType { album, artist, playlist }

class KevTuneDownloadGroup {
  const KevTuneDownloadGroup({
    required this.id,
    required this.type,
    required this.title,
    this.artist,
    this.art,
    required this.tracks,
    required this.totalBytes,
    this.updatedAtMs = 0,
  });

  final String id;
  final KevTuneDownloadGroupType type;
  final String title;
  final String? artist;
  final String? art;
  final List<KevTuneDownloadItem> tracks;
  final int totalBytes;
  final int updatedAtMs;

  bool get isRound => type == KevTuneDownloadGroupType.artist;

  String get formattedSize {
    if (totalBytes <= 0) return '';
    final mb = totalBytes / (1024 * 1024);
    if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(2)} GB';
    if (mb >= 1) return '${mb.toStringAsFixed(1)} MB';
    final kb = (totalBytes / 1024).round();
    return kb > 0 ? '$kb KB' : '';
  }

  String get countLabel =>
      '${tracks.length} ${tracks.length == 1 ? 'música' : 'músicas'}';

  String get subtitle => [
        if (artist != null && artist!.isNotEmpty) artist!,
        countLabel,
        if (formattedSize.isNotEmpty) formattedSize,
      ].join('  ·  ');
}

class KevTuneDownloadsState {
  const KevTuneDownloadsState({
    this.items = const [],
    this.activeIds = const {},
    this.playlists = const [],
  });

  final List<KevTuneDownloadItem> items;
  final Set<String> activeIds;
  final List<KevTuneDownloadPlaylist> playlists;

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
        playlists: (json['playlists'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(KevTuneDownloadPlaylist.fromJson)
            .where((e) => e.id.isNotEmpty && e.trackIds.isNotEmpty)
            .toList(),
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
