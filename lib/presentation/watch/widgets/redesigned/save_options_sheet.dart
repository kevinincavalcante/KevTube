import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:fluxtube/core/colors.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/services/futo_account_sync_service.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:fluxtube/widgets/thumbnail_image.dart';

/// What the user picked in the Save sheet. The watch screen owns the local
/// SavedBloc state; the sheet only decides the destination.
enum SaveTargetKind {
  watchLater,
  deviceOnly,
  accountPlaylist,
  createdPlaylist,
}

class SaveTarget {
  const SaveTarget(
    this.kind, {
    this.playlistId,
    this.playlistTitle,
  });

  final SaveTargetKind kind;
  final String? playlistId;
  final String? playlistTitle;
}

/// Bottom sheet shown when a signed-in user taps Save. Until now the tap
/// went straight to the local SavedBloc + YouTube "Watch Later" (WL);
/// this surfaces the account's own playlists and lets the user choose.
class SaveOptionsSheet extends StatefulWidget {
  const SaveOptionsSheet({
    super.key,
    required this.screenContext,
    required this.videoId,
    required this.videoTitle,
    required this.ytService,
    this.hideVideoDefaults = false,
  });

  /// Screen-level context: stays alive after the sheet is popped, so the
  /// create-playlist dialog and snackbars must use this one.
  final BuildContext screenContext;
  final String videoId;
  final String videoTitle;
  final String ytService;

  /// When true (e.g. KEVTUNE music mode), hides Watch Later (`WL`), Liked
  /// Videos (`LL`), and device-only video saves.
  final bool hideVideoDefaults;

  static Future<SaveTarget?> show(
    BuildContext context, {
    required String videoId,
    required String videoTitle,
    required String ytService,
    bool hideVideoDefaults = false,
  }) {
    return showModalBottomSheet<SaveTarget>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: AppColors.scrim,
      builder: (_) => SaveOptionsSheet(
        screenContext: context,
        videoId: videoId,
        videoTitle: videoTitle,
        ytService: ytService,
        hideVideoDefaults: hideVideoDefaults,
      ),
    );
  }

  @override
  State<SaveOptionsSheet> createState() => _SaveOptionsSheetState();
}

class _SaveOptionsSheetState extends State<SaveOptionsSheet> {
  List<FutoPlaylistSummary> _playlists = const [];
  bool _loading = true;
  bool _creating = false;

  @override
  void initState() {
    super.initState();
    _loadPlaylists();
  }

  Future<void> _loadPlaylists() async {
    final items = await FutoAccountSyncService.instance.loadUserPlaylists(
      ytService: widget.ytService,
    );
    if (!mounted) return;
    final filtered = widget.hideVideoDefaults
        ? items.where((p) {
            final cleanId =
                p.id.replaceFirst(RegExp(r'^VL'), '').trim().toUpperCase();
            if (cleanId == 'WL' || cleanId == 'LL') return false;
            final title = p.title.trim().toLowerCase();
            return title != 'watch later' &&
                title != 'assistir mais tarde' &&
                title != 'liked videos' &&
                title != 'vídeos com gostei' &&
                title != 'videos com gostei' &&
                title != 'vídeos marcados com gostei';
          }).toList()
        : items;
    setState(() {
      _playlists = filtered;
      _loading = false;
    });
  }

  void _pick(SaveTarget target) => Navigator.pop(context, target);

