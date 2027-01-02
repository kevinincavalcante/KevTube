import 'dart:developer';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:fluxtube/application/application.dart';
import 'package:fluxtube/core/enums.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/operations/math_operations.dart';
import 'package:fluxtube/core/services/futo_account_sync_service.dart';
import 'package:fluxtube/core/strings.dart';
import 'package:fluxtube/domain/channel/models/newpipe/newpipe_channel_resp.dart';
import 'package:fluxtube/domain/channel/models/piped/channel_resp.dart';
import 'package:fluxtube/domain/subscribes/models/subscribe.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:fluxtube/infrastructure/newpipe/newpipe_channel.dart';
import 'package:fluxtube/presentation/channel/widgets/invidious/related_videos.dart';
import 'package:fluxtube/presentation/channel/widgets/newpipe/related_videos.dart';
import 'package:fluxtube/presentation/channel/widgets/newpipe/newpipe_channel_tab_content.dart';
import 'package:fluxtube/presentation/channel/widgets/piped/related_videos.dart';
import 'package:fluxtube/presentation/channel/widgets/piped/channel_tab_content.dart';
import 'package:fluxtube/presentation/settings/utils/launch_url.dart';
import 'package:fluxtube/widgets/widgets.dart';

class ScreenChannel extends StatefulWidget {
  const ScreenChannel({super.key, required String? channelId, avatarUrl})
      : _channelId = channelId,
        _avatarUrl = avatarUrl;
  final String? _channelId;
  final String? _avatarUrl;

  @override
  State<ScreenChannel> createState() => _ScreenChannelState();
}

