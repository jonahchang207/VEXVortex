import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

import '../config/constants.dart';
import '../utils/logger.dart';

/// Feeds the Siri App Intents (ios/Runner/AppIntents.swift).
///
/// Flutter periodically writes a compact JSON snapshot of "what Siri might be
/// asked" into the shared App Group UserDefaults via this channel. The Swift
/// intents then answer "what's my next match?" / "where am I in the
/// standings?" instantly, without booting the Flutter engine.
class SiriSnapshotService {
  static const _channel = MethodChannel(AppConstants.siriSnapshotChannel);

  Future<void> update({
    required String teamNumber,
    String? eventName,
    String? nextMatchName,
    DateTime? nextMatchTime,
    String? nextMatchField,
    int? rank,
    int? totalTeams,
    String? record,
    String? topTeamNumber,
    String? topTeamName,
  }) async {
    // Siri App Intents exist only on iOS; the web build has no App Group.
    if (kIsWeb) return;
    try {
      await _channel.invokeMethod('update', {
        'teamNumber': teamNumber,
        'eventName': eventName,
        'nextMatchName': nextMatchName,
        'nextMatchEpoch': nextMatchTime?.millisecondsSinceEpoch,
        'nextMatchField': nextMatchField,
        'rank': rank,
        'totalTeams': totalTeams,
        'record': record,
        'topTeamNumber': topTeamNumber,
        'topTeamName': topTeamName,
        'updatedEpoch': DateTime.now().millisecondsSinceEpoch,
      });
    } on MissingPluginException {
      log.i('Siri snapshot native handler not present; skipping');
    } on PlatformException catch (e) {
      log.w('Siri snapshot update failed: ${e.message}');
    }
  }
}
