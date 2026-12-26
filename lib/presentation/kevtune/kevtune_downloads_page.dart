import 'package:flutter/material.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/kev_theme.dart';
import 'package:fluxtube/core/player/kevtune_player_controller.dart';
import 'package:fluxtube/core/services/kevtune_download_service.dart';
import 'package:fluxtube/domain/kevtune/kevtune_models.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_widgets.dart';

enum _DownloadTab { songs, albums, artists, playlists }

enum _DownloadSort { recent, az, za }

/// Offline music downloads library page for KEVTUNE (MeeTube-style):
/// organizes downloads into Músicas, Álbuns, Artistas, and Playlists tabs with
/// local search, sorting, group detail pages, and zero network calls.
class KevTuneDownloadsPage extends StatefulWidget {
  const KevTuneDownloadsPage({super.key});

  @override
  State<KevTuneDownloadsPage> createState() => _KevTuneDownloadsPageState();
}

class _KevTuneDownloadsPageState extends State<KevTuneDownloadsPage> {
  final KevTuneDownloadService _downloads = KevTuneDownloadService();
  final TextEditingController _searchController = TextEditingController();

  _DownloadTab _tab = _DownloadTab.songs;
  _DownloadSort _sort = _DownloadSort.recent;
  bool _showSearch = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _downloads.refresh();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _matches(String? text, String q) =>
      text != null && text.toLowerCase().contains(q);

