import 'dart:async';

import 'package:dismissible_page/dismissible_page.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/application.dart';
import 'package:fluxtube/core/colors.dart';
import 'package:fluxtube/core/enums.dart';
import 'package:fluxtube/core/operations/math_operations.dart';
import 'package:fluxtube/core/player/global_player_controller.dart';
import 'package:fluxtube/core/player/playback_queue.dart';
import 'package:fluxtube/domain/watch/models/basic_info.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_comments_resp.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:fluxtube/presentation/watch/widgets/newpipe/exoplayer_video_player.dart';
import 'package:fluxtube/widgets/widgets.dart';

import 'widgets/ambient_glow.dart';
import 'widgets/newpipe/comment_widgets.dart';
import 'widgets/newpipe/description_section.dart';
import 'widgets/newpipe/like_section.dart';
import 'widgets/newpipe/live_chat_panel.dart';
import 'widgets/newpipe/related_video_section.dart';
import 'widgets/newpipe/subscribe_section.dart';

class NewPipeScreenWatch extends StatefulWidget {
  const NewPipeScreenWatch({
    super.key,
    required this.id,
    required this.channelId,
    this.openComments = false,
  });

  final String id;
  final String channelId;
  final bool openComments;

  @override
  State<NewPipeScreenWatch> createState() => _NewPipeScreenWatchState();
}

