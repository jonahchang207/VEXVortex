import 'dart:math';

import '../config/constants.dart';

/// Time-of-day aware greeting pools for the home screen.
abstract final class Greetings {
  static const List<String> _morning = [
    'Rise and grind — the field awaits.',
    'Morning, driver. Autons don\'t tune themselves.',
    'Coffee, calibration, competition. In that order.',
    'Early bird gets the qualification points.',
    'New day, fresh rubber on the wheels.',
  ];

  static const List<String> _afternoon = [
    'Afternoon strategy session? Here\'s the lay of the land.',
    'Midday check-in — scouting never sleeps.',
    'Peak hours. Peak performance. Let\'s look at the numbers.',
    'The standings shift fast. Stay sharp.',
    'Lunch is over — back to the stats.',
  ];

  static const List<String> _evening = [
    'Evening insights: here\'s what\'s on deck.',
    'Night owl scouting hits different.',
    'Winding down? The leaderboard isn\'t.',
    'One more match replay before bed?',
    'Late-night lab hours. Respect.',
  ];

  /// Random greeting for the current local time.
  static String forNow({DateTime? now, Random? random}) {
    final t = now ?? DateTime.now();
    final rng = random ?? Random();
    final List<String> pool;
    if (t.hour >= AppConstants.morningStartHour &&
        t.hour < AppConstants.afternoonStartHour) {
      pool = _morning;
    } else if (t.hour >= AppConstants.afternoonStartHour &&
        t.hour < AppConstants.eveningStartHour) {
      pool = _afternoon;
    } else {
      pool = _evening;
    }
    return pool[rng.nextInt(pool.length)];
  }
}
