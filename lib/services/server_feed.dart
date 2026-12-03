import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../utils/logger.dart';
import 'feed_key.dart';

/// A cache miss the server could not fill in time, or a key it refused.
class FeedMiss implements Exception {
  final String key;
  final String message;
  const FeedMiss(this.key, this.message);

  @override
  String toString() => 'FeedMiss($key): $message';
}

/// The server can't be reached at all (as opposed to a miss).
class FeedUnreachable implements Exception {
  final Object cause;
  const FeedUnreachable(this.cause);

  @override
  String toString() => 'FeedUnreachable: $cause';
}

/// The app's ONLY route to VEX data: the MacServer's `api_cache`.
///
/// The server's sync daemon is the one thing that calls the VEX API. It
/// re-pulls everything for events running today every minute, refreshes
/// anything a client has read once it is 5 minutes old (finished events never
/// change and are never re-pulled), and fills misses from a request queue.
/// So a read here is one cheap row lookup:
///
///  * present  → returned immediately; if it is older than [staleAfter] a
///    refresh is queued for the server (non-blocking — the next read is fresh);
///  * missing  → queued at high priority, then polled until the server has
///    fetched it (usually a few seconds), or [FeedMiss] after [wait].
class ServerFeed {
  SupabaseClient get _db => Supabase.instance.client;

  final Duration wait;

  ServerFeed({this.wait = const Duration(seconds: 30)});

  Future<Map<String, dynamic>?> _row(String key) async {
    try {
      return await _db
          .from('api_cache')
          .select('body,status,fetched_at')
          .eq('key', key)
          .maybeSingle();
    } catch (e) {
      throw FeedUnreachable(e);
    }
  }

  Future<void> _request(String key, int priority) async {
    // A plain insert: clients may queue but not read the queue (an upsert's
    // ON CONFLICT would need SELECT on it). Already queued = done.
    try {
      await _db
          .from('api_requests')
          .insert({'key': key, 'priority': priority});
    } on PostgrestException catch (e) {
      if (e.code != '23505') log.w('feed: could not queue $key: ${e.message}');
    } catch (e) {
      log.w('feed: could not queue $key: $e');
    }
  }

  /// The cached JSON for [key] (see [feedKey]): a list endpoint's
  /// `{"data": [...all pages]}` or a single object.
  Future<Map<String, dynamic>> read(
    String key, {
    Duration staleAfter = const Duration(minutes: 5),
  }) async {
    if (!isFeedKey(key)) throw FeedMiss(key, 'not a feed endpoint');
    var row = await _row(key);
    if (row != null) {
      final at = DateTime.tryParse('${row['fetched_at']}');
      if (at == null || DateTime.now().toUtc().difference(at) > staleAfter) {
        unawaited(_request(key, 1));
      }
      return _unwrap(key, row);
    }

    // Miss: ask the server for it now, then wait for it to land.
    await _request(key, 2);
    final deadline = DateTime.now().add(wait);
    var delay = const Duration(milliseconds: 500);
    while (DateTime.now().isBefore(deadline)) {
      await Future.delayed(delay);
      row = await _row(key);
      if (row != null) return _unwrap(key, row);
      if (delay < const Duration(milliseconds: 1500)) delay *= 1.4;
    }
    throw FeedMiss(key, 'the server is still fetching this — try again shortly');
  }

  static Map<String, dynamic> _unwrap(String key, Map<String, dynamic> row) {
    final status = (row['status'] as num?)?.toInt() ?? 200;
    if (status == 404) throw FeedMiss(key, 'not found (HTTP 404)');
    final body = row['body'];
    if (body is Map<String, dynamic>) return body;
    throw FeedMiss(key, 'malformed cache entry');
  }

  /// The server is reachable (drives the connection indicator).
  Future<bool> ping() async {
    try {
      await _db.from('api_cache').select('key').limit(1);
      return true;
    } catch (_) {
      return false;
    }
  }
}
