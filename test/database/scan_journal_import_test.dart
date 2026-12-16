import 'package:cut_list_app/database/db.dart';
import 'package:cut_list_app/database/project_dao.dart';
import 'package:cut_list_app/database/weld_journal_dao.dart';
import 'package:cut_list_app/domain/weld_journal/scan_journal_import.dart';
import 'package:cut_list_app/domain/weld_journal/weld_entry.dart';
import 'package:cut_list_app/models/project.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import '../support/test_database.dart';

void main() {
  useTestDatabase();
  test(
      'session change during the first weld history write rolls back the ISO import',
      () async {
    final original = AccountService.instance;
    final client = MockClient((_) async => http.Response('{}', 500));
    final next = AccountService.forTesting(client);
    var switched = false;
    final interrupted = WeldJournalDao(newId: () {
      switched = true;
      AccountService.instance = next;
      return 'first-history';
    });
    final project = Project(
        id: 'p',
        name: 'P',
        materialGroup: 'SS',
        diameterMm: 114.3,
        wallThicknessMm: 3.05,
        currentDiameterMm: 114.3,
        stockLengthMm: 6000,
        sawKerfMm: 1,
        gapMm: 0,
        createdAt: 1,
        updatedAt: 1);
    final plan = WeldJournalImport('ISO-12',
        skipped: const [],
        repeated: const [],
        unlinked: const [],
        toInsert: [
          WeldEntry(
              id: 'a',
              projectId: project.id,
              weldNo: 'FW-1',
              projectName: 'P',
              pipeName: '',
              material: '',
              od: '',
              t: '',
              method: '',
              welder: '',
              date: '',
              notes: '',
              isoDrawing: 'ISO-12',
              status: WeldStatus.pending)
        ]);
    Future<void> save(WeldJournalDao dao) =>
        ProjectDao().insertWithSegments(project, const [],
            journal: (dao: dao, plan: plan, stamp: '  TEST  '));
    try {
      await expectLater(save(interrupted), throwsA(isA<AccountException>()));
      expect(switched, isTrue);
    } finally {
      AccountService.instance = original;
      next.dispose();
      client.close();
    }
    final db = await AppDatabase.get();
    for (final table in [
      'projects',
      'segments',
      'weld_journal',
      'weld_journal_history'
    ]) {
      expect(await db.query(table), isEmpty, reason: table);
    }
    final journal = WeldJournalDao();
    await save(journal);
    expect((await journal.history('a')).single.byStamp, 'TEST');
    expect((await journal.getById('a'))!.projectId, project.id);
  });
}
