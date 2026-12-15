import 'package:shared_preferences/shared_preferences.dart';

import '../database/local_record_owner.dart';
import '../features/ideas/idea_service.dart';
import '../feedback/feedback_store.dart';
import 'legacy_voice_data.dart';
import 'owned_prefs.dart';

/// Freeze the local keys before requesting deletion. A late server reply must
/// clear the original account's retry copy even if a different user signed in.
Future<Future<void> Function()> prepareAccountCleanup() async {
  final owner = await LocalRecordOwner.capture();
  final clearLegacy = await LegacyVoiceData.prepareAccountDeletion();
  owner.requireCurrent();
  final key = OwnedPrefs.keyFor(IdeaService.draftKey, owner);
  Future<void> clearIdea() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey(key) && !await prefs.remove(key)) {
      throw StateError('Could not clear local idea');
    }
  }

  return () async {
    await Future.wait([
      clearLegacy(),
      clearIdea(),
      () async {
        if (!await FeedbackStore.instance.clearFor(owner)) {
          throw StateError('Could not clear private reports');
        }
      }()
    ]);
  };
}
