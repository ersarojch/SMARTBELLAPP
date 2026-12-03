import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

import '../schedules/bell_closure.dart';
import '../schedules/bell_schedule.dart';
import '../schedules/device_bell_plan.dart';
import 'ble_command_request.dart';
import 'ble_permission_gateway.dart';
import 'ble_profile.dart';
import 'pairing_pin.dart';
import 'recent_device_store.dart';
import 'rtc_sync_request.dart';
import 'rtc_time_request.dart';

enum BleConnectionStatus {
  disconnected,
  scanning,
  connecting,
  connected,
}

enum _SecurityPhase { authenticating, pinChangeRequired, ready, restarting }

class BleController extends ChangeNotifier {
  BleController({
    FlutterReactiveBle? ble,
    BlePermissionGateway? permissionGateway,
    RecentDeviceStore? recentDeviceStore,
    DateTime Function()? now,
    bool autoSyncRtc = true,
  })  : _providedBle = ble,
        _permissionGateway = permissionGateway ?? AndroidBlePermissionGateway(),
        _recentDeviceStore =
            recentDeviceStore ?? const PreferencesRecentDeviceStore(),
        _now = now ?? DateTime.now,
        _autoSyncRtc = autoSyncRtc;

  static const _scanDuration = Duration(seconds: 12);
  static const _connectionTimeout = Duration(seconds: 12);
  static const _pairingTimeout = Duration(seconds: 45);
  static const _pinRestartDelay = Duration(seconds: 8);
  static const _selectionWindow = Duration(seconds: 2);
  static const _timeBetweenScans = Duration(seconds: 6);
  static const _stableConnectionTime = Duration(seconds: 45);
  static const _retryDelays = [
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
  ];

  final FlutterReactiveBle? _providedBle;
  final BlePermissionGateway _permissionGateway;
  final RecentDeviceStore _recentDeviceStore;
  final DateTime Function()? _now;
  final bool? _autoSyncRtc;
  final Map<String, DiscoveredDevice> _devices = {};
  FlutterReactiveBle? _bleInstance;

  StreamSubscription<DiscoveredDevice>? _scanSubscription;
  StreamSubscription<ConnectionStateUpdate>? _connectionSubscription;
  StreamSubscription<BleStatus>? _bleStatusSubscription;
  Timer? _scanTimer;
  Timer? _selectionTimer;
  Timer? _retryTimer;
  Timer? _rescanTimer;
  Timer? _pinRestartTimer;
  Stopwatch? _connectionUptime;
  Future<void>? _recentDeviceLoad;
  Future<void> _recentDeviceWrites = Future.value();
  List<RecentDevice> _recentDevices = const [];
  String? _recentDeviceError;
  int _automaticAttempts = 0;
  bool _foreground = true;
  bool _automaticConnection = false;
  bool _automaticSuppressed = false;
  Future<void>? _scanCancellation;
  int _scanGeneration = 0;
  int _connectionGeneration = 0;
  int? _devicePlanGeneration;
  bool _disposed = false;
  bool _startingScan = false;
  bool _checkingDevice = false;
  bool _closingConnection = false;

  BleConnectionStatus _status = BleConnectionStatus.disconnected;
  _SecurityPhase? _securityPhase;
  bool _needsPinReconnect = false;
  BleCommandRequest? _securityRequest;
  BleStatus _hostBleStatus = BleStatus.unknown;
  DiscoveredDevice? _selectedDevice;
  String? _errorMessage;
  RtcTimeRequest? _rtcRequest;
  RtcTime? _rtcTime;
  Stopwatch? _rtcElapsed;
  String? _rtcError;
  RtcSyncRequest? _syncRequest;
  ({String message, bool isError})? _syncResult;
  DateTime? _lastSuccessfulSync;
  BleCommandRequest? _bellRequest;
  ({String message, bool isError})? _bellResult;
  BleCommandRequest? _scheduleRequest;
  String? _interruptedCommandDeviceId;

  FlutterReactiveBle get _ble =>
      _bleInstance ??= _providedBle ?? FlutterReactiveBle();

  BleConnectionStatus get status => _status;
  BleStatus get hostBleStatus => _hostBleStatus;
  DiscoveredDevice? get selectedDevice => _selectedDevice;
  String? get errorMessage => _errorMessage;
  bool get isReadingRtc => _rtcRequest != null;
  RtcTime? get rtcTime => _rtcTime;
  DateTime? get currentRtcTime =>
      _rtcTime?.wallTime.add(_rtcElapsed?.elapsed ?? Duration.zero);
  String? get rtcError => _rtcError;
  bool get isSyncingRtc => _syncRequest != null;
  ({String message, bool isError})? get syncResult => _syncResult;
  DateTime? get lastSuccessfulSync => _lastSuccessfulSync;
  bool get isTestingBell => _bellRequest != null;
  bool get isRunningCommand =>
      isReadingRtc ||
      isSyncingRtc ||
      isTestingBell ||
      _scheduleRequest != null ||
      _securityRequest != null;
  bool get isDeviceReady =>
      _status == BleConnectionStatus.connected &&
      _securityPhase == _SecurityPhase.ready;
  bool get isAuthenticating => _securityPhase == _SecurityPhase.authenticating;
  bool get pinChangeRequired =>
      _securityPhase == _SecurityPhase.pinChangeRequired;
  bool get isPinRestarting => _pinRestartTimer != null;
  bool get needsPinReconnect => _needsPinReconnect;
  bool get canChangePairingPin =>
      !_disposed && (isDeviceReady || pinChangeRequired) && !isRunningCommand;
  ({String message, bool isError})? get bellResult => _bellResult;
  bool get canDisconnect =>
      _status == BleConnectionStatus.connecting ||
      _status == BleConnectionStatus.connected;
  bool get canStartScan =>
      !_disposed &&
      _foreground &&
      !_startingScan &&
      !_closingConnection &&
      !isPinRestarting &&
      !canDisconnect;
  List<RecentDevice> get recentDevices => _recentDevices;
  String? get recentDeviceError => _recentDeviceError;
  bool get isAutoConnecting =>
      _automaticConnection && _status == BleConnectionStatus.connecting;
  bool get isWaitingToReconnect => _retryTimer?.isActive ?? false;

