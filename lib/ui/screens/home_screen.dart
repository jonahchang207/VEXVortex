import 'dart:math';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/event.dart';
import '../../providers/auth_provider.dart';
import '../../providers/data_providers.dart';
import '../../providers/desktop_providers.dart';
import '../../providers/favorites_provider.dart';
import '../../providers/home_providers.dart';
import '../../providers/settings_provider.dart';
import '../../providers/tournament_provider.dart';
import '../layout/breakpoints.dart';
import '../navigation/app_nav.dart';
import '../navigation/app_routes.dart';
import '../theme/colors.dart';
import '../widgets/board_motion.dart';
import '../widgets/common.dart';
import '../widgets/competition_card.dart';
import '../widgets/dashboard_cards.dart';
import '../widgets/flap.dart';
import '../widgets/glass_container.dart';
import '../widgets/skeletons.dart';
import '../widgets/us_map.dart';
import 'auth_screen.dart';

// The iOS sheet curve: a steep start and a gentle settle, so a 500 ms
// sheet move still feels immediate.
const _sheetCurve = Cubic(0.32, 0.72, 0, 1);
const _easeOut = Cubic(0.23, 1, 0.32, 1);

/// Home: the season as a map. The US floats on the running-water backdrop
/// with your competitions pinned as departure tags and live events as
/// lamps (a toggle); zoomed in, every other competition of the season gets
/// its own pin too. The board itself rides over the map — a sheet you drag up on a
/// phone, two columns of panels on a wide window — carrying the focused
/// competition (your next one, or whatever pin you tapped), your team's
/// numbers, the season, what's live and the season's leaders.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  final _map = UsMapController();
  final _sheet = DraggableScrollableController();
  ScrollController? _sheetScroll;
  final _leftScroll = ScrollController();

  MapSelection? _selection;

  // The state picked on the map (FIPS id): its board flies out beside the
  // map, and its competitions are pinned.
  String? _stateId;
  final _stateScroll = ScrollController();

  // The season's competitions by state, rebuilt only when its inputs change.
  Object? _byStateKey;
  Map<String, List<VexEvent>> _byState = const {};

  // The phone sheet's resting detent fits its top block (handle, focused
  // card) exactly. While that block holds an event card the height
  // only ever grows within a session, so hopping between pins doesn't make
  // the sheet bob; placeholders are taken as measured.
  double _focusHeight = 0;
  double _cardPeak = 0;
  bool _focusIsCard = false;
  List<double> _snap = const [];

  // Events sharing the selected pin's spot are listed under its card; the
  // sheet lifts to show them and settles back when the selection moves on.
  double _nearbyHeight = 0;
  bool _liftedForNearby = false;

  // Pins are rebuilt only when what feeds them changes.
  Object? _pinsKey;
  List<MapPin> _pins = const [];
  List<MapPin> _seasonPins = const [];

  @override
  void dispose() {
    _map.dispose();
    _sheet.dispose();
    _leftScroll.dispose();
    _stateScroll.dispose();
    super.dispose();
  }

  /// The season's competitions grouped by state, your own included even if
  /// the season list hasn't caught up with them yet. Each state's list is in
  /// the one time order.
  Map<String, List<VexEvent>> _eventsByState(
    UsMapShape? shape,
    List<VexEvent> season,
    List<VexEvent> mine,
  ) {
    final key = (
      identityHashCode(shape),
      identityHashCode(season),
      identityHashCode(mine),
    );
    if (key == _byStateKey) return _byState;
    _byStateKey = key;
    if (shape == null) return _byState = const {};
    final all = {
      for (final e in season) e.id: e,
      for (final e in mine) e.id: e,
    };
    return _byState = shape.groupByState(all.values)
      ..forEach((_, events) => events.sort(VexEvent.byTime));
  }

  /// The map pins your competitions and every event being played right
  /// now; other competitions only for the state you've picked (its board
  /// lists the same ones).
  void _computePins({
    required bool hasTeam,
    required List<VexEvent> mine,
    required VexEvent? next,
    required List<LiveEventSummary> live,
    required List<VexEvent> home,
    required List<VexEvent> picked,
  }) {
    final key = (
      hasTeam,
      identityHashCode(mine),
      next?.id,
      identityHashCode(live),
      identityHashCode(home),
      identityHashCode(picked),
    );
    if (key == _pinsKey) return;
    _pinsKey = key;
    final minePins = hasTeam
        ? MapPin.season(mine, next: next)
        : const <MapPin>[];
    // "My season" frames your competitions; a team with none yet gets its
    // home state.
    _seasonPins = minePins.isNotEmpty ? minePins : MapPin.others(home);
    _pins = MapPin.merge([
      MapPin.others(picked),
      MapPin.layer([
        for (final s in live)
          if (s.matches > s.played) s.event,
      ], PinKind.liveElsewhere),
      minePins,
    ]);
  }

  /// Land picks the state under the finger (its board flies out); water
  /// closes it. Land inside the picked state keeps it.
  void _pickState(UsState? state) {
    if (state?.id == _stateId) return;
    setState(() => _stateId = state?.id);
    if (state == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      for (final scroll in [_stateScroll, ?_sheetScroll]) {
        if (scroll.hasClients && scroll.offset > 0) scroll.jumpTo(0);
      }
      // Phone: up from wherever the sheet was dragged; the new resting
      // detent then fits the state's board.
      if (_sheet.isAttached &&
          _snap.isNotEmpty &&
          _sheet.size < _snap.first - 0.02) {
        _sheet.animateTo(
          _snap.first,
          duration: const Duration(milliseconds: 500),
          curve: _sheetCurve,
        );
      }
    });
  }

  void _closeState() => setState(() => _stateId = null);

  void _select(MapSelection? selection) {
    if (selection?.event.id == _selection?.event.id &&
        selection?.nearby.length == _selection?.nearby.length) {
      return;
    }
    setState(() {
      _selection = selection;
      if (selection?.nearby.isEmpty ?? true) _nearbyHeight = 0;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Desktop: the focus panel is at the top of the left column.
      if (_leftScroll.hasClients &&
          _leftScroll.offset > 0 &&
          selection != null) {
        _leftScroll.animateTo(
          0,
          duration: const Duration(milliseconds: 400),
          curve: _sheetCurve,
        );
      }
      if (_liftedForNearby && (selection?.nearby.isEmpty ?? true)) {
        _liftedForNearby = false;
        if (_sheet.isAttached &&
            _snap.isNotEmpty &&
            _sheet.size > _snap.first + 0.01) {
          _sheet.animateTo(
            _snap.first,
            duration: const Duration(milliseconds: 500),
            curve: _sheetCurve,
          );
          return;
        }
      }
      if (selection == null) return;
      // Phone: bring the card into view — list back to the top, and the
      // sheet up to its peek if it was pulled down out of the way.
      final scroll = _sheetScroll;
      if (scroll != null && scroll.hasClients && scroll.offset > 0) {
        scroll.animateTo(
          0,
          duration: const Duration(milliseconds: 400),
          curve: _sheetCurve,
        );
      }
      if (_sheet.isAttached &&
          _snap.isNotEmpty &&
          _sheet.size < _snap.first - 0.02) {
        _sheet.animateTo(
          _snap.first,
          duration: const Duration(milliseconds: 500),
          curve: _sheetCurve,
        );
      }
    });
  }

  void _onFocusSize(Size size, bool isCard) {
    // The nearby list (if any) reported first — children lay out before
    // their parents — so this is the card block alone.
    final primary = size.height - _nearbyHeight;
    final peak = isCard ? max(_cardPeak, primary) : _cardPeak;
    if ((size.height - _focusHeight).abs() < 0.5 &&
        peak == _cardPeak &&
        isCard == _focusIsCard) {
      return;
    }
    setState(() {
      _focusHeight = size.height;
      _cardPeak = peak;
      _focusIsCard = isCard;
    });
  }

  void _onNearbySize(Size size) {
    if ((size.height - _nearbyHeight).abs() < 0.5) return;
    setState(() => _nearbyHeight = size.height);
    // Lift the sheet just enough to show them, if there's room.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final height = context.size?.height ?? 0;
      if (!mounted || height == 0 || !_sheet.isAttached || _snap.isEmpty) {
        return;
      }
      final target = min(_snap.first + size.height / height, 0.7);
      if (_sheet.size < target - 0.01) {
        _liftedForNearby = true;
        _sheet.animateTo(
          target,
          duration: const Duration(milliseconds: 500),
          curve: _sheetCurve,
        );
      }
    });
  }

  Future<void> _refresh() async {
    ref.invalidate(myTeamProvider);
    ref.invalidate(myEventsProvider);
    ref.invalidate(myRankingsProvider);
    ref.invalidate(liveEventsProvider);
    ref.invalidate(signatureEventsProvider);
    ref.invalidate(seasonEventsProvider);
    await Future.wait([
      ref.read(myEventsProvider.future).then<void>((_) {}, onError: (_) {}),
      ref.read(liveEventsProvider.future).then<void>((_) {}, onError: (_) {}),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final hasTeam = settings.teamNumber.isNotEmpty;
    final eventsAsync = ref.watch(myEventsProvider);
    final next = ref.watch(nextEventProvider).valueOrNull;
    final mine = eventsAsync.valueOrNull?.data ?? const <VexEvent>[];
    final live =
        ref.watch(liveEventsProvider).valueOrNull ?? const <LiveEventSummary>[];
    final shape = ref.watch(usMapShapeProvider).valueOrNull;
    final seasonAsync = ref.watch(seasonEventsProvider);
    final byState = _eventsByState(
      shape,
      seasonAsync.valueOrNull ?? const <VexEvent>[],
      mine,
    );
    final team = hasTeam ? ref.watch(myTeamProvider).valueOrNull?.data : null;
    final homeState = team == null
        ? null
        : shape?.stateOfLocation(team.location);
    final picked = _stateId == null
        ? null
        : shape?.states.where((s) => s.id == _stateId).firstOrNull;

    _computePins(
      hasTeam: hasTeam,
      mine: mine,
      next: next,
      live: live,
      home: byState[homeState?.id] ?? const <VexEvent>[],
      picked: byState[picked?.id] ?? const <VexEvent>[],
    );
    // A refresh can drop the selected event; fall back to the default.
    final selection =
        _selection != null &&
            _pins.any((p) => p.event.id == _selection!.event.id)
        ? _selection
        : null;

    final layout = context.layoutSize;
    final board = _BoardContent(
      state: this,
      hasTeam: hasTeam,
      eventsAsync: eventsAsync,
      next: next,
      selection: selection,
      live: live,
      mine: mine,
      pickedState: picked,
      stateEvents: byState[picked?.id] ?? const <VexEvent>[],
      seasonAsync: seasonAsync,
      homeState: homeState,
    );
    final mapStates = _MapStates(
      selectedId: picked?.id,
      caption: seasonAsync.hasValue
          ? (UsState s) {
              final n = byState[s.id]?.length ?? 0;
              return n == 0
                  ? 'No events this season'
                  : '$n event${n == 1 ? '' : 's'} this season';
            }
          : null,
    );

    // The water holds still on Home: it's the sea around the land now, and
    // must not slide as the board's lists scroll over it.
    return NotificationListener<ScrollNotification>(
      onNotification: (_) => true,
      child: layout.hasRail
          ? _desktop(context, layout, board, selection, mapStates)
          : _phone(context, board, selection, mapStates),
    );
  }

  // ── Phone: the map with the board as a sheet ─────────────────────────────

  Widget _phone(
    BuildContext context,
    _BoardContent board,
    MapSelection? selection,
    _MapStates states,
  ) {
    final media = MediaQuery.of(context);
    final headerBottom = media.padding.top + 48;
    final chipsBottom = headerBottom + 46;
    final glass = GlassPalette.of(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final height = constraints.maxHeight;
        final bottomPad = scrollEndPadding(context);
        final peekPx = (_focusIsCard ? _cardPeak : _focusHeight) > 0
            ? (_focusIsCard ? _cardPeak : _focusHeight) + 12
            : 300.0;
        final minFrac = (96 / height).clamp(0.08, 0.4);
        final maxFrac = ((height - media.padding.top - 8) / height).clamp(
          minFrac + 0.1,
          1.0,
        );
        final peekFrac = (peekPx / height)
            .clamp(minFrac + 0.02, min(0.62, maxFrac - 0.05))
            .toDouble();
        // Same list instance unless the value moves: the sheet re-snaps
        // whenever it's handed a new snap list.
        if (_snap.isEmpty || (_snap.first - peekFrac).abs() > 0.002) {
          _snap = [peekFrac];
        }

        return Stack(
          children: [
            Positioned.fill(
              child: UsMap(
                controller: _map,
                pins: _pins,
                seasonPins: _seasonPins,
                selectedId: selection?.event.id,
                onSelect: _select,
                onStateTap: _pickState,
                selectedStateId: states.selectedId,
                stateCaption: states.caption,
                overlayPadding: EdgeInsets.only(
                  top: chipsBottom,
                  bottom: peekFrac * height,
                ),
              ),
            ),
            // The board's header: the wordmark on flaps, the connection
            // lamp at the far end — on its own flap-black band.
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Theme.of(context).brightness == Brightness.dark
                      ? VortexColors.backgroundDark
                      : VortexColors.backgroundLight,
                  border: Border(bottom: BorderSide(color: glass.border)),
                ),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    media.padding.top + 8,
                    16,
                    8,
                  ),
                  child: const SizedBox(
                    height: 31,
                    child: Row(
                      children: [
                        FlapText('VEX VORTEX', size: 14, introOnce: true),
                        Spacer(),
                        ConnectionDot(),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: headerBottom + 8,
              left: 12,
              right: 12,
              child: _MapControls(
                controller: _map,
                showFraming: _pins.isNotEmpty || _seasonPins.isNotEmpty,
              ),
            ),
            DraggableScrollableSheet(
              controller: _sheet,
              initialChildSize: _snap.first,
              minChildSize: minFrac,
              maxChildSize: maxFrac,
              snap: true,
              snapSizes: _snap,
              builder: (context, scroll) {
                _sheetScroll = scroll;
                return _Slab(
                  sheet: true,
                  child: RefreshIndicator(
                    onRefresh: _refresh,
                    child: ListView(
                      controller: scroll,
                      padding: EdgeInsets.fromLTRB(12, 0, 12, bottomPad),
                      children: [
                        _SizeReporter(
                          token: (board.focusIsCard, board.stateInFocus),
                          onSize: (size) => _onFocusSize(
                            size,
                            board.focusIsCard && !board.stateInFocus,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const _SheetHandle(),
                              // A picked state's board takes the top of the
                              // sheet; a pin tapped inside it takes over
                              // until the pin is let go.
                              if (board.stateInFocus)
                                _StateSwap(
                                  id: board.pickedState!.id,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: board.stateBoard(context),
                                  ),
                                )
                              else
                                ...board.focus(context),
                            ],
                          ),
                        ),
                        ...board.rest(context, includeSide: true),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
        );
      },
    );
  }

  // ── Desktop: the map with the board in columns over it ────────────────────

  Widget _desktop(
    BuildContext context,
    LayoutSize layout,
    _BoardContent board,
    MapSelection? selection,
    _MapStates states,
  ) {
    final expanded = layout.isExpanded;
    final width = MediaQuery.sizeOf(context).width;
    final leftW = expanded ? (width >= 1700 ? 440.0 : 400.0) : 360.0;
    const gap = 16.0;
    final stateOpen = board.pickedState != null;
    // The right column: the season's side panels on a wide window, or a
    // picked state's board, which flies out over them (or over the map's
    // right edge when there's no column).
    final rightW = stateOpen ? _stateW : _sideW;
    final rightShown = expanded || stateOpen;
    final left = leftW + 2 * gap;
    final right = rightShown ? rightW + 2 * gap : 0.0;

    // The slabs hug their content from the top and scroll only once it is
    // taller than the window; the map's insets still reserve their columns.
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxH = max(0.0, constraints.maxHeight - 2 * gap);

        return Stack(
          children: [
            Positioned.fill(
              child: UsMap(
                controller: _map,
                pins: _pins,
                seasonPins: _seasonPins,
                selectedId: selection?.event.id,
                onSelect: _select,
                onStateTap: _pickState,
                selectedStateId: states.selectedId,
                stateCaption: states.caption,
                overlayPadding: EdgeInsets.fromLTRB(left, 56, right, 0),
              ),
            ),
            Positioned(
              left: left,
              right: rightShown ? right : gap,
              top: gap,
              child: _MapControls(
                controller: _map,
                showFraming: _pins.isNotEmpty || _seasonPins.isNotEmpty,
              ),
            ),
            Positioned(
              left: gap,
              top: gap,
              width: leftW,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxH),
                child: _Slab(
                  child: RefreshIndicator(
                    onRefresh: _refresh,
                    child: ListView(
                      controller: _leftScroll,
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                      children: [
                        ...board.focus(context),
                        ...board.rest(context, includeSide: !expanded),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // The live column stays mounted under a state's board, so closing
            // the state uncovers it as it was.
            if (expanded)
              Positioned(
                right: gap,
                top: gap,
                width: _sideW,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxH),
                  child: _Slab(
                    child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
                      children: [
                        for (final (i, w) in board.side().indexed) ...[
                          if (i > 0) const SizedBox(height: 12),
                          FlapDrop(index: i, child: w),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            Positioned(
              right: gap,
              top: gap,
              bottom: gap,
              width: _stateW,
              child: _Flyout(
                child: stateOpen
                    ? _Slab(
                        key: const ValueKey('state'),
                        child: _StateSwap(
                          id: board.pickedState!.id,
                          child: ListView(
                            controller: _stateScroll,
                            padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                            children: board.stateBoard(context),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(key: ValueKey('none')),
              ),
            ),
          ],
        );
      },
    );
  }

  static const _sideW = 340.0;
  // Wider than the side column, so a state's board covers it whole.
  static const _stateW = 360.0;

  // ── Actions ───────────────────────────────────────────────────────────────

  void _openDetail(BuildContext context, VexEvent event) =>
      AppNav.openEvent(context, event: event);

  Future<void> _startTournament(BuildContext context, VexEvent event) async {
    // The web watches events live without an account (see TournamentGate).
    if (!kIsWeb && !ref.read(signedInProvider)) {
      promptSignIn(context, 'Tournament Mode');
      return;
    }
    final controller = ref.read(tournamentControllerProvider);
    var ok = false;
    try {
      ok = await controller.start(event);
    } catch (_) {
      ok = false;
    }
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

/// Everything the board says, built once per frame and laid out by the
/// phone sheet or the desktop columns.
class _BoardContent {
  final _HomeScreenState state;
  final bool hasTeam;
  final AsyncValue eventsAsync;
  final VexEvent? next;
  final MapSelection? selection;
  final List<LiveEventSummary> live;
  final List<VexEvent> mine;
  final UsState? pickedState;
  final List<VexEvent> stateEvents;
  final AsyncValue<List<VexEvent>> seasonAsync;
  final UsState? homeState;

  _BoardContent({
    required this.state,
    required this.hasTeam,
    required this.eventsAsync,
    required this.next,
    required this.selection,
    required this.live,
    required this.mine,
    required this.pickedState,
    required this.stateEvents,
    required this.seasonAsync,
    required this.homeState,
  });

  WidgetRef get ref => state.ref;

  /// Phone: the picked state's board is what the sheet leads with, unless
  /// a pin has been tapped since.
  bool get stateInFocus => pickedState != null && selection == null;

  /// A picked state's board: every competition there this season, what's
  /// on and ahead first, then what's been played.
  List<Widget> stateBoard(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final place = pickedState!;
    final events = stateEvents;
    final yours = {for (final e in mine) e.id};
    final ahead = events.where((e) => e.timePhase != 2).toList();
    final played = events.where((e) => e.timePhase == 2).toList().reversed;
    final yoursHere = events.where((e) => yours.contains(e.id)).length;
    final caption = [
      if (seasonAsync.hasValue || events.isNotEmpty)
        '${events.length} event${events.length == 1 ? '' : 's'} this season',
      if (place.id == homeState?.id) 'your home state',
      if (yoursHere > 0) "you're in $yoursHere",
    ].join(' · ');

    Widget row(VexEvent e) => CompetitionCard(
      event: e,
      onTap: () => state._openDetail(context, e),
      onEnterTournamentMode: e.isToday && yours.contains(e.id)
          ? () => state._startTournament(context, e)
          : null,
    );

    return [
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 6, 0, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      place.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.headlineSmall,
                    ),
                    if (caption.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        caption.toUpperCase(),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: glass.textSecondary,
                          letterSpacing: 1.4,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            TapTarget(
              onTap: state._closeState,
              tooltip: 'Close ${place.name}',
              semanticLabel: 'Close ${place.name}',
              child: SizedBox(
                width: 44,
                height: 44,
                child: Icon(
                  Icons.close_rounded,
                  size: 20,
                  color: glass.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
      if (events.isEmpty && seasonAsync.isLoading)
        const Padding(
          padding: EdgeInsets.only(top: 12),
          child: SkeletonPulse(child: SkeletonCard()),
        )
      else if (events.isEmpty && seasonAsync.hasError)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: ErrorState(
            message: "Couldn't load ${place.name}'s competitions.",
            error: seasonAsync.error,
            onRetry: () => ref.invalidate(seasonEventsProvider),
          ),
        )
      else if (events.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: EmptyState(
            icon: Icons.event_busy_rounded,
            message: 'No competitions in ${place.name} this season yet.',
          ),
        ),
      if (ahead.isNotEmpty) ...[
        SectionHeader('Coming up', trailing: _Count(ahead.length)),
        GroupedColumn(children: [for (final e in ahead) row(e)]),
      ],
      if (played.isNotEmpty) ...[
        SectionHeader('Earlier this season', trailing: _Count(played.length)),
        GroupedColumn(children: [for (final e in played) row(e)]),
      ],
    ];
  }

  VexEvent? get focusEvent => selection?.event ?? (hasTeam ? next : null);

  bool get focusIsCard =>
      focusEvent != null && (selection != null || eventsAsync.hasValue);

  /// The focused competition: what the map is pointing at.
  List<Widget> focus(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final result = eventsAsync.valueOrNull;
    final event = focusEvent;

    if (!hasTeam && selection == null) {
      return [
        const SectionHeader('Get started'),
        GlassContainer(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Set your team number', style: theme.textTheme.titleMedium),
              const SizedBox(height: 6),
              Text(
                'Enter your VEX team number (e.g. 1698V) to pin your '
                'competitions on the map, with your next match and your rank.',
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
        ),
      ];
    }

    final title = switch (selection?.kind) {
      PinKind.liveElsewhere => 'Live now',
      PinKind.signature => 'Signature event',
      PinKind.local => switch (event?.location.region) {
        final String region when region.isNotEmpty => 'In $region',
        _ => 'Competition',
      },
      _ => switch (event) {
        null => 'Next competition',
        VexEvent(isToday: true) => 'Today',
        VexEvent(:final id) when id == next?.id => 'Next competition',
        VexEvent(isPast: true) => 'Earlier this season',
        VexEvent() => 'Coming up',
      },
    };

    final Widget card;
    final Object key;
    if (event == null && eventsAsync.isLoading && result == null) {
      key = 'loading';
      card = const SkeletonPulse(child: SkeletonCard(hero: true));
    } else if (event == null && eventsAsync.hasError) {
      key = 'error';
      card = ErrorState(
        message: "Couldn't load your competitions.",
        error: eventsAsync.error,
        onRetry: state._refresh,
      );
    } else if (event == null) {
      key = 'none';
      card = const EmptyState(
        icon: Icons.event_busy_rounded,
        message: 'No upcoming competitions found for this season.',
      );
    } else {
      key = event.id;
      final mine = selection == null || selection!.kind.mine;
      final summary = live.where((s) => s.event.id == event.id).firstOrNull;
      final nearby = selection?.event.id == event.id
          ? selection!.nearby
          : const <VexEvent>[];
      card = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CompetitionCard(
            event: event,
            hero: true,
            heroTag: 'event-${event.id}',
            onTap: () => state._openDetail(context, event),
            onEnterTournamentMode: mine && event.isToday
                ? () => state._startTournament(context, event)
                : null,
          ),
          if (summary != null && summary.matches > 0)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: _LiveProgress(summary),
            ),
          if (nearby.isNotEmpty)
            _SizeReporter(
              onSize: state._onNearbySize,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 14, 4, 8),
                    child: Text(
                      'ALSO AT THIS SPOT',
                      style: theme.textTheme.labelSmall?.copyWith(
                        letterSpacing: 1.6,
                      ),
                    ),
                  ),
                  GroupedColumn(
                    children: [
                      for (final e in nearby)
                        CompetitionCard(
                          event: e,
                          onTap: () => state._openDetail(context, e),
                        ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      );
    }

    return [
      SectionHeader(title),
      if (result != null && result.fromCache)
        StaleDataBanner(lastUpdated: result.lastUpdated),
      // Swapping the focused card is one object changing, so it's a
      // crossfade: the new card rises a few pixels as it fades in, the old
      // one only fades, and the block takes the new card's height at once.
      AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        reverseDuration: const Duration(milliseconds: 150),
        switchInCurve: _easeOut,
        switchOutCurve: Curves.easeOut,
        layoutBuilder: (current, previous) => Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.topCenter,
          children: [
            for (final p in previous)
              Positioned(top: 0, left: 0, right: 0, child: p),
            ?current,
          ],
        ),
        transitionBuilder: (child, animation) => AnimatedBuilder(
          animation: animation,
          child: child,
          builder: (context, child) {
            // The outgoing card must not take part in a hero flight — the
            // same event is back in a list below with that tag.
            final leaving = animation.status == AnimationStatus.reverse;
            final still = MediaQuery.of(context).disableAnimations;
            return HeroMode(
              enabled: !leaving,
              child: Opacity(
                opacity: animation.value,
                child: Transform.translate(
                  offset: Offset(
                    0,
                    leaving || still ? 0 : (1 - animation.value) * 6,
                  ),
                  child: child,
                ),
              ),
            );
          },
        ),
        child: KeyedSubtree(key: ValueKey(key), child: card),
      ),
    ];
  }

  /// Everything under the focused card: your team, what's coming up, what's
  /// live (on a phone or a narrow window — wide ones give it its own
  /// column) and anything saved.
  List<Widget> rest(BuildContext context, {required bool includeSide}) {
    return [
      if (hasTeam) ...[
        const SectionHeader('Your team'),
        const FlapDrop(index: 0, child: _TeamPanel()),
        ..._season(context),
      ] else
        ..._signatureBoard(context),
      if (includeSide) ...[const SizedBox(height: 24), ...side()],
      ..._saved(context),
    ];
  }

  /// The side column: what's live, nothing else.
  List<Widget> side() => const [LiveNowCard()];

  /// The next few competitions after the focused one, and a quiet way to
  /// the rest. Finished events live on the team page, not here.
  List<Widget> _season(BuildContext context) {
    final result = eventsAsync.valueOrNull;
    if (result == null) return const [];
    final shown = {
      ?focusEvent?.id,
      if (selection != null) ...selection!.nearby.map((e) => e.id),
    };
    final events = result.data.where((e) => !shown.contains(e.id)).toList()
      ..sort(VexEvent.byTime);
    final ahead = events.where((e) => e.timePhase != 2).toList();
    final team = ref.watch(myTeamProvider).valueOrNull?.data;
    // More than three ahead, or anything already played: the rest is one
    // tap away on the team page.
    final hasMore = ahead.length > 3 || ahead.length < events.length;
    return [
      if (ahead.isNotEmpty) ...[
        SectionHeader('Coming up', trailing: _Count(ahead.length)),
        GroupedColumn(
          children: [
            for (final e in ahead.take(3))
              CompetitionCard(
                event: e,
                heroTag: 'event-${e.id}',
                onTap: () => state._openDetail(context, e),
                onEnterTournamentMode: e.isToday
                    ? () => state._startTournament(context, e)
                    : null,
              ),
          ],
        ),
      ],
      if (hasMore && team != null)
        _AllEventsLink(
          count: result.data.length,
          onTap: () => AppNav.openTeam(context, team: team),
        ),
    ];
  }

  /// Before a team is set: the season's upcoming Signature events, the same
  /// list Search opens with, so there is something to explore straight away.
  List<Widget> _signatureBoard(BuildContext context) {
    final signature = ref.watch(signatureEventsProvider);
    final shown = focusEvent?.id;
    return [
      const SectionHeader('Upcoming Signature events'),
      ...signature.when(
        data: (events) {
          final list = events.where((e) => e.id != shown).take(5).toList();
          if (list.isEmpty) {
            return const [
              EmptyState(
                icon: Icons.event_busy_rounded,
                message: 'No upcoming Signature events found for this season.',
              ),
            ];
          }
          return [
            GroupedColumn(
              children: [
                for (final e in list)
                  CompetitionCard(
                    event: e,
                    heroTag: 'event-${e.id}',
                    onTap: () => state._openDetail(context, e),
                  ),
              ],
            ),
          ];
        },
        loading: () => const [SkeletonPulse(child: SkeletonCard())],
        error: (e, _) => [
          ErrorState(
            message: "Couldn't load this season's Signature events.",
            error: e,
            onRetry: () => ref.invalidate(signatureEventsProvider),
          ),
        ],
      ),
    ];
  }

  /// Saved teams (flap plates) + saved events (a board). Hidden when signed
  /// out or nothing is saved yet.
  List<Widget> _saved(BuildContext context) {
    if (!ref.watch(signedInProvider)) return const [];
    final favorites = ref.watch(favoritesProvider);
    final teams = favorites.teams;
    final events = favorites.events;
    if (teams.isEmpty && events.isEmpty) return const [];
    return [
      const SectionHeader('Saved'),
      if (teams.isNotEmpty)
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final team in teams)
              TapTarget(
                onTap: () => AppNav.openTeam(context, team: team),
                tooltip: team.teamName,
                child: GlassChip(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  child: FlapText(team.number, size: 12, intro: false),
                ),
              ),
          ],
        ),
      if (events.isNotEmpty) ...[
        const SizedBox(height: 10),
        GroupedColumn(
          children: [
            for (final event in events.take(3))
              CompetitionCard(
                event: event,
                onTap: () => state._openDetail(context, event),
              ),
          ],
        ),
      ],
    ];
  }
}

/// Your team at a glance, as little as that takes: the number on flaps and
/// the name, then three figures — the season rating, where it ranks, and
/// the record. Anything the data doesn't have is left out, not dashed.
class _TeamPanel extends ConsumerWidget {
  const _TeamPanel();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final team = ref.watch(myTeamProvider).valueOrNull?.data;
    final outlookAsync = ref.watch(myOutlookProvider);
    final recordAsync = ref.watch(mySeasonRecordProvider);
    final outlook = outlookAsync.valueOrNull;
    final record = recordAsync.valueOrNull;

    if (team == null) {
      return const SkeletonPulse(child: SkeletonTile());
    }

    final rating = outlook?.rating;
    final stats = <_StatData>[
      if (rating != null)
        _StatData('TRUESKILL', rating.conservative.toStringAsFixed(1)),
      if (outlook?.rank case final rank?)
        _StatData(
          'RANK',
          '#$rank',
          note: outlook!.ratedTeams > 0
              ? 'of ${_thousands(outlook.ratedTeams)}'
              : null,
        ),
      if (record != null && record.played > 0)
        _StatData('RECORD', '${record.wins}-${record.losses}-${record.ties}'),
    ];
    final loading =
        (outlookAsync.isLoading && outlook == null) ||
        (recordAsync.isLoading && record == null);

    return GlassContainer(
      onTap: () => AppNav.openTeam(context, team: team),
      emphasized: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              FlapText(team.number, size: 16, introOnce: true),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  team.teamName ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium,
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: glass.textSecondary,
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (loading && stats.isEmpty)
            // The row's height is reserved while the numbers land, so the
            // board below doesn't move.
            Stack(
              children: [
                const Opacity(
                  opacity: 0,
                  child: _StatRow([_StatData('TRUESKILL', '0', note: '0')]),
                ),
                const Positioned.fill(
                  child: SkeletonPulse(child: SkeletonBox(radius: 4)),
                ),
              ],
            )
          else if (stats.isEmpty)
            Text(
              'No rated matches yet this season.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: glass.textSecondary,
              ),
            )
          else
            _StatRow(stats),
        ],
      ),
    );
  }

  static String _thousands(int n) => n >= 1000
      ? '${n ~/ 1000},${(n % 1000).toString().padLeft(3, '0')}'
      : '$n';
}

class _StatData {
  final String label;
  final String value;
  final String? note;

  const _StatData(this.label, this.value, {this.note});
}

/// The stats side by side in equal columns, left-aligned.
class _StatRow extends StatelessWidget {
  final List<_StatData> stats;

  const _StatRow(this.stats);

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final s in stats)
        Expanded(
          child: _Stat(label: s.label, value: s.value, note: s.note),
        ),
    ],
  );
}

/// A small caps label over a figure in tabular numerals. The note line is
/// always there (blank when there's no note) so every stat is one height.
class _Stat extends StatelessWidget {
  final String label;
  final String value;
  final String? note;

  const _Stat({required this.label, required this.value, this.note});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(letterSpacing: 1.4),
        ),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: BoardStat(
            value,
            style: theme.textTheme.titleLarge?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        Text(
          (note ?? ' ').toUpperCase(),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelSmall?.copyWith(
            color: glass.textSecondary,
            fontSize: 11.5,
          ),
        ),
      ],
    );
  }
}

/// A live event's progress through its schedule, under its card.
class _LiveProgress extends StatelessWidget {
  final LiveEventSummary summary;

  const _LiveProgress(this.summary);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    final live = summary.matches > summary.played;
    return GlassContainer(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          if (live) ...[const Lamp(), const SizedBox(width: 8)],
          Text(
            live ? 'IN SESSION' : 'SCHEDULE COMPLETE',
            style: theme.textTheme.labelMedium?.copyWith(
              color: live ? VortexColors.live : glass.textSecondary,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: ClipRRect(
              borderRadius: const BorderRadius.all(Radius.circular(3)),
              child: LinearProgressIndicator(
                value: summary.progress,
                minHeight: 4,
                backgroundColor: glass.border,
                valueColor: AlwaysStoppedAnimation(glass.textPrimary),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Text(
            '${summary.played}/${summary.matches}',
            style: theme.textTheme.labelMedium?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// The framing plate, floating over the map's top-right corner.
class _MapControls extends StatelessWidget {
  final UsMapController controller;
  final bool showFraming;

  const _MapControls({required this.controller, required this.showFraming});

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerRight,
      child: AnimatedOpacity(
        opacity: showFraming ? 1 : 0,
        duration: const Duration(milliseconds: 200),
        child: IgnorePointer(
          ignoring: !showFraming,
          child: _FramingPlate(controller: controller),
        ),
      ),
    );
  }
}

/// Icon plate that flips the camera between the season and the whole US.
class _FramingPlate extends StatelessWidget {
  final UsMapController controller;

  const _FramingPlate({required this.controller});

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final still = MediaQuery.of(context).disableAnimations;
    return ValueListenableBuilder<MapFraming>(
      valueListenable: controller.framing,
      builder: (context, framing, _) {
        final onSeason = framing == MapFraming.season;
        final label = onSeason ? 'Show the whole US' : 'Show my season';
        return Semantics(
          button: true,
          label: label,
          excludeSemantics: true,
          child: TapTarget(
            onTap: onSeason ? controller.frameNation : controller.frameSeason,
            tooltip: label,
            shape: VortexShapes.droplet,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: glass.fillStrong,
                    borderRadius: VortexShapes.droplet,
                    border: Border.all(color: glass.border),
                  ),
                  alignment: Alignment.center,
                  // Icon swap: the new glyph fades in over the old one.
                  child: AnimatedSwitcher(
                    duration: Duration(milliseconds: still ? 0 : 160),
                    switchInCurve: _easeOut,
                    switchOutCurve: Curves.easeOut,
                    child: Icon(
                      onSeason
                          ? Icons.zoom_out_map_rounded
                          : Icons.center_focus_strong_rounded,
                      key: ValueKey(onSeason),
                      size: 18,
                      color: glass.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A slab of the page lifted over the map: page-coloured, 6 px corners and
/// a frame rule, so the board's panels sit on it exactly as they do on any
/// other page. The phone sheet keeps only its top corners.
class _Slab extends StatelessWidget {
  final Widget child;
  final bool sheet;

  const _Slab({super.key, required this.child, this.sheet = false});

  @override
  Widget build(BuildContext context) {
    final glass = GlassPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final radius = sheet
        ? const BorderRadius.vertical(top: Radius.circular(6))
        : VortexShapes.pebble;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: isDark
            ? VortexColors.backgroundDark
            : VortexColors.backgroundLight,
        borderRadius: radius,
        border: Border.all(color: glass.border),
        // The one true elevation: a board floating over the map.
        boxShadow: [
          BoxShadow(
            color: isDark
                ? VortexColors.overlayShadowDark
                : VortexColors.overlayShadowLight,
            blurRadius: 28,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(borderRadius: radius, child: child),
    );
  }
}

/// What the page tells the map about states: which is picked and the
/// hover label's count line.
class _MapStates {
  final String? selectedId;
  final String? Function(UsState)? caption;

  const _MapStates({this.selectedId, this.caption});
}

/// A state's board flying in from the right edge over the season panels,
/// and leaving the way it came. One entrance for the whole panel: its rows
/// and their flaps come with it (see [_StateSwap]).
class _Flyout extends StatelessWidget {
  final Widget child;

  const _Flyout({required this.child});

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.of(context).disableAnimations;
    return AnimatedSwitcher(
      duration: Duration(milliseconds: still ? 0 : 260),
      reverseDuration: Duration(milliseconds: still ? 0 : 180),
      switchInCurve: _easeOut,
      switchOutCurve: Curves.easeOut,
      layoutBuilder: (current, previous) =>
          Stack(fit: StackFit.expand, children: [...previous, ?current]),
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: SlideTransition(
          position: Tween(
            begin: Offset(still ? 0 : 0.06, 0),
            end: Offset.zero,
          ).animate(animation),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

/// Swapping one state's board for another's in the same place: a short
/// crossfade. The rows arrive with their board rather than cascading, dates
/// already settled — picking states is too frequent for the board to
/// clatter every time.
class _StateSwap extends StatelessWidget {
  final String id;
  final Widget child;

  const _StateSwap({required this.id, required this.child});

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.of(context).disableAnimations;
    return AnimatedSwitcher(
      duration: Duration(milliseconds: still ? 0 : 180),
      reverseDuration: Duration(milliseconds: still ? 0 : 120),
      switchInCurve: _easeOut,
      switchOutCurve: Curves.easeOut,
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.topCenter,
        children: [
          for (final p in previous)
            Positioned(top: 0, left: 0, right: 0, child: p),
          ?current,
        ],
      ),
      child: NoFlapDrop(
        key: ValueKey(id),
        child: QuietFlaps(child: child),
      ),
    );
  }
}

class _SheetHandle extends StatelessWidget {
  const _SheetHandle();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 18,
      child: Center(
        child: Container(
          width: 36,
          height: 4,
          decoration: BoxDecoration(
            color: GlassPalette.of(context).border,
            borderRadius: const BorderRadius.all(Radius.circular(3)),
          ),
        ),
      ),
    );
  }
}

/// "ALL 12 EVENTS →": a quiet text link under Coming up, to the team page
/// where the whole season lives.
class _AllEventsLink extends StatefulWidget {
  final int count;
  final VoidCallback onTap;

  const _AllEventsLink({required this.count, required this.onTap});

  @override
  State<_AllEventsLink> createState() => _AllEventsLinkState();
}

class _AllEventsLinkState extends State<_AllEventsLink> {
  bool _pressed = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    return Listener(
      onPointerDown: (_) => setState(() => _pressed = true),
      onPointerUp: (_) => setState(() => _pressed = false),
      onPointerCancel: (_) => setState(() => _pressed = false),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: TapTarget(
          onTap: widget.onTap,
          semanticLabel: 'All ${widget.count} events',
          child: Opacity(
            opacity: _pressed ? 0.7 : 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    'ALL ${widget.count} EVENTS →',
                    style: theme.textTheme.labelLarge?.copyWith(
                      letterSpacing: 1.8,
                      color: _hovered ? glass.textPrimary : glass.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A count beside a section caption, on a small flap.
class _Count extends StatelessWidget {
  final int n;

  const _Count(this.n);

  @override
  Widget build(BuildContext context) =>
      FlapText('$n', size: 11, minCells: 2, intro: false);
}

/// Reports its child's laid-out size after each change (or whenever
/// [token] changes, even at the same size), so the sheet's peek can be
/// fitted to the focused card.
class _SizeReporter extends SingleChildRenderObjectWidget {
  final ValueChanged<Size> onSize;
  final Object? token;

  const _SizeReporter({required this.onSize, this.token, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSizeReporter(onSize, token);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSizeReporter renderObject,
  ) {
    renderObject
      ..onSize = onSize
      ..token = token;
  }
}

class _RenderSizeReporter extends RenderProxyBox {
  _RenderSizeReporter(this.onSize, this._token);

  ValueChanged<Size> onSize;
  Object? _token;
  Size? _lastSize;
  Object? _lastToken;

  set token(Object? value) {
    if (value == _token) return;
    _token = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    super.performLayout();
    if (size == _lastSize && _token == _lastToken) return;
    _lastSize = size;
    _lastToken = _token;
    final reported = size;
    WidgetsBinding.instance.addPostFrameCallback((_) => onSize(reported));
  }
}
