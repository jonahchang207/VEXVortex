import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../models/event.dart';
import '../../models/team.dart';
import '../../providers/app_providers.dart';
import '../../providers/auth_provider.dart';
import '../../providers/tournament_provider.dart';
import '../layout/breakpoints.dart';
import '../screens/auth_screen.dart';
import '../screens/event_detail_screen.dart';
import '../screens/matchup_screen.dart';
import '../screens/shell.dart';
import '../screens/team_detail_screen.dart';
import '../screens/tournament_screen.dart';
import '../theme/colors.dart';
import '../widgets/app_title.dart';
import '../widgets/common.dart';
import '../widgets/dot_mesh_background.dart';
import '../widgets/fluid_route.dart';
import '../widgets/glass_container.dart';
import '../widgets/desktop_chrome.dart';
import '../widgets/skeletons.dart';
import 'app_nav.dart';
import 'app_routes.dart';

/// The app's router — see `app_routes.dart` for the URL vocabulary.
///
/// The four tabs are four routes that all build the SAME page (one key), so
/// switching tabs updates the shell in place instead of replacing it: tab
/// state survives exactly as it did in the old IndexedStack-only shell.
/// Team / event / tournament / auth pages are children of `/`, pushed over
/// the shell — so a deep link lands with Home beneath it and the in-app back
/// button always has somewhere to go.
GoRouter buildAppRouter({String? initialLocation}) {
  // Pushed pages are deep-linkable by construction (/team/<id> etc.), so
  // let the browser URL follow pushes as well as `go`s.
  GoRouter.optionURLReflectsImperativeAPIs = true;

  return GoRouter(
    initialLocation: initialLocation ?? '/',
    extraCodec: const _ExtraCodec(),
    errorPageBuilder: (context, state) =>
        _detailPage(state, const _NotFoundScreen()),
    routes: [
      GoRoute(
        path: '/',
        pageBuilder: _shellPage,
        routes: [
          GoRoute(
            path: 'team/:id',
            pageBuilder: (context, state) {
              final key = state.pathParameters['id'] ?? '';
              final id = int.tryParse(key);
              final extra = state.extra;
              return _detailPage(
                state,
                TeamDetailScreen(
                  key: ValueKey('team-$key'),
                  team: extra is Team && extra.id == id ? extra : null,
                  teamId: id,
                  teamNumber: id == null ? key : null,
                ),
              );
            },
          ),
          GoRoute(
            path: 'event/:id',
            pageBuilder: (context, state) {
              final id = int.tryParse(state.pathParameters['id'] ?? '');
              if (id == null) {
                return _detailPage(state, const _NotFoundScreen());
              }
              final extra = state.extra;
              return _detailPage(
                state,
                EventDetailScreen(
                  key: ValueKey('event-$id'),
                  event: extra is VexEvent && extra.id == id ? extra : null,
                  eventId: id,
                  initialTab: state.uri.queryParameters['tab'],
                ),
              );
            },
            routes: [
              GoRoute(
                path: 'tournament',
                pageBuilder: (context, state) {
                  final id = int.tryParse(state.pathParameters['id'] ?? '');
                  if (id == null) {
                    return _detailPage(state, const _NotFoundScreen());
                  }
                  final extra = state.extra;
                  return _detailPage(
                    state,
                    TournamentGate(
                      key: ValueKey('tournament-$id'),
                      eventId: id,
                      event: extra is VexEvent && extra.id == id ? extra : null,
                    ),
                  );
                },
              ),
            ],
          ),
          GoRoute(
            path: 'matchup',
            pageBuilder: (context, state) {
              List<String> teams(String key) =>
                  (state.uri.queryParameters[key] ?? '')
                      .split(',')
                      .map((t) => t.trim())
                      .where((t) => t.isNotEmpty)
                      .take(2)
                      .toList();
              return _detailPage(
                state,
                MatchupScreen(
                  key: ValueKey('matchup-${state.uri.query}'),
                  red: teams('red'),
                  blue: teams('blue'),
                ),
              );
            },
          ),
          GoRoute(
            path: 'auth',
            pageBuilder: (context, state) =>
                _detailPage(state, const AuthScreen()),
          ),
        ],
      ),
      GoRoute(path: '/search', pageBuilder: _shellPage),
      GoRoute(path: '/ranks', pageBuilder: _shellPage),
      GoRoute(path: '/settings', pageBuilder: _shellPage),
    ],
  );
}

