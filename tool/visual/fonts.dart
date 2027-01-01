import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void useSdkFonts() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Use the pinned SDK's fonts instead of the square test glyphs or host fonts.
  setUpAll(() async {
    final root = Platform.environment['FLUTTER_ROOT']!;
    final fonts = '$root/bin/cache/artifacts/material_fonts';
    for (final (family, files) in [
      (
        'Roboto',
        ['Roboto-Regular.ttf', 'Roboto-Medium.ttf', 'Roboto-Bold.ttf']
      ),
      ('monospace', ['Roboto-Regular.ttf']),
      ('MaterialIcons', ['MaterialIcons-Regular.otf']),
    ]) {
      final loader = FontLoader(family);
      for (final file in files) {
        loader.addFont(
            File('$fonts/$file').readAsBytes().then(ByteData.sublistView));
      }
      await loader.load();
    }
  });
}
