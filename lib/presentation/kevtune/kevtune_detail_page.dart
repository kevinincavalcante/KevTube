import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/settings/settings_bloc.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/kev_theme.dart';
import 'package:fluxtube/core/player/kevtune_player_controller.dart';
import 'package:fluxtube/core/services/futo_account_sync_service.dart';
import 'package:fluxtube/core/services/kevtune_download_service.dart';
import 'package:fluxtube/domain/kevtune/kevtune_models.dart';
import 'package:fluxtube/infrastructure/kevtune/kevtune_channel.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_widgets.dart';

/// Detail page for an album, artist, playlist, or mood/category.
///
/// Artist pages (`UC...`) use a MeeTube-inspired cinematic full-bleed hero
/// banner fading into the canvas, monthly listeners / subscriber counts, Mix
/// radio trigger, account-linked favorite heart, section jump chips, 16:9
/// video carousels, related artists, and an expandable biography (`Sobre`).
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
  final ValueNotifier<double> _appBarAlpha = ValueNotifier<double>(0.0);
  final Map<int, GlobalKey> _shelfKeys = {};

  List<KevTuneShelf> _shelves = const [];
  List<KevTuneChip> _chips = const [];
  List<KevTuneItem> _cachedTracks = const [];
  KevTuneItem? _headerItem;
  String? _continuation;
  final Set<String> _seenContinuations = {};
  bool _loading = true;
  bool _loadingMore = false;
  bool _startingRadio = false;
  bool _saved = false;
  String? _error;

  /// MeeTube-style page filters: the chip section currently browsed (null =
  /// the default "All" page) and the live "find in songs" query.
  String? _selectedChip;
  bool _showFind = false;
  String _findQuery = '';

  /// InterTune semantics: the favorite heart is the account's subscription to
  /// the artist's channel, so it mirrors YouTube Music both ways. State and
  /// channel id come from the artist page's own subscribe button.
  bool _artistFavorited = false;
  String? _artistChannelId;

  /// Artist pages carry a UC browse id; albums are MPRE, playlists VL/mood.
  bool get _isArtistPage => widget.browseId.startsWith('UC');

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _load();
  }

  /// InterTune's Open-artist behavior: subscribe/unsubscribe the channel on
  /// the signed-in account (Web cookies, TV OAuth2 fallback); optimistic and
  /// reverted with a message when the account is missing or refuses.
  Future<void> _toggleArtistFavorite() async {
    final channelId = _artistChannelId;
    if (channelId == null) return;
    final target = !_artistFavorited;
    setState(() => _artistFavorited = target);
    try {
      await KevTuneChannel.subscribeChannel(channelId, target);
    } catch (e) {
      if (!mounted) return;
      setState(() => _artistFavorited = !target);
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Não foi possível favoritar: entre com sua conta YouTube para '
              'favoritar artistas. (${e.toString()})',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
    }
  }

  Future<void> _startArtistRadio(
    KevTuneItem? head,
    List<KevTuneItem> tracks,
  ) async {
    if (_startingRadio || tracks.isEmpty) return;
    final seed = tracks.first;
    final vid = seed.videoId;
    if (vid == null || vid.isEmpty) return;
    setState(() => _startingRadio = true);
    try {
      final radioItems = await KevTuneChannel.getRadio(
        vid,
        playlistId: head?.radioPlaylistId,
      );
      if (!mounted) return;
      if (radioItems.isNotEmpty) {
        await KevTunePlayerController().playItem(
          radioItems.first,
          queueContext: radioItems,
          autoRadio: true,
        );
      } else {
        await KevTunePlayerController().playItem(
          seed,
          queueContext: tracks,
          autoRadio: true,
        );
      }
    } catch (_) {
      if (!mounted) return;
      await KevTunePlayerController().playItem(
        seed,
        queueContext: tracks,
        autoRadio: true,
      );
    } finally {
      if (mounted) setState(() => _startingRadio = false);
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _findController.dispose();
    _appBarAlpha.dispose();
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
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final alpha = ((pos.pixels - 120) / 140).clamp(0.0, 1.0);
    if ((alpha - _appBarAlpha.value).abs() > 0.01) {
      _appBarAlpha.value = alpha;
    }
    if (_loadingMore || _continuation == null) return;
    if (pos.pixels >= pos.maxScrollExtent - 600) {
      _loadMore();
    }
  }

  void _rebuildDerivedCache(List<KevTuneShelf> shelves) {
    _headerItem = shelves.where((s) => s.header).firstOrNull?.items.firstOrNull;
    final tracks = <KevTuneItem>[];
    for (final s in shelves) {
      if (s.header || s.isDescription) continue;
      for (final i in s.items) {
        if (i.isPlayable) tracks.add(i);
      }
    }
    _cachedTracks = tracks;
  }

  GlobalKey _keyForShelf(int index) =>
      _shelfKeys.putIfAbsent(index, () => GlobalKey());

  void _scrollToShelf(int index) {
    final ctx = _shelfKeys[index]?.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 340),
      curve: Curves.easeOutCubic,
      alignment: 0.08,
    );
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
      _continuation = null;
      _seenContinuations.clear();
      _shelfKeys.clear();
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
        if (_isArtistPage) {
          _artistChannelId = head?.artistId ?? widget.browseId;
          _artistFavorited = head?.subscribed ?? false;
        }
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

  /// MeeTube semantics: a chip browses the same artist/album id with the
  /// chip's params, swapping the page's shelves in place.
  Future<void> _selectChip(String? params) async {
    if (params == _selectedChip) return;
    _findController.clear();
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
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
        final updated = List<KevTuneShelf>.from(_shelves);
        final targetIdx = updated.lastIndexWhere((s) => !s.header && s.allSongs);
        if (targetIdx >= 0) {
          final target = updated[targetIdx];
          updated[targetIdx] = KevTuneShelf(
            title: target.title,
            strapline: target.strapline,
            description: target.description,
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
                    description: s.description,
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

  List<Widget> _songShelfSlivers(
    int shelfIndex,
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
        key: _keyForShelf(shelfIndex),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.xl,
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
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        fontSize: 21,
                        letterSpacing: -0.4,
                      ),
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

  Widget _buildActionsRow({
    required KevTuneItem? head,
    required List<KevTuneItem> tracks,
    required bool isAlbum,
    required String displayTitle,
    required String? displayArt,
  }) {
    if (tracks.isEmpty && !(_isArtistPage && _artistChannelId != null)) {
      return const SizedBox.shrink();
    }
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 10,
      runSpacing: 10,
      children: [
        if (_isArtistPage && tracks.isNotEmpty)
          _CircleAction(
            icon: Icons.radio_rounded,
            tooltip: 'Mix / Rádio',
            loading: _startingRadio,
            onTap: () => _startArtistRadio(head, tracks),
          ),
        if (tracks.isNotEmpty)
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
        if (tracks.isNotEmpty)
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
                    color: KevTuneColors.accent.withValues(alpha: 0.42),
                    blurRadius: 20,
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
        if (tracks.isNotEmpty)
          _CircleAction(
            icon: _showFind ? Icons.close_rounded : Icons.search_rounded,
            tooltip: _showFind ? 'Fechar busca' : 'Buscar na página',
            onTap: _toggleFind,
          ),
        if (head?.saveId != null && head!.saveId!.isNotEmpty)
          _CircleAction(
            icon: _saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
            tooltip: _saved ? 'Salvo' : 'Salvar',
            iconColor: _saved ? KevTuneColors.accent : null,
            onTap: () => _toggleSave(head.saveId!),
          ),
        if (_isArtistPage && _artistChannelId != null)
          _CircleAction(
            icon: _artistFavorited
                ? Icons.favorite_rounded
                : Icons.favorite_border_rounded,
            tooltip: _artistFavorited
                ? 'Remover dos favoritos'
                : 'Favoritar artista',
            iconColor: _artistFavorited ? KevTuneColors.accent : null,
            onTap: _toggleArtistFavorite,
          ),
        if (isAlbum ||
            widget.browseId.startsWith('VL') ||
            widget.browseId == 'LM')
          ListenableBuilder(
            listenable: KevTuneDownloadService(),
            builder: (context, _) {
              final dl = KevTuneDownloadService();
              dl.ensureLoaded();
              final isPlaylist = !isAlbum;
              final hasPlaylistGroup = isPlaylist &&
                  dl.playlists.any((p) => p.id == widget.browseId);
              final allTracksDone = dl.areAllDownloaded(tracks);
              final allDone =
                  isPlaylist ? (allTracksDone && hasPlaylistGroup) : allTracksDone;
              final downloading = dl.isAnyDownloading(tracks);
              if (downloading) {
                return const SizedBox(
                  width: 48,
                  height: 48,
                  child: Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: KevTuneColors.accent,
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
                    : (isAlbum ? 'Baixar álbum' : 'Baixar playlist'),
                iconColor: allDone ? KevTuneColors.accent : null,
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
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                    }
                  } else {
                    final count = await dl.downloadTracks(
                      tracks,
                      albumContext: isAlbum
                          ? KevTuneAlbumDownloadContext(
                              album: displayTitle,
                              albumId: widget.browseId,
                              albumArtist: head?.artist,
                              albumArt: displayArt,
                            )
                          : null,
                      playlistContext: isPlaylist
                          ? KevTunePlaylistDownloadContext(
                              id: widget.browseId,
                              title: displayTitle.isNotEmpty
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
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                    }
                  }
                },
              );
            },
          ),
      ],
    );
  }

  Widget _buildFindField(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 14, AppSpacing.lg, 0),
      child: TextField(
        controller: _findController,
        autofocus: true,
        onChanged: (value) => setState(() => _findQuery = value),
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: 'Buscar nesta página',
          prefixIcon: const Icon(Icons.search_rounded, size: 20),
          suffixIcon: _findQuery.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: () {
                    _findController.clear();
                    setState(() => _findQuery = '');
                  },
                )
              : null,
          isDense: true,
          filled: true,
          fillColor: scheme.onSurface.withValues(alpha: 0.07),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(22),
            borderSide: BorderSide.none,
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        ),
      ),
    );
  }

  Widget _buildSectionChips(ColorScheme scheme) {
    if (_chips.length >= 2) {
      return Padding(
        padding: const EdgeInsets.only(top: 14),
        child: SizedBox(
          height: 38,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            itemCount: _chips.length + 1,
            separatorBuilder: (_, __) => AppSpacing.width8,
            itemBuilder: (context, index) {
              final isAll = index == 0;
              final chipParams = isAll ? null : _chips[index - 1].params;
              final selected = chipParams == _selectedChip;
              return ChoiceChip(
                label: Text(isAll ? 'Tudo' : _chips[index - 1].title),
                selected: selected,
                onSelected: (_) => _selectChip(chipParams),
                labelStyle: TextStyle(
                  color: selected ? Colors.white : scheme.onSurfaceVariant,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  fontSize: 13,
                ),
                selectedColor: KevTuneColors.accent,
                backgroundColor: scheme.onSurface.withValues(alpha: 0.06),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
                side: BorderSide(
                  color: scheme.onSurface.withValues(alpha: 0.10),
                ),
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
              );
            },
          ),
        ),
      );
    }

    // Synthesize instant section-jump chips on artist pages when YouTube Music
    // returns no top chip cloud (common for most artist profiles).
    if (!_isArtistPage) return const SizedBox.shrink();
    final jumpTargets = <(int index, String label)>[];
    for (var i = 0; i < _shelves.length; i++) {
      final s = _shelves[i];
      if (s.header) continue;
      final t = s.title?.trim();
      if (t == null || t.isEmpty) continue;
      if (!s.isDescription && s.items.isEmpty) continue;
      final shortLabel = t.length > 22
          ? (t.toLowerCase().contains('gostar')
              ? 'Relacionados'
              : t.toLowerCase().contains('playlist')
                  ? 'Playlists'
                  : t.toLowerCase().contains('ao vivo')
                      ? 'Ao vivo'
                      : t)
          : t;
      jumpTargets.add((i, shortLabel));
    }
    if (jumpTargets.length < 2) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: SizedBox(
        height: 36,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          itemCount: jumpTargets.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (context, idx) {
            final target = jumpTargets[idx];
            return ActionChip(
              label: Text(target.$2),
              onPressed: () => _scrollToShelf(target.$1),
              labelStyle: TextStyle(
                color: scheme.onSurface.withValues(alpha: 0.9),
                fontWeight: FontWeight.w600,
                fontSize: 12.5,
              ),
              backgroundColor: scheme.onSurface.withValues(alpha: 0.07),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
              ),
              side: BorderSide(
                color: scheme.onSurface.withValues(alpha: 0.11),
              ),
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 6),
            );
          },
        ),
      ),
    );
  }

  Widget _buildArtistHero({
    required BuildContext context,
    required KevTuneItem? head,
    required List<KevTuneItem> tracks,
    required String displayTitle,
    required String? displayArt,
    required Color bg,
    required ColorScheme scheme,
  }) {
    final topPad = MediaQuery.paddingOf(context).top;
    final bannerHeight = (topPad + 275).clamp(300.0, 360.0);
    final listeners = head?.monthlyListeners;
    final subs = head?.subscribers;
    final fallbackMeta =
        (listeners == null && subs == null) ? head?.subtitle : null;

    return Column(
      children: [
        SizedBox(
          height: bannerHeight,
          width: double.infinity,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (displayArt != null && displayArt.isNotEmpty)
                KevTuneArt(
                  url: displayArt,
                  width: double.infinity,
                  height: bannerHeight,
                  alignment: Alignment.topCenter,
                  borderRadius: BorderRadius.zero,
                  icon: Icons.person_rounded,
                )
              else
                Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        KevTuneColors.accent.withValues(alpha: 0.25),
                        bg,
                      ],
                    ),
                  ),
                ),
              // Top scrim so the transparent back button stays legible.
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.center,
                    colors: [
                      Colors.black.withValues(alpha: 0.52),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
              // Smooth bottom scrim fading straight into AMOLED canvas.
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0.30, 0.72, 1.0],
                    colors: [
                      Colors.transparent,
                      bg.withValues(alpha: 0.78),
                      bg,
                    ],
                  ),
                ),
              ),
              Positioned(
                left: 20,
                right: 20,
                bottom: 4,
                child: Column(
                  children: [
                    Text(
                      displayTitle,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 30,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.7,
                        height: 1.08,
                        shadows: [
                          Shadow(
                            color: Colors.black54,
                            blurRadius: 16,
                            offset: Offset(0, 2),
                          ),
                        ],
                      ),
                    ),
                    if (listeners != null ||
                        subs != null ||
                        (fallbackMeta != null && fallbackMeta.isNotEmpty)) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          if (listeners != null && listeners.isNotEmpty)
                            Text(
                              listeners,
                              style: const TextStyle(
                                color: KevTuneColors.accent,
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.1,
                              ),
                            ),
                          if (listeners != null &&
                              listeners.isNotEmpty &&
                              subs != null &&
                              subs.isNotEmpty)
                            Text(
                              '•',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.45),
                                fontSize: 13,
                              ),
                            ),
                          if (subs != null && subs.isNotEmpty)
                            Text(
                              subs,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.78),
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          if (fallbackMeta != null && fallbackMeta.isNotEmpty)
                            Text(
                              fallbackMeta,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.78),
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: _buildActionsRow(
            head: head,
            tracks: tracks,
            isAlbum: false,
            displayTitle: displayTitle,
            displayArt: displayArt,
          ),
        ),
        if (_showFind) _buildFindField(scheme),
        _buildSectionChips(scheme),
        const SizedBox(height: 6),
      ],
    );
  }

  String? _inferSubtitle(KevTuneItem? head, List<KevTuneItem> tracks) {
    final direct = head?.subtitle?.trim();
    if (direct != null && direct.isNotEmpty) return direct;
    if (tracks.isEmpty) return null;
    final count = tracks.length;
    final countLabel =
        '${_continuation != null ? '$count+' : '$count'} ${count == 1 ? 'música' : 'músicas'}';
    final firstArtist = tracks.first.artist?.split('•').first.trim();
    if (firstArtist != null &&
        firstArtist.isNotEmpty &&
        firstArtist != 'KEVTUNE') {
      final sample = tracks.take(5);
      final matchesLead = sample.every((t) {
        final a = (t.artist ?? '').toLowerCase();
        return a.contains(firstArtist.toLowerCase());
      });
      if (matchesLead) return '$firstArtist  •  $countLabel';
    }
    return countLabel;
  }

  Widget _buildHeaderArt({
    required String? displayArt,
    required List<KevTuneItem> tracks,
  }) {
    if (displayArt != null && displayArt.isNotEmpty) {
      return Container(
        decoration: BoxDecoration(
          borderRadius: AppRadius.borderXl,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.45),
              blurRadius: 28,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: KevTuneArt(
          url: displayArt,
          width: 204,
          height: 204,
          borderRadius: AppRadius.borderXl,
        ),
      );
    }

    final distinctArts = <String>[];
    for (final t in tracks) {
      final url = t.art?.trim();
      if (url != null && url.isNotEmpty && !distinctArts.contains(url)) {
        distinctArts.add(url);
        if (distinctArts.length == 4) break;
      }
    }
    if (distinctArts.isEmpty) return const SizedBox.shrink();

    if (distinctArts.length < 4) {
      return Container(
        decoration: BoxDecoration(
          borderRadius: AppRadius.borderXl,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.45),
              blurRadius: 28,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: KevTuneArt(
          url: distinctArts.first,
          width: 204,
          height: 204,
          borderRadius: AppRadius.borderXl,
        ),
      );
    }

    return Container(
      width: 204,
      height: 204,
      decoration: BoxDecoration(
        borderRadius: AppRadius.borderXl,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.48),
            blurRadius: 28,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: AppRadius.borderXl,
        child: Column(
          children: [
            Expanded(
              child: Row(
                children: [
                  Expanded(
                    child: KevTuneArt(
                      url: distinctArts[0],
                      width: 102,
                      height: 102,
                      borderRadius: BorderRadius.zero,
                    ),
                  ),
                  Expanded(
                    child: KevTuneArt(
                      url: distinctArts[1],
                      width: 102,
                      height: 102,
                      borderRadius: BorderRadius.zero,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Row(
                children: [
                  Expanded(
                    child: KevTuneArt(
                      url: distinctArts[2],
                      width: 102,
                      height: 102,
                      borderRadius: BorderRadius.zero,
                    ),
                  ),
                  Expanded(
                    child: KevTuneArt(
                      url: distinctArts[3],
                      width: 102,
                      height: 102,
                      borderRadius: BorderRadius.zero,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStandardHeader({
    required BuildContext context,
    required KevTuneItem? head,
    required List<KevTuneItem> tracks,
    required bool isAlbum,
    required String displayTitle,
    required String? displayArt,
    required Color bg,
    required ColorScheme scheme,
  }) {
    final topPad = MediaQuery.paddingOf(context).top;
    final backdropArt = (displayArt != null && displayArt.isNotEmpty)
        ? displayArt
        : tracks
            .map((t) => t.art)
            .firstWhere((u) => u != null && u.isNotEmpty, orElse: () => null);
    final subtitleText = _inferSubtitle(head, tracks);

    return Stack(
      children: [
        if (backdropArt != null && backdropArt.isNotEmpty)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: topPad + 320,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 30, sigmaY: 30),
                  child: Opacity(
                    opacity: 0.44,
                    child: KevTuneArt(
                      url: backdropArt,
                      width: double.infinity,
                      height: topPad + 320,
                      borderRadius: BorderRadius.zero,
                    ),
                  ),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0.0, 0.55, 1.0],
                      colors: [
                        bg.withValues(alpha: 0.25),
                        bg.withValues(alpha: 0.72),
                        bg,
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        SizedBox(
          width: double.infinity,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              AppSpacing.lg,
              topPad + 64,
              AppSpacing.lg,
              AppSpacing.sm,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                _buildHeaderArt(displayArt: displayArt, tracks: tracks),
                if (backdropArt != null) AppSpacing.height16,
                Text(
                  displayTitle,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.4,
                      ),
                ),
                if (subtitleText != null && subtitleText.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    subtitleText,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 13.5,
                    ),
                  ),
                ],
                AppSpacing.height16,
                _buildActionsRow(
                  head: head,
                  tracks: tracks,
                  isAlbum: isAlbum,
                  displayTitle: displayTitle,
                  displayArt: backdropArt,
                ),
                if (_showFind) _buildFindField(scheme),
                _buildSectionChips(scheme),
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;
    final bg = isDark ? KevTheme.canvas : scheme.surface;
    final head = _headerItem;
    final tracks = _cachedTracks;
    final isAlbum = widget.browseId.startsWith('MPRE');
    final isUserPlaylist = isDeletableKevTunePlaylist(widget.browseId);
    final displayTitle = head?.title ?? widget.titleHint ?? '';
    final displayArt = head?.art ?? widget.artHint;
    final hasDescriptionShelf = _shelves.any((s) => s.isDescription);

    return Scaffold(
      backgroundColor: bg,
      extendBodyBehindAppBar: true,
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(kToolbarHeight),
        child: ValueListenableBuilder<double>(
          valueListenable: _appBarAlpha,
          builder: (context, alpha, _) {
            return AppBar(
              backgroundColor: bg.withValues(alpha: alpha * 0.94),
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              leading: Padding(
                padding: const EdgeInsets.all(8),
                child: Material(
                  color: Colors.black.withValues(alpha: (1 - alpha) * 0.36),
                  shape: const CircleBorder(),
                  child: IconButton(
                    icon: const Icon(Icons.arrow_back_rounded, size: 22),
                    color: isDark || alpha < 0.5 ? Colors.white : scheme.onSurface,
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ),
              ),
              title: Opacity(
                opacity: (head != null || displayArt != null) ? alpha : 1.0,
                child: Text(
                  displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              actions: [
                if (isUserPlaylist)
                  IconButton(
                    tooltip: 'Excluir playlist',
                    onPressed: () => _deleteCurrentPlaylist(displayTitle),
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
              ],
            );
          },
        ),
      ),
      body: Stack(
        children: [
          if (_loading)
            const Center(
              child: CircularProgressIndicator(color: KevTuneColors.accent),
            )
          else if (_error != null && _shelves.isEmpty)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.xl),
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
              ),
            )
          else
            CustomScrollView(
              controller: _scrollController,
              slivers: [
                SliverToBoxAdapter(
                  child: (head != null || displayArt != null)
                      ? (_isArtistPage
                          ? _buildArtistHero(
                              context: context,
                              head: head,
                              tracks: tracks,
                              displayTitle: displayTitle,
                              displayArt: displayArt,
                              bg: bg,
                              scheme: scheme,
                            )
                          : _buildStandardHeader(
                              context: context,
                              head: head,
                              tracks: tracks,
                              isAlbum: isAlbum,
                              displayTitle: displayTitle,
                              displayArt: displayArt,
                              bg: bg,
                              scheme: scheme,
                            ))
                      : SizedBox(
                          height: MediaQuery.paddingOf(context).top + 64,
                        ),
                ),
                for (var i = 0; i < _shelves.length; i++)
                  if (!_shelves[i].header) ...[
                    if (_shelves[i].allSongs)
                      ..._songShelfSlivers(
                        i,
                        _shelves[i],
                        tracks,
                        showTrackNumber: isAlbum,
                        allowRemove: isUserPlaylist,
                      )
                    else
                      SliverToBoxAdapter(
                        key: _keyForShelf(i),
                        child: KevTuneShelfView(shelf: _shelves[i]),
                      ),
                  ],
                // Fallback bio card when the artist header carried a description
                // but YouTube Music omitted `musicDescriptionShelfRenderer`.
                if (_isArtistPage &&
                    !hasDescriptionShelf &&
                    head?.description != null &&
                    head!.description!.trim().isNotEmpty)
                  SliverToBoxAdapter(
                    child: KevTuneShelfView(
                      shelf: KevTuneShelf(
                        title: 'Sobre',
                        description: head.description,
                      ),
                    ),
                  ),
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
                    bottom: MediaQuery.paddingOf(context).bottom + 104,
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

/// Circular glass-style action button inspired by MeeTube's page header row.
class _CircleAction extends StatelessWidget {
  const _CircleAction({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.iconColor,
    this.loading = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final Color? iconColor;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: loading ? null : onTap,
        customBorder: const CircleBorder(),
        child: Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: isDark
                ? Colors.white.withValues(alpha: 0.08)
                : scheme.onSurface.withValues(alpha: 0.07),
            border: Border.all(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.14)
                  : scheme.onSurface.withValues(alpha: 0.12),
            ),
          ),
          child: loading
              ? const Center(
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: KevTuneColors.accent,
                    ),
                  ),
                )
              : Icon(icon, size: 22, color: iconColor ?? scheme.onSurface),
        ),
      ),
    );
  }
}
