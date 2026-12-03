enum ClosureType { holiday, vacation }

/// The dates are calendar days carried as UTC midnight without conversion.
DateTime planDay(DateTime value) =>
    DateTime.utc(value.year, value.month, value.day);

class BellClosure {
  BellClosure._({
    required this.id,
    required this.name,
    required this.type,
    required this.enabled,
    required this.dates,
    required this.startDate,
    required this.endDate,
  });

  factory BellClosure.holiday({
    required int id,
    required String name,
    required Iterable<DateTime> dates,
    bool enabled = true,
  }) {
    final days = dates.map(planDay).toSet().toList()..sort();
    if (days.isEmpty) {
      throw const FormatException('Choose at least one holiday date.');
    }
    return BellClosure._(
      id: id,
      name: name,
      type: ClosureType.holiday,
      enabled: enabled,
      dates: List.unmodifiable(days),
      startDate: days.first,
      endDate: days.last,
    );
  }

  factory BellClosure.vacation({
    required int id,
    required String name,
    required DateTime startDate,
    required DateTime endDate,
    bool enabled = true,
  }) {
    final start = planDay(startDate);
    final end = planDay(endDate);
    if (end.isBefore(start)) {
      throw const FormatException(
          'The end date must be on or after the start date.');
    }
    return BellClosure._(
      id: id,
      name: name,
      type: ClosureType.vacation,
      enabled: enabled,
      dates: const [],
      startDate: start,
      endDate: end,
    );
  }

  final int id;
  final String name;
  final ClosureType type;
  final bool enabled;
  final List<DateTime> dates;
  final DateTime startDate;
  final DateTime endDate;

  bool covers(DateTime date) {
    final day = planDay(date);
    return type == ClosureType.holiday
        ? dates.contains(day)
        : !day.isBefore(startDate) && !day.isAfter(endDate);
  }

  DateTime? nextDayOnOrAfter(DateTime date) {
    if (!enabled) return null;
    final day = planDay(date);
    if (type == ClosureType.holiday) {
      for (final candidate in dates) {
        if (!candidate.isBefore(day)) return candidate;
      }
      return null;
    }
    if (day.isAfter(endDate)) return null;
    return day.isBefore(startDate) ? startDate : day;
  }
}
