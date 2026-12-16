import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/award.dart';
import '../../models/event.dart';
import '../../models/id_info.dart';
import '../../models/match.dart';
import '../../models/ranking.dart';
import '../../models/skill.dart';
import '../../models/team.dart';
import '../../providers/app_providers.dart';
import '../../providers/data_providers.dart';
import '../../providers/auth_provider.dart';
import '../../providers/event_stats_providers.dart';
import '../../providers/favorites_provider.dart';
import '../../providers/leaderboard_providers.dart';
import '../../providers/scouting_provider.dart';
import '../../providers/tournament_provider.dart';
import '../../services/advanced_stats.dart';
import '../../services/event_stats.dart';
import '../../services/forecast_service.dart';
import '../../services/prediction_service.dart';
import '../../utils/trueskill.dart';
import '../../services/vex_api_service.dart';
import '../layout/breakpoints.dart';
import '../navigation/app_nav.dart';
import '../navigation/app_routes.dart';
import '../theme/colors.dart';
import '../widgets/app_title.dart';
import '../widgets/board_motion.dart';
import '../widgets/board_tabs.dart';
import '../widgets/common.dart';
import '../widgets/detail_band.dart';
import '../widgets/dot_mesh_background.dart';
import '../widgets/export_csv.dart';
import '../widgets/flap.dart';
import '../widgets/forecast_section.dart';
import '../widgets/glass_container.dart';
import '../widgets/leaderboard_tile.dart';
import '../widgets/match_tile.dart';
import '../widgets/nested_tabs.dart';
import '../widgets/skeletons.dart';
import '../widgets/stats/event_boards.dart';
import 'auth_screen.dart';

/// One division's loads, fetched together so the on-device engine can use
/// every stat: rankings, matches (play order) and the event's skills runs.
typedef _Bundle = (List<Ranking>, List<VexMatch>, List<SkillRun>);

/// What one division's data was turned into, kept until the inputs change:
/// the engine, OPR/DPR/CCWM, the forecast and honest pre-match odds. Every
/// tab reads the same instance, so switching tabs never rebuilds the model
/// (and the 2,000-run rank simulation behind the forecast runs once).
class _Analysis {
  final Object rankings, matches, priors, params, net;
  final PredictionEngine engine;
  final AdvancedStats advanced;
  EventForecast? _forecast;
  Map<int, double>? _replay;

  _Analysis({
    required this.rankings,
    required this.matches,
    required this.priors,
    required this.params,
    required this.net,
    required this.engine,
    required this.advanced,
  });

  bool sameInputs(Object r, Object m, Object p, Object pa, Object n) =>
      identical(rankings, r) &&
      identical(matches, m) &&
      identical(priors, p) &&
      identical(params, pa) &&
      identical(net, n);
}

/// Detail page for any event: matches, rankings, teams, skills, awards, the
/// forecast and an alliance-selection (PICKS) board — plus the
/// tournament-mode entry point when the event is live today.
///
/// Pass a full [event] when you have one (home, search, team events tab), or
/// just an [eventId] (skills-run rows, award rows — the API only puts a
/// lightweight reference there) and the screen hydrates itself.
class EventDetailScreen extends ConsumerStatefulWidget {
  final VexEvent? event;
  final int? eventId;

  /// Which tab opens first: `matches`, `rankings`, `teams`, `skills`,
  /// `awards`, `forecast` or `picks` (the router passes `?tab=` through, so
  /// a link can land straight on the forecast).
  final String? initialTab;

  const EventDetailScreen(
      {super.key, this.event, this.eventId, this.initialTab})
      : assert(event != null || eventId != null,
            'Provide an event or an eventId');

  @override
  ConsumerState<EventDetailScreen> createState() => _EventDetailScreenState();
}

