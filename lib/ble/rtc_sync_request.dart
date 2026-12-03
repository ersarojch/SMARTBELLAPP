import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

import 'ble_command_request.dart';

class RtcSyncException implements Exception {
  const RtcSyncException(this.message);

  final String message;
}

String formatRtcDateTime(DateTime value) {
  final local = value.toLocal();
  String twoDigits(int part) => part.toString().padLeft(2, '0');

  return '${local.year.toString().padLeft(4, '0')}-'
      '${twoDigits(local.month)}-${twoDigits(local.day)}T'
      '${twoDigits(local.hour)}:${twoDigits(local.minute)}:'
      '${twoDigits(local.second)}';
}

/// One SYNC_RTC exchange on an existing BLE connection.
class RtcSyncRequest {
  RtcSyncRequest(
    FlutterReactiveBle ble,
    String deviceId, {
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    _request = BleCommandRequest(
      ble,
      deviceId,
      'SYNC_RTC',
      argumentsBuilder: _buildArguments,
    );
  }

  final DateTime Function() _now;
  late final BleCommandRequest _request;
  DateTime? _sentAt;

  Future<DateTime> sync({bool clearMultipart = false}) async {
    final reply = await _request.send(clearMultipart: clearMultipart);
    final sentAt = _sentAt;
    if (sentAt == null) {
      throw const FormatException('The RTC sync command was not sent.');
    }

    final message = reply['message'];
    final detail =
        message is String && message.trim().isNotEmpty ? message.trim() : null;
    switch (reply['status']) {
      case 'success':
        return sentAt;
      case 'error':
        throw RtcSyncException(
          detail ?? 'The ESP32 rejected the RTC synchronization.',
        );
      default:
        throw const FormatException('Invalid RTC sync status.');
    }
  }

  void cancel() => _request.cancel();

  Map<String, Object> _buildArguments() {
    final current = _now().toLocal();
    _sentAt = current;
    return {'datetime': formatRtcDateTime(current)};
  }
}
