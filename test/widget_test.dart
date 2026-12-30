import 'dart:io' show Directory;
import 'dart:typed_data' show Uint8List;

import 'package:flutter/services.dart' show MethodChannel, LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:amt_manager/main.dart';
import 'package:amt_manager/demo.dart' show OfflineDemo;
import 'package:amt_manager/providers/storage_provider.dart';
import 'package:amt_manager/screens/settings_screen.dart';
import 'package:amt_manager/services/manual_device_service.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/models/inventory_view.dart';
import 'package:amt_manager/providers/device_provider.dart';
import 'package:amt_manager/screens/device_detail_screen.dart';
import 'package:amt_manager/screens/device_list_screen.dart';
import 'package:amt_manager/services/discovery_service.dart';
import 'package:amt_manager/services/relay_trust.dart';
import 'package:amt_manager/widgets/device_card.dart';

class _NoRelay extends Fake implements StorageService {
  @override
  Future<String?> getConfig(String key) async => null;
  @override
  Future<String?> getRelayServerUrl() async => null;
}

void main() {
  late Directory temp;
  tearDownAll(() async {
    await (await StorageService().database).close();
    await temp.delete(recursive: true);
  });
  setUpAll(() {
    temp = Directory.systemTemp.createTempSync('amt-manager-test-');
    // SettingsScreen reads from sqflite, path_provider and the OS keychain,
    // none of which have host implementations in widget tests.
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => temp.path,
    );
    final secureStoreValues = <String, String>{};
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        switch (call.method) {
          case 'read':
            return secureStoreValues[call.arguments['key'] as String];
          case 'write':
            final args = call.arguments;
            secureStoreValues[args['key'] as String] = args['value'] as String;
            return null;
          case 'delete':
            secureStoreValues.remove(call.arguments['key'] as String);
            return null;
          case 'readAll':
            return secureStoreValues;
          default:
            return null;
        }
      },
    );
  });

  test('named views round-trip through local SQLite configuration', () async {
    final store = StorageService();
    const key = 'inventory_views_v1';
    const views = {
      'Lab • NAS': (
        scope: DeviceScope.manual,
        query: 'nas, "west"',
        profile: null,
        kvm: null
      ),
      'Every host': allDevices,
    };
    await store.setConfig(key, encodeViews(views, defaultName: 'Lab • NAS'));
    final saved = decodeViews(await store.getConfig(key));
    expect(saved.views, views);
    expect(saved.defaultName, 'Lab • NAS');
    await store.deleteConfig(key);
    expect(decodeViews(await store.getConfig(key)).views, isEmpty);
  });

  testWidgets('App boots and shows the device list screen', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [storageProvider.overrideWithValue(_NoRelay())],
        child: const AmtManagerApp(),
      ),
    );
    await tester.pump();

    expect(find.byType(DeviceListScreen), findsOneWidget);
    expect(find.text('AMT Manager'), findsOneWidget);
    // No devices discovered yet — empty state should be shown.
    expect(find.text('No devices found'), findsOneWidget);
  });

  testWidgets('Advanced scan dialog accepts a subnet', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageProvider.overrideWithValue(_NoRelay()),
          devicesProvider.overrideWith(() => _FakeDevicesNotifier([])),
        ],
        child: const AmtManagerApp(),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Scan network'));
    await tester.pumpAndSettle();

    expect(find.text('Network or subnet'), findsOneWidget);
    expect(find.text('Scan local network'), findsOneWidget);

    await tester.enterText(
      find.byType(TextField).last,
      '192.168.1.0/24',
    );
    expect(
      DiscoveryService.validateScanRange('192.168.1.0/24'),
      isNull,
    );
  });

  testWidgets('Device card renders device details', (tester) async {
    final device = AmtDevice(
      id: 'dev-1',
      name: 'Test Machine',
      ipAddress: '192.168.1.50',
      amtVersion: '16.1',
      isOnline: true,
      lastSeen: DateTime.now(),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageProvider.overrideWithValue(_NoRelay()),
          devicesProvider.overrideWith(() => _FakeDevicesNotifier([device])),
        ],
        child: const AmtManagerApp(),
      ),
    );
    await tester.pump();

    expect(find.byType(DeviceCard), findsOneWidget);
    expect(find.text('Test Machine'), findsOneWidget);
    expect(find.text('192.168.1.50:16993'), findsOneWidget);
    expect(find.text('Firmware 16.1'), findsOneWidget);
  });

  testWidgets('Tapping a device opens the detail screen with wired actions',
      (tester) async {
    final device = AmtDevice(
      id: 'dev-1',
      name: 'Detail Machine',
      ipAddress: '192.168.1.51',
      isOnline: false,
      lastSeen: DateTime.now(),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageProvider.overrideWithValue(_NoRelay()),
          devicesProvider.overrideWith(() => _FakeDevicesNotifier([device])),
        ],
        child: const AmtManagerApp(),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Detail Machine'));
    await tester.pumpAndSettle();

    expect(find.byType(DeviceDetailScreen), findsOneWidget);
    expect(find.text('192.168.1.51:16993'), findsOneWidget);
    // Only implemented actions remain in the list.
    expect(find.text('KVM'), findsOneWidget);
    expect(find.text('Terminal'), findsOneWidget);
    expect(find.text('Power'), findsOneWidget);
    expect(find.text('Certificate'), findsOneWidget);
    expect(find.text('IDER'), findsOneWidget);
    expect(find.text('Scripts'), findsNothing);
  });

  testWidgets('Power dialog offers AMT power states', (tester) async {
    final device = AmtDevice(
      id: 'dev-1',
      name: 'Power Machine',
      ipAddress: '192.168.1.52',
      lastSeen: DateTime.now(),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageProvider.overrideWithValue(_NoRelay()),
          devicesProvider.overrideWith(() => _FakeDevicesNotifier([device])),
        ],
        child: const AmtManagerApp(),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Power Machine'));
    await tester.pumpAndSettle();

    // The action list may sit below the fold on the default test surface.
    final powerFinder = find.text('Power');
    await tester.scrollUntilVisible(powerFinder, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(powerFinder);
    await tester.pumpAndSettle();
    await tester.tap(powerFinder);
    await tester.pumpAndSettle();

    expect(find.text('Force off'), findsOneWidget);
    expect(find.text('Shut down'), findsOneWidget);
    expect(find.text('Force restart'), findsOneWidget);
  });

  group('RelayTrust fingerprint formatting', () {
    test('formats DER bytes as colon-separated uppercase hex', () {
      // SHA-256 of the empty input, used as a deterministic fixture.
      final der = Uint8List.fromList(List.generate(32, (i) => i));
      final fp = RelayTrust.formatFingerprint(der);
      expect(fp.split(':'), hasLength(32));
      expect(fp, matches(RegExp(r'^[0-9A-F]{2}(:[0-9A-F]{2}){31}$')));
      expect(fp.startsWith('63:0D:CD:29'), isTrue);
    });

    test('plain http URLs are rejected', () async {
      await expectLater(
        RelayTrust.instance.clientFor('http://localhost:3001'),
        throwsArgumentError,
      );
    });
  });

  testWidgets('The offline demo filters devices without offering live actions',
      (tester) async {
    await tester.pumpWidget(const OfflineDemo());
    await tester.pumpAndSettle();
    expect(find.text('Offline demo'), findsOneWidget);
    expect(find.text('Scan network'), findsNothing);
    expect(find.byTooltip('Settings'), findsNothing);
    await tester.tap(find.text('Manual  2'));
    await tester.pumpAndSettle();
    expect(find.byType(DeviceCard), findsNWidgets(2));
    expect(find.byType(ReorderableDragStartListener), findsNothing);
    await tester.enterText(find.byType(TextField), '  NuC  ');
    await tester.pumpAndSettle();
    expect(find.text('Nightingale'), findsOneWidget);
    expect(find.byType(DeviceCard), findsOneWidget);
    await tester.enterText(find.byType(TextField), '14.0.45');
    await tester.pumpAndSettle();
    expect(find.text('No matching devices'), findsOneWidget);
    await tester.tap(find.text('Clear filters'));
    await tester.pumpAndSettle();
    expect(find.text('Atlas'), findsOneWidget);
    await tester.tap(find.text('Atlas'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Set credentials'), findsNothing);
    await tester.tap(find.text('KVM'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start KVM'));
    await tester.pumpAndSettle();
    expect(find.text('Type a note…'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.tapAt(tester.getCenter(find.text('Terminal')));
    await tester.pumpAndSettle();
    expect(find.text('Type a note…'), findsOneWidget);
    expect(find.text('Terminal'), findsOneWidget);
    await tester.tap(find.text('Keyboard'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.pumpAndSettle();
    expect(find.text('Type a note…'), findsNothing);
    await tester.tap(find.text('Mouse'));
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getCenter(find.text('Terminal')));
    await tester.pumpAndSettle();
    expect(find.text('Terminal'), findsNWidgets(3));
    await tester.tap(find.text('Reconnect'));
    await tester.pumpAndSettle();
    expect(find.text('View only'), findsOneWidget);
    expect(find.text('Terminal'), findsOneWidget);
    expect(find.text('Type a note…'), findsOneWidget);
    await tester.tap(find.text('Power'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Force restart'));
    await tester.pumpAndSettle();
    expect(find.text('Force restart Atlas?'), findsOneWidget);
    expect(find.textContaining('No command will be sent'), findsOneWidget);
    await tester.tap(find.text('Force restart'));
    await tester.pumpAndSettle();
    expect(find.text('Starting Atlas…'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Try your desktop'), findsOneWidget);
  });

  testWidgets(
      'Small screens show the target before power off and allow cancelling',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final device = AmtDevice(
        id: 'lab/1',
        name: 'NAS',
        ipAddress: 'nas.rack.lab.example',
        lastSeen: DateTime.now());
    await tester.pumpWidget(ProviderScope(overrides: [
      storageProvider.overrideWithValue(_NoRelay()),
      devicesProvider.overrideWith(() => _FakeDevicesNotifier([device]))
    ], child: const AmtManagerApp()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('NAS'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Power'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Force off'));
    await tester.pumpAndSettle();
    expect(find.textContaining('nas.rack.lab.example:16993\n'), findsOneWidget);
    expect(find.textContaining('Unsaved work'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(DeviceDetailScreen), findsOneWidget);
    await tester.tap(find.text('KVM'));
    await tester.pumpAndSettle();
    expect(find.text('Start KVM'), findsOneWidget);
    expect(find.text('File Transfer'), findsNothing);
  });

  testWidgets(
      'Wide inventory shows columns and disables drag handles during search',
      (tester) async {
    tester.view.physicalSize = const Size(1180, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final devices = [
      for (final i in [1, 2])
        AmtDevice(
            id: 'id-$i',
            name: 'Node $i',
            ipAddress: '192.0.2.$i',
            amtVersion: '16.$i',
            lastSeen: DateTime.now())
    ];
    await tester.pumpWidget(ProviderScope(overrides: [
      storageProvider.overrideWithValue(_NoRelay()),
      devicesProvider.overrideWith(() => _FakeDevicesNotifier(devices))
    ], child: const AmtManagerApp()));
    await tester.pumpAndSettle();
    expect(find.text('Management address'), findsOneWidget);
    expect(find.byTooltip('Drag to reorder'), findsNWidgets(2));
    await tester.enterText(find.byType(TextField), '16.2');
    await tester.pumpAndSettle();
    expect(find.byTooltip('Drag to reorder'), findsNothing);
    expect(find.text('Node 2'), findsOneWidget);
    expect(find.text('Node 1'), findsNothing);
  });

  testWidgets('Invalid ports and duplicate cancellation keep the form editable',
      (tester) async {
    const host = 'nuc01.mgmt.home.arpa';
    final device = AmtDevice(
        id: ManualDeviceService.stableDeviceId(host),
        name: 'NUC',
        ipAddress: host,
        lastSeen: DateTime.now());
    await tester.pumpWidget(ProviderScope(overrides: [
      storageProvider.overrideWithValue(_NoRelay()),
      devicesProvider.overrideWith(() => _FakeDevicesNotifier([device]))
    ], child: const AmtManagerApp()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add device'));
    await tester.pumpAndSettle();
    final fields = find.descendant(
        of: find.byType(AlertDialog), matching: find.byType(TextField));
    await tester.enterText(fields.at(0), host);
    await tester.enterText(fields.at(2), 'bad');
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Port must'), findsOneWidget);
    await tester.enterText(fields.at(2), '16993');
    await tester.enterText(fields.last, 'fixture');
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(find.text('Device already exists'), findsOneWidget);
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
    expect(find.text('Connect'), findsOneWidget);
    expect(tester.widget<TextField>(fields.first).controller!.text, host);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('Settings validate HTTPS, save the relay and confirm pin removal',
      (tester) async {
    final storage = _SettingsStorage();
    await tester.pumpWidget(ProviderScope(
        overrides: [storageProvider.overrideWithValue(storage)],
        child: const MaterialApp(home: SettingsScreen())));
    await tester.pumpAndSettle();
    expect(find.text('Access token'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField).last).obscureText,
        isTrue);
    await tester.enterText(
        find.byType(TextField).first, 'http://relay.example');
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Enter an HTTPS'), findsOneWidget);
    expect(storage.url, isNull);
    await tester.enterText(
        find.byType(TextField).first, 'https://relay.example:3001/');
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(storage.url, 'https://relay.example:3001');
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('Remove pin'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Remove pin'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(storage.pins, isNotEmpty);
    await tester.tap(find.byTooltip('Remove pin'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove pin'));
    await tester.pumpAndSettle();
    expect(storage.pins, isEmpty);
    expect(storage.relays, isNotEmpty);
    await tester.ensureVisible(find.byTooltip('Remove relay pin'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Remove relay pin'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove pin'));
    await tester.pumpAndSettle();
    expect(storage.relays, isEmpty);
  });
}

class _SettingsStorage extends Fake implements StorageService {
  String? url;
  final pins = {'fixture': '00:11'};
  final relays = {'relay.example:3001': '22:33'};
  @override
  Future<Map<String, String>> getRelayPins() async => Map.of(relays);
  @override
  Future<void> deleteRelayPin(String id) async {
    relays.remove(id);
  }

  @override
  Future<String?> getRelayServerUrl() async => url;
  @override
  Future<String?> getRelayToken() async => 'fixture';
  @override
  Future<Map<String, String>> getDevicePins() async => Map.of(pins);
  @override
  Future<void> deleteDevicePin(String id) async {
    pins.remove(id);
  }

  @override
  Future<void> setRelayServerUrl(String value) async {
    url = value;
  }

  @override
  Future<void> setRelayToken(String token) async {}
}

/// Test double that seeds the device list without triggering discovery.
class _FakeDevicesNotifier extends DevicesNotifier {
  _FakeDevicesNotifier(this._devices);

  final List<AmtDevice> _devices;

  @override
  DevicesState build() => DevicesState(devices: _devices);
}
