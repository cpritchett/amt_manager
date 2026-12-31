import 'dart:async';
import 'package:amt_manager/services/device_inventory.dart';
import 'package:amt_manager/widgets/device_inventory_section.dart'
    show inventoryProvider;
import 'package:amt_manager/demo.dart';
import 'package:amt_manager/services/discovery_service.dart';
import 'package:amt_manager/services/discovery_run.dart';
import 'package:amt_manager/models/capabilities.dart';
import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/providers/capability_provider.dart';
import 'package:amt_manager/providers/device_provider.dart';
import 'package:amt_manager/screens/group_refresh_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Scan extends Fake implements DiscoveryService {
  final result = Completer<List<AmtDevice>>();
  int calls = 0;
  int stops = 0;
  @override
  Future<List<AmtDevice>> discover(
      {String? range, required String? relay, DiscoveryRun? run}) {
    calls++;
    run?.attach(() => stops++);
    return result.future;
  }
}

class _Saved extends DevicesNotifier {
  final rows = [
    for (var i = 1; i <= 3; i++)
      AmtDevice(
          id: 'id-$i',
          name: 'Saved $i',
          ipAddress: '192.0.2.$i',
          isManual: true,
          lastSeen: DateTime.utc(2025))
  ];
  @override
  DevicesState build() => DevicesState(devices: rows);
  void removeLast() => state = DevicesState(devices: rows.take(2).toList());
}

const verified = DeviceCapabilities(
    profile: ManagementProfile.amt, kvmState: Availability.enabled);
Future<void> _start(WidgetTester t, _Saved saved,
    Future<DeviceCapabilities> Function(AmtDevice) read) async {
  await t.pumpWidget(ProviderScope(overrides: [
    devicesProvider.overrideWith(() => saved),
    capabilitiesProvider.overrideWith((ref, d) => read(d)),
  ], child: MaterialApp(home: GroupRefreshScreen(devices: saved.rows))));
  await t.pumpAndSettle();
  await t.tap(find.text('Select all'));
  await t.pumpAndSettle();
  await t.tap(find.text('Check selected (3)'));
  await t.pumpAndSettle();
}

