import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

import '../config/constants.dart';
import '../models/app_settings.dart';
import '../utils/logger.dart';

/// Bridge to the native ActivityKit Live Activity (Dynamic Island).
///
/// The Swift side (`ios/Runner/LiveActivityManager.swift`) owns the Activity
/// lifecycle; this class just ships it content-state payloads. Every call is
/// safe on platforms without the native handler (simulator misconfig, future
/// Android build): it logs and no-ops.
class LiveActivityService {
  static const _channel = MethodChannel(AppConstants.liveActivityChannel);

  bool _active = false;
  bool get isActive => _active;

  /// ActivityKit is iPhone-only; the web build has no native side at all, so
  /// it skips the channel entirely rather than relying on the
  /// MissingPluginException path.
  static bool get supported => !kIsWeb;

  /// Starts (or restarts) the live activity for a tournament.
  Future<void> start({
    required String eventName,
    required String teamNumber,
    required Set<LiveActivityMode> modes,
  }) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod('start', {
        'eventName': eventName,
        'teamNumber': teamNumber,
        'modes': modes.map((m) => m.name).toList(),
      });
      _active = true;
    } on MissingPluginException {
      log.i('Live Activity native handler not present; skipping');
    } on PlatformException catch (e) {
      log.w('Live Activity start failed: ${e.message}');
    }
  }

  /// Pushes fresh live data into the Dynamic Island.
  Future<void> update({
    String? nextMatchName,
    DateTime? nextMatchTime,
    String? nextMatchField,
    int? rank,
    int? totalTeams,
    int? rankDelta,
    String? record,
  }) async {
    if (!_active) return;
    try {
      await _channel.invokeMethod('update', {
        'nextMatchName': nextMatchName,
        'nextMatchEpoch': nextMatchTime?.millisecondsSinceEpoch,
        'nextMatchField': nextMatchField,
        'rank': rank,
        'totalTeams': totalTeams,
        'rankDelta': rankDelta,
        'record': record,
      });
    } on MissingPluginException {
      // no-op
    } on PlatformException catch (e) {
      log.w('Live Activity update failed: ${e.message}');
    }
  }

  Future<void> end() async {
    if (!_active) return;
    _active = false;
    try {
      await _channel.invokeMethod('end');
    } on MissingPluginException {
      // no-op
    } on PlatformException catch (e) {
      log.w('Live Activity end failed: ${e.message}');
    }
  }
}
