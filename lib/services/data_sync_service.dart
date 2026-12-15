import 'dart:async';

import '../utils/logger.dart';
import 'supabase_service.dart';

/// Where the data you're looking at actually came from.
enum ConnectionStatus {
  /// VEX API reachable — data is live.
  live,

  /// VEX API down; serving the Supabase cache.
  cached,

  /// Both sources unavailable.
  offline,
}

/// A fetch result annotated with its provenance.
class SyncResult<T> {
  final T data;
  final bool fromCache;
  final DateTime? lastUpdated;

  const SyncResult(this.data, {this.fromCache = false, this.lastUpdated});
}

/// Orchestrates "VEX API is the source of truth, Supabase is the cache".
///
/// Read-only on the cache: the Supabase cache tables accept writes from the
/// MacServer's sync daemon only (anon/authenticated are SELECT-only), so a
/// client write-through can never succeed. The cache is read as the fallback.
class DataSyncService {
  final SupabaseService supabase;

  final _statusController = StreamController<ConnectionStatus>.broadcast();
  ConnectionStatus _status = ConnectionStatus.live;
  DateTime? _lastSync;

  DataSyncService(this.supabase);

  Stream<ConnectionStatus> get statusStream => _statusController.stream;
  ConnectionStatus get status => _status;
  DateTime? get lastSync => _lastSync;

  void _setStatus(ConnectionStatus s) {
    if (s != _status) {
      _status = s;
      _statusController.add(s);
    }
  }

  /// Try the API; fall back to the Supabase cache on failure. [decode] maps
  /// the JSONB cache payload back to T.
  Future<SyncResult<T>> fetchWithFallback<T>({
    required String cacheKey,
    required Future<T> Function() remote,
    required T Function(Map<String, dynamic>) decode,
  }) async {
    try {
      final data = await remote();
      _lastSync = DateTime.now();
      _setStatus(ConnectionStatus.live);
      return SyncResult(data, lastUpdated: _lastSync);
    } catch (e) {
      log.w('Remote fetch failed for $cacheKey, trying cache: $e');
      final cached = await supabase.getCachedJson(cacheKey);
      if (cached != null) {
        _setStatus(ConnectionStatus.cached);
        try {
          return SyncResult(
            decode(cached.data),
            fromCache: true,
            lastUpdated: cached.updatedAt,
          );
        } catch (decodeErr) {
          log.e('Cache decode failed for $cacheKey: $decodeErr');
        }
      }
      _setStatus(ConnectionStatus.offline);
      rethrow;
    }
  }

  void dispose() {
    _statusController.close();
  }
}

/// Helpers to fit a `List<T>` through the Map-shaped cache payload.
Map<String, dynamic> encodeList<T>(
  List<T> items,
  Map<String, dynamic> Function(T) itemEncode,
) =>
    {'items': items.map(itemEncode).toList()};

List<T> decodeList<T>(
  Map<String, dynamic> payload,
  T Function(Map<String, dynamic>) itemDecode,
) =>
    (payload['items'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(itemDecode)
        .toList(growable: false);
