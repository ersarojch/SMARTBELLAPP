import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class RecentDevice {
  const RecentDevice({
    required this.id,
    required this.name,
    required this.lastConnectedAt,
  });

  static const limit = 5;

  final String id;
  final String name;
  final DateTime lastConnectedAt;

  static List<RecentDevice> newest(Iterable<RecentDevice> devices) {
    final sorted = devices.toList()
      ..sort((a, b) => b.lastConnectedAt.compareTo(a.lastConnectedAt));
    final seenIds = <String>{};
    return List.unmodifiable(
      sorted.where((device) => seenIds.add(device.id)).take(limit),
    );
  }

  static RecentDevice? decode(String value) {
    try {
      final json = jsonDecode(value);
      if (json is! Map<String, dynamic>) return null;
      final id = json['id'];
      final name = json['name'];
      final timestamp = json['lastConnectedAt'];
      if (id is! String ||
          id.trim().isEmpty ||
          name is! String ||
          name.trim().isEmpty ||
          timestamp is! String) {
        return null;
      }
      final date = DateTime.tryParse(timestamp);
      if (date == null) return null;
      return RecentDevice(id: id, name: name, lastConnectedAt: date.toUtc());
    } on FormatException {
      return null;
    }
  }

  String encode() => jsonEncode({
        'id': id,
        'name': name,
        'lastConnectedAt': lastConnectedAt.toUtc().toIso8601String(),
      });
}

abstract interface class RecentDeviceStore {
  Future<List<RecentDevice>> load();
  Future<void> save(List<RecentDevice> devices);
}

class PreferencesRecentDeviceStore implements RecentDeviceStore {
  const PreferencesRecentDeviceStore();

  static const _key = 'recent_smart_bells_v1';

  @override
  Future<List<RecentDevice>> load() async {
    final preferences = await SharedPreferences.getInstance();
    final records = preferences.getStringList(_key) ?? const [];
    return RecentDevice.newest(
        records.map(RecentDevice.decode).whereType<RecentDevice>());
  }

  @override
  Future<void> save(List<RecentDevice> devices) async {
    final preferences = await SharedPreferences.getInstance();
    final saved = await preferences.setStringList(
      _key,
      devices.map((device) => device.encode()).toList(),
    );
    if (!saved) throw StateError('Recent device history could not be saved.');
  }
}