class _NewPipeScreenWatchState extends State<NewPipeScreenWatch>
    with WidgetsBindingObserver {
  // Track if player should be shown - once shown, keep it shown until video ID changes
  // This prevents the player from being disposed during BlocBuilder rebuilds
  bool _showPlayer = false;
  // Track the video ID for which the player is shown
  String? _playerVideoId;
  String? _autoRetriedVideoId;
  bool _openedInitialComments = false;
  // MeeTube-style staged rendering: keep heavy related cards off the first
  // frame of player mount, and prefetch comments after playback settles.
  bool _relatedReady = false;
  String? _scheduledPrefetchVideoId;
  Timer? _deferredUiTimer;
  Timer? _commentsPrefetchTimer;
  void _enterAppPipAndPop() {
    GlobalPlayerController().enterPipMode();
    BlocProvider.of<WatchBloc>(context).add(WatchEvent.togglePip(value: true));
    Navigator.pop(context);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Defer initialization to avoid calling notifyListeners during build
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _initializeVideo();
      }
    });
  }

  @override
  void dispose() {
    _deferredUiTimer?.cancel();
    _commentsPrefetchTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Disable PIP when watch screen becomes visible (resumed)
    if (state == AppLifecycleState.resumed) {
      // Check if this route is currently visible
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          final isCurrent = ModalRoute.of(context)?.isCurrent ?? false;
          if (isCurrent && !GlobalPlayerController().isSystemPipMode) {
            BlocProvider.of<WatchBloc>(context)
                .add(WatchEvent.togglePip(value: false));
          }
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant NewPipeScreenWatch oldWidget) {
    super.didUpdateWidget(oldWidget);
    // If the video ID changed (e.g., user clicked a related video), reinitialize
    if (oldWidget.id != widget.id) {
      debugPrint(
          '[NewPipeScreenWatch] Video ID changed from ${oldWidget.id} to ${widget.id}');
      _deferredUiTimer?.cancel();
      _commentsPrefetchTimer?.cancel();
      // Reset player visibility for new video
      setState(() {
        _showPlayer = false;
        _playerVideoId = null;
        _openedInitialComments = false;
        _relatedReady = false;
        _scheduledPrefetchVideoId = null;
      });
      _initializeVideo();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Handle when this watch screen becomes visible again
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        final isCurrent = ModalRoute.of(context)?.isCurrent ?? false;
        if (isCurrent) {
          final globalPlayer = GlobalPlayerController();
          final currentPlayingId = globalPlayer.currentVideoId;

          // If a DIFFERENT video is currently playing, this is an old watch screen
          // that the user navigated back to. Auto-pop it to go to the actual current video.
          if (currentPlayingId != null &&
              currentPlayingId != widget.id &&
              globalPlayer.isPlaying) {
            debugPrint(
                '[NewPipeScreenWatch] Old watch screen detected (this: ${widget.id}, playing: $currentPlayingId). Auto-popping.');
            Navigator.of(context).pop();
            return;
          }

          // Disable PIP when returning to watch screen from another route
          final watchBloc = BlocProvider.of<WatchBloc>(context);
          if (watchBloc.state.isPipEnabled && !globalPlayer.isSystemPipMode) {
            watchBloc.add(WatchEvent.togglePip(value: false));
          }
        }
      }
    });
  }

  void _initializeVideo() async {
    final watchBloc = BlocProvider.of<WatchBloc>(context);
    final savedBloc = BlocProvider.of<SavedBloc>(context);
    final subscribeBloc = BlocProvider.of<SubscribeBloc>(context);
    final settingsBloc = BlocProvider.of<SettingsBloc>(context);
    final settingsState = settingsBloc.state;
    final currentProfile = settingsState.currentProfile;

    final globalPlayer = GlobalPlayerController();
    final currentPlayingId = globalPlayer.currentVideoId;

    // If a different video is playing, stop it first
    if (currentPlayingId != null && currentPlayingId != widget.id) {
      debugPrint(
          '[NewPipeScreenWatch] Stopping previous video: $currentPlayingId (starting: ${widget.id})');
      await globalPlayer.stopAndClear();
      await Future.delayed(const Duration(milliseconds: 150));
    }

    // Validate before starting any video
    await globalPlayer.validateBeforePlay(widget.id);

    // Check if returning from PiP with same video already loaded
    final isReturningFromPip = globalPlayer.hasVideoLoaded(widget.id) &&
        watchBloc.state.newPipeWatchResp.id == widget.id;

    if (!globalPlayer.isSystemPipMode) {
      watchBloc.add(WatchEvent.togglePip(value: false));
    }

    // Only fetch data if not returning from PiP with data already loaded
    if (!isReturningFromPip) {
      // Use fast loading with parallel SponsorBlock fetch
      watchBloc.add(WatchEvent.getNewPipeWatchInfoFast(
        id: widget.id,
        sponsorBlockCategories: settingsState.isSponsorBlockEnabled
            ? settingsState.sponsorBlockCategories
            : [],
      ));
    }

    // Stage 1 (immediate): only essential checks alongside the stream fetch.
    if (savedBloc.state.videoInfo?.id != widget.id) {
      savedBloc.add(SavedEvent.checkVideoInfo(
          id: widget.id, profileName: currentProfile));
    }

    subscribeBloc.add(SubscribeEvent.checkSubscribeInfo(
        id: widget.channelId, profileName: currentProfile));

    // Stage 2 (deferred off first-frame path, like MeeTube's WatchMetadataGate):
    // load history list (for "Continuar assistindo") and mount related cards
    // smoothly after the route transition & PlatformView initialize.
    _deferredUiTimer?.cancel();
    _deferredUiTimer = Timer(const Duration(milliseconds: 280), () {
      if (!mounted) return;
      if (!isReturningFromPip) {
        savedBloc
            .add(SavedEvent.getAllVideoInfoList(profileName: currentProfile));
      }
      if (!_relatedReady) {
        setState(() => _relatedReady = true);
      }
    });
  }

  void _scheduleCommentsPrefetch({
    required bool isLive,
    required bool isHideComments,
  }) {
    if (isLive || isHideComments || _scheduledPrefetchVideoId == widget.id) {
      return;
    }
    _scheduledPrefetchVideoId = widget.id;
    _commentsPrefetchTimer?.cancel();
    // Prefetch comments shortly after watch info loads so the rotating preview
    // card fills in quickly without competing with the player's first frame.
    _commentsPrefetchTimer = Timer(const Duration(milliseconds: 900), () {
      if (!mounted) return;
      final watchBloc = BlocProvider.of<WatchBloc>(context);
      if (watchBloc.state.fetchNewPipeCommentsStatus == ApiStatus.initial &&
          watchBloc.state.newPipeWatchResp.id == widget.id &&
          watchBloc.state.newPipeWatchResp.isLive != true) {
        watchBloc.add(WatchEvent.forceFetchNewPipeComments(id: widget.id));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final locals = S.of(context);
    final double height = MediaQuery.of(context).size.height;

    return BlocListener<WatchBloc, WatchState>(
      listenWhen: (previous, current) =>
          previous.fetchNewPipeWatchInfoStatus !=
              current.fetchNewPipeWatchInfoStatus &&
          current.fetchNewPipeWatchInfoStatus == ApiStatus.loaded,
      listener: (context, state) {
        final watchInfo = state.newPipeWatchResp;
        _scheduleCommentsPrefetch(
          isLive: watchInfo.isLive == true,
          isHideComments:
              BlocProvider.of<SettingsBloc>(context).state.isHideComments,
        );
        // Set selectedVideoBasicDetails when video info is loaded
        // This ensures PIP works when navigating from external links
        if (watchInfo.id != null && watchInfo.id!.isNotEmpty) {
          final currentInfo = VideoBasicInfo(
            id: watchInfo.id!,
            title: watchInfo.title,
            thumbnailUrl: watchInfo.thumbnailUrl,
            channelName: watchInfo.uploaderName,
            channelId: watchInfo.uploaderUrl?.split('/').last,
            uploaderVerified: watchInfo.uploaderVerified,
          );
          BlocProvider.of<WatchBloc>(context).add(
            WatchEvent.setSelectedVideoBasicDetails(details: currentInfo),
          );
          PlaybackQueue().seedFromRelated(
            current: currentInfo,
            related: (watchInfo.relatedStreams ?? []).map((related) {
              final id = _videoIdFromUrl(related.url);
              return VideoBasicInfo(
                id: id,
                title: related.name,
                thumbnailUrl: related.thumbnailUrl,
                channelName: related.uploaderName,
                channelId: _channelIdFromUrl(related.uploaderUrl),
                channelThumbnailUrl: related.uploaderAvatarUrl,
                uploaderVerified: related.uploaderVerified,
              );
            }),
          );
        }
      },
      child: BlocBuilder<SettingsBloc, SettingsState>(
        buildWhen: (previous, current) =>
            previous.defaultQuality != current.defaultQuality ||
            previous.isHlsPlayer != current.isHlsPlayer ||
            previous.isPipDisabled != current.isPipDisabled ||
            previous.isHideRelated != current.isHideRelated ||
            previous.isHideComments != current.isHideComments ||
            previous.videoFitMode != current.videoFitMode ||
            previous.skipInterval != current.skipInterval ||
            previous.subtitleSize != current.subtitleSize ||
            previous.isAutoPipEnabled != current.isAutoPipEnabled,
        builder: (context, settingsState) {
          return BlocBuilder<WatchBloc, WatchState>(
            buildWhen: (previous, current) =>
                previous.fetchNewPipeWatchInfoStatus !=
                    current.fetchNewPipeWatchInfoStatus ||
                previous.newPipeWatchResp != current.newPipeWatchResp ||
                previous.isDescriptionTapped != current.isDescriptionTapped ||
                previous.isTapComments != current.isTapComments ||
                previous.fetchNewPipeCommentsStatus !=
                    current.fetchNewPipeCommentsStatus ||
                previous.newPipeComments != current.newPipeComments ||
                previous.fetchMoreNewPipeCommentsStatus !=
                    current.fetchMoreNewPipeCommentsStatus ||
                previous.isMoreNewPipeCommentsFetchCompleted !=
                    current.isMoreNewPipeCommentsFetchCompleted ||
                previous.sponsorSegments != current.sponsorSegments,
            builder: (context, state) {
              if (widget.openComments &&
                  !_openedInitialComments &&
                  state.fetchNewPipeWatchInfoStatus == ApiStatus.loaded &&
                  state.newPipeWatchResp.id == widget.id) {
                _openedInitialComments = true;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!mounted) return;
                  final watchBloc = BlocProvider.of<WatchBloc>(context);
                  if (!watchBloc.state.isTapComments) {
                    if (watchBloc.state.isDescriptionTapped) {
                      watchBloc.add(WatchEvent.tapDescription());
                    }
                    watchBloc.add(WatchEvent.getNewPipeComments(id: widget.id));
                  }
                });
              }
              return BlocBuilder<SavedBloc, SavedState>(
                buildWhen: (previous, current) =>
                    previous.videoInfo?.id != current.videoInfo?.id ||
                    previous.videoInfo?.isSaved != current.videoInfo?.isSaved,
                builder: (context, savedState) {
                  final watchInfo = state.newPipeWatchResp;

                  if (state.fetchNewPipeWatchInfoStatus == ApiStatus.error) {
                    final classified =
                        _classifyWatchError(state.newPipeErrorMessage);
                    if (classified != null) {
                      final scheme = Theme.of(context).colorScheme;
                      return Scaffold(
                        appBar: AppBar(),
                        body: SafeArea(
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 32,
                                vertical: 24,
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 64,
                                    height: 64,
                                    decoration: BoxDecoration(
                                      color: scheme.surfaceContainerHigh,
                                      shape: BoxShape.circle,
                                    ),
                                    alignment: Alignment.center,
                                    child: Icon(
                                      classified.icon,
                                      size: 30,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                  const SizedBox(height: 16),
                                  Text(
                                    classified.title,
                                    textAlign: TextAlign.center,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w700),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    classified.subtitle,
                                    textAlign: TextAlign.center,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.copyWith(
                                            color: scheme.onSurfaceVariant),
                                  ),
                                  const SizedBox(height: 24),
                                  FilledButton(
                                    onPressed: () =>
                                        Navigator.of(context).maybePop(),
                                    child: const Text('Voltar'),
                                  ),
                                  const SizedBox(height: 8),
                                  TextButton(
                                    onPressed: () =>
                                        BlocProvider.of<WatchBloc>(context).add(
                                      WatchEvent.getNewPipeWatchInfo(
                                        id: widget.id,
                                      ),
                                    ),
                                    child: Text(locals.retry),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    }
                    if (_autoRetriedVideoId != widget.id) {
                      _autoRetriedVideoId = widget.id;
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (!mounted) return;
                        BlocProvider.of<WatchBloc>(context).add(
                          WatchEvent.getNewPipeWatchInfo(id: widget.id),
                        );
                      });
                    }
                    return Scaffold(
                      appBar: AppBar(
                        title: Text(locals.retry),
                      ),
                      body: SafeArea(
                        child: SingleChildScrollView(
                          child: InstanceAutoCheckWidget(
                            videoId: widget.id,
                            lottie: 'assets/cat-404.zip',
                            errorMessage: state.newPipeErrorMessage,
                            onRetry: () => BlocProvider.of<WatchBloc>(context)
                                .add(WatchEvent.getNewPipeWatchInfo(
                                    id: widget.id)),
                          ),
                        ),
                      ),
                    );
                  } else {
                    return DismissiblePage(
                      direction: DismissiblePageDismissDirection.down,
                      onDismissed: () {
                        if (!settingsState.isPipDisabled) {
                          _enterAppPipAndPop();
                          return;
                        }
                        Navigator.pop(context);
                      },
                      isFullScreen: true,
                      key: ValueKey(widget.id),
                      child: PopScope(
                        canPop: true,
                        onPopInvokedWithResult: (didPop, _) {
                          if (didPop && !settingsState.isPipDisabled) {
                            GlobalPlayerController().enterPipMode();
                            BlocProvider.of<WatchBloc>(context)
                                .add(WatchEvent.togglePip(value: true));
                          }
                        },
                        child: Scaffold(
                          body: Stack(
                            children: [
                              AmbientGlow(
                                thumbnailUrl: watchInfo.thumbnailUrl ??
                                    state.selectedVideoBasicDetails
                                        ?.thumbnailUrl,
                                height: MediaQuery.sizeOf(context).width *
                                        9 /
                                        16 +
                                    MediaQuery.paddingOf(context).top +
                                    200,
                              ),
                              SafeArea(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                // Show player if:
                                // 1. Watch info is loaded for this video, OR
                                // 2. Returning from PiP (player has this video with data)
                                // CRITICAL: Once player is shown, keep it shown to prevent
                                // disposal during BlocBuilder rebuilds
                                // Pinned outside the scroll view below, so it
                                // stays fixed at the top while the chrome
                                // scrolls underneath it. Capped to a max
                                // height: without this, the aspect-ratio
                                // player can briefly ask for more height than
                                // this now-unscrollable Column has available
                                // (e.g. mid-transition back from the
                                // fullscreen route, before orientation has
                                // fully settled), overflowing the layout.
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxHeight: height * 0.45,
                                  ),
                                  child: Builder(
                                    builder: (context) {
                                      // Check if we should show the player
                                      final shouldShowPlayer = _showPlayer &&
                                          _playerVideoId == widget.id;
                                      final hasLoadedWatchInfo =
                                          state.fetchNewPipeWatchInfoStatus ==
                                                  ApiStatus.loaded &&
                                              state.newPipeWatchResp.id ==
                                                  widget.id;
                                      final canShowPlayer = hasLoadedWatchInfo;

                                      // Once we can show the player, set _showPlayer to true
                                      // This ensures the player stays in the tree during rebuilds
                                      if (canShowPlayer && !shouldShowPlayer) {
                                        WidgetsBinding.instance
                                            .addPostFrameCallback((_) {
                                          if (mounted && !_showPlayer) {
                                            setState(() {
                                              _showPlayer = true;
                                              _playerVideoId = widget.id;
                                            });
                                          }
                                        });
                                      }

                                      // Thumbnail known from the tap, shown
                                      // behind the spinner while the stream
                                      // is still resolving (a cold start can
                                      // take ~20s on the first video).
                                      final basicDetails =
                                          state.selectedVideoBasicDetails;
                                      final thumbUrl =
                                          (basicDetails != null &&
                                                      basicDetails.id ==
                                                          widget.id
                                                  ? basicDetails.thumbnailUrl
                                                  : null) ??
                                              state.newPipeWatchResp.thumbnailUrl;

                                      // Show player if either condition is true
                                      return (shouldShowPlayer || canShowPlayer)
                                          ? NewPipeExoPlayer(
                                                  key: ValueKey(
                                                      'exo_player_${widget.id}'),
                                                  videoId: widget.id,
                                                  watchInfo:
                                                      state.newPipeWatchResp,
                                                  playbackPosition: savedState
                                                              .videoInfo?.id ==
                                                          widget.id
                                                      ? (savedState.videoInfo
                                                              ?.playbackPosition ??
                                                          0)
                                                      : 0,
                                                  defaultQuality: settingsState
                                                      .defaultQuality,
                                                  videoFitMode: settingsState
                                                      .videoFitMode,
                                                  skipInterval: settingsState
                                                      .skipInterval,
                                                  sponsorSegments: settingsState
                                                          .isSponsorBlockEnabled
                                                      ? state.sponsorSegments
                                                      : const [],
                                                  preferAdaptivePlayback:
                                                      settingsState.isHlsPlayer,
                                                  isAutoPipEnabled:
                                                      settingsState
                                                          .isAutoPipEnabled,
                                                )
                                          : AspectRatio(
                                              aspectRatio: 16 / 9,
                                              child: Stack(
                                                fit: StackFit.expand,
                                                children: [
                                                  if (thumbUrl != null &&
                                                      thumbUrl.isNotEmpty)
                                                    ThumbnailImage(
                                                      url: thumbUrl,
                                                      placeholder: (_, __) =>
                                                          const SizedBox
                                                              .shrink(),
                                                      errorWidget:
                                                          (_, __, ___) =>
                                                              const SizedBox
                                                                  .shrink(),
                                                    )
                                                  else
                                                    const ColoredBox(
                                                        color: kBlackColor),
                                                  ColoredBox(
                                                    color: Colors.black
                                                        .withValues(
                                                            alpha: 0.45),
                                                  ),
                                                  Center(
                                                    child:
                                                        cIndicator(context),
                                                  ),
                                                ],
                                              ),
                                            );
                                    },
                                  ),
                                ),
                                Expanded(
                                  child: state.isTapComments
                                      ? (watchInfo.isLive == true
                                          ? LiveChatPanel(
                                              videoId: widget.id,
                                              onClose: () => context
                                                  .read<WatchBloc>()
                                                  .add(WatchEvent
                                                      .getNewPipeComments(
                                                    id: widget.id,
                                                  )),
                                            )
                                          : NewPipeCommentSection(
                                              videoId: widget.id,
                                              state: state,
                                              height: height,
                                              locals: locals,
                                            ))
                                      : SingleChildScrollView(
                                          child: Padding(
                                            padding: const EdgeInsets.only(
                                                top: 12, left: 16, right: 16),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                          (state.fetchNewPipeWatchInfoStatus ==
                                                      ApiStatus.initial ||
                                                  state.fetchNewPipeWatchInfoStatus ==
                                                      ApiStatus.loading)
                                              ? CaptionRowWidget(
                                                  caption: state
                                                          .selectedVideoBasicDetails
                                                          ?.title ??
                                                      locals.noVideoTitle,
                                                  maxLines: 2,
                                                  textStyle: Theme.of(context)
                                                      .textTheme
                                                      .titleMedium
                                                      ?.copyWith(
                                                        fontSize: 16.5,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                        height: 1.25,
                                                      ),
                                                  icon:
                                                      state.isDescriptionTapped
                                                          ? CupertinoIcons
                                                              .chevron_up
                                                          : CupertinoIcons
                                                              .chevron_down,
                                                )
                                              : GestureDetector(
                                                  onTap: () => BlocProvider.of<
                                                          WatchBloc>(context)
                                                      .add(WatchEvent
                                                          .tapDescription()),
                                                  child: CaptionRowWidget(
                                                    caption: watchInfo.title ??
                                                        locals.noVideoTitle,
                                                    maxLines: state
                                                            .isDescriptionTapped
                                                        ? null
                                                        : 2,
                                                    textStyle: Theme.of(context)
                                                        .textTheme
                                                        .titleMedium
                                                        ?.copyWith(
                                                          fontSize: 16.5,
                                                          fontWeight:
                                                              FontWeight.w700,
                                                          height: 1.25,
                                                        ),
                                                    icon:
                                                        state.isDescriptionTapped
                                                            ? CupertinoIcons
                                                                .chevron_up
                                                            : CupertinoIcons
                                                                .chevron_down,
                                                  ),
                                                ),
                                          const SizedBox(height: 4),
                                          Builder(
                                            builder: (context) {
                                              final fallback = state
                                                          .selectedVideoBasicDetails
                                                          ?.id ==
                                                      widget.id
                                                  ? state
                                                      .selectedVideoBasicDetails
                                                  : null;
                                              final collabs =
                                                  watchInfo.collaborators ??
                                                      const [];
                                              final primaryCollab =
                                                  collabs.isNotEmpty
                                                      ? collabs.first
                                                      : null;
                                              final loading = state
                                                          .fetchNewPipeWatchInfoStatus ==
                                                      ApiStatus.initial ||
                                                  state.fetchNewPipeWatchInfoStatus ==
                                                      ApiStatus.loading;
                                              final channelName = (primaryCollab
                                                          ?.name
                                                          .trim()
                                                          .isNotEmpty ==
                                                      true)
                                                  ? primaryCollab!.name.trim()
                                                  : (watchInfo.uploaderName
                                                              ?.trim()
                                                              .isNotEmpty ==
                                                          true
                                                      ? watchInfo.uploaderName!
                                                          .trim()
                                                      : fallback?.channelName
                                                          ?.trim());
                                              final isVerified = (primaryCollab
                                                          ?.verified ??
                                                      false) ||
                                                  (watchInfo.uploaderVerified ==
                                                      true) ||
                                                  (fallback?.uploaderVerified ==
                                                      true);
                                              return ViewRowWidget(
                                                channelName: channelName,
                                                isVerified: isVerified,
                                                views: loading
                                                    ? null
                                                    : watchInfo.viewCount,
                                                uploadedDate: loading
                                                    ? ''
                                                    : (watchInfo
                                                            .textualUploadDate ??
                                                        ''),
                                              );
                                            },
                                          ),
                                          const SizedBox(height: 10),
                                          Builder(
                                            builder: (context) {
                                              final isLoading = state
                                                          .fetchNewPipeWatchInfoStatus ==
                                                      ApiStatus.initial ||
                                                  state.fetchNewPipeWatchInfoStatus ==
                                                      ApiStatus.loading;
                                              final fallback = state
                                                          .selectedVideoBasicDetails
                                                          ?.id ==
                                                      widget.id
                                                  ? state
                                                      .selectedVideoBasicDetails
                                                  : null;
                                              return NewPipeLikeSection(
                                                id: widget.id,
                                                state: state,
                                                watchInfo: watchInfo,
                                                fallbackInfo: fallback,
                                                isLoading: isLoading,
                                                showCommentButton: false,
                                                leading:
                                                    NewPipeChannelInfoSection(
                                                  state: state,
                                                  watchInfo: watchInfo,
                                                  locals: locals,
                                                  inline: true,
                                                  fallbackInfo: fallback,
                                                ),
                                                pipClicked: () {
                                                  _enterAppPipAndPop();
                                                },
                                              );
                                            },
                                          ),
                                          if (!state.isDescriptionTapped &&
                                              !state.isTapComments &&
                                              !settingsState.isHideComments &&
                                              state.fetchNewPipeWatchInfoStatus ==
                                                  ApiStatus.loaded) ...[
                                            const SizedBox(height: 12),
                                            watchInfo.isLive == true
                                                ? _LiveChatPreviewCard(
                                                    onTap: () => BlocProvider.of<
                                                            WatchBloc>(context)
                                                        .add(WatchEvent
                                                            .getNewPipeComments(
                                                                id: widget.id)),
                                                  )
                                                : _CommentsPreviewCard(
                                                    locals: locals,
                                                    commentCount: state
                                                        .newPipeComments
                                                        .commentCount,
                                                    comments: state
                                                            .newPipeComments
                                                            .comments ??
                                                        const [],
                                                    isLoading: state
                                                            .fetchNewPipeCommentsStatus ==
                                                        ApiStatus.loading,
                                                    onTap: () => BlocProvider.of<
                                                            WatchBloc>(context)
                                                        .add(WatchEvent
                                                            .getNewPipeComments(
                                                                id: widget.id)),
                                                  ),
                                          ],
                                          const SizedBox(height: 14),
                                          state.isDescriptionTapped
                                              ? NewPipeDescriptionSection(
                                                  height: height,
                                                  watchInfo: watchInfo,
                                                  locals: locals)
                                              : settingsState.isHideRelated
                                                  ? const SizedBox()
                                                  : AnimatedSwitcher(
                                                      duration: const Duration(
                                                          milliseconds: 220),
                                                      child: (state.fetchNewPipeWatchInfoStatus ==
                                                                  ApiStatus
                                                                      .initial ||
                                                              state.fetchNewPipeWatchInfoStatus ==
                                                                  ApiStatus
                                                                      .loading ||
                                                              !_relatedReady)
                                                          ? ListView.builder(
                                                              key: const ValueKey(
                                                                  'related-loading'),
                                                              shrinkWrap: true,
                                                              physics:
                                                                  const NeverScrollableScrollPhysics(),
                                                              itemCount: 3,
                                                              itemBuilder:
                                                                  (context,
                                                                      index) {
                                                                return const ShimmerRelatedVideoWidget();
                                                              },
                                                            )
                                                          : NewPipeRelatedVideoSection(
                                                              key: ValueKey(
                                                                  'related-${widget.id}'),
                                                              locals: locals,
                                                              watchInfo:
                                                                  watchInfo),
                                                    ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }
                },
              );
            },
          );
        },
      ),
    );
  }

  String _videoIdFromUrl(String? url) {
    if (url == null || url.isEmpty) return '';
    final uri = Uri.tryParse(url);
    return uri?.queryParameters['v'] ?? url.split('/').last.split('?').first;
  }

  String? _channelIdFromUrl(String? url) {
    if (url == null || url.isEmpty) return null;
    final parts = url.split('/').where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? null : parts.last;
  }
}

({IconData icon, String title, String subtitle})? _classifyWatchError(
  String? rawError,
) {
  final msg = (rawError ?? '').toLowerCase();
  if (msg.isEmpty) return null;

  if (msg.contains('this video is private') ||
      msg.contains('video is private') ||
      msg.contains('vídeo privado')) {
    return (
      icon: Icons.lock_outline_rounded,
      title: 'Vídeo privado',
      subtitle: 'O dono definiu este vídeo como privado.',
    );
  }
  if (msg.contains('members-only') ||
      msg.contains('members only') ||
      msg.contains('join this channel') ||
      msg.contains('exclusivo para membros') ||
      msg.contains('somente membros')) {
    return (
      icon: Icons.workspace_premium_outlined,
      title: 'Exclusivo para membros',
      subtitle: 'Este vídeo está disponível apenas para membros do canal.',
    );
  }
  if (msg.contains('confirm your age') ||
      msg.contains('age-restricted') ||
      msg.contains('age restricted')) {
    return (
      icon: Icons.shield_outlined,
      title: 'Conteúdo restrito',
      subtitle: 'Este vídeo possui restrição de idade ou conta.',
    );
  }
  if (msg.contains('has been removed') ||
      msg.contains('no longer available') ||
      msg.contains('video unavailable') ||
      msg.contains('this video is unavailable') ||
      msg.contains('playability_error')) {
    return (
      icon: Icons.videocam_off_outlined,
      title: 'Vídeo indisponível',
      subtitle: 'Este vídeo foi removido ou não está mais disponível.',
    );
  }
  if (msg.contains('playability_login_required') ||
      msg.contains('login required')) {
    return (
      icon: Icons.lock_person_outlined,
      title: 'Login necessário',
      subtitle: 'Este vídeo exige uma conta com permissão para assistir.',
    );
  }
  return null;
}

class _LiveChatPreviewCard extends StatelessWidget {
  const _LiveChatPreviewCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final lang = Localizations.localeOf(context).languageCode.toLowerCase();
    final strings = liveChatStringsFor(lang);
    final subtitle = switch (lang) {
      'pt' => 'Participe do chat ao vivo...',
      'es' => 'Únete al chat en vivo...',
      _ => 'Join the live chat...',
    };

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: scheme.surfaceContainer,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  strings.liveChat,
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    shape: BoxShape.circle,
                  ),
                ),
                const Spacer(),
                Icon(
                  CupertinoIcons.chevron_right,
                  size: 16,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.chat_bubble_outline_rounded,
                    size: 13,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _CommentsPreviewCard extends StatefulWidget {
  const _CommentsPreviewCard({
    required this.locals,
    this.commentCount,
    this.comments = const [],
    this.isLoading = false,
    required this.onTap,
  });

  final S locals;
  final int? commentCount;
  final List<NewPipeComment> comments;
  final bool isLoading;
  final VoidCallback onTap;

  @override
  State<_CommentsPreviewCard> createState() => _CommentsPreviewCardState();
}

class _CommentsPreviewCardState extends State<_CommentsPreviewCard> {
  Timer? _rotateTimer;
  int _index = 0;

  List<NewPipeComment> get _usableComments => widget.comments
      .where((c) => _cleanText(c.text).isNotEmpty)
      .take(10)
      .toList();

  @override
  void initState() {
    super.initState();
    _syncTimer();
  }

  @override
  void didUpdateWidget(covariant _CommentsPreviewCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.comments.length != widget.comments.length ||
        (oldWidget.comments.isNotEmpty &&
            widget.comments.isNotEmpty &&
            oldWidget.comments.first.id != widget.comments.first.id)) {
      _index = 0;
      _syncTimer();
    }
  }

  @override
  void dispose() {
    _rotateTimer?.cancel();
    super.dispose();
  }

  void _syncTimer() {
    _rotateTimer?.cancel();
    if (_usableComments.length <= 1) return;
    _rotateTimer = Timer.periodic(const Duration(seconds: 7), (_) {
      if (!mounted) return;
      final len = _usableComments.length;
      if (len <= 1) return;
      setState(() => _index = (_index + 1) % len);
    });
  }

  static String _cleanText(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    return raw
        .replaceAll(RegExp(r'<br\s*/?>'), ' ')
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&nbsp;', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final usable = _usableComments;
    final active = usable.isNotEmpty ? usable[_index % usable.length] : null;
    final activeText = _cleanText(active?.text);
    final activeAuthor = (active?.authorName ?? '').trim();
    final activeAvatar = (active?.authorAvatarUrl ?? '').trim();

    Widget buildAvatar() {
      const size = 24.0;
      final fallback = Container(
        width: size,
        height: size,
        color: scheme.surfaceContainerHighest,
        alignment: Alignment.center,
        child: Text(
          activeAuthor.isNotEmpty
              ? activeAuthor.characters.first.toUpperCase()
              : '?',
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: scheme.onSurfaceVariant,
          ),
        ),
      );
      if (activeAvatar.isEmpty) return ClipOval(child: fallback);
      return ClipOval(
        child: ThumbnailImage.small(
          url: activeAvatar,
          width: size,
          height: size,
          errorWidget: (_, __, ___) => fallback,
        ),
      );
    }

    return InkWell(
      onTap: widget.onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: scheme.surfaceContainer,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  widget.locals.comments,
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                if (widget.commentCount != null &&
                    widget.commentCount! > 0) ...[
                  const SizedBox(width: 6),
                  Text(
                    formatCount('${widget.commentCount}'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const Spacer(),
                Icon(
                  CupertinoIcons.chevron_right,
                  size: 14,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
            const SizedBox(height: 6),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 280),
              child: active != null && activeText.isNotEmpty
                  ? Row(
                      key: ValueKey('comment-preview-${active.id ?? _index}'),
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        buildAvatar(),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            activeText,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurface.withValues(alpha: 0.88),
                              height: 1.25,
                            ),
                          ),
                        ),
                      ],
                    )
                  : Text(
                      key: ValueKey(
                          widget.isLoading ? 'loading' : 'empty-preview'),
                      widget.isLoading
                          ? 'Carregando comentários…'
                          : 'Adicionar um comentário…',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
