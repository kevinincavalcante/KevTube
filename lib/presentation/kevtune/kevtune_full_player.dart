import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/player/kevtune_player_controller.dart';
import 'package:fluxtube/core/services/kevtune_download_service.dart';
import 'package:fluxtube/domain/kevtune/kevtune_models.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_detail_page.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_widgets.dart';

/// Full-screen KEVTUNE player closely inspired by MeeTune's `meetune_player.jpg`:
/// full-bleed cover fading into blurred cover colors, left-aligned title with
/// circular glass Like/More buttons, clickable 1-line lyrics preview, thin
/// white seekbar with elapsed & negative remaining time, large pure white
/// transport controls, live audio-format glass pill, and 4 circular glass
/// utility buttons at the bottom.
class KevTuneFullPlayer extends StatefulWidget {
  const KevTuneFullPlayer({super.key});

  static Future<void> show(BuildContext context) {
    // The modal route strips the top system-bar padding when useSafeArea is
    // false (MediaQuery.removePadding(removeTop: true)), which parked the
    // "Voltar para capa" handle behind the status bar. Restate the ambient
    // padding captured before pushing, as the route's own docs recommend.
    final ambient = MediaQuery.of(context);
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: false,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => MediaQuery(
        data: MediaQuery.of(sheetContext).copyWith(
          padding: MediaQuery.of(sheetContext).padding.copyWith(
            top: ambient.padding.top,
          ),
        ),
        child: const KevTuneFullPlayer(),
      ),
    );
  }

  @override
  State<KevTuneFullPlayer> createState() => _KevTuneFullPlayerState();
}

class _KevTuneFullPlayerState extends State<KevTuneFullPlayer> {
  // 0 = Cover, 1 = Lyrics, 2 = Up Next
  int _panel = 0;

