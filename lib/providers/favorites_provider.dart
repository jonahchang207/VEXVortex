import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/event.dart';
import '../models/favorite.dart';
import '../models/team.dart';
import 'app_providers.dart';
import 'auth_provider.dart';

class FavoritesState {
  final List<Favorite> items;
  final bool loading;

  const FavoritesState({this.items = const [], this.loading = false});

  bool contains(String kind, int refId) =>
      items.any((f) => f.kind == kind && f.refId == refId);

  List<Team> get teams =>
      items.map((f) => f.asTeam).whereType<Team>().toList(growable: false);

  List<VexEvent> get events =>
      items.map((f) => f.asEvent).whereType<VexEvent>().toList(growable: false);
}

/// The signed-in user's saved teams & events, with optimistic toggling.
/// Cleared automatically on sign-out (rebuilds when auth state changes).
class FavoritesNotifier extends StateNotifier<FavoritesState> {
  final Ref _ref;

  FavoritesNotifier(this._ref) : super(const FavoritesState()) {
    _load();
  }

  Future<void> _load() async {
    if (!_ref.read(signedInProvider)) return;
    state = const FavoritesState(loading: true);
    final items = await _ref.read(supabaseServiceProvider).getFavorites();
    if (!mounted) return;
    state = FavoritesState(items: items);
  }

  Future<void> refresh() => _load();

  bool isSavedTeam(int teamId) => state.contains('team', teamId);
  bool isSavedEvent(int eventId) => state.contains('event', eventId);

  /// Returns false when the user isn't signed in (caller shows the prompt).
  Future<bool> toggleTeam(Team team) =>
      _toggle('team', team.id, team.toJson());

  Future<bool> toggleEvent(VexEvent event) =>
      _toggle('event', event.id, event.toJson());

  Future<bool> _toggle(String kind, int refId, Map<String, dynamic> data) async {
    if (!_ref.read(signedInProvider)) return false;
    final supabase = _ref.read(supabaseServiceProvider);
    final wasSaved = state.contains(kind, refId);

    // Optimistic update; reconcile if the write fails.
    state = FavoritesState(
      items: wasSaved
          ? state.items
              .where((f) => !(f.kind == kind && f.refId == refId))
              .toList(growable: false)
          : [Favorite(kind: kind, refId: refId, data: data), ...state.items],
    );
    final ok = wasSaved
        ? await supabase.removeFavorite(kind, refId)
        : await supabase.addFavorite(kind, refId, data);
    if (!ok && mounted) await _load();
    return true;
  }
}

final favoritesProvider =
    StateNotifierProvider<FavoritesNotifier, FavoritesState>((ref) {
  // Rebuild (and thus reload or clear) whenever the session changes.
  ref.watch(authStateProvider);
  return FavoritesNotifier(ref);
});
