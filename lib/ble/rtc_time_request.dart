import 'dart:convert';

import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

import 'ble_command_request.dart';

class RtcTime {
  const RtcTime._(this.date, this.time, this.wallTime);

  final String date;
  final String time;

  /// RTC calendar fields carried as UTC for timezone-free arithmetic.
  final DateTime wallTime;

  factory RtcTime.fromResponse(List<int> bytes) =>
      RtcTime.fromJson(jsonDecode(utf8.decode(bytes)));

  factory RtcTime.fromJson(Object? response) {
    if (response is! Map<String, dynamic> || response['cmd'] != 'GET_TIME') {
      throw const FormatException('Expected a GET_TIME JSON reply.');
    }
    if (response['rtc_ready'] == false) {
      throw const RtcTimeException('The ESP32 RTC is unavailable.');
    }
    if (response['status'] != 'success' || response['rtc_ready'] != true) {
      throw const FormatException('Expected a successful RTC reply.');
    }

    final timestamp = response['datetime'];
    if (timestamp is! String ||
        !RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}$').hasMatch(timestamp)) {
      throw const FormatException('The RTC date or time is invalid.');
    }
    final wallTime = DateTime.tryParse('${timestamp}Z');
    if (wallTime == null || wallTime.toIso8601String() != '$timestamp.000Z') {
      throw const FormatException('The RTC date or time is invalid.');
    }
    return RtcTime._(
      timestamp.substring(0, 10),
      timestamp.substring(11),
      wallTime,
    );
  }
}

class RtcTimeException implements Exception {
  const RtcTimeException(this.message);

  final String message;
}

/// One GET_TIME exchange on an existing BLE connection.
class RtcTimeRequest {
  RtcTimeRequest(FlutterReactiveBle ble, String deviceId)
      : _request = BleCommandRequest(ble, deviceId, 'GET_TIME');

  final BleCommandRequest _request;

  Future<RtcTime> read() async => RtcTime.fromJson(await _request.send());

  void cancel() => _request.cancel();
}
