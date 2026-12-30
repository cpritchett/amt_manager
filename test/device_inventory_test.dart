import 'dart:async';
import 'dart:convert';
import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/providers/device_provider.dart';
import 'package:amt_manager/screens/device_detail_screen.dart';
import 'package:amt_manager/widgets/device_inventory_section.dart';
import 'package:amt_manager/services/device_inventory.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

String soap(String content) =>
    '<s:Envelope xmlns:s="urn:soap" xmlns:e="urn:enum" xmlns:p="urn:example"><s:Body>$content</s:Body></s:Envelope>';
String log(int count) => soap(
    '<AMT_MessageLog><Name>Intel(r) AMT:MessageLog 1</Name>'
    '<CurrentNumberOfRecords>$count</CurrentNumberOfRecords></AMT_MessageLog>');
String record(int seconds) => '<p:RecordArray>${base64Encode([
          seconds,
          0,
          0,
          0,
          0,
          1,
          2,
          7,
          3,
          8,
          ...List.filled(11, 0)
        ])}</p:RecordArray>';

void main() {
  for (final id in ['AMT', 'Intel(r) AMT: Firmware Version']) {
    test(
        'reads $id, follows escaped context, handles missing flags and empty log',
        () async {
      final calls = <String>[];
      String? pull;
      final result = await InventoryProbe((action, uri, body) async {
        calls.add(action);
        switch (uri.split('/').last) {
          case 'CIM_SoftwareIdentity':
            if (action == 'Enumerate') {
              return soap(
                  '<e:EnumerationContext>1&amp;2</e:EnumerationContext>');
            }
            pull = body;
            return soap(
                '<p:CIM_SoftwareIdentity><p:InstanceID>$id</p:InstanceID><p:VersionString>12.3</p:VersionString></p:CIM_SoftwareIdentity><e:EndOfSequence/>');
          case 'CIM_BIOSElement':
            throw UnsupportedError('Unsupported resource');
          case 'CIM_Processor':
            return soap('<s:Fault/>');
          case 'CIM_PhysicalMemory':
            return soap(
                '<CIM_PhysicalMemory><Capacity>4294967296</Capacity></CIM_PhysicalMemory>' *
                    2);
          case 'AMT_BootSettingData':
            return soap(
                '<AMT_BootSettingData><BIOSSetup>0</BIOSSetup><UseSOL>true</UseSOL></AMT_BootSettingData>');
          case 'AMT_MessageLog':
            return log(0);
          default:
            return null;
        }
      }).run('Test');
      expect(calls, ['Enumerate', 'Pull', ...List.filled(5, 'Enumerate')]);
      expect(pull, contains('1&amp;2'));
      expect(result.hardware.map((r) => r.value),
          ['12.3', 'Unsupported', 'Read failed', '8 GiB · 2 modules']);
      expect(result.boot.map((r) => r.value), ['Off', 'On', 'Not reported']);
      expect(result.events, isEmpty);
      expect(result.logNote, isNull);
    });
  }

  test(
      'log read uses a single bounded window, skips damaged entries and sorts unknown time last',
      () async {
    final calls = <String>[];
    String? query;
    final result = await InventoryProbe((action, uri, body) async {
      calls.add(action);
      if (!uri.endsWith('/AMT_MessageLog')) return soap('');
      if (action == 'Enumerate') return log(100);
      query = body;
      return soap(
          '<p:GetRecords_OUTPUT><p:ReturnValue>0</p:ReturnValue>${record(0)}<p:RecordArray>AA==</p:RecordArray>${record(45)}${record(1) * 40}</p:GetRecords_OUTPUT>');
    }).run('Test');
    expect(calls, [
      ...List.filled(6, 'Enumerate'),
      'http://intel.com/wbem/wscim/1/amt-schema/1/AMT_MessageLog/GetRecords'
    ]);
    expect(query, contains('>69</h:IterationIdentifier>'));
    expect(query, contains('>32</h:MaxReadRecords>'));
    expect(result.events, hasLength(31));
    final first = result.events.first;
    expect(first.time, DateTime.utc(1970, 1, 1, 0, 0, 45));
    expect([
      first.category,
      first.severity,
      first.source,
      first.type,
      first.offset
    ], [
      'Temperature',
      8,
      3,
      2,
      7
    ]);
    expect(result.events.last.time, isNull);
    expect(result.logNote, contains('decoded'));
  });

  test(
      'truncated enumeration cannot report partial memory, empty fields stay unknown',
      () async {
    var count = 0;
    final result = await InventoryProbe((action, uri, body) async {
      if (uri.endsWith('CIM_PhysicalMemory')) {
        count++;
        return soap(
            '<CIM_PhysicalMemory><Capacity>4294967296</Capacity></CIM_PhysicalMemory><e:EnumerationContext>next</e:EnumerationContext>');
      }
      return soap('');
    }).run('Test');
    expect(count, 4);
    expect(result.hardware.last.value, 'Read failed');
    expect(result.hardware.first.value, 'Not reported');
    expect(result.logNote, 'Event log not reported');
  });

  test(
      'offline or malformed replies fail instead of reporting a fresh snapshot',
      () async {
    for (final xml in [null, '<bad', 'a' * (1024 * 1024 + 1)]) {
      await expectLater(InventoryProbe((_, __, ___) async => xml).run('Test'),
          throwsStateError);
    }
  });

  final device = AmtDevice(
      id: 'fixture',
      name: 'Demo',
      ipAddress: '192.0.2.1',
      amtVersion: '16.1',
      lastSeen: DateTime.utc(2025));
  for (final width in [1180.0, 390.0]) {
    testWidgets('device facts, filter and refresh share a route at $width',
        (tester) async {
      tester.view.physicalSize = Size(width, 860);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
          overrides: [demoModeProvider.overrideWithValue(true)],
          child: MaterialApp(home: DeviceDetailScreen(device: device))));
      await tester.pumpAndSettle();
      expect(find.text('Device information'), findsOneWidget);
      expect(find.text('Intel Core i7-12700T'), findsOneWidget);
      expect(find.text('Boot settings'), findsOneWidget);
      expect(find.text('System boot'), findsOneWidget);
      final filter = find.text('Severity 8');
      await tester.ensureVisible(filter);
      await tester.pumpAndSettle();
      await tester.tap(filter);
      await tester.pumpAndSettle();
      expect(find.text('System boot'), findsNothing);
      expect(find.text('Temperature'), findsOneWidget);
      final refresh = find.byTooltip('Refresh inventory');
      await tester.ensureVisible(refresh);
      await tester.pumpAndSettle();
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(find.text('System boot'), findsOneWidget);
      expect(tester.state<NavigatorState>(find.byType(Navigator)).canPop(),
          isFalse);
    });
  }

  testWidgets('inventory loading and failure keep the device usable',
      (tester) async {
    final loading = Completer<DeviceInventory>();
    var calls = 0;
    await tester.pumpWidget(ProviderScope(overrides: [
      demoModeProvider.overrideWithValue(true),
      inventoryProvider(device).overrideWith((ref) async {
        if (++calls == 1) return loading.future;
        if (calls == 3) throw StateError('private details');
        return DeviceInventory.demo('16.1');
      }),
    ], child: MaterialApp(home: DeviceDetailScreen(device: device))));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('Device information'), findsOneWidget);
    loading.completeError(StateError('private details'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not refresh inventory'), findsOneWidget);
    expect(find.textContaining('private details'), findsNothing);
    expect(find.text('KVM'), findsOneWidget);
    await tester.ensureVisible(find.text('Try again'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('System boot'), findsOneWidget);
    expect(calls, 2);
    final refresh = find.byTooltip('Refresh inventory');
    await tester.ensureVisible(refresh);
    await tester.pumpAndSettle();
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(calls, 3);
    expect(find.text('Showing the last available inventory.'), findsOneWidget);
    expect(find.text('System boot'), findsOneWidget);
    expect(find.textContaining('private details'), findsNothing);
  });
}