class _ScreenChannelState extends State<ScreenChannel>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  bool _hasLoadedChannel = false;

  @override
  void initState() {
    super.initState();
    // TabController for Piped and Invidious (3 tabs: videos, shorts, playlists)
    // NewPipe manages its own TabController dynamically
    _tabController = TabController(length: 3, vsync: this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadChannelData();
    });
  }

  void _loadChannelData() {
    if (_hasLoadedChannel) return;
    if (_channelId != null) {
      final settingsBloc = BlocProvider.of<SettingsBloc>(context);
      BlocProvider.of<ChannelBloc>(context).add(ChannelEvent.getChannelData(
          channelId: _channelId!, serviceType: settingsBloc.state.ytService));
      _hasLoadedChannel = true;
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  String? get _channelId => widget._channelId;
  String? get _avatarUrl => widget._avatarUrl;

  @override
  Widget build(BuildContext context) {
    final double _width = MediaQuery.of(context).size.width;
    final S locals = S.of(context);
    return BlocBuilder<SubscribeBloc, SubscribeState>(
      buildWhen: (previous, current) =>
          previous.subscribedChannels != current.subscribedChannels,
      builder: (context, subscribeState) {
        return BlocBuilder<ChannelBloc, ChannelState>(
          buildWhen: (previous, current) =>
              previous.channelDetailsFetchStatus !=
                  current.channelDetailsFetchStatus ||
              previous.pipedChannelResp != current.pipedChannelResp ||
              previous.invidiousChannelResp != current.invidiousChannelResp ||
              previous.newPipeChannelResp != current.newPipeChannelResp,
          builder: (context, state) {
            if (state.channelDetailsFetchStatus == ApiStatus.loading ||
                state.channelDetailsFetchStatus == ApiStatus.initial) {
              return Center(child: cIndicator(context));
            } else if (state.channelDetailsFetchStatus == ApiStatus.error) {
              return Center(
                  child: ErrorRetryWidget(
                lottie: 'assets/black-cat.zip',
                onTap: () {
                  _hasLoadedChannel = false;
                  _loadChannelData();
                },
              ));
            } else if (state.pipedChannelResp == null &&
                state.invidiousChannelResp == null &&
                state.newPipeChannelResp == null) {
              // If loaded but all responses are null, retry
              return Center(
                  child: ErrorRetryWidget(
                lottie: 'assets/black-cat.zip',
                onTap: () {
                  _hasLoadedChannel = false;
                  _loadChannelData();
                },
              ));
            }

            final bool _isSubscribed = subscribeState.subscribedChannels
                .where((channel) => channel.id == _channelId)
                .isNotEmpty;

            // NewPipe Channel
            if (state.newPipeChannelResp != null) {
              log("-----------------NewPipe Channel-----------------");
              return _buildNewPipeChannel(
                context: context,
                width: _width,
                locals: locals,
                state: state,
                channelInfo: state.newPipeChannelResp!,
                isSubscribed: _isSubscribed,
              );
            }

            if (state.pipedChannelResp == null &&
                state.invidiousChannelResp != null) {
              log("-----------------Invidious Channel-----------------");
              return Scaffold(
                appBar: AppBar(
                    automaticallyImplyLeading: true,
                    title: Text(
                      state.invidiousChannelResp!.author!,
                      style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                            fontWeight: FontWeight.bold,
                            fontSize: 20,
                          ),
                    ),
                    actions: [
                      _buildCompactYouTubeButton(
                        context,
                        state.invidiousChannelResp!.authorUrl!,
                      ),
                      const SizedBox(width: 8),
                    ]),
                body: SafeArea(
                    child: NestedScrollView(
                  headerSliverBuilder: (context, innerBoxIsScrolled) => [
                    SliverToBoxAdapter(
                      child: Column(
                        children: [
                          ChannelBannerWidget(
                              width: _width,
                              name: state.invidiousChannelResp!.author,
                              bannerUrl: state.invidiousChannelResp
                                  ?.authorBanners?.last.url),
                          const SizedBox(height: 10),
                          ChannelWidget(
                            channelName: state.invidiousChannelResp!.author,
                            isVerified:
                                state.invidiousChannelResp!.authorVerified,
                            subscriberCount:
                                state.invidiousChannelResp!.subCount,
                            thumbnail: state.invidiousChannelResp
                                    ?.authorThumbnails?.last.url ??
                                _avatarUrl,
                            isSubscribed: _isSubscribed,
                            channelId: _channelId ?? '',
                            locals: locals,
                            isTapEnabled: false,
                          ),
                          const SizedBox(height: 16),
                        ],
                      ),
                    ),
                    SliverPersistentHeader(
                      pinned: true,
                      delegate: _SliverTabBarDelegate(
                        TabBar(
                          controller: _tabController,
                          dividerColor: Colors.transparent,
                          tabs: [
                            Tab(text: locals.videos),
                            Tab(text: locals.shorts),
                            Tab(text: locals.playlists),
                          ],
                        ),
                      ),
                    ),
                  ],
                  body: TabBarView(
                    controller: _tabController,
                    children: [
                      InvidiousChannelRelatedVideoSection(
                          channelId: _channelId ?? '',
                          locals: locals,
                          state: state,
                          channelInfo: state.invidiousChannelResp!),
                      Center(
                        child: Text(
                          locals.noShorts,
                          style: TextStyle(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant),
                        ),
                      ),
                      Center(
                        child: Text(
                          locals.noPlaylists,
                          style: TextStyle(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                )),
              );
            }

            final ChannelResp channelInfo = state.pipedChannelResp!;
            log("-----------------Piped Channel-----------------");

            return Scaffold(
              appBar: AppBar(
                  automaticallyImplyLeading: true,
                  title: Text(
                    channelInfo.name!,
                    style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                          fontWeight: FontWeight.bold,
                          fontSize: 20,
                        ),
                  ),
                  actions: [
                    _buildCompactYouTubeButton(
                      context,
                      '$kYTChannelUrl${channelInfo.id}',
                    ),
                    const SizedBox(width: 8),
                  ]),
              body: SafeArea(
                  child: NestedScrollView(
                headerSliverBuilder: (context, innerBoxIsScrolled) => [
                  SliverToBoxAdapter(
                    child: Column(
                      children: [
                        ChannelBannerWidget(
                            width: _width,
                            name: channelInfo.name,
                            bannerUrl: channelInfo.bannerUrl),
                        const SizedBox(height: 10),
                        ChannelWidget(
                          channelName: channelInfo.name,
                          isVerified: channelInfo.verified,
                          subscriberCount: channelInfo.subscriberCount,
                          thumbnail: channelInfo.avatarUrl ?? _avatarUrl,
                          isSubscribed: _isSubscribed,
                          channelId: _channelId ?? '',
                          locals: locals,
                          isTapEnabled: false,
                        ),
                        const SizedBox(height: 16),
                      ],
                    ),
                  ),
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: _SliverTabBarDelegate(
                      TabBar(
                        controller: _tabController,
                        dividerColor: Colors.transparent,
                        tabs: [
                          Tab(text: locals.videos),
                          Tab(text: locals.shorts),
                          Tab(text: locals.playlists),
                        ],
                      ),
                    ),
                  ),
                ],
                body: TabBarView(
                  controller: _tabController,
                  children: [
                    ChannelRelatedVideoSection(
                        channelId: _channelId ?? '',
                        locals: locals,
                        state: state,
                        channelInfo: channelInfo),
                    ChannelTabContent(
                        tabs: channelInfo.tabs,
                        tabName: 'shorts',
                        locals: locals),
                    ChannelTabContent(
                        tabs: channelInfo.tabs,
                        tabName: 'playlists',
                        locals: locals),
                  ],
                ),
              )),
            );
          },
        );
      },
    );
  }

  Widget _buildNewPipeChannel({
    required BuildContext context,
    required double width,
    required S locals,
    required ChannelState state,
    required NewPipeChannelResp channelInfo,
    required bool isSubscribed,
  }) {
    return _NewPipeChannelView(
      channelInfo: channelInfo,
      channelId: _channelId ?? '',
      avatarUrl: _avatarUrl,
      width: width,
      locals: locals,
      state: state,
      isSubscribed: isSubscribed,
    );
  }

  /// Compact YouTube button for AppBar
  Widget _buildCompactYouTubeButton(BuildContext context, String url) {
    return IconButton(
      onPressed: () async => await urlLaunchWithSettings(context, url),
      icon: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [
              Color(0xFFFF0000), // YouTube red
              Color(0xFFCC0000), // Darker red
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(8),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFFFF0000).withValues(alpha: 0.25),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: SvgPicture.asset(
          'assets/icons/youtube.svg',
          height: 18,
          width: 18,
          colorFilter: const ColorFilter.mode(
            Colors.white,
            BlendMode.srcIn,
          ),
        ),
      ),
      tooltip: S.of(context).openOnYouTube,
    );
  }
}

/// Dynamic NewPipe channel view with tabs based on available channel tabs
class _NewPipeChannelView extends StatefulWidget {
  const _NewPipeChannelView({
    required this.channelInfo,
    required this.channelId,
    required this.avatarUrl,
    required this.width,
    required this.locals,
    required this.state,
    required this.isSubscribed,
  });

  final NewPipeChannelResp channelInfo;
  final String channelId;
  final String? avatarUrl;
  final double width;
  final S locals;
  final ChannelState state;
  final bool isSubscribed;

  @override
  State<_NewPipeChannelView> createState() => _NewPipeChannelViewState();
}

class _NewPipeChannelViewState extends State<_NewPipeChannelView>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  late List<NewPipeChannelTab> _availableTabs;

  /// MeetTube-style header enrichment: @handle, the localized subscriber
  /// line, the video-count line and the channel's short bio.
  NewPipeChannelHeaderInfo? _headerInfo;
  bool _headerInfoRequested = false;
  bool _bioExpanded = false;

  @override
  void initState() {
    super.initState();
    _initializeTabs();
    _fetchHeaderInfo();
  }

  Future<void> _fetchHeaderInfo() async {
    if (_headerInfoRequested) return;
    _headerInfoRequested = true;
    final id = widget.channelInfo.id ?? widget.channelId;
    if (id.isEmpty) return;
    final info = await NewPipeChannel.getChannelHeaderInfo(id);
    if (!mounted) return;
    setState(() => _headerInfo = info);
  }

  void _toggleSubscribe() {
    final subscribed = widget.isSubscribed;
    if (subscribed) {
      BlocProvider.of<SubscribeBloc>(context)
          .add(SubscribeEvent.deleteSubscribeInfo(id: widget.channelId));
    } else {
      BlocProvider.of<SubscribeBloc>(context).add(
          SubscribeEvent.addSubscribe(
              channelInfo: Subscribe(
                  id: widget.channelId,
                  channelName:
                      widget.channelInfo.name ?? widget.locals.noUploaderName,
                  isVerified: widget.channelInfo.isVerified ?? false,
                  avatarUrl:
                      widget.channelInfo.avatarUrl ?? widget.avatarUrl)));
    }
    // Mirror the toggle to the signed-in account (TV OAuth2 / FUTO cookies),
    // the same way the watch page's subscribe row does.
    FutoAccountSyncService.instance.syncSubscribeChannel(
      channelId: widget.channelId,
      subscribe: !subscribed,
      ytService: BlocProvider.of<SettingsBloc>(context).state.ytService,
    );
  }

  void _initializeTabs() {
    // Get available tabs from channel info
    _availableTabs = widget.channelInfo.tabs ?? [];

    // If no tabs available, default to showing just videos
    if (_availableTabs.isEmpty) {
      _availableTabs = [
        NewPipeChannelTab(
            name: 'videos', url: null, id: null, contentFilters: ['videos'])
      ];
    }

    // Initialize tab controller with the number of available tabs
    _tabController = TabController(length: _availableTabs.length, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  /// MeetTube-inspired channel header: banner, then avatar + name + verified
  /// badge, the @handle, the localized subscriber line with the video count,
  /// a wide subscribe pill mirrored to the account, and the short bio that
  /// expands on tap.
  Widget _buildChannelHeader(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final info = widget.channelInfo;
    final avatar = info.avatarUrl ?? widget.avatarUrl;
    final headerInfo = _headerInfo;

    // Subscriber line: prefer InnerTube's localized text ("12,7 mi de
    // inscritos"); fall back to compact-formatting the extractor's raw count.
    final subscriberText = (headerInfo?.subscriberText?.isNotEmpty ?? false)
        ? headerInfo!.subscriberText
        : (info.subscriberCount != null && info.subscriberCount! > 0
            ? '${formatCount(info.subscriberCount.toString())} '
                '${widget.locals.channelSubscribers(info.subscriberCount!)}'
            : null);
    final metaLine = [
      if (subscriberText != null && subscriberText.isNotEmpty) subscriberText,
      if (headerInfo?.videoCountText?.isNotEmpty ?? false)
        headerInfo!.videoCountText!,
    ].join('  •  ');
    final handle = (headerInfo?.handle?.isNotEmpty ?? false)
        ? headerInfo!.handle
        : null;
    final bio = (headerInfo?.description?.isNotEmpty ?? false)
        ? headerInfo!.description
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ChannelBannerWidget(
          width: widget.width,
          name: info.name,
          bannerUrl: info.bannerUrl,
        ),
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              _ChannelAvatar(url: avatar, name: info.name),
              AppSpacing.width12,
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            info.name ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        if (info.isVerified ?? false) ...[
                          AppSpacing.width4,
                          Icon(Icons.verified, color: scheme.primary, size: 18),
                        ],
                      ],
                    ),
                    if (metaLine.isNotEmpty)
                      Text(
                        metaLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 12.5,
                        ),
                      ),
                    if (handle != null)
                      Text(
                        handle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 12.5,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        // Wide subscribe pill (MeetTube proportions), mirrored to the account.
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: SizedBox(
            width: double.infinity,
            height: 46,
            child: Material(
              color: widget.isSubscribed
                  ? scheme.surfaceContainerHigh
                  : scheme.primary,
              borderRadius: AppRadius.borderFull,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: _toggleSubscribe,
                child: Center(
                  child: widget.isSubscribed
                      ? Icon(
                          Icons.check_rounded,
                          color: scheme.onSurfaceVariant,
                          size: 22,
                        )
                      : Text(
                          widget.locals.subscribe,
                          style: TextStyle(
                            color: scheme.onPrimary,
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                ),
              ),
            ),
          ),
        ),
        if (bio != null && bio.trim().isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
            child: GestureDetector(
              onTap: () => setState(() => _bioExpanded = !_bioExpanded),
              child: Text(
                bio,
                maxLines: _bioExpanded ? null : 2,
                overflow: _bioExpanded
                    ? TextOverflow.visible
                    : TextOverflow.ellipsis,
                style: TextStyle(
                  color: scheme.onSurfaceVariant,
                  fontSize: 13.5,
                  height: 1.3,
                ),
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),
      ],
    );
  }

  String _getTabDisplayName(String? tabName) {
    if (tabName == null) return widget.locals.videos;
    switch (tabName.toLowerCase()) {
      case 'videos':
        return widget.locals.videos;
      case 'shorts':
        return widget.locals.shorts;
      case 'playlists':
        return widget.locals.playlists;
      case 'livestreams':
      case 'live':
        return 'Livestreams';
      case 'channels':
        return 'Channels';
      case 'albums':
        return 'Albums';
      case 'releases':
        return 'Releases';
      default:
        // Capitalize first letter
        return tabName[0].toUpperCase() + tabName.substring(1);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
          automaticallyImplyLeading: true,
          title: Text(
            widget.channelInfo.name ?? '',
            style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                  fontWeight: FontWeight.bold,
                  fontSize: 20,
                ),
          ),
          actions: [
            _buildCompactYouTubeButton(
              context,
              '$kYTChannelUrl${widget.channelInfo.id}',
            ),
            const SizedBox(width: 8),
          ]),
      body: SafeArea(
          child: NestedScrollView(
        headerSliverBuilder: (context, innerBoxIsScrolled) => [
          SliverToBoxAdapter(
            child: _buildChannelHeader(context),
          ),
          SliverPersistentHeader(
            pinned: true,
            delegate: _SliverTabBarDelegate(
              TabBar(
                controller: _tabController,
                dividerColor: Colors.transparent,
                isScrollable: _availableTabs.length > 3,
                // M3's scrollable default (startOffset) leaves a ~52px gap
                // before the first tab.
                tabAlignment: _availableTabs.length > 3
                    ? TabAlignment.start
                    : TabAlignment.fill,
                tabs: _availableTabs.map((tab) {
                  return Tab(text: _getTabDisplayName(tab.name));
                }).toList(),
              ),
            ),
          ),
        ],
        body: TabBarView(
          controller: _tabController,
          children: _availableTabs.map((tab) {
            final tabName = tab.name?.toLowerCase() ?? 'videos';

            // First tab (usually videos) uses the initial videos from channel response
            if (_availableTabs.indexOf(tab) == 0) {
              return NewPipeChannelRelatedVideoSection(
                channelId: widget.channelId,
                locals: widget.locals,
                state: widget.state,
                channelInfo: widget.channelInfo,
                channelAvatarUrl:
                    widget.channelInfo.avatarUrl ?? widget.avatarUrl,
              );
            }

            // Other tabs load content dynamically
            return NewPipeChannelTabContent(
              tabs: widget.channelInfo.tabs,
              tabName: tabName,
              locals: widget.locals,
              channelId: widget.channelId,
              channelName: widget.channelInfo.name,
              channelAvatarUrl:
                  widget.channelInfo.avatarUrl ?? widget.avatarUrl,
            );
          }).toList(),
        ),
      )),
    );
  }

  /// Compact YouTube button for AppBar
  Widget _buildCompactYouTubeButton(BuildContext context, String url) {
    return IconButton(
      onPressed: () async => await urlLaunchWithSettings(context, url),
      icon: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [
              Color(0xFFFF0000), // YouTube red
              Color(0xFFCC0000), // Darker red
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(8),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFFFF0000).withValues(alpha: 0.25),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: SvgPicture.asset(
          'assets/icons/youtube.svg',
          height: 18,
          width: 18,
          colorFilter: const ColorFilter.mode(
            Colors.white,
            BlendMode.srcIn,
          ),
        ),
      ),
      tooltip: S.of(context).openOnYouTube,
    );
  }
}