const _shellKey = ValueKey('app-shell');

Page<void> _shellPage(BuildContext context, GoRouterState state) =>
    NoTransitionPage<void>(
      key: _shellKey,
      child: AppShell(
        route: ShellRouteState.fromUri(state.uri),
        extra: state.extra,
      ),
    );

Page<void> _detailPage(GoRouterState state, Widget screen) =>
    CustomTransitionPage<void>(
      key: state.pageKey,
      transitionDuration: FluidPageRoute.transitionDurationIn,
      reverseTransitionDuration: FluidPageRoute.transitionDurationOut,
      // The transition is applied inside DetailFrame, around the content
      // only, so the desktop rail can stay perfectly still.
      transitionsBuilder: (context, animation, secondary, child) => child,
      child: DetailFrame(child: screen),
    );

/// Frame for every pushed page. On a phone it is exactly the old
/// [FluidPageRoute]: the screen flows in over the one beneath. From 700 px
/// up the navigation rail stays put beside it (it is drawn identically, in
/// the same place, as the shell's rail underneath, so it reads as one
/// persistent rail) and the page's content is capped and centred.
///
/// The structure is identical at every width — only paddings change — so a
/// page keeps its state when the window is resized across a breakpoint.
class DetailFrame extends StatelessWidget {
  final Widget child;

