import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/settings/settings_bloc.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/player/kevtune_player_controller.dart';
import 'package:fluxtube/core/services/futo_account_sync_service.dart';
import 'package:fluxtube/core/services/kevtune_artist_favorites.dart';
import 'package:fluxtube/core/services/kevtune_download_service.dart';
import 'package:fluxtube/domain/kevtune/kevtune_models.dart';
import 'package:fluxtube/infrastructure/kevtune/kevtune_channel.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_widgets.dart';

/// Detail page for an album, artist, playlist, or mood/category.
class KevTuneDetailPage extends StatefulWidget {
  const KevTuneDetailPage({
    super.key,
    required this.browseId,
    this.params,
    this.titleHint,
    this.artHint,
  });

  final String browseId;
  final String? params;
  final String? titleHint;
  final String? artHint;

  @override
  State<KevTuneDetailPage> createState() => _KevTuneDetailPageState();
}

class _KevTuneDetailPageState extends State<KevTuneDetailPage> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _findController = TextEditingController();

  List<KevTuneShelf> _shelves = const [];
  List<KevTuneChip> _chips = const [];
  List<KevTuneItem> _cachedTracks = const [];
  KevTuneItem? _headerItem;
  String? _continuation;
  final Set<String> _seenContinuations = {};
  bool _loading = true;
  bool _loadingMore = false;
  bool _saved = false;
  String? _error;

  /// MeetTube-style page filters: the chip section currently browsed (null =
  /// the default "All" page) and the live "find in songs" query.
  String? _selectedChip;
  bool _showFind = false;
  String _findQuery = '';

  /// InterTune's bookmarked heart: true when this artist is locally favorited.
  bool _artistFavorited = false;

  /// Artist pages carry a UC browse id; albums are MPRE, playlists VL/mood.
  bool get _isArtistPage => widget.browseId.startsWith('UC');

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _load();
    _loadArtistFavoriteState();
  }

  Future<void> _loadArtistFavoriteState() async {
    if (!_isArtistPage) return;
    await KevTuneArtistFavorites.instance.ensureLoaded();
    if (!mounted) return;
    setState(() {
      _artistFavorited = KevTuneArtistFavorites.instance
          .isFavorite(widget.browseId);
    });
  }

  Future<void> _toggleArtistFavorite() async {
    final favorites = KevTuneArtistFavorites.instance;
    await favorites.toggle(
      widget.browseId,
      displayTitleForFavorite(),
      displayArtForFavorite(),
    );
    if (!mounted) return;
    setState(() {
      _artistFavorited = favorites.isFavorite(widget.browseId);
    });
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(
            _artistFavorited
                ? 'Adicionado aos artistas da biblioteca.'
                : 'Removido dos artistas da biblioteca.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  /// Metadata stored with the favorite: the loaded header wins over the
  /// navigation hints when the browse response has arrived.
  String displayTitleForFavorite() {
    final head = _headerItem;
    return (head?.title ?? widget.titleHint ?? '').trim().isNotEmpty
        ? head?.title ?? widget.titleHint ?? ''
        : widget.browseId;
  }

  String? displayArtForFavorite() {
    final head = _headerItem;
    final art = head?.art ?? widget.artHint;
    return (art != null && art.isNotEmpty) ? art : null;
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _findController.dispose();
    super.dispose();
  }

  /// Case-insensitive match of the find query against a song's visible text.
  bool _matchesFind(KevTuneItem item) {
    final q = _findQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    return item.title.toLowerCase().contains(q) ||
        (item.subtitle ?? '').toLowerCase().contains(q) ||
        (item.artist ?? '').toLowerCase().contains(q);
  }

  void _onScroll() {
    if (_loadingMore || _continuation == null) return;
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 600) {
      _loadMore();
    }
  }

  void _rebuildDerivedCache(List<KevTuneShelf> shelves) {
    _headerItem = shelves.where((s) => s.header).firstOrNull?.items.firstOrNull;
    final tracks = <KevTuneItem>[];
    for (final s in shelves) {
      if (s.header) continue;
      for (final i in s.items) {
        if (i.isPlayable) tracks.add(i);
      }
    }
    _cachedTracks = tracks;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
      _continuation = null;
      _seenContinuations.clear();
    });
    try {
      final page = await KevTuneChannel.browsePage(
        widget.browseId,
        params: _selectedChip ?? widget.params,
      );
      if (!mounted) return;
      final head =
          page.shelves.where((s) => s.header).firstOrNull?.items.firstOrNull;
      final nextToken = page.continuation;
      if (nextToken != null && nextToken.isNotEmpty) {
        _seenContinuations.add(nextToken);
      }
      setState(() {
        _shelves = page.shelves;
        _chips = page.chips;
        _rebuildDerivedCache(page.shelves);
        _continuation =
            (nextToken != null && nextToken.isNotEmpty) ? nextToken : null;
        _saved = head?.saved ?? false;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  /// MeetTube semantics: a chip browses the same artist/album id with the
  /// chip's params, swapping the page's shelves in place.
  Future<void> _selectChip(String? params) async {
    if (params == _selectedChip) return;
    _findController.clear();
    _scrollController.jumpTo(0);
    setState(() {
      _selectedChip = params;
      _showFind = false;
      _findQuery = '';
    });
    await _load();
  }

  void _toggleFind() {
    setState(() {
      if (_showFind) {
        _findController.clear();
        _findQuery = '';
        _showFind = false;
        FocusScope.of(context).unfocus();
      } else {
        _showFind = true;
      }
    });
  }

  Future<void> _loadMore() async {
    final token = _continuation;
    if (token == null || token.isEmpty || _loadingMore) return;
    setState(() => _loadingMore = true);
    try {
      final page = await KevTuneChannel.browseContinuation(token);
      if (!mounted || _continuation != token) return;

      final existingIds = <String>{
        for (final s in _shelves)
          if (!s.header)
            for (final i in s.items)
              if (i.videoId != null && i.videoId!.isNotEmpty) i.videoId!,
      };
      final newItems = <KevTuneItem>[];
      for (final item in page.items) {
        final vid = item.videoId;
        if (vid != null && vid.isNotEmpty) {
          if (existingIds.add(vid)) newItems.add(item);
        } else {
          newItems.add(item);
        }
      }

      String? nextToken = page.continuation?.trim();
      if (nextToken != null &&
          (nextToken.isEmpty || !_seenContinuations.add(nextToken))) {
        nextToken = null;
      }

      if (newItems.isNotEmpty) {
        // Append into the last song shelf so virtualization stays seamless.
        final updated = List<KevTuneShelf>.from(_shelves);
        final targetIdx = updated.lastIndexWhere((s) => !s.header && s.allSongs);
        if (targetIdx >= 0) {
          final target = updated[targetIdx];
          updated[targetIdx] = KevTuneShelf(
            title: target.title,
            strapline: target.strapline,
            moreBrowseId: target.moreBrowseId,
            moreParams: target.moreParams,
            header: target.header,
            top: target.top,
            items: [...target.items, ...newItems],
          );
        } else {
          updated.add(KevTuneShelf(items: newItems));
        }
        setState(() {
          _shelves = updated;
          _rebuildDerivedCache(updated);
          _continuation = nextToken;
          _loadingMore = false;
        });
      } else {
        setState(() {
          _continuation = nextToken;
          _loadingMore = false;
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
    }
  }

  Future<void> _toggleSave(String saveId) async {
    final target = !_saved;
    setState(() => _saved = target);
    try {
      await KevTuneChannel.savePlaylist(saveId, target);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saved = !target);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString())),
      );
    }
  }

  Future<void> _removeTrackFromPlaylist(KevTuneItem item) async {
    final vid = item.videoId;
    if (vid == null || vid.isEmpty) return;
    final cleanId = widget.browseId.replaceFirst(RegExp(r'^VL'), '').trim();
    final ytService = context.read<SettingsBloc>().state.ytService;
    final ok = await FutoAccountSyncService.instance.syncSaveToPlaylist(
      videoId: vid,
      playlistId: cleanId,
      add: false,
      ytService: ytService,
    );
    if (!mounted) return;
    if (ok) {
      final updated = _shelves
          .map(
            (s) => s.header
                ? s
                : KevTuneShelf(
                    title: s.title,
                    strapline: s.strapline,
                    moreBrowseId: s.moreBrowseId,
                    moreParams: s.moreParams,
                    header: s.header,
                    top: s.top,
                    items: s.items.where((i) => i.videoId != vid).toList(),
                  ),
          )
          .toList();
      setState(() {
        _shelves = updated;
        _rebuildDerivedCache(updated);
      });
    }
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? 'Música removida da playlist.'
                : 'Não foi possível remover da playlist.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  Future<void> _deleteCurrentPlaylist(String title) async {
    final ok = await confirmAndDeleteKevTunePlaylist(
      context,
      browseId: widget.browseId,
      title: title,
    );
    if (ok && mounted) {
      Navigator.of(context).pop(true);
    }
  }

  /// Slivers for one all-songs shelf, honoring the live "find in songs" filter
  /// (a shelf filtered to nothing disappears) and MeetTube's "Show all" link,
  /// which opens the shelf's own "more" endpoint as a full page.
  List<Widget> _songShelfSlivers(
    KevTuneShelf shelf,
    List<KevTuneItem> tracks, {
    required bool showTrackNumber,
    required bool allowRemove,
  }) {
    final visibleItems = _findQuery.trim().isEmpty
        ? shelf.items
        : shelf.items.where(_matchesFind).toList();
    if (visibleItems.isEmpty) return const [];
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.lg,
            AppSpacing.lg,
            AppSpacing.sm,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  shelf.title ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
              if ((shelf.moreBrowseId ?? '').isNotEmpty)
                TextButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => KevTuneDetailPage(
                          browseId: shelf.moreBrowseId!,
                          params: shelf.moreParams,
                          titleHint: shelf.title,
                        ),
                      ),
                    );
                  },
                  child: const Text('Ver tudo'),
                ),
            ],
          ),
        ),
      ),
      // True lazy virtualization: only visible song tiles build.
      SliverList.builder(
        itemCount: visibleItems.length,
        itemBuilder: (context, index) {
          final item = visibleItems[index];
          return KevTuneSongTile(
            key: ValueKey(item.videoId ?? '${shelf.title}_$index'),
            item: item,
            queueContext: tracks,
            showTrackNumber: showTrackNumber,
            onRemoveFromPlaylist: allowRemove
                ? () => _removeTrackFromPlaylist(item)
                : null,
          );
        },
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final head = _headerItem;
    final tracks = _cachedTracks;
    final isAlbum = widget.browseId.startsWith('MPRE');
    final isUserPlaylist = isDeletableKevTunePlaylist(widget.browseId);
    final displayTitle = head?.title ?? widget.titleHint ?? '';
    final displayArt = head?.art ?? widget.artHint;

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text(
          displayTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (isUserPlaylist)
            IconButton(
              tooltip: 'Excluir playlist',
              onPressed: () => _deleteCurrentPlaylist(displayTitle),
              icon: const Icon(Icons.delete_outline_rounded),
            ),
        ],
      ),
      body: Stack(
        children: [
          if (_loading)
            const Center(
              child: CircularProgressIndicator(color: KevTuneColors.accent),
            )
          else if (_error != null && _shelves.isEmpty)
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_error!, textAlign: TextAlign.center),
                  AppSpacing.height12,
                  FilledButton(
                    onPressed: _load,
                    child: const Text('Tentar novamente'),
                  ),
                ],
              ),
            )
          else
            CustomScrollView(
              controller: _scrollController,
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.only(
                    top: MediaQuery.paddingOf(context).top + 64,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: (head != null || displayArt != null)
                        ? Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.lg,
                              vertical: AppSpacing.md,
                            ),
                            child: Column(
                              children: [
                                if (displayArt != null && displayArt.isNotEmpty)
                                  KevTuneArt(
                                    url: displayArt,
                                    width: 196,
                                    height: 196,
                                    borderRadius: AppRadius.borderXl,
                                  ),
                                AppSpacing.height16,
                                Text(
                                  displayTitle,
                                  textAlign: TextAlign.center,
                                  style: Theme.of(context)
                                      .textTheme
                                      .headlineSmall
                                      ?.copyWith(fontWeight: FontWeight.w800),
                                ),
                                if (head?.subtitle != null &&
                                    head!.subtitle!.isNotEmpty) ...[
                                  const SizedBox(height: 6),
                                  Text(
                                    head.subtitle!,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: scheme.onSurfaceVariant,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                ],
                                if (tracks.isNotEmpty) ...[
                                  AppSpacing.height16,
                                  // MeetTube-style action row: glass circle for
                                  // shuffle, accent play disc, then search (opens
                                  // the find field) and save.
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      _CircleAction(
                                        icon: Icons.shuffle_rounded,
                                        tooltip: 'Aleatório',
                                        onTap: () {
                                          final shuffled = [...tracks]..shuffle();
                                          KevTunePlayerController().playItem(
                                            shuffled.first,
                                            queueContext: shuffled,
                                          );
                                        },
                                      ),
                                      AppSpacing.width12,
                                      InkWell(
                                        onTap: () {
                                          KevTunePlayerController().playItem(
                                            tracks.first,
                                            queueContext: tracks,
                                          );
                                        },
                                        customBorder: const CircleBorder(),
                                        child: Container(
                                          width: 62,
                                          height: 62,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: KevTuneColors.accent,
                                            boxShadow: [
                                              BoxShadow(
                                                color: KevTuneColors.accent
                                                    .withValues(alpha: 0.35),
                                                blurRadius: 18,
                                                offset: const Offset(0, 6),
                                              ),
                                            ],
                                          ),
                                          child: const Icon(
                                            Icons.play_arrow_rounded,
                                            color: Colors.white,
                                            size: 32,
                                          ),
                                        ),
                                      ),
                                      AppSpacing.width12,
                                      _CircleAction(
                                        icon: _showFind
                                            ? Icons.close_rounded
                                            : Icons.search_rounded,
                                        tooltip:
                                            _showFind ? 'Fechar busca' : 'Buscar na página',
                                        onTap: _toggleFind,
                                      ),
                                      if (head?.saveId != null &&
                                          head!.saveId!.isNotEmpty) ...[
                                        AppSpacing.width12,
                                        _CircleAction(
                                          icon: _saved
                                              ? Icons.bookmark_rounded
                                              : Icons.bookmark_border_rounded,
                                          tooltip: _saved ? 'Salvo' : 'Salvar',
                                          iconColor: _saved
                                              ? KevTuneColors.accent
                                              : null,
                                          onTap: () => _toggleSave(head.saveId!),
                                        ),
                                      ],
                                      // InterTune's bookmarked-artist heart:
                                      // favorites go to the library.
                                      if (_isArtistPage) ...[
                                        AppSpacing.width12,
                                        _CircleAction(
                                          icon: _artistFavorited
                                              ? Icons.favorite_rounded
                                              : Icons.favorite_border_rounded,
                                          tooltip: _artistFavorited
                                              ? 'Remover dos favoritos'
                                              : 'Favoritar artista',
                                          iconColor: _artistFavorited
                                              ? KevTuneColors.accent
                                              : null,
                                          onTap: _toggleArtistFavorite,
                                        ),
                                      ],
                                      if (isAlbum ||
                                          widget.browseId.startsWith('VL') ||
                                          widget.browseId == 'LM') ...[
                                        AppSpacing.width12,
                                        ListenableBuilder(
                                          listenable: KevTuneDownloadService(),
                                          builder: (context, _) {
                                            final dl = KevTuneDownloadService();
                                            dl.ensureLoaded();
                                            final isPlaylist = !isAlbum;
                                            final hasPlaylistGroup = isPlaylist &&
                                                dl.playlists.any(
                                                  (p) => p.id == widget.browseId,
                                                );
                                            final allTracksDone =
                                                dl.areAllDownloaded(tracks);
                                            final allDone = isPlaylist
                                                ? (allTracksDone &&
                                                    hasPlaylistGroup)
                                                : allTracksDone;
                                            final downloading =
                                                dl.isAnyDownloading(tracks);
                                            if (downloading) {
                                              return const SizedBox(
                                                width: 44,
                                                height: 44,
                                                child: Center(
                                                  child: SizedBox(
                                                    width: 20,
                                                    height: 20,
                                                    child:
                                                        CircularProgressIndicator(
                                                      strokeWidth: 2,
                                                      color:
                                                          KevTuneColors.accent,
                                                    ),
                                                  ),
                                                ),
                                              );
                                            }
                                            return _CircleAction(
                                              icon: allDone
                                                  ? Icons.download_done_rounded
                                                  : Icons.download_rounded,
                                              tooltip: allDone
                                                  ? 'Remover downloads'
                                                  : (isAlbum
                                                      ? 'Baixar álbum'
                                                      : 'Baixar playlist'),
                                              iconColor: allDone
                                                  ? KevTuneColors.accent
                                                  : null,
                                              onTap: () async {
                                                if (allDone) {
                                                  await dl.removeTracks(tracks);
                                                  if (context.mounted) {
                                                    ScaffoldMessenger.of(context)
                                                      ..clearSnackBars()
                                                      ..showSnackBar(
                                                        SnackBar(
                                                          content: Text(
                                                            'Downloads de "$displayTitle" removidos.',
                                                          ),
                                                          behavior:
                                                              SnackBarBehavior
                                                                  .floating,
                                                        ),
                                                      );
                                                  }
                                                } else {
                                                  final count =
                                                      await dl.downloadTracks(
                                                    tracks,
                                                    albumContext: isAlbum
                                                        ? KevTuneAlbumDownloadContext(
                                                            album: displayTitle,
                                                            albumId:
                                                                widget.browseId,
                                                            albumArtist:
                                                                head?.artist,
                                                            albumArt:
                                                                displayArt,
                                                          )
                                                        : null,
                                                    playlistContext: isPlaylist
                                                        ? KevTunePlaylistDownloadContext(
                                                            id: widget.browseId,
                                                            title: displayTitle
                                                                    .isNotEmpty
                                                                ? displayTitle
                                                                : 'Playlist',
                                                            art: displayArt,
                                                          )
                                                        : null,
                                                  );
                                                  if (context.mounted) {
                                                    ScaffoldMessenger.of(context)
                                                      ..clearSnackBars()
                                                      ..showSnackBar(
                                                        SnackBar(
                                                          content: Text(
                                                            count > 0
                                                                ? 'Baixando $count ${count == 1 ? 'música' : 'músicas'}...'
                                                                : (isPlaylist
                                                                    ? 'Playlist organizada em Downloads.'
                                                                    : 'Álbum já está em Downloads.'),
                                                          ),
                                                          behavior:
                                                              SnackBarBehavior
                                                                  .floating,
                                                        ),
                                                      );
                                                  }
                                                }
                                              },
                                            );
                                          },
                                        ),
                                      ],
                                    ],
                                  ),
                                ],
                                if (_showFind) ...[
                                  AppSpacing.height12,
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: AppSpacing.lg,
                                    ),
                                    child: TextField(
                                      controller: _findController,
                                      autofocus: true,
                                      onChanged: (value) =>
                                          setState(() => _findQuery = value),
                                      textInputAction: TextInputAction.search,
                                      decoration: InputDecoration(
                                        hintText: 'Buscar nesta página',
                                        prefixIcon: const Icon(
                                          Icons.search_rounded,
                                          size: 20,
                                        ),
                                        isDense: true,
                                        filled: true,
                                        fillColor:
                                            scheme.onSurface.withValues(alpha: 0.06),
                                        border: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(22),
                                          borderSide: BorderSide.none,
                                        ),
                                        contentPadding: const EdgeInsets.symmetric(
                                          horizontal: 16,
                                          vertical: 12,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                                if (_chips.length >= 2) ...[
                                  AppSpacing.height12,
                                  // Artist section chips (Tudo / Top músicas /
                                  // Álbuns / Singles e EPs...), MeetTube-style.
                                  SizedBox(
                                    height: 40,
                                    child: ListView.separated(
                                      scrollDirection: Axis.horizontal,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: AppSpacing.lg,
                                      ),
                                      itemCount: _chips.length + 1,
                                      separatorBuilder: (_, __) =>
                                          AppSpacing.width8,
                                      itemBuilder: (context, index) {
                                        final isAll = index == 0;
                                        final chipParams = isAll
                                            ? null
                                            : _chips[index - 1].params;
                                        final selected =
                                            chipParams == _selectedChip;
                                        return ChoiceChip(
                                          label: Text(
                                            isAll ? 'Tudo' : _chips[index - 1].title,
                                          ),
                                          selected: selected,
                                          onSelected: (_) =>
                                              _selectChip(chipParams),
                                          labelStyle: TextStyle(
                                            color: selected
                                                ? Colors.white
                                                : scheme.onSurfaceVariant,
                                            fontWeight: selected
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                            fontSize: 13,
                                          ),
                                          selectedColor: KevTuneColors.accent,
                                          backgroundColor:
                                              scheme.onSurface.withValues(alpha: 0.06),
                                          shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(20),
                                          ),
                                          side: BorderSide(
                                            color: scheme.onSurface
                                                .withValues(alpha: 0.10),
                                          ),
                                          showCheckmark: false,
                                          visualDensity: VisualDensity.compact,
                                        );
                                      },
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
                for (final shelf in _shelves)
                  if (!shelf.header) ...[
                    if (shelf.allSongs)
                      ..._songShelfSlivers(
                        shelf,
                        tracks,
                        showTrackNumber: isAlbum,
                        allowRemove: isUserPlaylist,
                      )
                    else
                      SliverToBoxAdapter(
                        child: KevTuneShelfView(shelf: shelf),
                      ),
                  ],
                if (_loadingMore)
                  const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
                      child: Center(
                        child: SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: KevTuneColors.accent,
                          ),
                        ),
                      ),
                    ),
                  ),
                SliverPadding(
                  padding: EdgeInsets.only(
                    bottom: MediaQuery.paddingOf(context).bottom + 100,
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
  }
}

/// Circular glass-style action button from MeetTube's page header row
/// (shuffle / search / save around the big play disc).
class _CircleAction extends StatelessWidget {
  const _CircleAction({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.iconColor,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Container(
          width: 50,
          height: 50,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: scheme.onSurface.withValues(alpha: 0.06),
            border: Border.all(
              color: scheme.onSurface.withValues(alpha: 0.10),
            ),
          ),
          child: Icon(icon, size: 22, color: iconColor ?? scheme.onSurface),
        ),
      ),
    );
  }
}
