import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/core/enums.dart';
import 'package:fluxtube/domain/core/failure/main_failure.dart';
import 'package:fluxtube/domain/search/models/invidious/invidious_search_resp.dart';
import 'package:fluxtube/domain/search/models/newpipe/newpipe_search_resp.dart';
import 'package:fluxtube/domain/search/models/piped/search_resp.dart';
import 'package:fluxtube/domain/search/models/search_history.dart';
import 'package:fluxtube/domain/search/search_history_service.dart';
import 'package:fluxtube/domain/search/search_service.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:injectable/injectable.dart';

part 'search_event.dart';
part 'search_state.dart';
part 'search_bloc.freezed.dart';

@injectable
class SearchBloc extends Bloc<SearchEvent, SearchState> {
  final SearchService searchService;
  final SearchHistoryService searchHistoryService;

  // Suggestion coalescing: at most one suggestion request in flight.
  // Newer queries replace the pending one instead of queueing stale calls
  // behind the (single-mutex) GrayJay engine, where they piled up and
  // starved everything behind them (notably the Home feed).
  GetSearchSuggestion? _pendingSuggestion;
  bool _suggestionRunning = false;
  SearchBloc(
    this.searchService,
    this.searchHistoryService,
  ) : super(SearchState.initialize()) {
    on<GetSearchResult>((event, emit) async {
      emit(state.copyWith(isSuggestionDisplay: false));

      if (event.serviceType == YouTubeServices.invidious.name) {
        await _fetchInvidiousSearchResult(event, emit);
      } else if (isOnDeviceYouTubeService(event.serviceType)) {
        await _fetchNewPipeSearchResult(event, emit);
      } else {
        await _fetchPipedSearchResult(event, emit);
      }
    });

    //get suggestions (coalesced: one in flight, latest query wins)
    on<GetSearchSuggestion>((event, emit) async {
      _pendingSuggestion = event;
      if (_suggestionRunning) return;
      _suggestionRunning = true;
      try {
        while (_pendingSuggestion != null && !emit.isDone) {
          final current = _pendingSuggestion!;
          _pendingSuggestion = null;
          if (current.serviceType == YouTubeServices.invidious.name) {
            await _fetchInvidiousSearchSuggestion(current, emit);
          } else if (isOnDeviceYouTubeService(current.serviceType)) {
            await _fetchNewPipeSearchSuggestion(current, emit);
          } else {
            await _fetchPipedSearchSuggestion(current, emit);
          }
        }
      } finally {
        _suggestionRunning = false;
      }
    });

    // GET MORE SEARCH RESULT
    on<GetMoreSearchResult>((event, emit) async {
      emit(state.copyWith(isSuggestionDisplay: false));

      if (event.serviceType == YouTubeServices.invidious.name) {
        await _fetchMoreInvidiousSearchResult(event, emit);
      } else if (isOnDeviceYouTubeService(event.serviceType)) {
        await _fetchMoreNewPipeSearchResult(event, emit);
      } else {
        await _fetchMorePipedSearchResult(event, emit);
      }
    });

    // SEARCH HISTORY EVENTS
    on<GetSearchHistory>((event, emit) async {
      emit(state.copyWith(fetchSearchHistoryStatus: ApiStatus.loading));

      final result = await searchHistoryService.getSearchHistory(
        profileName: event.profileName,
        limit: event.limit,
      );

      final newState = result.fold(
        (failure) => state.copyWith(
          fetchSearchHistoryStatus: ApiStatus.error,
          searchHistory: [],
        ),
        (history) => state.copyWith(
          fetchSearchHistoryStatus: ApiStatus.loaded,
          searchHistory: history,
        ),
      );

      emit(newState);
    });

    on<SaveSearchQuery>((event, emit) async {
      final result = await searchHistoryService.addSearchQuery(
        query: event.query,
        profileName: event.profileName,
      );

      // Reload search history after saving
      result.fold(
        (failure) => null,
        (saved) async {
          add(GetSearchHistory(profileName: event.profileName));
        },
      );
    });

    on<DeleteSearchQuery>((event, emit) async {
      await searchHistoryService.deleteSearchQuery(
        query: event.query,
        profileName: event.profileName,
      );

      // Reload search history after deletion
      add(GetSearchHistory(profileName: event.profileName));
    });

    on<ClearSearchHistory>((event, emit) async {
      await searchHistoryService.clearAllSearchHistory(
        profileName: event.profileName,
      );

      emit(state.copyWith(
        searchHistory: [],
        fetchSearchHistoryStatus: ApiStatus.loaded,
      ));
    });
  }

