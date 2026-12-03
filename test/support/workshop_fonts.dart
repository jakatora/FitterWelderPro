import 'package:cut_list_app/theme/app_theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Use the shipped font metrics for narrow-screen layout and gesture tests.
Future<void> loadWorkshopFonts() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await (FontLoader(kWorkshopFontFamily)
        ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))
        ..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf')))
      .load();
}
