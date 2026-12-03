import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/event.dart';
import '../../providers/auth_provider.dart';
import '../../providers/data_providers.dart';
import '../../providers/favorites_provider.dart';
import '../../providers/settings_provider.dart';
import '../../providers/tournament_provider.dart';
import '../../utils/greetings.dart';
import '../layout/breakpoints.dart';
import '../navigation/app_nav.dart';
import '../navigation/app_routes.dart';
import '../theme/colors.dart';
import '../widgets/common.dart';
import '../widgets/competition_card.dart';
import '../widgets/dashboard_cards.dart';
import '../widgets/flap.dart';
import '../widgets/glass_container.dart';
import '../widgets/skeletons.dart';
import 'auth_screen.dart';

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final settings = ref.watch(settingsProvider);
    final eventsAsync = ref.watch(myEventsProvider);
    final nextEvent = ref.watch(nextEventProvider);
    final wide = context.layoutSize.isExpanded;

    return SafeArea(
      bottom: false,
      child: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(myTeamProvider);
          ref.invalidate(myEventsProvider);
          await ref.read(myEventsProvider.future);
        },
        child: _layout(context, wide, [
          // Logo + greeting + connection dot (the desktop top bar already
          // carries the logo, wordmark and connection dot).
          if (context.layoutSize.hasRail)
            Text(
              Greetings.forNow(),
              style: theme.textTheme.headlineMedium,
            ).animate().fadeIn(duration: 350.ms).slideY(begin: -0.06)
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // The board's header: the wordmark on flaps, the
                // connection lamp at the far end.
                const Row(
                  children: [
                    FlapText('VEX VORTEX', size: 16, introOnce: true),
                    Spacer(),
                    ConnectionDot(),
                  ],
                ),
                const SizedBox(height: 14),
                Text(Greetings.forNow(), style: theme.textTheme.headlineMedium),
              ],
            ).animate().fadeIn(duration: 350.ms).slideY(begin: -0.06),

          if (settings.teamNumber.isEmpty)
            GlassContainer(
              margin: const EdgeInsets.only(top: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Set your team number',
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Enter your VEX team number (e.g. 1698V) to load your '
                    'competitions, your next match and your rank.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: glass.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: () => AppNav.goTab(context, AppTab.settings),
                    child: const Text('SET TEAM NUMBER'),
                  ),
                ],
              ),
            ).staggeredAppear(context, 1),
          if (settings.teamNumber.isEmpty)
            ..._firstRunEvents(context, ref, wide)
          else ...[
            const SectionHeader('Next Competition'),
            ..._nextCompetition(context, ref, nextEvent, eventsAsync),
            ..._seasonSections(context, ref, nextEvent.value, wide),
          ],
          ..._savedSection(context, ref),
        ]),
      ),
    );
  }

  /// Phone/tablet: one column. Desktop: the main column plus a dashboard
  /// rail — what's live right now, the season's leaders and how the model
  /// has been doing — so a wide window shows more than a longer list.
  Widget _layout(BuildContext context, bool wide, List<Widget> main) {
    const side = [
      LiveNowCard(),
      SizedBox(height: 14),
      SeasonLeadersCard(),
      SizedBox(height: 14),
      ScorecardCard(),
    ];
    if (!wide) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context)),
        children: [
          ...main,
          if (context.layoutSize.hasRail) ...[
            const SectionHeader('Around the season'),
            ...side,
          ],
        ],
      );
    }
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        24,
        16,
        24,
        MediaQuery.paddingOf(context).bottom + 24,
      ),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: main,
              ),
            ),
            const SizedBox(width: 24),
            SizedBox(
              width: 380,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 56),
                  for (final (i, w) in side.indexed)
                    w is SizedBox ? w : w.staggeredAppear(context, i),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// What a new teammate sees before they've set a team number: not an empty
  /// river under a prompt, but the season's upcoming Signature events (the same
  /// list Search opens with), so there is something to explore straight away.
  List<Widget> _firstRunEvents(BuildContext context, WidgetRef ref, bool wide) {
    final signature = ref.watch(signatureEventsProvider);
    return [
      const SectionHeader('Upcoming Signature Events'),
      ...signature.when(
        data: (events) {
          if (events.isEmpty) return const <Widget>[];
          final cards = [
            for (final (i, event) in events.take(8).indexed)
              CompetitionCard(
                event: event,
                heroTag: 'event-${event.id}',
                onTap: () => _openDetail(context, event),
              ).staggeredAppear(context, i),
          ];
          return [GroupedColumn(children: cards)];
        },
        loading: () => const [SkeletonPulse(child: SkeletonCard())],
        error: (_, _) => const <Widget>[],
      ),
    ];
  }

  List<Widget> _nextCompetition(
    BuildContext context,
    WidgetRef ref,
    AsyncValue<VexEvent?> nextEvent,
    AsyncValue eventsAsync,
  ) {
    final result = ref.watch(myEventsProvider).value;
    return [
      if (result != null && result.fromCache)
        StaleDataBanner(lastUpdated: result.lastUpdated),
      nextEvent.when(
        data: (event) {
          if (event == null) {
            return const EmptyState(
              icon: Icons.event_busy_rounded,
              message: 'No upcoming competitions found for this season.',
            );
          }
          return CompetitionCard(
            event: event,
            hero: true,
            heroTag: 'event-${event.id}',
            onTap: () => _openDetail(context, event),
            onEnterTournamentMode: event.isToday
                ? () => _enterTournament(context, ref, event)
                : null,
          ).staggeredAppear(context, 0);
        },
        loading: () => const SkeletonPulse(child: SkeletonCard(hero: true)),
        error: (e, _) => EmptyState(
          icon: Icons.wifi_off_rounded,
          message: 'Couldn\'t load competitions.\n$e',
        ),
      ),
    ];
  }

  /// The rest of the season in time order, in two groups: what's coming up
  /// (soonest first) and what's already been played (most recent first) — a
  /// finished event never sits above an upcoming one. Desktop flows each
  /// group into two columns.
  List<Widget> _seasonSections(
    BuildContext context,
    WidgetRef ref,
    VexEvent? next,
    bool wide,
  ) {
    final result = ref.watch(myEventsProvider).value;
    final events =
        (result?.data ?? const <VexEvent>[])
            .where((e) => e.id != next?.id)
            .toList()
          ..sort(VexEvent.byTime);
    if (events.isEmpty) {
      return const [
        SectionHeader('This Season'),
        EmptyState(
          icon: Icons.calendar_month_rounded,
          message: 'No other events registered this season.',
        ),
      ];
    }
    final ahead = events.where((e) => e.timePhase != 2).toList();
    final played = events.where((e) => e.timePhase == 2).toList();
    var i = 0;
    Widget card(VexEvent event) => CompetitionCard(
      event: event,
      heroTag: 'event-${event.id}',
      onTap: () => _openDetail(context, event),
      onEnterTournamentMode: event.isToday
          ? () => _enterTournament(context, ref, event)
          : null,
    ).staggeredAppear(context, i++);
    // Each group is one board: rows in time order on a single panel.
    List<Widget> group(List<VexEvent> list) => [
      GroupedColumn(children: [for (final e in list) card(e)]),
    ];

    return [
      if (ahead.isNotEmpty) ...[
        const SectionHeader('Coming Up'),
        ...group(ahead),
      ],
      if (played.isNotEmpty) ...[
        const SectionHeader('Earlier This Season'),
        ...group(played),
      ],
    ];
  }

  /// Saved teams (chips) + saved events (cards). Hidden when signed out or
  /// nothing is saved yet.
  List<Widget> _savedSection(BuildContext context, WidgetRef ref) {
    if (!ref.watch(signedInProvider)) return const [];
    final favorites = ref.watch(favoritesProvider);
    final teams = favorites.teams;
    final events = favorites.events;
    if (teams.isEmpty && events.isEmpty) return const [];

    final theme = Theme.of(context);
    return [
      const SectionHeader('Saved'),
      if (teams.isNotEmpty)
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final team in teams)
              GestureDetector(
                onTap: () => AppNav.openTeam(context, team: team),
                child: GlassChip(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Text(
                    team.number,
                    style: theme.textTheme.labelSmall?.copyWith(
                      letterSpacing: 0.8,
                    ),
                  ),
                ),
              ),
          ],
        ).animate().fadeIn(duration: 250.ms),
      if (events.isNotEmpty) ...[
        const SizedBox(height: 10),
        GroupedColumn(
          children: [
            for (final (i, event) in events.indexed)
              CompetitionCard(
                event: event,
                onTap: () => _openDetail(context, event),
              ).staggeredAppear(context, i),
          ],
        ),
      ],
    ];
  }

  void _openDetail(BuildContext context, VexEvent event) {
    AppNav.openEvent(context, event: event);
  }

  Future<void> _enterTournament(
    BuildContext context,
    WidgetRef ref,
    VexEvent event,
  ) async {
    return _startTournament(context, ref, event);
  }

  Future<void> _startTournament(
    BuildContext context,
    WidgetRef ref,
    VexEvent event,
  ) async {
    // The web watches events live without an account (see TournamentGate).
    if (!kIsWeb && !ref.read(signedInProvider)) {
      promptSignIn(context, 'Tournament Mode');
      return;
    }
    final controller = ref.read(tournamentControllerProvider);
    final ok = await controller.start(event);
    if (!context.mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Set your team number in Settings before going live.'),
        ),
      );
      return;
    }
    AppNav.openTournament(context, event);
  }
}
