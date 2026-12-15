/// RFC 4180 CSV for the app's data boards. Pure Dart: no Flutter imports.
library;

final _numeric = RegExp(r'^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$');

/// Builds a CSV document: [header] then [rows], CRLF-separated.
///
/// Fields are quoted only when they contain a comma, quote, CR or LF, with
/// quotes doubled. `null` is an empty field; an `int` is written as is and a
/// `double` with up to three decimals and no trailing zeros. A string that a
/// spreadsheet would read as a formula (leading `=`, `+`, `-`, `@`, TAB or
/// CR) gets a leading `'`, unless it is itself a number.
String toCsv(List<String> header, Iterable<List<Object?>> rows) {
  final out = StringBuffer();
  void line(Iterable<String> fields) {
    out
      ..writeAll(fields, ',')
      ..write('\r\n');
  }

  line(header.map(_field));
  for (final row in rows) {
    line(row.map(_field));
  }
  return out.toString();
}

String _field(Object? v) {
  final text = switch (v) {
    null => '',
    int() => '$v',
    double() => _double(v),
    _ => _guard(v.toString()),
  };
  if (text.contains(RegExp(r'[,"\r\n]'))) {
    return '"${text.replaceAll('"', '""')}"';
  }
  return text;
}

String _double(double d) {
  if (d.isNaN || d.isInfinite) return '';
  var s = d.toStringAsFixed(3);
  if (s.contains('.')) {
    s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }
  return s == '-0' ? '0' : s;
}

String _guard(String s) {
  if (s.isEmpty) return s;
  const risky = {'=', '+', '-', '@', '\t', '\r'};
  if (risky.contains(s[0]) && !_numeric.hasMatch(s)) return "'$s";
  return s;
}

/// A safe file name for [base]: lowercase, anything but letters and digits
/// becomes `-`, repeats collapse, edges trim, at most 60 characters, plus
/// `.csv`.
String csvFileName(String base) {
  var s = base
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  if (s.length > 60) s = s.substring(0, 60).replaceAll(RegExp(r'-+$'), '');
  if (s.isEmpty) s = 'export';
  return '$s.csv';
}