  List<KevTuneDownloadItem> _filterAndSortSongs(
    List<KevTuneDownloadItem> source,
  ) {
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? [...source]
        : source
            .where(
              (d) =>
                  _matches(d.title, q) ||
                  _matches(d.cleanArtist, q) ||
                  _matches(d.album, q),
            )
            .toList();
    switch (_sort) {
      case _DownloadSort.recent:
        filtered.sort((a, b) => b.downloadedAtMs.compareTo(a.downloadedAtMs));
        break;
      case _DownloadSort.az:
        filtered.sort(
          (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        );
        break;
      case _DownloadSort.za:
        filtered.sort(
          (a, b) => b.title.toLowerCase().compareTo(a.title.toLowerCase()),
        );
        break;
    }
    return filtered;
  }

  List<KevTuneDownloadGroup> _filterAndSortGroups(
    List<KevTuneDownloadGroup> source,
  ) {
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? [...source]
        : source
            .where(
              (g) => _matches(g.title, q) || _matches(g.artist, q),
            )
            .toList();
    switch (_sort) {
      case _DownloadSort.recent:
        filtered.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
        break;
      case _DownloadSort.az:
        filtered.sort(
          (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        );
        break;
      case _DownloadSort.za:
        filtered.sort(
          (a, b) => b.title.toLowerCase().compareTo(a.title.toLowerCase()),
        );
        break;
    }
    return filtered;
  }

  Future<void> _confirmRemoveSong(KevTuneDownloadItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A22),
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.borderLg),
        title: const Text(
          'Remover download?',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
        ),
        content: Text(
          'Remover "${item.title}" dos arquivos offline deste aparelho?',
          style: const TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.redAccent,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remover'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _downloads.removeDownload(item.videoId);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text('Download de "${item.title}" removido.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  Future<void> _confirmRemoveGroup(KevTuneDownloadGroup group) async {
    if (group.type == KevTuneDownloadGroupType.playlist) {
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1A1A22),
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.borderLg),
          title: Text(
            'Remover "${group.title}"?',
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w800,
            ),
          ),
          content: Text(
            'Você pode remover apenas a playlist da lista (mantendo as ${group.tracks.length} músicas baixadas) ou apagar todos os arquivos do aparelho.',
            style: const TextStyle(color: Colors.white70),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, null),
              child: const Text('Cancelar'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'unlink'),
              child: const Text('Só da lista'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.redAccent,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, 'delete'),
              child: const Text('Apagar músicas'),
            ),
          ],
        ),
      );
      if (choice == 'unlink') {
        await _downloads.unlinkPlaylist(group.id);
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              content: Text('Playlist "${group.title}" removida da lista.'),
              behavior: SnackBarBehavior.floating,
            ),
          );
      } else if (choice == 'delete') {
        await _downloads.removeDownloads(group.tracks.map((e) => e.videoId));
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              content: Text('Downloads de "${group.title}" removidos.'),
              behavior: SnackBarBehavior.floating,
            ),
          );
      }
      return;
    }

    final typeLabel = group.type == KevTuneDownloadGroupType.album
        ? 'álbum'
        : 'artista';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A22),
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.borderLg),
        title: Text(
          'Remover $typeLabel?',
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w800,
          ),
        ),
        content: Text(
          'Remover todas as ${group.tracks.length} músicas baixadas de "${group.title}" deste aparelho?',
          style: const TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.redAccent,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remover tudo'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _downloads.removeDownloads(group.tracks.map((e) => e.videoId));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text('Downloads de "${group.title}" removidos.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  void _openGroup(KevTuneDownloadGroup group) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _KevTuneDownloadGroupPage(
          groupId: group.id,
          groupType: group.type,
          initialTitle: group.title,
        ),
      ),
    );
  }

  void _toggleSearch() {
    setState(() {
      _showSearch = !_showSearch;
      if (!_showSearch) {
        _searchController.clear();
        _query = '';
      }
    });
  }

  String _sortLabel(_DownloadSort s) => switch (s) {
        _DownloadSort.recent => 'Mais recentes',
        _DownloadSort.az => 'A–Z',
        _DownloadSort.za => 'Z–A',
      };

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;
    final bg = isDark ? KevTheme.canvas : scheme.surface;

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        title: const Text(
          'Downloads',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        backgroundColor: bg,
        surfaceTintColor: Colors.transparent,
        actions: [
          IconButton(
            tooltip: _showSearch ? 'Fechar busca' : 'Buscar nos downloads',
            onPressed: _toggleSearch,
            icon: Icon(
              _showSearch ? Icons.close_rounded : Icons.search_rounded,
            ),
          ),
          PopupMenuButton<_DownloadSort>(
            tooltip: 'Ordenar',
            icon: const Icon(Icons.sort_rounded),
            initialValue: _sort,
            onSelected: (value) => setState(() => _sort = value),
            itemBuilder: (_) => _DownloadSort.values
                .map(
                  (s) => PopupMenuItem(
                    value: s,
                    child: Row(
                      children: [
                        Icon(
                          _sort == s
                              ? Icons.check_rounded
                              : Icons.circle_outlined,
                          size: 16,
                          color: _sort == s
                              ? KevTuneColors.accent
                              : Colors.transparent,
                        ),
                        const SizedBox(width: 8),
                        Text(_sortLabel(s)),
                      ],
                    ),
                  ),
                )
                .toList(),
          ),
        ],
      ),
      body: Stack(
        children: [
          ListenableBuilder(
            listenable: _downloads,
            builder: (context, _) {
              final allItems = _downloads.items;
              final activeCount = _downloads.activeIds.length;
              final albums = _downloads.albumGroups;
              final artists = _downloads.artistGroups;
              final playlists = _downloads.playlistGroups;

              if (allItems.isEmpty && activeCount == 0) {
                return _EmptyDownloadsState(
                  icon: Icons.download_for_offline_outlined,
                  title: 'Nenhuma música baixada',
                  message:
                      'Use o ícone de download no player, em álbuns ou playlists para ouvir offline.',
                );
              }

              final filteredSongs = _filterAndSortSongs(allItems);
              final filteredAlbums = _filterAndSortGroups(albums);
              final filteredArtists = _filterAndSortGroups(artists);
              final filteredPlaylists = _filterAndSortGroups(playlists);

              final songQueue = filteredSongs
                  .map((e) => e.toKevTuneItem())
                  .toList(growable: false);

              return CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.lg,
                        4,
                        AppSpacing.lg,
                        AppSpacing.sm,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            [
                              '${allItems.length} ${allItems.length == 1 ? 'música' : 'músicas'}',
                              if (_downloads.totalSizeLabel.isNotEmpty)
                                _downloads.totalSizeLabel,
                              if (activeCount > 0)
                                'Baixando $activeCount...',
                            ].join('  ·  '),
                            style: TextStyle(
                              color: scheme.onSurfaceVariant,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          if (activeCount > 0) ...[
                            const SizedBox(height: 8),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: const LinearProgressIndicator(
                                minHeight: 3,
                                color: KevTuneColors.accent,
                              ),
                            ),
                          ],
                          if (_showSearch) ...[
                            AppSpacing.height12,
                            TextField(
                              controller: _searchController,
                              autofocus: true,
                              onChanged: (v) => setState(() => _query = v),
                              textInputAction: TextInputAction.search,
                              decoration: InputDecoration(
                                hintText: 'Filtrar nos downloads...',
                                prefixIcon:
                                    const Icon(Icons.search_rounded, size: 20),
                                suffixIcon: _query.isNotEmpty
                                    ? IconButton(
                                        icon: const Icon(
                                          Icons.close_rounded,
                                          size: 18,
                                        ),
                                        onPressed: () {
                                          _searchController.clear();
                                          setState(() => _query = '');
                                        },
                                      )
                                    : null,
                                isDense: true,
                                filled: true,
                                fillColor: isDark
                                    ? KevTheme.surface
                                    : scheme.surfaceContainerHighest,
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  borderSide: BorderSide.none,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  // MeeTube-style category filter chips: Músicas / Álbuns / Artistas / Playlists
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: 50,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.lg,
                          vertical: 6,
                        ),
                        children: [
                          _FilterChipPill(
                            label: 'Músicas',
                            count: allItems.length,
                            selected: _tab == _DownloadTab.songs,
                            onTap: () =>
                                setState(() => _tab = _DownloadTab.songs),
                          ),
                          const SizedBox(width: 8),
                          _FilterChipPill(
                            label: 'Álbuns',
                            count: albums.length,
                            selected: _tab == _DownloadTab.albums,
                            onTap: () =>
                                setState(() => _tab = _DownloadTab.albums),
                          ),
                          const SizedBox(width: 8),
                          _FilterChipPill(
                            label: 'Artistas',
                            count: artists.length,
                            selected: _tab == _DownloadTab.artists,
                            onTap: () =>
                                setState(() => _tab = _DownloadTab.artists),
                          ),
                          const SizedBox(width: 8),
                          _FilterChipPill(
                            label: 'Playlists',
                            count: playlists.length,
                            selected: _tab == _DownloadTab.playlists,
                            onTap: () =>
                                setState(() => _tab = _DownloadTab.playlists),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_tab == _DownloadTab.songs) ...[
                    if (songQueue.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(
                            AppSpacing.lg,
                            6,
                            AppSpacing.lg,
                            10,
                          ),
                          child: Row(
                            children: [
                              FilledButton.icon(
                                onPressed: () =>
                                    KevTunePlayerController().playItem(
                                  songQueue.first,
                                  queueContext: songQueue,
                                  autoRadio: false,
                                ),
                                style: FilledButton.styleFrom(
                                  backgroundColor: KevTuneColors.accent,
                                  foregroundColor: Colors.white,
                                ),
                                icon: const Icon(Icons.play_arrow_rounded),
                                label: const Text('Tocar'),
                              ),
                              AppSpacing.width12,
                              OutlinedButton.icon(
                                onPressed: () {
                                  final shuffled = [...songQueue]..shuffle();
                                  KevTunePlayerController().playItem(
                                    shuffled.first,
                                    queueContext: shuffled,
                                    autoRadio: false,
                                  );
                                },
                                icon: const Icon(Icons.shuffle_rounded),
                                label: const Text('Aleatório'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (filteredSongs.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: _EmptyDownloadsState(
                          icon: Icons.search_off_rounded,
                          title: 'Nenhuma música encontrada',
                          message:
                              'Tente limpar a busca ou escolher outra aba.',
                        ),
                      )
                    else
                      SliverList.builder(
                        itemCount: filteredSongs.length,
                        itemBuilder: (context, index) {
                          final d = filteredSongs[index];
                          return _DownloadSongRow(
                            item: d,
                            queue: songQueue,
                            showAlbum: true,
                            onRemove: () => _confirmRemoveSong(d),
                          );
                        },
                      ),
                  ] else if (_tab == _DownloadTab.albums) ...[
                    if (filteredAlbums.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: _EmptyDownloadsState(
                          icon: Icons.album_outlined,
                          title: _query.trim().isNotEmpty
                              ? 'Nenhum álbum encontrado'
                              : 'Nenhum álbum baixado',
                          message: _query.trim().isNotEmpty
                              ? 'Tente buscar outro nome.'
                              : 'Abra um álbum e toque em baixar para vê-lo organizado aqui.',
                        ),
                      )
                    else
                      SliverList.builder(
                        itemCount: filteredAlbums.length,
                        itemBuilder: (context, index) {
                          final group = filteredAlbums[index];
                          return _DownloadGroupRow(
                            group: group,
                            onTap: () => _openGroup(group),
                            onPlay: () {
                              final q = group.tracks
                                  .map((e) => e.toKevTuneItem())
                                  .toList(growable: false);
                              KevTunePlayerController().playItem(
                                q.first,
                                queueContext: q,
                                autoRadio: false,
                              );
                            },
                            onRemove: () => _confirmRemoveGroup(group),
                          );
                        },
                      ),
                  ] else if (_tab == _DownloadTab.artists) ...[
                    if (filteredArtists.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: _EmptyDownloadsState(
                          icon: Icons.person_outline_rounded,
                          title: _query.trim().isNotEmpty
                              ? 'Nenhum artista encontrado'
                              : 'Nenhum artista baixado',
                          message: 'Suas músicas baixadas aparecerão agrupadas por artista.',
                        ),
                      )
                    else
                      SliverList.builder(
                        itemCount: filteredArtists.length,
                        itemBuilder: (context, index) {
                          final group = filteredArtists[index];
                          return _DownloadGroupRow(
                            group: group,
                            onTap: () => _openGroup(group),
                            onPlay: () {
                              final q = group.tracks
                                  .map((e) => e.toKevTuneItem())
                                  .toList(growable: false);
                              KevTunePlayerController().playItem(
                                q.first,
                                queueContext: q,
                                autoRadio: false,
                              );
                            },
                            onRemove: () => _confirmRemoveGroup(group),
                          );
                        },
                      ),
                  ] else ...[
                    if (filteredPlaylists.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: _EmptyDownloadsState(
                          icon: Icons.queue_music_rounded,
                          title: _query.trim().isNotEmpty
                              ? 'Nenhuma playlist encontrada'
                              : 'Nenhuma playlist baixada',
                          message: _query.trim().isNotEmpty
                              ? 'Tente buscar outro nome.'
                              : 'Abra uma playlist e toque em baixar para organizá-la aqui sem duplicar músicas.',
                        ),
                      )
                    else
                      SliverList.builder(
                        itemCount: filteredPlaylists.length,
                        itemBuilder: (context, index) {
                          final group = filteredPlaylists[index];
                          return _DownloadGroupRow(
                            group: group,
                            onTap: () => _openGroup(group),
                            onPlay: () {
                              final q = group.tracks
                                  .map((e) => e.toKevTuneItem())
                                  .toList(growable: false);
                              KevTunePlayerController().playItem(
                                q.first,
                                queueContext: q,
                                autoRadio: false,
                              );
                            },
                            onRemove: () => _confirmRemoveGroup(group),
                          );
                        },
                      ),
                  ],
                  SliverPadding(
                    padding: EdgeInsets.only(
                      bottom: MediaQuery.paddingOf(context).bottom + 96,
                    ),
                  ),
                ],
              );
            },
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.paddingOf(context).bottom + 12,
              ),
              child: const KevTuneMiniPlayer(),
            ),
          ),
        ],
      ),
    );
  }
}

/// Offline detail page for a downloaded album, artist, or playlist.
class _KevTuneDownloadGroupPage extends StatelessWidget {
  const _KevTuneDownloadGroupPage({
    required this.groupId,
    required this.groupType,
    required this.initialTitle,
  });

  final String groupId;
  final KevTuneDownloadGroupType groupType;
  final String initialTitle;

  KevTuneDownloadGroup? _resolve(KevTuneDownloadService dl) {
    final list = switch (groupType) {
      KevTuneDownloadGroupType.album => dl.albumGroups,
      KevTuneDownloadGroupType.artist => dl.artistGroups,
      KevTuneDownloadGroupType.playlist => dl.playlistGroups,
    };
    for (final g in list) {
      if (g.id == groupId) return g;
    }
    return null;
  }

  Future<void> _confirmRemoveTrack(
    BuildContext context,
    KevTuneDownloadService dl,
    KevTuneDownloadItem item,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A22),
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.borderLg),
        title: const Text(
          'Remover download?',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
        ),
        content: Text(
          'Remover "${item.title}" dos arquivos offline deste aparelho?',
          style: const TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.redAccent,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remover'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await dl.removeDownload(item.videoId);
  }

  Future<void> _confirmRemoveAll(
    BuildContext context,
    KevTuneDownloadService dl,
    KevTuneDownloadGroup group,
  ) async {
    if (group.type == KevTuneDownloadGroupType.playlist) {
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1A1A22),
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.borderLg),
          title: Text(
            'Remover "${group.title}"?',
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w800,
            ),
          ),
          content: Text(
            'Remover apenas da lista (mantendo as ${group.tracks.length} músicas baixadas) ou apagar tudo do aparelho?',
            style: const TextStyle(color: Colors.white70),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, null),
              child: const Text('Cancelar'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'unlink'),
              child: const Text('Só da lista'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.redAccent,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, 'delete'),
              child: const Text('Apagar músicas'),
            ),
          ],
        ),
      );
      if (choice == 'unlink') {
        await dl.unlinkPlaylist(group.id);
        if (context.mounted) Navigator.pop(context);
      } else if (choice == 'delete') {
        await dl.removeDownloads(group.tracks.map((e) => e.videoId));
        if (context.mounted) Navigator.pop(context);
      }
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A22),
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.borderLg),
        title: Text(
          'Remover "${group.title}"?',
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w800,
          ),
        ),
        content: Text(
          'Remover todas as ${group.tracks.length} músicas baixadas deste grupo?',
          style: const TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.redAccent,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remover tudo'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await dl.removeDownloads(group.tracks.map((e) => e.videoId));
    if (context.mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final dl = KevTuneDownloadService();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;
    final bg = isDark ? KevTheme.canvas : scheme.surface;

    return ListenableBuilder(
      listenable: dl,
      builder: (context, _) {
        final group = _resolve(dl);
        final queue = group?.tracks
                .map((e) => e.toKevTuneItem())
                .toList(growable: false) ??
            const <KevTuneItem>[];

        return Scaffold(
          backgroundColor: bg,
          appBar: AppBar(
            backgroundColor: bg,
            surfaceTintColor: Colors.transparent,
            title: Text(
              group?.title ?? initialTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            actions: [
              if (group != null)
                IconButton(
                  tooltip: 'Remover downloads',
                  onPressed: () => _confirmRemoveAll(context, dl, group),
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
            ],
          ),
          body: Stack(
            children: [
              if (group == null)
                const _EmptyDownloadsState(
                  icon: Icons.download_for_offline_outlined,
                  title: 'Nenhum arquivo restante',
                  message: 'As músicas deste grupo foram removidas.',
                )
              else
                CustomScrollView(
                  slivers: [
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(
                          AppSpacing.lg,
                          AppSpacing.md,
                          AppSpacing.lg,
                          AppSpacing.md,
                        ),
                        child: Column(
                          children: [
                            KevTuneArt(
                              url: group.art,
                              width: 172,
                              height: 172,
                              borderRadius: group.isRound
                                  ? BorderRadius.circular(86)
                                  : AppRadius.borderXl,
                            ),
                            AppSpacing.height16,
                            Text(
                              group.title,
                              textAlign: TextAlign.center,
                              style: Theme.of(context)
                                  .textTheme
                                  .headlineSmall
                                  ?.copyWith(fontWeight: FontWeight.w800),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              group.subtitle,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: 13.5,
                              ),
                            ),
                            if (queue.isNotEmpty) ...[
                              AppSpacing.height16,
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  FilledButton.icon(
                                    onPressed: () =>
                                        KevTunePlayerController().playItem(
                                      queue.first,
                                      queueContext: queue,
                                      autoRadio: false,
                                    ),
                                    style: FilledButton.styleFrom(
                                      backgroundColor: KevTuneColors.accent,
                                      foregroundColor: Colors.white,
                                    ),
                                    icon: const Icon(Icons.play_arrow_rounded),
                                    label: const Text('Tocar'),
                                  ),
                                  AppSpacing.width12,
                                  OutlinedButton.icon(
                                    onPressed: () {
                                      final shuffled = [...queue]..shuffle();
                                      KevTunePlayerController().playItem(
                                        shuffled.first,
                                        queueContext: shuffled,
                                        autoRadio: false,
                                      );
                                    },
                                    icon: const Icon(Icons.shuffle_rounded),
                                    label: const Text('Aleatório'),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    SliverList.builder(
                      itemCount: group.tracks.length,
                      itemBuilder: (context, index) {
                        final track = group.tracks[index];
                        return _DownloadSongRow(
                          item: track,
                          queue: queue,
                          trackNumber:
                              group.type == KevTuneDownloadGroupType.album
                                  ? (track.trackNumber > 0
                                      ? track.trackNumber
                                      : index + 1)
                                  : null,
                          showAlbum:
                              group.type != KevTuneDownloadGroupType.album,
                          onRemove: () =>
                              _confirmRemoveTrack(context, dl, track),
                        );
                      },
                    ),
                    SliverPadding(
                      padding: EdgeInsets.only(
                        bottom: MediaQuery.paddingOf(context).bottom + 96,
                      ),
                    ),
                  ],
                ),
              Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: EdgeInsets.only(
                    bottom: MediaQuery.paddingOf(context).bottom + 12,
                  ),
                  child: const KevTuneMiniPlayer(),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _FilterChipPill extends StatelessWidget {
  const _FilterChipPill({
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;
    final bg = selected
        ? KevTuneColors.accent
        : (isDark ? KevTheme.surface : scheme.surfaceContainerHighest);
    final fg = selected ? Colors.white : scheme.onSurface;

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: fg,
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                ),
              ),
              if (count > 0) ...[
                const SizedBox(width: 6),
                Text(
                  '$count',
                  style: TextStyle(
                    color: fg.withValues(alpha: selected ? 0.85 : 0.6),
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _DownloadSongRow extends StatelessWidget {
  const _DownloadSongRow({
    required this.item,
    required this.queue,
    required this.onRemove,
    this.trackNumber,
    this.showAlbum = false,
  });

  final KevTuneDownloadItem item;
  final List<KevTuneItem> queue;
  final VoidCallback onRemove;
  final int? trackNumber;
  final bool showAlbum;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final asItem = item.toKevTuneItem();
    final subtitle = [
      item.cleanArtist,
      if (showAlbum && item.album != null && item.album!.isNotEmpty)
        item.album!,
      if (item.formattedSize.isNotEmpty) item.formattedSize,
    ].join('  ·  ');

    return InkWell(
      onTap: () => KevTunePlayerController().playItem(
        asItem,
        queueContext: queue,
        autoRadio: false,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 6, 6, 6),
        child: Row(
          children: [
            if (trackNumber != null)
              SizedBox(
                width: 30,
                child: Text(
                  '$trackNumber',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              )
            else
              KevTuneArt(
                url: item.art,
                width: 52,
                height: 52,
                borderRadius: const BorderRadius.all(Radius.circular(10)),
              ),
            AppSpacing.width12,
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: scheme.onSurface,
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      const Icon(
                        Icons.download_done_rounded,
                        size: 13,
                        color: KevTuneColors.accent,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Remover download',
              onPressed: onRemove,
              icon: Icon(
                Icons.delete_outline_rounded,
                color: scheme.onSurfaceVariant,
                size: 21,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DownloadGroupRow extends StatelessWidget {
  const _DownloadGroupRow({
    required this.group,
    required this.onTap,
    required this.onPlay,
    required this.onRemove,
  });

  final KevTuneDownloadGroup group;
  final VoidCallback onTap;
  final VoidCallback onPlay;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 8, 6, 8),
        child: Row(
          children: [
            KevTuneArt(
              url: group.art,
              width: 56,
              height: 56,
              borderRadius: group.isRound
                  ? BorderRadius.circular(28)
                  : const BorderRadius.all(Radius.circular(12)),
            ),
            AppSpacing.width12,
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    group.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: scheme.onSurface,
                      fontWeight: FontWeight.w700,
                      fontSize: 15.5,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    group.subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 12.5,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Tocar',
              onPressed: onPlay,
              icon: const Icon(
                Icons.play_arrow_rounded,
                color: KevTuneColors.accent,
                size: 24,
              ),
            ),
            IconButton(
              tooltip: 'Remover',
              onPressed: onRemove,
              icon: Icon(
                Icons.delete_outline_rounded,
                color: scheme.onSurfaceVariant,
                size: 20,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyDownloadsState extends StatelessWidget {
  const _EmptyDownloadsState({
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 52,
              color: KevTheme.accent.withValues(alpha: 0.65),
            ),
            AppSpacing.height16,
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
            ),
            AppSpacing.height8,
            Text(
              message,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}
