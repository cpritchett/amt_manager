import 'package:amt_manager/demo.dart';
import 'package:amt_manager/main.dart' show navigatorKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fonts.dart';

void main() {
  useSdkFonts();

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
