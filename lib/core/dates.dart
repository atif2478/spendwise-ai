import 'package:intl/intl.dart';

/// Dates are stored as local ISO text (`2026-03-05T14:30`). It sorts correctly,
/// groups by day or month with a plain substring, and never shifts to another
/// day when the user changes time zone.
String toStamp(DateTime d) => DateFormat("yyyy-MM-dd'T'HH:mm").format(d);
String toDay(DateTime d) => DateFormat('yyyy-MM-dd').format(d);
DateTime fromStamp(String s) => DateTime.parse(s);

DateTime dayOf(DateTime d) => DateTime(d.year, d.month, d.day);
DateTime addDays(DateTime d, int n) => DateTime(d.year, d.month, d.day + n, d.hour, d.minute);

/// Month arithmetic that clips to the month's end: 31 Jan + 1 month = 28/29 Feb.
DateTime addMonths(DateTime d, int n) {
  final last = DateTime(d.year, d.month + n + 1, 0).day;
  return DateTime(d.year, d.month + n, d.day > last ? last : d.day, d.hour, d.minute);
}

int daysBetween(DateTime a, DateTime b) =>
    DateTime.utc(b.year, b.month, b.day).difference(DateTime.utc(a.year, a.month, a.day)).inDays;

/// A half-open range of whole days: [start] is included, [end] is not.
class Span {
  const Span(this.start, this.end);
  final DateTime start;
  final DateTime end;

  int get days => daysBetween(start, end);
  DateTime get lastDay => addDays(end, -1);
  bool contains(DateTime d) => !d.isBefore(start) && d.isBefore(end);

  /// Days of this span that have already begun, today included.
  int elapsedDays(DateTime now) {
    if (now.isBefore(start)) return 0;
    if (!now.isBefore(end)) return days;
    return daysBetween(start, now) + 1;
  }

  String get label {
    final last = lastDay;
    final f = DateFormat('d MMM yyyy');
    if (days == 1) return f.format(start);
    if (start.day == 1 && end.day == 1) {
      final months = (end.year - start.year) * 12 + end.month - start.month;
      if (months == 1) return DateFormat('MMMM yyyy').format(start);
      if (months == 12 && start.month == 1) return '${start.year}';
      if (months == 3 && start.month % 3 == 1) return 'Q${(start.month + 2) ~/ 3} ${start.year}';
    }
    return '${start.year == last.year ? DateFormat('d MMM').format(start) : f.format(start)} – ${f.format(last)}';
  }

  @override
  bool operator ==(Object other) => other is Span && other.start == start && other.end == end;
  @override
  int get hashCode => Object.hash(start, end);
}

enum PeriodUnit {
  week('Weekly', 'week'),
  month('Monthly', 'month'),
  quarter('Quarterly', 'quarter'),
  year('Yearly', 'year');

  const PeriodUnit(this.label, this.noun);
  final String label;
  final String noun;
}

/// The calendar period containing [day], moved by [offset] periods.
Span periodSpan(PeriodUnit unit, DateTime day, {int offset = 0, int weekStart = DateTime.monday}) {
  switch (unit) {
    case PeriodUnit.week:
      final back = (day.weekday - weekStart + 7) % 7;
      final s = DateTime(day.year, day.month, day.day - back + 7 * offset);
      return Span(s, addDays(s, 7));
    case PeriodUnit.month:
      final s = DateTime(day.year, day.month + offset);
      return Span(s, DateTime(s.year, s.month + 1));
    case PeriodUnit.quarter:
      final s = DateTime(day.year, ((day.month - 1) ~/ 3) * 3 + 1 + offset * 3);
      return Span(s, DateTime(s.year, s.month + 3));
    case PeriodUnit.year:
      return Span(DateTime(day.year + offset), DateTime(day.year + offset + 1));
  }
}

String friendlyDay(DateTime d, DateTime now) {
  final diff = daysBetween(d, now);
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  if (diff == -1) return 'Tomorrow';
  return DateFormat(d.year == now.year ? 'EEE, d MMM' : 'EEE, d MMM yyyy').format(d);
}
