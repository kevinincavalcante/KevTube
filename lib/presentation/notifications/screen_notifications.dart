import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/kev_theme.dart';
import 'package:fluxtube/infrastructure/grayjay/grayjay_channel.dart';
import 'package:fluxtube/widgets/thumbnail_image.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum _NotificationFilter { all, comments, mentions }

/// YouTube's official notification inbox (MeeTube-style):
/// **Todas / Comentários / Menções**, grouped by **Hoje / Esta semana /
/// Mais antigas**, with incremental `ctoken` pagination backed by Web cookies
/// + `SAPISIDHASH` (OAuth2 TV is refused this endpoint by YouTube).
class ScreenNotifications extends StatefulWidget {
  const ScreenNotifications({super.key});

  @override
  State<ScreenNotifications> createState() => _ScreenNotificationsState();
}

class _ScreenNotificationsState extends State<ScreenNotifications> {
  static const _readPrefsKey = 'kevtube_read_notifications';
  static const _maxStoredReadKeys = 300;

  final ScrollController _scrollController = ScrollController();

  List<YouTubeNotificationItem> _items = const [];
  final Set<String> _seenTokens = {};
  final Set<String> _readKeys = {};
  String? _nextToken;
  bool _loading = true;
  bool _loadingMore = false;
  bool _needsWebLogin = false;
  bool _signingIn = false;
  String? _error;
  _NotificationFilter _filter = _NotificationFilter.all;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _init();
  }

  Future<void> _init() async {
    await _loadReadKeys();
    if (!mounted) return;
    await _load(reset: true);
  }

  Future<void> _loadReadKeys() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_readPrefsKey) ?? const [];
      _readKeys
        ..clear()
        ..addAll(saved);
    } catch (_) {
      // Best effort local read state.
    }
  }

  Future<void> _saveReadKeys() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = _readKeys.toList();
      final trimmed = list.length > _maxStoredReadKeys
          ? list.sublist(list.length - _maxStoredReadKeys)
          : list;
      await prefs.setStringList(_readPrefsKey, trimmed);
    } catch (_) {
      // Best effort.
    }
  }

  YouTubeNotificationItem _applyLocalReadState(YouTubeNotificationItem item) {
    if (item.unread && _readKeys.contains(item.readKey)) {
      return item.copyWith(unread: false);
    }
    return item;
  }

  void _markAsRead(YouTubeNotificationItem item) {
    final key = item.readKey;
    final changed = item.unread || !_readKeys.contains(key);
    if (changed) {
      _readKeys.add(key);
      _saveReadKeys();
      setState(() {
        _items = _items
            .map((e) => e.readKey == key ? e.copyWith(unread: false) : e)
            .toList(growable: false);
      });
    }
    if (item.recordParams != null && item.recordParams!.isNotEmpty) {
      GrayJayChannel.markNotificationRead(item.recordParams);
    }
  }

  void _markAllAsRead() {
    final unread = _items.where((e) => e.unread).toList(growable: false);
    if (unread.isEmpty) return;
    for (final item in unread) {
      _readKeys.add(item.readKey);
      if (item.recordParams != null && item.recordParams!.isNotEmpty) {
        GrayJayChannel.markNotificationRead(item.recordParams);
      }
    }
    _saveReadKeys();
    setState(() {
      _items = _items.map((e) => e.copyWith(unread: false)).toList(growable: false);
    });
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_loadingMore || _nextToken == null || _needsWebLogin) return;
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 400) {
      _load(reset: false);
    }
  }

  Future<void> _load({required bool reset}) async {
    if (reset) {
      setState(() {
        _loading = true;
        _loadingMore = false;
        _error = null;
        _nextToken = null;
        _seenTokens.clear();
      });
    } else {
      final token = _nextToken;
      if (token == null || token.isEmpty || _loadingMore) return;
      setState(() => _loadingMore = true);
    }

    try {
      final page = await GrayJayChannel.getNotifications(
        ctoken: reset ? null : _nextToken,
      );
      if (!mounted) return;
      String? next = page.nextToken?.trim();
      if (next != null && (next.isEmpty || !_seenTokens.add(next))) {
        next = null;
      }
      final mapped = page.items.map(_applyLocalReadState).toList();
      setState(() {
        _needsWebLogin = page.needsWebLogin;
        _items = reset ? mapped : [..._items, ...mapped];
        _nextToken = mapped.isEmpty ? null : next;
        _loading = false;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (reset) _error = e.toString();
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  Future<void> _signInWeb() async {
    setState(() => _signingIn = true);
    try {
      final ok = await GrayJayChannel.startLogin();
      if (!mounted) return;
      if (ok) {
        await _load(reset: true);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Erro ao abrir login: $e'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) setState(() => _signingIn = false);
    }
  }

  List<YouTubeNotificationItem> _filteredItems() {
    return switch (_filter) {
      _NotificationFilter.all => _items,
      _NotificationFilter.comments =>
        _items.where((e) => e.comment).toList(growable: false),
      _NotificationFilter.mentions =>
        _items.where((e) => e.mention).toList(growable: false),
    };
  }

  /// Classifies YouTube's relative age text (`há 2 h`, `3 days ago`, etc.):
  /// 0 = Hoje, 1 = Esta semana, 2 = Mais antigas.
  static int _bucketFor(String raw) {
    final text = raw.trim().toLowerCase();
    if (text.isEmpty) return 0;
    if (text.contains('seg') ||
        text.contains('sec') ||
        text.contains('min') ||
        text.contains('hora') ||
        text.contains('hour') ||
        text.contains('agora') ||
        text.contains('just now') ||
        text.contains('hoje') ||
        text.contains('today')) {
      return 0;
    }
    final numMatch = RegExp(r'(\d+)').firstMatch(text);
    final n = int.tryParse(numMatch?.group(1) ?? '') ?? 0;
    if (text.contains('dia') || text.contains('day') || text.contains('ontem') || text.contains('yesterday')) {
      return (n <= 1 && (text.contains('ontem') || text.contains('yesterday') || n == 0))
          ? 0
          : (n < 7 ? 1 : 2);
    }
    if (text.contains('sem') || text.contains('week')) {
      return n <= 1 ? 1 : 2;
    }
    return 2;
  }

  void _openItem(YouTubeNotificationItem item) {
    _markAsRead(item);
    final vid = item.videoId;
    if (vid != null && vid.isNotEmpty) {
      context.pushNamed(
        'watch',
        pathParameters: {
          'videoId': vid,
          'channelId': item.postChannelId?.isNotEmpty == true
              ? item.postChannelId!
              : 'unknown',
        },
        queryParameters: {
          if (item.comment) 'openComments': '1',
        },
      );
      return;
    }
    final ch = item.postChannelId;
    if (ch != null && ch.isNotEmpty) {
      context.pushNamed('channel', pathParameters: {'channelId': ch});
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final bg = isDark ? KevTheme.canvas : scheme.surface;

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        title: const Text(
          'Notificações',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        backgroundColor: bg,
        surfaceTintColor: Colors.transparent,
        actions: [
          if (_items.any((e) => e.unread))
            IconButton(
              tooltip: 'Marcar todas como lidas',
              onPressed: _markAllAsRead,
              icon: const Icon(Icons.done_all_rounded),
            ),
        ],
      ),
      body: Column(
        children: [
          if (!_needsWebLogin && _error == null)
            SizedBox(
              height: 48,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                  vertical: 6,
                ),
                children: [
                  _FilterPill(
                    label: 'Todas',
                    selected: _filter == _NotificationFilter.all,
                    onTap: () =>
                        setState(() => _filter = _NotificationFilter.all),
                  ),
                  AppSpacing.width8,
                  _FilterPill(
                    label: 'Comentários',
                    selected: _filter == _NotificationFilter.comments,
                    onTap: () =>
                        setState(() => _filter = _NotificationFilter.comments),
                  ),
                  AppSpacing.width8,
                  _FilterPill(
                    label: 'Menções',
                    selected: _filter == _NotificationFilter.mentions,
                    onTap: () =>
                        setState(() => _filter = _NotificationFilter.mentions),
                  ),
                ],
              ),
            ),
          Expanded(
            child: _buildBody(context, isDark),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context, bool isDark) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: KevTheme.accent),
      );
    }

    if (_needsWebLogin) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xxl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.notifications_none_rounded,
                size: 56,
                color: KevTheme.accent.withValues(alpha: 0.8),
              ),
              AppSpacing.height16,
              Text(
                'Conecte sua conta Web',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              AppSpacing.height8,
              Text(
                'A caixa de entrada oficial do YouTube (novos vídeos, comentários e menções) requer o login Web — o login OAuth2 TV é recusado pelo YouTube nesse endpoint.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              AppSpacing.height20,
              FilledButton.icon(
                onPressed: _signingIn ? null : _signInWeb,
                style: FilledButton.styleFrom(
                  backgroundColor: KevTheme.accent,
                  foregroundColor: Colors.white,
                ),
                icon: _signingIn
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.login_rounded),
                label: const Text('Conectar conta Web (YouTube)'),
              ),
            ],
          ),
        ),
      );
    }

    if (_error != null && _items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xxl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Não foi possível carregar as notificações.',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              AppSpacing.height8,
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              AppSpacing.height16,
              FilledButton(
                onPressed: () => _load(reset: true),
                style: FilledButton.styleFrom(
                  backgroundColor: KevTheme.accent,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Tentar novamente'),
              ),
            ],
          ),
        ),
      );
    }

    final filtered = _filteredItems();
    if (filtered.isEmpty) {
      return RefreshIndicator(
        color: KevTheme.accent,
        onRefresh: () => _load(reset: true),
        child: ListView(
          children: [
            const SizedBox(height: 120),
            Icon(
              Icons.notifications_off_outlined,
              size: 48,
              color: scheme.onSurfaceVariant,
            ),
            AppSpacing.height12,
            Text(
              'Nenhuma notificação aqui.',
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }

    // Build flat list with date group headers: Hoje / Esta semana / Mais antigas.
    const labels = ['Hoje', 'Esta semana', 'Mais antigas'];
    final rows = <Object>[];
    int? currentBucket;
    for (final item in filtered) {
      final b = _bucketFor(item.time);
      if (currentBucket == null || b > currentBucket) {
        currentBucket = b;
        rows.add(labels[b]);
      }
      rows.add(item);
    }

    return RefreshIndicator(
      color: KevTheme.accent,
      onRefresh: () => _load(reset: true),
      child: ListView.builder(
        controller: _scrollController,
        padding: EdgeInsets.only(
          bottom: MediaQuery.paddingOf(context).bottom + 24,
        ),
        itemCount: rows.length + (_loadingMore ? 1 : 0),
        itemBuilder: (context, index) {
          if (index >= rows.length) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
              child: Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: KevTheme.accent,
                  ),
                ),
              ),
            );
          }

          final entry = rows[index];
          if (entry is String) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.lg,
                AppSpacing.lg,
                AppSpacing.xs,
              ),
              child: Text(
                entry.toUpperCase(),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.7,
                  fontSize: 11,
                ),
              ),
            );
          }

          final item = entry as YouTubeNotificationItem;
          return _NotificationTile(
            item: item,
            isDark: isDark,
            onTap: () => _openItem(item),
          );
        },
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: Colors.transparent,
      borderRadius: AppRadius.borderFull,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: selected
                ? KevTheme.accent
                : (isDark
                    ? KevTheme.surface
                    : Colors.black.withValues(alpha: 0.06)),
            borderRadius: AppRadius.borderFull,
            border: Border.all(
              color: selected
                  ? KevTheme.accent
                  : (isDark
                      ? KevTheme.borderSubtle
                      : Colors.black.withValues(alpha: 0.08)),
            ),
          ),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected
                    ? Colors.white
                    : (isDark ? KevTheme.textPrimary : Colors.black87),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NotificationTile extends StatelessWidget {
  const _NotificationTile({
    required this.item,
    required this.isDark,
    required this.onTap,
  });

  final YouTubeNotificationItem item;
  final bool isDark;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final avatarUrl =
        item.avatar != null && item.avatar!.trim().isNotEmpty
            ? normalizeImageUrl(item.avatar!)
            : '';
    final thumbUrl =
        item.thumb != null && item.thumb!.trim().isNotEmpty
            ? normalizeImageUrl(item.thumb!)
            : '';
    final clickable = (item.videoId != null && item.videoId!.isNotEmpty) ||
        (item.postChannelId != null && item.postChannelId!.isNotEmpty);

    return InkWell(
      onTap: clickable ? onTap : null,
      child: Container(
        color: item.unread
            ? KevTheme.accent.withValues(alpha: isDark ? 0.08 : 0.06)
            : Colors.transparent,
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.md,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 48,
              child: Row(
                children: [
                  SizedBox(
                    width: 8,
                    child: item.unread
                        ? Container(
                            width: 6,
                            height: 6,
                            decoration: const BoxDecoration(
                              color: KevTheme.accent,
                              shape: BoxShape.circle,
                            ),
                          )
                        : null,
                  ),
                  ClipOval(
                    child: avatarUrl.isNotEmpty
                        ? CachedNetworkImage(
                            imageUrl: avatarUrl,
                            width: 38,
                            height: 38,
                            fit: BoxFit.cover,
                            memCacheWidth: 114,
                            memCacheHeight: 114,
                            placeholder: (_, __) => Container(
                              width: 38,
                              height: 38,
                              color: scheme.surfaceContainerHighest,
                            ),
                            errorWidget: (_, __, ___) => Container(
                              width: 38,
                              height: 38,
                              color: scheme.surfaceContainerHighest,
                              child: Icon(
                                Icons.person_rounded,
                                size: 20,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          )
                        : Container(
                            width: 38,
                            height: 38,
                            color: scheme.surfaceContainerHighest,
                            child: Icon(
                              Icons.notifications_rounded,
                              size: 20,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                  ),
                ],
              ),
            ),
            AppSpacing.width8,
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.text,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontSize: 13.5,
                      height: 1.32,
                      fontWeight:
                          item.unread ? FontWeight.w600 : FontWeight.w400,
                      color: isDark ? KevTheme.textPrimary : Colors.black87,
                    ),
                  ),
                  if (item.time.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      item.time,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (thumbUrl.isNotEmpty) ...[
              AppSpacing.width12,
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: CachedNetworkImage(
                  imageUrl: thumbUrl,
                  width: 84,
                  height: 48,
                  fit: BoxFit.cover,
                  memCacheWidth: 252,
                  placeholder: (_, __) => Container(
                    width: 84,
                    height: 48,
                    color: scheme.surfaceContainerHighest,
                  ),
                  errorWidget: (_, __, ___) => Container(
                    width: 84,
                    height: 48,
                    color: scheme.surfaceContainerHighest,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
