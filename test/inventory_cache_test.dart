import 'dart:async';

import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/providers/device_provider.dart';
import 'package:amt_manager/providers/inventory_cache.dart';
import 'package:amt_manager/services/device_inventory.dart';
import 'package:amt_manager/widgets/device_inventory_section.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final device = AmtDevice(
      id: 'a',
      name: 'Atlas',
      ipAddress: '192.0.2.1',
      lastSeen: DateTime.utc(2026));
  test('cache separates connection identities and drops obsolete readings', () {
    final cache = InventoryCache();
    final snapshot = DeviceInventory.demo('16.1');
    cache.remember(device, snapshot, demo: false);
    expect(cache.lookup(device.copyWith(name: 'Renamed'), demo: false),
        same(snapshot));
    expect(cache.lookup(device, demo: true), isNull);
    for (final other in [
      device.copyWith(id: 'b'),
      device.copyWith(ipAddress: '192.0.2.2'),
      device.copyWith(httpsPort: 4443),
      device.copyWith(useTls: false),
      device.copyWith(certFingerprint: 'new')
    ]) {
      expect(cache.lookup(other, demo: false), isNull);
    }
    cache.forget(device.id);
    expect(cache.lookup(device, demo: false), isNull);
    for (var i = 0; i <= InventoryCache.capacity; i++) {
      cache.remember(device.copyWith(id: '$i'), snapshot, demo: false);
    }
    expect(cache.lookup(device.copyWith(id: '0'), demo: false), isNull);
    expect(cache.lookup(device.copyWith(id: '1'), demo: false), same(snapshot));
  });
  testWidgets(
      'returning to a device shows cached facts and events during a new read',
      (tester) async {
    var calls = 0;
    final pending = Completer<DeviceInventory>();
    final container = ProviderContainer(overrides: [
      demoModeProvider.overrideWithValue(true),
      inventoryProvider.overrideWith((ref, target) async {
        calls++;
        if (calls == 1) return DeviceInventory.demo('16.1');
        if (calls == 2) return pending.future;
        return DeviceInventory.demo('17.0');
      })
    ]);
    addTearDown(container.dispose);
    Future<void> visit(AmtDevice? target) async {
      await tester.pumpWidget(UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
              home: Scaffold(
                  body: SingleChildScrollView(
                      child: target == null
                          ? const SizedBox()
                          : DeviceInventorySection(device: target))))));
      await tester.pump();
    }

    await visit(device);
    await tester.pumpAndSettle();
    expect(find.text('16.1'), findsOneWidget);
    await visit(null);
    await tester.pumpAndSettle();
    await visit(device.copyWith(name: 'Renamed'));
    expect(calls, 2);
    expect(find.text('Updating hardware and events…'), findsOneWidget);
    expect(find.text('16.1'), findsOneWidget);
    expect(find.text('System boot'), findsOneWidget);
    pending.completeError(StateError('private details'));
    await tester.pumpAndSettle();
    expect(find.text('Showing the last available inventory.'), findsOneWidget);
    expect(find.text('16.1'), findsOneWidget);
    expect(find.textContaining('private details'), findsNothing);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('17.0'), findsOneWidget);
    expect(find.text('16.1'), findsNothing);
    expect(calls, 3);
  });
}
