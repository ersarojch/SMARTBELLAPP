import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bell_app/ble/ble_command_request.dart';
import 'package:smart_bell_app/ble/ble_controller.dart';
import 'package:smart_bell_app/ble/ble_profile.dart';
import 'package:smart_bell_app/ble/rtc_sync_request.dart';
import 'package:smart_bell_app/ble/rtc_time_request.dart';
import 'package:smart_bell_app/schedules/bell_schedule.dart';
import 'package:smart_bell_app/schedules/device_bell_plan.dart';
import 'package:smart_bell_app/schedules/bell_closure.dart';

const _reply = '{"status":"success","cmd":"GET_TIME","rtc_ready":true,'
    '"datetime":"2026-11-25T10:30:00"}';
const _bellCommand = '{"cmd":"TEST_BELL","duration":3000}';
const _bellReply =
    '{"status":"success","cmd":"TEST_BELL","message":"Manual LED test started"}';
const _syncCommand = '{"cmd":"SYNC_RTC","datetime":"2026-11-25T10:30:00"}';
const _syncReply = '{"status":"success","cmd":"SYNC_RTC"}';
const _securityCommand = '{"cmd":"GET_SECURITY_STATUS"}';
const _weeklySchedule = BellSchedule(
  id: 1,
  name: 'Morning Assembly',
  type: BellScheduleType.weekly,
  days: {3, 0, 1},
  hour: 9,
  minute: 0,
  durationMilliseconds: 3000,
  enabled: true,
);

