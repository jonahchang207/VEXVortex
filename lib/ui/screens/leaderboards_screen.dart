import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../config/constants.dart';
import '../../models/event.dart';
import '../../models/skill.dart';
import '../../models/team.dart';
import '../../providers/desktop_providers.dart';
import '../../providers/leaderboard_providers.dart';
import '../../utils/date_helpers.dart';
import '../../utils/fuzzy.dart';
import '../../providers/settings_provider.dart';
import '../layout/breakpoints.dart';
import '../navigation/app_nav.dart';
import '../navigation/app_routes.dart';
import '../theme/colors.dart';
import '../widgets/board_tabs.dart';
import '../widgets/common.dart';
import '../widgets/dashboard_cards.dart';
import '../widgets/export_csv.dart';
import '../widgets/glass_container.dart';
import '../widgets/leaderboard_tile.dart';
import '../widgets/skeletons.dart';
import '../widgets/vortex_glyphs.dart';

/// Desktop-only re-orderings of the visible rows. The score orders (combined
/// / driver / auton) stay the mobile [SkillsSort] — they decide WHICH 100
/// teams are on the board; these only reorder those rows.
enum _RowOrder { rank, team, mu, sigma, played }

/// Remembers the last result of one derivation and recomputes only when an
/// input changed. Inputs compare by identity (the providers hand back the
/// same list/map until they reload); plain values compare by equality.
class _Memo<T> {
  List<Object?>? _inputs;
  late T _value;

  static bool _same(Object? a, Object? b) =>
      identical(a, b) ||
      ((a is String || a is num || a is bool || a is Enum) && a == b);

  T call(List<Object?> inputs, T Function() compute) {
    final last = _inputs;
    if (last != null &&
        last.length == inputs.length &&
        [for (var i = 0; i < inputs.length; i++) _same(last[i], inputs[i])]
            .every((same) => same)) {
      return _value;
    }
    _value = compute();
    _inputs = inputs;
    return _value;
  }
}

class LeaderboardsScreen extends ConsumerStatefulWidget {
  /// Which board the URL asks for (`/ranks?tab=trueskill|season`).
  /// Back/Forward and deep links switch the tab; switching the tab updates
  /// the URL.
  final RanksBoard urlBoard;

  const LeaderboardsScreen({super.key, this.urlBoard = RanksBoard.skills});

  @override
  ConsumerState<LeaderboardsScreen> createState() =>
      _LeaderboardsScreenState();
}

