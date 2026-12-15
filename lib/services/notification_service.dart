import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../utils/logger.dart';

/// Local notifications (match results, rank changes, awards).
/// All tournament-mode notifications are immediate, fired by the diff engine.
///
/// flutter_local_notifications has no web implementation, so on the web
/// every method is an explicit no-op (Settings hides the toggles there) —
/// never a plugin exception surfacing mid-tournament.
class NotificationService {
  final _plugin = FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  int _nextId = 1;

  /// Whether this platform can show local notifications at all.
  static bool get supported => !kIsWeb;

  Future<void> init() async {
    if (_initialized || !supported) return;
    try {
      await _plugin.initialize(
        const InitializationSettings(
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
        ),
      );
      _initialized = true;
    } catch (e) {
      log.e('Notification init failed: $e');
    }
  }

  /// Ask iOS for permission — call lazily (first enable in Settings or first
  /// tournament-mode start), not at app launch.
  Future<bool> requestPermission() async {
    if (!supported) return false;
    try {
      final ios = _plugin.resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin>();
      final granted =
          await ios?.requestPermissions(alert: true, badge: true, sound: true);
      return granted ?? false;
    } catch (e) {
      log.w('Notification permission request failed: $e');
      return false;
    }
  }

  /// Show a notification now. A stable [id] (e.g. one per match) replaces an
  /// earlier banner with the same id instead of stacking a duplicate.
  Future<void> show(String title, String body, {int? id}) async {
    if (!supported) return;
    if (!_initialized) await init();
    try {
      await _plugin.show(
        id ?? _nextId++,
        title,
        body,
        const NotificationDetails(
          iOS: DarwinNotificationDetails(
            presentAlert: true,
            presentBanner: true,
            presentSound: true,
          ),
        ),
      );
    } catch (e) {
      log.w('Notification show failed: $e');
    }
  }
}