  bool get _canAutoReconnect =>
      !_disposed &&
      _foreground &&
      !_automaticSuppressed &&
      !needsPinReconnect &&
      _automaticAttempts < _retryDelays.length;

  DiscoveredDevice? discoveredDevice(String id) => _devices[id];

  String get selectedDeviceName {
    final device = selectedDevice;
    if (device == null) return BleProfile.deviceName;
    final advertisedName = device.name.trim();
    return advertisedName.isEmpty
        ? (_recentDevice(device.id)?.name ?? BleProfile.deviceName)
        : advertisedName;
  }

  RecentDevice? _recentDevice(String id) {
    for (final saved in _recentDevices) {
      if (saved.id == id) return saved;
    }
    return null;
  }

  bool isSmartBellCandidate(DiscoveredDevice device) =>
      BleProfile.isSmartBell(device) || _recentDevice(device.id) != null;

  bool canConnectDevice(DiscoveredDevice device) =>
      !_disposed &&
      _foreground &&
      !_closingConnection &&
      !isPinRestarting &&
      !canDisconnect &&
      device.connectable != Connectable.unavailable &&
      isSmartBellCandidate(device);

  Future<void> loadRecentDevices() =>
      _recentDeviceLoad ??= _loadRecentDevices();

  Future<void> _loadRecentDevices() async {
    try {
      final devices = await _recentDeviceStore.load();
      if (_disposed) return;
      _recentDevices = RecentDevice.newest(devices);
    } catch (_) {
      _recentDeviceError = 'Could not load recently connected devices.';
    }
    _notify();
    _considerAutoReconnect();
  }

  Future<void> forgetRecentDevice(String id) async {
    await loadRecentDevices();
    if (_disposed || canDisconnect) return;
    _recentDevices =
        List.unmodifiable(_recentDevices.where((device) => device.id != id));
    _notify();
    _considerAutoReconnect();
    await _saveRecentDevices();
  }

  Future<void> _rememberConnectedDevice(
      DiscoveredDevice device, DateTime connectedAt) async {
    await loadRecentDevices();
    if (_disposed) return;
    final advertisedName = device.name.trim();
    final fallback = _recentDevice(device.id)?.name ?? BleProfile.deviceName;
    _recentDevices = RecentDevice.newest([
      RecentDevice(
        id: device.id,
        name: advertisedName.isEmpty ? fallback : advertisedName,
        lastConnectedAt: connectedAt,
      ),
      ..._recentDevices.where((saved) => saved.id != device.id),
    ]);
    _notify();
    await _saveRecentDevices();
  }

  Future<void> _saveRecentDevices() {
    final devices = _recentDevices;
    return _recentDeviceWrites = _recentDeviceWrites.then((_) async {
      try {
        await _recentDeviceStore.save(devices);
        _recentDeviceError = null;
      } catch (_) {
        _recentDeviceError = 'Could not save recently connected devices.';
      }
      if (!_disposed) _notify();
    });
  }

  List<DiscoveredDevice> get devices {
    final result = _devices.values.toList();
    result.sort((first, second) {
      final firstIsSmartBell = isSmartBellCandidate(first);
      final secondIsSmartBell = isSmartBellCandidate(second);
      if (firstIsSmartBell != secondIsSmartBell) {
        return firstIsSmartBell ? -1 : 1;
      }
      return second.rssi.compareTo(first.rssi);
    });
    return result;
  }

  String get statusLabel {
    switch (_status) {
      case BleConnectionStatus.disconnected:
        return 'Disconnected';
      case BleConnectionStatus.scanning:
        return 'Scanning';
      case BleConnectionStatus.connecting:
        return 'Connecting';
      case BleConnectionStatus.connected:
        return 'Connected';
    }
  }

