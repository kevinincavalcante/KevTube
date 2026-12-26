import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/application.dart';
import 'package:fluxtube/core/enums.dart';
import 'package:fluxtube/core/services/log_collector.dart';
import 'package:fluxtube/domain/channel/models/newpipe/newpipe_channel_resp.dart';
import 'package:fluxtube/domain/subscribes/models/subscribe.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_related.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:fluxtube/infrastructure/grayjay/grayjay_channel.dart';
import 'package:fluxtube/infrastructure/newpipe/newpipe_channel.dart';
import 'package:fluxtube/infrastructure/smarttube/smarttube_channel.dart';
import 'package:fluxtube/presentation/main_navigation/main_navigation.dart';
import 'package:fluxtube/presentation/shorts/screen_shorts.dart';

/// Embeds Shorts as a bottom-nav tab rather than only a pushed route.
///
/// There is no general "get me a shorts feed" endpoint in NewPipeExtractor
/// (verified against the actual bundled NewPipe Extractor jar: no Shorts kiosk, no
/// Shorts search-content-filter — the only Shorts-specific surface it has
/// at all is a channel's own "Shorts" tab). So this deliberately does **not**
/// fall back to Home's personalized feed or any other shared/generic API —
/// that would just be reintroducing a dependency on something that isn't
/// actually a Shorts API. Instead it fetches directly and only from each
/// subscribed channel's Shorts tab (NewPipe only), the same API the Channel
/// screen's own Shorts tab already uses. No subscriptions (or a non-NewPipe
/// backend, which this native call doesn't support) means an honest empty
/// state rather than borrowing unrelated content to fill the tab.
class ShortsTabPage extends StatefulWidget {
  const ShortsTabPage({super.key});

  @override
  State<ShortsTabPage> createState() => _ShortsTabPageState();
}

class _ShortsTabPageState extends State<ShortsTabPage> {
  /// Bounds how many channels get a shorts-tab fetch per load, so opening
  /// this tab with a large subscription list doesn't fire dozens of
  /// sequential native extractor calls.
  static const _maxChannelsPerLoad = 8;

  bool _loading = false;
  bool _attempted = false;

