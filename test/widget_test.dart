import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_bell_app/ble/ble_command_request.dart';
import 'package:smart_bell_app/ble/ble_controller.dart';
import 'package:smart_bell_app/ble/ble_profile.dart';
import 'package:smart_bell_app/ble/recent_device_store.dart';
import 'package:smart_bell_app/main.dart';
import 'package:smart_bell_app/schedules/bell_schedule.dart';
import 'package:smart_bell_app/schedules/device_bell_plan.dart';
import 'package:smart_bell_app/schedules/bell_closure.dart';
import 'package:smart_bell_app/ui/ble_connection_screen.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('uses the configured ESP32 BLE profile', () {
    expect(BleProfile.deviceName, 'SmartBell-01');
    expect(
      BleProfile.serviceUuid.toString(),
      '28a5d000-7caa-4c1f-9227-7a4e09bd0001',
    );
    expect(
      BleProfile.statusCharacteristicUuid.toString(),
      '28a5d000-7caa-4c1f-9227-7a4e09bd0002',
    );
    expect(
      BleProfile.rxCharacteristicUuid.toString(),
      '28a5d000-7caa-4c1f-9227-7a4e09bd0003',
    );
    expect(
      BleProfile.txCharacteristicUuid.toString(),
      '28a5d000-7caa-4c1f-9227-7a4e09bd0004',
    );

    final controller = BleController();
    expect(controller.status, BleConnectionStatus.disconnected);
    expect(controller.statusLabel, 'Disconnected');
    controller.dispose();
  });

  testWidgets('shows BLE connection screen in its initial state',
      (tester) async {
    await tester.pumpWidget(const SmartBellApp(autoStartScan: false));

    expect(find.text('Smart Bell Controller'), findsOneWidget);
    expect(find.text('Disconnected'), findsOneWidget);
    expect(find.text('Refresh Scan'), findsOneWidget);
    expect(find.text('Nearby BLE Devices'), findsOneWidget);
    expect(find.text('Recently Connected Devices'), findsOneWidget);
    expect(find.text('Disconnect'), findsNothing);
    expect(find.text('Next Bell'), findsNothing);
    expect(find.text('Bell Schedules'), findsNothing);
    expect(find.text('Get RTC Time'), findsNothing);
    expect(find.text('Test Bell'), findsNothing);
  });

  testWidgets(
      'shows an unavailable saved device separately from live scan results',
      (tester) async {
    final controller = _DashboardController()
      ..connected = false
      ..saved = [
        RecentDevice(
          id: 'saved-bell',
          name: 'Saved Smart Bell',
          lastConnectedAt: DateTime.utc(2026, 11, 25),
        ),
      ];
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: BleConnectionScreen(controller: controller, autoStartScan: false),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Saved Smart Bell'), findsOneWidget);
    expect(find.text('Not seen in scan'), findsOneWidget);
    expect(find.text('Nearby sensor'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Connect').first)
          .onPressed,
      isNull,
    );
  });

  testWidgets(
      'auto-scans, enters the dashboard on connect, and advances locally',
      (tester) async {
    final controller = _DashboardController()..connected = false;
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: BleConnectionScreen(controller: controller),
    ));
    await tester.pumpAndSettle();

    expect(controller.scans, 1);
    expect(find.text('SmartBell-01'), findsOneWidget);
    expect(find.text('Nearby sensor'), findsOneWidget);
    await tester.tap(find.text('Connect').first);
    await tester.pumpAndSettle();
    expect(controller.reads, 1);
    expect(find.text('Device: SmartBell-01'), findsOneWidget);
    expect(find.text('Nearby BLE Devices'), findsNothing);
    expect(find.text('Recently Connected Devices'), findsNothing);
    expect(find.text('Refresh Scan'), findsNothing);
    expect(find.text('Connect'), findsNothing);
    expect(find.text('Bell Schedules'), findsOneWidget);
    expect(find.text('RTC Date: 2026-11-25'), findsOneWidget);
    expect(find.text('RTC Time: 14:04:55'), findsOneWidget);
    expect(find.text('00:00:05'), findsOneWidget);
    controller.clock = controller.clock!.add(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('00:00:04'), findsOneWidget);
    expect(controller.reads, 1);

    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();
    expect(controller.scans, 2);
    expect(find.text('Nearby BLE Devices'), findsOneWidget);
    expect(find.text('Bell Schedules'), findsNothing);
    expect(find.text('RTC Time: 14:04:56'), findsNothing);
  });

  testWidgets('reads the RTC once and withholds predictions if it is invalid',
      (tester) async {
    final controller = _DashboardController()..clock = null;
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: BleConnectionScreen(controller: controller, autoStartScan: false),
    ));
    await tester.pumpAndSettle();

    expect(controller.clockReads, 1);
    expect(controller.reads, 1);
    expect(find.text('The ESP32 RTC is unavailable.'), findsOneWidget);
    expect(find.text('Waiting for a valid RTC reading.'), findsOneWidget);
    expect(find.text('No upcoming bells'), findsNothing);
    await tester.pump(const Duration(seconds: 3));
    expect(controller.clockReads, 1);
    expect(controller.reads, 1);
  });

  testWidgets('ignores a late schedule fetch after reconnecting',
      (tester) async {
    final oldResponse = Completer<List<BellSchedule>>();
    final controller = _DashboardController()..nextRead = oldResponse.future;
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: BleConnectionScreen(controller: controller, autoStartScan: false),
    ));
    await tester.pump();
    expect(controller.reads, 1);
    expect(find.text('Loading saved schedules…'), findsOneWidget);

    controller.loseConnection();
    await tester.pumpAndSettle();
    expect(controller.scans, 1);
    expect(find.text('Bell Schedules'), findsNothing);
    controller.scheduleName = 'New device bell';
    await tester.tap(find.text('Connect').first);
    await tester.pumpAndSettle();
    expect(controller.reads, 2);

    oldResponse.complete(const [
      BellSchedule(
        id: 5,
        name: 'Old device bell',
        type: BellScheduleType.weekly,
        hour: 14,
        minute: 5,
        durationMilliseconds: 1500,
        enabled: true,
        days: {3},
      ),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('Old device bell'), findsNothing);
    expect(find.text('New device bell'), findsWidgets);
  });

  testWidgets(
      'opens Add Schedule directly and closes it if the device disconnects',
      (tester) async {
    final controller = _DashboardController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: BleConnectionScreen(controller: controller, autoStartScan: false),
    ));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Add Schedule'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add Schedule'));
    await tester.pumpAndSettle();

    expect(find.text('Schedule Name'), findsOneWidget);
    expect(find.text('Schedule ID'), findsOneWidget);
    expect(find.text('Sun'), findsOneWidget);
    await tester.tap(find.text('Specific Dates'));
    await tester.pumpAndSettle();
    expect(find.text('Add date'), findsOneWidget);
    expect(find.text('0 of 10 dates selected'), findsOneWidget);
    controller.loseConnection();
    await tester.pumpAndSettle();
    expect(find.text('Schedule Name'), findsNothing);
    expect(find.text('Nearby BLE Devices'), findsOneWidget);
    expect(controller.scans, 1);
  });

  testWidgets(
      'updates schedule cards only after an ESP32 read following a confirmed change',
      (tester) async {
    final controller = _DashboardController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: BleConnectionScreen(controller: controller, autoStartScan: false),
    ));
    await tester.pumpAndSettle();

    final toggle = find.byType(Switch);
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    expect(controller.reads, 1);
    expect(find.text('1 of 20 schedules'), findsOneWidget);
    expect(find.text('2:05 PM'), findsOneWidget);
    await tester.tap(toggle);
    await tester.pump();
    expect(controller.requestedEnabled, false);
    expect(tester.widget<Switch>(toggle).value, true);
    controller.toggleReply.completeError(const BleCommandException('Rejected'));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(toggle).value, true);
    expect(controller.reads, 1);
    expect(find.text('Rejected'), findsOneWidget);

    controller.toggleReply = Completer<void>();
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pump();
    expect(tester.widget<Switch>(toggle).value, true);
    final refreshedSchedules = Completer<List<BellSchedule>>();
    controller.nextRead = refreshedSchedules.future;
    controller.toggleReply.complete();
    await tester.pump();
    expect(controller.reads, 2);
    expect(tester.widget<Switch>(toggle).value, true);
    refreshedSchedules.complete(controller.deviceSchedules);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(toggle).value, false);
    expect(controller.reads, 2);

    await tester.ensureVisible(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete this bell schedule?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(controller.deletedId, isNull);

    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pump();
    expect(controller.deletedId, 1);
    expect(toggle, findsOneWidget);
    controller.deleteReply.complete();
    await tester.pumpAndSettle();
    expect(toggle, findsNothing);
    expect(controller.reads, 3);
    expect(find.text('No bell schedules saved yet.'), findsOneWidget);
  });

  testWidgets('opens a form populated with the existing fixed schedule ID',
      (tester) async {
    final controller = _DashboardController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: BleConnectionScreen(controller: controller, autoStartScan: false),
    ));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();

    expect(find.text('Edit Schedule'), findsOneWidget);
    expect(find.text('Time: 14:05'), findsOneWidget);
    final fields =
        tester.widgetList<EditableText>(find.byType(EditableText)).toList();
    expect(
        fields.map((field) => field.controller.text), ['Assembly', '1', '1.5']);
    expect(fields[1].readOnly, isTrue);
  });

  testWidgets('requires device confirmation before switching the timetable',
      (tester) async {
    final controller = _ProfileDashboardController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: BleConnectionScreen(controller: controller, autoStartScan: false),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Active Profile · Default'), findsOneWidget);
    expect(find.text('Phone Drafts'), findsNothing);
    expect(controller.requests, ['profiles', 'holidays', 'active']);

    Finder profileCard(int id) => find.byKey(ValueKey('schedule-profile-$id'));
    Finder activateButton(int id) => find.descendant(
          of: profileCard(id),
          matching: find.widgetWithText(OutlinedButton, 'Set as Active'),
        );
    Finder activeBadge(int id) => find.descendant(
          of: profileCard(id),
          matching: find.text('Active'),
        );

    expect(activeBadge(1), findsOneWidget);
    expect(activateButton(1), findsNothing);
    expect(tester.widget<OutlinedButton>(activateButton(3)).onPressed, isNull);

    final dropdown = find.byType(DropdownButtonFormField<int>);
    await tester.ensureVisible(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Exam').last);
    await tester.pumpAndSettle();
    expect(find.text('Manage Schedules · Exam'), findsOneWidget);
    expect(find.text('Viewing an inactive profile.'), findsOneWidget);
    expect(find.text('Active Profile · Default'), findsOneWidget);
    expect(controller.requests.last, 'profile 2');
    expect(find.text('00:00:05'), findsOneWidget);

    final activate = activateButton(2);
    await tester.ensureVisible(activate);
    await tester.pumpAndSettle();
    final readsBeforeActivation = List.of(controller.requests);
    final confirmation = Completer<void>();
    controller.activationReply = confirmation.future;
    await tester.tap(activate);
    await tester.pump();
    expect(controller.activationRequests, [2]);
    expect(tester.widget<OutlinedButton>(activate).onPressed, isNull);
    expect(controller.requests, readsBeforeActivation);
    expect(activeBadge(1), findsOneWidget);
    expect(activeBadge(2), findsNothing);
    expect(find.text('Active Profile · Default'), findsOneWidget);
    expect(find.text('00:00:05'), findsOneWidget);

    confirmation
        .completeError(const BleCommandException('Activation rejected'));
    await tester.pumpAndSettle();
    expect(find.text('Activation rejected'), findsOneWidget);
    expect(activeBadge(1), findsOneWidget);
    expect(find.text('Manage Schedules · Exam'), findsOneWidget);
    expect(find.text('00:00:05'), findsOneWidget);

    controller.activationReply = null;
    await tester.ensureVisible(activate);
    await tester.pumpAndSettle();
    await tester.tap(activate);
    await tester.pumpAndSettle();
    expect(controller.activationRequests, [2, 2]);
    expect(controller.activeId, 2);
    expect(controller.requests.reversed.take(3).toList().reversed,
        ['profiles', 'holidays', 'active']);
    expect(find.text('Active Profile · Exam'), findsOneWidget);
    expect(activeBadge(2), findsOneWidget);
    expect(activeBadge(1), findsNothing);
    expect(find.text('Bell Schedules · Exam'), findsOneWidget);
    expect(find.text('00:01:05'), findsOneWidget);

    controller.closed = true;
    final refresh = find.byTooltip('Refresh device plan');
    await tester.ensureVisible(refresh);
    await tester.pumpAndSettle();
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(find.text('Holiday / Vacation Active'), findsOneWidget);
    expect(find.text('Test Bell'), findsOneWidget);
  });

  testWidgets('required PIN form validates and waits for confirmation',
      (tester) async {
    final controller = _PinSetupController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: BleConnectionScreen(controller: controller, autoStartScan: false),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Set New Pairing PIN'), findsOneWidget);
    expect(find.text('Next Bell'), findsNothing);
    expect(controller.clockReads, 0);
    expect(controller.reads, 0);

    final fields = find.byType(TextFormField);
    expect(
        tester
            .widgetList<EditableText>(find.byType(EditableText))
            .every((field) => field.obscureText),
        isTrue);
    await tester.ensureVisible(find.text('Show PINs'));
    await tester.tap(find.text('Show PINs'));
    await tester.pump();
    expect(
        tester
            .widgetList<EditableText>(find.byType(EditableText))
            .any((field) => field.obscureText),
        isFalse);
    await tester.tap(find.text('Hide PINs'));
    await tester.pump();

    final change = find.text('Change PIN');
    await tester.enterText(fields.at(0), '000999');
    await tester.enterText(fields.at(1), '123456');
    await tester.enterText(fields.at(2), '123456');
    await tester.ensureVisible(change);
    await tester.tap(change);
    await tester.pumpAndSettle();
    expect(find.text('Choose a PIN other than the default.'), findsOneWidget);
    expect(controller.sentPins, isEmpty);

    await tester.enterText(fields.at(1), '001237');
    await tester.enterText(fields.at(2), '001238');
    await tester.ensureVisible(change);
    await tester.tap(change);
    await tester.pumpAndSettle();
    expect(find.text('The new PINs must match.'), findsOneWidget);
    expect(controller.sentPins, isEmpty);

    await tester.enterText(fields.at(2), '001237');
    await tester.ensureVisible(change);
    await tester.tap(change);
    await tester.pump();
    expect(controller.sentPins, ['000999', '001237']);
    expect(find.text('Pairing PIN saved'), findsNothing);
    expect(
        tester
            .widgetList<EditableText>(find.byType(EditableText))
            .every((field) => field.controller.text.isEmpty),
        isTrue);
    controller.confirmation.complete();
    await tester.pump();
    expect(find.text('Pairing PIN saved'), findsOneWidget);
    expect(find.text('Next Bell'), findsNothing);
    expect(controller.reads, 0);
  });
}