void main() {
  test('subscribes to TX before writing GET_TIME to RX', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final ble = _FakeBle(notification: _reply, unrelatedReply: _bellReply);
    addTearDown(ble.notifications.close);

    final time = await RtcTimeRequest(ble, 'esp32').read();

    expect(time.date, '2026-11-25');
    expect(time.time, '10:30:00');
    expect(ble.events, ['mtu:247', 'subscribe', 'read', 'write', 'cancel']);
  });

  test('writes the full Test Bell command and waits for its own reply',
      () async {
    final ble = _FakeBle(
      expectedWrite: _bellCommand,
      notification: _bellReply,
      unrelatedReply: _reply,
    );
    addTearDown(ble.notifications.close);

    final result = await BleCommandRequest(
      ble,
      'esp32',
      'TEST_BELL',
      arguments: const {'duration': 3000},
    ).send();

    expect(result['cmd'], 'TEST_BELL');
    expect(result['status'], 'success');
    expect(ble.events.where((event) => event == 'write'), hasLength(1));
    expect(ble.events.where((event) => event == 'read'), hasLength(1));
  });

  test('captures local phone time only after TX subscription is ready',
      () async {
    final ble = _FakeBle(
      expectedWrite: _syncCommand,
      notification: _syncReply,
      unrelatedReply: _reply,
    );
    addTearDown(ble.notifications.close);

    final sentAt = await RtcSyncRequest(
      ble,
      'esp32',
      now: () {
        ble.events.add('clock');
        return DateTime(2026, 11, 25, 10, 30);
      },
    ).sync();

    expect(sentAt, DateTime(2026, 11, 25, 10, 30));
    expect(
      ble.events,
      ['mtu:247', 'subscribe', 'read', 'clock', 'write', 'cancel'],
    );
  });

  test('shows the ESP32 rejection while keeping the BLE connection', () async {
    final ble = _SequencedBle()
      ..respond = (command) => command['cmd'] == 'TEST_BELL'
          ? {'status': 'error', 'message': 'Bell is already ringing'}
          : null;
    final controller = await _connectScheduleController(ble);
    expect(controller.status, BleConnectionStatus.connected);

    await controller.testBell();

    expect(controller.bellResult,
        (message: 'Bell is already ringing', isError: true));
    expect(controller.status, BleConnectionStatus.connected);
    expect(controller.rtcError, isNull);
  });

  test('automatically syncs once per connection and refreshes RTC time',
      () async {
    final ble = _SequencedBle();
    final phoneTime = DateTime(2026, 11, 25, 10, 30);
    final controller = BleController(ble: ble, now: () => phoneTime);
    addTearDown(() async {
      controller.dispose();
      await ble.close();
    });

    await controller.connect(DiscoveredDevice(
      id: 'esp32',
      name: BleProfile.deviceName,
      serviceData: const {},
      manufacturerData: Uint8List(0),
      rssi: -55,
      serviceUuids: [BleProfile.serviceUuid],
    ));
    await _waitUntil(() => controller.rtcTime != null);

    expect(ble.writes, [_securityCommand, _syncCommand, '{"cmd":"GET_TIME"}']);
    expect(controller.lastSuccessfulSync, phoneTime);
    expect(controller.syncResult,
        (message: 'RTC synchronized automatically.', isError: false));
    expect(controller.rtcTime?.time, '10:30:00');

    ble.emitConnected();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(ble.writes, hasLength(3));
  });

  test('probes protected TX and gates commands until security succeeds',
      () async {
    final protectedRead = Completer<void>();
    final ble = _SequencedBle(protectedRead: protectedRead)
      ..securityReply = {'pin_change_required': true, 'reset_gpio': 25};
    final controller = await _connectSecurityController(ble);
    await _waitUntil(() => controller.isAuthenticating);
    expect(controller.isDeviceReady, isFalse);
    expect(ble.commands, isEmpty);
    await controller.getRtcTime();
    await controller.syncRtc();
    await controller.testBell();
    await expectLater(
        controller.getSchedules(), throwsA(isA<BleCommandException>()));
    expect(ble.commands, isEmpty);

    protectedRead.complete();
    await _waitUntil(() => controller.pinChangeRequired);
    expect(controller.isDeviceReady, isFalse);
    expect(controller.canChangePairingPin, isTrue);
    expect(ble.commands, [
      {'cmd': 'GET_SECURITY_STATUS'}
    ]);
  });

  test('fails closed on an unsuccessful protected characteristic read',
      () async {
    final protectedRead = Completer<void>();
    final ble = _SequencedBle(protectedRead: protectedRead);
    final controller = await _connectSecurityController(ble);
    await _waitUntil(() => controller.isAuthenticating);
    protectedRead.completeError(StateError('Android authentication failed'));
    await _waitUntil(
        () => controller.status == BleConnectionStatus.disconnected);
    expect(controller.errorMessage, contains('current pairing PIN'));
    expect(controller.isDeviceReady, isFalse);
    expect(ble.commands, isEmpty);
  });

  test('uses string PINs, hides firmware error details, and handles reboot',
      () async {
    final ble = _SequencedBle(chunkReplies: true)
      ..securityReply = {'pin_change_required': true};
    final controller = await _connectSecurityController(ble);
    await _waitUntil(() => controller.pinChangeRequired);
    const current = '001274';
    const next = '009218';
    ble.respond = (command) => {'status': 'error', 'message': '$current $next'};
    await expectLater(
        controller.changePairingPin(current, next),
        throwsA(
          isA<BleCommandException>().having(
              (e) => e.message,
              'message',
              allOf(contains('Check the current PIN'), isNot(contains(current)),
                  isNot(contains(next)))),
        ));
    expect(controller.pinChangeRequired, isTrue);
    expect(controller.needsPinReconnect, isFalse);

    final writesBefore = ble.commands.length;
    await expectLater(controller.changePairingPin(current, '123456'),
        throwsA(isA<BleCommandException>()));
    expect(ble.commands, hasLength(writesBefore));
    ble.respond = (command) => {'message': 'PIN staged; rebooting'};
    final pending = controller.changePairingPin(current, next);
    await expectLater(controller.changePairingPin(current, next),
        throwsA(isA<BleCommandException>()));
    await pending;
    expect(ble.commands.last,
        {'cmd': 'CHANGE_PIN', 'current_pin': current, 'new_pin': next});
    expect(ble.commands, hasLength(writesBefore + 1));
    expect(controller.isPinRestarting, isTrue);
    expect(controller.needsPinReconnect, isTrue);
    expect(controller.isDeviceReady, isFalse);
    expect(controller.canChangePairingPin, isFalse);
    ble.emitDisconnected();
    await _waitUntil(
        () => controller.status == BleConnectionStatus.disconnected);
    expect(controller.errorMessage, isNull);
    expect(controller.isWaitingToReconnect, isFalse);
    expect(controller.canStartScan, isFalse);
    expect(controller.needsPinReconnect, isTrue);
  });

  test('coalesces competing connects and rejects an incompatible GATT service',
      () async {
    final ble = _SequencedBle(compatible: false);
    final controller = BleController(ble: ble);
    addTearDown(() async {
      controller.dispose();
      await ble.close();
    });

    await Future.wait([
      controller.connect(_scheduleDevice()),
      controller.connect(_scheduleDevice()),
    ]);
    await _waitUntil(
        () => controller.canStartScan && controller.errorMessage != null);
    expect(ble.connectAttempts, 1);
    expect(controller.isDeviceReady, isFalse);
    expect(controller.selectedDevice, isNull);
    expect(controller.errorMessage, contains('compatible Smart Bell'));
    expect(ble.writes, isEmpty);
  });

  test('sends acknowledged multipart writes and accepts the matching save',
      () async {
    final beginAcknowledged = Completer<void>();
    final ble = _SequencedBle(beginAcknowledged: beginAcknowledged);
    final controller = await _connectScheduleController(ble);

    final saving = controller.addSchedule(_weeklySchedule);
    await _waitUntil(() => ble.writes.isNotEmpty);
    expect(ble.writes, ['@BEGIN']);
    expect(controller.isRunningCommand, isTrue);
    await expectLater(
      controller.addSchedule(_weeklySchedule),
      throwsA(isA<BleCommandException>()),
    );
    await controller.testBell();
    expect(ble.writes, ['@BEGIN']);
    beginAcknowledged.complete();
    await saving;

    final parts = ble.writes.sublist(1, ble.writes.length - 1);
    expect(parts, isNotEmpty);
    expect(parts.every((part) => utf8.encode(part).length <= 20), isTrue);
    expect(ble.writes.last, '@END');
    expect(jsonDecode(parts.join()), {
      'cmd': 'ADD_SCHEDULE',
      'id': 1,
      'name': 'Morning Assembly',
      'type': 'WEEKLY',
      'days': [0, 1, 3],
      'time': '09:00',
      'duration': 3000,
      'enabled': true,
    });
    expect(controller.isRunningCommand, isFalse);
  });

  test('reports the ESP32 duplicate-ID rejection and releases the command',
      () async {
    final ble = _SequencedBle(
      scheduleReply: '{"status":"error","cmd":"ADD_SCHEDULE",'
          '"id":1,"message":"Schedule ID already exists"}',
    );
    final controller = await _connectScheduleController(ble);

    await expectLater(
      controller.addSchedule(_weeklySchedule),
      throwsA(isA<BleCommandException>().having(
        (error) => error.message,
        'message',
        'Schedule ID already exists',
      )),
    );
    expect(controller.isDeviceReady, isTrue);
    expect(controller.isRunningCommand, isFalse);
  });

  test('stops a disconnected save and clears it before sync on reconnect',
      () async {
    final beginAcknowledged = Completer<void>();
    final ble = _SequencedBle(beginAcknowledged: beginAcknowledged);
    final controller = await _connectScheduleController(ble, autoSyncRtc: true);
    ble.writes.clear();
    final result = expectLater(
      controller.addSchedule(_weeklySchedule),
      throwsA(isA<BleCommandException>().having(
        (error) => error.message,
        'message',
        'Bluetooth disconnected during the schedule change.',
      )),
    );
    await _waitUntil(() => ble.writes.isNotEmpty);
    await controller.disconnect();
    beginAcknowledged.complete();
    await result;
    expect(ble.writes, ['@BEGIN']);
    expect(controller.isRunningCommand, isFalse);

    await controller.connect(_scheduleDevice());
    await _waitUntil(() => controller.rtcTime != null);
    expect(ble.writes, [
      '@BEGIN',
      '@CANCEL',
      _securityCommand,
      _syncCommand,
      '{"cmd":"GET_TIME"}'
    ]);
  });

  test('formats a date schedule with sorted dates and millisecond duration',
      () {
    final schedule = BellSchedule(
      id: 2,
      name: 'Exam Bell',
      type: BellScheduleType.dates,
      dates: {DateTime(2026, 12, 3), DateTime(2026, 12, 1)},
      hour: 10,
      minute: 30,
      durationMilliseconds: 5000,
      enabled: false,
    );
    expect(schedule.toCommandArguments(), {
      'id': 2,
      'name': 'Exam Bell',
      'type': 'DATES',
      'dates': ['2026-12-01', '2026-12-03'],
      'time': '10:30',
      'duration': 5000,
      'enabled': false,
    });
  });

  test('reads a complete list after truncation, including on refresh',
      () async {
    final response = _scheduleListReply(3);
    expect(utf8.encode(response).length, inInclusiveRange(245, 512));
    final ble = _SequencedBle()..scheduleList = response;
    final controller = await _connectScheduleController(ble);

    for (var attempt = 0; attempt < 2; attempt++) {
      final schedules = await controller.getSchedules();
      expect(schedules.map((schedule) => schedule.id), [1, 2, 3]);
      expect(schedules.first.durationSecondsText, '1.5');
      expect(schedules.first.days, {0, 1, 3});
    }
    expect(ble.writes, [
      '{"cmd":"GET_TIME"}',
      '{"cmd":"GET_SCHEDULES"}',
      '{"cmd":"GET_TIME"}',
      '{"cmd":"GET_SCHEDULES"}',
    ]);
  });

  test('rejects an oversized list when firmware re-notifies the old TX value',
      () async {
    final ble = _SequencedBle()..scheduleList = _scheduleListReply(1);
    final controller = await _connectScheduleController(ble);
    expect(await controller.getSchedules(), hasLength(1));

    ble.scheduleList = _scheduleListReply(20);
    expect(utf8.encode(ble.scheduleList!).length, greaterThan(512));
    await expectLater(
      controller.getSchedules(),
      throwsA(isA<BleCommandException>().having(
        (error) => error.message,
        'message',
        contains('did not respond in time'),
      )),
    );
  });

  test('rejects a JSON list with fewer schedules than the advertised count',
      () async {
    final ble = _SequencedBle()
      ..scheduleList =
          '{"status":"success","cmd":"GET_SCHEDULES","count":1,"schedules":[]}';
    final controller = await _connectScheduleController(ble);
    await expectLater(
      controller.getSchedules(),
      throwsA(isA<BleCommandException>().having(
        (error) => error.message,
        'message',
        contains('did not send a complete schedule list'),
      )),
    );
  });

  test('assembles all 20 schedules and reserves the command channel until DONE',
      () async {
    final nextAcknowledged = Completer<void>();
    final ble = _SequencedBle(
      chunkReplies: true,
      nextAcknowledged: nextAcknowledged,
    )..scheduleList = _scheduleListReply(20);
    final controller = await _connectScheduleController(ble);

    final pending = controller.getSchedules();
    await _waitUntil(() => ble.writes.contains('@NEXT'));
    expect(controller.isRunningCommand, isTrue);
    expect(ble.writes.last, '@NEXT');
    final writesBefore = ble.writes.length;
    await controller.getRtcTime();
    await expectLater(
        controller.deleteSchedule(1), throwsA(isA<BleCommandException>()));
    expect(ble.writes, hasLength(writesBefore));
    nextAcknowledged.complete();

    final schedules = await pending;
    expect(schedules.map((schedule) => schedule.id),
        List.generate(20, (i) => i + 1));
    expect(ble.writes.where((write) => write == '@NEXT'),
        hasLength(ble.dataFrames + 1));
    expect(ble.readCount, 2); // One baseline read per command, no fallback.
    expect(controller.isRunningCommand, isFalse);
  });

  test('preserves UTF-8 split between DATA payloads at a low MTU', () async {
    final response = utf8.encode(jsonEncode({
      'status': 'success',
      'cmd': 'GET_SCHEDULES',
      'count': 1,
      'schedules': [
        {..._weeklySchedule.toCommandArguments(), 'name': 'Café: East'},
      ],
    }));
    final ble = _SequencedBle(chunkReplies: true, mtu: 23)
      ..scheduleList = utf8.decode(response);
    final controller = await _connectScheduleController(ble);
    final boundary = response.indexOf(0xc3) + 1;
    final frames = [
      utf8.encode('@START:${response.length}'),
      ..._responseFrames(response.sublist(0, boundary), 20, includeDone: false),
    ];
    final firstSequence = frames.length;
    frames.addAll(_responseFrames(response.sublist(boundary), 20,
        sequence: firstSequence));
    ble.scheduleFrames = frames;

    final schedules = await controller.getSchedules();
    expect(schedules.single.name, 'Café: East');
    final begin = ble.writes.indexOf('@BEGIN');
    final end = ble.writes.indexOf('@END', begin);
    expect(jsonDecode(ble.writes.sublist(begin + 1, end).join()),
        {'cmd': 'GET_SCHEDULES'});
    expect(
        ble.writes.every((write) => utf8.encode(write).length <= 20), isTrue);
    await controller.getRtcTime();
    expect(controller.rtcTime?.time, '10:30:00');
  });

  for (final failure in [
    (
      name: 'an incorrect sequence',
      frames: ['@START:5', '@DATA:2:other'],
      message: 'expected 1, got 2',
    ),
    (
      name: 'a missing sequence',
      frames: ['@START:5', '@DATA::other'],
      message: 'missing its sequence number',
    ),
    (
      name: 'an incomplete byte count',
      frames: ['@START:5', '@DATA:1:β', '@DONE'],
      message: 'received 2 of 5 bytes',
    ),
    (
      name: 'invalid assembled JSON',
      frames: ['@START:3', '@DATA:1:bad', '@DONE'],
      message: 'invalid JSON',
    ),
    (
      name: 'an ESP32 error',
      frames: ['@START:10', '@ERROR:NO_RESPONSE'],
      message: 'NO_RESPONSE',
    ),
    (
      name: 'an ESP32 error before START',
      frames: ['@ERROR:TOO_LARGE'],
      message: 'TOO_LARGE',
    ),
    (
      name: 'a stalled transfer',
      frames: ['@START:10'],
      message: 'Timed out',
    ),
  ]) {
    test('rejects ${failure.name} and releases the command channel', () async {
      final ble = _SequencedBle(chunkReplies: true)
        ..scheduleFrames = failure.frames.map(utf8.encode).toList();
      final controller = await _connectScheduleController(ble);
      await expectLater(
        controller.getSchedules(),
        throwsA(isA<BleCommandException>().having(
          (error) => error.message,
          'message',
          contains(failure.message),
        )),
      );
      expect(controller.isRunningCommand, isFalse);
      await controller.getRtcTime();
      expect(controller.rtcTime?.time, '10:30:00');
    });
  }

  test('cancels a chunked response cleanly when Bluetooth disconnects',
      () async {
    final ble = _SequencedBle(chunkReplies: true)
      ..scheduleFrames = [utf8.encode('@START:10')];
    final controller = await _connectScheduleController(ble);
    final result = expectLater(
      controller.getSchedules(),
      throwsA(isA<BleCommandException>().having(
        (error) => error.message,
        'message',
        contains('disconnected'),
      )),
    );
    await _waitUntil(() => ble.writes.contains('@NEXT'));
    await controller.disconnect();
    await result;
    expect(ble.writes.where((write) => write == '@NEXT'), hasLength(1));
    expect(controller.isRunningCommand, isFalse);
  });

  test('updates type with the existing ID and sends minimal toggle and delete',
      () async {
    final ble = _SequencedBle();
    final controller = await _connectScheduleController(ble);
    await controller.updateSchedule(BellSchedule(
      id: 1,
      name: 'Exam Bell',
      type: BellScheduleType.dates,
      dates: {DateTime(2026, 12, 1)},
      hour: 14,
      minute: 5,
      durationMilliseconds: 1501,
      enabled: true,
    ));
    expect(ble.writes.first, '@BEGIN');
    expect(ble.writes.last, '@END');
    expect(jsonDecode(ble.writes.skip(1).take(ble.writes.length - 2).join()), {
      'cmd': 'UPDATE_SCHEDULE',
      'id': 1,
      'name': 'Exam Bell',
      'type': 'DATES',
      'dates': ['2026-12-01'],
      'time': '14:05',
      'duration': 1501,
      'enabled': true,
    });

    await controller.setScheduleEnabled(1, false);
    await controller.deleteSchedule(1);
    expect(ble.writes.reversed.take(2).toList().reversed.toList(), [
      '{"cmd":"UPDATE_SCHEDULE","id":1,"enabled":false}',
      '{"cmd":"DELETE_SCHEDULE","id":1}',
    ]);
  });

  test('loads chunked V1.7 profiles, closures, and a scoped schedule list',
      () async {
    final ble = _SequencedBle(chunkReplies: true, mtu: 23)
      ..respond = (command) => switch (command['cmd']) {
            'GET_PROFILES' => _profileReply,
            'GET_HOLIDAYS' => {
                'count': 2,
                'holidays': [
                  {
                    'id': 1,
                    'name': 'Holiday',
                    'type': 'HOLIDAY',
                    'enabled': true,
                    'dates': ['2026-12-25', '2026-12-26']
                  },
                  {
                    'id': 2,
                    'name': 'Vacation',
                    'type': 'VACATION',
                    'enabled': true,
                    'start_date': '2026-12-20',
                    'end_date': '2027-01-05'
                  },
                ],
              },
            'GET_SCHEDULES' => {
                'count': 1,
                'schedules': [_weeklySchedule.toCommandArguments()]
              },
            _ => null,
          };
    final controller = await _connectScheduleController(ble);
    final profiles = await controller.getProfiles();
    expect(profiles.active.id, 1);
    expect(profiles.totalSchedules, 2);
    expect(profiles.items.last.name, 'Exam');
    final holidays = await controller.getHolidays();
    expect(holidays.first.dates,
        [DateTime.utc(2026, 12, 25), DateTime.utc(2026, 12, 26)]);
    expect(holidays.last.covers(DateTime.utc(2027, 1, 5)), true);
    expect(holidays.last.covers(DateTime.utc(2027, 1, 6)), false);
    final scoped = await controller.getSchedules(profileId: 2);
    expect(scoped.single.profileId, 2);
    expect(ble.commands, [
      {'cmd': 'GET_PROFILES'},
      {'cmd': 'GET_HOLIDAYS'},
      {'cmd': 'GET_SCHEDULES', 'profile_id': 2},
    ]);
    expect(ble.dataFrames, greaterThan(3));
  });

  test('writes profile and closure changes and reports firmware rejections',
      () async {
    final ble = _SequencedBle(chunkReplies: true)
      ..respond = (command) => command['cmd'] == 'DELETE_PROFILE'
          ? {'status': 'error', 'message': 'Profile still contains schedules'}
          : {};
    final controller = await _connectScheduleController(ble);
    await controller.saveProfile(
        const DeviceProfile(id: 2, name: 'Exam', enabled: false),
        create: true);
    await controller.setProfileEnabled(2, true);
    await controller.activateProfile(2);
    await controller.saveHoliday(
        BellClosure.vacation(
          id: 1,
          name: 'Winter break',
          startDate: DateTime(2026, 12, 20),
          endDate: DateTime(2027, 1, 5),
        ),
        create: true);
    await controller.saveHoliday(
        BellClosure.holiday(
          id: 1,
          name: 'Holiday',
          dates: [DateTime(2026, 12, 25)],
        ),
        create: false);
    await controller.setHolidayEnabled(1, false);
    await controller.deleteHoliday(1);
    await controller.updateSchedule(_weeklySchedule.copyWith(profileId: 2));
    await expectLater(
        controller.deleteProfile(2),
        throwsA(
          isA<BleCommandException>().having(
              (e) => e.message, 'message', 'Profile still contains schedules'),
        ));
    expect(ble.commands, [
      {
        'cmd': 'ADD_PROFILE',
        'id': 2,
        'name': 'Exam',
        'description': '',
        'enabled': false
      },
      {'cmd': 'UPDATE_PROFILE', 'id': 2, 'enabled': true},
      {'cmd': 'SET_ACTIVE_PROFILE', 'id': 2},
      {
        'cmd': 'ADD_HOLIDAY',
        'id': 1,
        'name': 'Winter break',
        'type': 'VACATION',
        'start_date': '2026-12-20',
        'end_date': '2027-01-05',
        'enabled': true
      },
      {
        'cmd': 'UPDATE_HOLIDAY',
        'id': 1,
        'name': 'Holiday',
        'type': 'HOLIDAY',
        'dates': ['2026-12-25'],
        'enabled': true
      },
      {'cmd': 'UPDATE_HOLIDAY', 'id': 1, 'enabled': false},
      {'cmd': 'DELETE_HOLIDAY', 'id': 1},
      {
        'cmd': 'UPDATE_SCHEDULE',
        ..._weeklySchedule.copyWith(profileId: 2).toCommandArguments()
      },
      {'cmd': 'DELETE_PROFILE', 'id': 2},
    ]);
  });

  test('copies schedules with device-wide free IDs and reports partial copy',
      () async {
    final ble = _SequencedBle(chunkReplies: true)
      ..respond = (command) => switch (command['cmd']) {
            'GET_PROFILES' => _profileReply,
            'GET_SCHEDULES' => {
                'count': 2,
                'schedules': [
                  _weeklySchedule.copyWith(profileId: 1).toCommandArguments(),
                  _weeklySchedule
                      .copyWith(id: 3, profileId: 1)
                      .toCommandArguments(),
                ],
              },
            'ADD_SCHEDULE' when command['id'] == 4 => {
                'status': 'error',
                'message': 'Flash write failed'
              },
            _ => {},
          };
    final controller = await _connectScheduleController(ble);
    await expectLater(
        controller.copyProfile(1),
        throwsA(
          isA<BleCommandException>().having(
              (e) => e.message,
              'message',
              allOf(contains('confirmed 1 of 2'),
                  contains('Flash write failed'))),
        ));
    expect(ble.commands.take(4), [
      {'cmd': 'GET_PROFILES'},
      {'cmd': 'GET_SCHEDULES', 'profile_id': 1},
      {'cmd': 'GET_SCHEDULES', 'all': true},
      {
        'cmd': 'ADD_PROFILE',
        'id': 3,
        'name': 'Default (copy)',
        'description': '',
        'enabled': true
      },
    ]);
    expect(
        ble.commands.skip(4).map((command) =>
            [command['cmd'], command['id'], command['profile_id']]),
        [
          ['ADD_SCHEDULE', 2, 3],
          ['ADD_SCHEDULE', 4, 3],
        ]);
  });

  test('reads the complete TX reply after a truncated notification', () async {
    final ble = _FakeBle(notification: _reply.substring(0, 20));
    addTearDown(ble.notifications.close);

    final time = await RtcTimeRequest(ble, 'esp32').read();

    expect(time.time, '10:30:00');
    expect(ble.events.where((event) => event == 'read'), hasLength(2));
  });

  test('rejects a stale stored reply after a truncated notification', () async {
    final ble = _FakeBle(
      notification: _reply.substring(0, 20),
      before: _reply,
    );
    addTearDown(ble.notifications.close);

    await expectLater(
        RtcTimeRequest(ble, 'esp32').read(), throwsFormatException);
  });

  test('reports when the ESP32 RTC is unavailable', () {
    final response = utf8.encode(
      '{"status":"success","cmd":"GET_TIME","rtc_ready":false}',
    );
    expect(
        () => RtcTime.fromResponse(response), throwsA(isA<RtcTimeException>()));
  });

  test('rejects invalid calendar dates in a GET_TIME reply', () {
    final response = utf8.encode(_reply.replaceFirst('11-25', '02-30'));
    expect(() => RtcTime.fromResponse(response), throwsFormatException);
  });
}

