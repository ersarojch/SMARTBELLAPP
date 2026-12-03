enum BellScheduleType { weekly, dates }

class BellSchedule {
  const BellSchedule({
    required this.id,
    required this.name,
    required this.type,
    required this.hour,
    required this.minute,
    required this.durationMilliseconds,
    required this.enabled,
    this.profileId,
    this.days = const {},
    this.dates = const {},
  });

  static const maxNameLength = 24;
  static const maxSchedules = 20;
  static const maxDates = 10;
  static const maxId = 2147483647; // ESP32 signed int
  static const firstDateYear = 2000;
  static const lastDateYear = 2099;

  final int id;
  final String name;
  final BellScheduleType type;
  final Set<int> days;
  final Set<DateTime> dates;
  final int hour;
  final int minute;
  final int durationMilliseconds;
  final bool enabled;
  final int? profileId;

  factory BellSchedule.fromJson(Object? value) {
    if (value is! Map<String, dynamic>) {
      throw const FormatException('Expected a bell schedule.');
    }
    final id = value['id'];
    final name = value['name'];
    final time = value['time'];
    final duration = value['duration'];
    final enabled = value['enabled'];
    final profile = value['profile_id'];
    final clock = time is String
        ? RegExp(r'^([01]\d|2[0-3]):([0-5]\d)$').firstMatch(time)
        : null;
    if (id is! int ||
        id < 1 ||
        id > maxId ||
        name is! String ||
        name.isEmpty ||
        name.length > maxNameLength ||
        clock == null ||
        duration is! int ||
        duration < 1000 ||
        duration > 60000 ||
        enabled is! bool ||
        (profile != null &&
            (profile is! int || profile < 1 || profile > maxId))) {
      throw const FormatException('Invalid bell schedule fields.');
    }

    final type = switch (value['type']) {
      'WEEKLY' => BellScheduleType.weekly,
      'DATES' => BellScheduleType.dates,
      _ => throw const FormatException('Invalid bell schedule type.'),
    };
    final days = <int>{};
    final dates = <DateTime>{};
    if (type == BellScheduleType.weekly) {
      final entries = value['days'];
      if (entries is! List || entries.isEmpty || entries.length > 7) {
        throw const FormatException('Invalid weekdays.');
      }
      for (final day in entries) {
        if (day is! int || day < 0 || day > 6 || !days.add(day)) {
          throw const FormatException('Invalid weekday.');
        }
      }
    } else {
      final entries = value['dates'];
      if (entries is! List || entries.isEmpty || entries.length > maxDates) {
        throw const FormatException('Invalid schedule dates.');
      }
      for (final entry in entries) {
        final date = entry is String ? DateTime.tryParse(entry) : null;
        if (date == null ||
            date.year < firstDateYear ||
            date.year > lastDateYear ||
            formatDate(date) != entry ||
            !dates.add(date)) {
          throw const FormatException('Invalid schedule date.');
        }
      }
    }
    return BellSchedule(
      id: id,
      name: name,
      type: type,
      hour: int.parse(clock.group(1)!),
      minute: int.parse(clock.group(2)!),
      durationMilliseconds: duration,
      enabled: enabled,
      profileId: profile as int?,
      days: Set.unmodifiable(days),
      dates: Set.unmodifiable(dates),
    );
  }

  BellSchedule copyWith({int? id, int? profileId}) => BellSchedule(
        id: id ?? this.id,
        name: name,
        type: type,
        hour: hour,
        minute: minute,
        durationMilliseconds: durationMilliseconds,
        enabled: enabled,
        profileId: profileId ?? this.profileId,
        days: days,
        dates: dates,
      );

  Map<String, Object> toCommandArguments() => {
        'id': id,
        if (profileId != null) 'profile_id': profileId!,
        'name': name,
        'type': type == BellScheduleType.weekly ? 'WEEKLY' : 'DATES',
        if (type == BellScheduleType.weekly)
          'days': days.toList()..sort()
        else
          'dates': dates.map(formatDate).toList()..sort(),
        'time': formatTime(hour, minute),
        'duration': durationMilliseconds,
        'enabled': enabled,
      };

  String get durationSecondsText => durationMilliseconds % 1000 == 0
      ? (durationMilliseconds ~/ 1000).toString()
      : (durationMilliseconds / 1000).toString();

  static int? parseDurationSeconds(String text) {
    final match =
        RegExp(r'^(\d{1,2})(?:\.(\d{1,3}))?$').firstMatch(text.trim());
    if (match == null) return null;
    final seconds = int.parse(match.group(1)!);
    final milliseconds = int.parse((match.group(2) ?? '').padRight(3, '0'));
    final duration = seconds * 1000 + milliseconds;
    return duration >= 1000 && duration <= 60000 ? duration : null;
  }

  static String formatDate(DateTime date) =>
      '${date.year}-${_twoDigits(date.month)}-${_twoDigits(date.day)}';

  static String formatTime(int hour, int minute) =>
      '${_twoDigits(hour)}:${_twoDigits(minute)}';

  static String _twoDigits(int value) => value.toString().padLeft(2, '0');
}
