import 'package:flutter/material.dart';
import 'package:fluxtube/core/animations/animations.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/domain/saved/models/local_store.dart';
import 'package:fluxtube/generated/l10n.dart';

/// The real NewPipeExtractor "kiosk" categories for YouTube (verified
/// against the bundled extractor jar — these are the exact ids
/// `YoutubeService.getKioskList()` registers, not a guess). `home` isn't a
/// kiosk at all — it's the default personalized/subscription feed this
/// screen already shows, kept as the first, normally-selected option.
///
/// No `trending` entry: the "Trending" kiosk is currently broken upstream —
/// confirmed against the real NewPipe app hitting the exact same parsing
/// failure on the latest NewPipeExtractor release (there is no newer version
/// to bump to), e.g. github.com/TeamNewPipe/NewPipe issues #13723 and
/// #13559. YouTube changed the trending page format again in a way nothing
/// upstream has caught up with yet, so there's nothing to fix on our side —
/// leaving the chip in would just be a button that always errors. Re-add it
/// once an extractor release actually fixes this.
///
/// Music (`trending_music`) and Movies & Shows (`trending_movies_and_shows`)
/// were removed for the same reason in v0.10.1: both read from YouTube
/// Charts, which now returns no items (reproduced with extractor 0.26.5 and
/// 0.27.1, IN and US). Re-add them once an extractor release fixes
/// YoutubeChartsBaseKioskExtractor.
enum HomeCategory {
  home(kioskId: null, tvBrowseId: null),
  gaming(kioskId: 'trending_gaming', tvBrowseId: 'FEtopics_gaming'),
  podcasts(kioskId: 'trending_podcasts_episodes', tvBrowseId: null),
  live(kioskId: 'live', tvBrowseId: 'FEtopics_live'),
  news(kioskId: null, tvBrowseId: 'FEtopics_news');

  const HomeCategory({required this.kioskId, required this.tvBrowseId});

  /// Null for [home] (not a kiosk — the existing feed logic applies), the
  /// exact kiosk id to pass to `NewPipeChannel.getTrending` when signed out.
  final String? kioskId;

  /// YouTube TV OAuth2 `browseId` (matching MeeTube's `BrowseApiHelper`),
  /// preferred over the anonymous NewPipe kiosk whenever signed in.
  final String? tvBrowseId;

  String label(BuildContext context, S locals) => switch (this) {
        HomeCategory.home => locals.home,
        HomeCategory.gaming => locals.categoryGaming,
        HomeCategory.podcasts => locals.categoryPodcasts,
        HomeCategory.live => locals.live,
        HomeCategory.news => switch (
            Localizations.localeOf(context).languageCode.toLowerCase()) {
          'pt' => 'Notícias',
          'es' => 'Noticias',
          _ => 'News',
        },
      };
}

/// Kind of chip shown in [HomeCategoryRow], matching MeeTube's 3-tier strip:
/// `home` (All/Início), YouTube Web personalized chips (`ytChip`), most-watched
/// channels from watch history (`channel`), and built-in fallback `topic` chips.
enum HomeChipType { home, ytChip, channel, topic }

class HomeChipItem {
  const HomeChipItem({
    required this.id,
    required this.label,
    required this.type,
    this.category,
    this.token,
    this.channelId,
  });

  final String id;
  final String label;
  final HomeChipType type;
  final HomeCategory? category;
  final String? token;
  final String? channelId;

  bool get isHome => type == HomeChipType.home;

  factory HomeChipItem.home(BuildContext context, S locals) => HomeChipItem(
        id: 'home',
        label: HomeCategory.home.label(context, locals),
        type: HomeChipType.home,
        category: HomeCategory.home,
      );

  factory HomeChipItem.topic(
    BuildContext context,
    S locals,
    HomeCategory category,
  ) =>
      HomeChipItem(
        id: 'topic:${category.name}',
        label: category.label(context, locals),
        type: HomeChipType.topic,
        category: category,
      );

  factory HomeChipItem.ytChip({
    required String title,
    required String token,
  }) =>
      HomeChipItem(
        id: 'yt:$token',
        label: title,
        type: HomeChipType.ytChip,
        token: token,
      );

  factory HomeChipItem.channel({
    required String channelId,
    required String name,
  }) =>
      HomeChipItem(
        id: 'ch:$channelId',
        label: name,
        type: HomeChipType.channel,
        channelId: channelId,
      );

  /// Mirrors MeeTube's `topChannels(history, HOME_CHIPS_MAX)`: picks the
  /// [max] channels with the most watches in [history], breaking ties in
  /// favor of the most recently watched channel.
  static List<HomeChipItem> topChannelsFromHistory(
    List<LocalStoreVideoInfo> history, {
    int max = 10,
  }) {
    if (history.isEmpty) return const [];
    final sorted = List<LocalStoreVideoInfo>.from(history)
      ..sort((a, b) => (b.time ?? DateTime(0)).compareTo(a.time ?? DateTime(0)));

    final count = <String, int>{};
    final newestName = <String, String>{};
    final newestTime = <String, DateTime>{};
    for (final v in sorted) {
      final cid = v.uploaderId?.trim() ?? '';
      final name = v.uploaderName?.trim() ?? '';
      if (cid.isEmpty || cid == 'unknown' || name.isEmpty) continue;
      count[cid] = (count[cid] ?? 0) + 1;
      newestName.putIfAbsent(cid, () => name);
      newestTime.putIfAbsent(cid, () => v.time ?? DateTime(0));
    }

    final ids = newestName.keys.toList()
      ..sort((a, b) {
        final byCount = (count[b] ?? 0).compareTo(count[a] ?? 0);
        if (byCount != 0) return byCount;
        return (newestTime[b] ?? DateTime(0))
            .compareTo(newestTime[a] ?? DateTime(0));
      });

    return ids
        .take(max)
        .map((id) => HomeChipItem.channel(channelId: id, name: newestName[id]!))
        .toList();
  }
}

/// Rounded category-selector row shown under Home's header. Combines
/// personalized YouTube Web chips (when signed in via Web cookies), the
/// user's most-watched channels from local history, and built-in fallback
/// topics when Web chips are unavailable.
class HomeCategoryRow extends StatelessWidget {
  const HomeCategoryRow({
    super.key,
    required this.chips,
    required this.selectedId,
    required this.onSelected,
  });

  final List<HomeChipItem> chips;
  final String selectedId;
  final ValueChanged<HomeChipItem> onSelected;

  @override
  Widget build(BuildContext context) {
    if (chips.isEmpty) return const SizedBox.shrink();

    return SizedBox(
      height: 34,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        itemCount: chips.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final chip = chips[index];
          return _CategoryChip(
            label: chip.label,
            selected: chip.id == selectedId,
            onTap: () => onSelected(chip),
          );
        },
      ),
    );
  }
}

class _CategoryChip extends StatelessWidget {
  const _CategoryChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return ScaleTap(
      enableHaptic: false,
      onTap: onTap,
      child: AnimatedContainer(
        duration: AppAnimations.fast,
        curve: AppAnimations.defaultCurve,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 13),
        decoration: BoxDecoration(
          color: selected
              ? theme.colorScheme.onSurface
              : theme.colorScheme.surfaceContainerHigh,
          borderRadius: AppRadius.borderFull,
        ),
        child: Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(
            fontSize: 12.5,
            color: selected
                ? theme.colorScheme.surface
                : theme.colorScheme.onSurfaceVariant,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
