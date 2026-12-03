import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

import 'ble_profile.dart';
import 'ble_reply_decoder.dart';

class BleCommandException implements Exception {
  const BleCommandException(this.message);

  final String message;
}

/// A single JSON command on the connected Smart Bell's shared RX and TX.
class BleCommandRequest {
  BleCommandRequest(
    this._ble,
    this._deviceId,
    this._command, {
    Map<String, Object> arguments = const {},
    Map<String, Object> Function()? argumentsBuilder,
    bool multipart = false,
    bool Function(Map<String, dynamic>)? replyMatches,
    Duration operationTimeout = const Duration(seconds: 5),
  })  : _arguments = arguments,
        _argumentsBuilder = argumentsBuilder,
        _multipart = multipart,
        _replyMatches = replyMatches,
        _operationTimeout = operationTimeout;

  static const _notificationTimeout = Duration(seconds: 3);
  static const _chunkSize = 20;

  // GATT acknowledges writes before the firmware drains its command queue.
  static const _multipartWriteInterval = Duration(milliseconds: 30);

  final FlutterReactiveBle _ble;
  final String _deviceId;
  final String _command;
  final Map<String, Object> _arguments;
  final Map<String, Object> Function()? _argumentsBuilder;
  final bool _multipart;
  final bool Function(Map<String, dynamic>)? _replyMatches;
  final Duration _operationTimeout;
  StreamIterator<List<int>>? _notifications;
  bool _cancelled = false;

