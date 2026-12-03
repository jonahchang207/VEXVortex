import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/event.dart';
import '../models/live_event_data.dart';
import '../models/team.dart';
import 'app_providers.dart';
import 'data_providers.dart';
import 'settings_provider.dart';

/// Is tournament mode currently running, and for which event?
final tournamentActiveProvider = StateProvider<VexEvent?>((ref) => null);

/// Latest live snapshot while tournament mode runs.
final tournamentDataProvider = StreamProvider<LiveEventData>((ref) {
  final service = ref.watch(tournamentModeServiceProvider);
  return service.dataStream;
});

/// Start/stop facade used by the UI.
class TournamentController {
  final Ref _ref;
  TournamentController(this._ref);

  Future<bool> start(VexEvent event) async {
    final teamResult = await _ref.read(myTeamProvider.future);
    final Team? team = teamResult?.data;
    if (team == null) return false;

    final settings = _ref.read(settingsProvider);
    if (settings.notificationsEnabled) {
      final notifications = _ref.read(notificationServiceProvider);
      await notifications.init();
      await notifications.requestPermission();
    }

    await _ref.read(tournamentModeServiceProvider).start(
          event: event,
          team: team,
          settings: settings,
        );
    _ref.read(tournamentActiveProvider.notifier).state = event;
    return true;
  }

  Future<void> stop() async {
    await _ref.read(tournamentModeServiceProvider).stop();
    _ref.read(tournamentActiveProvider.notifier).state = null;
  }

  Future<void> refreshNow() =>
      _ref.read(tournamentModeServiceProvider).refreshNow();
}

final tournamentControllerProvider =
    Provider<TournamentController>(TournamentController.new);