class _LeaderboardsScreenState extends ConsumerState<LeaderboardsScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(
    length: RanksBoard.values.length,
    vsync: this,
    initialIndex: widget.urlBoard.index,
  );

  /// The search box, shared by both boards: the typed query follows you when
  /// you switch tabs, since a team number is worth looking up on each.
  final _search = TextEditingController();
  String _query = '';

  // Desktop column sorts (wide boards only).
  _RowOrder _skillsOrder = _RowOrder.rank;
  bool _skillsAscending = true;
  _RowOrder _trueSkillOrder = _RowOrder.rank;
  bool _trueSkillAscending = true;

  // Each build used to copy and re-sort 100+ rows (twice, with the two
  // layouts); these keep the last result until an input actually changes.
  final _skillsRanked = _Memo<(List<(int, SkillsStanding)>, String)>();
  final _skillsMatching = _Memo<List<(int, SkillsStanding)>>();
  final _skillsRows = _Memo<List<(int, SkillsStanding)>>();
  final _trueSkillRanked = _Memo<(List<(int, TrueSkillStanding)>, String)>();
  final _trueSkillMatching = _Memo<List<(int, TrueSkillStanding)>>();
  final _trueSkillRows = _Memo<List<(int, TrueSkillStanding)>>();

  @override
  void initState() {
    super.initState();
    _tabs.addListener(_onTabChanged);
  }

  @override
  void didUpdateWidget(LeaderboardsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final want = widget.urlBoard.index;
    if (widget.urlBoard != oldWidget.urlBoard && want != _tabs.index) {
      _tabs.animateTo(want);
    }
  }

  void _onTabChanged() {
    if (_tabs.indexIsChanging || !kIsWeb) return;
    if (TabMemory.current.value != AppTab.ranks) return;
    final current = ShellRouteState.fromUri(
            Uri.parse(TabMemory.locationFor(AppTab.ranks))) ??
        const ShellRouteState(AppTab.ranks);
    final next = current.copyWith(board: RanksBoard.values[_tabs.index]);
    if (next != current) GoRouter.of(context).go(next.location);
  }

  @override
  void dispose() {
    _tabs.removeListener(_onTabChanged);
    _tabs.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_tabs.index == RanksBoard.skills.index) {
      ref.invalidate(skillsLeaderboardProvider);
      await ref.read(skillsLeaderboardProvider.future);
    } else if (_tabs.index == RanksBoard.season.index) {
      await _refreshSeason();
    } else {
      ref.invalidate(trueSkillLeaderboardProvider);
      await ref.read(trueSkillLeaderboardProvider.future);
    }
  }

  Future<void> _refreshSeason() async {
    ref.invalidate(scorecardProvider);
    ref.invalidate(seasonRecordsProvider);
    await Future.wait([
      ref.read(scorecardProvider.future),
      ref.read(seasonRecordsProvider.future),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final railed = context.layoutSize.hasRail;

    return SafeArea(
      bottom: false,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // No title row: the top bar's lit RANKS (desktop) or the bottom
          // bar's (phone) already names the page. Screen readers still get
          // the heading (a 1 px node: an empty one is dropped from the
          // semantics tree).
          Positioned(
            left: 0,
            top: 0,
            width: 1,
            height: 1,
            child: Semantics(
              header: true,
              label: 'Leaderboards',
              child: const SizedBox.expand(),
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (railed)
                _toolbar()
              else
                // Open tab in ink over a red rule; spread, as two or three tabs
                // share a phone's row. Fixed; everything under it scrolls.
                BoardTabBar(
                  controller: _tabs,
                  labels: _tabLabels,
                  spread: true,
                ),
              Expanded(
                child: TabBarView(
                  controller: _tabs,
                  children: [
                    _skillsTab(),
                    _trueSkillTab(),
                    _seasonTab(),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static const _tabLabels = ['Skills runs', 'TrueSkill', 'Season'];

  /// Tabs + search + scope + export + refresh in one row; the tabs get what
  /// the controls leave (they scroll when it is less than they need).
  static const double _oneRowWidth = 1100;
  static const double _toolbarSearchWidth = 280;
  static const double _toolbarScopeWidth = 320;

  /// Desktop's board header, from 700 px. One 46 px row when the pane is
  /// wide enough for tabs and the open tab's controls side by side; else the
  /// tabs row (export and refresh at its right end) over the controls row.
  /// Never more than those two (a narrow pane stacks scope under search).
  Widget _toolbar() => LayoutBuilder(
        builder: (context, constraints) => ListenableBuilder(
          listenable: _tabs,
          builder: (context, _) {
            final glass = GlassPalette.of(context);
            final width = constraints.maxWidth;
            final board = RanksBoard.values[_tabs.index];
            final skills = board == RanksBoard.skills;
            final controls = board != RanksBoard.season;
            final export = controls && _hasExport(board);
            final oneRow = width >= _oneRowWidth;
            // Hairline under the whole row, not just under the tabs.
            Widget row(List<Widget> children) => DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: glass.border)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: BoardTabBar(
                          controller: _tabs,
                          labels: _tabLabels,
                        ),
                      ),
                      ...children,
                      const SizedBox(width: 8),
                    ],
                  ),
                );
            if (oneRow) {
              return row([
                if (controls) ...[
                  const SizedBox(width: 12),
                  SizedBox(
                    width: _toolbarSearchWidth,
                    child: _searchField(_toolbarHeight),
                  ),
                  if (skills) ...[
                    const SizedBox(width: 12),
                    SizedBox(
                      width: _toolbarScopeWidth,
                      child: _scopePicker(_toolbarHeight),
                    ),
                  ],
                ],
                if (export) _exportButton(board),
                _refreshButton(),
              ]);
            }
            final stacked = width < 700;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                row([
                  if (export && !stacked) _exportButton(board),
                  _refreshButton(),
                ]),
                if (controls)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: stacked
                        ? _stackedControls(
                            skills: skills,
                            trailing: export ? _exportButton(board) : null,
                          )
                        : _rowControls(skills: skills),
                  )
                else
                  const SizedBox(height: 12),
              ],
            );
          },
        ),
      );

  /// A narrow window's controls (and the phone's): search on top, scope
  /// under it, both 48 high. [trailing] sits at the end of the search row.
  Widget _stackedControls({required bool skills, Widget? trailing}) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: _searchField(_controlHeight),
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          if (skills) ...[
            const SizedBox(height: 8),
            _scopePicker(_controlHeight),
          ],
        ],
      );

  /// Team search and (on the Skills tab) the season/event scope in one row,
  /// search 2 parts, scope 3, both 48 high so the row never changes height
  /// between tabs. TrueSkill has no scope, so its search takes the row.
  Widget _rowControls({required bool skills}) => Row(
        children: [
          Expanded(flex: skills ? 2 : 1, child: _searchField(_controlHeight)),
          if (skills) ...[
            const SizedBox(width: 12),
            Expanded(flex: 3, child: _scopePicker(_controlHeight)),
          ],
        ],
      );

  Widget _searchField(double height) => SizedBox(
        height: height,
        child: _BoardSearchField(
          controller: _search,
          onChanged: _onQueryChanged,
          onClear: _clearQuery,
          dense: height < _controlHeight,
        ),
      );

  Widget _refreshButton() => IconButton(
        tooltip: 'Refresh',
        onPressed: _refresh,
        constraints: const BoxConstraints.tightFor(width: 44, height: 44),
        padding: EdgeInsets.zero,
        icon: const Icon(Icons.refresh_rounded),
      );

  /// Whether the open board has rows to export (none while loading or empty).
  bool _hasExport(RanksBoard board) => switch (board) {
        RanksBoard.skills =>
          ref.watch(skillsLeaderboardProvider).valueOrNull?.data.isNotEmpty ??
              false,
        RanksBoard.trueSkill => ref
                .watch(trueSkillLeaderboardProvider)
                .valueOrNull
                ?.standings
                .isNotEmpty ??
            false,
        RanksBoard.season => false,
      };

  // The CSV of the board as shown now (search and column sort applied),
  // refreshed each time the board lays out. The export button can sit in the
  // toolbar, outside the boards, so it reads these when tapped.
  (List<String>, List<List<Object?>>) Function()? _skillsCsv;
  (List<String>, List<List<Object?>>) Function()? _trueSkillCsv;

  Widget _exportButton(RanksBoard board) {
    final skills = board == RanksBoard.skills;
    return ExportCsvButton(
      fileBase: skills
          ? '${ref.watch(leaderboardEventProvider)?.name ?? 'season'} skills '
              'top ${AppConstants.leaderboardLimit}'
          : 'trueskill top ${AppConstants.leaderboardLimit}',
      build: () =>
          (skills ? _skillsCsv : _trueSkillCsv)?.call() ?? (const [], const []),
    );
  }

  static const double _controlHeight = 48;

  /// The toolbar row's fields: 40 inside its 46 px row (a pointer, not a
  /// thumb, reaches them).
  static const double _toolbarHeight = 40;

  /// Which events the skills board reads: the season's Signature/Worlds and
  /// the user's own events, or one event.
  Widget _scopePicker(double height) {
    final glass = GlassPalette.of(context);
    final theme = Theme.of(context);
    final scoped = ref.watch(leaderboardEventProvider);
    final choices = ref.watch(leaderboardScopeChoicesProvider);
    return SizedBox(
      height: height,
      child: GlassContainer(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        bevel: 10,
        child: DropdownButtonHideUnderline(
          child: DropdownButton<VexEvent?>(
            value: scoped,
            isExpanded: true,
            dropdownColor: theme.brightness == Brightness.dark
                ? VortexColors.graphite
                : VortexColors.paper,
            style: theme.textTheme.bodyMedium,
            icon: Icon(Icons.unfold_more_rounded,
                color: glass.textSecondary, size: 18),
            items: [
              const DropdownMenuItem<VexEvent?>(
                value: null,
                child: Text('Season — Signature, Worlds & my events'),
              ),
              for (final e in choices)
                DropdownMenuItem<VexEvent?>(
                  value: e,
                  child: Text(e.name,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (e) =>
                ref.read(leaderboardEventProvider.notifier).state = e,
          ),
        ),
      ),
    );
  }

  /// Season records and the model's record, the two cards Home used to carry.
  /// Each hides itself without data; when neither shows, say so.
  Widget _seasonTab() {
    final glass = GlassPalette.of(context);
    final scored = ref.watch(scorecardProvider);
    final records = ref.watch(seasonRecordsProvider);
    // The records card also leads with the season's top skills run, which is
    // only season-wide while no event scope is picked.
    final skills = ref.watch(leaderboardEventProvider) == null
        ? ref.watch(skillsLeaderboardProvider)
        : null;
    final loading =
        scored.isLoading || records.isLoading || (skills?.isLoading ?? false);
    final hasData =
        scored.valueOrNull != null ||
        !(records.valueOrNull?.isEmpty ?? true) ||
        (skills?.valueOrNull?.data.isNotEmpty ?? false);
    // Pull to refresh: on a phone this is the only way to reload the tab.
    if (!hasData && !loading) {
      return RefreshIndicator(
        onRefresh: _refreshSeason,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            EmptyState(
              icon: Icons.insights_rounded,
              message:
                  'No season records or model results yet. They appear once '
                  'matches have been played and priced.',
            ),
          ],
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final sideBySide = constraints.maxWidth >= 900;
        return RefreshIndicator(
          onRefresh: _refreshSeason,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context)),
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  'This season at a glance: standout matches and how the '
                  'prediction model is doing.',
                  style: Theme.of(
                    context,
                  ).textTheme.labelLarge?.copyWith(color: glass.textSecondary),
                ),
              ),
              if (sideBySide)
                const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: SeasonRecordsCard()),
                    SizedBox(width: 16),
                    Expanded(child: ScorecardCard()),
                  ],
                )
              else ...const [
                SeasonRecordsCard(),
                SizedBox(height: 16),
                ScorecardCard(),
              ],
            ],
          ),
        );
      },
    );
  }

  /// Whether this width gets the desktop board: columns under a sticky,
  /// sortable header. Matches the point where the rows themselves switch to
  /// their columnar layout (list padding 32 + row padding 24).
  static bool _isWide(double width) => width - 56 >= Breakpoints.wideRow;

  Widget _skillsTab() {
    final glass = GlassPalette.of(context);
    final theme = Theme.of(context);
    final scoped = ref.watch(leaderboardEventProvider);
    final standingsAsync = ref.watch(skillsLeaderboardProvider);
    final sort = ref.watch(skillsSortProvider);
    final myNumber = ref.watch(settingsProvider.select((s) => s.teamNumber));
    final railed = context.layoutSize.hasRail;

    // Which score decides the 100 on the board. Wide boards do this from the
    // column headers instead. On a phone the CSV export rides the same row.
    final chips = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final s in SkillsSort.values) ...[
            TapTarget(
              onTap: () => ref.read(skillsSortProvider.notifier).state = s,
              // A steel plate; the chosen one framed in red (selected), not
              // tinted, as on Settings' interval plates.
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                curve: Curves.easeOut,
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: glass.fillStrong,
                  borderRadius: const BorderRadius.all(Radius.circular(3)),
                  border: Border.all(
                    color: sort == s
                        ? theme.colorScheme.primary
                        : glass.border,
                  ),
                ),
                child: Text(
                  switch (s) {
                    SkillsSort.combined => 'Combined',
                    SkillsSort.driver => 'Driver',
                    SkillsSort.programming => 'Auton',
                  },
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color:
                        sort == s ? glass.textPrimary : glass.textSecondary,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
        ],
    );
    final sortChips = railed
        ? Padding(padding: const EdgeInsets.only(bottom: 8), child: chips)
        : SizedBox(
            height: 44,
            child: Row(
              children: [
                chips,
                const Spacer(),
                if (_hasExport(RanksBoard.skills))
                  _exportButton(RanksBoard.skills),
              ],
            ),
          );

    return LayoutBuilder(builder: (context, constraints) {
      final wide = _isWide(constraints.maxWidth);

      // One scroll view for both widths. Its rows are built on demand
      // (SliverList.builder), so the 100-row board never lays out more than
      // what is on screen. On a phone the search and scope are its first
      // slivers (they scroll away with the list); on desktop they sit in the
      // toolbar above.
      return RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(skillsLeaderboardProvider);
          await ref.read(skillsLeaderboardProvider.future);
        },
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            // A list sliver, not a box adapter: a focused search field is
            // kept alive when it scrolls off, so the keyboard stays up.
            if (!railed)
              SliverList.list(children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: _stackedControls(skills: true),
                ),
              ]),
            const SliverToBoxAdapter(child: SizedBox(height: 12)),
            if (!wide)
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverToBoxAdapter(child: sortChips),
              ),
            ...standingsAsync.when(
              data: (result) {
                // Rank is the team's place on the board, kept through
                // searching and column sorts.
                final (ranked, key) = _skillsRanked(
                  [result.data, sort],
                  () {
                    final ranked = [
                      for (final (i, s) in _sorted(result.data, sort)
                          .take(AppConstants.leaderboardLimit)
                          .indexed)
                        (i + 1, s),
                    ];
                    // One batched request for the visible rows' real names
                    // (the same fetch also feeds search: school, robot,
                    // location).
                    return (
                      ranked,
                      teamNamesKey(ranked.map((r) => r.$2.team.id)),
                    );
                  },
                );
                if (ranked.isEmpty) {
                  // On the season scope an empty board usually means the
                  // events it reads haven't started, not that nobody ran.
                  final waiting = scoped == null &&
                      (ref
                              .watch(skillsSeasonTargetsProvider)
                              .valueOrNull
                              ?.isEmpty ??
                          false);
                  return [
                    SliverToBoxAdapter(
                      child: EmptyState(
                        icon: Icons.leaderboard_rounded,
                        message: waiting
                            ? 'No Signature or Worlds events have started '
                                'yet this season.'
                            : 'No skills runs recorded for this scope yet.',
                      ),
                    ),
                  ];
                }
                final names =
                    ref.watch(teamNamesProvider(key)).valueOrNull ?? const {};
                final teams = ref
                        .watch(teamRecordsProvider(key))
                        .valueOrNull ??
                    const {};
                final matching = _searching
                    ? _skillsMatching(
                        [ranked, teams, _query],
                        () => _matching(ranked, teams,
                            idOf: (s) => s.team.id,
                            numberOf: (s) => s.team.name))
                    : ranked;
                final rows = wide
                    ? _skillsRows(
                        [matching, names, _skillsOrder, _skillsAscending],
                        () => _orderSkills(matching, names))
                    : matching;
                _skillsCsv = () => (
                      [
                        'Rank', 'Team number', 'Team name', 'Driver',
                        'Programming', 'Combined', 'Driver attempts',
                        'Programming attempts',
                      ],
                      [
                        for (final (rank, s) in rows)
                          [
                            rank,
                            s.team.name,
                            names[s.team.id],
                            s.driverBest,
                            s.programmingBest,
                            s.combined,
                            s.driverAttempts,
                            s.programmingAttempts,
                          ],
                      ],
                    );
                return [
                  if (result.fromCache && scoped != null)
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      sliver: SliverToBoxAdapter(
                        child:
                            StaleDataBanner(lastUpdated: result.lastUpdated),
                      ),
                    ),
                  if (_searching)
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      sliver: SliverToBoxAdapter(
                        child: _resultCaption(rows.length, ranked.length),
                      ),
                    ),
                  if (wide && rows.isNotEmpty)
                    _stickyHeader(_skillsHeader(sort)),
                  if (rows.isEmpty)
                    SliverToBoxAdapter(child: _noMatch())
                  else
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                          16, wide ? 8 : 0, 16, scrollEndPadding(context)),
                      // One panel; no per-row entrance — slices sliding in
                      // separately would tear the panel apart.
                      sliver: SliverList.builder(
                        itemCount: rows.length,
                        itemBuilder: grouped(rows.length, (context, i) {
                          final (rank, s) = rows[i];
                          return SkillsStandingTile(
                            rank: rank,
                            standing: s,
                            teamName: names[s.team.id],
                            captions: !wide,
                            onTap: () => _openTeam(teamId: s.team.id),
                            highlighted: s.team.name.toUpperCase() ==
                                myNumber.toUpperCase(),
                          );
                        }),
                      ),
                    ),
                ];
              },
              loading: () => const [
                SliverToBoxAdapter(child: SkeletonList(count: 8)),
              ],
              error: (e, _) => [
                SliverToBoxAdapter(
                  child: EmptyState(
                    icon: Icons.wifi_off_rounded,
                    message: 'Couldn\'t load skills data.\n$e',
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    });
  }

  List<SkillsStanding> _sorted(List<SkillsStanding> input, SkillsSort sort) {
    final list = [...input];
    switch (sort) {
      case SkillsSort.combined:
        list.sort((a, b) => b.combined.compareTo(a.combined));
      case SkillsSort.driver:
        list.sort((a, b) => b.driverBest.compareTo(a.driverBest));
      case SkillsSort.programming:
        list.sort((a, b) => b.programmingBest.compareTo(a.programmingBest));
    }
    return list;
  }

  /// Desktop reorder of the visible (rank, standing) rows.
  List<(int, SkillsStanding)> _orderSkills(
    List<(int, SkillsStanding)> rows,
    Map<int, String> names,
  ) {
    final out = [...rows];
    int cmp((int, SkillsStanding) a, (int, SkillsStanding) b) =>
        switch (_skillsOrder) {
          _RowOrder.team => a.$2.team.name
              .toUpperCase()
              .compareTo(b.$2.team.name.toUpperCase()),
          _ => a.$1.compareTo(b.$1),
        };
    out.sort((a, b) => _skillsAscending ? cmp(a, b) : cmp(b, a));
    return out;
  }

  Widget _skillsHeader(SkillsSort sort) {
    final byRank = _skillsOrder == _RowOrder.rank;
    void score(SkillsSort s) {
      ref.read(skillsSortProvider.notifier).state = s;
      setState(() {
        _skillsOrder = _RowOrder.rank;
        _skillsAscending = true;
      });
    }

    void local(_RowOrder order) => setState(() {
          if (_skillsOrder == order) {
            _skillsAscending = !_skillsAscending;
          } else {
            _skillsOrder = order;
            _skillsAscending = true;
          }
        });

    return _ColumnHeaderBar(
      cells: [
        _HeaderCell('#',
            width: SkillsColumns.rank,
            active: byRank,
            ascending: _skillsAscending,
            onTap: () => local(_RowOrder.rank)),
        _HeaderCell('Team',
            flex: true,
            active: _skillsOrder == _RowOrder.team,
            ascending: _skillsAscending,
            onTap: () => local(_RowOrder.team)),
        _HeaderCell('Driver',
            width: SkillsColumns.driver,
            alignEnd: true,
            active: byRank && sort == SkillsSort.driver,
            onTap: () => score(SkillsSort.driver)),
        _HeaderCell('Auton',
            width: SkillsColumns.auton,
            alignEnd: true,
            active: byRank && sort == SkillsSort.programming,
            onTap: () => score(SkillsSort.programming)),
        const _HeaderCell('Runs', width: SkillsColumns.runs, alignEnd: true),
        _HeaderCell('Combined',
            width: SkillsColumns.combined,
            alignEnd: true,
            active: byRank && sort == SkillsSort.combined,
            onTap: () => score(SkillsSort.combined)),
      ],
    );
  }

  /// Every standings row taps through to the team's detail page; the row
  /// only carries a lightweight ref, so the screen hydrates from the id.
  void _openTeam({required int teamId}) {
    AppNav.openTeam(context, teamId: teamId);
  }

  /// Microsoft TrueSkill, ranked by the conservative estimate μ − 3σ. The
  /// MacServer keeps `trueskill_ratings` current as qualification matches
  /// finish; this board shows the top [AppConstants.leaderboardLimit].
  Widget _trueSkillTab() {
    final glass = GlassPalette.of(context);
    final theme = Theme.of(context);
    final boardAsync = ref.watch(trueSkillLeaderboardProvider);
    final myNumber = ref.watch(settingsProvider.select((s) => s.teamNumber));
    final railed = context.layoutSize.hasRail;

    return LayoutBuilder(builder: (context, constraints) {
      final wide = _isWide(constraints.maxWidth);
      // One scroll view in every state, so a phone's search field (its first
      // sliver) stays put while the board loads, errs or fills.
      return RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(trueSkillLeaderboardProvider);
          await ref.read(trueSkillLeaderboardProvider.future);
        },
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            // A list sliver, not a box adapter: a focused search field is
            // kept alive when it scrolls off, so the keyboard stays up.
            if (!railed)
              SliverList.list(children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: _stackedControls(skills: false),
                ),
              ]),
            ...boardAsync.when(
              data: (board) {
                if (board.standings.isEmpty) {
                  return [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                      sliver: SliverToBoxAdapter(
                        child: EmptyState(
                          icon: Icons.insights_rounded,
                          message:
                              'No TrueSkill board for this season yet — it\'s '
                              'early. Ratings appear as soon as season matches '
                              'are played and synced. Pull to refresh.',
                        ),
                      ),
                    ),
                  ];
                }
                // Rank is the team's place on the board, kept through searching
                // and column sorts.
                final (ranked, key) = _trueSkillRanked(
                  [board.standings],
                  () {
                    final ranked = [
                      for (final (i, s) in board.standings
                          .take(AppConstants.leaderboardLimit)
                          .indexed)
                        (i + 1, s),
                    ];
                    // One batched request for the visible rows' real names (the
                    // same fetch also feeds search: school, robot, location).
                    return (ranked, teamNamesKey(ranked.map((r) => r.$2.teamId)));
                  },
                );
                final names =
                    ref.watch(teamNamesProvider(key)).valueOrNull ?? const {};
                final teams =
                    ref.watch(teamRecordsProvider(key)).valueOrNull ?? const {};
                final matching = _searching
                    ? _trueSkillMatching(
                        [ranked, teams, _query],
                        () => _matching(ranked, teams,
                            idOf: (s) => s.teamId, numberOf: (s) => s.teamNumber))
                    : ranked;
                final rows = wide
                    ? _trueSkillRows(
                        [matching, _trueSkillOrder, _trueSkillAscending],
                        () => _orderTrueSkill(matching))
                    : matching;

                final info = GlassContainer(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  bevel: 10,
                  margin: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    board.precomputed
                        // Deliberately no match count here: the query returns
                        // the season's top slice, so any total derived from it
                        // describes the slice, not the season, and the old
                        // "~N matches" was simply wrong.
                        ? 'Season-wide Microsoft TrueSkill (qualification '
                            'matches only), ranked by μ − 3σ · top '
                            '${board.standings.length} teams · synced '
                            '${DateHelpers.relative(board.syncedAt)}'
                        : 'Computed on-device (Microsoft TrueSkill) from '
                            '${board.matchCount} matches across ${board.eventCount} '
                            'event${board.eventCount == 1 ? '' : 's'} this season. '
                            'Grows as you browse events.',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: glass.textSecondary),
                  ),
                );

                _trueSkillCsv = () => (
                      [
                        'Rank', 'Team number', 'Team name', 'TrueSkill',
                        'Mu', 'Sigma', 'Matches',
                      ],
                      [
                        for (final (rank, s) in rows)
                          [
                            rank,
                            s.teamNumber,
                            names[s.teamId],
                            s.rating.conservative,
                            s.rating.mu,
                            s.rating.sigma,
                            s.played,
                          ],
                      ],
                    );
                // Rows are built on demand. The export button rides the caption
                // row on a phone; with a rail it is in the toolbar.
                return [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    sliver: SliverToBoxAdapter(
                      child: _exportRow(
                        caption: _searching
                            ? _resultCaption(rows.length, ranked.length)
                            : info,
                        button: railed || !_hasExport(RanksBoard.trueSkill)
                            ? null
                            : _exportButton(RanksBoard.trueSkill),
                      ),
                    ),
                  ),
                  if (wide && rows.isNotEmpty)
                    _stickyHeader(_trueSkillHeader()),
                  if (rows.isEmpty)
                    SliverToBoxAdapter(child: _noMatch())
                  else
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                          16, wide ? 8 : 0, 16, scrollEndPadding(context)),
                      sliver: SliverList.builder(
                        itemCount: rows.length,
                        itemBuilder: grouped(rows.length, (context, i) {
                          final (rank, s) = rows[i];
                          return _trueSkillRow(
                            theme,
                            glass,
                            rank: rank,
                            standing: s,
                            teamName: names[s.teamId],
                            wide: wide,
                            highlighted: s.teamNumber.toUpperCase() ==
                                myNumber.toUpperCase(),
                          );
                        }),
                      ),
                    ),
                ];
              },
              loading: () => const [
                SliverToBoxAdapter(child: SkeletonList(count: 8)),
              ],
              error: (e, _) => [
                SliverToBoxAdapter(
                  child: EmptyState(
                    icon: Icons.wifi_off_rounded,
                    message: 'Couldn\'t compute TrueSkill.\n$e',
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    });
  }

  // ---- Search -----------------------------------------------------------------

  bool get _searching => _query.trim().isNotEmpty;

  void _onQueryChanged(String q) => setState(() => _query = q);

  void _clearQuery() {
    _search.clear();
    setState(() => _query = '');
  }

  /// The rows of [ranked] (rank, standing) that match the typed query, in
  /// their current order. A row is searched as one phrase made of the team
  /// number plus everything the team record says: name, school, robot and
  /// location.
  List<(int, T)> _matching<T>(
    List<(int, T)> ranked,
    Map<int, Team> teams, {
    required int Function(T) idOf,
    required String Function(T) numberOf,
  }) =>
      Fuzzy.filter<(int, T)>(ranked, _query, (row) {
        final t = teams[idOf(row.$2)];
        return [
          numberOf(row.$2),
          t?.teamName,
          t?.organization,
          t?.robotName,
          t?.location.display,
        ];
      });

  /// The board's caption with the CSV export at the right end (a phone's
  /// TrueSkill tab; elsewhere the export is in the toolbar or on the sort
  /// row).
  Widget _exportRow({required Widget caption, Widget? button}) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: caption),
          if (button != null) ...[const SizedBox(width: 4), button],
        ],
      );

  /// "3 of 100 teams match …" — a live region so a screen reader announces
  /// the new count as the user types.
  Widget _resultCaption(int shown, int total) {
    final glass = GlassPalette.of(context);
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Text(
          '$shown of $total teams match “${_query.trim()}”',
          style: Theme.of(context)
              .textTheme
              .labelLarge
              ?.copyWith(color: glass.textSecondary),
        ),
      ),
    );
  }

  /// Nothing on the board matches. The board is the top
  /// [AppConstants.leaderboardLimit], so the likeliest reason is a team
  /// ranked below it — offer the whole-field search instead of a dead end.
  Widget _noMatch() {
    final q = _query.trim();
    return EmptyState(
      icon: Icons.search_off_rounded,
      message: 'No team in the top ${AppConstants.leaderboardLimit} matches '
          '“$q”. Teams ranked lower aren\'t on this board.',
      action: TextButton.icon(
        onPressed: () => GoRouter.of(context)
            .go(ShellRouteState(AppTab.search, query: q).location),
        icon: const Icon(Icons.search_rounded, size: 18),
        label: const Text('Search all teams'),
      ),
    );
  }

  List<(int, TrueSkillStanding)> _orderTrueSkill(
      List<(int, TrueSkillStanding)> rows) {
    final out = [...rows];
    int cmp((int, TrueSkillStanding) a, (int, TrueSkillStanding) b) =>
        switch (_trueSkillOrder) {
          _RowOrder.team => a.$2.teamNumber
              .toUpperCase()
              .compareTo(b.$2.teamNumber.toUpperCase()),
          // Natural directions: higher μ / more matches first, lower σ
          // (more certain) first.
          _RowOrder.mu => b.$2.rating.mu.compareTo(a.$2.rating.mu),
          _RowOrder.sigma => a.$2.rating.sigma.compareTo(b.$2.rating.sigma),
          _RowOrder.played => b.$2.played.compareTo(a.$2.played),
          _RowOrder.rank => a.$1.compareTo(b.$1),
        };
    out.sort((a, b) => _trueSkillAscending ? cmp(a, b) : cmp(b, a));
    return out;
  }

  Widget _trueSkillHeader() {
    void local(_RowOrder order) => setState(() {
          if (_trueSkillOrder == order) {
            _trueSkillAscending = !_trueSkillAscending;
          } else {
            _trueSkillOrder = order;
            _trueSkillAscending = true;
          }
        });
    _HeaderCell cell(String label, _RowOrder order,
            {double? width, bool flex = false, bool alignEnd = false}) =>
        _HeaderCell(label,
            width: width,
            flex: flex,
            alignEnd: alignEnd,
            active: _trueSkillOrder == order,
            ascending: _trueSkillAscending,
            onTap: () => local(order));
    return _ColumnHeaderBar(
      cells: [
        cell('#', _RowOrder.rank, width: TrueSkillColumns.rank),
        cell('Team', _RowOrder.team, flex: true),
        cell('μ', _RowOrder.mu, width: TrueSkillColumns.mu, alignEnd: true),
        cell('σ', _RowOrder.sigma,
            width: TrueSkillColumns.sigma, alignEnd: true),
        cell('Matches', _RowOrder.played,
            width: TrueSkillColumns.played, alignEnd: true),
        // The board's own order: conservative score, best first.
        cell('TrueSkill', _RowOrder.rank,
            width: TrueSkillColumns.score, alignEnd: true),
      ],
    );
  }

  Widget _trueSkillRow(
    ThemeData theme,
    GlassPalette glass, {
    required int rank,
    required TrueSkillStanding standing,
    required bool highlighted,
    String? teamName,
    bool wide = false,
  }) {
    if (wide) {
      return GlassContainer(
        onTap: () => _openTeam(teamId: standing.teamId),
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        bevel: 10,
        emphasized: highlighted,
        child: Row(
          children: [
            RankBadge(rank, highlighted: highlighted),
            const SizedBox(width: 12),
            Expanded(
              child: TeamIdentity(
                name: teamName,
                number: standing.teamNumber,
              ),
            ),
            StatCell(standing.rating.mu.toStringAsFixed(1),
                width: TrueSkillColumns.mu),
            StatCell(standing.rating.sigma.toStringAsFixed(1),
                width: TrueSkillColumns.sigma),
            StatCell('${standing.played}', width: TrueSkillColumns.played),
            StatCell(
              standing.rating.conservative.toStringAsFixed(1),
              width: TrueSkillColumns.score,
              strong: true,
              color: highlighted ? theme.colorScheme.primary : null,
            ),
          ],
        ),
      );
    }
    return GlassContainer(
      onTap: () => _openTeam(teamId: standing.teamId),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      bevel: 10,
      emphasized: highlighted,
      child: Row(
        children: [
          RankBadge(rank, highlighted: highlighted),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TeamIdentity(
                  name: teamName,
                  number: standing.teamNumber,
                ),
                const SizedBox(height: 2),
                Text(
                  'μ ${standing.rating.mu.toStringAsFixed(1)} · '
                  'σ ${standing.rating.sigma.toStringAsFixed(1)} · '
                  '${standing.played} matches',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: glass.textSecondary),
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                standing.rating.conservative.toStringAsFixed(1),
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                  color: highlighted ? theme.colorScheme.primary : null,
                ),
              ),
              Text(
                'TrueSkill',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: glass.textSecondary),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// A column header that stays pinned to the top of the board while the
  /// rows scroll beneath it.
  Widget _stickyHeader(Widget bar) => SliverPersistentHeader(
        pinned: true,
        delegate: _HeaderDelegate(bar),
      );
}

class _HeaderDelegate extends SliverPersistentHeaderDelegate {
  final Widget bar;

  const _HeaderDelegate(this.bar);

  static const _height = 46.0;

  @override
  double get minExtent => _height;

  @override
  double get maxExtent => _height;

  @override
  Widget build(
          BuildContext context, double shrinkOffset, bool overlapsContent) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: bar,
      );

  @override
  bool shouldRebuild(_HeaderDelegate oldDelegate) => oldDelegate.bar != bar;
}

