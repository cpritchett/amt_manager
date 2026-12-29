import 'dart:io';

import 'package:amt_manager/demo.dart';
import 'package:amt_manager/main.dart' show navigatorKey;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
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

  for (final (name, size, brightness) in [
    ('desktop', const Size(1280, 800), Brightness.light),
    ('phone', const Size(390, 844), Brightness.dark),
  ]) {
    testWidgets('Offline console on $name', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.pumpWidget(
          const RepaintBoundary(key: ValueKey('frame'), child: OfflineDemo()));
      await tester.pumpAndSettle();
      navigatorKey.currentState!.pushNamed('/device/Atlas/kvm');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start KVM'));
      await tester.pumpAndSettle();
      expect(find.text('Start KVM'), findsNothing);
      expect(
          find.byWidgetPredicate((widget) =>
              widget is Semantics &&
              widget.properties.label == 'Notes content'),
          findsOneWidget);
      await expectLater(find.byKey(const ValueKey('frame')),
          matchesGoldenFile('goldens/console-$name.png'));
    });
  }
}
