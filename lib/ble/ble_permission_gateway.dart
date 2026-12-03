import 'package:flutter/services.dart';

abstract class BlePermissionGateway {
  Future<bool> requestPermissions();
}

class AndroidBlePermissionGateway implements BlePermissionGateway {
  static const _channel = MethodChannel('smart_bell/ble_permissions');

  @override
  Future<bool> requestPermissions() async {
    final granted = await _channel.invokeMethod<bool>('requestBlePermissions');
    return granted ?? false;
  }
}
