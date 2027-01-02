import 'dart:async';
import 'dart:developer';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/application.dart';
import 'package:fluxtube/core/enums.dart';
import 'package:fluxtube/core/services/futo_account_sync_service.dart';
import 'package:fluxtube/core/services/ryd_service.dart';
import 'package:fluxtube/core/strings.dart';
import 'package:fluxtube/domain/saved/models/local_store.dart';
import 'package:fluxtube/domain/watch/models/basic_info.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_watch_resp.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:fluxtube/presentation/download/widgets/download_options_sheet.dart';
import 'package:fluxtube/presentation/settings/utils/launch_url.dart';
import 'package:fluxtube/presentation/watch/widgets/ai/ai_assistant_sheet.dart';
import 'package:fluxtube/presentation/watch/widgets/redesigned/action_buttons_row.dart';
import 'package:fluxtube/presentation/watch/widgets/redesigned/save_options_sheet.dart';
import 'package:fluxtube/presentation/watch/widgets/redesigned/share_bottom_sheet.dart';

class NewPipeLikeSection extends StatefulWidget {
  const NewPipeLikeSection({
    super.key,
    required this.id,
    required this.watchInfo,
    required this.state,
    required this.pipClicked,
    this.showCommentButton = true,
    this.leading,
    this.fallbackInfo,
    this.isLoading = false,
  });

  final String id;
  final NewPipeWatchResp watchInfo;
  final WatchState state;
  final VoidCallback pipClicked;
  final bool showCommentButton;
  final Widget? leading;
  final VideoBasicInfo? fallbackInfo;
  final bool isLoading;

  @override
  State<NewPipeLikeSection> createState() => _NewPipeLikeSectionState();
}

class _NewPipeLikeSectionState extends State<NewPipeLikeSection> {
  bool _isLiked = false;
  bool _likeBusy = false;
  int _likeDelta = 0;

  @override
  void initState() {
    super.initState();
    _isLiked = FutoAccountSyncService.instance.isVideoLikedInSession(widget.id);
  }

