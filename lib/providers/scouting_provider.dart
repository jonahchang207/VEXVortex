import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../models/scout_note.dart';
import '../services/supabase_service.dart';
import 'app_providers.dart';
import 'auth_provider.dart';

class ScoutingState {
  /// Groups the signed-in user belongs to.
  final List<ScoutGroup> groups;

  /// The group notes are shared in, or null: notes stay on this device.
  final ScoutGroup? group;

  /// Every note visible here, newest first.
  final List<ScoutNote> notes;
  final bool loading;

  const ScoutingState({
    this.groups = const [],
    this.group,
    this.notes = const [],
    this.loading = false,
  });

  bool get shared => group != null;

  List<ScoutNote> forTeam(int teamId) =>
      [for (final n in notes) if (n.teamId == teamId) n];

  ScoutSummary? summaryFor(int teamId) => ScoutSummary.of(forTeam(teamId));
}

/// Scouting notes: the signed-in user's group's when they're in one, this
/// device's otherwise. Joining or creating a group moves the device's notes
/// into it. Rebuilds (reloads) whenever the session changes.
class ScoutingNotifier extends StateNotifier<ScoutingState> {
  final Ref _ref;

  static const _kLocal = 'scout.notes.local.v1';
  static const _kGroup = 'scout.group.v1';

  ScoutingNotifier(this._ref) : super(const ScoutingState(loading: true)) {
    _load();
  }

  SharedPreferences get _prefs => _ref.read(sharedPreferencesProvider);
  SupabaseService get _db => _ref.read(supabaseServiceProvider);

  List<ScoutNote> _local() {
    final raw = _prefs.getString(_kLocal);
    if (raw == null) return const [];
    try {
      return [
        for (final j in jsonDecode(raw) as List)
          ScoutNote.fromRow(j as Map<String, dynamic>),
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _saveLocal(List<ScoutNote> notes) =>
      _prefs.setString(_kLocal, jsonEncode([for (final n in notes) n.toJson()]));

  Future<void> _load() async {
    if (!_ref.read(signedInProvider)) {
      if (mounted) state = ScoutingState(notes: _local());
      return;
    }
    final groups = await _db.getScoutGroups();
    final wanted = _prefs.getString(_kGroup);
    final group =
        groups.where((g) => g.id == wanted).firstOrNull ?? groups.firstOrNull;
    if (!mounted) return;
    if (group == null) {
      state = ScoutingState(groups: groups, notes: _local());
      return;
    }
    final notes = await _db.getScoutNotes(group.id);
    if (!mounted) return;
    state = ScoutingState(groups: groups, group: group, notes: notes);
  }

  Future<void> refresh() => _load();

  Future<void> select(ScoutGroup group) async {
    await _prefs.setString(_kGroup, group.id);
    await _load();
  }

  /// Creates a group; returns an error message, or null on success.
  Future<String?> create(String name) async => name.trim().isEmpty
      ? 'Give the group a name.'
      : _enter(() => _db.createScoutGroup(name.trim()));

  /// Joins by code; returns an error message, or null on success.
  Future<String?> join(String code) async => code.trim().isEmpty
      ? 'Enter the join code from your teammate.'
      : _enter(() => _db.joinScoutGroup(code.trim()));

  Future<String?> _enter(Future<ScoutGroup> Function() op) async {
    final ScoutGroup group;
    try {
      group = await op();
    } on PostgrestException catch (e) {
      return friendlyScoutError(e.message);
    } catch (e) {
      return friendlyScoutError('$e');
    }
    await _prefs.setString(_kGroup, group.id);
    // Bring this device's notes along; keep any that fail for next time.
    final local = _local();
    final left = <ScoutNote>[];
    for (final n in local) {
      if (await _db.saveScoutNote(group.id, n) == null) left.add(n);
    }
    if (left.isEmpty) {
      await _prefs.remove(_kLocal);
    } else if (left.length != local.length) {
      await _saveLocal(left);
    }
    await _load();
    return null;
  }

  Future<void> leave() async {
    final group = state.group;
    if (group == null) return;
    await _db.leaveScoutGroup(group.id);
    await _prefs.remove(_kGroup);
    await _load();
  }

  /// Whether the user may edit or delete [note]: their own, or this
  /// device's.
  bool canEdit(ScoutNote note) =>
      note.isLocal || (note.author != null && note.author == _db.userId);

  /// Stores a new or edited note; false if it couldn't be saved.
  Future<bool> save(ScoutNote note) async {
    final group = state.group;
    if (group == null) {
      final stored = note.id.isEmpty
          ? note.copyWith(id: 'local-${DateTime.now().microsecondsSinceEpoch}')
          : note;
      final all = [stored, for (final n in _local()) if (n.id != stored.id) n];
      await _saveLocal(all);
      if (mounted) state = ScoutingState(groups: state.groups, notes: all);
      return true;
    }
    final stored = await _db.saveScoutNote(group.id, note);
    if (stored == null || !mounted) return false;
    state = ScoutingState(
      groups: state.groups,
      group: group,
      notes: [stored, for (final n in state.notes) if (n.id != note.id) n],
    );
    return true;
  }

  Future<bool> delete(ScoutNote note) async {
    if (note.isLocal) {
      final all = [for (final n in _local()) if (n.id != note.id) n];
      await _saveLocal(all);
      if (mounted) {
        state = ScoutingState(groups: state.groups, group: state.group, notes: [
          for (final n in state.notes) if (n.id != note.id) n,
        ]);
      }
      return true;
    }
    final ok = await _db.deleteScoutNote(note.id);
    if (ok && mounted) {
      state = ScoutingState(groups: state.groups, group: state.group, notes: [
        for (final n in state.notes) if (n.id != note.id) n,
      ]);
    }
    return ok;
  }
}

/// The server's messages in words a scout can act on.
String friendlyScoutError(String raw) {
  final m = raw.toLowerCase();
  if (m.contains('no group with that code')) {
    return 'No group has that code. Check it with your teammate.';
  }
  if (m.contains('sign in')) return 'Sign in first.';
  if (m.contains('could not find the function') || m.contains('does not exist')) {
    return 'Scouting groups aren\'t set up on the server yet.';
  }
  return 'That didn\'t work. Check your connection and try again.';
}

final scoutingProvider =
    StateNotifierProvider<ScoutingNotifier, ScoutingState>((ref) {
  ref.watch(authStateProvider);
  return ScoutingNotifier(ref);
});
