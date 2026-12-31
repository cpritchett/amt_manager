import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/providers/device_provider.dart';
import 'package:amt_manager/screens/device_detail_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const uuid = 'aabbccdd-1234-4321-aaaa-bbccddeeff00';
  const mac = '02:00:00:00:00:01';
  test('older relay and saved records do not show a MAC as a UUID', () {
    final device = AmtDevice.fromJson({'id': 'amt-1234', 'uuid': mac});
    expect(device.uuid, isEmpty);
    expect(device.macAddress, mac);
    expect(AmtDevice.fromJson({'id': 'amt-1234'}).uuid, isEmpty);
  });

  testWidgets('details keep the device ID, UUID and MAC separate after saving',
      (tester) async {
    tester.view.physicalSize = const Size(1180, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final saved = AmtDevice.fromJson({
      'id': 'amt-1234',
      'name': 'Atlas',
      'ipAddress': '192.0.2.10',
      'uuid': uuid,
      'macAddress': mac,
      'amtVersion': '16.1'
    }).copyWith(isOnline: true);
    final device = AmtDevice.fromJson(saved.toJson());
    expect(device.id, 'amt-1234');
    await tester.pumpWidget(ProviderScope(
        overrides: [demoModeProvider.overrideWithValue(true)],
        child: MaterialApp(home: DeviceDetailScreen(device: device))));
    await tester.pumpAndSettle();
    expect(find.text('UUID'), findsOneWidget);
    expect(find.text(uuid), findsOneWidget);
    expect(find.text('MAC address'), findsOneWidget);
    expect(find.text(mac), findsOneWidget);
  });
}
