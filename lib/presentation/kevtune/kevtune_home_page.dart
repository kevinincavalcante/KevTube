import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/domain/kevtune/kevtune_models.dart';
import 'package:fluxtube/infrastructure/kevtune/kevtune_channel.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_widgets.dart';

class KevTuneHomePage extends StatefulWidget {
  const KevTuneHomePage({super.key});

  @override
  State<KevTuneHomePage> createState() => _KevTuneHomePageState();
}

class _KevTuneHomePageState extends State<KevTuneHomePage> {
  final ScrollController _scrollController = ScrollController();

  List<KevTuneShelf> _shelves = const [];
  List<KevTuneChip> _chips = const [];
  String? _selectedChipParams;
  String? _nextPage;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _load(refresh: true);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_loadingMore || _nextPage == null) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 500) {
      _loadMore();
    }
  }

  Future<void> _load({bool refresh = false, String? chipParams, bool clearChip = false}) async {
    setState(() {
      _loading = true;
      _error = null;
      if (clearChip) {
        _selectedChipParams = null;
      } else if (chipParams != null) {
        _selectedChipParams =
            _selectedChipParams == chipParams ? null : chipParams;
      } else if (refresh) {
        _nextPage = null;
      }
    });
    try {
      final page = await KevTuneChannel.getHome(params: _selectedChipParams);
      if (!mounted) return;
      setState(() {
        _shelves = page.shelves;
        if (_selectedChipParams == null && page.chips.isNotEmpty) {
          _chips = page.chips;
        }
        _nextPage = page.nextPage;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    final token = _nextPage;
    if (token == null) return;
    setState(() => _loadingMore = true);
    try {
      final page = await KevTuneChannel.getHome(continuation: token);
      if (!mounted) return;
      setState(() {
        _shelves = [..._shelves, ...page.shelves];
        _nextPage = page.nextPage;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.paddingOf(context).top + 64;
    final bottomPad = MediaQuery.paddingOf(context).bottom + 178;

    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white),
      );
    }

    if (_error != null && _shelves.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xxl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.wifi_off_rounded, size: 42),
              AppSpacing.height12,
              Text(
                'Não foi possível conectar ao YouTube Music.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              AppSpacing.height8,
              Text(
                _error!,
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              AppSpacing.height16,
              FilledButton.icon(
                onPressed: () => _load(refresh: true),
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: Colors.black,
                ),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Tentar novamente'),
              ),
            ],
          ),
        ),
      );
    }

    return RefreshIndicator(
      color: Colors.white,
      backgroundColor: const Color(0xFF1A1A20),
      onRefresh: () => _load(refresh: true),
      child: ListView(
        controller: _scrollController,
        padding: EdgeInsets.only(top: topPad, bottom: bottomPad),
        children: [
          if (_chips.isNotEmpty) _buildChipCapsule(context),
          for (var i = 0; i < _shelves.length; i++)
            KevTuneShelfView(
              shelf: _shelves[i],
              isFirstLead: i == 0 && !_shelves[i].allSongs,
            ),
          if (_loadingMore)
            const Padding(
              padding: EdgeInsets.all(AppSpacing.xl),
              child: Center(
                child: CircularProgressIndicator(color: Colors.white),
              ),
            ),
        ],
      ),
    );
  }

  /// MeeTune-style continuous frosted glass capsule holding every mood chip,
  /// with the active chip rendered as a solid white pill with black text.
  Widget _buildChipCapsule(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xs,
        AppSpacing.lg,
        AppSpacing.xs,
      ),
      child: ClipRRect(
        borderRadius: AppRadius.borderFull,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: Container(
            height: 46,
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.06)
                  : Colors.black.withValues(alpha: 0.05),
              borderRadius: AppRadius.borderFull,
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.14)
                    : Colors.black.withValues(alpha: 0.1),
              ),
            ),
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                _CapsuleChip(
                  label: 'Tudo',
                  selected: _selectedChipParams == null,
                  isDark: isDark,
                  onTap: () {
                    if (_selectedChipParams != null) {
                      _load(clearChip: true);
                    }
                  },
                ),
                for (final chip in _chips)
                  _CapsuleChip(
                    label: chip.title,
                    selected: _selectedChipParams == chip.params,
                    isDark: isDark,
                    onTap: () => _load(chipParams: chip.params),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CapsuleChip extends StatelessWidget {
  const _CapsuleChip({
    required this.label,
    required this.selected,
    required this.isDark,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool isDark;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bgColor = selected
        ? (isDark ? Colors.white : Colors.black)
        : Colors.transparent;
    final fgColor = selected
        ? (isDark ? Colors.black : Colors.white)
        : (isDark ? Colors.white : Colors.black87);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: AppRadius.borderFull,
        ),
        child: Text(
          label,
          style: TextStyle(
            color: fgColor,
            fontSize: 13.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
