import 'package:intl/intl.dart';

/// Date/time formatting used across the app.
abstract final class DateHelpers {
  static final DateFormat _monthDay = DateFormat('MMM d');
  static final DateFormat _monthDayYear = DateFormat('MMM d, yyyy');
  static final DateFormat _weekdayMonthDay = DateFormat('EEE, MMM d');
  static final DateFormat _time = DateFormat('h:mm a');

  static String monthDay(DateTime d) => _monthDay.format(d.toLocal());
  static String monthDayYear(DateTime d) => _monthDayYear.format(d.toLocal());
  static String weekdayMonthDay(DateTime d) =>
      _weekdayMonthDay.format(d.toLocal());
  static String time(DateTime d) => _time.format(d.toLocal());

  /// "Feb 3" for one-day events, "Feb 3 – Feb 4" for multi-day.
  static String eventRange(DateTime? start, DateTime? end) {
    if (start == null) return 'Date TBD';
    if (end == null || _sameDay(start, end)) return monthDayYear(start);
    return '${monthDay(start)} – ${monthDayYear(end)}';
  }

  /// True if [day] falls within [start]..[end] by calendar date (local time).
  static bool dateWithin(DateTime day, DateTime? start, DateTime? end) {
    if (start == null) return false;
    final d = DateTime(day.year, day.month, day.day);
    final s = DateTime(
      start.toLocal().year,
      start.toLocal().month,
      start.toLocal().day,
    );
    final endLocal = (end ?? start).toLocal();
    final e = DateTime(endLocal.year, endLocal.month, endLocal.day);
    return !d.isBefore(s) && !d.isAfter(e);
  }

  static bool isToday(DateTime? start, DateTime? end) =>
      dateWithin(DateTime.now(), start, end);

  /// "just now", "4m ago", "2h ago", "3d ago".
  static String relative(DateTime? then) {
    if (then == null) return 'never';
    final diff = DateTime.now().difference(then.toLocal());
    if (diff.inSeconds < 45) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  /// "in 12m", "in 3h", "now" — for upcoming matches. Past due, "now" only
  /// holds for a match's own window; after that it is "running late" (same
  /// day) and then just unplayed — a league's untouched schedule from last
  /// week must not read as ten matches all happening this minute.
  static String until(DateTime? then) {
    if (then == null) return 'TBD';
    final diff = then.toLocal().difference(DateTime.now());
    if (diff.isNegative) {
      if (diff.inMinutes > -30) return 'now';
      if (diff.inHours > -12) return 'running late';
      return 'no result yet';
    }
    if (diff.inMinutes < 1) return '<1m';
    if (diff.inMinutes < 60) return 'in ${diff.inMinutes}m';
    if (diff.inHours < 24) {
      final m = diff.inMinutes % 60;
      return m == 0 ? 'in ${diff.inHours}h' : 'in ${diff.inHours}h ${m}m';
    }
    return 'in ${diff.inDays}d';
  }

  static bool _sameDay(DateTime a, DateTime b) {
    final al = a.toLocal(), bl = b.toLocal();
    return al.year == bl.year && al.month == bl.month && al.day == bl.day;
  }

  static DateTime? tryParse(dynamic v) {
    if (v is String && v.isNotEmpty) return DateTime.tryParse(v);
    return null;
  }
}
