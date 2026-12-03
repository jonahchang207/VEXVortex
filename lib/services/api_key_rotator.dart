import 'package:flutter/services.dart' show rootBundle;

import '../config/constants.dart';
import '../config/env.dart';
import '../utils/logger.dart';

class _KeyState {
  final String key;
  int uses = 0;
  DateTime? cooledUntil;

  /// Set when the API rejected the key itself (HTTP 401). Unlike a rate
  /// limit, that never heals on its own, so the key leaves rotation for the
  /// rest of the session instead of costing a wasted request every cooldown.
  bool revoked = false;

  _KeyState(this.key);

  bool get available =>
      !revoked &&
      (cooledUntil == null || DateTime.now().isAfter(cooledUntil!));
}

/// The "ADT" rotating key engine for the VEX API.
///
/// Round-robins across every key loaded from `assets/api_keys.csv` so no
/// single key absorbs the whole request volume. A key that gets rate-limited
/// (HTTP 429) is benched for [AppConstants.keyCooldown] and rotation skips it
/// until the cooldown lapses.
class ApiKeyRotator {
  final List<_KeyState> _keys = [];
  int _cursor = 0;

  bool get hasKeys => _keys.isNotEmpty;
  int get keyCount => _keys.length;

  /// Parse the bundled CSV: one key per line, or `label,key` rows; an optional
  /// `key` header and placeholder `REPLACE_ME…` lines are ignored.
  Future<void> loadFromAsset() async {
    try {
      final raw = await rootBundle.loadString(Env.apiKeysAsset);
      loadFromString(raw);
    } catch (e) {
      log.e('Failed to load API keys asset: $e');
    }
  }

  void loadFromString(String raw) {
    _keys.clear();
    final seen = <String>{};
    for (final line in raw.split(RegExp(r'[\r\n]+'))) {
      var k = line.trim();
      // `Key_1,<token>` rows (the keys sheet's export) → the token column.
      if (k.contains(',')) k = k.split(',').last;
      k = k.trim().replaceAll('"', '');
      if (k.isEmpty) continue;
      if (k.toLowerCase() == 'key') continue; // header row
      if (k.startsWith('REPLACE_ME')) continue; // placeholder
      if (seen.add(k)) _keys.add(_KeyState(k));
    }
    log.i('ADT key engine loaded ${_keys.length} API keys');
  }

  /// Next available key, round-robin, skipping keys on cooldown. Returns null
  /// when no keys are loaded or every key is cooling down.
  String? nextKey() {
    if (_keys.isEmpty) return null;
    for (var i = 0; i < _keys.length; i++) {
      final state = _keys[(_cursor + i) % _keys.length];
      if (state.available) {
        _cursor = (_cursor + i + 1) % _keys.length;
        state.uses++;
        return state.key;
      }
    }
    return null; // every key is rate-limited
  }

  void reportRateLimited(String key) {
    for (final s in _keys) {
      if (s.key == key) {
        s.cooledUntil = DateTime.now().add(AppConstants.keyCooldown);
        log.w('Key …${_tail(key)} rate-limited; cooling until '
            '${s.cooledUntil}');
        return;
      }
    }
  }

  /// The API rejected this key outright (401). Drop it from rotation for the
  /// session — retrying a revoked key on a cooldown just burns requests.
  void reportRevoked(String key) {
    for (final s in _keys) {
      if (s.key == key) {
        s.revoked = true;
        log.w('Key …${_tail(key)} rejected (401); removed from rotation. '
            '${_keys.where((k) => !k.revoked).length} keys left.');
        return;
      }
    }
  }

  /// Keys still in rotation (not revoked). Cooldowns are temporary and don't
  /// count against this.
  int get liveKeyCount => _keys.where((k) => !k.revoked).length;

  /// Usage counts per key (suffix only) for the debug/settings screen.
  Map<String, int> get usageStats =>
      {for (final s in _keys) '…${_tail(s.key)}': s.uses};

  static String _tail(String key) =>
      key.length <= 6 ? key : key.substring(key.length - 6);
}