  /// Local history for the profile, most recent first (MeetTube-style tags).
  Future<List<String>> _localHistory(String profileName) async {
    final result = await searchHistoryService.getSearchHistory(
      profileName: profileName,
      limit: 50,
    );
    return result.fold(
      (_) => const <String>[],
      (entries) => entries
          .map((entry) => entry.query)
          .where((query) => query.trim().isNotEmpty)
          .toList(),
    );
  }

  /// MeetTube's phone search-history merge (SearchServiceGates.mergeWithHistory):
  /// past searches matching the typed query lead, capped when the server also
  /// answered (all of them when it did not - including offline, where history
  /// is the only help there is); server suggestions follow, deduplicated.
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
      if (!merged.any((entry) => entry.toLowerCase() == suggestion.toLowerCase())) {
        merged.add(suggestion);
      }
    }
    return merged;
  }

  /// Success path: server suggestions with matching history on top.
  Future<SearchState> _suggestionsWithHistory(
    GetSearchSuggestion event,
    List<String> server,
  ) async {
    final history = await _localHistory(event.profileName);
    final merged = _mergeWithHistory(history, server, event.query);
    return state.copyWith(
      suggestions: merged,
      isSuggestionDisplay: true,
      fetchSuggestionStatus: ApiStatus.loaded,
    );
  }

  Future<void> _fetchPipedSearchResult(GetSearchResult event, Emitter<SearchState> emit) async {
    //loading
    emit(state.copyWith(
      result: null,
      suggestions: [],
      isSuggestionDisplay: false,
      fetchSearchResultStatus: ApiStatus.loading,
      fetchSuggestionStatus: ApiStatus.initial,
      fetchMoreSearchResultStatus: ApiStatus.initial,
    ));

    //get search details
    final _result = await searchService.getSearchResult(
        query: event.query, filter: event.filter ?? "all");

    //assign data
    final _state = _result.fold(
        (MainFailure failure) => state.copyWith(
              result: null,
              suggestions: [],
              fetchSearchResultStatus: ApiStatus.error,
            ),
        (SearchResp resp) => state.copyWith(
              result: resp,
              suggestions: [],
              fetchSearchResultStatus: ApiStatus.loaded,
            ));

    //update to ui
    emit(_state);
  }

  Future<void> _fetchInvidiousSearchResult(GetSearchResult event, Emitter<SearchState> emit) async {
    //loading
    emit(state.copyWith(
      invidiousSearchResult: [],
      invidiousSuggestionResult: [],
      isSuggestionDisplay: false,
      fetchInvidiousSearchResultStatus: ApiStatus.loading,
      fetchInvidiousSuggestionStatus: ApiStatus.initial,
      fetchMoreInvidiousSearchResultStatus: ApiStatus.initial,
    ));

    //get search details
    final _result = await searchService.getInvidiousSearchResult(
        query: event.query, type: event.filter ?? "all");

    //assign data
    final _state = _result.fold(
        (MainFailure failure) => state.copyWith(
              invidiousSearchResult: [],
              fetchInvidiousSearchResultStatus: ApiStatus.error,
            ),
        (List<InvidiousSearchResp> resp) => state.copyWith(
              invidiousSearchResult: resp,
              fetchInvidiousSearchResultStatus: ApiStatus.loaded,
            ));

    //update to ui
    emit(_state);
  }

  Future<void> _fetchPipedSearchSuggestion(
      GetSearchSuggestion event, Emitter<SearchState> emit) async {
    //loading
    emit(state.copyWith(
      result: null,
      suggestions: [],
      fetchSuggestionStatus: ApiStatus.loading,
    ));

    //get search details
    final _result = await searchService.getSearchSuggestion(query: event.query);

    //assign data
    final _state = await _result.fold(
      (MainFailure failure) async {
        // Offline help: past searches are the only suggestions there are.
        final history = await _localHistory(event.profileName);
        final merged = _mergeWithHistory(history, null, event.query);
        return state.copyWith(
          suggestions: merged,
          isSuggestionDisplay: true,
          fetchSuggestionStatus: ApiStatus.loaded,
        );
      },
      (List resp) async =>
          await _suggestionsWithHistory(event, resp.cast<String>()),
    );

    //update to ui
    emit(_state);
  }

  Future<void> _fetchInvidiousSearchSuggestion(
      GetSearchSuggestion event, Emitter<SearchState> emit) async {
    //loading
    emit(state.copyWith(
      invidiousSearchResult: [],
      invidiousSuggestionResult: [],
      fetchInvidiousSuggestionStatus: ApiStatus.loading,
    ));

    //get search details
    final _result =
        await searchService.getInvidiousSearchSuggestion(query: event.query);

    final history = await _localHistory(event.profileName);

    //assign data
    final _state = await _result.fold(
      (MainFailure failure) async {
        // Offline help: past searches are the only suggestions there are.
        final merged = _mergeWithHistory(history, null, event.query);
        return state.copyWith(
          invidiousSuggestionResult: merged,
          isSuggestionDisplay: true,
          fetchInvidiousSuggestionStatus: ApiStatus.loaded,
        );
      },
      (List resp) async {
        return state.copyWith(
          invidiousSuggestionResult:
              _mergeWithHistory(history, resp.cast<String>(), event.query),
          isSuggestionDisplay: true,
          fetchInvidiousSuggestionStatus: ApiStatus.loaded,
        );
      },
    );

    //update to ui
    emit(_state);
  }

  Future<void> _fetchMorePipedSearchResult(
      GetMoreSearchResult event, Emitter<SearchState> emit) async {
    //loading
    emit(state.copyWith(
        fetchMoreSearchResultStatus: ApiStatus.loading,
        isMoreFetchCompleted: false));

    //get search details
    final _result = await searchService.getMoreSearchResult(
        query: event.query,
        filter: event.filter ?? "all",
        nextPage: event.nextPage);

    //assign data
    final _state = _result.fold(
        (MainFailure failure) =>
            state.copyWith(fetchMoreSearchResultStatus: ApiStatus.error),
        (SearchResp resp) {
      if (resp.nextpage == null) {
        return state.copyWith(
          fetchMoreSearchResultStatus: ApiStatus.loaded,
          isMoreFetchCompleted: true,
        );
      } else if (state.result?.items != null) {
        final updatedResult = SearchResp(
          items: [...state.result!.items, ...resp.items],
          nextpage: resp.nextpage,
          suggestion: state.result!.suggestion,
          corrected: state.result!.corrected,
        );
        return state.copyWith(
            fetchMoreSearchResultStatus: ApiStatus.loaded, result: updatedResult);
      } else {
        return state;
      }
    });

    //update to ui
    emit(_state);
  }

  Future<void> _fetchMoreInvidiousSearchResult(
      GetMoreSearchResult event, Emitter<SearchState> emit) async {
    //also incriment page and pass page instead of nextPage
    emit(state.copyWith(
        fetchMoreInvidiousSearchResultStatus: ApiStatus.loading,
        isMoreInvidiousFetchCompleted: false));

    //get search details
    final _result = await searchService.getMoreInvidiousSearchResult(
        query: event.query, type: event.filter ?? "all", page: state.page);

    //assign data
    final _state = _result.fold(
        (MainFailure failure) => state.copyWith(
            fetchMoreInvidiousSearchResultStatus: ApiStatus.error),
        (List<InvidiousSearchResp> resp) {
      if (resp.isEmpty) {
        return state.copyWith(
          fetchMoreInvidiousSearchResultStatus: ApiStatus.loaded,
          isMoreInvidiousFetchCompleted: true,
        );
      } else {
        final List<InvidiousSearchResp> moreSearch =
            List.from(state.invidiousSearchResult);
        moreSearch.addAll(resp);
        return state.copyWith(
            fetchMoreInvidiousSearchResultStatus: ApiStatus.loaded,
            invidiousSearchResult: moreSearch,
            page: state.page! + 1);
      }
    });

    //update to ui
    emit(_state);
  }

  // NEWPIPE

  Future<void> _fetchNewPipeSearchResult(GetSearchResult event, Emitter<SearchState> emit) async {
    //loading
    emit(state.copyWith(
      newPipeSearchResult: null,
      newPipeSuggestionResult: [],
      isSuggestionDisplay: false,
      fetchNewPipeSearchResultStatus: ApiStatus.loading,
      fetchNewPipeSuggestionStatus: ApiStatus.initial,
      fetchMoreNewPipeSearchResultStatus: ApiStatus.initial,
    ));

    //get search details
    final _result = await searchService.getNewPipeSearchResult(
        query: event.query, filter: event.filter ?? "all");

    //assign data
    final _state = _result.fold(
        (MainFailure failure) => state.copyWith(
              newPipeSearchResult: null,
              fetchNewPipeSearchResultStatus: ApiStatus.error,
            ),
        (NewPipeSearchResp resp) => state.copyWith(
              newPipeSearchResult: resp,
              fetchNewPipeSearchResultStatus: ApiStatus.loaded,
            ));

    //update to ui
    emit(_state);
  }

  Future<void> _fetchNewPipeSearchSuggestion(
      GetSearchSuggestion event, Emitter<SearchState> emit) async {
    //loading
    emit(state.copyWith(
      newPipeSearchResult: null,
      newPipeSuggestionResult: [],
      fetchNewPipeSuggestionStatus: ApiStatus.loading,
    ));

    //get search details
    final _result = await searchService.getNewPipeSearchSuggestion(query: event.query);

    final history = await _localHistory(event.profileName);

    //assign data
    final _state = await _result.fold(
      (MainFailure failure) async {
        // Offline help: past searches are the only suggestions there are.
        final merged = _mergeWithHistory(history, null, event.query);
        return state.copyWith(
          newPipeSuggestionResult: merged,
          isSuggestionDisplay: true,
          fetchNewPipeSuggestionStatus: ApiStatus.loaded,
        );
      },
      (List resp) async {
        return state.copyWith(
          newPipeSuggestionResult:
              _mergeWithHistory(history, resp.cast<String>(), event.query),
          isSuggestionDisplay: true,
          fetchNewPipeSuggestionStatus: ApiStatus.loaded,
        );
      },
    );

    //update to ui
    emit(_state);
  }

  Future<void> _fetchMoreNewPipeSearchResult(
      GetMoreSearchResult event, Emitter<SearchState> emit) async {
    //loading
    emit(state.copyWith(
        fetchMoreNewPipeSearchResultStatus: ApiStatus.loading,
        isMoreNewPipeFetchCompleted: false));

    //get search details
    final _result = await searchService.getMoreNewPipeSearchResult(
        query: event.query,
        filter: event.filter ?? "all",
        nextPage: event.nextPage ?? '');

    //assign data
    final _state = _result.fold(
        (MainFailure failure) =>
            state.copyWith(fetchMoreNewPipeSearchResultStatus: ApiStatus.error),
        (NewPipeSearchResp resp) {
      if (resp.nextPage == null) {
        return state.copyWith(
          fetchMoreNewPipeSearchResultStatus: ApiStatus.loaded,
          isMoreNewPipeFetchCompleted: true,
        );
      } else if (state.newPipeSearchResult?.items != null) {
        final updatedResult = NewPipeSearchResp(
          items: [...(state.newPipeSearchResult?.items ?? []), ...(resp.items ?? [])],
          nextPage: resp.nextPage,
          searchSuggestion: state.newPipeSearchResult?.searchSuggestion,
          isCorrectedSearch: state.newPipeSearchResult?.isCorrectedSearch,
        );
        return state.copyWith(
            fetchMoreNewPipeSearchResultStatus: ApiStatus.loaded,
            newPipeSearchResult: updatedResult);
      } else {
        return state;
      }
    });

    //update to ui
    emit(_state);
  }
}
