import 'package:shared_preferences/shared_preferences.dart';

import '../database/local_record_owner.dart';
import '../features/ideas/idea_service.dart';
import '../feedback/feedback_consent.dart';
import '../feedback/feedback_uploader.dart';
import 'account_service.dart';
import 'legacy_voice_data.dart';
import 'owned_prefs.dart';

/// Do not create a new report ID for deletion. Drain any upload that might
/// still be assigning one, then bind both the request and cleanup to its owner.
Future<void> deleteAccountWithReports(
    AccountService account, String password, int revision) async {
  final owner = await LocalRecordOwner.capture();
  if (!identical(account, AccountService.instance) ||
      revision != account.sessionRevision ||
      owner.key == LocalRecordOwner.guest) {
    throw AccountException('Konto zmieniło się. / The account changed.');
  }
  await FeedbackUploader.instance.withUploadsPaused(() async {
    owner.requireCurrent();
    final clear = await prepareAccountCleanup(bound: owner);
    final String? id;
    try {
      id = await FeedbackConsent.instance.storedInstallId(owner: owner);
    } catch (_) {
      throw AccountException(
          'Nie udało się odczytać identyfikatora zgłoszeń. Konto nie zostało usunięte. / Could not read the report identifier. Your account was not deleted.');
    }
    owner.requireCurrent();
    await account.deleteAccount(password,
        expectedRevision: revision,
        feedbackId: id,
        clearDeletedAccountMemory: clear);
  });
}

/// Freeze the local keys before requesting deletion. A late server reply must
/// clear the original account's retry copy even if a different user signed in.
Future<Future<void> Function()> prepareAccountCleanup(
    {LocalRecordOwner? bound}) async {
  final owner = bound ?? await LocalRecordOwner.capture();
  owner.requireCurrent();
  return _cleanupFor(owner);
}

/// No session is restored for this operation. Only the exact account scope
/// saved after a successful server response may be drained on restart.
Future<void> resumeAccountCleanup(LocalRecordOwner owner) {
  if (owner.isCurrent || owner.key == LocalRecordOwner.guest) {
    throw StateError('Invalid cleanup scope');
  }
  return _cleanupFor(owner)();
}

Future<void> Function() _cleanupFor(LocalRecordOwner owner) {
  final clearLegacy = LegacyVoiceData.cleanupFor(owner);
  final key = OwnedPrefs.keyFor(IdeaService.draftKey, owner);
  Future<void> clearIdea() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    if (prefs.containsKey(key) && !await prefs.remove(key)) {
      throw StateError('Could not clear local idea');
    }
    await prefs.reload();
    if (prefs.containsKey(key)) {
      throw StateError('Could not clear local idea');
    }
  }

  return () async {
    await Future.wait([
      clearLegacy(),
      clearIdea(),
      () async {
        if (!await FeedbackConsent.instance.clearAll(owner: owner)) {
          throw StateError('Could not clear private reports');
        }
      }()
    ]);
  };
}
