import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_bell_app/ble/recent_device_store.dart';
import 'package:smart_bell_app/schedules/legacy_draft_cleanup.dart';

const _draftKey = 'smart_bell_plan_v1.01%3A02%3A03%3A04%3A05%3A06';
const _marker = 'smart_bell_legacy_draft_cleanup_v1_complete';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('removes every per-device legacy draft and preserves other preferences',
      () async {
    final recent = RecentDevice(
      id: '01:02:03:04:05:06',
      name: 'SmartBell-01',
      lastConnectedAt: DateTime.utc(2026, 11, 25),
    );
    SharedPreferences.setMockInitialValues({
      _draftKey: '{"profiles":[],"closures":[]}',
      'smart_bell_plan_v1.other-device': 'unreadable draft data',
      'smart_bell_plan_v1_backup': 'unrelated preference',
      'recent_smart_bells_v1': [recent.encode()],
      'preferred_smart_bell': recent.id,
      'theme': 'dark',
    });

    await cleanLegacyBellDrafts();

    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getKeys(), {
      _marker,
      'smart_bell_plan_v1_backup',
      'recent_smart_bells_v1',
      'preferred_smart_bell',
      'theme',
    });
    expect(preferences.getBool(_marker), isTrue);
    expect(preferences.getString('preferred_smart_bell'), recent.id);
    expect(preferences.getString('theme'), 'dark');
    expect(preferences.getString('smart_bell_plan_v1_backup'),
        'unrelated preference');
    final restored = await const PreferencesRecentDeviceStore().load();
    expect(restored.single.encode(), recent.encode());
  });

  test('skips cleanup when the migration is already marked complete', () async {
    SharedPreferences.setMockInitialValues(
        {_marker: true, _draftKey: 'sentinel'});
    await cleanLegacyBellDrafts();
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString(_draftKey), 'sentinel');
  });
}