class _PinSetupController extends _DashboardController {
  final sentPins = <String>[];
  final confirmation = Completer<void>();
  bool _pinSaved = false;

  @override
  bool get isDeviceReady => false;

  @override
  bool get pinChangeRequired => !_pinSaved;

  @override
  bool get isPinRestarting => _pinSaved;

  @override
  bool get needsPinReconnect => _pinSaved;

  @override
  Future<void> changePairingPin(String currentPin, String newPin) async {
    sentPins.addAll([currentPin, newPin]);
    await confirmation.future;
    _pinSaved = true;
    notifyListeners();
  }
}

class _ProfileDashboardController extends _DashboardController {
  final requests = <String>[];
  final activationRequests = <int>[];
  Future<void>? activationReply;
  int activeId = 1;
  bool closed = false;

  @override
  Future<DeviceProfiles> getProfiles() async {
    requests.add('profiles');
    return DeviceProfiles(activeId: activeId, items: const [
      DeviceProfile(id: 1, name: 'Default', scheduleCount: 1),
      DeviceProfile(id: 2, name: 'Exam', scheduleCount: 1),
      DeviceProfile(id: 3, name: 'Archived', enabled: false),
    ]);
  }

  @override
  Future<List<BellClosure>> getHolidays() async {
    requests.add('holidays');
    return [
      if (closed) BellClosure.holiday(id: 1, name: 'Holiday', dates: [clock!]),
    ];
  }