/// The sticky header strip: an opaque droplet stone (rows slide under it,
/// never show through) holding one cell per column.
class _ColumnHeaderBar extends StatelessWidget {
  final List<_HeaderCell> cells;

  const _ColumnHeaderBar({required this.cells});

  @override
  Widget build(BuildContext context) {
    return GlassContainer(
      bevel: 10,
      emphasized: false,
      // Row padding (12) + the badge column keep the header aligned with
      // the row cells beneath it.
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: SizedBox(
        height: 46,
        child: Row(
          children: [
            for (final c in cells)
              c.flex ? Expanded(child: c) : SizedBox(width: c.width, child: c),
          ],
        ),
      ),
    );
  }
}

class _HeaderCell extends StatelessWidget {
  final String label;
  final double? width;
  final bool flex;
  final bool alignEnd;
  final bool active;
  final bool ascending;
  final VoidCallback? onTap;

  const _HeaderCell(
    this.label, {
    this.width,
    this.flex = false,
    this.alignEnd = false,
    this.active = false,
    this.ascending = true,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final color = active
        ? VortexColors.onTint(context, theme.colorScheme.primary)
        : glass.textSecondary;
    final text = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            label.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: color,
              letterSpacing: 1.6,
              fontWeight: active ? FontWeight.w800 : FontWeight.w600,
            ),
          ),
        ),
        if (active && onTap != null)
          Icon(
            ascending
                ? Icons.arrow_drop_down_rounded
                : Icons.arrow_drop_up_rounded,
            size: 18,
            color: color,
          ),
      ],
    );
    final aligned = Align(
      alignment: alignEnd ? Alignment.centerRight : Alignment.centerLeft,
      child: text,
    );
    if (onTap == null) return aligned;
    return TapTarget(
      onTap: onTap,
      tooltip: 'Sort by $label',
      child: aligned,
    );
  }
}