void main() {
  test('discard holds the scan slot and ignores late responses', () async {
    final scan = _Scan();
    final saved = _Saved();
    final container = ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(scan),
      devicesProvider.overrideWith(() => saved),
    ]);
    addTearDown(container.dispose);
    final pending = container.read(devicesProvider.notifier).refresh();
    expect(scan.calls, 1);
    saved.discardScan();
    saved.discardScan();
    expect(scan.stops, 1);
    await saved.refresh();
    expect(scan.calls, 1);
    scan.result.complete([]);
    await pending;
    expect(container.read(devicesProvider).devices, saved.rows);
    expect(container.read(devicesProvider).isLoading, isFalse);
  });

  test('disposing the inventory stops an outstanding scan', () async {
    final scan = _Scan();
    final container = ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(scan),
      devicesProvider.overrideWith(_Saved.new),
    ]);
    final pending = container.read(devicesProvider.notifier).refresh();
    container.dispose();
    expect(scan.stops, 1);
    scan.result.complete([]);
    await pending;
  });

  test('overlaps keep saved identity, pin and port, suppress duplicates', () {
    final rows = _Saved().rows;
    final other =
        rows[0].copyWith(name: 'Replacement', httpsPort: 9999, isOnline: true);
    final result = DevicesNotifier.mergeDevices(
        discovered: [other, rows[1], rows[1]],
        manual: [rows[0].copyWith(certFingerprint: "approved")]);
    expect(result, hasLength(2));
    expect(result.first.certFingerprint, 'approved');
    expect(result.first.name, 'Saved 1');
    expect(result.first.managementPort, 16993);
    expect(result.first.isOnline, isFalse);
    expect(result.first.isManual, isTrue);
  });
  testWidgets('only retry unknown checks, including offline responses',
      (t) async {
    final calls = <String>[];
    await _start(t, _Saved(), (device) async {
      calls.add(device.id);
      if (device.id == 'id-2') {
        return const DeviceCapabilities(profile: ManagementProfile.standard);
      }
      if (device.id == 'id-3' && calls.length == 3) {
        return const DeviceCapabilities();
      }
      return verified;
    });
    expect(calls, ['id-1', 'id-2', 'id-3']);
    expect(find.textContaining('No KVM'), findsOneWidget);
    expect(find.text('2 of 3 verified'), findsOneWidget);
    expect(find.text('2 verified · 1 unknown'), findsOneWidget);
    await t.tap(find.text('Retry unresolved (1)'));
    await t.pumpAndSettle();
    expect(calls, ['id-1', 'id-2', 'id-3', 'id-3']);
    expect(find.text('3 of 3 verified'), findsOneWidget);
  });
  testWidgets(
      'cancellation stops queued checks, retry excludes removed devices',
      (t) async {
    final saved = _Saved();
    final gate = Completer<DeviceCapabilities>();
    final calls = <String>[];
    await _start(t, saved, (device) {
      calls.add(device.id);
      return gate.future;
    });
    expect(calls, ['id-1']);
    await t.tap(find.text('Cancel remaining'));
    await t.pump();
    gate.complete(verified);
    await t.pumpAndSettle();
    expect(calls, ['id-1']);
    expect(find.textContaining('Cancelled'), findsNWidgets(2));
    expect(find.text('1 verified · 2 cancelled'), findsOneWidget);
    saved.removeLast();
    await t.pumpAndSettle();
    await t.tap(find.text('Retry unresolved (1)'));
    await t.pumpAndSettle();
    expect(calls, ['id-1', 'id-2']);
  });
  testWidgets('removed records never receive a queued check', (t) async {
    final saved = _Saved();
    final gate = Completer<DeviceCapabilities>();
    final calls = <String>[];
    await _start(t, saved, (device) {
      calls.add(device.id);
      return gate.future;
    });
    saved.removeLast();
    gate.complete(verified);
    await t.pumpAndSettle();
    expect(calls, ['id-1', 'id-2']);
    expect(find.textContaining('Skipped'), findsOneWidget);
  });
  testWidgets('review is limited to visible rows at phone width', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.reset);
    await t.pumpWidget(const OfflineDemo());
    await t.pumpAndSettle();
    await t.tap(find.text('Manual  2'));
    await t.pumpAndSettle();
    await t.tap(find.text('Check devices'));
    await t.pumpAndSettle();
    expect(find.text('Atlas'), findsNothing);
    expect(find.text('Nightingale'), findsOneWidget);
    expect(find.text('Workshop'), findsOneWidget);
    await t.tap(find.text('Select all'));
    await t.pumpAndSettle();
    expect(find.text('Check selected (2)'), findsOneWidget);
  });
  testWidgets(
      'search preserves selections and reveals hidden targets before dispatch',
      (t) async {
    final saved = _Saved();
    final calls = <String>[];
    await t.pumpWidget(ProviderScope(overrides: [
      devicesProvider.overrideWith(() => saved),
      capabilitiesProvider.overrideWith((ref, d) async {
        calls.add(d.id);
        return verified;
      }),
    ], child: MaterialApp(home: GroupRefreshScreen(devices: saved.rows))));
    await t.pumpAndSettle();
    Future<void> choose(String query) async {
      await t.enterText(find.byType(TextField), query);
      await t.pumpAndSettle();
      await t.tap(find.text('Select matches'));
      await t.pumpAndSettle();
    }

    await choose('192.0.2.1');
    await choose('saved 3');
    expect(find.text('Saved 1'), findsNothing);
    expect(find.text('Check selected (2)'), findsNothing);
    await t.tap(find.text('Review selected (2)'));
    await t.pumpAndSettle();
    expect(calls, isEmpty);
    expect(find.text('Saved 1'), findsOneWidget);
    await t.tap(find.text('Check selected (2)'));
    await t.pumpAndSettle();
    expect(calls, ['id-1', 'id-3']);
  });

  testWidgets(
      'inventory distinguishes unsupported, partial and failed reads and retries only failures',
      (t) async {
    final saved = _Saved();
    final calls = <String>[];
    final good = DeviceInventory.demo('16.1');
    await t.pumpWidget(ProviderScope(overrides: [
      devicesProvider.overrideWith(() => saved),
      inventoryProvider.overrideWith((ref, d) async {
        calls.add(d.id);
        if (calls.length > 3) return good;
        if (d.id == 'id-3') throw StateError('private detail');
        return DeviceInventory(
            good.origin,
            good.at,
            good.hardware,
            good.boot,
            [],
            d.id == 'id-1' ? 'Event log unsupported' : 'Event log read failed');
      }),
    ], child: MaterialApp(home: GroupRefreshScreen(devices: saved.rows))));
    await t.pumpAndSettle();
    for (final label in [
      'Hardware & events',
      'Select all',
      'Check selected (3)'
    ]) {
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }
    expect(calls, ['id-1', 'id-2', 'id-3']);
    expect(find.text('1 complete · 1 partial · 1 unknown'), findsOneWidget);
    expect(find.textContaining('private detail'), findsNothing);
    expect(find.textContaining('Event log unsupported'), findsOneWidget);
    await t.tap(find.text('Retry unresolved (2)'));
    await t.pumpAndSettle();
    expect(calls, ['id-1', 'id-2', 'id-3', 'id-2', 'id-3']);
    expect(find.text('3 of 3 complete'), findsOneWidget);
    await t.tap(find.text('Saved 2'));
    await t.pumpAndSettle();
    expect(find.textContaining('AMT firmware · 16.1'), findsOneWidget);
    expect(find.textContaining('System boot ·'), findsOneWidget);
  });
}
