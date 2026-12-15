import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../config/constants.dart';
import '../../providers/data_providers.dart';
import '../../providers/search_provider.dart';
import '../layout/breakpoints.dart';
import '../navigation/app_nav.dart';
import '../navigation/app_routes.dart';
import '../navigation/keyboard_shortcuts.dart';
import '../theme/colors.dart';
import '../widgets/common.dart';
import '../widgets/competition_card.dart';
import '../widgets/glass_container.dart';
import '../widgets/skeletons.dart';

class SearchScreen extends ConsumerStatefulWidget {
  /// The search text carried in the URL (`/search?q=…`). A change that
  /// didn't come from typing here (deep link, Back/Forward) replaces the
  /// field's text and runs the search.
  final String? urlQuery;

  const SearchScreen({super.key, this.urlQuery});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final _controller = TextEditingController();

  /// URL write-back runs on the same 1 s debounce as the search itself.
  Timer? _urlSync;

  /// The query this screen last wrote into the URL — so the URL catching up
  /// with what was typed is not mistaken for an external change.
  String? _writtenQuery;

  @override
  void initState() {
    super.initState();
    final q = widget.urlQuery?.trim() ?? '';
    if (q.isNotEmpty) {
      _controller.text = q;
      _writtenQuery = q;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.read(searchProvider.notifier).onQueryChanged(q);
      });
    }
  }

  @override
  void didUpdateWidget(SearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final q = widget.urlQuery?.trim() ?? '';
    if (q != (oldWidget.urlQuery?.trim() ?? '') &&
        q != _writtenQuery &&
        q != _controller.text.trim()) {
      _writtenQuery = q;
      _controller.text = q;
      ref.read(searchProvider.notifier).onQueryChanged(q);
    }
  }

  @override
  void dispose() {
    _urlSync?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String q) {
    ref.read(searchProvider.notifier).onQueryChanged(q);
    if (!kIsWeb) return;
    _urlSync?.cancel();
    _urlSync = Timer(AppConstants.searchDebounce, () {
      if (!mounted) return;
      final current = ShellRouteState.fromUri(
              Uri.parse(TabMemory.locationFor(AppTab.search))) ??
          const ShellRouteState(AppTab.search);
      final next = current.copyWith(query: q.trim());
      // Only while Search is the visible tab — never yank the user back.
      if (next != current && TabMemory.current.value == AppTab.search) {
        _writtenQuery = q.trim();
        GoRouter.of(context).go(next.location);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final results = ref.watch(searchProvider);

    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: GlassContainer(
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
              bevel: 12,
              child: Row(
                children: [
                  Icon(Icons.search_rounded,
                      color: glass.textSecondary, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      focusNode: searchFieldFocus,
                      onChanged: _onChanged,
                      style: theme.textTheme.bodyLarge,
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        hintText: 'Search teams or events…',
                        hintStyle: theme.textTheme.bodyLarge
                            ?.copyWith(color: glass.textSecondary),
                        border: InputBorder.none,
                      ),
                    ),
                  ),
                  if (results.query.isNotEmpty)
                    webTooltip(
                      'Clear search',
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: () {
                            _controller.clear();
                            _onChanged('');
                          },
                          child: Icon(Icons.close_rounded,
                              color: glass.textSecondary, size: 20),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Expanded(child: _body(results)),
        ],
      ),
    );
  }

  /// Two columns of cards once the list is given a desktop-wide column
  /// (Search with no detail open on a wide window); one everywhere else.
  int _columnsFor(double width) => width >= 900 ? 2 : 1;

  /// Results read as a board: one grouped panel per column. With more than
  /// one column the cards are dealt column-major (the first ⌈n/c⌉ down the
  /// left), so reading order runs down each board, not across rows.
  Widget _cards(List<Widget> cards, int columns) {
    if (columns <= 1 || cards.length < 2) return GroupedColumn(children: cards);
    final per = (cards.length / columns).ceil();
    final cols = <List<Widget>>[
      for (var c = 0; c < columns; c++)
        cards.sublist(
          (c * per).clamp(0, cards.length),
          ((c + 1) * per).clamp(0, cards.length),
        ),
    ]..removeWhere((c) => c.isEmpty);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, col) in cols.indexed) ...[
          if (i > 0) const SizedBox(width: 16),
          Expanded(child: GroupedColumn(children: col)),
        ],
      ],
    );
  }

  /// Shown before anything is typed: search hint + upcoming Signature events.
  Widget _idleBody(int columns) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final signatureAsync = ref.watch(signatureEventsProvider);

    return ListView(
      padding: EdgeInsets.fromLTRB(16, 8, 16, scrollEndPadding(context)),
      children: [
        Text(
          'Search by team number (1698V), event SKU (RE-V5RC-…), '
          'or event name.',
          style:
              theme.textTheme.bodySmall?.copyWith(color: glass.textSecondary),
        ),
        const SectionHeader('Upcoming Signature Events'),
        signatureAsync.when(
          data: (events) => events.isEmpty
              ? const EmptyState(
                  icon: Icons.workspace_premium_rounded,
                  message: 'No upcoming Signature events found '
                      'for this season.',
                )
              : _cards([
                  for (final (i, event) in events.indexed)
                    CompetitionCard(
                      event: event,
                      heroTag: 'event-${event.id}',
                      onTap: () => AppNav.openEvent(context, event: event),
                    ).staggeredAppear(context, i),
                ], columns),
          loading: () => const SkeletonPulse(
            child: Column(
              children: [SkeletonCard(), SkeletonCard(), SkeletonCard()],
            ),
          ),
          error: (_, _) => const EmptyState(
            icon: Icons.wifi_off_rounded,
            message: 'Couldn\'t load Signature events.',
          ),
        ),
      ],
    );
  }

  Widget _body(SearchResults results) => LayoutBuilder(
        builder: (context, constraints) => _bodyFor(
            results, _columnsFor(constraints.maxWidth), constraints.maxWidth),
      );

  Widget _bodyFor(SearchResults results, int columns, double width) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);

    if (results.query.isEmpty) {
      return _idleBody(columns);
    }
    if (results.isLoading) {
      // Layout-shaped placeholders: a couple of team rows, then event cards.
      return SkeletonPulse(
        child: ListView(
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context)),
          children: const [
            SkeletonTile(),
            SkeletonTile(),
            SizedBox(height: 12),
            SkeletonCard(),
            SkeletonCard(),
            SkeletonCard(),
          ],
        ),
      );
    }
    if (results.isEmpty) {
      // Say what was actually searched, so an empty result is debuggable:
      // a healthy index means "genuinely no match"; 0 events or an error
      // means the season index never loaded.
      final indexAsync = ref.watch(eventIndexProvider);
      final indexNote = indexAsync.when(
        data: (index) => index.isEmpty
            ? '\n\nEvent index is empty — the season list couldn\'t be '
                'loaded from the VEX API. Check the connection dot in '
                'Settings and try again.'
            : '\n\nSearched ${index.length} events from the last '
                '${index.map((e) => e.season.id).toSet().length > 1 ? 'few seasons' : 'season'}.',
        loading: () => '\n\nStill indexing this season\'s events — '
            'try again in a few seconds.',
        error: (_, _) => '\n\nEvent index failed to load — check your '
            'connection and pull to refresh.',
      );
      return EmptyState(
        icon: Icons.search_off_rounded,
        message: 'Nothing found for "${results.query}".$indexNote',
      );
    }

    final hasTeams = results.teams.isNotEmpty;
    final hasEvents =
        results.currentEvents.isNotEmpty || results.pastEvents.isNotEmpty;

    /// The Teams header + board, split into [cols] columns of rows.
    List<Widget> teamsSection(int cols) => [
          const SectionHeader('Teams'),
          _cards([
            for (final (i, team) in results.teams.indexed)
              Hero(
                tag: 'team-${team.id}',
                child: Material(
                  type: MaterialType.transparency,
                  child: GlassContainer(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                    bevel: 10,
                    onTap: () => AppNav.openTeam(context, team: team),
                    child: Row(
                      children: [
                        GlassChip(
                          child: Text(
                            team.number,
                            style: theme.textTheme.labelSmall
                                ?.copyWith(letterSpacing: 0.8),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                team.teamName ?? team.number,
                                style: theme.textTheme.titleMedium,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (team.organization != null &&
                                  team.organization!.isNotEmpty)
                                Text(
                                  team.organization!,
                                  style: theme.textTheme.bodySmall
                                      ?.copyWith(color: glass.textSecondary),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              // Grade rides on the location line: as a
                              // trailing label it cut the team's name short
                              // on a phone.
                              if (team.location.display.isNotEmpty ||
                                  team.grade != null)
                                Text(
                                  [
                                    if (team.location.display.isNotEmpty)
                                      team.location.display,
                                    if (team.grade != null) team.grade!,
                                  ].join(' · '),
                                  style: theme.textTheme.bodySmall
                                      ?.copyWith(color: glass.textSecondary),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        Icon(Icons.chevron_right_rounded,
                            size: 20, color: glass.textSecondary),
                      ],
                    ),
                  ),
                ),
              ).staggeredAppear(context, i),
          ], cols),
        ];

    /// "Events — This Season" then "Past Events", each header + board.
    List<Widget> eventsSections(int cols) => [
        if (results.currentEvents.isNotEmpty) ...[
          const SectionHeader('Events — This Season'),
          _cards([
            for (final (i, event) in results.currentEvents.indexed)
              CompetitionCard(
                event: event,
                heroTag: 'event-${event.id}',
                onTap: () => AppNav.openEvent(context, event: event),
              ).staggeredAppear(context, i),
          ], cols),
        ],
        if (results.pastEvents.isNotEmpty) ...[
          const SectionHeader('Past Events'),
          _cards([
            for (final (i, event) in results.pastEvents.indexed)
              CompetitionCard(
                event: event,
                heroTag: 'event-${event.id}',
                onTap: () => AppNav.openEvent(context, event: event),
              ).staggeredAppear(context, i),
          ], cols),
        ],
        ];

    // Two top-aligned columns (teams | events) once the pane is wide enough
    // to give each a readable board; otherwise today's stacked order, with
    // a single kind of result free to use the 2-up rows.
    final padding = EdgeInsets.fromLTRB(16, 4, 16, scrollEndPadding(context));
    if (width >= 1000 && hasTeams && hasEvents) {
      return ListView(
        padding: padding,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: Column(children: teamsSection(1))),
              const SizedBox(width: 16),
              Expanded(child: Column(children: eventsSections(1))),
            ],
          ),
        ],
      );
    }
    return ListView(
      padding: padding,
      children: [
        if (hasTeams) ...teamsSection(columns),
        ...eventsSections(columns),
      ],
    );
  }
}
