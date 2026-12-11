import 'dart:io';

import 'package:flutter_driver/flutter_driver.dart';

Future<void> main() async {
  final driver = await FlutterDriver.connect();
  try {
    await driver.waitFor(find.byType('NavigationBar'),
        timeout: const Duration(seconds: 60));
    await driver.waitUntilFirstFrameRasterized();
    final directory =
        await Directory('cold-launch-evidence').create(recursive: true);
    final image = await driver.screenshot();
    await File('${directory.path}/first-screen.png').writeAsBytes(image);
  } finally {
    await driver.close();
  }
}
