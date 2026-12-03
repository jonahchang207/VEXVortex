import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../config/constants.dart';
import '../models/event.dart';
import '../models/team.dart';
import '../utils/fuzzy.dart';
import '../utils/logger.dart';
import 'app_providers.dart';
import 'data_providers.dart';

class SearchResults {
  final List<Team> teams;
  final List<VexEvent> events;
  final int? activeSeasonId;
  final bool isLoading;
  final String query;

  const SearchResults({
    this.teams = const [],
    this.events = const [],
    this.activeSeasonId,
    this.isLoading = false,
    this.query = '',
  });

  bool get isEmpty => teams.isEmpty && events.isEmpty;

  bool isCurrentSeason(VexEvent e) =>
      activeSeasonId != null ? e.season.id == activeSeasonId : !e.isPast;

  /// Events in the active season (or, without season info, not-yet-finished),
  /// in time order: on now, upcoming soonest first, then finished most recent
  /// first — the order a competitor plans in.
  List<VexEvent> get currentEvents =>
      events.where(isCurrentSeason).toList()..sort(VexEvent.byTime);

  /// Everything older — searchable history.
  List<VexEvent> get pastEvents =>
      events.where((e) => !isCurrentSeason(e)).toList(growable: false);

  SearchResults copyWith({
    List<Team>? teams,
    List<VexEvent>? events,
    int? activeSeasonId,
    bool? isLoading,
    String? query,
  }) =>
      SearchResults(
        teams: teams ?? this.teams,
        events: events ?? this.events,
        activeSeasonId: activeSeasonId ?? this.activeSeasonId,
        isLoading: isLoading ?? this.isLoading,
        query: query ?? this.query,
      );
}

/// Debounced dual-source search.
///
/// The VEX API has no free-text search, so results merge two strategies:
///  1. VEX API exact lookups — team number (e.g. "1698V"), event SKU
///     (e.g. "RE-V5RC-25-1234").
///  2. Supabase fuzzy `ilike` over cached `teams.number/team_name` and
///     `events.name`.
class SearchNotifier extends StateNotifier<SearchResults> {
  final Ref _ref;
  Timer? _debounce;
  int _generation = 0;

  SearchNotifier(this._ref) : super(const SearchResults());

  void onQueryChanged(String query) {
    final q = query.trim();
    _debounce?.cancel();
    if (q.isEmpty) {
      state = const SearchResults();
      return;
    }
    state = state.copyWith(isLoading: true, query: q);
    // 1-second debounce keeps keystrokes from hammering the API.
    _debounce = Timer(AppConstants.searchDebounce, () => _run(q));
  }

  Future<void> _run(String query) async {
    final gen = ++_generation;
    final api = _ref.read(vexApiProvider);
    final supabase = _ref.read(supabaseServiceProvider);

    final looksLikeTeamNumber =
        RegExp(r'^\d{1,5}[A-Za-z]?$').hasMatch(query);
    final looksLikeSku = query.toUpperCase().startsWith('RE-');

    final teams = <int, Team>{};
    final events = <int, VexEvent>{};

    // Run every strategy concurrently; each failure degrades independently.
    Future<void> apiTeamLookup() async {
      try {
        final t = await api.getTeamByNumber(query);
        if (t != null) teams[t.id] = t;
      } catch (e) {
        log.w('API team lookup failed: $e');
      }
    }

    Future<void> apiSkuLookup() async {
      try {
        for (final e in await api.getEventsBySku(query.toUpperCase())) {
          events[e.id] = e;
        }
      } catch (e) {
        log.w('API SKU lookup failed: $e');
      }
    }

    Future<void> cachedTeamSearch() async {
      for (final t in await supabase.searchTeams(query)) {
        teams.putIfAbsent(t.id, () => t);
      }
    }

    Future<void> cachedEventSearch() async {
      for (final e in await supabase.searchEventsByName(query)) {
        events.putIfAbsent(e.id, () => e);
      }
    }

    // Fuzzy match against the in-memory index of every event from the
    // newest few seasons — finds "lobster bowl" even with the cache empty,
    // typos included. First search of a session pays the index load.
    Future<void> indexEventSearch() async {
      try {
        final index = await _ref.read(eventIndexProvider.future);
        final scored = <(double, VexEvent)>[];
        for (final e in index) {
          var s = Fuzzy.score(query, e.name);
          final locationScore = Fuzzy.score(query, e.location.display) * 0.85;
          if (locationScore > s) s = locationScore;
          if (s >= 0.55) scored.add((s, e));
        }
        scored.sort((a, b) => b.$1.compareTo(a.$1));
        for (final (_, e) in scored.take(30)) {
          events.putIfAbsent(e.id, () => e);
        }
      } catch (e) {
        log.w('Index event search failed: $e');
      }
    }

    await Future.wait([
      if (looksLikeTeamNumber) apiTeamLookup(),
      if (looksLikeSku) apiSkuLookup(),
      cachedTeamSearch(),
      cachedEventSearch(),
      indexEventSearch(),
    ]);

    if (gen != _generation || !mounted) return; // stale response

    // Past events are searchable, but the current season surfaces first;
    // newest-first within each group.
    int? activeSeasonId;
    try {
      activeSeasonId = (await _ref.read(activeSeasonProvider.future))?.id;
    } catch (_) {/* sort by date alone */}
    final sortedEvents = events.values.toList()
      ..sort((a, b) {
        final aCurrent = activeSeasonId != null
            ? a.season.id == activeSeasonId
            : !a.isPast;
        final bCurrent = activeSeasonId != null
            ? b.season.id == activeSeasonId
            : !b.isPast;
        if (aCurrent != bCurrent) return aCurrent ? -1 : 1;
        final at = a.start, bt = b.start;
        if (at == null && bt == null) return 0;
        if (at == null || bt == null) return at == null ? 1 : -1;
        return bt.compareTo(at);
      });

    if (gen != _generation || !mounted) return;
    state = SearchResults(
      teams: teams.values.toList(growable: false),
      events: sortedEvents,
      activeSeasonId: activeSeasonId,
      isLoading: false,
      query: query,
    );

    // Results are served instantly from the index/cache; refresh the top
    // hits from the API by ID in the background and write them through to
    // Supabase so the shared cache stays current (API is only queried with
    // the specific ids it supports).
    unawaited(_hydrateTopHits(sortedEvents.take(5).toList()));
  }

  Future<void> _hydrateTopHits(List<VexEvent> hits) async {
    if (hits.isEmpty) return;
    final api = _ref.read(vexApiProvider);
    final supabase = _ref.read(supabaseServiceProvider);
    final fresh = <VexEvent>[];
    for (final hit in hits) {
      try {
        fresh.add(await api.getEvent(hit.id));
      } catch (_) {/* stale copy stays; detail screen refetches anyway */}
    }
    if (fresh.isNotEmpty) {
      await supabase.upsertEvents(fresh);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }
}

final searchProvider =
    StateNotifierProvider<SearchNotifier, SearchResults>(SearchNotifier.new);
