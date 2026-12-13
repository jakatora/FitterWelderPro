import 'package:cut_list_app/features/pid_model/pid_model_page.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/test_database.dart';

class _RetryPicker extends FilePicker {
  int attempts = 0;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    attempts++;
    if (attempts == 1) throw PlatformException(code: 'unavailable');
    if (attempts == 2) {
      return FilePickerResult(
          [PlatformFile(name: 'arkusz.XML', size: 17 * 1024 * 1024)]);
    }
    return null;
  }
}

void main() {
  useTestDatabase();
  testWidgets(
      'błąd wyboru pliku i przekroczony rozmiar XML mają odrębne komunikaty, a anulowanie usuwa poprzedni błąd',
      (t) async {
    FilePicker.platform = _RetryPicker();
    await t.pumpWidget(AppLanguageScope(
      controller: AppLanguageController(AppLanguage.pl),
      child: MaterialApp(theme: buildAppTheme(), home: const PidModelPage()),
    ));
    Future<void> idle() async {
      await flushTestDatabase(t);
      await t.pumpAndSettle();
    }

    await idle();
    final open = find.text('Wczytaj rysunek');
    await t.tap(open);
    await idle();
    expect(find.textContaining('okna wyboru pliku'), findsOneWidget);
    expect(find.textContaining('hasła'), findsNothing);
    await t.tap(open);
    await idle();
    expect(find.textContaining('XML do 16\u00a0MB'), findsOneWidget);
    expect(find.textContaining('megapikseli'), findsNothing);
    await t.tap(open);
    await idle();
    expect(find.textContaining('XML do 16\u00a0MB'), findsNothing);
    expect(open.hitTestable(), findsOneWidget);
  });
}
