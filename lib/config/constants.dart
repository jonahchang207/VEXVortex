/// App-wide tuning knobs. Change behavior here, not at call sites.
abstract final class AppConstants {
  // ---- VEX programs / seasons -------------------------------------------
  /// V5 Robotics Competition program id in the VEX Events API.
  static const int v5rcProgramId = 1;

  // ---- Networking --------------------------------------------------------
  /// Delay after the last keystroke before the search runs — short enough
  /// to feel live in the top bar's type-ahead (results come from the local
  /// index and the server cache).
  static const Duration searchDebounce = Duration(milliseconds: 450);

  /// API pagination: maximum allowed by the VEX API.
  static const int perPageMax = 250;

  /// Safety cap on pages walked for a single paginated call.
  static const int maxPages = 12;

  /// Per-request timeout for the VEX API.
  static const Duration apiTimeout = Duration(seconds: 20);

  /// How long a rate-limited key sits out before rejoining rotation.
  static const Duration keyCooldown = Duration(seconds: 90);

  // ---- Leaderboards -------------------------------------------------------
  /// Teams a leaderboard fetches and renders. The TrueSkill board asks the
  /// server for exactly this many rows (not the season's thousands), and its
  /// search filters within them.
  static const int leaderboardLimit = 100;

  // ---- Tournament mode ----------------------------------------------------
  /// Default live-refresh cadence while tournament mode is active.
  static const Duration tournamentRefreshDefault = Duration(minutes: 1);

  /// Options offered in Settings.
  static const List<int> tournamentRefreshChoicesSeconds = [30, 60, 120, 300];

  // ---- Caching ------------------------------------------------------------
  /// TTL written to `robotevents_cache.expires_at` for normal fetches.
  static const Duration cacheTtl = Duration(hours: 6);

  /// TTL for live tournament data (kept short; it churns constantly).
  static const Duration liveCacheTtl = Duration(minutes: 3);

  // ---- Greetings ----------------------------------------------------------
  /// Local-time hour boundaries: [morningStart, afternoonStart, eveningStart).
  static const int morningStartHour = 5;
  static const int afternoonStartHour = 12;
  static const int eveningStartHour = 17;

  // ---- Method channels ----------------------------------------------------
  static const String liveActivityChannel = 'vexvortex/live_activity';
  static const String siriSnapshotChannel = 'vexvortex/siri_snapshot';
}
