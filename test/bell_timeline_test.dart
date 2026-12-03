import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bell_app/schedules/bell_schedule.dart';
import 'package:smart_bell_app/schedules/bell_timeline.dart';
import 'package:smart_bell_app/schedules/bell_closure.dart';

void main() {
  test('uses Sunday zero and keeps enabled bells sorted, including ties', () {
    final sunday = DateTime.utc(2026, 11, 29);
    final timeline = BellTimeline.calculate(
      sunday.add(const Duration(hours: 9, minutes: 30)),
      [
        _schedule(3, 10, dates: {sunday}),
        _schedule(4, 9, days: {0}),
        _schedule(2, 10, days: {0, 3}),
        _schedule(1, 10, days: {0}, enabled: false),
        _schedule(5, 10, days: {1}),
      ],
    );
    expect(timeline.today.map((bell) => bell.schedule.id), [4, 2, 3]);
    expect(timeline.next.map((bell) => bell.schedule.id), [2, 3]);
    expect(timeline.next.first.ringsAt, DateTime.utc(2026, 11, 29, 10));
  });

  test('finds the same weekday next week and dates beyond the weekly search',
      () {
    final sunday = DateTime.utc(2026, 11, 29, 23, 59);
    final weekly = _schedule(1, 10, days: {0});
    final exam = _schedule(2, 7, dates: {DateTime(2026, 12, 20)});
    final earlierExam = _schedule(3, 7, dates: {DateTime(2026, 12, 1)});

    expect(
      BellTimeline.calculate(sunday, [weekly, exam]).next.single.ringsAt,
      DateTime.utc(2026, 12, 6, 10),
    );
    expect(
      BellTimeline.calculate(sunday, [weekly, exam, earlierExam])
          .next
          .single
          .schedule
          .id,
      3,
    );
    expect(
      BellTimeline.calculate(sunday, [exam]).next.single.ringsAt,
      DateTime.utc(2026, 12, 20, 7),
    );
  });

  test('changes Today using the RTC date rollover and skips past one-off dates',
      () {
    final monday = _schedule(1, 0, dates: {DateTime(2026, 11, 30)});
    final before = BellTimeline.calculate(
        DateTime.utc(2026, 11, 29, 23, 59, 59), [monday]);
    final after =
        BellTimeline.calculate(DateTime.utc(2026, 11, 30, 0, 0, 1), [monday]);
    expect(before.today, isEmpty);
    expect(before.next.single.ringsAt, DateTime.utc(2026, 11, 30));
    expect(after.today.single.schedule.id, 1);
    expect(after.next, isEmpty);
  });

  test('formats countdown seconds and total hours across several days', () {
    expect(BellTimeline.formatCountdown(const Duration(milliseconds: 250)),
        '00:00:01');
    expect(BellTimeline.formatCountdown(Duration.zero), '00:00:00');
    expect(
      BellTimeline.formatCountdown(
          const Duration(days: 2, hours: 1, minutes: 2, seconds: 3)),
      '49:02:03',
    );
  });

  test('skips inclusive, overlapping closures for weekly and specific bells',
      () {
    final lastVacationDay = DateTime.utc(2026, 12, 27);
    final timeline = BellTimeline.calculate(lastVacationDay, [
      _schedule(1, 9, days: {0, 1}),
      _schedule(2, 8, dates: {lastVacationDay, DateTime.utc(2026, 12, 28)}),
      _schedule(3, 10, dates: {DateTime.utc(2026, 12, 29)}),
    ], closures: [
      BellClosure.vacation(
          id: 1,
          name: 'Winter break',
          startDate: DateTime.utc(2026, 12, 20),
          endDate: lastVacationDay),
      BellClosure.holiday(
          id: 2,
          name: 'Public holiday',
          dates: [lastVacationDay, DateTime.utc(2026, 12, 28)]),
      BellClosure.holiday(
          id: 3,
          name: 'Cancelled holiday',
          dates: [DateTime.utc(2026, 12, 29)],
          enabled: false),
    ]);
    expect(timeline.today, isEmpty);
    expect(timeline.next.single.schedule.id, 3);
    expect(timeline.next.single.ringsAt, DateTime.utc(2026, 12, 29, 10));
  });
}

BellSchedule _schedule(
  int id,
  int hour, {
  Set<int> days = const {},
  Set<DateTime> dates = const {},
  bool enabled = true,
}) =>
    BellSchedule(
      id: id,
      name: 'Bell $id',
      type: dates.isEmpty ? BellScheduleType.weekly : BellScheduleType.dates,
      hour: hour,
      minute: 0,
      durationMilliseconds: 3000,
      enabled: enabled,
      days: days,
      dates: dates,
    );
