import 'package:amt_manager/demo.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fonts.dart';

void main() {
  useSdkFonts();
  testWidgets('Desktop tabs in the offline demo', (tester) async {
    tester.view.physicalSize = const Size(1200, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const frame = ValueKey('frame');
    await tester
        .pumpWidget(const RepaintBoundary(key: frame, child: OfflineDemo()));
    await tester.pumpAndSettle();

    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.text('Atlas'));
    await tap(find.text('KVM'));
    await tap(find.text('Start KVM'));
    await tap(find.byTooltip('Open device'));
    await tap(find.text('Beacon'));
    await tap(find.text('Atlas'));
    expect(find.text('View only'), findsOneWidget);
    await expectLater(find.byKey(frame),
        matchesGoldenFile('../../docs/images/desktop-tabs.png'));
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
