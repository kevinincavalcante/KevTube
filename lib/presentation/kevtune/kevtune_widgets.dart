import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/settings/settings_bloc.dart';
import 'package:fluxtube/core/app_mode.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/kev_theme.dart';
import 'package:fluxtube/core/player/kevtune_player_controller.dart';
import 'package:fluxtube/core/services/futo_account_sync_service.dart';
import 'package:fluxtube/core/services/kevtune_download_service.dart';
import 'package:fluxtube/domain/kevtune/kevtune_models.dart';
import 'package:fluxtube/infrastructure/kevtune/kevtune_channel.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_detail_page.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_full_player.dart';
import 'package:fluxtube/presentation/watch/widgets/redesigned/save_options_sheet.dart';

/// Shared accent palette for the KEVTUNE music experience.
abstract final class KevTuneColors {
  static const Color accent = Color(0xFFFF3B6B);
  static const Color accentSecondary = Color(0xFF9B5CFF);
}

/// Interactive frosted pill displaying the KEVTUNE icon & wordmark; tapping
/// switches smoothly back to KEVTUBE video mode.
class KevTuneBrandPill extends StatelessWidget {
  const KevTuneBrandPill({super.key, this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Tooltip(
      message: 'Voltar para KEVTUBE (vídeos)',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: AppRadius.borderFull,
          onTap: () {
            HapticFeedback.lightImpact();
            if (onTap != null) {
              onTap!();
            } else {
              toggleAppMode();
            }
          },
          child: Container(
            padding: const EdgeInsets.fromLTRB(4, 4, 12, 4),
            decoration: BoxDecoration(
              color: isDark
                  ? KevTheme.surface.withValues(alpha: 0.86)
                  : Colors.white.withValues(alpha: 0.90),
              borderRadius: AppRadius.borderFull,
              border: Border.all(
                color: isDark
                    ? KevTheme.hairline
                    : Colors.black.withValues(alpha: 0.09),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: KevTheme.musicBrandGradient,
                  ),
                  child: const Icon(
                    Icons.graphic_eq_rounded,
                    size: 16,
                    color: Colors.white,
                  ),
                ),
                AppSpacing.width8,
                Text(
                  'KEVTUNE',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: isDark ? KevTheme.textPrimary : Colors.black,
                        fontWeight: FontWeight.w800,
                        fontSize: 15.5,
                        letterSpacing: 0.1,
                      ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class KevTuneArt extends StatelessWidget {
  const KevTuneArt({
    super.key,
    required this.url,
    this.width,
    this.height,
    this.round = false,
    this.borderRadius = AppRadius.borderMd,
    this.icon = Icons.music_note_rounded,
    this.alignment = Alignment.center,
    this.fit = BoxFit.cover,
  });

  final String? url;
  final double? width;
  final double? height;
  final bool round;
  final BorderRadius borderRadius;
  final IconData icon;
  final Alignment alignment;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final placeholder = Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        shape: round ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: round ? null : borderRadius,
      ),
      child: Icon(
        icon,
        color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
        size: (width ?? 48) * 0.4,
      ),
    );

    if (url == null || url!.isEmpty) return placeholder;

    final rawUrl = url!;
    final isLocalFile = rawUrl.startsWith('/') || rawUrl.startsWith('file://');
    final image = isLocalFile
        ? Image.file(
            File(rawUrl.replaceFirst(RegExp(r'^file://'), '')),
            width: width,
            height: height,
            fit: fit,
            alignment: alignment,
            errorBuilder: (_, __, ___) => placeholder,
          )
        : CachedNetworkImage(
            imageUrl: rawUrl,
            width: width,
            height: height,
            fit: fit,
            alignment: alignment,
            placeholder: (_, __) => placeholder,
            errorWidget: (_, __, ___) => placeholder,
          );

    if (round) {
      return ClipOval(child: image);
    }
    return ClipRRect(borderRadius: borderRadius, child: image);
  }
}

/// True when [browseId] points to a user-owned removable YouTube playlist
/// (excludes albums, artists, Watch Later, and Liked Music).
bool isDeletableKevTunePlaylist(String? browseId) {
  if (browseId == null || !browseId.startsWith('VL')) return false;
  final clean = browseId.substring(2).trim();
  if (clean.length < 5) return false;
  if (clean == 'WL' || clean == 'LL' || clean == 'LM') return false;
  // Exclude YouTube auto-generated / system lists (artist top songs, mixes,
  // albums, uploads, favorites, episodes) — only user playlists can be deleted.
  if (clean.startsWith('OLAK5uy_') ||
      clean.startsWith('RD') ||
      clean.startsWith('UU') ||
      clean.startsWith('FL') ||
      clean.startsWith('SE') ||
      clean.startsWith('MP')) {
    return false;
  }
  return true;
}

/// Opens KevTube's existing [SaveOptionsSheet] so the user can choose which
/// playlist to add [item] to (or create a brand-new playlist).
Future<void> addKevTuneTrackToPlaylist(
  BuildContext context,
  KevTuneItem item,
) async {
  final vid = item.videoId;
  if (vid == null || vid.isEmpty) return;

  final loggedIn = await FutoAccountSyncService.instance.isLoggedIn();
  if (!context.mounted) return;
  if (!loggedIn) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        const SnackBar(
          content: Text('Entre com sua conta YouTube para usar playlists.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    return;
  }

  final ytService = context.read<SettingsBloc>().state.ytService;
  final target = await SaveOptionsSheet.show(
    context,
    videoId: vid,
    videoTitle: item.title,
    ytService: ytService,
    hideVideoDefaults: true,
  );
  if (target == null || !context.mounted) return;

  String? toast;
  switch (target.kind) {
    case SaveTargetKind.watchLater:
      final ok = await FutoAccountSyncService.instance.syncSaveToPlaylist(
        videoId: vid,
        playlistId: 'WL',
        add: true,
        ytService: ytService,
      );
      toast = ok ? 'Adicionada em Assistir mais tarde' : 'Falha ao salvar';
    case SaveTargetKind.accountPlaylist:
      if (target.playlistId != null) {
        final ok = await FutoAccountSyncService.instance.syncSaveToPlaylist(
          videoId: vid,
          playlistId: target.playlistId!,
          add: true,
          ytService: ytService,
        );
        toast = ok
            ? 'Adicionada em "${target.playlistTitle ?? "playlist"}"'
            : 'Falha ao adicionar à playlist';
      }
    case SaveTargetKind.createdPlaylist:
      toast = 'Playlist "${target.playlistTitle ?? ""}" criada com a música!';
    case SaveTargetKind.deviceOnly:
      toast = 'Escolha uma playlist da conta para salvar músicas no KEVTUNE.';
  }

  if (toast != null && context.mounted) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(toast),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }
}

/// Asks for confirmation and deletes a user-owned playlist using KevTube's
/// [FutoAccountSyncService.deleteUserPlaylist] (falling back to
/// [KevTuneChannel.deletePlaylist] when only Web cookies are active).
Future<bool> confirmAndDeleteKevTunePlaylist(
  BuildContext context, {
  required String browseId,
  required String title,
}) async {
  final cleanId = browseId.replaceFirst(RegExp(r'^VL'), '').trim();
  if (!isDeletableKevTunePlaylist('VL$cleanId')) return false;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: const Color(0xFF1A1A22),
      shape: const RoundedRectangleBorder(borderRadius: AppRadius.borderLg),
      title: const Text(
        'Excluir playlist?',
        style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
      ),
      content: Text(
        'Tem certeza que deseja excluir "$title"? Essa ação remove a playlist da sua conta.',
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
          child: const Text('Excluir'),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return false;

  final ytService = context.read<SettingsBloc>().state.ytService;
  var ok = await FutoAccountSyncService.instance.deleteUserPlaylist(
    playlistId: cleanId,
    ytService: ytService,
  );
  if (!ok) {
    try {
      ok = await KevTuneChannel.deletePlaylist(cleanId);
    } catch (_) {
      ok = false;
    }
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? 'Playlist "$title" excluída.'
                : 'Não foi possível excluir esta playlist.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }
  return ok;
}

/// Opens a song in the audio player or pushes a detail page for an album,
/// artist, playlist, or mood category.
Future<void> openKevTuneItem(
  BuildContext context,
  KevTuneItem item, {
  List<KevTuneItem>? queueContext,
  bool openPlayerOnSong = false,
  VoidCallback? onLibraryChanged,
}) async {
  if (item.isPlayable) {
    KevTunePlayerController().playItem(item, queueContext: queueContext);
    if (openPlayerOnSong) {
      KevTuneFullPlayer.show(context);
    }
    return;
  }
  if (item.browseId != null && item.browseId!.isNotEmpty) {
    final deleted = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => KevTuneDetailPage(
          browseId: item.browseId!,
          params: item.params,
          titleHint: item.title,
          artHint: item.art,
        ),
      ),
    );
    if (deleted == true) onLibraryChanged?.call();
  }
}

void showKevTuneSongMenu(
  BuildContext context,
  KevTuneItem item, {
  List<KevTuneItem>? queueContext,
  VoidCallback? onRemoveFromPlaylist,
}) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: const Color(0xFF16161C),
    shape: const RoundedRectangleBorder(borderRadius: AppRadius.topXl),
    builder: (ctx) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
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
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                subtitle: Text(
                  item.displayArtist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white60),
                ),
              ),
              const Divider(color: Colors.white12, height: 12),
              if (item.isPlayable) ...[
                ListTile(
                  leading: const Icon(Icons.play_arrow_rounded, color: Colors.white),
                  title: const Text('Tocar agora', style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(ctx);
                    openKevTuneItem(context, item, queueContext: queueContext);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.open_in_full_rounded, color: Colors.white),
                  title: const Text('Abrir player', style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(ctx);
                    openKevTuneItem(
                      context,
                      item,
                      queueContext: queueContext,
                      openPlayerOnSong: true,
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.playlist_add_rounded, color: Colors.white),
                  title: const Text('Adicionar à playlist', style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(ctx);
                    addKevTuneTrackToPlaylist(context, item);
                  },
                ),
                ListTile(
                  leading: Icon(
                    KevTuneDownloadService().isDownloaded(item.videoId)
                        ? Icons.delete_outline_rounded
                        : Icons.download_rounded,
                    color: KevTuneDownloadService().isDownloaded(item.videoId)
                        ? Colors.redAccent
                        : Colors.white,
                  ),
                  title: Text(
                    KevTuneDownloadService().isDownloaded(item.videoId)
                        ? 'Remover download'
                        : (KevTuneDownloadService().isDownloading(item.videoId)
                            ? 'Baixando...'
                            : 'Baixar música'),
                    style: TextStyle(
                      color: KevTuneDownloadService().isDownloaded(item.videoId)
                          ? Colors.redAccent
                          : Colors.white,
                    ),
                  ),
                  onTap: () async {
                    final vid = item.videoId!;
                    final dl = KevTuneDownloadService();
                    Navigator.pop(ctx);
                    if (dl.isDownloaded(vid)) {
                      await dl.removeDownload(vid);
                      if (context.mounted) {
                        ScaffoldMessenger.of(context)
                          ..clearSnackBars()
                          ..showSnackBar(
                            SnackBar(
                              content: Text('Download de "${item.title}" removido.'),
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                      }
                    } else if (!dl.isDownloading(vid)) {
                      await dl.downloadTrack(item);
                      if (context.mounted) {
                        ScaffoldMessenger.of(context)
                          ..clearSnackBars()
                          ..showSnackBar(
                            SnackBar(
                              content: Text('Baixando "${item.title}"...'),
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                      }
                    }
                  },
                ),
              ],
              if (onRemoveFromPlaylist != null)
                ListTile(
                  leading: const Icon(Icons.playlist_remove_rounded, color: Colors.redAccent),
                  title: const Text(
                    'Remover desta playlist',
                    style: TextStyle(color: Colors.redAccent),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    onRemoveFromPlaylist();
                  },
                ),
              if (item.albumId != null && item.albumId!.isNotEmpty)
                ListTile(
                  leading: const Icon(Icons.album_rounded, color: Colors.white),
                  title: Text(
                    'Ir para o álbum${item.album != null ? ': ${item.album}' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => KevTuneDetailPage(
                          browseId: item.albumId!,
                          titleHint: item.album,
                        ),
                      ),
                    );
                  },
                ),
              if (item.artistId != null && item.artistId!.isNotEmpty)
                ListTile(
                  leading: const Icon(Icons.person_rounded, color: Colors.white),
                  title: const Text('Ver artista', style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(ctx);
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => KevTuneDetailPage(
                          browseId: item.artistId!,
                          titleHint: item.artist,
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
      );
    },
  );
}

class KevTuneSongTile extends StatelessWidget {
  const KevTuneSongTile({
    super.key,
    required this.item,
    this.queueContext,
    this.showTrackNumber = false,
    this.onTap,
    this.onRemoveFromPlaylist,
  });

  final KevTuneItem item;
  final List<KevTuneItem>? queueContext;
  final bool showTrackNumber;
  final VoidCallback? onTap;
  final VoidCallback? onRemoveFromPlaylist;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final player = KevTunePlayerController();
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final isActive = item.videoId != null &&
            player.currentTrack?.videoId == item.videoId;
        return InkWell(
          onTap: onTap ??
              () => openKevTuneItem(
                    context,
                    item,
                    queueContext: queueContext,
                  ),
          borderRadius: AppRadius.borderMd,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 6, 4, 6),
            child: Row(
              children: [
                if (showTrackNumber && item.number > 0) ...[
                  SizedBox(
                    width: 24,
                    child: Text(
                      '${item.number}',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: isActive
                            ? KevTuneColors.accent
                            : scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  AppSpacing.width12,
                ] else ...[
                  Stack(
                    alignment: Alignment.center,
                    children: [
                      KevTuneArt(
                        url: item.art,
                        width: 52,
                        height: 52,
                        borderRadius: const BorderRadius.all(Radius.circular(10)),
                      ),
                      if (isActive)
                        Container(
                          width: 52,
                          height: 52,
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.48),
                            borderRadius:
                                const BorderRadius.all(Radius.circular(10)),
                          ),
                          child: Icon(
                            player.isPlaying
                                ? Icons.graphic_eq_rounded
                                : Icons.play_arrow_rounded,
                            color: Colors.white,
                            size: 24,
                          ),
                        ),
                    ],
                  ),
                  AppSpacing.width12,
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          if (item.explicit) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 1,
                              ),
                              margin: const EdgeInsets.only(right: 5),
                              decoration: BoxDecoration(
                                color: scheme.onSurfaceVariant
                                    .withValues(alpha: 0.25),
                                borderRadius: BorderRadius.circular(3),
                              ),
                              child: const Text(
                                'E',
                                style: TextStyle(
                                  fontSize: 9,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                          Expanded(
                            child: Text(
                              item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: isActive
                                    ? KevTuneColors.accent
                                    : scheme.onSurface,
                                fontWeight: FontWeight.w700,
                                fontSize: 15,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        item.subtitle ?? item.displayArtist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
                if (item.duration != null && item.duration!.isNotEmpty) ...[
                  AppSpacing.width8,
                  Text(
                    item.duration!,
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ],
                IconButton(
                  iconSize: 20,
                  visualDensity: VisualDensity.compact,
                  onPressed: () => showKevTuneSongMenu(
                    context,
                    item,
                    queueContext: queueContext,
                    onRemoveFromPlaylist: onRemoveFromPlaylist,
                  ),
                  icon: Icon(
                    Icons.more_vert_rounded,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class KevTuneShelfView extends StatelessWidget {
  const KevTuneShelfView({
    super.key,
    required this.shelf,
    this.isFirstLead = false,
    this.forceVerticalList = false,
    this.allowPlaylistDelete = false,
    this.onLibraryChanged,
  });

  final KevTuneShelf shelf;
  final bool isFirstLead;
  final bool forceVerticalList;
  final bool allowPlaylistDelete;
  final VoidCallback? onLibraryChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (shelf.items.isEmpty && !shelf.isDescription) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (shelf.title != null && shelf.title!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.xl + 4,
              AppSpacing.lg,
              AppSpacing.md,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (shelf.strapline != null &&
                          shelf.strapline!.isNotEmpty)
                        Text(
                          shelf.strapline!.toUpperCase(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.7,
                          ),
                        ),
                      Text(
                        shelf.title!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w800,
                              fontSize: 21,
                              letterSpacing: -0.4,
                            ),
                      ),
                    ],
                  ),
                ),
                if (shelf.moreBrowseId != null &&
                    shelf.moreBrowseId!.isNotEmpty)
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
          )
        else
          const SizedBox(height: AppSpacing.md),
        if (shelf.isDescription)
          _ExpandableBioCard(text: shelf.description!)
        else if (shelf.top)
          _buildTopResult(context)
        else if (forceVerticalList)
          Column(
            children: [
              for (final item in shelf.items)
                KevTuneSongTile(
                  item: item,
                  queueContext: shelf.items,
                ),
            ],
          )
        else if (shelf.allMoods)
          _buildStackedMoodCarousel(context)
        else if (shelf.allSongs)
          _buildQuickPicksColumns(context)
        else if (isFirstLead)
          _buildBigLeadCarousel(context)
        else if (shelf.hasWideItems)
          _buildWideVideoCarousel(context)
        else
          _buildCardCarousel(context),
      ],
    );
  }

  Widget _buildTopResult(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final top = shelf.items.first;
    final rest = shelf.items.skip(1).toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: InkWell(
            onTap: () => openKevTuneItem(
              context,
              top,
              queueContext: shelf.items,
            ),
            borderRadius: AppRadius.borderXl,
            child: Container(
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.07),
                borderRadius: AppRadius.borderXl,
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.14),
                ),
              ),
              child: Row(
                children: [
                  KevTuneArt(
                    url: top.art,
                    width: 84,
                    height: 84,
                    round: top.round,
                    borderRadius: AppRadius.borderMd,
                  ),
                  AppSpacing.width12,
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          top.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        if (top.subtitle != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            top.subtitle!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: scheme.onSurfaceVariant,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (top.isPlayable)
                    IconButton.filled(
                      onPressed: () => openKevTuneItem(
                        context,
                        top,
                        queueContext: shelf.items,
                      ),
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black,
                      ),
                      icon: const Icon(Icons.play_arrow_rounded),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (rest.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.sm),
          for (final item in rest)
            KevTuneSongTile(item: item, queueContext: shelf.items),
        ],
      ],
    );
  }

  /// MeeTune-style big lead cards (`meetune_card_big.xml`: 236×310, 18dp corner,
  /// thin glass border, heavy bottom scrim, 20sp bold title).
  Widget _buildBigLeadCarousel(BuildContext context) {
    return SizedBox(
      height: 310,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
        itemCount: shelf.items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 14),
        itemBuilder: (context, index) {
          final item = shelf.items[index];
          return GestureDetector(
            onTap: () => openKevTuneItem(context, item, queueContext: shelf.items),
            child: Container(
              width: 236,
              decoration: BoxDecoration(
                borderRadius: const BorderRadius.all(Radius.circular(18)),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.14),
                  width: 1,
                ),
              ),
              child: ClipRRect(
                borderRadius: const BorderRadius.all(Radius.circular(17)),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    KevTuneArt(
                      url: item.art,
                      width: 236,
                      height: 310,
                      borderRadius: BorderRadius.zero,
                    ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          stops: const [0.38, 1.0],
                          colors: [
                            Colors.transparent,
                            Colors.black.withValues(alpha: 0.88),
                          ],
                        ),
                      ),
                    ),
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 16,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              fontSize: 20,
                              height: 1.15,
                            ),
                          ),
                          if (item.subtitle != null &&
                              item.subtitle!.isNotEmpty) ...[
                            const SizedBox(height: 3),
                            Text(
                              item.subtitle!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.85),
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// Wide 16:9 carousel for music videos and live performances (MeeTube-style).
  Widget _buildWideVideoCarousel(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 194,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
        itemCount: shelf.items.length,
        separatorBuilder: (_, __) => const SizedBox(width: AppSpacing.md),
        itemBuilder: (context, index) {
          final item = shelf.items[index];
          return GestureDetector(
            onTap: () => openKevTuneItem(
              context,
              item,
              queueContext: shelf.items,
              onLibraryChanged: onLibraryChanged,
            ),
            child: SizedBox(
              width: 228,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Stack(
                    children: [
                      KevTuneArt(
                        url: item.art,
                        width: 228,
                        height: 128,
                        borderRadius:
                            const BorderRadius.all(Radius.circular(14)),
                        icon: Icons.play_circle_outline_rounded,
                      ),
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius:
                                const BorderRadius.all(Radius.circular(14)),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.12),
                            ),
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              stops: const [0.55, 1.0],
                              colors: [
                                Colors.transparent,
                                Colors.black.withValues(alpha: 0.55),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (item.isPlayable)
                        Positioned(
                          right: 8,
                          bottom: 8,
                          child: Container(
                            width: 30,
                            height: 30,
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.65),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.25),
                              ),
                            ),
                            child: const Icon(
                              Icons.play_arrow_rounded,
                              color: Colors.white,
                              size: 18,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      height: 1.2,
                    ),
                  ),
                  if (item.subtitle != null && item.subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      item.subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildCardCarousel(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 208,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
        itemCount: shelf.items.length,
        separatorBuilder: (_, __) => const SizedBox(width: AppSpacing.md),
        itemBuilder: (context, index) {
          final item = shelf.items[index];
          return GestureDetector(
            onTap: () => openKevTuneItem(
              context,
              item,
              queueContext: shelf.items,
              onLibraryChanged: onLibraryChanged,
            ),
            onLongPress: (allowPlaylistDelete &&
                    isDeletableKevTunePlaylist(item.browseId))
                ? () async {
                    final ok = await confirmAndDeleteKevTunePlaylist(
                      context,
                      browseId: item.browseId!,
                      title: item.title,
                    );
                    if (ok) onLibraryChanged?.call();
                  }
                : null,
            child: SizedBox(
              width: 152,
              child: Column(
                crossAxisAlignment: item.round
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.start,
                children: [
                  Stack(
                    children: [
                      KevTuneArt(
                        url: item.art,
                        width: 152,
                        height: 152,
                        round: item.round,
                        borderRadius: AppRadius.borderLg,
                      ),
                      if (allowPlaylistDelete &&
                          isDeletableKevTunePlaylist(item.browseId))
                        Positioned(
                          top: 6,
                          right: 6,
                          child: Material(
                            color: Colors.black.withValues(alpha: 0.62),
                            shape: const CircleBorder(),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: () async {
                                final ok =
                                    await confirmAndDeleteKevTunePlaylist(
                                  context,
                                  browseId: item.browseId!,
                                  title: item.title,
                                );
                                if (ok) onLibraryChanged?.call();
                              },
                              child: const Padding(
                                padding: EdgeInsets.all(6),
                                child: Icon(
                                  Icons.delete_outline_rounded,
                                  size: 16,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: item.round ? TextAlign.center : TextAlign.start,
                    style: TextStyle(
                      color: scheme.onSurface,
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                    ),
                  ),
                  if (item.subtitle != null && item.subtitle!.isNotEmpty)
                    Text(
                      item.subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign:
                          item.round ? TextAlign.center : TextAlign.start,
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildQuickPicksColumns(BuildContext context) {
    const perCol = 4;
    final colCount = (shelf.items.length / perCol).ceil();
    final colWidth = (MediaQuery.sizeOf(context).width - 42).clamp(270.0, 360.0);

    return SizedBox(
      height: 262,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.only(right: AppSpacing.md),
        itemCount: colCount,
        itemBuilder: (context, colIdx) {
          final start = colIdx * perCol;
          final end = (start + perCol).clamp(0, shelf.items.length);
          final chunk = shelf.items.sublist(start, end);
          return SizedBox(
            width: colWidth,
            child: Column(
              children: [
                for (final item in chunk)
                  KevTuneSongTile(item: item, queueContext: shelf.items),
              ],
            ),
          );
        },
      ),
    );
  }

  /// MeeTune-style 3D stacked card deck (`meetune_mood.xml`): two dimmer,
  /// narrower cards peek behind the front 20dp glass card.
  Widget _buildStackedMoodCarousel(BuildContext context) {
    return SizedBox(
      height: 126,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
        itemCount: shelf.items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (context, index) {
          final item = shelf.items[index];
          final baseColor = item.color != 0
              ? Color(item.color | 0xFF000000)
              : KevTuneColors.accentSecondary;
          return GestureDetector(
            onTap: () => openKevTuneItem(context, item),
            child: SizedBox(
              width: 178,
              height: 122,
              child: Stack(
                children: [
                  // Back card 2
                  Positioned(
                    left: 18,
                    right: 18,
                    top: 0,
                    height: 108,
                    child: Container(
                      decoration: BoxDecoration(
                        color: baseColor.withValues(alpha: 0.28),
                        borderRadius:
                            const BorderRadius.all(Radius.circular(16)),
                      ),
                    ),
                  ),
                  // Back card 1
                  Positioned(
                    left: 9,
                    right: 9,
                    top: 6,
                    height: 108,
                    child: Container(
                      decoration: BoxDecoration(
                        color: baseColor.withValues(alpha: 0.45),
                        borderRadius:
                            const BorderRadius.all(Radius.circular(18)),
                      ),
                    ),
                  ),
                  // Front glass card
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 12,
                    height: 110,
                    child: Container(
                      decoration: BoxDecoration(
                        borderRadius:
                            const BorderRadius.all(Radius.circular(20)),
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            baseColor.withValues(alpha: 0.72),
                            Color.lerp(baseColor, Colors.black, 0.58)!,
                          ],
                        ),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.22),
                          width: 1,
                        ),
                      ),
                      child: Stack(
                        children: [
                          Positioned(
                            right: -18,
                            top: -18,
                            child: Container(
                              width: 84,
                              height: 84,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: Colors.white.withValues(alpha: 0.12),
                              ),
                            ),
                          ),
                          Positioned(
                            left: 14,
                            right: 14,
                            bottom: 14,
                            child: Text(
                              item.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w800,
                                fontSize: 16.5,
                                height: 1.15,
                                shadows: [
                                  Shadow(
                                    color: Color(0x66000000),
                                    blurRadius: 8,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Floating Liquid Glass mini player shown above the bottom navigation dock.
class KevTuneMiniPlayer extends StatelessWidget {
  const KevTuneMiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    final player = KevTunePlayerController();
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final track = player.currentTrack;
        if (track == null) return const SizedBox.shrink();

        final progress = player.duration.inMilliseconds > 0
            ? (player.position.inMilliseconds /
                    player.duration.inMilliseconds)
                .clamp(0.0, 1.0)
            : 0.0;

        return RepaintBoundary(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: GestureDetector(
              onTap: () => KevTuneFullPlayer.show(context),
              child: Container(
                height: 60,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: isDark
                      ? KevTheme.surface.withValues(alpha: 0.94)
                      : Colors.white.withValues(alpha: 0.94),
                  borderRadius: AppRadius.borderFull,
                  border: Border.all(
                    color: isDark
                        ? KevTheme.hairline
                        : Colors.black.withValues(alpha: 0.09),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: isDark ? 0.38 : 0.12,
                      ),
                      blurRadius: 18,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Column(
                  children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(10, 0, 6, 0),
                        child: Row(
                          children: [
                            KevTuneArt(
                              url: track.art,
                              width: 42,
                              height: 42,
                              round: true,
                            ),
                            AppSpacing.width12,
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    track.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: isDark ? KevTheme.textPrimary : Colors.black,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                  Text(
                                    track.displayArtist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: isDark
                                          ? KevTheme.textSecondary
                                          : Colors.black54,
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (player.isBuffering)
                              const Padding(
                                padding: EdgeInsets.all(10),
                                child: SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                ),
                              )
                            else
                              IconButton(
                                onPressed: player.togglePlayPause,
                                icon: Icon(
                                  player.isPlaying
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                  color: isDark ? Colors.white : Colors.black,
                                ),
                              ),
                            IconButton(
                              onPressed: player.skipNext,
                              icon: Icon(
                                Icons.skip_next_rounded,
                                color: isDark ? Colors.white : Colors.black,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    ClipRRect(
                      borderRadius: const BorderRadius.vertical(
                        bottom: Radius.circular(999),
                      ),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 2.2,
                        backgroundColor: Colors.transparent,
                        valueColor: AlwaysStoppedAnimation(
                          isDark ? KevTheme.musicAccent : Colors.black,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Expandable biography card for artist pages (`Sobre` / `musicDescriptionShelfRenderer`).
class _ExpandableBioCard extends StatefulWidget {
  const _ExpandableBioCard({required this.text});

  final String text;

  @override
  State<_ExpandableBioCard> createState() => _ExpandableBioCardState();
}

class _ExpandableBioCardState extends State<_ExpandableBioCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;
    final isLong = widget.text.length > 220;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      child: Material(
        color: isDark
            ? Colors.white.withValues(alpha: 0.05)
            : scheme.surfaceContainerLow,
        borderRadius: const BorderRadius.all(Radius.circular(18)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: isLong ? () => setState(() => _expanded = !_expanded) : null,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppSpacing.lg),
            decoration: BoxDecoration(
              borderRadius: const BorderRadius.all(Radius.circular(18)),
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.09)
                    : Colors.black.withValues(alpha: 0.06),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.text.trim(),
                  maxLines: _expanded ? null : 5,
                  overflow: _expanded ? null : TextOverflow.ellipsis,
                  style: TextStyle(
                    color: scheme.onSurface.withValues(alpha: 0.88),
                    fontSize: 13.8,
                    height: 1.48,
                  ),
                ),
                if (isLong) ...[
                  const SizedBox(height: 10),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _expanded ? 'Ver menos' : 'Ler mais',
                        style: const TextStyle(
                          color: KevTuneColors.accent,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        _expanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        size: 18,
                        color: KevTuneColors.accent,
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