  /// Whether the channel-tab aggregation has finished (successfully or not)
  /// and won't produce anything more on its own. Only once this is true do
  /// we fall back to Home's shared personalized-feed fetch — Shorts should
  /// load its own dedicated data first rather than always piggybacking on
  /// Home's (potentially unstarted) fetch as a side effect of being opened.
  bool _channelAggregationDone = false;
  bool _loadingMore = false;
  String? _grayJayNextPage;
  String? _grayJayError;
  List<ShortItem> _channelShorts = [];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_attempted) {
      _attempted = true;
      _loadFromSubscribedChannels();
    }
  }

  bool _usesGrayJayShorts(String ytService) =>
      ytService == YouTubeServices.grayjay.name ||
      ytService == YouTubeServices.smarttube.name;

  Future<void> _loadFromSubscribedChannels() async {
    final settingsState = context.read<SettingsBloc>().state;
    if (!isOnDeviceYouTubeService(settingsState.ytService)) {
      setState(() => _channelAggregationDone = true);
      return;
    }

    // When GrayJay or SmartTube is the active engine, use YouTube's real
    // Shorts feed (automatically personalized via FUTO login when signed in).
    if (_usesGrayJayShorts(settingsState.ytService)) {
      await _loadFromGrayJay();
      return;
    }

    final channels = context.read<SubscribeBloc>().state.subscribedChannels;
    if (channels.isEmpty) {
      setState(() => _channelAggregationDone = true);
      return;
    }

    setState(() => _loading = true);

    final sample = List<Subscribe>.from(channels)..shuffle();
    final picked = sample.take(_maxChannelsPerLoad).toList();

    final results = await Future.wait(
      picked.map(_fetchChannelShorts),
    );

    final combined = results.expand((list) => list).toList()..shuffle();

    if (!mounted) return;
    setState(() {
      _channelShorts = combined;
      _loading = false;
      _channelAggregationDone = true;
    });
  }

  Future<void> _loadFromGrayJay({bool showSpinner = true}) async {
    if (showSpinner) {
      setState(() {
        _loading = true;
        _grayJayError = null;
      });
    }
    final sw = Stopwatch()..start();
    try {
      NewPipeChannelResp? resp;
      String engineName = 'GrayJay';

      // 1) Primary: SmartTube TV OAuth2 Shorts (TV subscriptions/home +
      //    infinite reel_watch_sequence with `tv:` continuation).
      if (await SmartTubeChannel.getTvAuthStatus()) {
        try {
          final tvResp = await SmartTubeChannel.getTvShorts();
          if (_filterValidShorts(tvResp.videos).isNotEmpty) {
            resp = tvResp;
            engineName = 'SmartTube TV OAuth2';
          } else {
            LogCollector().log(
              'SmartTube TV OAuth2 getTvShorts() returned 0 items; falling back',
              tag: 'SHORTS',
            );
          }
        } catch (e) {
          LogCollector().log(
            'SmartTube TV OAuth2 getTvShorts() failed; falling back: $e',
            tag: 'SHORTS',
          );
        }
      }

      // 2) Secondary: SmartTube V2 (uses FUTO cookies if present).
      if (resp == null) {
        try {
          final stResp = await SmartTubeChannel.getShorts();
          if (_filterValidShorts(stResp.videos).isNotEmpty) {
            resp = stResp;
            engineName = 'SmartTube';
          } else {
            LogCollector().log(
              'SmartTube getShorts() returned 0 items; falling back to GrayJay',
              tag: 'SHORTS',
            );
          }
        } catch (e) {
          LogCollector().log(
            'SmartTube getShorts() failed; falling back to GrayJay: $e',
            tag: 'SHORTS',
          );
        }
      }

      // 3) Fallback: GrayJay.
      final resolved = resp ?? await GrayJayChannel.getShorts();
      sw.stop();
      final items = _filterValidShorts(resolved.videos);
      LogCollector().log(
        '$engineName getShorts() OK (${sw.elapsedMilliseconds}ms, '
        'items=${items.length}, hasMore=${resolved.nextPage != null})',
        tag: 'SHORTS',
      );
      if (!mounted) return;
      setState(() {
        _channelShorts = items;
        _grayJayNextPage = resolved.nextPage;
        _grayJayError = null;
        _loading = false;
        _channelAggregationDone = true;
      });
      // Immediately prefetch the next batch in the background so swiping past
      // the fast initial batch doesn't stall.
      if (resolved.nextPage != null && resolved.nextPage!.isNotEmpty) {
        _loadMoreGrayJay();
      }
    } catch (e) {
      sw.stop();
      LogCollector().log(
        'GrayJay getShorts() failed (${sw.elapsedMilliseconds}ms): $e',
        tag: 'SHORTS',
      );
      if (!mounted) return;
      setState(() {
        _grayJayError = e.toString();
        _loading = false;
        _channelAggregationDone = true;
      });
    }
  }

  Future<void> _loadMoreGrayJay() async {
    if (_loadingMore) return;
    _loadingMore = true;
    final sw = Stopwatch()..start();
    final token = _grayJayNextPage;
    final hasToken = token != null && token.isNotEmpty;
    final isTvOAuth = hasToken && token.startsWith('tv:');
    final isSmartTube = hasToken && token.startsWith('st:');
    var engineName = !hasToken
        ? 'SmartTube TV OAuth2 (re-seed)'
        : (isTvOAuth
            ? 'SmartTube TV OAuth2'
            : (isSmartTube ? 'SmartTube' : 'GrayJay'));
    try {
      NewPipeChannelResp resp;
      if (hasToken) {
        resp = isTvOAuth
            ? await SmartTubeChannel.getTvShorts(nextPage: token)
            : isSmartTube
                ? await SmartTubeChannel.getShorts(nextPage: token)
                : await GrayJayChannel.getShorts(nextPage: token);
      } else {
        // Re-seed a fresh Shorts sequence instead of stalling permanently at
        // ~15 items when YouTube stops issuing a continuation token.
        if (await SmartTubeChannel.getTvAuthStatus()) {
          resp = await SmartTubeChannel.getTvShorts();
        } else {
          resp = await SmartTubeChannel.getShorts();
          engineName = 'SmartTube (re-seed)';
        }
      }
      sw.stop();
      var incoming = _filterValidShorts(resp.videos);
      if (!mounted) return;
      final existingIds = _channelShorts.map((s) => s.id).toSet();
      var fresh = incoming.where((s) => !existingIds.contains(s.id)).toList();
      var nextToken = resp.nextPage == token ? null : resp.nextPage;

      // If the continuation ended or yielded 0 new Shorts, re-seed once
      // immediately so vertical scrolling stays genuinely endless.
      if (hasToken && (fresh.isEmpty || nextToken == null || nextToken.isEmpty)) {
        try {
          final seedResp = (await SmartTubeChannel.getTvAuthStatus())
              ? await SmartTubeChannel.getTvShorts()
              : await SmartTubeChannel.getShorts();
          final seedIncoming = _filterValidShorts(seedResp.videos);
          final seedFresh =
              seedIncoming.where((s) => !existingIds.contains(s.id)).toList();
          if (seedFresh.isNotEmpty) {
            fresh = [...fresh, ...seedFresh];
            incoming = [...incoming, ...seedIncoming];
            nextToken = seedResp.nextPage;
            engineName = '$engineName + re-seed';
          }
        } catch (_) {
          // Keep whatever came back from the primary call.
        }
      }

      LogCollector().log(
        '$engineName getShorts(nextPage) OK (${sw.elapsedMilliseconds}ms, '
        'received=${incoming.length}, added=${fresh.length}, hasMore=${nextToken != null})',
        tag: 'SHORTS',
      );
      if (!mounted) return;
      setState(() {
        _grayJayNextPage = nextToken;
        if (fresh.isNotEmpty) {
          _channelShorts = List<ShortItem>.from(_channelShorts)..addAll(fresh);
        }
      });
    } catch (e) {
      sw.stop();
      LogCollector().log(
        '$engineName getShorts(nextPage) failed (${sw.elapsedMilliseconds}ms): $e',
        tag: 'SHORTS',
      );
      // Drop dead token so the next swipe tries a fresh seed instead of looping.
      if (hasToken && mounted) {
        setState(() => _grayJayNextPage = null);
      }
    } finally {
      _loadingMore = false;
    }
  }

  List<ShortItem> _filterValidShorts(List<NewPipeRelatedStream>? raw) {
    final seen = <String>{};
    final result = <ShortItem>[];
    for (final stream in (raw ?? const <NewPipeRelatedStream>[])) {
      final item = _toShortItem(stream);
      if (item.id.isEmpty ||
          item.id == 'undefined' ||
          item.id == 'null' ||
          item.id.length < 6 ||
          !seen.add(item.id)) {
        continue;
      }
      result.add(item);
    }
    return result;
  }

  Future<List<ShortItem>> _fetchChannelShorts(Subscribe channel) async {
    try {
      final profile = await NewPipeChannel.getChannel(channel.id);
      final shortsTab = profile.tabs?.firstWhere(
        (t) => t.name?.toLowerCase() == 'shorts',
        orElse: () => NewPipeChannelTab(),
      );
      if (shortsTab?.url == null) return const [];

      final tabContent = await NewPipeChannel.getChannelTab(
        shortsTab!.url!,
        tabId: shortsTab.id,
        contentFilters: shortsTab.contentFilters,
      );
      final videos = tabContent.videos ?? const <NewPipeRelatedStream>[];
      return videos.map(_toShortItem).toList();
    } catch (_) {
      // One channel failing (private, deleted, extractor hiccup) shouldn't
      // take down the whole aggregated feed.
      return const [];
    }
  }

  /// Pull-to-refresh — re-fetches a fresh (re-shuffled) batch from the same
  /// subscribed-channels source. Deliberately doesn't touch `_loading`: that
  /// flag drives the full-screen spinner shown before any content has ever
  /// loaded, and a refresh should let [RefreshIndicator] show its own
  /// spinner while the current feed stays visible underneath, not blank the
  /// whole screen out from under the user.
  Future<void> _refresh() async {
    final settingsState = context.read<SettingsBloc>().state;
    if (!isOnDeviceYouTubeService(settingsState.ytService)) return;

    if (_usesGrayJayShorts(settingsState.ytService)) {
      await _loadFromGrayJay(showSpinner: false);
      return;
    }

    final channels = context.read<SubscribeBloc>().state.subscribedChannels;
    if (channels.isEmpty) return;

    final sample = List<Subscribe>.from(channels)..shuffle();
    final picked = sample.take(_maxChannelsPerLoad).toList();

    final results = await Future.wait(picked.map(_fetchChannelShorts));
    final combined = results.expand((list) => list).toList()..shuffle();

    if (!mounted) return;
    setState(() => _channelShorts = combined);
  }

  ShortItem _toShortItem(NewPipeRelatedStream stream) {
    final rawUrl = stream.url ?? '';
    final videoId = _extractVideoId(rawUrl);
    return ShortItem(
      id: videoId,
      title: stream.name,
      thumbnailUrl: stream.thumbnailUrl,
      uploaderName: stream.uploaderName,
      uploaderAvatar: stream.uploaderAvatarUrl,
      uploaderId: stream.uploaderUrl?.split('/').last,
      viewCount: stream.viewCount,
      duration: stream.duration,
      uploaderVerified: stream.uploaderVerified,
    );
  }

  String _extractVideoId(String url) {
    final watchMatch = RegExp(r'[?&]v=([^&#]+)').firstMatch(url);
    if (watchMatch != null) return watchMatch.group(1) ?? '';
    final shortMatch = RegExp(r'/shorts/([^/?#]+)').firstMatch(url);
    if (shortMatch != null) return shortMatch.group(1) ?? '';
    final youtuBeMatch = RegExp(r'youtu\.be/([^/?#]+)').firstMatch(url);
    if (youtuBeMatch != null) return youtuBeMatch.group(1) ?? '';
    return url.split('=').last;
  }

  @override
  Widget build(BuildContext context) {
    // The tab stays mounted in the navigation stack, so a subscription made
    // after the first load would otherwise never show up here.
    return BlocListener<SubscribeBloc, SubscribeState>(
      listenWhen: (p, c) =>
          !identical(p.subscribedChannels, c.subscribedChannels),
      listener: (context, _) {
        if (_channelShorts.isEmpty && !_loading) _loadFromSubscribedChannels();
      },
      child: _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    final locals = S.of(context);

    // Still fetching (either the initial channel-tab pass, or we haven't
    // even determined yet whether it applies) and nothing to show yet.
    if (!_channelAggregationDone || _loading) {
      return const ColoredBox(
        color: Colors.black,
        child: Center(
          child: CircularProgressIndicator(color: Colors.white),
        ),
      );
    }

    if (_channelShorts.isEmpty) {
      final isGrayJay = _usesGrayJayShorts(
        context.read<SettingsBloc>().state.ytService,
      );
      if (isGrayJay) {
        return ColoredBox(
          color: Colors.black,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _grayJayError != null
                        ? 'Falha ao carregar Shorts (GrayJay):\n$_grayJayError'
                        : 'Nenhum Short retornado pelo GrayJay.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white),
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    onPressed: () => _loadFromGrayJay(),
                    icon: const Icon(Icons.refresh),
                    label: const Text('Tentar novamente'),
                  ),
                ],
              ),
            ),
          ),
        );
      }
      return ColoredBox(
        color: Colors.black,
        child: Center(
          child: Text(
            locals.noShorts,
            style: const TextStyle(color: Colors.white),
          ),
        ),
      );
    }

    return ValueListenableBuilder<int>(
      valueListenable: indexChangeNotifier,
      builder: (context, activeTabIndex, _) {
        return ScreenShorts(
          shorts: _channelShorts,
          initialIndex: 0,
          showCloseButton: false,
          isActive: activeTabIndex == shortsTabIndex,
          onRefresh: _refresh,
          onLoadMore: _usesGrayJayShorts(
            context.read<SettingsBloc>().state.ytService,
          )
              ? _loadMoreGrayJay
              : null,
        );
      },
    );
  }
}