  @override
  Future<List<BellSchedule>> getSchedules(
      {int? profileId, bool all = false}) async {
    final id = profileId ?? activeId;
    requests.add(profileId == null ? 'active' : 'profile $id');
    return [
      BellSchedule(
          id: id,
          profileId: id,
          name: id == 1 ? 'Assembly' : 'Exam Bell',
          type: BellScheduleType.weekly,
          days: const {3},
          hour: 14,
          minute: id == 1 ? 5 : 6,
          durationMilliseconds: 3000,
          enabled: true),
    ];
  }

  @override
  Future<void> activateProfile(int id) async {
    activationRequests.add(id);
    await activationReply;
    activeId = id;
  }
}

class _DashboardController extends BleController {
  List<RecentDevice> saved = const [];
  DateTime? clock = DateTime.utc(2026, 11, 25, 14, 4, 55);
  Future<List<BellSchedule>>? nextRead;
  String scheduleName = 'Assembly';
  int reads = 0;
  int clockReads = 0;
  int scans = 0;
  bool connected = true;
  bool scanning = false;
  bool deleted = false;
  bool enabled = true;
  var toggleReply = Completer<void>();
  final deleteReply = Completer<void>();
  bool? requestedEnabled;
  int? deletedId;

  @override
  BleConnectionStatus get status => connected
      ? BleConnectionStatus.connected
      : (scanning
          ? BleConnectionStatus.scanning
          : BleConnectionStatus.disconnected);

