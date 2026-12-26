import 'package:flutter/material.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/kev_theme.dart';
import 'package:fluxtube/core/player/kevtune_player_controller.dart';
import 'package:fluxtube/core/services/kevtune_download_service.dart';
import 'package:fluxtube/domain/kevtune/kevtune_models.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_widgets.dart';

/// Offline music downloads library page for KEVTUNE (MeeTube-style):
/// plays downloaded tracks with zero network calls and lets the user remove
/// individual downloads cleanly.
class KevTuneDownloadsPage extends StatefulWidget {
  const KevTuneDownloadsPage({super.key});

  @override
  State<KevTuneDownloadsPage> createState() => _KevTuneDownloadsPageState();
}

class _KevTuneDownloadsPageState extends State<KevTuneDownloadsPage> {
  final KevTuneDownloadService _downloads = KevTuneDownloadService();

  @override
  void initState() {
    super.initState();
    _downloads.refresh();
  }

  Future<void> _confirmRemove(KevTuneDownloadItem item) async {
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
      ),
      body: Stack(
        children: [
          ListenableBuilder(
            listenable: _downloads,
            builder: (context, _) {
              final items = _downloads.items;
              final activeCount = _downloads.activeIds.length;
              final queue =
                  items.map((e) => e.toKevTuneItem()).toList(growable: false);

              if (items.isEmpty && activeCount == 0) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.xxl),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.download_for_offline_outlined,
                          size: 56,
                          color: KevTheme.accent.withValues(alpha: 0.65),
                        ),
                        AppSpacing.height16,
                        Text(
                          'Nenhuma música baixada',
                          textAlign: TextAlign.center,
                          style:
                              Theme.of(context).textTheme.titleLarge?.copyWith(
                                    fontWeight: FontWeight.w800,
                                  ),
                        ),
                        AppSpacing.height8,
                        Text(
                          'Use o ícone de download no player, em álbuns ou playlists para ouvir offline.',
                          textAlign: TextAlign.center,
                          style:
                              Theme.of(context).textTheme.bodyMedium?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                        ),
                      ],
                    ),
                  ),
                );
              }

              return CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.lg,
                        AppSpacing.sm,
                        AppSpacing.lg,
                        AppSpacing.md,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            [
                              '${items.length} ${items.length == 1 ? 'música' : 'músicas'}',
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
                          if (queue.isNotEmpty) ...[
                            AppSpacing.height12,
                            Row(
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
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final d = items[index];
                      final asItem = d.toKevTuneItem();
                      final subtitle = [
                        d.artist,
                        if (d.formattedSize.isNotEmpty) d.formattedSize,
                      ].join('  ·  ');

                      return InkWell(
                        onTap: () => openKevTuneItem(
                          context,
                          asItem,
                          queueContext: queue,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(
                            AppSpacing.lg,
                            6,
                            6,
                            6,
                          ),
                          child: Row(
                            children: [
                              KevTuneArt(
                                url: d.art,
                                width: 52,
                                height: 52,
                                borderRadius:
                                    const BorderRadius.all(Radius.circular(10)),
                              ),
                              AppSpacing.width12,
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      d.title,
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
                                onPressed: () => _confirmRemove(d),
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
                    },
                  ),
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