  const DetailFrame({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final layout = context.layoutSize;
    final rail = layout.hasRail;
    if (!rail) {
      return FluidTransition(
        child: DotMeshBackground(child: ContentCap(child: child)),
      );
    }
    // Desktop: the same header as the shell, so it reads as one persistent
    // frame while only the page content transitions.
    return DotMeshBackground(
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          children: [
            ValueListenableBuilder<AppTab>(
              valueListenable: TabMemory.current,
              builder: (context, tab, _) => DesktopTopBar(
                selected: tab,
                onSelect: (t) => AppNav.goTab(context, t),
              ),
            ),
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                removeTop: true,
                child: FluidTransition(child: ContentCap(child: child)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// `/event/<id>/tournament`. Mobile only ever reaches Tournament Mode after
/// starting it; a URL can arrive cold (deep link, refresh, a second monitor),
/// so this starts the live session for the event when it isn't running yet.
///
/// Web decision (docs/WEB_STATUS.md): the browser does NOT require sign-in
/// to watch an event live. What sign-in unlocks on the phone — notifications
/// and the Dynamic Island — doesn't exist on the web, and this is the screen
/// left open on a second monitor at an event. A team number is still needed
/// (it is what "my rank" and "my next match" mean).
class TournamentGate extends ConsumerStatefulWidget {
  final int eventId;
  final VexEvent? event;

  const TournamentGate({super.key, required this.eventId, this.event});

  @override
  ConsumerState<TournamentGate> createState() => _TournamentGateState();
}

enum _GateState { starting, ready, needsSignIn, needsTeam, failed }

class _TournamentGateState extends ConsumerState<TournamentGate> {
  VexEvent? _event;
  _GateState _state = _GateState.starting;
  String? _error;

  @override
  void initState() {
    super.initState();
    _event = widget.event;
    _start();
  }

  Future<void> _start() async {
    setState(() => _state = _GateState.starting);
    try {
      final active = ref.read(tournamentActiveProvider);
      _event ??= active?.id == widget.eventId
          ? active
          : await ref.read(vexApiProvider).getEvent(widget.eventId);
      if (!mounted) return;
      if (active?.id == widget.eventId) {
        setState(() => _state = _GateState.ready);
        return;
      }
      if (!kIsWeb && !ref.read(signedInProvider)) {
        setState(() => _state = _GateState.needsSignIn);
        return;
      }
      final ok = await ref.read(tournamentControllerProvider).start(_event!);
      if (!mounted) return;
      setState(() => _state = ok ? _GateState.ready : _GateState.needsTeam);
    } catch (e) {
      if (mounted) {
        setState(() {
          _state = _GateState.failed;
          _error = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final event = _event;
    if (_state == _GateState.ready && event != null) {
      return TournamentScreen(event: event);
    }
    final theme = Theme.of(context);
    final glass = GlassPalette.of(context);
    Widget body;
    switch (_state) {
      case _GateState.starting:
      case _GateState.ready:
        body = const SkeletonList(count: 5);
      case _GateState.needsSignIn:
      case _GateState.needsTeam:
      case _GateState.failed:
        final needsTeam = _state == _GateState.needsTeam;
        final needsSignIn = _state == _GateState.needsSignIn;
        body = ListView(
          padding: EdgeInsets.fromLTRB(16, 12, 16, scrollEndPadding(context)),
          children: [
            GlassContainer(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      IconChip(
                        icon: needsSignIn
                            ? Icons.lock_outline_rounded
                            : (needsTeam
                                  ? Icons.groups_rounded
                                  : Icons.wifi_off_rounded),
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          needsSignIn
                              ? 'Sign in to use Tournament Mode.'
                              : needsTeam
                              ? 'Set your team number in Settings before '
                                    'going live.'
                              : 'Couldn\'t start Tournament Mode.',
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                    ],
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _error!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: glass.textSecondary,
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton(
                        onPressed: needsSignIn
                            ? () => AppNav.openAuth(context)
                            : needsTeam
                            ? () => AppNav.goTab(context, AppTab.settings)
                            : _start,
                        child: Text(
                          needsSignIn
                              ? 'Sign In'
                              : needsTeam
                              ? 'Open Settings'
                              : 'Try again',
                        ),
                      ),
                      if (needsTeam || needsSignIn)
                        TextButton(
                          onPressed: _start,
                          child: const Text('Try again'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        );
    }
    return DotMeshBackground(
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            event?.name ?? 'Tournament Mode',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        body: SafeArea(bottom: false, child: body),
      ),
    );
  }
}

class _NotFoundScreen extends StatelessWidget {
  const _NotFoundScreen();

  @override
  Widget build(BuildContext context) {
    return AppTitle(
      title: AppPaths.titled('Not found'),
      child: DotMeshBackground(
        child: Scaffold(
          appBar: AppBar(title: const Text('Not found')),
          body: SafeArea(
            bottom: false,
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                16,
                12,
                16,
                scrollEndPadding(context),
              ),
              children: [
                const EmptyState(
                  icon: Icons.explore_off_rounded,
                  message: 'There\'s nothing at this address.',
                ),
                Center(
                  child: FilledButton(
                    onPressed: () => GoRouter.of(context).go('/'),
                    child: const Text('Go home'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Lets the [Team]/[VexEvent] handed to a push survive in browser history
/// (Back/Forward re-render instantly instead of re-fetching by id).
class _ExtraCodec extends Codec<Object?, Object?> {
  const _ExtraCodec();

  @override
  Converter<Object?, Object?> get encoder => const _ExtraEncoder();

  @override
  Converter<Object?, Object?> get decoder => const _ExtraDecoder();
}

class _ExtraEncoder extends Converter<Object?, Object?> {
  const _ExtraEncoder();

  @override
  Object? convert(Object? input) => switch (input) {
    Team t => {'k': 'team', 'v': t.toJson()},
    VexEvent e => {'k': 'event', 'v': e.toJson()},
    _ => null,
  };
}

class _ExtraDecoder extends Converter<Object?, Object?> {
  const _ExtraDecoder();

  @override
  Object? convert(Object? input) {
    if (input is! Map) return null;
    final v = input['v'];
    if (v is! Map) return null;
    final json = v.cast<String, dynamic>();
    try {
      return switch (input['k']) {
        'team' => Team.fromJson(json),
        'event' => VexEvent.fromJson(json),
        _ => null,
      };
    } catch (_) {
      return null;
    }
  }
}