  Future<void> startScan({bool preserveError = false}) async {
    if (!canStartScan) return;
    unawaited(loadRecentDevices());
    _startingScan = true;
    final stopped = _stopScan(updateStatus: false);
    final scanGeneration = _scanGeneration;
    bool active() => !_disposed && scanGeneration == _scanGeneration;
    if (!preserveError) _errorMessage = null;
    _devices.clear();
    _status = BleConnectionStatus.scanning;
    _notify();

    try {
      await stopped;
      if (!active()) return;
      final permissionGranted = await _permissionGateway.requestPermissions();
      if (!active()) return;
      if (!permissionGranted) {
        _setError(
          'Nearby devices permission is required to scan for your Smart Bell.',
        );
        return;
      }

      _monitorHostBleStatus();
      final hostStatus = await _waitForKnownBleStatus();
      if (!active()) return;
      _hostBleStatus = hostStatus;
      if (_hostBleStatus != BleStatus.ready) {
        _setError(_messageForBleStatus(_hostBleStatus));
        return;
      }

      _scanSubscription = _ble.scanForDevices(
        withServices: const [],
        scanMode: ScanMode.lowLatency,
      ).listen(
        (device) {
          if (!active()) return;
          _devices[device.id] = device;
          _notify();
          _considerAutoReconnect();
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!active()) return;
          _scanSubscription = null;
          _scanTimer?.cancel();
          _status = BleConnectionStatus.disconnected;
          _setError('Scan failed. ${_friendlyError(error)}');
        },
        onDone: () {
          if (!active()) return;
          _scanSubscription = null;
          _scanTimer?.cancel();
          if (_status == BleConnectionStatus.scanning) {
            _status = BleConnectionStatus.disconnected;
            _notify();
            _scheduleRescan();
          }
        },
      );

      _scanTimer = Timer(_scanDuration, () {
        unawaited(_finishScanWindow());
      });
    } on PlatformException catch (error) {
      if (!active()) return;
      _setError(
          'Could not request Bluetooth permission. ${error.message ?? ''}');
    } catch (error) {
      if (!active()) return;
      _setError('Could not start BLE scanning. ${_friendlyError(error)}');
    } finally {
      _startingScan = false;
      _notify();
      _considerAutoReconnect();
    }
  }

  Future<void> stopScan() => _stopScan(updateStatus: true);

  Future<void> connect(DiscoveredDevice device) async {
    if (!canConnectDevice(device)) return;
    _retryTimer?.cancel();
    _retryTimer = null;
    _automaticAttempts = 0;
    await _connect(device, automatic: false);
  }

  Future<void> _connect(DiscoveredDevice device,
      {required bool automatic}) async {
    if (!canConnectDevice(device)) return;
    if (automatic) _automaticAttempts++;
    _automaticConnection = automatic;

    _errorMessage = null;
    _selectedDevice = device;
    _status = BleConnectionStatus.connecting;
    final connectionGeneration = ++_connectionGeneration;
    _notify();

    try {
      await _stopScan(updateStatus: false);
      if (!_isCurrentConnection(connectionGeneration)) return;
      _connectionSubscription = _ble
          .connectToDevice(
        id: device.id,
        servicesWithCharacteristicsToDiscover: {
          BleProfile.serviceUuid: [
            BleProfile.rxCharacteristicUuid,
            BleProfile.txCharacteristicUuid,
          ],
        },
        connectionTimeout: _connectionTimeout,
      )
          .listen(
        (update) {
          if (!_isCurrentConnection(connectionGeneration)) return;
          _handleConnectionUpdate(update, connectionGeneration);
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!_isCurrentConnection(connectionGeneration)) return;
          unawaited(_closeConnection(
            'Could not connect to ${_displayName(device)}. '
            '${_friendlyError(error)}',
          ));
        },
        onDone: () {
          if (!_isCurrentConnection(connectionGeneration)) return;
          unawaited(_closeConnection(
              'The connection to ${_displayName(device)} was lost.'));
        },
      );
    } catch (error) {
      if (!_isCurrentConnection(connectionGeneration)) return;
      await _closeConnection('Connection failed. ${_friendlyError(error)}');
    }
  }

  Future<void> disconnect() async {
    if (_disposed || !canDisconnect) return;
    _automaticSuppressed = true;
    _cancelReconnectTimers();
    await _closeConnection();
  }

  void setForegroundActive(bool active) {
    if (_disposed || active == _foreground) return;
    _foreground = active;
    if (!active) {
      _cancelReconnectTimers();
      if (isAutoConnecting && !isAuthenticating) {
        _automaticAttempts--;
        unawaited(_closeConnection());
      }
    } else {
      _considerAutoReconnect();
    }
    _notify();
  }

  void _considerAutoReconnect() {
    if (!_canAutoReconnect ||
        canDisconnect ||
        _closingConnection ||
        _startingScan ||
        _scanSubscription == null ||
        _retryTimer != null ||
        _selectionTimer != null ||
        _nearbyRecentDevice() == null) {
      return;
    }
    // Allow a more recent device time to advertise before choosing a match.
    _selectionTimer = Timer(_selectionWindow, () {
      _selectionTimer = null;
      if (!_canAutoReconnect ||
          _retryTimer != null ||
          _scanSubscription == null) {
        return;
      }
      final device = _nearbyRecentDevice();
      if (device != null) unawaited(_connect(device, automatic: true));
    });
  }

  DiscoveredDevice? _nearbyRecentDevice() {
    for (final saved in _recentDevices) {
      final device = _devices[saved.id];
      if (device != null && device.connectable != Connectable.unavailable) {
        return device;
      }
    }
    return null;
  }

  void _scheduleReconnectRetry() {
    if (!_canAutoReconnect) return;
    _retryTimer?.cancel();
    _retryTimer = Timer(_retryDelays[_automaticAttempts], () {
      _retryTimer = null;
      _notify();
      if (!_canAutoReconnect) return;
      if (_status == BleConnectionStatus.disconnected && canStartScan) {
        unawaited(startScan(preserveError: true));
      } else {
        _considerAutoReconnect();
      }
    });
  }

  Future<void> _finishScanWindow() async {
    if (_canAutoReconnect && _retryTimer == null && _scanSubscription != null) {
      final device = _nearbyRecentDevice();
      if (device != null && canConnectDevice(device)) {
        await _connect(device, automatic: true);
        return;
      }
    }
    await stopScan();
    _scheduleRescan();
  }

  void _scheduleRescan() {
    if (!_canAutoReconnect ||
        _recentDevices.isEmpty ||
        _hostBleStatus != BleStatus.ready ||
        _retryTimer != null ||
        _status != BleConnectionStatus.disconnected) {
      return;
    }
    _rescanTimer?.cancel();
    _rescanTimer = Timer(_timeBetweenScans, () {
      _rescanTimer = null;
      if (_canAutoReconnect && _recentDevices.isNotEmpty && canStartScan) {
        unawaited(startScan(preserveError: true));
      }
    });
  }

  void _cancelReconnectTimers() {
    _selectionTimer?.cancel();
    _selectionTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _rescanTimer?.cancel();
    _rescanTimer = null;
  }

  Future<void> _closeConnection([String? error]) async {
    final wasConnected = _status == BleConnectionStatus.connected;
    final shouldRetry = wasConnected || _automaticConnection;
    if (wasConnected &&
        (_connectionUptime?.elapsed ?? Duration.zero) >=
            _stableConnectionTime) {
      _automaticAttempts = 0;
    }
    _connectionUptime = null;
    _automaticConnection = false;
    _closingConnection = true;
    _checkingDevice = false;
    if (error != null && isAuthenticating) {
      _automaticAttempts = _retryDelays.length;
      _cancelReconnectTimers();
      _errorMessage = 'Could not authenticate Smart Bell. Try again with '
          'the current pairing PIN. If the prompt is missing, forget SmartBell-01 '
          'in Android Bluetooth settings and reconnect.';
    } else {
      _errorMessage = isPinRestarting ? null : error;
    }
    _securityPhase = null;
    ++_connectionGeneration;
    final subscription = _connectionSubscription;
    _connectionSubscription = null;
    _status = BleConnectionStatus.disconnected;
    _notify();

    try {
      await subscription?.cancel();
    } catch (error) {
      _errorMessage ??= 'Disconnect failed. ${_friendlyError(error)}';
    } finally {
      _selectedDevice = null;
      _closingConnection = false;
      if (shouldRetry) _scheduleReconnectRetry();
      _notify();
    }
  }

  Future<void> getRtcTime() async {
    final device = _selectedDevice;
    if (_disposed || !isDeviceReady || device == null || isRunningCommand) {
      return;
    }

    final request = RtcTimeRequest(_ble, device.id);
    _rtcRequest = request;
    _rtcTime = null;
    _rtcElapsed = null;
    _rtcError = null;
    _notify();

    try {
      final time = await request.read();
      if (identical(_rtcRequest, request)) {
        _rtcTime = time;
        _rtcElapsed = Stopwatch()..start();
      }
    } catch (error) {
      if (!identical(_rtcRequest, request)) return;
      _rtcError = switch (error) {
        RtcTimeException(:final message) => message,
        BleCommandException(:final message) => message,
        FormatException() => 'The ESP32 returned an invalid RTC response.',
        TimeoutException() => 'The RTC request timed out. Try again.',
        _ => 'Could not read the ESP32 RTC. ${_friendlyError(error)}',
      };
    } finally {
      if (identical(_rtcRequest, request)) {
        _rtcRequest = null;
        _notify();
      }
    }
  }

  Future<void> syncRtc() => _synchronizeRtc(automatic: false);

  Future<void> _synchronizeRtc({required bool automatic}) async {
    final device = _selectedDevice;
    if (_disposed || !isDeviceReady || device == null || isRunningCommand) {
      return;
    }

    final request = RtcSyncRequest(_ble, device.id, now: _now);
    _syncRequest = request;
    _syncResult = null;
    _notify();

    var succeeded = false;
    try {
      final sentAt = await request.sync(
        clearMultipart: _interruptedCommandDeviceId == device.id,
      );
      if (!identical(_syncRequest, request)) return;
      if (_interruptedCommandDeviceId == device.id) {
        _interruptedCommandDeviceId = null;
      }
      _lastSuccessfulSync = sentAt;
      _syncResult = (
        message: automatic
            ? 'RTC synchronized automatically.'
            : 'RTC synchronized with phone time.',
        isError: false,
      );
      succeeded = true;
    } catch (error) {
      if (!identical(_syncRequest, request)) return;
      final message = switch (error) {
        RtcSyncException(:final message) => message,
        BleCommandException(:final message) => message,
        FormatException() =>
          'The ESP32 returned an invalid RTC synchronization response.',
        TimeoutException() =>
          'The ESP32 did not confirm RTC synchronization in time.',
        _ => 'Could not synchronize the ESP32 RTC. ${_friendlyError(error)}',
      };
      _syncResult = (message: message, isError: true);
    } finally {
      if (identical(_syncRequest, request)) {
        _syncRequest = null;
        _notify();
      }
    }

    // Keep the displayed RTC value authoritative by reading it back only
    // after ESP32 has confirmed this specific SYNC_RTC command.
    if (succeeded &&
        !_disposed &&
        isDeviceReady &&
        _selectedDevice?.id == device.id) {
      await getRtcTime();
    }
  }

  Future<void> testBell() async {
    final device = _selectedDevice;
    if (_disposed || !isDeviceReady || device == null || isRunningCommand) {
      return;
    }

    final request = BleCommandRequest(
      _ble,
      device.id,
      'TEST_BELL',
      arguments: const {'duration': 3000},
    );
    _bellRequest = request;
    _bellResult = null;
    _notify();

    try {
      final reply = await request.send();
      if (!identical(_bellRequest, request)) return;
      final message = reply['message'];
      final detail = message is String && message.trim().isNotEmpty
          ? message.trim()
          : null;
      _bellResult = switch (reply['status']) {
        'success' => (
            message: 'Bell test started for 3 seconds.',
            isError: false
          ),
        'error' => (
            message: detail ?? 'The ESP32 rejected the bell test.',
            isError: true,
          ),
        _ => throw const FormatException('Invalid bell test status.'),
      };
    } catch (error) {
      if (!identical(_bellRequest, request)) return;
      final message = switch (error) {
        BleCommandException(:final message) => message,
        FormatException() =>
          'The ESP32 returned an invalid bell test response.',
        TimeoutException() =>
          'The ESP32 did not confirm the bell test in time.',
        _ => 'Could not test the bell. ${_friendlyError(error)}',
      };
      _bellResult = (message: message, isError: true);
    } finally {
      if (identical(_bellRequest, request)) {
        _bellRequest = null;
        _notify();
      }
    }
  }

  Future<void> changePairingPin(String currentPin, String newPin) async {
    if (!PairingPin.isValid(currentPin)) {
      throw const BleCommandException('Enter the six-digit current PIN.');
    }
    final validationError = PairingPin.validateNew(currentPin, newPin);
    if (validationError != null) throw BleCommandException(validationError);

    final device = _selectedDevice;
    if (device == null || !canChangePairingPin) {
      throw const BleCommandException(
          'Connect to Smart Bell and let the current operation finish.');
    }
    final generation = _connectionGeneration;
    final request = BleCommandRequest(
      _ble,
      device.id,
      'CHANGE_PIN',
      arguments: {'current_pin': currentPin, 'new_pin': newPin},
    );
    _securityRequest = request;
    _notify();

    try {
      Map<String, dynamic> reply;
      try {
        reply = await request.send();
      } catch (_) {
        // Neither a platform error nor a firmware reply should expose a PIN.
        throw const BleCommandException(
            'Smart Bell did not confirm the PIN change. If it restarted, '
            'try pairing with the new PIN.');
      }
      if (!_isCurrentConnection(generation) ||
          !identical(_securityRequest, request)) {
        throw const BleCommandException(
            'Smart Bell disconnected before it confirmed the PIN change.');
      }
      if (reply['status'] == 'error') {
        throw const BleCommandException(
            'Smart Bell rejected the PIN change. Check the current PIN and try again.');
      }
      if (reply['status'] != 'success') {
        throw const BleCommandException(
            'Smart Bell returned an invalid PIN change confirmation.');
      }
      _securityPhase = _SecurityPhase.restarting;
      _needsPinReconnect = true;
      _cancelReconnectTimers();
      _pinRestartTimer = Timer(_pinRestartDelay, () {
        _pinRestartTimer = null;
        if (_isCurrentConnection(generation)) {
          unawaited(_closeConnection());
        } else {
          _notify();
        }
      });
    } finally {
      if (identical(_securityRequest, request)) {
        _securityRequest = null;
        _notify();
      }
    }
  }

  Future<List<BellSchedule>> getSchedules(
      {int? profileId, bool all = false}) async {
    if (profileId != null && all) {
      throw ArgumentError('Choose a profile or all schedules.');
    }
    final reply = await _sendScheduleCommand(
      'GET_SCHEDULES',
      arguments: {
        if (profileId != null) 'profile_id': profileId,
        if (all) 'all': true
      },
      primeLegacyScheduleRead: profileId == null &&
          !all &&
          _devicePlanGeneration != _connectionGeneration,
    );
    final count = reply['count'];
    final records = reply['schedules'];
    if (count is int && records is List && count != records.length) {
      throw const BleCommandException(
        'SmartBell did not send a complete schedule list.',
      );
    }
    if (count is! int ||
        count < 0 ||
        count > BellSchedule.maxSchedules ||
        records is! List) {
      throw const BleCommandException(
          'SmartBell returned an invalid schedule list.');
    }
    try {
      final schedules = records.map(BellSchedule.fromJson).map((item) {
        if (profileId == null) return item;
        if (item.profileId != null && item.profileId != profileId) {
          throw const FormatException('Schedule belongs to another profile.');
        }
        return item.copyWith(profileId: profileId);
      }).toList();
      if (schedules.map((schedule) => schedule.id).toSet().length != count) {
        throw const FormatException('Duplicate schedule IDs.');
      }
      return List.unmodifiable(schedules);
    } on FormatException {
      throw const BleCommandException(
          'SmartBell returned invalid schedule details.');
    }
  }

  Future<void> addSchedule(BellSchedule schedule) async {
    await _sendScheduleCommand(
      'ADD_SCHEDULE',
      id: schedule.id,
      arguments: schedule.toCommandArguments(),
      multipart: true,
    );
  }

  Future<void> updateSchedule(BellSchedule schedule) async {
    await _sendScheduleCommand(
      'UPDATE_SCHEDULE',
      id: schedule.id,
      arguments: schedule.toCommandArguments(),
      multipart: true,
    );
  }

  Future<void> setScheduleEnabled(int id, bool enabled) async {
    await _sendScheduleCommand(
      'UPDATE_SCHEDULE',
      id: id,
      arguments: {'enabled': enabled},
    );
  }

  Future<void> deleteSchedule(int id) async {
    await _sendScheduleCommand('DELETE_SCHEDULE', id: id);
  }

  Future<DeviceProfiles> getProfiles() async {
    final generation = _connectionGeneration;
    final reply = await _sendScheduleCommand('GET_PROFILES');
    try {
      final profiles = DeviceProfiles.fromReply(reply);
      if (_isCurrentConnection(generation)) _devicePlanGeneration = generation;
      return profiles;
    } on FormatException catch (error) {
      throw BleCommandException(error.message);
    }
  }

  Future<List<BellClosure>> getHolidays() async {
    final reply = await _sendScheduleCommand('GET_HOLIDAYS');
    try {
      return DeviceClosures.fromReply(reply);
    } on FormatException {
      throw const BleCommandException(
          'SmartBell returned invalid or incomplete holiday data.');
    }
  }

  Future<void> saveProfile(DeviceProfile profile,
      {required bool create}) async {
    await _sendScheduleCommand(
      create ? 'ADD_PROFILE' : 'UPDATE_PROFILE',
      id: profile.id,
      arguments: profile.toFields(),
      requireReplyId: false,
    );
  }

  Future<void> setProfileEnabled(int id, bool enabled) async {
    await _sendScheduleCommand(
      'UPDATE_PROFILE',
      id: id,
      arguments: {'enabled': enabled},
      requireReplyId: false,
    );
  }

  Future<void> deleteProfile(int id) async {
    await _sendScheduleCommand('DELETE_PROFILE', id: id, requireReplyId: false);
  }

  Future<void> activateProfile(int id) async {
    final reply = await _sendScheduleCommand(
      'SET_ACTIVE_PROFILE',
      id: id,
      requireReplyId: false,
    );
    if (reply['active_profile_id'] != null &&
        reply['active_profile_id'] != id) {
      throw const BleCommandException(
          'SmartBell confirmed a different active profile.');
    }
  }

  Future<void> saveHoliday(BellClosure holiday, {required bool create}) async {
    await _sendScheduleCommand(
      create ? 'ADD_HOLIDAY' : 'UPDATE_HOLIDAY',
      id: holiday.id,
      arguments: DeviceClosures.fields(holiday),
      requireReplyId: false,
    );
  }

  Future<void> setHolidayEnabled(int id, bool enabled) async {
    await _sendScheduleCommand(
      'UPDATE_HOLIDAY',
      id: id,
      arguments: {'enabled': enabled},
      requireReplyId: false,
    );
  }

  Future<void> deleteHoliday(int id) async {
    await _sendScheduleCommand('DELETE_HOLIDAY', id: id, requireReplyId: false);
  }

  Future<void> copyProfile(int sourceId) async {
    final generation = _connectionGeneration;
    void checkConnection() {
      if (!_isCurrentConnection(generation) || !isDeviceReady) {
        throw const BleCommandException('The SmartBell connection changed.');
      }
    }

    final profiles = await getProfiles();
    checkConnection();
    if (profiles.items.length >= DeviceProfile.maxCount) {
      throw const BleCommandException('SmartBell already has eight profiles.');
    }
    final source =
        profiles.items.where((item) => item.id == sourceId).firstOrNull;
    if (source == null) {
      throw const BleCommandException(
          'This profile is no longer saved on Smart Bell.');
    }
    final sourceSchedules = await getSchedules(profileId: sourceId);
    checkConnection();
    final inventory = await getSchedules(all: true);
    checkConnection();
    if (sourceSchedules.length != source.scheduleCount ||
        inventory.length != profiles.totalSchedules) {
      throw const BleCommandException(
          'The schedule inventory changed. Refresh and try again.');
    }
    if (inventory.length + sourceSchedules.length > BellSchedule.maxSchedules) {
      throw const BleCommandException(
          'Copying would exceed the 20-schedule device limit.');
    }
    final profileId =
        nextDeviceId(profiles.items.map((item) => item.id), first: 2);
    final name = _profileCopyName(source.name);
    await saveProfile(
      DeviceProfile(
        id: profileId,
        name: name,
        description: source.description,
        enabled: source.enabled,
      ),
      create: true,
    );

    final usedIds = inventory.map((item) => item.id).toSet();
    var written = 0;
    try {
      for (final item in sourceSchedules) {
        checkConnection();
        final id = nextDeviceId(usedIds);
        await addSchedule(item.copyWith(id: id, profileId: profileId));
        usedIds.add(id);
        written++;
      }
    } on BleCommandException catch (error) {
      throw BleCommandException(
        'Created "$name" and confirmed $written of ${sourceSchedules.length} '
        'schedule copies. Check the remaining schedules before retrying. ${error.message}',
      );
    }
  }

  String _profileCopyName(String name) {
    const suffix = ' (copy)';
    final buffer = StringBuffer();
    var bytesLeft = DeviceProfile.maxNameBytes - suffix.length;
    for (final rune in name.runes) {
      final character = String.fromCharCode(rune);
      bytesLeft -= utf8.encode(character).length;
      if (bytesLeft < 0) break;
      buffer.write(character);
    }
    return '${buffer.toString().trimRight()}$suffix';
  }

  Future<Map<String, dynamic>> _sendScheduleCommand(
    String command, {
    int? id,
    Map<String, Object> arguments = const {},
    bool multipart = false,
    bool primeLegacyScheduleRead = false,
    bool requireReplyId = true,
  }) async {
    final device = _selectedDevice;
    if (_disposed || !isDeviceReady || device == null) {
      throw const BleCommandException(
          'Connect to SmartBell-01 to manage its settings.');
    }
    if (isRunningCommand) {
      throw const BleCommandException(
          'Wait for the current command to finish.');
    }

    final request = BleCommandRequest(
      _ble,
      device.id,
      command,
      arguments: {if (id != null) 'id': id, ...arguments},
      multipart: multipart,
      replyMatches: id == null
          ? null
          : (reply) => reply['id'] == null || reply['id'] == id,
    );
    final isListing = command == 'GET_SCHEDULES';
    // Prime TX with a different reply. Firmware may retain and re-notify the
    // old value if a new list exceeds the GATT attribute size limit.
    final baseline = primeLegacyScheduleRead
        ? BleCommandRequest(_ble, device.id, 'GET_TIME')
        : null;
    var activeRequest = baseline ?? request;
    _scheduleRequest = activeRequest;
    _notify();

    try {
      if (baseline != null) {
        await baseline.send();
        if (!identical(_scheduleRequest, baseline)) {
          throw const BleCommandException('Bluetooth disconnected.');
        }
        activeRequest = request;
        _scheduleRequest = request;
      }
      final reply = await request.send();
      if (!identical(_scheduleRequest, request)) {
        throw const BleCommandException('Bluetooth disconnected.');
      }
      if (reply['status'] == 'error') {
        final message = reply['message'];
        throw BleCommandException(
          message is String && message.trim().isNotEmpty
              ? message.trim()
              : 'SmartBell rejected $command.',
        );
      }
      if (reply['status'] != 'success' ||
          (id != null && requireReplyId && reply['id'] != id)) {
        throw const FormatException('Invalid SmartBell command confirmation.');
      }
      return reply;
    } catch (error) {
      if (!identical(_scheduleRequest, activeRequest)) {
        throw BleCommandException(isListing
            ? 'Bluetooth disconnected while loading schedules.'
            : requireReplyId && id != null
                ? 'Bluetooth disconnected during the schedule change.'
                : 'Bluetooth disconnected during $command.');
      }
      if (error is BleCommandException) rethrow;
      throw BleCommandException(switch (error) {
        FormatException() => isListing
            ? 'SmartBell returned an invalid or incomplete schedule list.'
            : 'SmartBell returned an invalid response to $command.',
        TimeoutException() => 'SmartBell did not respond in time.',
        _ => 'Bluetooth transfer failed. ${_friendlyError(error)}',
      });
    } finally {
      if (identical(_scheduleRequest, activeRequest)) {
        _scheduleRequest = null;
        _notify();
      }
    }
  }

  void clearError() {
    if (_errorMessage == null) return;
    _errorMessage = null;
    _notify();
  }

  Future<void> _stopScan({required bool updateStatus}) async {
    final generation = ++_scanGeneration;
    _selectionTimer?.cancel();
    _selectionTimer = null;
    _rescanTimer?.cancel();
    _rescanTimer = null;
    _scanTimer?.cancel();
    _scanTimer = null;
    final subscription = _scanSubscription;
    _scanSubscription = null;
    final cancellation = subscription?.cancel() ?? _scanCancellation;
    _scanCancellation = cancellation;
    try {
      await cancellation;
    } catch (error) {
      if (generation == _scanGeneration) {
        _errorMessage = 'Could not stop scanning. ${_friendlyError(error)}';
      }
    } finally {
      if (identical(_scanCancellation, cancellation)) _scanCancellation = null;
    }
    if (updateStatus &&
        generation == _scanGeneration &&
        _status == BleConnectionStatus.scanning) {
      _status = BleConnectionStatus.disconnected;
      _notify();
    }
  }

  bool _isCurrentConnection(int generation) =>
      !_disposed && generation == _connectionGeneration && canDisconnect;

  void _handleConnectionUpdate(ConnectionStateUpdate update, int generation) {
    switch (update.connectionState) {
      case DeviceConnectionState.connecting:
      case DeviceConnectionState.disconnecting:
        return;
      case DeviceConnectionState.connected:
        if (!_checkingDevice && _status == BleConnectionStatus.connecting) {
          unawaited(_verifySmartBell(_selectedDevice!, generation));
        }
      case DeviceConnectionState.disconnected:
        unawaited(_closeConnection(
          _status == BleConnectionStatus.connecting
              ? 'The device disconnected before the connection completed.'
              : 'The Smart Bell connection was lost.',
        ));
    }
  }

  Future<void> _verifySmartBell(DiscoveredDevice device, int generation) async {
    _checkingDevice = true;
    Future<Characteristic> resolve(Uuid id) => _ble
        .resolveSingle(QualifiedCharacteristic(
          deviceId: device.id,
          serviceId: BleProfile.serviceUuid,
          characteristicId: id,
        ))
        .timeout(const Duration(seconds: 5));

    late final Characteristic tx;
    try {
      final rx = await resolve(BleProfile.rxCharacteristicUuid);
      if (!_isCurrentConnection(generation)) return;
      tx = await resolve(BleProfile.txCharacteristicUuid);
      if (!_isCurrentConnection(generation)) return;
      if (!rx.isWritableWithResponse || !tx.isReadable || !tx.isNotifiable) {
        throw const FormatException(
            'Smart Bell BLE characteristics are incompatible.');
      }
    } catch (_) {
      if (_isCurrentConnection(generation)) {
        await _closeConnection(
          '${_displayName(device)} could not be verified as a compatible Smart Bell.',
        );
      }
      return;
    }

    _securityPhase = _SecurityPhase.authenticating;
    _notify();
    final request = BleCommandRequest(
      _ble,
      device.id,
      'GET_SECURITY_STATUS',
      operationTimeout: _pairingTimeout,
    );
    _securityRequest = request;
    try {
      // Reading TX triggers the OS pairing prompt when its permissions require
      // authentication. The command's RX write also requests protected access.
      await tx.read().timeout(_pairingTimeout);
      if (!_isCurrentConnection(generation)) return;
      final reply = await request.send(
        clearMultipart: _interruptedCommandDeviceId == device.id,
      );
      if (!_isCurrentConnection(generation)) return;
      if (reply['status'] != 'success' ||
          reply['pin_change_required'] is! bool) {
        throw const FormatException('Invalid Smart Bell security status.');
      }
      if (_interruptedCommandDeviceId == device.id) {
        _interruptedCommandDeviceId = null;
      }
      _securityPhase = reply['pin_change_required'] == true
          ? _SecurityPhase.pinChangeRequired
          : _SecurityPhase.ready;
    } catch (_) {
      if (_isCurrentConnection(generation)) {
        await _closeConnection('Smart Bell security check failed.');
      }
      return;
    } finally {
      if (identical(_securityRequest, request)) _securityRequest = null;
    }

    _checkingDevice = false;
    _status = BleConnectionStatus.connected;
    _needsPinReconnect = false;
    _errorMessage = null;
    _connectionUptime = Stopwatch()..start();
    unawaited(
        _rememberConnectedDevice(device, (_now ?? DateTime.now)().toUtc()));
    if (isDeviceReady && _autoSyncRtc != false) {
      unawaited(_synchronizeRtc(automatic: true));
    } else {
      _notify();
    }
  }

  void _monitorHostBleStatus() {
    _bleStatusSubscription ??= _ble.statusStream.listen(
      (status) {
        _hostBleStatus = status;
        if (status != BleStatus.ready &&
            _status == BleConnectionStatus.scanning &&
            !_startingScan) {
          unawaited(_stopScan(updateStatus: true));
          _errorMessage = _messageForBleStatus(status);
        }
        _notify();
      },
      onError: (Object error) {
        _errorMessage = 'Bluetooth status error. ${_friendlyError(error)}';
        _notify();
      },
    );
  }

  Future<BleStatus> _waitForKnownBleStatus() async {
    final currentStatus = _ble.status;
    if (currentStatus != BleStatus.unknown) return currentStatus;

    try {
      return await _ble.statusStream
          .firstWhere((status) => status != BleStatus.unknown)
          .timeout(const Duration(seconds: 5));
    } on TimeoutException {
      return _ble.status;
    }
  }

  String _messageForBleStatus(BleStatus status) {
    switch (status) {
      case BleStatus.poweredOff:
        return 'Bluetooth is off. Turn it on, then scan again.';
      case BleStatus.unauthorized:
        return 'Bluetooth access is not authorized. Enable Nearby devices '
            'permission in Android settings.';
      case BleStatus.locationServicesDisabled:
        return 'Location services must be enabled for BLE scanning on this '
            'Android version.';
      case BleStatus.unsupported:
        return 'This phone does not support Bluetooth Low Energy.';
      case BleStatus.unknown:
        return 'Bluetooth is not ready yet. Please try again.';
      case BleStatus.ready:
        return '';
    }
  }

  String _friendlyError(Object error) {
    return error
        .toString()
        .replaceFirst('Exception: ', '')
        .replaceFirst('PlatformException', 'Bluetooth error');
  }

  String _displayName(DiscoveredDevice device) =>
      device.name.trim().isEmpty ? 'BLE device' : device.name.trim();

  void _setError(String message) {
    _status = BleConnectionStatus.disconnected;
    _errorMessage = message.trim();
    _notify();
  }

  void _notify() {
    if (!canDisconnect) _resetDeviceCommands();
    if (!_disposed) notifyListeners();
  }

  void _resetDeviceCommands() {
    // A command can fall back to multipart writes on smaller BLE MTUs.
    if (isRunningCommand) _interruptedCommandDeviceId = _selectedDevice?.id;
    _rtcRequest?.cancel();
    _rtcRequest = null;
    _rtcTime = null;
    _rtcElapsed = null;
    _rtcError = null;
    _syncRequest?.cancel();
    _syncRequest = null;
    _syncResult = null;
    _lastSuccessfulSync = null;
    _bellRequest?.cancel();
    _bellRequest = null;
    _bellResult = null;
    _scheduleRequest?.cancel();
    _scheduleRequest = null;
    _securityRequest?.cancel();
    _securityRequest = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelReconnectTimers();
    _pinRestartTimer?.cancel();
    _resetDeviceCommands();
    _scanTimer?.cancel();
    unawaited(_scanSubscription?.cancel());
    unawaited(_connectionSubscription?.cancel());
    unawaited(_bleStatusSubscription?.cancel());
    super.dispose();
  }
}
