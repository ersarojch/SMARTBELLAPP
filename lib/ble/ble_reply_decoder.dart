import 'dart:convert';
import 'dart:typed_data';

abstract final class JsonBleReplyDecoder {
  static Map<String, dynamic> decode(List<int> bytes) {
    final reply = jsonDecode(utf8.decode(bytes));
    if (reply is! Map<String, dynamic> || reply['cmd'] is! String) {
      throw const FormatException('Expected an ESP32 JSON command reply.');
    }
    return reply;
  }
}

/// Accumulates one firmware response, treating each DATA payload as raw bytes.
class BleChunkedReply {
  BleChunkedReply(List<int> firstFrame)
      : _expectedBytes = _parseStart(firstFrame);

  static const _maxResponseBytes = 12000; // MAX_BLE_RESPONSE in firmware
  static const _start = '@START:';
  static const _data = '@DATA:';
  static const _done = '@DONE';
  static const _error = '@ERROR:';
  static const _colon = 0x3a;

  final int _expectedBytes;
  final _buffer = BytesBuilder();
  int _expectedSequence = 1;

  static bool isControlFrame(List<int> bytes) =>
      bytes.isNotEmpty && bytes.first == 0x40;

  Map<String, dynamic>? addFrame(List<int> frame) {
    _checkDeviceError(frame);
    if (frame.length == _done.length && _hasPrefix(frame, _done)) {
      if (_buffer.length != _expectedBytes) {
        throw FormatException(
          'Incomplete BLE response: received ${_buffer.length} of '
          '$_expectedBytes bytes.',
        );
      }
      try {
        return JsonBleReplyDecoder.decode(_buffer.takeBytes());
      } on FormatException {
        throw const FormatException(
            'SmartBell sent invalid JSON in the BLE response.');
      }
    }
    if (!_hasPrefix(frame, _data)) {
      throw const FormatException(
          'Expected a BLE data chunk or @DONE from SmartBell.');
    }

    final separator = frame.indexOf(_colon, _data.length);
    final sequence =
        separator < 0 ? null : _decimal(frame, _data.length, separator);
    if (sequence == null) {
      throw const FormatException(
          'A BLE data chunk is missing its sequence number.');
    }
    if (sequence != _expectedSequence) {
      throw FormatException(
        'Wrong BLE chunk sequence: expected $_expectedSequence, got $sequence.',
      );
    }
    final payloadStart = separator + 1;
    final length = frame.length - payloadStart;
    if (length == 0) {
      throw const FormatException('SmartBell sent an empty BLE data chunk.');
    }
    if (_buffer.length + length > _expectedBytes) {
      throw const FormatException(
          'BLE response exceeded its announced byte count.');
    }
    _buffer.add(frame.sublist(payloadStart));
    _expectedSequence++;
    return null;
  }

  static int _parseStart(List<int> frame) {
    _checkDeviceError(frame);
    if (!_hasPrefix(frame, _start)) {
      throw const FormatException(
          'Expected @START before the BLE data chunks.');
    }
    final size = _decimal(frame, _start.length, frame.length);
    if (size == null || size < 1 || size > _maxResponseBytes) {
      throw const FormatException(
          'SmartBell announced an invalid BLE response size.');
    }
    return size;
  }

  static void _checkDeviceError(List<int> frame) {
    if (_hasPrefix(frame, _error)) {
      final details = utf8
          .decode(frame.sublist(_error.length), allowMalformed: true)
          .trim();
      throw FormatException(
        details.isEmpty
            ? 'SmartBell reported a BLE transfer error.'
            : 'SmartBell BLE error: $details.',
      );
    }
  }

  static int? _decimal(List<int> bytes, int start, int end) {
    if (start == end) return null;
    for (var index = start; index < end; index++) {
      if (bytes[index] < 0x30 || bytes[index] > 0x39) return null;
    }
    return int.tryParse(String.fromCharCodes(bytes, start, end));
  }

  static bool _hasPrefix(List<int> bytes, String prefix) {
    if (bytes.length < prefix.length) return false;
    for (var index = 0; index < prefix.length; index++) {
      if (bytes[index] != prefix.codeUnitAt(index)) return false;
    }
    return true;
  }
}
