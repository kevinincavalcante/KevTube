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
  List<KevTuneShelf> _shelves = const [];
  bool _loading = true;
  bool _saved = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final shelves = await KevTuneChannel.browse(
        widget.browseId,
        params: widget.params,
      );
      if (!mounted) return;
      final head = shelves.where((s) => s.header).firstOrNull?.items.firstOrNull;
      setState(() {
        _shelves = shelves;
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

  List<KevTuneItem> _allTracks() {
    final tracks = <KevTuneItem>[];
    for (final s in _shelves) {
      if (s.header) continue;
      for (final i in s.items) {
        if (i.isPlayable) tracks.add(i);
      }
    }
    return tracks;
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
      setState(() {
        _shelves = _shelves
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
                      items: s.items
                          .where((i) => i.videoId != vid)
                          .toList(),
                    ),
            )
            .toList();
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
    final head = _shelves.where((s) => s.header).firstOrNull?.items.firstOrNull;
    final tracks = _allTracks();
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
            ListView(
              padding: EdgeInsets.only(
                top: MediaQuery.paddingOf(context).top + 64,
                bottom: MediaQuery.paddingOf(context).bottom + 100,
              ),
              children: [
                if (head != null || displayArt != null)
                  Padding(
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
                                  onPressed: () => _toggleSave(head.saveId!),
                                  icon: Icon(
                                    _saved
                                        ? Icons.bookmark_rounded
                                        : Icons.bookmark_border_rounded,
                                    color: _saved ? KevTuneColors.accent : null,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                for (final shelf in _shelves)
                  if (!shelf.header)
                    if (shelf.allSongs)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (shelf.title != null && shelf.title!.isNotEmpty)
                            Padding(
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
                          for (final item in shelf.items)
                            KevTuneSongTile(
                              item: item,
                              queueContext: tracks,
                              showTrackNumber: isAlbum,
                              onRemoveFromPlaylist: isUserPlaylist
                                  ? () => _removeTrackFromPlaylist(item)
                                  : null,
                            ),
                        ],
                      )
                    else
                      KevTuneShelfView(shelf: shelf),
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