/// The boards' search box. Styled by the theme's input decoration (flap-black
/// field, 4 px radius, red focus ring); filtering happens per keystroke on
/// the 100 rows already in memory, so there is nothing to debounce.
class _BoardSearchField extends StatelessWidget {
  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  /// The 40 px toolbar variant: the same field, less vertical padding.
  final bool dense;

  const _BoardSearchField({
    required this.controller,
    required this.onChanged,
    required this.onClear,
    this.dense = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return TextField(
      controller: controller,
      onChanged: onChanged,
      textInputAction: TextInputAction.search,
      autocorrect: false,
      enableSuggestions: false,
      style: theme.textTheme.bodyMedium,
      cursorColor: theme.colorScheme.primary,
      decoration: InputDecoration(
        hintText: 'Search team number, name or school',
        prefixIcon: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          // Centred: the field is taller than the glyph's box now that it
          // shares a row with the scope picker.
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: VortexGlyph(VortexGlyphKind.search,
                size: 17, color: glass.textSecondary),
          ),
        ),
        prefixIconConstraints:
            const BoxConstraints(minWidth: 41, minHeight: 38),
        suffixIcon: ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (context, value, _) => value.text.isEmpty
              ? const SizedBox.shrink()
              : IconButton(
                  tooltip: 'Clear search',
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  onPressed: onClear,
                  icon: Icon(Icons.close_rounded, color: glass.textSecondary),
                ),
        ),
        suffixIconConstraints:
            const BoxConstraints(minWidth: 40, minHeight: 38),
        contentPadding:
            EdgeInsets.symmetric(vertical: dense ? 8 : 10, horizontal: 12),
      ),
    );
  }
}
