import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/settings/settings_bloc.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/player/kevtune_player_controller.dart';
import 'package:fluxtube/core/services/futo_account_sync_service.dart';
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

  List<KevTuneShelf> _shelves = const [];
  List<KevTuneItem> _cachedTracks = const [];
  KevTuneItem? _headerItem;
  String? _continuation;
  final Set<String> _seenContinuations = {};
  bool _loading = true;
  bool _loadingMore = false;
  bool _saved = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _load();
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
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
        params: widget.params,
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
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      FilledButton.icon(
                                        onPressed: () {
                                          KevTunePlayerController().playItem(
                                            tracks.first,
                                            queueContext: tracks,
                                          );
                                        },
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
                                          final shuffled = [...tracks]..shuffle();
                                          KevTunePlayerController().playItem(
                                            shuffled.first,
                                            queueContext: shuffled,
                                          );
                                        },
                                        icon: const Icon(Icons.shuffle_rounded),
                                        label: const Text('Aleatório'),
                                      ),
                                      if (head?.saveId != null &&
                                          head!.saveId!.isNotEmpty) ...[
                                        AppSpacing.width8,
                                        IconButton(
                                          onPressed: () =>
                                              _toggleSave(head.saveId!),
                                          icon: Icon(
                                            _saved
                                                ? Icons.bookmark_rounded
                                                : Icons.bookmark_border_rounded,
                                            color: _saved
                                                ? KevTuneColors.accent
                                                : null,
                                          ),
                                        ),
                                      ],
                                    ],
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
                    if (shelf.allSongs) ...[
                      if (shelf.title != null && shelf.title!.isNotEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(
                              AppSpacing.lg,
                              AppSpacing.lg,
                              AppSpacing.lg,
                              AppSpacing.sm,
                            ),
                            child: Text(
                              shelf.title!,
                              style: Theme.of(context)
                                  .textTheme
                                  .titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w800),
                            ),
                          ),
                        ),
                      // True lazy virtualization: only visible song tiles build.
                      SliverList.builder(
                        itemCount: shelf.items.length,
                        itemBuilder: (context, index) {
                          final item = shelf.items[index];
                          return KevTuneSongTile(
                            key: ValueKey(item.videoId ?? '${shelf.title}_$index'),
                            item: item,
                            queueContext: tracks,
                            showTrackNumber: isAlbum,
                            onRemoveFromPlaylist: isUserPlaylist
                                ? () => _removeTrackFromPlaylist(item)
                                : null,
                          );
                        },
                      ),
                    ] else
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
