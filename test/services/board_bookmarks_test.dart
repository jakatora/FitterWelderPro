import 'dart:async';

import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:cut_list_app/services/board_bookmarks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import '../support/test_account.dart';

class _Store extends InMemorySharedPreferencesStore {
  _Store() : super.empty();
  String fail = '';
  Completer<void>? writing;
  Completer<void>? resume;

  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (key.contains('board_saved_')) {
      if (fail == 'refused') return false;
      if (fail == 'lost') return true;
      if (fail == 'error') throw StateError('disk');
      if (writing != null) {
        writing!.complete();
        writing = null;
        await resume!.future;
      }
    }
    return super.setValue(type, key, value);
  }

  @override
  Future<bool> remove(String key) async {
    if (key.contains('board_saved_') && fail == 'lost') return true;
    return super.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LocalRecordOwner owner;
  late _Store disk;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    disk = _Store();
    SharedPreferencesStorePlatform.instance = disk;
    await seedGuestAccount();
    owner = await LocalRecordOwner.capture();
  });
  for (final failure in ['refused', 'lost', 'error']) {
    test('$failure during save does not turn a retry into the opposite action',
        () async {
      await BoardBookmarks.toggle(owner, 7);
      final before = BoardBookmarks.changed.value;
      disk.fail = failure;
      await expectLater(BoardBookmarks.toggle(owner, 9), throwsStateError);
      expect(BoardBookmarks.changed.value, before);
      expect(await BoardBookmarks.read(owner), [7]);
      disk.fail = '';
      await BoardBookmarks.toggle(owner, 9);
      expect(await BoardBookmarks.read(owner), [9, 7]);
      disk.fail = failure;
      await expectLater(BoardBookmarks.toggle(owner, 7), throwsStateError);
      expect(await BoardBookmarks.read(owner), [9, 7]);
      disk.fail = '';
      await BoardBookmarks.toggle(owner, 7);
      expect(await BoardBookmarks.read(owner), [9]);
    });
  }
  test(
      'repeating an explicit request after a lost reply preserves the intended state',
      () async {
    await BoardBookmarks.setSaved(owner, 7, true);
    await BoardBookmarks.setSaved(owner, 9, true);
    await BoardBookmarks.setSaved(owner, 7, true);
    expect(await BoardBookmarks.read(owner), [9, 7]);
    await BoardBookmarks.setSaved(owner, 9, false);
    await BoardBookmarks.setSaved(owner, 9, false);
    expect(await BoardBookmarks.read(owner), [7]);
  });
  test('a lost removal cannot confirm local data erasure', () async {
    await BoardBookmarks.toggle(owner, 17);
    disk.fail = 'lost';
    await expectLater(BoardBookmarks.clear(owner), throwsStateError);
    expect(await BoardBookmarks.read(owner), [17]);
    disk.fail = '';
    await BoardBookmarks.clear(owner);
    expect(await BoardBookmarks.read(owner), isEmpty);
  });
  test('overlapping writes keep the newest item first even with a slow store',
      () async {
    disk.writing = Completer<void>();
    final started = disk.writing!.future;
    disk.resume = Completer<void>();
    final first = BoardBookmarks.toggle(owner, 17);
    await started;
    final second = BoardBookmarks.toggle(owner, 18);
    await Future<void>.delayed(Duration.zero);
    disk.resume!.complete();
    await Future.wait([first, second]);
    await (await SharedPreferences.getInstance()).reload();
    expect(await BoardBookmarks.read(owner), [18, 17]);
  });
  test(
      'switching profile during a write does not deliver its result to a new owner',
      () async {
    disk.writing = Completer<void>();
    final started = disk.writing!.future;
    disk.resume = Completer<void>();
    final before = BoardBookmarks.changed.value;
    final first = BoardBookmarks.toggle(owner, 21);
    await started;
    await seedSignedInAccount();
    disk.resume!.complete();
    await expectLater(first, throwsA(isA<AccountException>()));
    expect(BoardBookmarks.changed.value, before);
    expect(
        await BoardBookmarks.read(await LocalRecordOwner.capture()), isEmpty);
    await seedGuestAccount();
    expect(await BoardBookmarks.read(await LocalRecordOwner.capture()), [21]);
  });
}
