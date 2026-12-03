/// The server feed's cache key for one VEX API request — shared by the app
/// (which reads `api_cache` by it) and the MacServer's sync daemon (which
/// writes it), so the two can never disagree about what a request is called.
///
/// A key is the API path plus its filters, sorted, with paging stripped: a
/// list endpoint is cached as ONE entry holding every page.
///
///   feedKey('/events/64806/divisions/1/matches')
///     → '/events/64806/divisions/1/matches'
///   feedKey('/teams/123/skills', {'season[]': 204})
///     → '/teams/123/skills?season[]=204'
library;

const _paging = {'page', 'per_page'};

String feedKey(String path, [Map<String, dynamic>? query]) {
  final parts = <String>[];
  query?.forEach((k, v) {
    if (v == null || _paging.contains(k)) return;
    final values = v is Iterable ? [for (final x in v) '$x'] : ['$v'];
    for (final x in values) {
      parts.add('$k=$x');
    }
  });
  parts.sort();
  return parts.isEmpty ? path : '$path?${parts.join('&')}';
}

/// The inverse of [feedKey]: (path, filters), repeated filters as lists.
(String, Map<String, List<String>>) parseFeedKey(String key) {
  final q = key.indexOf('?');
  if (q < 0) return (key, const {});
  final query = <String, List<String>>{};
  for (final pair in key.substring(q + 1).split('&')) {
    final eq = pair.indexOf('=');
    if (eq <= 0) continue;
    query.putIfAbsent(pair.substring(0, eq), () => []).add(pair.substring(eq + 1));
  }
  return (key.substring(0, q), query);
}

/// Endpoints the feed will serve. Anything else is refused by the server
/// (the request table is writable by every client, so it must be a closed
/// set): a path from this list plus plain filter values.
final RegExp feedKeyPattern = RegExp(
  r'^/(events|teams|seasons|programs)'
  r'(/\d+(/(teams|skills|awards|matches|rankings|events|divisions/\d+/(matches|rankings)))?)?'
  r'(\?[A-Za-z0-9_\[\]=&.,:\- ]*)?$',
);

bool isFeedKey(String key) => key.length <= 300 && feedKeyPattern.hasMatch(key);

/// Single-object endpoints (`/events/{id}`, `/teams/{id}`); everything else
/// is a paged list cached as `{"data": [...]}`.
bool isObjectPath(String path) =>
    RegExp(r'^/(events|teams)/\d+$').hasMatch(path);