class _EventDetailScreenState extends ConsumerState<EventDetailScreen>
    with SingleTickerProviderStateMixin {
  static const _tabKeys = [
    'matches',
    'rankings',
    'teams',
    'skills',
    'awards',
    'forecast',
    'picks',
  ];
  static final _forecastIndex = _tabKeys.indexOf('forecast');
  static final _picksIndex = _tabKeys.indexOf('picks');

  late final TabController _tabs = TabController(
    length: _tabKeys.length,
    vsync: this,
    initialIndex: _openingTab(widget.event),
  );

  /// The tab a visit lands on: the link's `?tab=` when it names one, else
  /// Forecast for an event that hasn't finished (upcoming or live — what will
  /// happen is the question), else Matches (results are the question).
  int _openingTab(VexEvent? event) {
    final asked = _tabKeys.indexOf((widget.initialTab ?? '').toLowerCase());
    if (asked >= 0) return asked;
    if (event != null && !event.isPast) return _forecastIndex;
    return 0;
  }

  VexEvent? _event;
  Object? _loadError;
  late Future<List<Team>> _teamsFuture;
  late Future<List<SkillRun>> _skillsFuture;
  late Future<List<Award>> _awardsFuture;

  /// Selected division for the Matches/Rankings tabs (Worlds has many).
  Division? _division;
  final _matchesByDivision = <int, Future<List<VexMatch>>>{};
  final _rankingsByDivision = <int, Future<List<Ranking>>>{};
  final _rankBundles = <int, Future<_Bundle>>{};
  final _analyses = <int, _Analysis>{};
  Future<Map<int, Ranking>>? _allRankingsFuture;

  // Board sorts survive refreshes and division switches.
  RankingSort _rankSort = RankingSort.rank;
  bool _rankReversed = false;
  PickSort _pickSort = PickSort.score;
  bool _pickReversed = false;

  List<Division> get _divisions {
    final list = [..._event!.divisions]
      ..sort((a, b) => (a.order ?? 99).compareTo(b.order ?? 99));
    return list;
  }

  @override
  void initState() {
    super.initState();
    _event = widget.event;
    if (_event != null) {
      _initFutures();
    } else {
      _hydrate();
    }
  }

  /// Where this page reads from. An event running today is live data and
  /// must come straight from the server's minute-fresh cache; anything else
  /// may come from the mirror-first source.
  VexApiService get _api {
    final e = _event;
    final live = e != null && (e.isToday || e.ongoing == true);
    return live ? ref.read(liveVexApiProvider) : ref.read(vexApiProvider);
  }

  Future<void> _hydrate() async {
    if (_loadError != null) setState(() => _loadError = null);
    try {
      final event = await ref.read(vexApiProvider).getEvent(widget.eventId!);
      if (!mounted) return;
      setState(() {
        _event = event;
        _initFutures();
        // Hydrated from an id: pick the opening tab now that the dates are
        // known, unless the visitor already chose one while it loaded.
        if (_tabs.index == 0) _tabs.index = _openingTab(event);
      });
    } catch (e) {
      if (mounted) setState(() => _loadError = e);
    }
  }

  // Reads only: the server's sync daemon writes the cache tables (they are
  // read-only for the app), so nothing here writes back.
  void _initFutures() {
    final api = _api;
    final id = _event!.id;
    _teamsFuture = api.getEventTeams(id);
    _skillsFuture = api.getEventSkills(id);
    _awardsFuture = api.getEventAwards(id);
    _division = _divisions.isNotEmpty ? _divisions.first : null;
  }

  /// Re-run every load after a failure, keeping the selected division.
  void _retry() {
    final keep = _division;
    setState(() {
      _matchesByDivision.clear();
      _rankingsByDivision.clear();
      _rankBundles.clear();
      _analyses.clear();
      _allRankingsFuture = null;
      _preScheduleFuture = null;
      _initFutures();
      if (keep != null && _divisions.any((d) => d.id == keep.id)) {
        _division = keep;
      }
    });
  }

  Future<List<VexMatch>> _matchesFor(int divisionId) =>
      _matchesByDivision.putIfAbsent(
        divisionId,
        () => _api
            .getDivisionMatches(_event!.id, divisionId)
            .then((m) => [...m]..sort(VexMatch.chronological)),
      );

  Future<List<Ranking>> _rankingsFor(int divisionId) =>
      _rankingsByDivision.putIfAbsent(
        divisionId,
        () => _api.getDivisionRankings(_event!.id, divisionId),
      );

  // Memoized per division — tab switches never refetch.
  Future<_Bundle> _rankBundleFor(int d) => _rankBundles.putIfAbsent(
        d,
        () async =>
            (await _rankingsFor(d), await _matchesFor(d), await _skillsFuture),
      );

  /// Every division's rankings by team (records on the Teams tab). A
  /// division that fails just contributes nothing here.
  Future<Map<int, Ranking>> _allRankings() => _allRankingsFuture ??= () async {
        final lists = await Future.wait([
          for (final d in _divisions)
            _rankingsFor(d.id).catchError((Object _) => const <Ranking>[]),
        ]);
        return {
          for (final list in lists)
            for (final r in list) r.team.id: r,
        };
      }();

  /// Season form for this event's teams from the server; empty until it
  /// arrives (predictions are event-only meanwhile, then sharpen).
  (Map<int, TrueSkillRating>, Map<int, int>) get _priors {
    final id = _event?.id;
    if (id == null) return (const <int, TrueSkillRating>{}, const <int, int>{});
    return ref.watch(eventPriorsProvider(id)).valueOrNull ??
        (const <int, TrueSkillRating>{}, const <int, int>{});
  }

  /// The division's analysis, rebuilt only when its inputs change.
  _Analysis _analysisFor(int divisionId, _Bundle bundle) {
    final (rankings, matches, skills) = bundle;
    final priors = _priors;
    final params = ref.watch(engineParamsProvider);
    final net = ref.watch(learnedNetProvider);
    final hit = _analyses[divisionId];
    if (hit != null &&
        hit.sameInputs(rankings, matches, priors.$1, params, net)) {
      return hit;
    }
    return _analyses[divisionId] = _Analysis(
      rankings: rankings,
      matches: matches,
      priors: priors.$1,
      params: params,
      net: net,
      engine: PredictionEngine.build(
          matches: matches,
          skills: skills,
          rankings: rankings,
          priorRatings: priors.$1,
          priorPlayed: priors.$2,
          params: params,
          net: net),
      advanced: AdvancedStats.compute(matches),
    );
  }

  EventForecast _forecastOf(_Analysis a, _Bundle bundle) =>
      a._forecast ??= EventForecast.build(
          engine: a.engine,
          matches: bundle.$2,
          rankings: bundle.$1,
          eventId: _event!.id);

  /// P(red) before each finished match, from TrueSkill that has seen only
  /// the results before it (season form carried in) — never after.
  Map<int, double> _replayOf(_Analysis a, _Bundle bundle) {
    final params = ref.read(engineParamsProvider);
    return a._replay ??= preMatchTrueSkillOdds(bundle.$2,
        priors: _priors.$1, beta: params.beta, tau: params.tau);
  }

  Timer? _forecastTimer;

  /// Forecast before any schedule exists: the registered field ranked by
  /// season form (server `season_form`), computed once per page visit.
  Future<(EventForecast, Map<int, String>)>? _preScheduleFuture;

  Future<(EventForecast, Map<int, String>)> _preScheduleForecast() =>
      _preScheduleFuture ??= () async {
        final event = _event!;
        final teams = (await _teamsFuture)
            .where((t) => t.registered != false && t.id > 0)
            .toList();
        final (form, played) = await ref
            .read(supabaseServiceProvider)
            .getSeasonForm(event.season.id, teams.map((t) => t.id));
        final params = ref.read(engineParamsProvider);
        final engine = PredictionEngine.build(
            matches: const [],
            skills: const [],
            rankings: const [],
            priorRatings: form,
            priorPlayed: played,
            params: params,
            net: ref.read(learnedNetProvider));
        final forecast = EventForecast.buildPreSchedule(
          engine: engine,
          teams: [for (final t in teams) (t.id, t.number)],
          eventId: event.id,
          beta: params.beta,
        );
        return (
          forecast,
          {
            for (final t in teams)
              if (t.teamName != null && t.teamName!.isNotEmpty)
                t.id: t.teamName!,
          },
        );
      }();

  /// The pre-schedule forecast's gates, shared by Forecast and Picks.
  Widget? _preScheduleGate(EventForecast forecast) {
    if (forecast.standings.isEmpty) {
      return const EmptyState(
        icon: Icons.auto_graph_rounded,
        message: 'No schedule yet, and too few registered teams to '
            'forecast. Check back once teams register.',
      );
    }
    if (!forecast.informative) {
      return EmptyState(
        icon: Icons.auto_graph_rounded,
        message: 'No schedule yet, and only ${forecast.ratedTeams} of '
            '${forecast.standings.length} registered teams have played '
            'this season — too few to rank the field. The forecast '
            'appears once more of them have results, or when the '
            'schedule is published.',
      );
    }
    return null;
  }

  Widget _preScheduleTab({required bool multiDivision, bool picks = false}) {
    return FutureBuilder<(EventForecast, Map<int, String>)>(
      future: _preScheduleForecast(),
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const SkeletonList(count: 6);
        }
        if (snap.hasError) {
          return ErrorState(
              error: snap.error,
              onRetry: () => setState(() => _preScheduleFuture = null));
        }
        final (forecast, names) = snap.data!;
        final gate = _preScheduleGate(forecast);
        if (gate != null) return gate;
        if (picks) return _picksBoard(forecast, null, names, preSchedule: true);
        return ForecastSection(
          forecast: forecast,
          names: names,
          multiDivisionField: multiDivision,
          onRefresh: () => setState(() => _preScheduleFuture = null),
          onOpenTeam: (id) => _openTeam(teamId: id),
        );
      },
    );
  }

  /// Drop the memoised loads for one division so the next build refetches
  /// matches + rankings. Skills are event-wide and change slowly; they stay.
  void _refreshDivision(int divisionId) {
    setState(() {
      _matchesByDivision.remove(divisionId);
      _rankingsByDivision.remove(divisionId);
      _rankBundles.remove(divisionId);
      _analyses.remove(divisionId);
      _allRankingsFuture = null;
    });
  }

  /// A live event's Forecast and Picks refresh themselves once a minute
  /// while on screen (the server does the same, so numbers agree).
  void _armForecastTimer() {
    _forecastTimer ??= Timer.periodic(const Duration(seconds: 60), (_) {
      final e = _event, d = _division;
      if (!mounted || e == null || d == null) return;
      final live = e.isToday || e.ongoing == true;
      if (live && (_tabs.index == _forecastIndex || _tabs.index == _picksIndex)) {
        _refreshDivision(d.id);
      }
    });
  }

  @override
  void dispose() {
    _forecastTimer?.cancel();
    _tabs.dispose();
    super.dispose();
  }

  void _sortRankings(RankingSort s) => setState(() {
        if (_rankSort == s) {
          _rankReversed = !_rankReversed;
        } else {
          _rankSort = s;
          _rankReversed = false;
        }
      });

  void _sortPicks(PickSort s) => setState(() {
        if (_pickSort == s) {
          _pickReversed = !_pickReversed;
        } else {
          _pickSort = s;
          _pickReversed = false;
        }
      });

  int? get _myTeamId => ref.watch(myTeamProvider).valueOrNull?.data.id;

  @override
  Widget build(BuildContext context) {
    final event = _event;
    if (event == null) {
      // Hydrating from a bare id: keep the page furniture up while the one
      // event fetch lands (or fails).
      return DotMeshBackground(
        child: Scaffold(
          appBar: AppBar(
            leading: DetailPaneScope.closeButton(context),
            title: const Text('Event'),
          ),
          body: _loadError != null
              ? ErrorState(
                  error: _loadError,
                  message: "Couldn't load this event.",
                  onRetry: _hydrate,
                )
              : const SkeletonList(count: 4, cards: true),
        ),
      );
    }

    return AppTitle(
      title: AppPaths.titled(event.name),
      child: DotMeshBackground(
        // Wide (a wide page or pane) is decided here, once: it picks both the
        // chrome (no app bar) and the layout.
        child: LayoutBuilder(builder: (context, box) {
          final desktop = box.maxWidth >= 980;
          return Scaffold(
            appBar: desktop
                ? null
                : AppBar(
                    leading: DetailPaneScope.closeButton(context),
                    title: Text(event.name,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    actions: _actions(event),
                  ),
            body: SafeArea(
              bottom: false,
              child: webSelectable(
                  desktop ? _desktopBody(event) : _phoneBody(event)),
            ),
          );
        }),
      ),
    );
  }

  List<Widget> _actions(VexEvent event) => [
        Builder(builder: (context) {
          final saved = ref.watch(
              favoritesProvider.select((s) => s.contains('event', event.id)));
          return IconButton(
            icon: Icon(
                saved ? Icons.bookmark_rounded : Icons.bookmark_outline_rounded),
            tooltip: saved ? 'Remove from saved' : 'Save event',
            onPressed: () async {
              final ok =
                  await ref.read(favoritesProvider.notifier).toggleEvent(event);
              if (!ok && context.mounted) {
                promptSignIn(context, 'saving');
              }
            },
          );
        }),
      ];

  /// Desktop: info and the at-a-glance grid in a sidebar under one 46 px band
  /// (back, actions); beside it the section tabs pinned on top of the section
  /// itself, so the page's navigation never scrolls away.
  Widget _desktopBody(VexEvent event) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 320,
          child: Column(
            children: [
              DetailBand(actions: _actions(event)),
              Expanded(
                child: ListView(
                  padding:
                      EdgeInsets.fromLTRB(16, 12, 0, scrollEndPadding(context)),
                  children: [
                    _header(event, title: true),
                    const SizedBox(height: 12),
                    _glanceGrid(event),
                  ],
                ),
              ),
            ],
          ),
        ),
        // Sections pad their own left edge by 16, which is the gap
        // to the sidebar; the tab bar lines up with them.
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: _tabBar(),
              ),
              Expanded(child: _tabView()),
            ],
          ),
        ),
      ],
    );
  }

  /// Phone: the header card scrolls away with the page; the tabs pin under
  /// the app bar and each tab's list takes the rest.
  Widget _phoneBody(VexEvent event) {
    return NestedScrollView(
      headerSliverBuilder: (context, _) => [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverToBoxAdapter(child: _header(event, strip: true)),
        ),
        SliverOverlapAbsorber(
          handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
          sliver: SliverPersistentHeader(
            pinned: true,
            delegate: PinnedTabsDelegate(
              background: Theme.of(context).colorScheme.surface,
              child: _tabBar(),
            ),
          ),
        ),
      ],
      body: NestedTabsScope(
        overlap: PinnedTabsDelegate.height,
        child: _tabView(),
      ),
    );
  }

  // Hero pair: search/home cards morph into this header. Under Reduce
  // Motion the flight is off (HeroMode), so the page simply appears.
  Widget _header(VexEvent event, {bool strip = false, bool title = false}) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return HeroMode(
      enabled: !MediaQuery.of(context).disableAnimations,
      child: Hero(
        tag: 'event-${event.id}',
        child: Material(
          type: MaterialType.transparency,
          child: GlassContainer(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Wide pages have no title bar: the name leads the card.
                if (title) ...[
                  Semantics(
                    header: true,
                    child: Text(event.name,
                        style: theme.textTheme.titleLarge,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis),
                  ),
                  const SizedBox(height: 12),
                ],
                Row(
                  children: [
                    const IconChip(icon: Icons.event_rounded),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(event.dateLabel,
                          style: theme.textTheme.titleMedium),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    const IconChip(icon: Icons.location_on_rounded),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        event.location.display,
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(color: glass.textSecondary),
                      ),
                    ),
                  ],
                ),
                if (event.sku.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    event.sku,
                    style: theme.textTheme.labelMedium
                        ?.copyWith(color: glass.textSecondary),
                  ),
                ],
                // Phone: the at-a-glance numbers as one scrolling strip.
                if (strip) ...[
                  const SizedBox(height: 12),
                  _glanceStrip(event),
                ],
                if (event.isToday) ...[
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        // The web watches live without an account
                        // (see TournamentGate).
                        if (!kIsWeb && !ref.read(signedInProvider)) {
                          promptSignIn(context, 'Tournament Mode');
                          return;
                        }
                        final ok = await ref
                            .read(tournamentControllerProvider)
                            .start(event);
                        if (!mounted) return;
                        if (!ok) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                  'Set your team number in Settings first.'),
                            ),
                          );
                          return;
                        }
                        AppNav.openTournament(context, event, replace: true);
                      },
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      icon: const Icon(Icons.bolt_rounded),
                      label: const Text('ENTER TOURNAMENT MODE'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The section tabs, one board style on phone and desktop: caps labels,
  /// the open one under a red rule (no tinted pill that muddies under red).
  Widget _tabBar() => BoardTabBar(
        controller: _tabs,
        labels: [for (final (label, _) in _tabMeta) label],
      );

  Widget _tabView() => TabBarView(
        controller: _tabs,
        children: [
          // Tabs whose scroll view isn't ours (the stat boards, the forecast)
          // or that keep a division picker above it are padded below the
          // pinned bar instead of injecting its overlap.
          TabPad(child: _matchesTab()),
          TabPad(child: _rankingsTab()),
          _teamsTab(),
          _skillsTab(),
          _awardsTab(),
          TabPad(child: _forecastTab()),
          TabPad(child: _picksTab()),
        ],
      );

  static const _tabMeta = [
    ('Matches', Icons.sports_esports_rounded),
    ('Rankings', Icons.format_list_numbered_rounded),
    ('Teams', Icons.groups_rounded),
    ('Skills', Icons.speed_rounded),
    ('Awards', Icons.military_tech_rounded),
    ('Forecast', Icons.auto_graph_rounded),
    ('Picks', Icons.playlist_add_check_rounded),
  ];

  // ───────────────────────────── at a glance ─────────────────────────────

  /// The numbers you would otherwise open four tabs for: status, field,
  /// schedule progress by round, top seed, high and average winning score,
  /// the skills leader, toss-ups still to play, and how the model has done.
  List<_Fact> _facts(
    VexEvent event, {
    List<Team>? teams,
    _Bundle? bundle,
    bool loading = false,
  }) {
    final now = DateTime.now();
    final live = event.isToday || event.ongoing == true;
    final String status;
    if (live) {
      status = 'LIVE NOW';
    } else if (event.start != null && event.start!.isAfter(now)) {
      final days = event.start!.difference(now).inHours / 24;
      status = days < 1 ? 'TOMORROW' : 'IN ${days.ceil()} DAYS';
    } else {
      status = 'FINISHED';
    }
    final record = ref.watch(eventModelRecordProvider(event.id)).valueOrNull;
    final facts = <_Fact>[
      _Fact('STATUS', status, lit: live),
      if ((event.level ?? '').isNotEmpty)
        _Fact('LEVEL', event.level!.toUpperCase()),
      _Fact(
          'TEAMS',
          teams == null
              ? '…'
              : '${teams.where((t) => t.registered != false).length}',
          numeric: true),
      if (_divisions.length > 1)
        _Fact('DIVISIONS', '${_divisions.length}', numeric: true),
      if (teams != null) ..._fieldFacts(event, teams),
    ];
    if (_division != null) {
      if (bundle == null) {
        facts.add(_Fact('QUALIFICATIONS', loading ? '…' : '—'));
      } else {
        final (rankings, matches, skills) = bundle;
        final analysis = matches.isEmpty && rankings.isEmpty
            ? null
            : _analysisFor(_division!.id, bundle);
        final predict = analysis != null && analysis.engine.hasSignal;
        final glance = EventGlance.compute(
          matches: matches,
          skills: skills,
          rankings: rankings,
          redWinProbability:
              predict ? analysis.engine.redWinProbability : null,
        );
        if (glance.rounds.isEmpty) {
          facts.add(const _Fact('QUALIFICATIONS', 'NOT SCHEDULED'));
        }
        for (final r in glance.rounds) {
          facts.add(_Fact(r.label.toUpperCase(), '${r.played}/${r.total}',
              numeric: true));
        }
        final played = matches.any((m) => m.hasResult);
        final top = rankings.isEmpty
            ? null
            : rankings.reduce((a, b) => a.rank <= b.rank ? a : b);
        if (top != null && played) _addText(facts, 'RANKED #1', top.team.name);
        if (glance.highScore != null) {
          facts.add(_Fact('HIGH SCORE', '${glance.highScore}', numeric: true));
        }
        if (glance.averageWinningScore != null) {
          facts.add(_Fact('AVG WINNING SCORE',
              glance.averageWinningScore!.toStringAsFixed(0),
              numeric: true));
        }
        final leader = glance.skillsLeader;
        if (leader != null) {
          _addText(facts, 'SKILLS LEADER',
              '${leader.team.name} · ${leader.combined}');
        }
        if (predict && matches.any((m) => !m.hasResult)) {
          facts.add(_Fact('TOSS-UPS AHEAD', '${glance.tossUps}',
              numeric: true,
              hint: 'Unplayed matches the model calls within 40–60%'));
        }
      }
    }
    if (record != null && record.total > 0) {
      facts.add(_Fact('MODEL CALLED',
          '${record.correct}/${record.total} (${(record.accuracy * 100).round()}%)',
          hint: 'Frozen pre-match predictions, scored on decided '
              'qualification matches'));
    }
    return facts;
  }

  /// How tough the field is: registered teams from the season's top 100
  /// and top 10%, and the average rating of its eight strongest. Appears
  /// once the season ratings and the board's lines have loaded.
  List<_Fact> _fieldFacts(VexEvent event, List<Team> teams) {
    final registered = {
      for (final t in teams)
        if (t.registered != false) t.id,
    };
    if (registered.length < 4) return const [];
    // Same key as the Teams tab, so the two share one read.
    final ratings = ref
        .watch(eventFieldRatingsProvider(
            (event.season.id, teamNamesKey([for (final t in teams) t.id]))))
        .valueOrNull;
    final cutoffs = ref.watch(seasonCutoffsProvider(event.season.id)).valueOrNull;
    if (ratings == null || cutoffs == null) return const [];
    final field = FieldStrength.of(
      [
        for (final e in ratings.entries)
          if (registered.contains(e.key)) e.value,
      ],
      cutoffs,
    );
    if (field == null) return const [];
    return [
      _Fact('SEASON TOP 100', '${field.top100}',
          numeric: true,
          hint: "Registered teams in the season's top 100 by TrueSkill"),
      _Fact('SEASON TOP 10%', '${field.topTenth}',
          numeric: true,
          hint: 'Registered teams in the top 10% of the season\'s '
              '${cutoffs.total} rated teams'),
      _Fact('TOP-8 RATING', field.top8Average.toStringAsFixed(1),
          numeric: true,
          hint: 'Average season TrueSkill (μ−3σ) of the eight strongest '
              'registered teams, roughly the alliance captains'),
    ];
  }

  static void _addText(List<_Fact> facts, String label, String value) =>
      facts.add(_Fact(label, value));

  /// Builds [render] from the glance facts as the event's loads land.
  Widget _glanceBuilder(VexEvent event, Widget Function(List<_Fact>) render) {
    final division = _division;
    return FutureBuilder<List<Team>>(
      future: _teamsFuture,
      builder: (context, teamsSnap) {
        if (division == null) {
          return render(_facts(event, teams: teamsSnap.data));
        }
        return FutureBuilder<_Bundle>(
          future: _rankBundleFor(division.id),
          builder: (context, snap) => render(_facts(event,
              teams: teamsSnap.data,
              bundle: snap.data,
              loading: snap.connectionState != ConnectionState.done)),
        );
      },
    );
  }

  /// At a glance (desktop sidebar panel): the facts as a two-up grid, so the
  /// whole panel fits beside the header instead of pushing the page's
  /// navigation off the screen. Short figures take half the width; long text
  /// (team names, "NOT SCHEDULED") and long labels take the full width, and
  /// go after the figures so the halves pack without holes.
  Widget _glanceGrid(VexEvent event) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    bool full(_Fact f) =>
        (!f.numeric && f.value.length > 10) || f.label.length > 14;
    return GlassContainer(
      child: _glanceBuilder(event, (facts) {
        final ordered = [
          for (final f in facts)
            if (!full(f)) f,
          for (final f in facts)
            if (full(f)) f,
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('AT A GLANCE',
                style: theme.textTheme.labelLarge?.copyWith(
                    letterSpacing: 1.8, color: glass.textSecondary)),
            const SizedBox(height: 12),
            LayoutBuilder(builder: (context, box) {
              final half = (box.maxWidth - 12) / 2;
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (final f in ordered)
                    SizedBox(
                      width: full(f) ? box.maxWidth : half,
                      child: webTooltip(
                        f.hint ?? f.label,
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(f.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                    letterSpacing: 1.2,
                                    color: glass.textSecondary)),
                            const SizedBox(height: 2),
                            _factValue(f),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            }),
          ],
        );
      }),
    );
  }

  /// At a glance on a phone: one horizontally scrolling strip of figures.
  Widget _glanceStrip(VexEvent event) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return _glanceBuilder(
      event,
      (facts) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (i, f) in facts.indexed) ...[
              if (i > 0) const SizedBox(width: 18),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 180),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _factValue(f),
                    Text(f.label,
                        maxLines: 1,
                        style: theme.textTheme.labelSmall
                            ?.copyWith(color: glass.textSecondary)),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _factValue(_Fact f, {bool alignEnd = false}) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final style = theme.textTheme.titleSmall?.copyWith(
      fontWeight: FontWeight.w700,
      // Lit = live: the green lamp's colour, not the selection red.
      color: f.lit ? VortexColors.live : glass.textPrimary,
    );
    final align = alignEnd ? TextAlign.end : TextAlign.start;
    final Widget text = f.numeric
        ? BoardStat(f.value, style: style, textAlign: align)
        : Text(f.value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: align,
            style: style);
    if (!f.lit) return text;
    // Live: the lamp beside the lit word.
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment:
          alignEnd ? MainAxisAlignment.end : MainAxisAlignment.start,
      children: [const Lamp(size: 8), const SizedBox(width: 6), text],
    );
  }

  // ───────────────────────────── forecast ─────────────────────────────

  Widget _forecastTab() {
    final division = _division;
    final event = _event;
    if (event == null) {
      return const EmptyState(
        icon: Icons.auto_graph_rounded,
        message: 'No schedule published for this event yet — the forecast '
            'appears once there is one.',
      );
    }
    if (division == null) {
      return event.isPast
          ? const EmptyState(
              icon: Icons.auto_graph_rounded,
              message: 'This event has no match data to forecast from.',
            )
          : _preScheduleTab(multiDivision: false);
    }
    _armForecastTimer();
    return Column(
      children: [
        _divisionPicker(),
        Expanded(
          child: FutureBuilder<_Bundle>(
            future: _rankBundleFor(division.id),
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const SkeletonList(count: 6);
              }
              if (snap.hasError) {
                return ErrorState(error: snap.error, onRetry: _retry);
              }
              final bundle = snap.data!;
              if (bundle.$2.isEmpty) {
                // No schedule yet: rank the registered field by season form
                // until the real schedule (and then results) take over.
                if (!event.isPast) {
                  return _preScheduleTab(
                      multiDivision: _divisions.length > 1);
                }
                return const EmptyState(
                  icon: Icons.auto_graph_rounded,
                  message: 'This division has no match data to forecast from.',
                );
              }
              final gate = _forecastGate(bundle, division.id);
              if (gate.$1 != null) return gate.$1!;
              final forecast = gate.$2!;
              final names = ref
                      .watch(teamNamesProvider(teamNamesKey(
                          forecast.standings.map((t) => t.teamId))))
                      .valueOrNull ??
                  const <int, String>{};
              final record =
                  ref.watch(eventModelRecordProvider(event.id)).valueOrNull;
              return ForecastSection(
                forecast: forecast,
                names: names,
                record: record,
                live: event.isToday || event.ongoing == true,
                onRefresh: () => _refreshDivision(division.id),
                onOpenTeam: (id) => _openTeam(teamId: id),
              );
            },
          ),
        ),
      ],
    );
  }

  /// The scheduled forecast, or the empty state saying why there is none.
  (Widget?, EventForecast?) _forecastGate(_Bundle bundle, int divisionId) {
    final analysis = _analysisFor(divisionId, bundle);
    if (!analysis.engine.hasSignal) {
      return (
        const EmptyState(
          icon: Icons.auto_graph_rounded,
          message: 'Not enough data to forecast yet — it needs skills '
              'scores or a few match results.',
        ),
        null,
      );
    }
    final forecast = _forecastOf(analysis, bundle);
    if (!forecast.informative) {
      return (
        const EmptyState(
          icon: Icons.auto_graph_rounded,
          message: 'Too early to forecast. The schedule alone says '
              'nothing about who is strong — predictions begin once '
              'there are skills scores or about ten match results.',
        ),
        null,
      );
    }
    return (null, forecast);
  }

  // ───────────────────────────── picks ─────────────────────────────

  Widget _picksTab() {
    final division = _division;
    final event = _event;
    if (event == null) return const SizedBox.shrink();
    if (division == null) {
      return event.isPast
          ? const EmptyState(
              icon: Icons.playlist_add_check_rounded,
              message: 'This event has no match data to scout from.',
            )
          : _preScheduleTab(multiDivision: false, picks: true);
    }
    _armForecastTimer();
    return Column(
      children: [
        _divisionPicker(),
        Expanded(
          child: FutureBuilder<_Bundle>(
            future: _rankBundleFor(division.id),
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const SkeletonList(count: 8);
              }
              if (snap.hasError) {
                return ErrorState(error: snap.error, onRetry: _retry);
              }
              final bundle = snap.data!;
              if (bundle.$2.isEmpty) {
                if (!event.isPast) {
                  return _preScheduleTab(
                      multiDivision: _divisions.length > 1, picks: true);
                }
                return const EmptyState(
                  icon: Icons.playlist_add_check_rounded,
                  message: 'This division has no match data to scout from.',
                );
              }
              final gate = _forecastGate(bundle, division.id);
              if (gate.$1 != null) return gate.$1!;
              final forecast = gate.$2!;
              final names = ref
                      .watch(teamNamesProvider(teamNamesKey(
                          forecast.standings.map((t) => t.teamId))))
                      .valueOrNull ??
                  const <int, String>{};
              return _picksBoard(
                  forecast, _analysisFor(division.id, bundle).advanced, names,
                  skills: bundle.$3);
            },
          ),
        ),
      ],
    );
  }

  Widget _picksBoard(
    EventForecast forecast,
    AdvancedStats? advanced,
    Map<int, String> names, {
    List<SkillRun>? skills,
    bool preSchedule = false,
  }) {
    Widget board(List<SkillRun> runs) {
      final rows = PickRow.build(
        forecast: forecast,
        advanced: advanced ?? const AdvancedStats({}),
        skills: SkillsStanding.fromRuns(runs),
      );
      return PicksBoard(
        rows: rows,
        sort: _pickSort,
        reversed: _pickReversed,
        onSort: _sortPicks,
        names: names,
        myTeamId: _myTeamId,
        onOpenTeam: (id) => _openTeam(teamId: id),
        scoutOf: ref.watch(scoutingProvider).summaryFor,
        top: [
          _BoardCaption(
            'ALLIANCE SELECTION',
            trailing: '${rows.length} TEAMS',
            action: ExportCsvButton(
              fileBase: '${_event?.name ?? 'event'} picks',
              build: () =>
                  PicksBoard.csv(rows, _pickSort, _pickReversed, names),
            ),
            note: preSchedule
                ? 'No schedule yet: ranked by season form, so OPR and CCWM '
                    'are blank until results come in.'
                : null,
          ),
        ],
      );
    }

    if (skills != null) return board(skills);
    return FutureBuilder<List<SkillRun>>(
      future: _skillsFuture,
      builder: (context, snap) => board(snap.data ?? const []),
    );
  }

  /// Horizontal division chips, shown only for multi-division events
  /// (Worlds, large Signature events). Each chip keeps its 30 px plate but
  /// takes a 44 px tall touch area.
  Widget _divisionPicker() {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final divisions = _divisions;
    if (divisions.length <= 1) return const SizedBox.shrink();

    return SizedBox(
      height: 52,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 4, 12, 0),
        itemCount: divisions.length,
        itemBuilder: (context, i) {
          final d = divisions[i];
          final isSelected = d.id == _division?.id;
          // Centred: the chip keeps its own height inside the 44 px target.
          return Center(
            child: TapTarget(
              onTap: () => setState(() => _division = d),
              semanticLabel: '${d.name} division',
              selected: isSelected,
              hitPadding: const EdgeInsets.fromLTRB(0, 7, 8, 7),
              child: GlassChip(
                // Plain colour — GlassChip applies its own 15% tint.
                color: isSelected ? theme.colorScheme.primary : null,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                child: Text(
                  d.name.toUpperCase(),
                  style: theme.textTheme.labelSmall?.copyWith(
                    letterSpacing: 1.1,
                    color: isSelected ? null : glass.textSecondary,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // ───────────────────────────── matches ─────────────────────────────

  Widget _matchesTab() {
    final division = _division;
    final event = _event;
    if (division == null || event == null) {
      return const EmptyState(
        icon: Icons.sports_esports_rounded,
        message: 'No match schedule published for this event yet.',
      );
    }
    final myTeamId = _myTeamId;
    final serverPre =
        ref.watch(eventPreMatchOddsProvider(event.id)).valueOrNull ??
            const <int, double>{};
    return Column(
      children: [
        _divisionPicker(),
        Expanded(
          child: FutureBuilder<_Bundle>(
            future: _rankBundleFor(division.id),
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const SkeletonList(count: 6);
              }
              if (snap.hasError) {
                return ErrorState(error: snap.error, onRetry: _retry);
              }
              final bundle = snap.data!;
              final matches = bundle.$2;
              if (matches.isEmpty) {
                return const EmptyState(
                  icon: Icons.sports_esports_rounded,
                  message: 'No matches in this division yet.',
                );
              }
              final analysis = _analysisFor(division.id, bundle);
              final engine = analysis.engine;
              final predict = engine.hasSignal;

              // Upsets are judged on PRE-match odds only: the server's frozen
              // prediction when it has one, else a TrueSkill replay that has
              // seen only the results before each match.
              final replay = _replayOf(analysis, bundle);
              final pre = <int, double>{...replay, ...serverPre};
              final upsets = findUpsets(matches, pre);
              final fromServer = upsets.keys
                  .where((id) => serverPre.containsKey(id))
                  .length;

              Widget tile(VexMatch m) => MatchTile(
                    match: m,
                    myTeamId: myTeamId,
                    redWinProbability:
                        predict && !m.hasResult ? engine.redWinProbability(m) : null,
                    upsetWinnerOdds: upsets[m.id],
                    upsetSource: serverPre.containsKey(m.id)
                        ? "the server's frozen pre-match prediction"
                        : 'TrueSkill from the results before it',
                  );
              // The board leads with what is on the field and what is next
              // (play order); results follow, newest first. A finished
              // event is all results, in play order; an unplayed one is
              // all schedule.
              final next = [for (final m in matches) if (!m.hasResult) m];
              final done = [for (final m in matches) if (m.hasResult) m];
              final live = next.isNotEmpty && done.isNotEmpty;
              final results = live ? done.reversed.toList() : done;
              final quals = [for (final m in matches) if (m.round == 2) m];
              final qualsPlayed = quals.where((m) => m.hasResult).length;
              final upsetNote = upsets.isEmpty
                  ? null
                  : '${upsets.length} UPSET${upsets.length == 1 ? '' : 'S'}';
              return LayoutBuilder(builder: (context, constraints) {
                // On a wide page the two groups sit side by side; below
                // that they stack in the same order as before.
                final twoUp = live && constraints.maxWidth >= 820;
                final columnWidth = twoUp
                    ? (constraints.maxWidth - 32 - 16) / 2
                    : constraints.maxWidth - 32;
                final wide = MatchTile.wideIn(columnWidth + 32);
                List<Widget> group(
                        String title, String trailing, List<VexMatch> ms) =>
                    [
                      _BoardCaption(title, trailing: trailing),
                      if (wide) MatchTile.header(context),
                      GroupedColumn(children: [for (final m in ms) tile(m)]),
                    ];
                final first = group(
                  next.isEmpty
                      ? 'RESULTS'
                      : done.isEmpty
                          ? 'SCHEDULE'
                          : 'ON FIELD & UP NEXT',
                  [
                    if (quals.isNotEmpty)
                      'QUALIFICATIONS · $qualsPlayed / ${quals.length} PLAYED',
                    if (next.isEmpty) ?upsetNote,
                  ].join(' · '),
                  next.isEmpty ? results : next,
                );
                final second = live
                    ? group('RESULTS · NEWEST FIRST', upsetNote ?? '', results)
                    : const <Widget>[];
                return ListView(
                  padding:
                      EdgeInsets.fromLTRB(16, 0, 16, scrollEndPadding(context)),
                  children: [
                    if (twoUp)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: first,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: second,
                            ),
                          ),
                        ],
                      )
                    else ...[...first, ...second],
                    if (upsets.isNotEmpty)
                      _Footnote(
                        'UPSET: the winner had under a 35% chance before the '
                        'match. '
                        '${fromServer == upsets.length ? 'Judged on the server\'s frozen pre-match predictions.' : fromServer == 0 ? 'Judged on TrueSkill rebuilt from only the results before each match (the server has no frozen prediction for these), a plainer model than the live odds.' : 'Judged on the server\'s frozen pre-match predictions where it has them, otherwise on TrueSkill rebuilt from only the results before each match.'}',
                      ),
                  ],
                );
              });
            },
          ),
        ),
      ],
    );
  }

  // ───────────────────────────── rankings ─────────────────────────────

  Widget _rankingsTab() {
    final division = _division;
    if (division == null) {
      return const EmptyState(
        icon: Icons.format_list_numbered_rounded,
        message: 'No rankings published for this event yet.',
      );
    }
    final myTeamId = _myTeamId;
    return Column(
      children: [
        _divisionPicker(),
        Expanded(
          child: FutureBuilder<_Bundle>(
            future: _rankBundleFor(division.id),
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const SkeletonList(count: 8);
              }
              if (snap.hasError) {
                return ErrorState(error: snap.error, onRetry: _retry);
              }
              final bundle = snap.data!;
              final (rankings, matches, _) = bundle;
              if (rankings.isEmpty) {
                return const EmptyState(
                  icon: Icons.format_list_numbered_rounded,
                  message:
                      'No rankings in this division yet — check back once '
                      'qualification matches begin.',
                );
              }
              final analysis = _analysisFor(division.id, bundle);
              final engine = analysis.engine;
              final projected = engine.hasSignal
                  ? engine.projectedRankByTeam(
                      matches: matches, rankings: rankings)
                  : const <int, int>{};
              final rows = RankingRow.assemble(
                rankings: rankings,
                advanced: analysis.advanced,
                trueSkill: {
                  for (final r in rankings)
                    r.team.id: engine.trueSkillOf(r.team.id),
                },
                projected: projected,
              );
              final names = ref
                      .watch(teamNamesProvider(
                          teamNamesKey(rankings.map((r) => r.team.id))))
                      .valueOrNull ??
                  const <int, String>{};
              final quals = matches.where((m) => m.round == 2).toList();
              return RankingStatsBoard(
                rows: rows,
                sort: _rankSort,
                reversed: _rankReversed,
                onSort: _sortRankings,
                names: names,
                myTeamId: myTeamId,
                onOpenTeam: (id) => _openTeam(teamId: id),
                top: [
                  _BoardCaption(
                    'QUALIFICATION STANDINGS',
                    trailing: quals.isEmpty
                        ? '${rankings.length} TEAMS'
                        : '${quals.where((m) => m.hasResult).length} / '
                            '${quals.length} PLAYED',
                    action: ExportCsvButton(
                      fileBase: '${_event?.name ?? 'event'} rankings',
                      build: () => RankingStatsBoard.csv(
                          rows, _rankSort, _rankReversed, names),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  /// Any team shown on this screen taps through to its detail page — rows
  /// that only carry a lightweight ref pass the id and the screen hydrates.
  void _openTeam({Team? team, int? teamId}) {
    AppNav.openTeam(context, team: team, teamId: teamId);
  }

  // ───────────────────────────── teams ─────────────────────────────

  /// How many side-by-side boards a list gets at [width]: [two] px for two,
  /// [three] (when given) for three. One column is today's look.
  static int _boardColumns(double width, double two, double? three) =>
      three != null && width >= three
          ? 3
          : width >= two
              ? 2
              : 1;

  Widget _teamsTab() {
    return FutureBuilder<List<Team>>(
      future: _teamsFuture,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const TabState(fill: false, child: SkeletonList(count: 8));
        }
        if (snap.hasError) {
          return TabState(
              child: ErrorState(error: snap.error, onRetry: _retry));
        }
        final teams = snap.data ?? const <Team>[];
        if (teams.isEmpty) {
          return const TabState(
            child: EmptyState(
              icon: Icons.groups_rounded,
              message: 'No team list available for this event.',
            ),
          );
        }
        final event = _event!;
        final ids = [for (final t in teams) t.id];
        // Season TrueSkill from the leaderboard; until (or unless) it
        // answers, the ratings carried into this event.
        final season = ref
                .watch(eventFieldRatingsProvider(
                    (event.season.id, teamNamesKey(ids))))
                .valueOrNull ??
            const <int, TrueSkillRating>{};
        final carried = _priors.$1;
        final ratings = <int, TrueSkillRating>{
          for (final id in ids) id: ?(season[id] ?? carried[id]),
        };
        final fieldRank = fieldRanks(ratings);
        return FutureBuilder<Map<int, Ranking>>(
          future: _allRankings(),
          builder: (context, rankSnap) {
            final records = rankSnap.data ?? const <int, Ranking>{};
            return LayoutBuilder(builder: (context, box) {
              final columns = _boardColumns(box.maxWidth, 760, 1200);
              final colWidth =
                  (box.maxWidth - 32 - 16 * (columns - 1)) / columns;
              final wide = colWidth - 8 - 28 >= Breakpoints.wideRow;
              // Column-major: the first ⌈n/N⌉ teams fill column one, so the
              // list still reads down each column. Rows are built lazily as
              // one slice per column per line (a Worlds field is hundreds).
              final perColumn = (teams.length / columns).ceil();
              Widget row(int j) => _teamRow(teams[j],
                  wide: wide,
                  rating: ratings[teams[j].id],
                  fieldRank: fieldRank[teams[j].id],
                  fieldSize: ratings.length,
                  record: records[teams[j].id]);
              return TabScroll(
                storageKey: 'event-teams',
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                        16, 12, 16, scrollEndPadding(context)),
                    sliver: SliverList.builder(
                      itemCount: perColumn + 2,
                      itemBuilder: (context, i) {
                        if (i == 0) {
                          return _BoardCaption('REGISTERED TEAMS',
                              trailing: ratings.isEmpty
                                  ? '${teams.length} TEAMS'
                                  : '${ratings.length} OF ${teams.length} RATED');
                        }
                        if (i == 1) {
                          return wide ? _teamsHeader() : const SizedBox.shrink();
                        }
                        final line = i - 2;
                        if (columns == 1) {
                          return GroupedRow(
                              index: line, count: teams.length, child: row(line));
                        }
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (var c = 0; c < columns; c++) ...[
                              if (c > 0) const SizedBox(width: 16),
                              Expanded(
                                child: () {
                                  final j = c * perColumn + line;
                                  final inColumn = math.min(
                                      perColumn, teams.length - c * perColumn);
                                  if (line >= inColumn) return const SizedBox();
                                  return GroupedRow(
                                      index: line, count: inColumn, child: row(j));
                                }(),
                              ),
                            ],
                          ],
                        );
                      },
                    ),
                  ),
                ],
              );
            });
          },
        );
      },
    );
  }

  static const double _numberWide = 96, _recW = 64, _tsW = 56, _fieldW = 64;

  Widget _teamsHeader() {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final style = theme.textTheme.labelSmall
        ?.copyWith(letterSpacing: 1.6, color: glass.textSecondary);
    Widget end(String s, double w) =>
        SizedBox(width: w, child: Text(s, textAlign: TextAlign.end, style: style));
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
      child: Row(
        children: [
          SizedBox(width: _numberWide, child: Text('TEAM', style: style)),
          Expanded(flex: 3, child: Text('NAME', style: style)),
          Expanded(flex: 3, child: Text('ORGANISATION', style: style)),
          Expanded(flex: 3, child: Text('LOCATION', style: style)),
          end('W-L-T', _recW),
          end('TS', _tsW),
          end('FIELD', _fieldW),
          const SizedBox(width: 24),
        ],
      ),
    );
  }

  Widget _teamRow(
    Team t, {
    required bool wide,
    TrueSkillRating? rating,
    int? fieldRank,
    int fieldSize = 0,
    Ranking? record,
  }) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final secondary =
        theme.textTheme.bodySmall?.copyWith(color: glass.textSecondary);
    final figure = theme.textTheme.titleSmall?.copyWith(
        fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()]);
    final ts = rating?.conservative.toStringAsFixed(1) ?? '—';
    final field = fieldRank == null ? '—' : '#$fieldRank';
    Widget end(String s, double w) => SizedBox(
        width: w,
        child: Text(s,
            textAlign: TextAlign.end,
            maxLines: 1,
            style: figure?.copyWith(
                color: s == '—' ? glass.textSecondary : glass.textPrimary)));
    return GlassContainer(
      onTap: () => _openTeam(team: t),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      bevel: 10,
      child: wide
          ? Row(
              children: [
                SizedBox(
                  width: _numberWide,
                  child: Text(t.number,
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700)),
                ),
                Expanded(
                  flex: 3,
                  child: Text(t.teamName ?? '—',
                      style: theme.textTheme.bodyMedium,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ),
                Expanded(
                  flex: 3,
                  child: Text(t.organization ?? '',
                      style: secondary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ),
                Expanded(
                  flex: 3,
                  child: Text(t.location.display,
                      style: secondary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ),
                end(record?.record ?? '—', _recW),
                end(ts, _tsW),
                end(field, _fieldW),
                const SizedBox(width: 6),
                Icon(Icons.chevron_right_rounded,
                    size: 18, color: glass.textSecondary),
              ],
            )
          : Row(
              children: [
                SizedBox(
                  width: 74,
                  child: Text(t.number,
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700)),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(t.teamName ?? '—',
                          style: theme.textTheme.bodyMedium,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                      Text(
                        [
                          if (record != null) record.record,
                          if (t.location.city != null) t.location.city!,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium
                            ?.copyWith(color: glass.textSecondary),
                      ),
                    ],
                  ),
                ),
                if (rating != null) ...[
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(ts, style: figure),
                      Text(
                          fieldRank == null
                              ? 'TS'
                              : 'TS · $field OF $fieldSize',
                          maxLines: 1,
                          style: theme.textTheme.labelSmall
                              ?.copyWith(color: glass.textSecondary)),
                    ],
                  ),
                ],
              ],
            ),
    );
  }

  // ───────────────────────────── skills ─────────────────────────────

  Widget _skillsTab() {
    return FutureBuilder<List<SkillRun>>(
      future: _skillsFuture,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const TabState(fill: false, child: SkeletonList(count: 8));
        }
        if (snap.hasError) {
          return TabState(
              child: ErrorState(error: snap.error, onRetry: _retry));
        }
        final standings = SkillsStanding.fromRuns(snap.data ?? const []);
        if (standings.isEmpty) {
          return const TabState(
            child: EmptyState(
              icon: Icons.leaderboard_rounded,
              message: 'No skills runs recorded at this event yet.',
            ),
          );
        }
        final names = ref
                .watch(teamNamesProvider(
                    teamNamesKey(standings.map((s) => s.team.id))))
                .valueOrNull ??
            const <int, String>{};
        final myTeamId = _myTeamId;
        return TabScroll(
          storageKey: 'event-skills',
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: _BoardCaption(
                  'SKILLS STANDINGS',
                  trailing: '${standings.length} TEAMS',
                  action: ExportCsvButton(
                    fileBase: '${_event?.name ?? 'event'} skills',
                    build: () => (
                      [
                        'Rank', 'Team number', 'Team name', 'Driver',
                        'Programming', 'Combined',
                      ],
                      [
                        for (final (i, s) in standings.indexed)
                          [
                            i + 1,
                            s.team.name,
                            names[s.team.id],
                            s.driverBest,
                            s.programmingBest,
                            s.combined,
                          ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
            SliverPadding(
              padding:
                  EdgeInsets.fromLTRB(16, 0, 16, scrollEndPadding(context)),
              sliver: SliverList.builder(
                itemCount: standings.length,
                itemBuilder: grouped(
                    standings.length,
                    (context, i) => SkillsStandingTile(
                          rank: i + 1,
                          standing: standings[i],
                          teamName: names[standings[i].team.id],
                          highlighted: standings[i].team.id == myTeamId,
                          onTap: () => _openTeam(teamId: standings[i].team.id),
                        )),
              ),
            ),
          ],
        );
      },
    );
  }

  // ───────────────────────────── awards ─────────────────────────────

  Widget _awardsTab() {
    return FutureBuilder<List<Award>>(
      future: _awardsFuture,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const TabState(fill: false, child: SkeletonList(count: 5));
        }
        if (snap.hasError) {
          return TabState(
              child: ErrorState(error: snap.error, onRetry: _retry));
        }
        final awards = (snap.data ?? const <Award>[]).toList()
          ..sort((a, b) => (a.order ?? 999).compareTo(b.order ?? 999));
        if (awards.isEmpty) {
          return const TabState(
            child: EmptyState(
              icon: Icons.emoji_events_rounded,
              message: 'Awards haven\'t been announced yet.',
            ),
          );
        }
        return LayoutBuilder(builder: (context, box) {
          final columns = _boardColumns(box.maxWidth, 760, null);
          final padding =
              EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context));
          if (columns == 1) {
            return TabScroll(
              storageKey: 'event-awards',
              slivers: [
                SliverPadding(
                  padding: padding,
                  sliver: SliverList.builder(
                    itemCount: awards.length,
                    itemBuilder: grouped(
                        awards.length, (context, i) => _awardRow(awards[i])),
                  ),
                ),
              ],
            );
          }
          // Column-major, so the ceremony order reads down each column.
          final perColumn = (awards.length / columns).ceil();
          return TabScroll(
            storageKey: 'event-awards',
            slivers: [
              SliverPadding(
                padding: padding,
                sliver: SliverToBoxAdapter(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var c = 0; c < columns; c++) ...[
                        if (c > 0) const SizedBox(width: 16),
                        Expanded(
                          child: GroupedColumn(children: [
                            for (final a
                                in awards.skip(c * perColumn).take(perColumn))
                              _awardRow(a),
                          ]),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          );
        });
      },
    );
  }

  /// One award as a board row: title, winners (each a chip to the team) and
  /// what it qualifies for.
  Widget _awardRow(Award a) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return GlassContainer(
      margin: const EdgeInsets.only(bottom: 8),
      padding:
          const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      bevel: 10,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const IconChip(icon: Icons.emoji_events_rounded),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(a.cleanTitle,
                    style: theme.textTheme.titleSmall),
                // An award listed before the ceremony has no winner
                // yet — say so instead of leaving a bare title.
                if (a.teamWinners.isEmpty &&
                    a.individualWinners.isEmpty) ...[
                  const SizedBox(height: 3),
                  Text('Not awarded yet',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: glass.textSecondary)),
                ],
                if (a.individualWinners.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(a.individualWinners.join(', '),
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: glass.textSecondary)),
                ],
                if (a.teamWinners.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      // Each winner is a chip through to the team.
                      for (final w in a.teamWinners)
                        TapTarget(
                          onTap: w.team.id != 0
                              ? () =>
                                  _openTeam(teamId: w.team.id)
                              : null,
                          semanticLabel: 'Team ${w.team.name}',
                          child: GlassChip(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 5),
                            child: Text(
                              w.team.name,
                              style: theme.textTheme.labelMedium
                                  ?.copyWith(
                                color: glass.textPrimary,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
                if (a.qualifications.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final q in a.qualifications)
                        GlassChip(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          child: Text(
                            'QUALIFIES: ${q.toUpperCase()}',
                            style: theme.textTheme.labelSmall
                                ?.copyWith(
                              color: glass.textSecondary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One at-a-glance figure: a label and its value. [numeric] values roll on
/// the board drum; [lit] values are live (the lamp).
class _Fact {
  final String label;
  final String value;
  final bool numeric;
  final bool lit;
  final String? hint;

  const _Fact(this.label, this.value,
      {this.numeric = false, this.lit = false, this.hint});
}

/// A board caption: tracked steel caps above a panel, with an optional
/// count on the right (wrapping under the title on a phone) and an
/// optional plain note beneath.
class _BoardCaption extends StatelessWidget {
  final String title;
  final String trailing;
  final String? note;

  /// A control at the row's right end (the CSV export).
  final Widget? action;

  const _BoardCaption(this.title,
      {this.trailing = '', this.note, this.action});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final head = Text(title,
        style: theme.textTheme.labelLarge
            ?.copyWith(letterSpacing: 1.8, color: glass.textSecondary));
    final count = trailing.isEmpty
        ? null
        : Text(trailing,
            style: theme.textTheme.labelLarge
                ?.copyWith(letterSpacing: 1.4, color: glass.textPrimary));
    return Padding(
      // The 44 px export target sits in the caption's own height, so the
      // board starts about where it did without one.
      padding: EdgeInsets.fromLTRB(4, action == null ? 16 : 6, 0, 10),
      child: LayoutBuilder(builder: (context, box) {
        final oneLine = box.maxWidth >= 520;
        final text = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (oneLine)
              Row(children: [Expanded(child: head), ?count])
            else ...[
              head,
              if (count != null) ...[const SizedBox(height: 4), count],
            ],
            if (note != null) ...[
              const SizedBox(height: 6),
              Text(note!,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: glass.textSecondary)),
            ],
          ],
        );
        if (action == null) return text;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
                child: Padding(
                    padding: const EdgeInsets.only(top: 10, right: 4),
                    child: text)),
            action!,
          ],
        );
      }),
    );
  }
}

class _Footnote extends StatelessWidget {
  final String text;
  const _Footnote(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
      child: Text(text,
          style: Theme.of(context)
              .textTheme
              .bodySmall
              ?.copyWith(color: GlassPalette.of(context).textSecondary)),
    );
  }
}
