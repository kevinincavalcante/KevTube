import 'package:flutter/material.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/player/kevtune_player_controller.dart';
import 'package:fluxtube/domain/kevtune/kevtune_models.dart';
import 'package:fluxtube/infrastructure/kevtune/kevtune_channel.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_widgets.dart';

class KevTuneExplorePage extends StatefulWidget {
  const KevTuneExplorePage({super.key});

  @override
  State<KevTuneExplorePage> createState() => _KevTuneExplorePageState();
}

class _KevTuneExplorePageState extends State<KevTuneExplorePage> {
  List<KevTuneShelf> _shelves = const [];
  List<KevTuneShelf> _becauseShelves = const [];
  bool _loading = true;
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
    // Start personalized "Because you played" shelves in parallel without
    // blocking the main Explore content.
    final becauseFuture = _loadBecauseYouPlayed();
    try {
      final shelves = await KevTuneChannel.getExplore();
      if (!mounted) return;
      setState(() {
        _shelves = shelves;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
    final because = await becauseFuture;
    if (!mounted || because.isEmpty) return;
    setState(() {
      _becauseShelves = because;
    });
  }

  /// Mirrors MeeTube's `becauseYouPlayed(...)`: picks up to 3 recently played
  /// tracks (1 per artist), fetches each track's YouTube Music radio, filters
  /// out already-heard tracks, and keeps shelves with at least 4 suggestions.
  Future<List<KevTuneShelf>> _loadBecauseYouPlayed() async {
    try {
      final history = <KevTuneItem>[
        ...await KevTunePlayerController().loadRecentHistory(),
      ];
      final heardIds = <String>{
        for (final h in history)
          if ((h.videoId ?? '').isNotEmpty) h.videoId!,
      };

      // Complement with YouTube Music account history when local history has
      // fewer than 3 distinct artists (e.g. fresh install).
      if (_distinctArtistCount(history) < 3) {
        try {
          final remoteShelves = await KevTuneChannel.browse('FEmusic_history');
          for (final shelf in remoteShelves) {
            for (final item in shelf.items) {
              final vid = item.videoId ?? '';
              if (vid.length == 11 && heardIds.add(vid)) {
                history.add(item);
              }
            }
          }
        } catch (_) {
          // Signed-out or offline: keep local history only.
        }
      }

      if (history.isEmpty) return const [];

      final seeds = <KevTuneItem>[];
      final seenArtists = <String>{};
      for (final item in history.take(20)) {
        if (seeds.length >= 3) break;
        final vid = item.videoId ?? '';
        if (vid.length != 11 || item.title.trim().isEmpty) continue;
        final artistKey = (item.artist ?? item.subtitle ?? vid)
            .trim()
            .toLowerCase();
        if (!seenArtists.add(artistKey)) continue;
        seeds.add(item);
      }
      if (seeds.isEmpty) return const [];

      final results = await Future.wait(
        seeds.map((seed) async {
          try {
            final vid = seed.videoId!;
            final radio = await KevTuneChannel.getRadio(
              vid,
              playlistId: 'RDAMVM$vid',
            );
            final suggestions = radio
                .where((r) =>
                    (r.videoId ?? '').length == 11 &&
                    !heardIds.contains(r.videoId))
                .take(12)
                .toList();
            if (suggestions.length < 4) return null;
            return KevTuneShelf(
              strapline: 'Porque você ouviu',
              title: _cleanSongName(seed.title),
              items: suggestions,
            );
          } catch (_) {
            return null;
          }
        }),
      );

      return results.whereType<KevTuneShelf>().toList();
    } catch (_) {
      return const [];
    }
  }

  static int _distinctArtistCount(List<KevTuneItem> items) {
    final artists = <String>{};
    for (final item in items.take(20)) {
      final key = (item.artist ?? item.subtitle ?? item.videoId ?? '')
          .trim()
          .toLowerCase();
      if (key.isNotEmpty) artists.add(key);
    }
    return artists.length;
  }

  /// `"The Weeknd - Blinding Lights (Official Video)"` -> `"Blinding Lights"`.
  static String _cleanSongName(String raw) {
    var name = raw.replaceAll(RegExp(r'\s*[(\[][^)\]]*[)\]]'), '').trim();
    final dash = name.indexOf(' - ');
    if (dash > 0 && dash + 3 < name.length) {
      name = name.substring(dash + 3).trim();
    }
    return name.isEmpty ? raw : name;
  }

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.paddingOf(context).top + 68;
    final bottomPad = MediaQuery.paddingOf(context).bottom + 170;

    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: KevTuneColors.accent),
      );
    }

    if (_error != null && _shelves.isEmpty && _becauseShelves.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Falha ao carregar Explorar.'),
            AppSpacing.height12,
            FilledButton.icon(
              onPressed: _load,
              style: FilledButton.styleFrom(
                backgroundColor: KevTuneColors.accent,
                foregroundColor: Colors.white,
              ),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Tentar novamente'),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      color: KevTuneColors.accent,
      onRefresh: _load,
      child: ListView(
        padding: EdgeInsets.only(top: topPad, bottom: bottomPad),
        children: [
          for (final shelf in _becauseShelves) KevTuneShelfView(shelf: shelf),
          for (final shelf in _shelves)
            if (!shelf.header) KevTuneShelfView(shelf: shelf),
        ],
      ),
    );
  }
}