  @override
  void didUpdateWidget(covariant NewPipeLikeSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) {
      _isLiked =
          FutoAccountSyncService.instance.isVideoLikedInSession(widget.id);
      _likeBusy = false;
      _likeDelta = 0;
    }
  }

  String get id => widget.id;
  NewPipeWatchResp get watchInfo => widget.watchInfo;
  WatchState get state => widget.state;
  VoidCallback get pipClicked => widget.pipClicked;

  Future<void> _onTapLike(BuildContext context, SettingsState settingsState) async {
    if (_likeBusy) return;
    final sync = FutoAccountSyncService.instance;
    final tvLoggedIn = await sync.isTvLoggedIn();
    if (!context.mounted) return;
    if (!tvLoggedIn) {
      _toast(
        context,
        'Conecte sua conta YouTube (OAuth2) nas configurações para curtir vídeos.',
      );
      return;
    }

    final nextLiked = !_isLiked;
    setState(() {
      _likeBusy = true;
      _isLiked = nextLiked;
      _likeDelta += nextLiked ? 1 : -1;
    });

    final ok = await sync.syncLikeVideo(
      videoId: id,
      like: nextLiked,
      ytService: settingsState.ytService,
    );
    if (!mounted) return;
    setState(() {
      _likeBusy = false;
      if (!ok) {
        _isLiked = !nextLiked;
        _likeDelta -= nextLiked ? 1 : -1;
      }
    });
    if (!context.mounted) return;
    _toast(
      context,
      ok
          ? (nextLiked ? 'Vídeo curtido!' : 'Curtida removida.')
          : S.of(context).unknownError,
    );
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SavedBloc, SavedState>(
      buildWhen: (previous, current) {
        // Only rebuild if the isSaved state for THIS video actually changed
        final prevIsSaved = previous.videoInfo?.id == id &&
            (previous.videoInfo?.isSaved ?? false);
        final currIsSaved = current.videoInfo?.id == id &&
            (current.videoInfo?.isSaved ?? false);
        return prevIsSaved != currIsSaved;
      },
      builder: (context, savedState) {
        bool isSaved = (savedState.videoInfo?.id == id &&
                savedState.videoInfo?.isSaved == true)
            ? true
            : false;
        return BlocBuilder<SettingsBloc, SettingsState>(
          buildWhen: (previous, current) =>
              previous.isDislikeVisible != current.isDislikeVisible ||
              previous.isPipDisabled != current.isPipDisabled,
          builder: (context, settingsState) {
            final nativeDislikes = watchInfo.dislikeCount ?? -1;
            if (!settingsState.isDislikeVisible || nativeDislikes > 0) {
              return _buildRow(
                  context, settingsState, isSaved, savedState, nativeDislikes);
            }
            return FutureBuilder<int?>(
              future: RydService.instance.dislikes(id),
              builder: (context, snapshot) => _buildRow(context, settingsState,
                  isSaved, savedState, snapshot.data ?? -1),
            );
          },
        );
      },
    );
  }

  Widget _buildRow(BuildContext context, SettingsState settingsState,
      bool isSaved, SavedState savedState, int dislikes) {
    final baseLikes = widget.isLoading ? -1 : (watchInfo.likeCount ?? 0);
    final displayedLikes =
        baseLikes < 0 ? baseLikes : (baseLikes + _likeDelta).clamp(0, 1 << 30);
    final effectiveTitle = (watchInfo.title?.trim().isNotEmpty == true)
        ? watchInfo.title!
        : (widget.fallbackInfo?.title ?? '');
    final effectiveThumb = (watchInfo.thumbnailUrl?.trim().isNotEmpty == true)
        ? watchInfo.thumbnailUrl
        : widget.fallbackInfo?.thumbnailUrl;

    return ActionButtonsRow(
      likes: displayedLikes,
      dislikes: dislikes,
      showDislike: settingsState.isDislikeVisible,
      isLiked: _isLiked,
      onTapLike: () => _onTapLike(context, settingsState),
      onTapAi: () {
        final channelName = (watchInfo.uploaderName?.trim().isNotEmpty == true)
            ? watchInfo.uploaderName!.trim()
            : (widget.fallbackInfo?.channelName ?? '');
        unawaited(AiAssistantSheet.show(
          context,
          videoId: id,
          title: effectiveTitle,
          description: watchInfo.description ?? '',
          channelName: channelName,
          subtitles: watchInfo.subtitles,
          durationSeconds: watchInfo.duration,
        ));
      },
      isCommentActive: state.isTapComments,
      showPip: !settingsState.isPipDisabled,
      showCommentButton: widget.showCommentButton,
      leading: widget.leading,
      isSaved: isSaved,
      isLive: watchInfo.isLive ?? false,
      onTapComment: () {
        if (state.isDescriptionTapped) {
          BlocProvider.of<WatchBloc>(context).add(WatchEvent.tapDescription());
        }
        log(state.isTapComments.toString());
        BlocProvider.of<WatchBloc>(context)
            .add(WatchEvent.getNewPipeComments(id: id));
      },
      onTapShare: () {
        ShareBottomSheet.show(
          context,
          videoId: id,
          videoTitle: effectiveTitle,
          thumbnailUrl: effectiveThumb,
        );
      },
      onTapSave: () => _onTapSave(context, settingsState, isSaved, savedState),
      onTapDownload: () {
        final hasStreams = (watchInfo.videoStreams?.isNotEmpty ?? false) ||
            (watchInfo.videoOnlyStreams?.isNotEmpty ?? false) ||
            (watchInfo.audioStreams?.isNotEmpty ?? false);
        if (widget.isLoading && !hasStreams) {
          _toast(context, 'Aguarde o vídeo carregar para baixar.');
          return;
        }
        // Use NewPipe streams directly for downloads - same URLs that work for playback
        DownloadOptionsSheet.showWithStreams(
          context,
          videoId: id,
          title: effectiveTitle,
          channelName: (watchInfo.uploaderName?.trim().isNotEmpty == true)
              ? watchInfo.uploaderName!
              : (widget.fallbackInfo?.channelName ?? ''),
          thumbnailUrl: effectiveThumb,
          duration: watchInfo.duration,
          serviceType: settingsState.ytService,
          videoStreams: watchInfo.videoStreams ?? [],
          videoOnlyStreams: watchInfo.videoOnlyStreams ?? [],
          audioStreams: watchInfo.audioStreams ?? [],
        );
      },
      onTapYoutube: () async =>
          await urlLaunchWithSettings(context, '$kYTBaseUrl$id'),
      onTapPip: pipClicked,
    );
  }

  /// Save now asks where to save when the account session is available:
  /// Watch Later, the device only, one of the account's own playlists, or
  /// a newly created playlist. Signed-out users keep the old local toggle.
  Future<void> _onTapSave(
    BuildContext context,
    SettingsState settingsState,
    bool isSaved,
    SavedState savedState,
  ) async {
    final sync = FutoAccountSyncService.instance;
    final ytService = settingsState.ytService;

    // Bookmark already filled: keep the familiar "tap to remove" behaviour.
    if (isSaved) {
      _toggleLocalSave(context, isSaved, savedState);
      unawaited(sync.syncSaveToWatchLater(
        videoId: id,
        save: false,
        ytService: ytService,
      ));
      return;
    }

    final accountActions = ytService == YouTubeServices.grayjay.name ||
        ytService == YouTubeServices.smarttube.name;
    final loggedIn = accountActions && await sync.isLoggedIn();
    if (!context.mounted) return;
    if (!loggedIn) {
      _toggleLocalSave(context, isSaved, savedState);
      unawaited(sync.syncSaveToWatchLater(
        videoId: id,
        save: true,
        ytService: ytService,
      ));
      return;
    }

    final target = await SaveOptionsSheet.show(
      context,
      videoId: id,
      videoTitle: (watchInfo.title?.trim().isNotEmpty == true)
          ? watchInfo.title!
          : (widget.fallbackInfo?.title ?? ''),
      ytService: ytService,
    );
    if (target == null || !context.mounted) return;

    switch (target.kind) {
      case SaveTargetKind.watchLater:
        _toggleLocalSave(context, isSaved, savedState);
        unawaited(sync.syncSaveToWatchLater(
          videoId: id,
          save: true,
          ytService: ytService,
        ));
      case SaveTargetKind.deviceOnly:
        _toggleLocalSave(context, isSaved, savedState);
      case SaveTargetKind.accountPlaylist:
        final ok = await sync.syncSaveToPlaylist(
          videoId: id,
          playlistId: target.playlistId ?? '',
          add: true,
          ytService: ytService,
        );
        if (!context.mounted) return;
        _toast(
          context,
          ok
              ? S.of(context).addedToPlaylist(target.playlistTitle ?? '')
              : S.of(context).unknownError,
        );
      case SaveTargetKind.createdPlaylist:
        _toast(context, S.of(context).addedToPlaylist(target.playlistTitle ?? ''));
    }
  }

  void _toggleLocalSave(
    BuildContext context,
    bool isSaved,
    SavedState savedState,
  ) {
    if (!context.mounted) return;
    BlocProvider.of<SavedBloc>(context).add(
      SavedEvent.addVideoInfo(
        videoInfo: LocalStoreVideoInfo(
            id: id,
            title: (watchInfo.title?.trim().isNotEmpty == true)
                ? watchInfo.title
                : widget.fallbackInfo?.title,
            views: watchInfo.viewCount,
            thumbnail: (watchInfo.thumbnailUrl?.trim().isNotEmpty == true)
                ? watchInfo.thumbnailUrl
                : widget.fallbackInfo?.thumbnailUrl,
            uploadedDate: watchInfo.textualUploadDate ?? '',
            uploaderAvatar:
                (watchInfo.uploaderAvatarUrl?.trim().isNotEmpty == true)
                    ? watchInfo.uploaderAvatarUrl
                    : widget.fallbackInfo?.channelThumbnailUrl,
            uploaderName: (watchInfo.uploaderName?.trim().isNotEmpty == true)
                ? watchInfo.uploaderName
                : widget.fallbackInfo?.channelName,
            uploaderId: _extractChannelId(watchInfo.uploaderUrl) ??
                widget.fallbackInfo?.channelId,
            uploaderSubscriberCount:
                watchInfo.uploaderSubscriberCount?.toString(),
            duration: watchInfo.duration,
            playbackPosition: savedState.videoInfo?.playbackPosition,
            uploaderVerified: watchInfo.uploaderVerified,
            isSaved: !isSaved,
            isLive: watchInfo.isLive,
            isHistory: savedState.videoInfo?.isHistory),
      ),
    );
  }

  void _toast(BuildContext context, String message) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ));
  }

  String? _extractChannelId(String? uploaderUrl) {
    if (uploaderUrl == null) return null;
    // Extract channel ID from URL like "https://www.youtube.com/channel/UCxxx"
    final uri = Uri.tryParse(uploaderUrl);
    if (uri != null && uri.pathSegments.isNotEmpty) {
      final channelIndex = uri.pathSegments.indexOf('channel');
      if (channelIndex != -1 && channelIndex + 1 < uri.pathSegments.length) {
        return uri.pathSegments[channelIndex + 1];
      }
    }
    return null;
  }
}