  Future<Map<String, dynamic>> send({bool clearMultipart = false}) async {
    final tx = await _resolve(BleProfile.txCharacteristicUuid);
    _checkActive();
    final rx = await _resolve(BleProfile.rxCharacteristicUuid);
    _checkActive();
    var maxWriteBytes = _chunkSize;
    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        final mtu = await _ble
            .requestMtu(deviceId: _deviceId, mtu: 247)
            .timeout(const Duration(seconds: 3));
        if (mtu > 23) maxWriteBytes = mtu - 3;
      } on Exception {
        // The multipart protocol also works at the minimum ATT MTU.
      }
      _checkActive();
    }

    var commandStarted = false;
    final notifications = StreamIterator(
      tx.subscribe().where((_) => commandStarted),
    );
    _notifications = notifications;
    var subscriptionEnded = false;
    // Start listening now, before the baseline read and the command write.
    final first = notifications.moveNext().then((available) {
      subscriptionEnded = !available;
      return available;
    }, onError: (Object error) {
      subscriptionEnded = true;
      return false;
    });
    try {
      await Future<void>.delayed(Duration.zero);
      _checkActive();
      final previous = await tx.read().timeout(_operationTimeout);
      // The Android plugin forwards reads on the notification stream.
      await Future<void>.delayed(Duration.zero);
      _checkActive();
      if (subscriptionEnded) {
        throw const BleCommandException(
            'Could not subscribe to ESP32 replies.');
      }

      if (clearMultipart) {
        await _writeMultipartPart(rx, utf8.encode('@CANCEL'));
        _checkActive();
      }

      // Commands such as SYNC_RTC need values captured at the last possible
      // moment, after discovery and notification subscription are complete.
      final arguments = _argumentsBuilder?.call() ?? _arguments;
      final payload = utf8.encode(jsonEncode({'cmd': _command, ...arguments}));
      if (_multipart || payload.length > maxWriteBytes) {
        await _writeMultipart(rx, payload, () => commandStarted = true);
      } else {
        commandStarted = true;
        await _write(rx, payload);
      }
      _checkActive();

      final timer = Stopwatch()..start();
      Future<bool>? pending = first;
      FormatException? invalidNotification;
      while (true) {
        final remaining = _notificationTimeout - timer.elapsed;
        if (remaining <= Duration.zero) break;
        bool available;
        try {
          available =
              await (pending ?? notifications.moveNext()).timeout(remaining);
        } on TimeoutException {
          break;
        }
        pending = null;
        _checkActive();
        if (!available) {
          throw const BleCommandException(
              'Bluetooth notifications stopped while waiting for SmartBell.');
        }

        final frame = notifications.current;
        if (BleChunkedReply.isControlFrame(frame)) {
          return await _receiveChunkedReply(rx, notifications, frame);
        }
        try {
          final reply = JsonBleReplyDecoder.decode(frame);
          if (_matchesReply(reply)) return reply;
        } on FormatException catch (error) {
          invalidNotification = error;
        }
      }

      // Older firmware stores the complete unframed reply on readable TX.
      final storedReply = await tx.read().timeout(_operationTimeout);
      _checkActive();
      if (listEquals(previous, storedReply)) {
        if (invalidNotification != null) throw invalidNotification;
        throw TimeoutException('No new ESP32 reply was received.');
      }
      final decoded = JsonBleReplyDecoder.decode(storedReply);
      if (!_matchesReply(decoded)) {
        throw TimeoutException('No reply matched the requested command.');
      }
      return decoded;
    } finally {
      await _stopListening();
    }
  }

  Future<Map<String, dynamic>> _receiveChunkedReply(
    Characteristic rx,
    StreamIterator<List<int>> notifications,
    List<int> firstFrame,
  ) async {
    try {
      final transfer = BleChunkedReply(firstFrame);
      final next = utf8.encode('@NEXT');
      while (true) {
        _checkActive();
        await _write(rx, next);
        _checkActive();
        final available =
            await notifications.moveNext().timeout(_notificationTimeout);
        _checkActive();
        if (!available) {
          throw const BleCommandException(
              'Bluetooth notifications stopped during the BLE response.');
        }
        final reply = transfer.addFrame(notifications.current);
        if (reply == null) continue;
        if (!_matchesReply(reply)) {
          throw const BleCommandException(
              'SmartBell returned a BLE response for a different command or ID.');
        }
        if (reply['status'] != 'success' && reply['status'] != 'error') {
          throw const BleCommandException(
              'SmartBell returned an invalid BLE response status.');
        }
        return reply;
      }
    } on FormatException catch (error) {
      throw BleCommandException(error.message);
    } on TimeoutException {
      throw const BleCommandException(
          'Timed out waiting for the next part of the SmartBell BLE response.');
    }
  }

  Future<void> _writeMultipart(
    Characteristic rx,
    List<int> payload,
    void Function() beforeEnd,
  ) async {
    try {
      await _writeMultipartPart(rx, utf8.encode('@BEGIN'));
      for (var start = 0; start < payload.length; start += _chunkSize) {
        final end = start + _chunkSize;
        await _writeMultipartPart(
          rx,
          payload.sublist(start, end < payload.length ? end : payload.length),
        );
      }
      _checkActive();
      beforeEnd();
      await _write(rx, utf8.encode('@END'));
    } catch (error) {
      if (!_cancelled) {
        try {
          // Clear a partial transfer before another command uses this link.
          await _writeMultipartPart(rx, utf8.encode('@CANCEL'));
        } catch (_) {
          // Preserve the original failure if the link has already dropped.
        }
      }
      if (error is TimeoutException && !_cancelled) {
        throw const BleCommandException(
          'Bluetooth timed out while sending the command.',
        );
      }
      rethrow;
    }
  }

  Future<void> _writeMultipartPart(Characteristic rx, List<int> bytes) async {
    _checkActive();
    await _write(rx, bytes);
    await Future<void>.delayed(_multipartWriteInterval);
  }

  Future<void> _write(Characteristic rx, List<int> bytes) =>
      rx.write(bytes, withResponse: true).timeout(_operationTimeout);

  void cancel() {
    _cancelled = true;
    unawaited(_stopListening());
  }

  bool _matchesReply(Map<String, dynamic> reply) =>
      reply['cmd'] == _command && (_replyMatches?.call(reply) ?? true);

  Future<Characteristic> _resolve(Uuid id) => _ble
      .resolveSingle(QualifiedCharacteristic(
        deviceId: _deviceId,
        serviceId: BleProfile.serviceUuid,
        characteristicId: id,
      ))
      .timeout(_operationTimeout);

  void _checkActive() {
    if (_cancelled) {
      throw const BleCommandException('The ESP32 disconnected.');
    }
  }

  Future<void> _stopListening() async {
    final notifications = _notifications;
    _notifications = null;
    try {
      await notifications?.cancel();
    } on Exception {
      // The native subscription may already be closed after disconnection.
    }
  }
}
