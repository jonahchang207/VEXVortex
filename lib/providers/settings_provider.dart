import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/app_settings.dart';
import '../utils/logger.dart';
import 'app_providers.dart';

const _prefsKey = 'vexvortex.settings.v1';

class SettingsNotifier extends StateNotifier<AppSettings> {
  final Ref _ref;

  SettingsNotifier(this._ref) : super(_load(_ref));

  static AppSettings _load(Ref ref) {
    try {
      final raw = ref.read(sharedPreferencesProvider).getString(_prefsKey);
      if (raw != null) {
        return AppSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      }
    } catch (e) {
      log.w('Settings load failed, using defaults: $e');
    }
    return const AppSettings();
  }

  void _persist() {
    try {
      _ref
          .read(sharedPreferencesProvider)
          .setString(_prefsKey, jsonEncode(state.toJson()));
    } catch (e) {
      log.w('Settings persist failed: $e');
    }
  }

  void update(AppSettings Function(AppSettings) transform) {
    state = transform(state);
    _persist();
    // Keep a running tournament session in sync with new preferences.
    _ref.read(tournamentModeServiceProvider).updateSettings(state);
  }

  void setTeamNumber(String number) =>
      update((s) => s.copyWith(teamNumber: number.trim().toUpperCase()));

  void toggleLiveActivityMode(LiveActivityMode mode, bool enabled) {
    update((s) {
      final modes = {...s.liveActivityModes};
      enabled ? modes.add(mode) : modes.remove(mode);
      return s.copyWith(liveActivityModes: modes);
    });
  }
}

final settingsProvider =
    StateNotifierProvider<SettingsNotifier, AppSettings>(SettingsNotifier.new);
