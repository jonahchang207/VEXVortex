/// Lightweight fuzzy text matching for local search — no dependencies.
///
/// Scores are 0..1. Full-phrase substring beats all-tokens-present beats
/// typo-tolerant token matches; anything under the caller's threshold should
/// be dropped.
abstract final class Fuzzy {
  /// How well [query] matches [target].
  static double score(String query, String target) {
    final q = _norm(query);
    final t = _norm(target);
    if (q.isEmpty || t.isEmpty) return 0;
    if (t.contains(q)) return 1;

    final qTokens = q.split(' ');
    final tTokens = t.split(' ');
    var exact = 0;
    var typo = 0;
    var typoCost = 0.0;
    for (final tok in qTokens) {
      if (t.contains(tok)) {
        exact++;
      } else if (tok.length >= 4) {
        double? best;
        for (final w in tTokens) {
          final c = _typoCost(tok, w);
          if (c != null && (best == null || c < best)) best = c;
        }
        if (best != null) {
          typo++;
          typoCost += best;
        }
      }
    }
    final total = exact + typo;
    if (total == 0) return 0;
    if (total < qTokens.length) {
      // Partial coverage only counts when most of the query hit.
      final coverage = total / qTokens.length;
      return coverage >= 0.67 ? 0.5 * coverage : 0;
    }
    // Every token matched somewhere; typos cost a little.
    return 0.95 - typoCost / qTokens.length;
  }

  /// The [items] whose [fieldsOf] text matches [query], in their original
  /// order (a leaderboard keeps its ranks; relevance only decides who stays).
  ///
  /// A row's fields are searched as ONE phrase, so a query can span them
  /// ("1698v ada" = team number + name). They are joined with a space, which
  /// [_norm] keeps as a word boundary, so "va" cannot match across the seam
  /// of "1698V" and "Ada's Automatons". A blank query keeps everything.
  static List<T> filter<T>(
    Iterable<T> items,
    String query,
    Iterable<String?> Function(T item) fieldsOf, {
    double threshold = 0.55,
  }) {
    if (_norm(query).isEmpty) return items.toList();
    return [
      for (final item in items)
        if (score(query, fieldsOf(item).whereType<String>().join(' ')) >=
            threshold)
          item,
    ];
  }

  static String _norm(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9 ]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// What it costs to accept [w] as a misspelling of [tok], or null if it
  /// isn't one.
  ///
  /// One edit is always a plausible typo (cost 0.15). A word of 7+ letters may
  /// also be two edits off (cost 0.30) — real queries misspell the way people
  /// hear a name, "lobster" for the Lobstah Bowl — but only if the two share a
  /// 3-letter start. Typos almost never change how a word begins, and without
  /// that rule "lobster" also matched "Wooster" and "Monster", burying the
  /// event actually meant under unrelated ones.
  static double? _typoCost(String tok, String w) {
    final max = tok.length >= 7 ? 2 : 1;
    final d = _editDistance(tok, w, max);
    // `_editDistance` answers max + 1 for "further than that", which for a
    // short word is 2 — the same number as a genuine two-edit match. Without
    // this guard "carbn" matched "Career" and "Carrots" (they share "car"),
    // despite the rule that words under 7 letters get one edit only.
    if (d > max) return null;
    if (d <= 1) return 0.15;
    return _commonPrefix(tok, w) >= 3 ? 0.30 : null;
  }

  static int _commonPrefix(String a, String b) {
    var i = 0;
    while (i < a.length && i < b.length && a[i] == b[i]) {
      i++;
    }
    return i;
  }

  /// Levenshtein distance, or `max + 1` as soon as it must exceed [max].
  static int _editDistance(String a, String b, int max) {
    if (a == b) return 0;
    if ((a.length - b.length).abs() > max) return max + 1;
    var prev = List<int>.generate(b.length + 1, (j) => j);
    for (var i = 1; i <= a.length; i++) {
      final cur = List<int>.filled(b.length + 1, 0)..[0] = i;
      var rowMin = cur[0];
      for (var j = 1; j <= b.length; j++) {
        final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
        var v = prev[j - 1] + cost;
        if (prev[j] + 1 < v) v = prev[j] + 1;
        if (cur[j - 1] + 1 < v) v = cur[j - 1] + 1;
        cur[j] = v;
        if (v < rowMin) rowMin = v;
      }
      if (rowMin > max) return max + 1; // no way back under the budget
      prev = cur;
    }
    return prev[b.length] > max ? max + 1 : prev[b.length];
  }
}