  String _format(Duration d) {
    final total = d.inSeconds.clamp(0, 86400);
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  String _formatRemaining(Duration pos, Duration dur) {
    if (dur <= Duration.zero) return '-0:00';
    final rem = dur - pos;
    return '-${_format(rem.isNegative ? Duration.zero : rem)}';
  }

  void _showMoreSheet(BuildContext context, KevTunePlayerController player) {
    const speeds = [0.75, 0.9, 1.0, 1.1, 1.25, 1.5, 2.0];
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF16161C),
      shape: const RoundedRectangleBorder(borderRadius: AppRadius.topXl),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Velocidade de reprodução',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.65),
                  fontWeight: FontWeight.w700,
                  fontSize: 12.5,
                  letterSpacing: 0.3,
                ),
              ),
              AppSpacing.height8,
              // One compact scrollable row: the old two big chip rows ate
              // half the sheet before the actions even started.
              SizedBox(
                height: 34,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: speeds.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, index) {
                    final s = speeds[index];
                    final selected = (player.speed - s).abs() < 0.01;
                    return InkWell(
                      borderRadius: AppRadius.borderFull,
                      onTap: () {
                        player.setSpeed(s);
                        Navigator.pop(ctx);
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: selected
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.08),
                          borderRadius: AppRadius.borderFull,
                        ),
                        child: Text(
                          '${s}x',
                          style: TextStyle(
                            color: selected ? Colors.black : Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              AppSpacing.height8,
              if (player.currentTrack != null)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.playlist_add_rounded, color: Colors.white),
                  title: const Text(
                    'Adicionar à playlist',
                    style: TextStyle(color: Colors.white),
                  ),
                  onTap: () {
                    final current = player.currentTrack!;
                    Navigator.pop(ctx);
                    addKevTuneTrackToPlaylist(context, current);
                  },
                ),
              if (player.currentTrack != null &&
                  player.currentTrack!.videoId != null)
                Builder(
                  builder: (_) {
                    final current = player.currentTrack!;
                    final dl = KevTuneDownloadService();
                    final downloaded = dl.isDownloaded(current.videoId);
                    final downloading = dl.isDownloading(current.videoId);
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        downloaded
                            ? Icons.delete_outline_rounded
                            : Icons.download_rounded,
                        color: downloaded ? Colors.redAccent : Colors.white,
                      ),
                      title: Text(
                        downloaded
                            ? 'Remover download'
                            : (downloading ? 'Baixando...' : 'Baixar música'),
                        style: TextStyle(
                          color: downloaded ? Colors.redAccent : Colors.white,
                        ),
                      ),
                      onTap: () async {
                        Navigator.pop(ctx);
                        if (downloaded) {
                          await dl.removeDownload(current.videoId!);
                          if (context.mounted) {
                            ScaffoldMessenger.of(context)
                              ..clearSnackBars()
                              ..showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Download de "${current.title}" removido.',
                                  ),
                                  behavior: SnackBarBehavior.floating,
                                ),
                              );
                          }
                        } else if (!downloading) {
                          await dl.downloadTrack(current);
                          if (context.mounted) {
                            ScaffoldMessenger.of(context)
                              ..clearSnackBars()
                              ..showSnackBar(
                                SnackBar(
                                  content: Text('Baixando "${current.title}"...'),
                                  behavior: SnackBarBehavior.floating,
                                ),
                              );
                          }
                        }
                      },
                    );
                  },
                ),
              AppSpacing.height8,
              const Divider(color: Colors.white12, height: 1),
              AppSpacing.height4,
              // MeetTube's Open album / Open artist, with the name as detail.
              if ((player.currentTrack?.albumId ?? '').isNotEmpty)
                ListTile(
                  visualDensity: VisualDensity.compact,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.album_rounded,
                    color: Colors.white,
                  ),
                  title: const Text(
                    'Ir para o álbum',
                    style: TextStyle(color: Colors.white),
                  ),
                  subtitle: Text(
                    player.currentTrack!.album ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 12,
                    ),
                  ),
                  onTap: () {
                    final track = player.currentTrack!;
                    Navigator.pop(ctx);
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => KevTuneDetailPage(
                          browseId: track.albumId!,
                          titleHint: track.album,
                        ),
                      ),
                    );
                  },
                ),
              if ((player.currentTrack?.artistId ?? '').isNotEmpty)
                ListTile(
                  visualDensity: VisualDensity.compact,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.person_rounded,
                    color: Colors.white,
                  ),
                  title: const Text(
                    'Ir para o artista',
                    style: TextStyle(color: Colors.white),
                  ),
                  subtitle: Text(
                    player.currentTrack!.displayArtist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 12,
                    ),
                  ),
                  onTap: () {
                    final track = player.currentTrack!;
                    Navigator.pop(ctx);
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => KevTuneDetailPage(
                          browseId: track.artistId!,
                          titleHint: track.displayArtist,
                        ),
                      ),
                    );
                  },
                ),
              AppSpacing.height4,
              const Divider(color: Colors.white12, height: 1),
              AppSpacing.height4,
              ListTile(
                visualDensity: VisualDensity.compact,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.stop_circle_outlined, color: Colors.white70),
                title: const Text('Parar e limpar fila', style: TextStyle(color: Colors.white)),
                onTap: () {
                  Navigator.pop(ctx);
                  Navigator.pop(context);
                  player.stop();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final player = KevTunePlayerController();
    final padding = MediaQuery.paddingOf(context);
    final screenH = MediaQuery.sizeOf(context).height;

    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final track = player.currentTrack;
        if (track == null) return const SizedBox.shrink();

        final liked = player.isTrackLiked(track.videoId);
        final durMs = player.duration.inMilliseconds;
        final posMs = player.position.inMilliseconds.clamp(
          0,
          durMs > 0 ? durMs : 1,
        );
        final lyricPreview = player.firstLyricLine(track.videoId);
        final codec = player.audioCodec;
        final spec = player.audioSpecLabel;

        return PopScope(
          canPop: _panel == 0,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _panel != 0) {
              setState(() => _panel = 0);
            }
          },
          child: Material(
          color: const Color(0xFF0A0A0F),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 1) Heavily blurred full-screen ambient color wash derived from the cover
              if (track.art != null && track.art!.isNotEmpty)
                Positioned.fill(
                  child: ImageFiltered(
                    imageFilter: ImageFilter.blur(sigmaX: 85, sigmaY: 85),
                    child: KevTuneArt(
                      url: track.art,
                      borderRadius: BorderRadius.zero,
                    ),
                  ),
                ),
              // 2) Full-bleed sharp cover melting smoothly downward (cover mode)
              if (_panel == 0 && track.art != null && track.art!.isNotEmpty)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: screenH * 0.56,
                  child: ShaderMask(
                    shaderCallback: (rect) => const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: [0.0, 0.62, 1.0],
                      colors: [
                        Colors.white,
                        Colors.white,
                        Colors.transparent,
                      ],
                    ).createShader(rect),
                    blendMode: BlendMode.dstIn,
                    child: KevTuneArt(
                      url: track.art,
                      borderRadius: BorderRadius.zero,
                    ),
                  ),
                ),
              // 3) Subtle readability scrim
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0.0, 0.45, 1.0],
                      colors: [
                        Colors.black.withValues(alpha: _panel == 0 ? 0.16 : 0.45),
                        Colors.black.withValues(alpha: _panel == 0 ? 0.28 : 0.56),
                        Colors.black.withValues(alpha: _panel == 0 ? 0.52 : 0.72),
                      ],
                    ),
                  ),
                ),
              ),
              // 4) Foreground controls
              Padding(
                padding: EdgeInsets.fromLTRB(
                  AppSpacing.xl,
                  padding.top + 10,
                  AppSpacing.xl,
                  padding.bottom + AppSpacing.lg,
                ),
                child: Column(
                  children: [
                    // Minimal handle bar (tap to exit lyrics/queue back to cover)
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        if (_panel != 0) {
                          setState(() => _panel = 0);
                        } else {
                          Navigator.of(context).pop();
                        }
                      },
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 40,
                              height: 4,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.55),
                                borderRadius: AppRadius.borderFull,
                              ),
                            ),
                            if (_panel != 0) ...[
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.white.withValues(alpha: 0.14),
                                      borderRadius: AppRadius.borderFull,
                                      border: Border.all(
                                        color:
                                            Colors.white.withValues(alpha: 0.28),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(
                                          Icons.arrow_back_rounded,
                                          size: 16,
                                          color: Colors.white,
                                        ),
                                        const SizedBox(width: 6),
                                        Text(
                                          'Voltar para capa',
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    // Top region: spacer for full-bleed cover, or Lyrics/Queue panel
                    Expanded(
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 220),
                        child: switch (_panel) {
                          1 => _buildLyrics(player, track.videoId),
                          2 => _buildQueue(player),
                          _ => const SizedBox.expand(
                              key: ValueKey('panel_cover_bleed'),
                            ),
                        },
                      ),
                    ),
                    if (player.error != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          player.error!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.redAccent,
                            fontSize: 12,
                          ),
                        ),
                      )
                    else if (player.waitingMessage != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          children: [
                            const SizedBox(
                              width: 12,
                              height: 12,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                player.waitingMessage!,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: KevTuneColors.accent,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    // Title + artist on the left (tap returns from Lyrics/Queue to cover),
                    // circular glass Like & More on the right
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              if (_panel != 0) {
                                setState(() => _panel = 0);
                              }
                            },
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  track.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 22,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.3,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                // MeetTube behavior: tapping the artist in the
                                // player opens the artist page (over the player,
                                // back returns to it).
                                if ((track.artistId ?? '').isNotEmpty)
                                  GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () {
                                      Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) => KevTuneDetailPage(
                                            browseId: track.artistId!,
                                            titleHint: track.displayArtist,
                                          ),
                                        ),
                                      );
                                    },
                                    child: Text(
                                      track.displayArtist,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: Colors.white.withValues(alpha: 0.78),
                                        fontSize: 16,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  )
                                else
                                  Text(
                                    track.displayArtist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: Colors.white.withValues(alpha: 0.78),
                                      fontSize: 16,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        AppSpacing.width8,
                        ListenableBuilder(
                          listenable: KevTuneDownloadService(),
                          builder: (context, _) {
                            final dl = KevTuneDownloadService();
                            dl.ensureLoaded();
                            final vid = track.videoId;
                            final downloaded = dl.isDownloaded(vid);
                            final downloading = dl.isDownloading(vid);
                            if (downloading) {
                              return const SizedBox(
                                width: 42,
                                height: 42,
                                child: Center(
                                  child: SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              );
                            }
                            return _GlassIconCircle(
                              icon: downloaded
                                  ? Icons.download_done_rounded
                                  : Icons.download_rounded,
                              iconColor: downloaded
                                  ? KevTuneColors.accent
                                  : Colors.white,
                              onTap: () async {
                                if (vid == null || vid.isEmpty) return;
                                if (downloaded) {
                                  await dl.removeDownload(vid);
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context)
                                      ..clearSnackBars()
                                      ..showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            'Download de "${track.title}" removido.',
                                          ),
                                          behavior: SnackBarBehavior.floating,
                                        ),
                                      );
                                  }
                                } else {
                                  await dl.downloadTrack(track);
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context)
                                      ..clearSnackBars()
                                      ..showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            'Baixando "${track.title}"...',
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
                        AppSpacing.width8,
                        _GlassIconCircle(
                          icon: liked
                              ? Icons.favorite_rounded
                              : Icons.favorite_border_rounded,
                          iconColor: liked ? KevTuneColors.accent : Colors.white,
                          onTap: () async {
                            final ok = await player.toggleLike();
                            if (!ok && context.mounted && player.error != null) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text(player.error!)),
                              );
                            }
                          },
                        ),
                        AppSpacing.width8,
                        _GlassIconCircle(
                          icon: Icons.more_horiz_rounded,
                          onTap: () => _showMoreSheet(context, player),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    // Clickable 1-line live lyrics preview row (matching MeeTune)
                    if (_panel == 0)
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          setState(() => _panel = 1);
                          if (track.videoId != null) {
                            player.loadLyrics(track.videoId!);
                          }
                        },
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 14),
                          child: Row(
                            children: [
                              Expanded(
                                child: AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 240),
                                  transitionBuilder: (child, anim) =>
                                      FadeTransition(
                                    opacity: anim,
                                    child: SlideTransition(
                                      position: Tween<Offset>(
                                        begin: const Offset(0, 0.25),
                                        end: Offset.zero,
                                      ).animate(anim),
                                      child: child,
                                    ),
                                  ),
                                  child: Align(
                                    key: ValueKey(lyricPreview ?? 'empty'),
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      lyricPreview ?? 'Ver letra da música',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: Colors.white.withValues(
                                          alpha: lyricPreview != null
                                              ? 0.88
                                              : 0.45,
                                        ),
                                        fontSize: 15,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              Icon(
                                Icons.chevron_right_rounded,
                                color: Colors.white.withValues(alpha: 0.65),
                                size: 20,
                              ),
                            ],
                          ),
                        ),
                      ),
                    // Thin white MeeTune seekbar + elapsed / remaining (-3:12)
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 5,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 0,
                          pressedElevation: 0,
                        ),
                        overlayShape:
                            const RoundSliderOverlayShape(overlayRadius: 12),
                        activeTrackColor: Colors.white,
                        inactiveTrackColor: Colors.white.withValues(alpha: 0.24),
                        trackShape: const RoundedRectSliderTrackShape(),
                      ),
                      child: Slider(
                        min: 0,
                        max: (durMs > 0 ? durMs : 1).toDouble(),
                        value: posMs.toDouble(),
                        onChanged: durMs > 0
                            ? (v) => player.seekTo(
                                  Duration(milliseconds: v.round()),
                                )
                            : null,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            _format(player.position),
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.85),
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            _formatRemaining(player.position, player.duration),
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.85),
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    // Large clean pure-white transport controls
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        IconButton(
                          iconSize: 48,
                          onPressed: player.skipPrevious,
                          icon: const Icon(
                            Icons.fast_rewind_rounded,
                            color: Colors.white,
                          ),
                        ),
                        SizedBox(
                          width: 72,
                          height: 72,
                          child: player.isBuffering
                              ? const Center(
                                  child: CircularProgressIndicator(
                                    strokeWidth: 3,
                                    color: Colors.white,
                                  ),
                                )
                              : IconButton(
                                  iconSize: 64,
                                  padding: EdgeInsets.zero,
                                  onPressed: player.togglePlayPause,
                                  icon: Icon(
                                    player.isPlaying
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                    color: Colors.white,
                                  ),
                                ),
                        ),
                        IconButton(
                          iconSize: 48,
                          onPressed: player.skipNext,
                          icon: const Icon(
                            Icons.fast_forward_rounded,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                    // Dismiss chevron
                    IconButton(
                      onPressed: () {
                        if (_panel != 0) {
                          setState(() => _panel = 0);
                        } else {
                          Navigator.of(context).pop();
                        }
                      },
                      icon: Icon(
                        Icons.keyboard_arrow_down_rounded,
                        color: Colors.white.withValues(alpha: 0.55),
                        size: 28,
                      ),
                    ),
                    const SizedBox(height: 6),
                    // Live audio format pill (OPUS · 157 kbps · 48 kHz · Stereo)
                    if (codec != null || spec.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: ClipRRect(
                          borderRadius: AppRadius.borderFull,
                          child: BackdropFilter(
                            filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.22),
                                borderRadius: AppRadius.borderFull,
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.25),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.graphic_eq_rounded,
                                    size: 14,
                                    color: Color(0xFFFFD84D),
                                  ),
                                  if (codec != null) ...[
                                    const SizedBox(width: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        borderRadius: AppRadius.borderFull,
                                        border: Border.all(
                                          color: Colors.white
                                              .withValues(alpha: 0.35),
                                        ),
                                      ),
                                      child: Text(
                                        codec,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: 0.4,
                                        ),
                                      ),
                                    ),
                                  ],
                                  if (spec.isNotEmpty) ...[
                                    const SizedBox(width: 8),
                                    Text(
                                      spec,
                                      style: TextStyle(
                                        color: Colors.white.withValues(alpha: 0.85),
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    // 4 circular frosted-glass action buttons
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _GlassIconCircle(
                          size: 48,
                          icon: player.repeat == KevTuneRepeatMode.one
                              ? Icons.repeat_one_rounded
                              : Icons.all_inclusive_rounded,
                          active: player.repeat != KevTuneRepeatMode.off,
                          onTap: player.cycleRepeat,
                        ),
                        _GlassIconCircle(
                          size: 48,
                          icon: Icons.lyrics_rounded,
                          active: _panel == 1,
                          onTap: () {
                            setState(() => _panel = _panel == 1 ? 0 : 1);
                            if (track.videoId != null) {
                              player.loadLyrics(track.videoId!);
                            }
                          },
                        ),
                        _GlassIconCircle(
                          size: 48,
                          icon: Icons.shuffle_rounded,
                          active: player.shuffle,
                          onTap: player.toggleShuffle,
                        ),
                        _GlassIconCircle(
                          size: 48,
                          icon: Icons.queue_music_rounded,
                          active: _panel == 2,
                          onTap: () =>
                              setState(() => _panel = _panel == 2 ? 0 : 2),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        );
      },
    );
  }

  Widget _buildLyrics(KevTunePlayerController player, String? videoId) {
    if (player.isLoadingLyrics(videoId)) {
      return const Center(
        key: ValueKey('panel_lyrics_loading'),
        child: CircularProgressIndicator(color: Colors.white),
      );
    }
    final lyrics = player.lyricsFor(videoId);
    if (lyrics == null || !lyrics.available || (lyrics.text ?? '').isEmpty) {
      return const Center(
        key: ValueKey('panel_lyrics_empty'),
        child: Text(
          'Nenhuma letra disponível para esta música.',
          style: TextStyle(color: Colors.white70, fontSize: 15),
        ),
      );
    }
    if (lyrics.isSynced) {
      return _SyncedLyricsView(
        key: ValueKey('synced_${videoId ?? ""}'),
        lyrics: lyrics,
        player: player,
        videoId: videoId,
      );
    }
    return SingleChildScrollView(
      key: const ValueKey('panel_lyrics_text'),
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            lyrics.text!,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.w700,
              height: 1.55,
            ),
          ),
          if (lyrics.source != null && lyrics.source!.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.lg),
            Text(
              lyrics.source!,
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildQueue(KevTunePlayerController player) {
    final queue = player.queue;
    if (queue.isEmpty) {
      return const Center(
        key: ValueKey('panel_queue_empty'),
        child: Text(
          'Fila vazia',
          style: TextStyle(color: Colors.white70),
        ),
      );
    }
    return ListView.builder(
      key: const ValueKey('panel_queue'),
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      itemCount: queue.length,
      itemBuilder: (context, index) {
        final item = queue[index];
        final isCurrent = index == player.currentIndex;
        return ListTile(
          contentPadding: EdgeInsets.zero,
          onTap: () => player.playQueueIndex(index),
          leading: KevTuneArt(
            url: item.art,
            width: 48,
            height: 48,
            borderRadius: AppRadius.borderSm,
          ),
          title: Text(
            item.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: isCurrent ? const Color(0xFFFFD84D) : Colors.white,
              fontWeight: isCurrent ? FontWeight.w800 : FontWeight.w600,
            ),
          ),
          subtitle: Text(
            item.displayArtist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white60, fontSize: 12),
          ),
          trailing: isCurrent
              ? const Icon(Icons.graphic_eq_rounded, color: Color(0xFFFFD84D))
              : null,
        );
      },
    );
  }
}