  Future<void> _createPlaylist() async {
    final locals = S.of(widget.screenContext);
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: widget.screenContext,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(locals.newPlaylist),
          content: TextField(
            autofocus: true,
            controller: controller,
            decoration: InputDecoration(hintText: locals.playlistNameHint),
            onSubmitted: (value) =>
                Navigator.pop(dialogContext, value.trim()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(locals.cancel),
            ),
            TextButton(
              onPressed: () =>
                  Navigator.pop(dialogContext, controller.text.trim()),
              child: Text(locals.createAction),
            ),
          ],
        );
      },
    );
    controller.dispose();
    if (name == null || name.isEmpty || !mounted) return;

    setState(() => _creating = true);
    // createPlaylist already accepts the first videoId, so no second
    // edit_playlist call is needed for a brand new list.
    final id = await FutoAccountSyncService.instance.createUserPlaylist(
      title: name,
      ytService: widget.ytService,
      videoId: widget.videoId,
    );
    if (!mounted) return;
    setState(() => _creating = false);
    if (id == null) {
      final screenContext = widget.screenContext;
      if (screenContext.mounted) {
        _toast(S.of(screenContext).unknownError);
      }
      return;
    }
    _pick(SaveTarget(
      SaveTargetKind.createdPlaylist,
      playlistId: id,
      playlistTitle: name,
    ));
  }

  void _toast(String message) {
    final context = widget.screenContext;
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final locals = S.of(context);
    final colors = theme.colorScheme;

    return Container(
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceDark : AppColors.surface,
        borderRadius: AppRadius.topXl,
      ),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _DragHandle(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
              child: Row(
                children: [
                  Icon(
                    CupertinoIcons.bookmark,
                    size: AppIconSize.md,
                    color: isDark
                        ? AppColors.onSurfaceDark
                        : AppColors.onSurface,
                  ),
                  AppSpacing.width12,
                  Expanded(
                    child: Text(
                      locals.saveToPlaylist,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _creating ? null : _createPlaylist,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: _creating
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(
                            locals.newPlaylistShort,
                            style: const TextStyle(fontSize: 13),
                          ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
              child: Text(
                widget.videoTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.onSurfaceVariant,
                  fontSize: 12,
                ),
              ),
            ),
            const Divider(height: 1),
            if (!widget.hideVideoDefaults) ...[
              _OptionTile(
                icon: CupertinoIcons.clock,
                label: '${locals.save} ${locals.later.toLowerCase()}',
                onTap: () => _pick(const SaveTarget(SaveTargetKind.watchLater)),
              ),
              _OptionTile(
                icon: CupertinoIcons.device_phone_portrait,
                label: locals.saveToDevice,
                onTap: () => _pick(const SaveTarget(SaveTargetKind.deviceOnly)),
              ),
              const Divider(height: 1),
            ],
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(20),
                child: Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              )
            else ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                child: Text(
                  locals.localPlaylists,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (_playlists.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 16,
                  ),
                  child: Text(
                    locals.noPlaylistsYetPicker,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 13,
                    ),
                  ),
                )
              else
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(context).size.height * 0.4,
                  ),
                  child: ListView.builder(
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    itemCount: _playlists.length,
                    itemBuilder: (context, index) {
                      final playlist = _playlists[index];
                      return _PlaylistTile(
                        playlist: playlist,
                        countLabel: locals.videoCountLabel(playlist.videoCount),
                        onTap: () => _pick(SaveTarget(
                          SaveTargetKind.accountPlaylist,
                          playlistId: playlist.id,
                          playlistTitle: playlist.title,
                        )),
                      );
                    },
                  ),
                ),
            ],
            AppSpacing.height12,
          ],
        ),
      ),
    );
  }
}

class _DragHandle extends StatelessWidget {
  const _DragHandle();

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.only(top: 12, bottom: 8),
      width: 40,
      height: 4,
      decoration: BoxDecoration(
        color: isDark ? AppColors.dividerDark : AppColors.divider,
        borderRadius: AppRadius.borderFull,
      ),
    );
  }
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      visualDensity: VisualDensity.compact,
      leading: Icon(icon, size: 20),
      title: Text(label, style: const TextStyle(fontSize: 14)),
      onTap: onTap,
    );
  }
}

class _PlaylistTile extends StatelessWidget {
  const _PlaylistTile({
    required this.playlist,
    required this.countLabel,
    required this.onTap,
  });

  final FutoPlaylistSummary playlist;
  final String countLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final thumbnail = playlist.thumbnailUrl;
    return ListTile(
      dense: true,
      visualDensity: VisualDensity.compact,
      leading: ClipRRect(
        borderRadius: AppRadius.borderXs,
        child: thumbnail != null && thumbnail.isNotEmpty
            ? ThumbnailImage.small(
                url: thumbnail,
                width: 48,
                height: 32,
              )
            : Container(
                width: 48,
                height: 32,
                color: colors.surfaceContainerHigh,
                child: const Icon(Icons.playlist_play, size: 18),
              ),
      ),
      title: Text(
        playlist.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 14),
      ),
      subtitle: Text(
        countLabel,
        style: TextStyle(color: colors.onSurfaceVariant, fontSize: 11),
      ),
      onTap: onTap,
    );
  }
}
