import 'bell_closure.dart';
import 'bell_schedule.dart';

class DeviceProfile {
  const DeviceProfile({
    required this.id,
    required this.name,
    this.description = '',
    this.enabled = true,
    this.scheduleCount = 0,
  });

  static const maxCount = 8;
  static const defaultId = 1;
  static const maxNameBytes = 24;
  static const maxDescriptionBytes = 64;

  final int id;
  final String name;
  final String description;
  final bool enabled;
  final int scheduleCount;

  factory DeviceProfile.fromJson(Object? value) {
    if (value
        case {
          'id': final int id,
          'name': final String name,
          'description': final String description,
          'enabled': final bool enabled,
          'schedule_count': final int count,
        }
        when id > 0 &&
            name.isNotEmpty &&
            count >= 0 &&
            count <= BellSchedule.maxSchedules) {
      return DeviceProfile(
        id: id,
        name: name,
        description: description,
        enabled: enabled,
        scheduleCount: count,
      );
    }
    throw const FormatException('Invalid ESP32 profile.');
  }

  Map<String, Object> toFields() => {
        'name': name,
        'description': description,
        'enabled': enabled,
      };
}

class DeviceProfiles {
  DeviceProfiles(
      {required this.activeId, required Iterable<DeviceProfile> items})
      : items = List.unmodifiable(items);

  final int activeId;
  final List<DeviceProfile> items;

  DeviceProfile get active => items.firstWhere((item) => item.id == activeId);
  int get totalSchedules =>
      items.fold(0, (count, item) => count + item.scheduleCount);

  factory DeviceProfiles.fromReply(Map<String, dynamic> reply) {
    final activeId = reply['active_profile_id'];
    final items = _parseList(reply, 'profiles', DeviceProfile.maxCount,
        DeviceProfile.fromJson, (item) => item.id);
    if (activeId is! int ||
        !items.any((item) => item.id == activeId && item.enabled)) {
      throw const FormatException('Invalid active profile.');
    }
    final profiles = DeviceProfiles(activeId: activeId, items: items);
    if (profiles.totalSchedules > BellSchedule.maxSchedules) {
      throw const FormatException(
          'Invalid schedule count across ESP32 profiles.');
    }
    return profiles;
  }
}

abstract final class DeviceClosures {
  static const maxCount = 20;
  static const maxHolidayDates = 10;

  static List<BellClosure> fromReply(Map<String, dynamic> reply) =>
      _parseList(reply, 'holidays', maxCount, _fromJson, (item) => item.id);

  static BellClosure _fromJson(Object? value) {
    if (value
        case {
          'id': final int id,
          'name': final String name,
          'enabled': final bool enabled,
          'type': final String type,
        } when id > 0 && id <= BellSchedule.maxId) {
      switch (type) {
        case 'HOLIDAY':
          final dates = value['dates'];
          if (dates is! List || dates.length > maxHolidayDates) {
            throw const FormatException('Invalid number of holiday dates.');
          }
          return BellClosure.holiday(
            id: id,
            name: name,
            enabled: enabled,
            dates: dates.map(_readDate),
          );
        case 'VACATION':
          return BellClosure.vacation(
            id: id,
            name: name,
            enabled: enabled,
            startDate: _readDate(value['start_date']),
            endDate: _readDate(value['end_date']),
          );
      }
    }
    throw const FormatException('Invalid ESP32 holiday.');
  }

  static DateTime _readDate(Object? value) {
    final date = value is String ? DateTime.tryParse(value) : null;
    if (date == null ||
        date.year < BellSchedule.firstDateYear ||
        date.year > BellSchedule.lastDateYear ||
        BellSchedule.formatDate(date) != value) {
      throw const FormatException('Invalid ESP32 holiday date.');
    }
    return planDay(date);
  }

  static Map<String, Object> fields(BellClosure item) => {
        'name': item.name,
        'type': item.type == ClosureType.holiday ? 'HOLIDAY' : 'VACATION',
        'enabled': item.enabled,
        if (item.type == ClosureType.holiday)
          'dates': item.dates.map(BellSchedule.formatDate).toList()
        else ...{
          'start_date': BellSchedule.formatDate(item.startDate),
          'end_date': BellSchedule.formatDate(item.endDate),
        },
      };
}

List<T> _parseList<T>(
  Map<String, dynamic> reply,
  String key,
  int limit,
  T Function(Object?) decode,
  int Function(T) idOf,
) {
  final data = reply[key];
  if (data is! List || reply['count'] != data.length || data.length > limit) {
    throw FormatException('Incomplete or invalid ESP32 $key list.');
  }
  final items = data.map(decode).toList();
  if (items.map(idOf).toSet().length != items.length) {
    throw FormatException('Duplicate IDs in ESP32 $key list.');
  }
  return List.unmodifiable(items);
}

int nextDeviceId(Iterable<int> ids, {int first = 1}) {
  final used = ids.toSet();
  var id = first;
  while (used.contains(id)) {
    id++;
  }
  return id;
}
