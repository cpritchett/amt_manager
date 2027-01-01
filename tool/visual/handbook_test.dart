// Run with --update-goldens to write the handbook images. No device or relay.
import 'package:amt_manager/demo.dart';
import 'package:amt_manager/widgets/saved_views.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fonts.dart';

Future<void> tap(WidgetTester t, Finder finder) async {
  await t.ensureVisible(finder);
  await t.pumpAndSettle();
  await t.tap(finder);
  await t.pumpAndSettle();
}

Future<void> savedViews(WidgetTester t) async {
  Future<void> item(String label) =>
      tap(t, find.widgetWithText(MenuItemButton, label));
  Future<void> save(String name) async {
    await t.enterText(find.byType(TextFormField), name);
    await tap(t, find.text('Save'));
  }

  await tap(t, find.byTooltip('Filter by management profile'));
  await item('Intel AMT');
  await tap(t, find.byTooltip('Filter by KVM availability'));
  await item('KVM enabled');
  await tap(t, find.text('Save view'));
  await save('Remote consoles');
  final views = find.byType(SavedViewsButton);
  await tap(t, views);
  await item('Make default');
  await tap(t, find.text('Manual  2'));
  await tap(t, views);
  await item('Save as new view…');
  await save('Media lab');
  await tap(t, views);
  expect(find.text('Show default view'), findsOneWidget);
}

void main() {
  useSdkFonts();
  const desktop = Size(1140, 760);
  const phone = Size(390, 844);
  for (final (name, size) in [
    ('inventory', desktop),
    ('device', const Size(390, 780)),
    ('standard', const Size(1140, 810)),
    ('views', phone),
    ('kvm', desktop),
    ('fleet', const Size(1140, 850)),
    ('lab', const Size(1140, 840)),
  ]) {
    testWidgets('Handbook · $name', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      t.platformDispatcher.platformBrightnessTestValue =
          size.width == phone.width ? Brightness.dark : Brightness.light;
      addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
      const frame = ValueKey('frame');
      await t
          .pumpWidget(const RepaintBoundary(key: frame, child: OfflineDemo()));
      await t.pumpAndSettle();

      Future<void> press(String label) => tap(t, find.text(label));
      switch (name) {
        case 'inventory':
          expect(find.text('Check devices'), findsOneWidget);
          expect(find.text('Boot options'), findsOneWidget);
        case 'device':
          await press('Atlas');
          expect(find.text('Script preview'), findsOneWidget);
        case 'standard':
          await press('Beacon');
          expect(find.text('Unavailable on Standard Manageability'),
              findsOneWidget);
        case 'views':
          await savedViews(t);
        case 'kvm':
          await press('Atlas');
          await press('KVM');
          await press('Start KVM');
          await press('Keyboard');
          await press('Mouse');
          expect(find.text('Keyboard + mouse'), findsOneWidget);
        case 'fleet':
          await press('Check devices');
          await press('Hardware & events');
          await press('Select all');
          await press('Check selected (6)');
          // Leave rows collapsed so no wall-clock timestamps enter the image.
          expect(find.text('Retry unresolved (2)'), findsOneWidget);
        case 'lab':
          await press('Boot options');
          await press('Device lab');
          expect(find.text('Apply lab policy'), findsOneWidget);
      }
      await expectLater(
          find.byKey(frame), matchesGoldenFile('../../docs/images/$name.png'));
    });
  }
}
