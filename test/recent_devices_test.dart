import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_bell_app/ble/ble_controller.dart';
import 'package:smart_bell_app/ble/ble_permission_gateway.dart';
import 'package:smart_bell_app/ble/ble_profile.dart';
import 'package:smart_bell_app/ble/recent_device_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('preferences restore up to five devices by ID and connection date',
      () async {
    SharedPreferences.setMockInitialValues({});
    final devices = [
      for (var index = 1; index <= 6; index++) _saved('bell-$index', index),
      _saved('bell-6', 1),
    ];
    await const PreferencesRecentDeviceStore().save(devices);

    final controller = BleController(autoSyncRtc: false);
    addTearDown(controller.dispose);
    await controller.loadRecentDevices();
    expect(
      controller.recentDevices.map((device) => device.id),
      ['bell-6', 'bell-5', 'bell-4', 'bell-3', 'bell-2'],
    );
    expect(controller.recentDevices.first.name, 'Bell bell-6');
    expect(controller.recentDevices.first.lastConnectedAt,
        DateTime.utc(2026, 11, 6));

    await controller.forgetRecentDevice('bell-6');
    final restored = await const PreferencesRecentDeviceStore().load();
    expect(restored.map((device) => device.id),
        ['bell-5', 'bell-4', 'bell-3', 'bell-2']);
  });

  testWidgets('gives the most recent matching ID priority during startup scan',
      (tester) async {
    final ble = _ReconnectBle();
    final store = _MemoryStore([_saved('older', 1), _saved('newer', 2)]);
    final controller = _controller(ble, store);
    try {
      await controller.loadRecentDevices();
      expect(controller.recentDevices.map((device) => device.id),
          ['newer', 'older']);
      await controller.startScan();
      ble.advertise(_device('lookalike'));
      ble.advertise(_device('older'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(ble.attempts, isEmpty);
      expect(controller.discoveredDevice('older'), isNotNull);

      // The stored ID remains usable when a scan omits the advertised name.
      ble.advertise(_device('newer', name: '', advertisesService: false));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(
        ble.attempts,
        ['newer'],
        reason: '${controller.status} / scan active ${ble.isScanning}',
      );
      expect(controller.isAutoConnecting, isTrue);
      expect(controller.selectedDeviceName, 'Bell newer');
      expect(ble.isScanning, isFalse);
      await controller.startScan();
      expect(ble.scanStarts, 1);

      ble.emit(DeviceConnectionState.connected);
      await _drainGatt(tester);
      expect(controller.isDeviceReady, isTrue, reason: controller.errorMessage);
      expect(store.devices.first.id, 'newer');
      expect(
          store.devices.first.lastConnectedAt, DateTime.utc(2026, 11, 25, 12));
      expect(store.devices.first.name, 'Bell newer');
    } finally {
      controller.dispose();
    }
  });

  testWidgets(
      'manual disconnect suppresses auto-connect and permits manual selection',
      (tester) async {
    final ble = _ReconnectBle();
    final controller = _controller(ble, _MemoryStore([]));
    try {
      await controller.connect(_device('first'));
      ble.emit(DeviceConnectionState.connected);
      await _drainGatt(tester);
      expect(controller.recentDevices.single.id, 'first');
      await controller.disconnect();

      await controller.startScan();
      ble.advertise(_device('first'));
      ble.advertise(
          _device('sensor', name: 'Headphones', advertisesService: false));
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      expect(ble.attempts, ['first']);
      expect(controller.canConnectDevice(controller.discoveredDevice('first')!),
          isTrue);
      await controller.connect(controller.discoveredDevice('sensor')!);
      expect(ble.attempts, ['first']);
      await controller.connect(controller.discoveredDevice('first')!);
      expect(ble.attempts, ['first', 'first']);
      expect(controller.isAutoConnecting, isFalse);
    } finally {
      controller.dispose();
    }
  });

  testWidgets('unexpected disconnect uses bounded increasing retry delays',
      (tester) async {
    final ble = _ReconnectBle();
    final controller = _controller(ble, _MemoryStore([]));
    try {
      await controller.connect(_device('saved'));
      ble.emit(DeviceConnectionState.connected);
      await _drainGatt(tester);

      for (final seconds in [2, 4, 8]) {
        final previousAttempts = ble.attempts.length;
        ble.emit(DeviceConnectionState.disconnected);
        await tester.pump();
        expect(controller.isWaitingToReconnect, isTrue);
        await controller.startScan();
        ble.advertise(_device('saved'));
        await tester.pump();

        await tester.pump(Duration(seconds: seconds, milliseconds: -1));
        expect(ble.attempts, hasLength(previousAttempts));
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(ble.attempts, hasLength(previousAttempts + 1));
      }

      ble.emit(DeviceConnectionState.disconnected);
      await tester.pump();
      await controller.startScan();
      ble.advertise(_device('saved'));
      await tester.pump(const Duration(seconds: 12));
      expect(controller.isWaitingToReconnect, isFalse);
      expect(ble.attempts, ['saved', 'saved', 'saved', 'saved']);
    } finally {
      controller.dispose();
    }
  });

  testWidgets('pauses automatic discovery and ignores a forgotten candidate',
      (tester) async {
    final ble = _ReconnectBle();
    final controller = _controller(ble, _MemoryStore([_saved('old', 1)]));
    try {
      await controller.loadRecentDevices();
      await controller.startScan();
      ble.advertise(_device('old'));
      await tester.pump();
      controller.setForegroundActive(false);
      await controller.stopScan();
      await tester.pump(const Duration(seconds: 18));
      expect(ble.attempts, isEmpty);
      expect(ble.scanStarts, 1);

      controller.setForegroundActive(true);
      await controller.startScan();
      ble.advertise(_device('old'));
      await tester.pump();
      await controller.forgetRecentDevice('old');
      await tester.pump(const Duration(seconds: 3));
      expect(ble.attempts, isEmpty);
      expect(controller.recentDevices, isEmpty);
    } finally {
      controller.dispose();
    }
  });

  testWidgets('holds reconnection after a PIN change until the user connects',
      (tester) async {
    final ble = _ReconnectBle();
    final controller = _controller(ble, _MemoryStore([]));
    try {
      await controller.connect(_device('saved'));
      ble.emit(DeviceConnectionState.connected);
      await _drainGatt(tester);
      expect(controller.isDeviceReady, isTrue);

      final change = controller.changePairingPin('002345', '006789');
      await _drainGatt(tester);
      await change;
      expect(controller.isDeviceReady, isFalse);
      expect(controller.isPinRestarting, isTrue);
      ble.emit(DeviceConnectionState.disconnected);
      await tester.pump();
      expect(controller.canStartScan, isFalse);

      await tester.pump(const Duration(seconds: 8));
      expect(controller.isPinRestarting, isFalse);
      expect(controller.needsPinReconnect, isTrue);
      await controller.startScan();
      ble.advertise(_device('saved'));
      await tester.pump(const Duration(seconds: 4));
      expect(ble.attempts, ['saved']);

      await controller.connect(_device('saved'));
      ble.emit(DeviceConnectionState.connected);
      await _drainGatt(tester);
      expect(ble.attempts, ['saved', 'saved']);
      expect(controller.isDeviceReady, isTrue);
      expect(controller.needsPinReconnect, isFalse);

      ble.emit(DeviceConnectionState.disconnected);
      await tester.pump();
      expect(controller.isWaitingToReconnect, isTrue);
    } finally {
      controller.dispose();
    }
  });
}

Future<void> _drainGatt(WidgetTester tester) async {
  // Advance fake time through the command channel's event-queue yields.
  for (var step = 0; step < 5; step++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

BleController _controller(_ReconnectBle ble, RecentDeviceStore store) =>
    BleController(
      ble: ble,
      permissionGateway: _AllowedPermissions(),
      recentDeviceStore: store,
      autoSyncRtc: false,
      now: () => DateTime.utc(2026, 11, 25, 12),
    );

RecentDevice _saved(String id, int day) => RecentDevice(
      id: id,
      name: 'Bell $id',
      lastConnectedAt: DateTime.utc(2026, 11, day),
    );

DiscoveredDevice _device(
  String id, {
  String name = BleProfile.deviceName,
  bool advertisesService = true,
}) =>
    DiscoveredDevice(
      id: id,
      name: name,
      serviceData: const {},
      manufacturerData: Uint8List(0),
      rssi: -45,
      serviceUuids: advertisesService ? [BleProfile.serviceUuid] : const [],
    );

class _AllowedPermissions implements BlePermissionGateway {
  @override
  Future<bool> requestPermissions() async => true;
}

class _MemoryStore implements RecentDeviceStore {
  _MemoryStore(this.devices);
  List<RecentDevice> devices;

  @override
  Future<List<RecentDevice>> load() async => devices;

  @override
  Future<void> save(List<RecentDevice> devices) async {
    this.devices = devices;
  }
}

class _ReconnectBle implements FlutterReactiveBle {
  final _scans = <StreamController<DiscoveredDevice>>[];
  final _connections = <StreamController<ConnectionStateUpdate>>[];
  final attempts = <String>[];
  int scanStarts = 0;
  final _characteristic = _VerifiedCharacteristic();

  bool get isScanning => _scans.isNotEmpty && _scans.last.hasListener;

  @override
  BleStatus get status => BleStatus.ready;

  @override
  Stream<BleStatus> get statusStream => const Stream.empty();

  @override
  Stream<DiscoveredDevice> scanForDevices({
    required List<Uuid> withServices,
    ScanMode scanMode = ScanMode.balanced,
    bool requireLocationServicesEnabled = true,
  }) {
    scanStarts++;
    final scan = StreamController<DiscoveredDevice>(
      sync: true,
      onCancel: () async {},
    );
    _scans.add(scan);
    return scan.stream;
  }

  void advertise(DiscoveredDevice device) => _scans.last.add(device);

  @override
  Stream<ConnectionStateUpdate> connectToDevice({
    required String id,
    Map<Uuid, List<Uuid>>? servicesWithCharacteristicsToDiscover,
    Duration? connectionTimeout,
  }) {
    attempts.add(id);
    final connection = StreamController<ConnectionStateUpdate>(
      sync: true,
      onCancel: () async {},
    );
    _connections.add(connection);
    return connection.stream;
  }

  void emit(DeviceConnectionState state) {
    _connections.last.add(ConnectionStateUpdate(
      deviceId: attempts.last,
      connectionState: state,
      failure: null,
    ));
  }

  @override
  Future<Characteristic> resolveSingle(
          QualifiedCharacteristic characteristic) async =>
      _characteristic;

  @override
  Future<int> requestMtu({required String deviceId, required int mtu}) async =>
      mtu;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _VerifiedCharacteristic implements Characteristic {
  StreamController<List<int>>? _notifications;

  @override
  bool get isReadable => true;

  @override
  bool get isNotifiable => true;

  @override
  bool get isWritableWithResponse => true;

  @override
  Future<List<int>> read() async => [0];

  @override
  Stream<List<int>> subscribe() {
    final notifications = StreamController<List<int>>(
      sync: true,
      onCancel: () async => _notifications = null,
    );
    _notifications = notifications;
    return notifications.stream;
  }

  @override
  Future<void> write(List<int> value, {bool withResponse = true}) async {
    final text = utf8.decode(value);
    final reply = switch (text) {
      '{"cmd":"GET_SECURITY_STATUS"}' =>
        '{"status":"success","cmd":"GET_SECURITY_STATUS","pin_change_required":false}',
      _ when text.startsWith('{"cmd":"CHANGE_PIN",') =>
        '{"status":"success","cmd":"CHANGE_PIN"}',
      _ => throw StateError('Unexpected BLE security command.'),
    };
    _notifications!.add(utf8.encode(reply));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