const _profileReply = {
  'active_profile_id': 1,
  'count': 2,
  'profiles': [
    {
      'id': 1,
      'name': 'Default',
      'description': '',
      'enabled': true,
      'schedule_count': 2
    },
    {
      'id': 2,
      'name': 'Exam',
      'description': '',
      'enabled': true,
      'schedule_count': 0
    },
  ],
};

String _scheduleListReply(int count) => jsonEncode({
      'status': 'success',
      'cmd': 'GET_SCHEDULES',
      'count': count,
      'schedules': [
        for (var index = 1; index <= count; index++)
          {
            ..._weeklySchedule.toCommandArguments(),
            'id': index,
            'duration': 1500
          },
      ],
    });

List<List<int>> _responseFrames(List<int> bytes, int frameSize,
    {int sequence = 1, bool includeDone = true}) {
  final frames = <List<int>>[];
  var offset = 0;
  while (offset < bytes.length) {
    final prefix = utf8.encode('@DATA:${sequence++}:');
    final chunk = bytes.skip(offset).take(frameSize - prefix.length).toList();
    frames.add([...prefix, ...chunk]);
    offset += chunk.length;
  }
  if (includeDone) frames.add(utf8.encode('@DONE'));
  return frames;
}

Future<BleController> _connectScheduleController(
  _SequencedBle ble, {
  bool autoSyncRtc = false,
}) async {
  final controller = BleController(
    ble: ble,
    autoSyncRtc: autoSyncRtc,
    now: () => DateTime(2026, 11, 25, 10, 30),
  );
  addTearDown(() async {
    controller.dispose();
    await ble.close();
  });
  await controller.connect(_scheduleDevice());
  await _waitUntil(
    () => controller.isDeviceReady && !controller.isRunningCommand,
  );
  ble.writes.clear();
  ble.commands.clear();
  ble.readCount = 0;
  ble.dataFrames = 0;
  return controller;
}