  @override
  String get statusLabel =>
      connected ? 'Connected' : (scanning ? 'Scanning' : 'Disconnected');

  @override
  bool get isDeviceReady => connected;

  @override
  List<RecentDevice> get recentDevices => saved;

  @override
  bool get canDisconnect => connected;

  @override
  List<DiscoveredDevice> get devices => [
        _device(BleProfile.deviceName, 'bell'),
        _device('Nearby sensor', 'sensor'),
      ];

  DiscoveredDevice _device(String name, String id) => DiscoveredDevice(
        id: id,
        name: name,
        serviceData: const {},
        manufacturerData: Uint8List(0),
        rssi: -43,
        serviceUuids: const [],
      );

  @override
  DiscoveredDevice? get selectedDevice => connected ? devices.first : null;

  @override
  Future<void> startScan({bool preserveError = false}) async {
    scans++;
    scanning = true;
    notifyListeners();
  }

  @override
  Future<void> connect(DiscoveredDevice device) async {
    connected = true;
    scanning = false;
    notifyListeners();
  }

  void loseConnection() {
    connected = false;
    notifyListeners();
  }

  @override
  Future<void> disconnect() async => loseConnection();

  @override
  DateTime? get currentRtcTime => clock;

  @override
  String? get rtcError =>
      clockReads > 0 ? 'The ESP32 RTC is unavailable.' : null;

  @override
  Future<void> getRtcTime() async {
    clockReads++;
    notifyListeners();
  }

  @override
  Future<List<BellSchedule>> getSchedules(
      {int? profileId, bool all = false}) async {
    reads++;
    final pending = nextRead;
    nextRead = null;
    if (pending != null) return pending;
    return deviceSchedules;
  }

  List<BellSchedule> get deviceSchedules => [
        if (!deleted)
          BellSchedule(
            id: 1,
            name: scheduleName,
            type: BellScheduleType.weekly,
            days: const {3},
            hour: 14,
            minute: 5,
            durationMilliseconds: 1500,
            enabled: enabled,
          ),
      ];

  @override
  Future<void> deleteSchedule(int id) async {
    deletedId = id;
    await deleteReply.future;
    deleted = true;
  }

  @override
  Future<void> setScheduleEnabled(int id, bool enabled) async {
    requestedEnabled = enabled;
    await toggleReply.future;
    this.enabled = enabled;
  }
}
