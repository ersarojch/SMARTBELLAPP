import 'package:shared_preferences/shared_preferences.dart';

const _draftPrefix = 'smart_bell_plan_v1.';
const _cleanupCompleteKey = 'smart_bell_legacy_draft_cleanup_v1_complete';

Future<void> cleanLegacyBellDrafts() async {
  final preferences = await SharedPreferences.getInstance();
  if (preferences.get(_cleanupCompleteKey) == true) return;

  final draftKeys =
      preferences.getKeys().where((key) => key.startsWith(_draftPrefix));
  for (final key in draftKeys) {
    if (!await preferences.remove(key)) {
      throw StateError('Could not remove a legacy bell draft.');
    }
  }
  if (!await preferences.setBool(_cleanupCompleteKey, true)) {
    throw StateError('Could not mark legacy bell draft cleanup complete.');
  }
}