Future<BleController> _connectSecurityController(_SequencedBle ble) async {
  final controller = BleController(ble: ble);
  addTearDown(() async {
    controller.dispose();
    await ble.close();
  });
  await controller.connect(_scheduleDevice());
  return controller;
}

DiscoveredDevice _scheduleDevice() => DiscoveredDevice(
      id: 'esp32',
      name: BleProfile.deviceName,
      serviceData: const {},
      manufacturerData: Uint8List(0),
      rssi: -55,
      serviceUuids: [BleProfile.serviceUuid],
    );

Future<void> _waitUntil(bool Function() condition) async {
  for (var attempt = 0; attempt < 1000; attempt++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  fail('Timed out waiting for the asynchronous BLE operation.');
}

class _FakeBle implements FlutterReactiveBle {
  _FakeBle({
    required this.notification,
    this.before = '{"status":"ready"}',
    this.expectedWrite = '{"cmd":"GET_TIME"}',
    this.unrelatedReply,
  });

  final String notification;
  final String before;
  final String expectedWrite;
  final String? unrelatedReply;
  final events = <String>[];
  final connection = StreamController<ConnectionStateUpdate>();
  bool _wrote = false;
  late final notifications = StreamController<List<int>>(
    onListen: () => events.add('subscribe'),
    onCancel: () => events.add('cancel'),
  );

  @override
  Stream<ConnectionStateUpdate> connectToDevice({
    required String id,
    Map<Uuid, List<Uuid>>? servicesWithCharacteristicsToDiscover,
    Duration? connectionTimeout,
  }) {
    connection.add(ConnectionStateUpdate(
      deviceId: id,
      connectionState: DeviceConnectionState.connected,
      failure: null,
    ));
    return connection.stream;
  }

  @override
  Future<Characteristic> resolveSingle(
      QualifiedCharacteristic characteristic) async {
    expect(characteristic.deviceId, 'esp32');
    expect(characteristic.serviceId, BleProfile.serviceUuid);
    if (characteristic.characteristicId == BleProfile.txCharacteristicUuid) {
      return _FakeCharacteristic(
        onSubscribe: () => notifications.stream,
        onRead: () {
          events.add('read');
          final bytes = utf8.encode(_wrote ? _reply : before);
          notifications.add(bytes);
          return bytes;
        },
      );
    }
    expect(characteristic.characteristicId, BleProfile.rxCharacteristicUuid);
    return _FakeCharacteristic(onWrite: (value) {
      events.add('write');
      expect(notifications.hasListener, isTrue);
      expect(utf8.decode(value), expectedWrite);
      _wrote = true;
      final unrelated = unrelatedReply;
      if (unrelated != null) notifications.add(utf8.encode(unrelated));
      notifications.add(utf8.encode(notification));
    });
  }

  @override
  Future<int> requestMtu({required String deviceId, required int mtu}) async {
    expect(deviceId, 'esp32');
    events.add('mtu:$mtu');
    return mtu;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeCharacteristic implements Characteristic {
  _FakeCharacteristic({this.onSubscribe, this.onRead, this.onWrite});

  final Stream<List<int>> Function()? onSubscribe;
  final FutureOr<List<int>> Function()? onRead;
  final FutureOr<void> Function(List<int>)? onWrite;

  @override
  bool get isReadable => onRead != null;

  @override
  bool get isNotifiable => onSubscribe != null;

  @override
  bool get isWritableWithResponse => onWrite != null;

  @override
  Stream<List<int>> subscribe() => onSubscribe!();

  @override
  Future<List<int>> read() async => onRead!();

  @override
  Future<void> write(List<int> value, {bool withResponse = true}) async {
    expect(withResponse, isTrue);
    await onWrite!(value);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SequencedBle implements FlutterReactiveBle {
  _SequencedBle({
    this.beginAcknowledged,
    this.nextAcknowledged,
    this.chunkReplies = false,
    this.compatible = true,
    this.mtu = 247,
    this.protectedRead,
    this.scheduleReply = '{"status":"success","cmd":"ADD_SCHEDULE","id":1}',
  });

  final Completer<void>? beginAcknowledged;
  final Completer<void>? nextAcknowledged;
  final bool chunkReplies;
  final bool compatible;
  final int mtu;
  final Completer<void>? protectedRead;
  Map<String, Object> securityReply = {'pin_change_required': false};
  final String scheduleReply;
  String? scheduleList;
  List<List<int>>? scheduleFrames;
  final connection = StreamController<ConnectionStateUpdate>.broadcast();
  final writes = <String>[];
  final commands = <Map<String, dynamic>>[];
  Map<String, Object>? Function(Map<String, dynamic>)? respond;
  final _notificationControllers = <StreamController<List<int>>>[];
  StreamController<List<int>>? _activeNotifications;
  List<int> _storedReply = utf8.encode('{"status":"ready"}');
  final _pendingFrames = <List<int>>[];
  int readCount = 0;
  int dataFrames = 0;
  int connectAttempts = 0;
  bool _receivingMultipart = false;
  bool _securityPending = true;
  bool _respondingToScheduleList = false;
  final _multipartPayload = StringBuffer();

  void emitConnected() {
    connection.add(const ConnectionStateUpdate(
      deviceId: 'esp32',
      connectionState: DeviceConnectionState.connected,
      failure: null,
    ));
  }

  void emitDisconnected() => connection.add(const ConnectionStateUpdate(
        deviceId: 'esp32',
        connectionState: DeviceConnectionState.disconnected,
        failure: null,
      ));

  Future<void> close() async {
    await connection.close();
    for (final notifications in _notificationControllers) {
      await notifications.close();
    }
  }

  @override
  Stream<ConnectionStateUpdate> connectToDevice({
    required String id,
    Map<Uuid, List<Uuid>>? servicesWithCharacteristicsToDiscover,
    Duration? connectionTimeout,
  }) {
    connectAttempts++;
    _securityPending = true;
    scheduleMicrotask(emitConnected);
    return connection.stream;
  }

  @override
  Future<Characteristic> resolveSingle(
    QualifiedCharacteristic characteristic,
  ) async {
    if (!compatible) throw StateError('Smart Bell service is missing');
    expect(characteristic.deviceId, 'esp32');
    expect(characteristic.serviceId, BleProfile.serviceUuid);
    if (characteristic.characteristicId == BleProfile.txCharacteristicUuid) {
      return _FakeCharacteristic(
        onSubscribe: () {
          late final StreamController<List<int>> notifications;
          notifications = StreamController<List<int>>(
            sync: true,
            onCancel: () {
              if (identical(_activeNotifications, notifications)) {
                _activeNotifications = null;
              }
            },
          );
          _notificationControllers.add(notifications);
          _activeNotifications = notifications;
          return notifications.stream;
        },
        onRead: () async {
          readCount++;
          if (_securityPending) await protectedRead?.future;
          _activeNotifications?.add(_storedReply);
          return _storedReply;
        },
      );
    }

    expect(characteristic.characteristicId, BleProfile.rxCharacteristicUuid);
    return _FakeCharacteristic(onWrite: (value) async {
      final payload = utf8.decode(value);
      writes.add(payload);
      if (payload == '@NEXT') {
        if (_respondingToScheduleList) await nextAcknowledged?.future;
        if (_pendingFrames.isNotEmpty) _notify(_pendingFrames.removeAt(0));
        return;
      }
      if (payload == '@BEGIN') {
        expect(_activeNotifications, isNotNull);
        _receivingMultipart = true;
        _multipartPayload.clear();
        if (!_securityPending) await beginAcknowledged?.future;
        return;
      }
      if (payload == '@CANCEL') {
        _receivingMultipart = false;
        return;
      }
      if (_receivingMultipart) {
        if (payload != '@END') {
          _multipartPayload.write(payload);
          return;
        }
        _receivingMultipart = false;
        final command =
            jsonDecode(_multipartPayload.toString()) as Map<String, dynamic>;
        if (!chunkReplies) {
          _activeNotifications?.add(utf8.encode(_reply));
          _activeNotifications?.add(utf8.encode(
            '{"status":"success","cmd":"ADD_SCHEDULE","id":9}',
          ));
        }
        _respond(command);
        return;
      }
      _respond(jsonDecode(payload) as Map<String, dynamic>);
    });
  }

  void _respond(Map<String, dynamic> command) {
    commands.add(command);
    final cmd = command['cmd'];
    final isList = cmd == 'GET_SCHEDULES';
    _respondingToScheduleList = isList;
    final programmedFrames = isList ? scheduleFrames : null;
    _pendingFrames.clear();
    if (programmedFrames != null) {
      _pendingFrames.addAll(programmedFrames.skip(1));
      _notify(programmedFrames.first);
      return;
    }
    if (cmd == 'GET_SECURITY_STATUS') _securityPending = false;
    final custom =
        cmd == 'GET_SECURITY_STATUS' ? securityReply : respond?.call(command);
    final reply = custom != null
        ? jsonEncode({
            'status': 'success',
            'cmd': command['cmd'],
            if (command['id'] != null) 'id': command['id'],
            ...custom,
          })
        : switch (command['cmd']) {
            'SYNC_RTC' => _syncReply,
            'GET_TIME' => _reply,
            'GET_SCHEDULES' => scheduleList!,
            'ADD_SCHEDULE' => scheduleReply,
            'UPDATE_SCHEDULE' || 'DELETE_SCHEDULE' => _mutationReply(command),
            _ => throw StateError('Unexpected command: ${command['cmd']}'),
          };
    final bytes = utf8.encode(reply);
    final frameSize = mtu < 103 ? mtu - 3 : 100;
    if (chunkReplies && bytes.length > frameSize) {
      _pendingFrames.addAll(_responseFrames(bytes, frameSize));
      dataFrames += _pendingFrames.length - 1;
      _notify(utf8.encode('@START:${bytes.length}'));
    } else if (isList && !chunkReplies) {
      // Model older firmware that retains the previous TX on oversized lists.
      if (bytes.length <= 512) _storedReply = bytes;
      _activeNotifications?.add(_storedReply.take(244).toList());
    } else {
      _notify(bytes);
    }
  }

  void _notify(List<int> bytes) {
    _storedReply = bytes;
    _activeNotifications?.add(bytes);
  }

  String _mutationReply(Map<String, dynamic> command) => jsonEncode({
        'status': 'success',
        'cmd': command['cmd'],
        'id': command['id'],
      });

  @override
  Future<int> requestMtu({required String deviceId, required int mtu}) async {
    expect(deviceId, 'esp32');
    expect(mtu, 247);
    return this.mtu;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
