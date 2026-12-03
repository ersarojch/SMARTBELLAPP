import 'bell_schedule.dart';
import 'bell_closure.dart';

class BellOccurrence {
  const BellOccurrence(this.schedule, this.ringsAt);

  final BellSchedule schedule;
  final DateTime ringsAt;
}

class BellTimeline {
  const BellTimeline._(this.today, this.next);

  final List<BellOccurrence> today;
  final List<BellOccurrence> next;

  /// [now] uses UTC to represent the DS3231's timezone-free calendar fields.
  factory BellTimeline.calculate(
    DateTime now,
    Iterable<BellSchedule> schedules, {
    Iterable<BellClosure> closures = const [],
  }) {
    final date = DateTime.utc(now.year, now.month, now.day);
    final today = <BellOccurrence>[];
    final upcoming = <BellOccurrence>[];
    final enabledClosures = closures.where((item) => item.enabled).toList();
    const oneDay = Duration(days: 1);

    DateTime firstOpenDay(DateTime day) {
      while (true) {
        var open = day;
        for (final closure in enabledClosures) {
          if (!closure.covers(day)) continue;
          final end =
              closure.type == ClosureType.vacation ? closure.endDate : day;
          final after = end.add(oneDay);
          if (after.isAfter(open)) open = after;
        }
        if (open == day) return day;
        day = open;
      }
    }

    final todayIsOpen = firstOpenDay(date) == date;

    for (final schedule in schedules) {
      if (!schedule.enabled) continue;
      if (schedule.type == BellScheduleType.weekly) {
        if (schedule.days.isEmpty) continue;
        final current = _atDate(schedule, date);
        if (todayIsOpen && schedule.days.contains(date.weekday % 7)) {
          today.add(current);
        }
        var start = firstOpenDay(
            current.ringsAt.isBefore(now) ? date.add(oneDay) : date);
        while (true) {
          final offset = schedule.days
              .map((weekday) => (weekday - start.weekday) % 7)
              .reduce((a, b) => a < b ? a : b);
          final day = start.add(Duration(days: offset));
          start = firstOpenDay(day);
          if (start != day) continue;
          upcoming.add(_atDate(schedule, day));
          break;
        }
      } else {
        for (final day in schedule.dates) {
          final normalized = planDay(day);
          if (firstOpenDay(normalized) != normalized) continue;
          final occurrence = _atDate(schedule, day);
          if (day.year == date.year &&
              day.month == date.month &&
              day.day == date.day) {
            today.add(occurrence);
          }
          if (!occurrence.ringsAt.isBefore(now)) upcoming.add(occurrence);
        }
      }
    }

    today.sort(_compare);
    upcoming.sort(_compare);
    return BellTimeline._(
      today,
      upcoming.isEmpty
          ? const []
          : upcoming
              .takeWhile((bell) => bell.ringsAt == upcoming.first.ringsAt)
              .toList(),
    );
  }

  static BellOccurrence _atDate(BellSchedule schedule, DateTime date) =>
      BellOccurrence(
        schedule,
        DateTime.utc(
            date.year, date.month, date.day, schedule.hour, schedule.minute),
      );

  static int _compare(BellOccurrence a, BellOccurrence b) {
    final timeOrder = a.ringsAt.compareTo(b.ringsAt);
    return timeOrder == 0 ? a.schedule.id.compareTo(b.schedule.id) : timeOrder;
  }

  static String formatCountdown(Duration remaining) {
    final seconds = remaining.isNegative
        ? 0
        : (remaining.inMicroseconds + 999999) ~/ 1000000;
    String twoDigits(int value) => value.toString().padLeft(2, '0');
    return '${twoDigits(seconds ~/ 3600)}:${twoDigits((seconds ~/ 60) % 60)}:${twoDigits(seconds % 60)}';
  }
}