class _SyncedLyricsView extends StatefulWidget {
  const _SyncedLyricsView({
    super.key,
    required this.lyrics,
    required this.player,
    required this.videoId,
  });

  final KevTuneLyrics lyrics;
  final KevTunePlayerController player;
  final String? videoId;

  @override
  State<_SyncedLyricsView> createState() => _SyncedLyricsViewState();
}

class _SyncedLyricsViewState extends State<_SyncedLyricsView> {
  final ScrollController _scrollController = ScrollController();
  final Map<int, GlobalKey> _lineKeys = {};
  int _lastActive = -1;
  DateTime _userScrolledAt = DateTime.fromMillisecondsSinceEpoch(0);

  GlobalKey _keyFor(int index) =>
      _lineKeys.putIfAbsent(index, () => GlobalKey());

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToActive(int index) {
    if (index < 0) return;
    if (DateTime.now().difference(_userScrolledAt).inSeconds < 3) return;
    final ctx = _lineKeys[index]?.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      alignment: 0.36,
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final active =
        widget.player.activeLyricIndex(widget.videoId, widget.player.position);
    if (active != _lastActive) {
      _lastActive = active;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToActive(active);
      });
    }

    final lines = widget.lyrics.syncedLines;
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n is ScrollStartNotification && n.dragDetails != null) {
          _userScrolledAt = DateTime.now();
        }
        return false;
      },
      child: ShaderMask(
        shaderCallback: (rect) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: [0.0, 0.1, 0.88, 1.0],
          colors: [
            Colors.transparent,
            Colors.white,
            Colors.white,
            Colors.transparent,
          ],
        ).createShader(rect),
        blendMode: BlendMode.dstIn,
        child: ListView.builder(
          controller: _scrollController,
          padding: const EdgeInsets.symmetric(vertical: 72),
          itemCount: lines.length + 1,
          itemBuilder: (context, index) {
            if (index == lines.length) {
              return Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xl),
                child: Text(
                  widget.lyrics.source ?? 'Sincronizada • LRCLIB',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.4),
                    fontSize: 12,
                  ),
                ),
              );
            }
            final line = lines[index];
            final isActive = index == active;
            final isPast = active >= 0 && index < active;

            return GestureDetector(
              key: _keyFor(index),
              behavior: HitTestBehavior.opaque,
              onTap: () {
                _userScrolledAt = DateTime.fromMillisecondsSinceEpoch(0);
                widget.player.seekTo(Duration(milliseconds: line.timeMs));
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  style: TextStyle(
                    color: isActive
                        ? Colors.white
                        : isPast
                            ? Colors.white.withValues(alpha: 0.34)
                            : Colors.white.withValues(alpha: 0.56),
                    fontSize: isActive ? 24 : 19,
                    fontWeight: isActive ? FontWeight.w800 : FontWeight.w600,
                    height: 1.32,
                    shadows: isActive
                        ? [
                            Shadow(
                              color: Colors.white.withValues(alpha: 0.35),
                              blurRadius: 16,
                            ),
                          ]
                        : null,
                  ),
                  child: Text(line.text),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _GlassIconCircle extends StatelessWidget {
  const _GlassIconCircle({
    required this.icon,
    required this.onTap,
    this.size = 40,
    this.iconColor = Colors.white,
    this.active = false,
  });

  final IconData icon;
  final VoidCallback onTap;
  final double size;
  final Color iconColor;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: ClipOval(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active
                  ? Colors.white.withValues(alpha: 0.28)
                  : Colors.white.withValues(alpha: 0.1),
              border: Border.all(
                color: Colors.white.withValues(alpha: active ? 0.55 : 0.3),
                width: 1,
              ),
            ),
            child: Icon(icon, size: size * 0.48, color: iconColor),
          ),
        ),
      ),
    );
  }
}
