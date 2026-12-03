import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/api_key_rotator.dart';
import '../services/data_sync_service.dart';
import '../services/hybrid_vex_api_service.dart';
import '../services/live_activity_service.dart';
import '../services/notification_service.dart';
import '../services/server_feed.dart';
import '../services/siri_snapshot_service.dart';
import '../services/supabase_service.dart';
import '../services/tournament_mode_service.dart';
import '../services/vex_api_service.dart';

/// Overridden in main() with the real instance (loaded before runApp).
final sharedPreferencesProvider = Provider<SharedPreferences>(
  (ref) => throw UnimplementedError('Overridden in main()'),
);

/// Overridden in main() with the rotator pre-loaded from assets/api_keys.csv.
final apiKeyRotatorProvider = Provider<ApiKeyRotator>(
  (ref) => throw UnimplementedError('Overridden in main()'),
);

/// Whether Supabase.initialize succeeded (network may be down at launch).
final supabaseEnabledProvider = Provider<bool>((ref) => true);

/// The MacServer's response cache — the only route to VEX data (see
/// [ServerFeed]). Null when Supabase failed to initialise; the services then
/// fall back to direct calls.
final serverFeedProvider = Provider<ServerFeed?>(
  (ref) => ref.watch(supabaseEnabledProvider) ? ServerFeed() : null,
);

/// The app's data client, on every platform: the server's typed mirror
/// tables first where they answer the question, then the server's
/// response cache. Neither calls the VEX API — the server does.
final vexApiProvider = Provider<VexApiService>(
  (ref) => HybridVexApiService(
    ref.watch(apiKeyRotatorProvider),
    ref.watch(supabaseServiceProvider),
    feed: ref.watch(serverFeedProvider),
  ),
);

/// For data happening right now (Tournament Mode, an event running today):
/// straight from the server's cache, which re-pulls today's events every
/// minute; a read older than a minute queues an immediate refresh.
final liveVexApiProvider = Provider<VexApiService>(
  (ref) => VexApiService(
    ref.watch(apiKeyRotatorProvider),
    feed: ref.watch(serverFeedProvider),
    feedStaleAfter: const Duration(seconds: 60),
  ),
);

final supabaseServiceProvider = Provider<SupabaseService>(
  (ref) => SupabaseService(enabled: ref.watch(supabaseEnabledProvider)),
);

final dataSyncProvider = Provider<DataSyncService>((ref) {
  final service = DataSyncService(ref.watch(supabaseServiceProvider));
  ref.onDispose(service.dispose);
  return service;
});

final notificationServiceProvider =
    Provider<NotificationService>((ref) => NotificationService());

final liveActivityServiceProvider =
    Provider<LiveActivityService>((ref) => LiveActivityService());

final siriSnapshotServiceProvider =
    Provider<SiriSnapshotService>((ref) => SiriSnapshotService());

final tournamentModeServiceProvider = Provider<TournamentModeService>((ref) {
  final service = TournamentModeService(
    api: ref.watch(liveVexApiProvider),
    supabase: ref.watch(supabaseServiceProvider),
    notifications: ref.watch(notificationServiceProvider),
    liveActivity: ref.watch(liveActivityServiceProvider),
    siri: ref.watch(siriSnapshotServiceProvider),
  );
  ref.onDispose(service.dispose);
  return service;
});

/// Live/cached/offline indicator, seeded with the current value.
///
/// The underlying controller is broadcast and only fires on *change*, so a
/// plain `return sync.statusStream` left every subscriber that arrived after
/// the last transition stuck on `loading` — the Settings indicator among
/// them. Yield the current status first, then follow the stream.
final connectionStatusProvider = StreamProvider<ConnectionStatus>((ref) async* {
  final sync = ref.watch(dataSyncProvider);
  yield sync.status;
  yield* sync.statusStream;
});
