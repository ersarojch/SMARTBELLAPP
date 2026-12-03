import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

abstract final class BleProfile {
  static const deviceName = 'SmartBell-01';

  static final serviceUuid = Uuid.parse('28a5d000-7caa-4c1f-9227-7a4e09bd0001');
  static final statusCharacteristicUuid =
      Uuid.parse('28a5d000-7caa-4c1f-9227-7a4e09bd0002');
  static final rxCharacteristicUuid =
      Uuid.parse('28a5d000-7caa-4c1f-9227-7a4e09bd0003');
  static final txCharacteristicUuid =
      Uuid.parse('28a5d000-7caa-4c1f-9227-7a4e09bd0004');

  static bool isSmartBell(DiscoveredDevice device) =>
      device.name.trim() == deviceName ||
      device.serviceUuids.contains(serviceUuid);
}