class _SliverTabBarDelegate extends SliverPersistentHeaderDelegate {
  final TabBar tabBar;

  _SliverTabBarDelegate(this.tabBar);

  @override
  double get minExtent => tabBar.preferredSize.height;

  @override
  double get maxExtent => tabBar.preferredSize.height;

  @override
  Widget build(
      BuildContext context, double shrinkOffset, bool overlapsContent) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      color: isDark ? Colors.black : Colors.white,
      child: tabBar,
    );
  }

  @override
  bool shouldRebuild(_SliverTabBarDelegate oldDelegate) {
    return false;
  }
}

class ChannelBannerWidget extends StatelessWidget {
  const ChannelBannerWidget({
    super.key,
    required double width,
    required this.bannerUrl,
    required this.name,
  }) : _width = width;

  final double _width;
  final String? bannerUrl;
  final String? name;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 10, right: 10),
      child: Container(
          width: _width,
          height: 100,
          decoration: BoxDecoration(
              image: bannerUrl == null
                  ? null
                  : DecorationImage(
                      image: cachedThumbnailProvider(bannerUrl!),
                      fit: BoxFit.cover),
              color: Colors.black.withValues(alpha: 0.9),
              borderRadius: BorderRadius.circular(10)),
          child: bannerUrl == null
              ? Center(
                  child: FittedBox(
                  fit: BoxFit.contain,
                  child: Text(
                    name!,
                    style: Theme.of(context).textTheme.headlineMedium!.copyWith(
                        fontWeight: FontWeight.bold,
                        color: Theme.of(context).primaryColorLight),
                  ),
                ))
              : null),
    );
  }
}

/// The channel page's big round avatar with the fallback-initial pattern the
/// app's subscribe rows use.
class _ChannelAvatar extends StatelessWidget {
  const _ChannelAvatar({required this.url, required this.name});

  final String? url;
  final String? name;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final normalized = (url != null && url!.trim().isNotEmpty)
        ? normalizeImageUrl(url!)
        : '';
    Widget fallback = Container(
      width: 56,
      height: 56,
      color: scheme.surfaceContainerHighest,
      alignment: Alignment.center,
      child: Text(
        (name?.trim().isNotEmpty ?? false)
            ? name!.trim().characters.first.toUpperCase()
            : '?',
        style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w700,
            ),
      ),
    );
    if (normalized.isEmpty) return ClipOval(child: fallback);
    return Container(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      padding: const EdgeInsets.all(1.5),
      child: ClipOval(
        child: CachedNetworkImage(
          imageUrl: normalized,
          width: 56,
          height: 56,
          fit: BoxFit.cover,
          memCacheWidth: 168,
          memCacheHeight: 168,
          placeholder: (_, __) => ClipOval(child: fallback),
          errorWidget: (_, __, ___) => ClipOval(child: fallback),
        ),
      ),
    );
  }
}
