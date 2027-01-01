import 'package:amt_manager/demo.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fonts.dart';

void main() {
  useSdkFonts();
  testWidgets('Consent on the sample Nightingale console', (tester) async {
    tester.view.physicalSize = const Size(390, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const frame = ValueKey('frame');
    await tester
        .pumpWidget(const RepaintBoundary(key: frame, child: OfflineDemo()));
    await tester.pumpAndSettle();
    for (final label in ['Nightingale', 'KVM', 'Start KVM', 'Request code']) {
      final button = find.text(label).first;
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }
    expect(find.byType(TextField), findsOneWidget);
    await expectLater(find.byKey(frame),
        matchesGoldenFile('../../docs/images/kvm-consent.png'));
  });
}
