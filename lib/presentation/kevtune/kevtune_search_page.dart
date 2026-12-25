import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/settings/settings_bloc.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/di/injectable.dart';
import 'package:fluxtube/domain/kevtune/kevtune_models.dart';
import 'package:fluxtube/domain/search/search_history_service.dart';
import 'package:fluxtube/infrastructure/kevtune/kevtune_channel.dart';
import 'package:fluxtube/infrastructure/smarttube/smarttube_channel.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_widgets.dart';

class KevTuneSearchPage extends StatefulWidget {
  const KevTuneSearchPage({super.key});

  @override
  State<KevTuneSearchPage> createState() => _KevTuneSearchPageState();
}

class _KevTuneSearchPageState extends State<KevTuneSearchPage> {
  final TextEditingController _controller = TextEditingController();
  Timer? _debounce;

  static const _filters = [
    ('all', 'Tudo'),
    ('songs', 'Músicas'),
    ('videos', 'Vídeos'),
    ('albums', 'Álbuns'),
    ('artists', 'Artistas'),
    ('playlists', 'Playlists'),
  ];

  String _filter = 'all';
  String _submittedQuery = '';
  List<String> _wordSuggestions = const [];
  List<KevTuneItem> _itemSuggestions = const [];
  List<KevTuneShelf> _results = const [];
  // Profile search history (MeetTube-style tags): matching entries lead the
  // typed suggestions and the whole list answers an empty field.
  List<String> _history = const [];
  // Signed-in Google account search history fetched with an empty query
  // (`music/get_search_suggestions` in Web mode, TV OAuth2 fallback otherwise).
  List<String> _accountHistory = const [];
  bool _savingHistoryEnabled = true;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _savingHistoryEnabled =
        context.read<SettingsBloc>().state.isSearchHistoryEnabled;
    _reloadHistory();
    _loadAccountHistory();
  }

  List<String> get _combinedHistory {
    final merged = <String>[..._history];
    final seen = merged.map((e) => e.trim().toLowerCase()).toSet();
    for (final q in _accountHistory) {
      final key = q.trim().toLowerCase();
      if (key.isNotEmpty && seen.add(key)) {
        merged.add(q);
      }
    }
    return merged;
  }

  Future<void> _loadAccountHistory() async {
    try {
      final auth = await KevTuneChannel.getAuthStatus();
      List<String> remote = const [];
      if (auth.mode == 'web') {
        final sug = await KevTuneChannel.getSuggestions('');
        remote = sug.words;
      } else if (auth.mode == 'tv') {
        remote = await SmartTubeChannel.getAccountSearchHistory();
      }
      if (!mounted) return;
      setState(() {
        _accountHistory =
            remote.where((q) => q.trim().isNotEmpty).toList(growable: false);
      });
    } catch (_) {
      // Offline or signed out: keep local history only.
    }
  }

  String get _profileName =>
      context.read<SettingsBloc>().state.currentProfile;

  Future<void> _reloadHistory() async {
    final settings = getIt<SearchHistoryService>().getSearchHistory(
      profileName: _profileName,
      limit: 50,
    );
    final entries = await settings;
    if (!mounted) return;
    setState(() {
      _history = entries.fold(
        (_) => const <String>[],
        (list) => list
            .map((entry) => entry.query)
            .where((query) => query.trim().isNotEmpty)
            .toList(),
      );
    });
  }

  Future<void> _saveToHistory(String query) async {
    if (!_savingHistoryEnabled) return;
    await getIt<SearchHistoryService>().addSearchQuery(
      query: query,
      profileName: _profileName,
    );
    _reloadHistory();
  }

  /// MeetTube's phone merge: past searches matching [query] lead, capped when
  /// the server also answered; server suggestions follow, deduplicated.
  List<String> _mergeWithHistory(
    List<String> history,
    List<String>? server,
    String query,
  ) {
    const historyAboveSuggestions = 3;
    final needle = query.trim().toLowerCase();
    final matches = needle.isEmpty
        ? history
        : history.where((entry) {
            final text = entry.toLowerCase();
            return text.startsWith(needle) || text.contains(' $needle');
          }).toList();

    final merged = <String>[
      ...(server != null && server.isNotEmpty
          ? matches.take(historyAboveSuggestions)
          : matches),
    ];
    for (final suggestion in server ?? const <String>[]) {
      if (!merged
          .any((entry) => entry.toLowerCase() == suggestion.toLowerCase())) {
        merged.add(suggestion);
      }
    }
    return merged;
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    if (value.trim().isEmpty) {
      setState(() {
        _wordSuggestions = const [];
        _itemSuggestions = const [];
        _results = const [];
        _submittedQuery = '';
        _error = null;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 280), () async {
      List<String> server = const [];
      List<KevTuneItem> items = const [];
      try {
        final sug = await KevTuneChannel.getSuggestions(value.trim());
        server = sug.words;
        items = sug.items;
      } catch (_) {
        // Offline or blocked: matching past searches are the only help there is.
      }
      if (!mounted || _controller.text.trim() != value.trim()) return;
      setState(() {
        _wordSuggestions = _mergeWithHistory(_combinedHistory, server, value);
        _itemSuggestions = items;
      });
    });
  }

  Future<void> _runSearch(String query, {String? filter}) async {
    final clean = query.trim();
    if (clean.isEmpty) return;
    _debounce?.cancel();
    final targetFilter = filter ?? _filter;
    FocusScope.of(context).unfocus();
    setState(() {
      _controller.text = clean;
      _controller.selection = TextSelection.collapsed(offset: clean.length);
      _submittedQuery = clean;
      _filter = targetFilter;
      _loading = true;
      _error = null;
    });
    _saveToHistory(clean);
    try {
      final shelves = await KevTuneChannel.search(clean, filter: targetFilter);
      if (!mounted) return;
      setState(() {
        _results = shelves;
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

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.paddingOf(context).top + 68;
    final bottomPad = MediaQuery.paddingOf(context).bottom + 170;
    final scheme = Theme.of(context).colorScheme;
    final showingResults = _submittedQuery.isNotEmpty;

    return ListView(
      padding: EdgeInsets.only(top: topPad, bottom: bottomPad),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: TextField(
            controller: _controller,
            textInputAction: TextInputAction.search,
            onChanged: _onQueryChanged,
            onSubmitted: _runSearch,
            decoration: InputDecoration(
              hintText: 'Músicas, álbuns, artistas...',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _controller.text.isNotEmpty
                  ? IconButton(
                      onPressed: () {
                        _controller.clear();
                        _onQueryChanged('');
                      },
                      icon: const Icon(Icons.clear_rounded),
                    )
                  : null,
              filled: true,
              fillColor: scheme.surfaceContainerHigh.withValues(alpha: 0.75),
              border: OutlineInputBorder(
                borderRadius: AppRadius.borderFull,
                borderSide: BorderSide(
                  color: Colors.white.withValues(alpha: 0.14),
                ),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: AppRadius.borderFull,
                borderSide: BorderSide(
                  color: Colors.white.withValues(alpha: 0.14),
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: AppRadius.borderFull,
                borderSide: const BorderSide(color: KevTuneColors.accent),
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 18,
                vertical: 12,
              ),
            ),
          ),
        ),
        if (showingResults) ...[
          const SizedBox(height: AppSpacing.sm),
          SizedBox(
            height: 44,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
              itemCount: _filters.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final (key, label) = _filters[index];
                final selected = _filter == key;
                return ChoiceChip(
                  label: Text(label),
                  selected: selected,
                  onSelected: (_) => _runSearch(_submittedQuery, filter: key),
                  selectedColor: KevTuneColors.accent.withValues(alpha: 0.25),
                  labelStyle: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: selected ? KevTuneColors.accent : null,
                  ),
                  side: BorderSide(
                    color: selected
                        ? KevTuneColors.accent
                        : Colors.white.withValues(alpha: 0.14),
                  ),
                );
              },
            ),
          ),
        ],
        if (_loading)
          const Padding(
            padding: EdgeInsets.all(AppSpacing.xxxl),
            child: Center(
              child: CircularProgressIndicator(color: KevTuneColors.accent),
            ),
          )
        else if (_error != null)
          Padding(
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: Text(
              _error!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.redAccent),
            ),
          )
        else if (showingResults)
          for (final shelf in _results)
            KevTuneShelfView(
              shelf: shelf,
              forceVerticalList: !shelf.top,
            )
        else if (_wordSuggestions.isNotEmpty || _itemSuggestions.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.sm),
          for (final word in _wordSuggestions)
            ListTile(
              leading: Icon(
                _combinedHistory.any(
                  (h) => h.trim().toLowerCase() == word.trim().toLowerCase(),
                )
                    ? Icons.history_rounded
                    : Icons.search_rounded,
                size: 20,
              ),
              title: Text(word),
              onTap: () => _runSearch(word),
            ),
          for (final item in _itemSuggestions)
            KevTuneSongTile(item: item),
        ] else if (_combinedHistory.isNotEmpty && _submittedQuery.isEmpty) ...[
          const SizedBox(height: AppSpacing.sm),
          for (final word in _combinedHistory)
            ListTile(
              leading: const Icon(Icons.history_rounded, size: 20),
              title: Text(word),
              onTap: () => _runSearch(word),
            ),
        ] else
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.xxl,
              vertical: AppSpacing.xxxl * 2,
            ),
            child: Column(
              children: [
                Icon(
                  Icons.graphic_eq_rounded,
                  size: 48,
                  color: KevTuneColors.accent.withValues(alpha: 0.55),
                ),
                AppSpacing.height12,
                Text(
                  'Busque suas músicas favoritas',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
