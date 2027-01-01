import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/services/manual_device_service.dart';
import 'package:amt_manager/services/storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  tearDownAll(() async {
    await (await StorageService().database).close();
    await temp.delete(recursive: true);
  });
  setUpAll(() {
    temp = Directory.systemTemp.createTempSync('amt-manager-test-');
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
          default:
            return null;
        }
      },
    );
  });

  group('ManualDeviceService.validateHost', () {
    test('accepts dotted-quad IPv4 addresses', () {
      expect(ManualDeviceService.validateHost('192.168.1.100'), isNull);
      expect(ManualDeviceService.validateHost('10.0.0.1'), isNull);
    });

    test('rejects out-of-range octets', () {
      expect(ManualDeviceService.validateHost('999.1.1.1'), isNotNull);
      expect(ManualDeviceService.validateHost('1.2.3.256'), isNotNull);
    });

    test('rejects leading-zero octal-ambiguous IPv4 octets', () {
      expect(ManualDeviceService.validateHost('192.168.01.100'), isNotNull);
      expect(ManualDeviceService.validateHost('192.168.00.1'), isNotNull);
      expect(ManualDeviceService.validateHost('010.0.0.1'), isNotNull);
      expect(ManualDeviceService.validateHost('10.0.0.001'), isNotNull);
      expect(ManualDeviceService.validateHost('0.0.0.0'), isNull);
    });

    test('accepts hostnames', () {
      expect(ManualDeviceService.validateHost('my-host.local'), isNull);
    });

    test('accepts a management VLAN hostname and rejects empty DNS labels', () {
      expect(ManualDeviceService.validateHost('nuc01.mgmt.home.arpa'), isNull);
      expect(ManualDeviceService.validateHost('host..home.arpa'), isNotNull);
      expect(ManualDeviceService.validateHost('-node.home.arpa'), isNotNull);
    });

    test('rejects empty and invalid input', () {
      expect(ManualDeviceService.validateHost(''), isNotNull);
      expect(ManualDeviceService.validateHost('   '), isNotNull);
      expect(ManualDeviceService.validateHost('bad host!'), isNotNull);
    });
  });

  group('ManualDeviceService.stableDeviceId', () {
    test('is deterministic and prefixed', () {
      final id = ManualDeviceService.stableDeviceId('192.168.1.100');
      expect(id, startsWith('amt-'));
      expect(id, hasLength(20)); // 'amt-' + 16 hex chars
      expect(id, ManualDeviceService.stableDeviceId('192.168.1.100'));
      expect(id, isNot(ManualDeviceService.stableDeviceId('192.168.1.101')));
    });

    test('normalizes whitespace, case, and trailing dots and uses UTF-8', () {
      expect(
        ManualDeviceService.stableDeviceId('  NUC01.LOCAL.. '),
        ManualDeviceService.stableDeviceId('nuc01.local'),
      );
      const nonAscii = 'büro.local';
      final expected =
          'amt-${sha256.convert(utf8.encode(nonAscii)).toString().substring(0, 16)}';
      expect(ManualDeviceService.stableDeviceId('  BÜRO.LOCAL. '), expected);
    });

    test('matches Rust core stable_device_id golden values', () {
      // Golden values shared with rust-core/src/discover.rs tests.
      expect(
        ManualDeviceService.stableDeviceId('192.168.1.100'),
        'amt-2a39f1eedcd9f986',
      );
      for (final host in [
        'nuc01.local',
        'Nuc01.local',
        'nuc01.local.',
        '  NUC01.LOCAL.. ',
      ]) {
        expect(
          ManualDeviceService.stableDeviceId(host),
          'amt-aec7fd27f9830158',
          reason: host,
        );
      }
      expect(
        ManualDeviceService.stableDeviceId('  BÜRO.LOCAL. '),
        'amt-d25d5ec6b895664d',
      );
    });
  });

  group('ManualDeviceService persistence', () {
    late ManualDeviceService service;

    setUp(() async {
      await StorageService().init();
      service = ManualDeviceService();
      // Start from a clean slate for each test.
      for (final device in await service.loadDevices()) {
        await service.removeDevice(device.id);
      }
    });

    test('added devices round-trip through storage', () async {
      final added = await service.addDevice(
        host: '192.168.1.100',
        name: 'Lab Machine',
      );
      expect(added.isManual, isTrue);
      expect(added.name, 'Lab Machine');
      expect(added.ipAddress, '192.168.1.100');
      expect(added.httpsPort, 16993);
      expect(added.httpPort, 16992);
      expect(added.tags, contains('manual'));

      final loaded = await service.loadDevices();
      expect(loaded, hasLength(1));
      expect(loaded.single.id, added.id);
      expect(loaded.single.name, 'Lab Machine');
      expect(loaded.single.isManual, isTrue);
    });

    test('name defaults to the host address', () async {
      final added = await service.addDevice(host: '10.0.0.5');
      expect(added.name, '10.0.0.5');
    });

    test('custom HTTPS port sets the HTTPS port', () async {
      final added = await service.addDevice(host: '10.0.0.6', httpsPort: 443);
      expect(added.httpsPort, 443);
      expect(added.httpPort, 16992);
      expect(added.useTls, isTrue);
    });

    test('HTTP mode uses the HTTP port', () async {
      final added = await service.addDevice(
        host: '10.0.0.7',
        httpsPort: 16992,
        useTls: false,
      );
      expect(added.httpPort, 16992);
      expect(added.managementPort, 16992);
      expect(added.useTls, isFalse);
    });

    test('editing a device persists the updated fields', () async {
      final added = await service.addDevice(host: '10.0.0.8');
      await service.updateDevice(added.copyWith(
        name: 'Updated Lab',
        ipAddress: '10.0.0.9',
        httpsPort: 16993,
        useTls: true,
      ));

      final loaded = await service.loadDevices();
      expect(loaded.single.name, 'Updated Lab');
      expect(loaded.single.ipAddress, '10.0.0.9');
      expect(loaded.single.httpsPort, 16993);
      expect(loaded.single.isManual, isTrue);
    });

    test('editing preserves the manual tag even if omitted', () async {
      final added = await service.addDevice(host: '10.0.0.9');
      // Simulate the add-dialog path: a rebuilt device without tags.
      await service.updateDevice(added.copyWith(name: 'Renamed'));

      final loaded = await service.loadDevices();
      expect(loaded.single.tags, contains('manual'));
    });

    test('removing a device deletes it from storage', () async {
      final added = await service.addDevice(host: '10.0.0.7');
      await service.removeDevice(added.id);
      final loaded = await service.loadDevices();
      expect(loaded.where((d) => d.id == added.id), isEmpty);
    });

    test('re-adding the same host updates instead of duplicating', () async {
      await service.addDevice(host: '10.0.0.8', name: 'Old Name');
      await service.addDevice(host: '10.0.0.8', name: 'New Name');
      final loaded = await service.loadDevices();
      expect(loaded.where((d) => d.ipAddress == '10.0.0.8'), hasLength(1));
      expect(loaded.single.name, 'New Name');
    });

    test('normalization keeps the relay registration ID on disk', () async {
      const relayId = 'relay-registration-42';
      final added = await service.addDevice(
        host: '  NUC01.LOCAL. ',
        registeredId: relayId,
      );
      expect(added.id, relayId);
      final saved = (await service.loadDevices()).single;
      expect(saved.id, relayId);
      expect(saved.name, 'nuc01.local');
      expect(saved.ipAddress, 'nuc01.local');
      await service.removeDevice(relayId);
      expect(await service.loadDevices(), isEmpty);
    });

    test('addDevice persists probed metadata and falls back to defaults',
        () async {
      final added = await service.addDevice(
        host: '192.0.2.10',
        amtVersion: '16.0.15',
        manufacturer: 'Intel',
        model: 'Intel(r) AMT',
        serialNumber: 'SYNTH-001',
        managementMode: 'out-of-band',
        uuid: '33221100-5544-7766-8899-aabbccddeeff',
        macAddress: '02-00-00-00-00-01',
      );
      final saved =
          (await service.loadDevices()).singleWhere((d) => d.id == added.id);
      expect(saved.amtVersion, '16.0.15');
      expect(saved.manufacturer, 'Intel');
      expect(saved.model, 'Intel(r) AMT');
      expect(saved.serialNumber, 'SYNTH-001');
      expect(saved.managementMode, 'out-of-band');
      expect(saved.uuid, '33221100-5544-7766-8899-aabbccddeeff');
      expect(saved.macAddress, '02-00-00-00-00-01');
      await service.removeDevice(added.id);

      final defaults = await service.addDevice(host: '192.0.2.11');
      expect(defaults.amtVersion, isEmpty);
      expect(defaults.manufacturer, 'Intel');
      expect(defaults.model, 'AMT Device');
      expect(defaults.serialNumber, isEmpty);
      expect(defaults.managementMode, 'out-of-band');
      await service.removeDevice(defaults.id);
    });

    test('addDevice normalizes host casing and trailing dots', () async {
      final first = await service.addDevice(host: '  NUC01.LOCAL.. ');
      expect(first.ipAddress, 'nuc01.local');
      expect(first.name, 'nuc01.local');
      final second =
          await service.addDevice(host: 'nuc01.local', name: 'Lab NUC');
      expect(second.id, first.id);
      final loaded = await service.loadDevices();
      expect(loaded.where((d) => d.id == first.id), hasLength(1));
      expect(loaded.single.name, 'Lab NUC');
    });
  });

  group('AmtDevice manual flag serialization', () {
    test('isManual survives a JSON round trip', () {
      final device = AmtDevice(
        id: 'amt-abc',
        name: 'Test',
        ipAddress: '1.2.3.4',
        lastSeen: DateTime.now(),
        isManual: true,
      );
      final restored = AmtDevice.fromJson(device.toJson());
      expect(restored.isManual, isTrue);
    });

    test('defaults to false when absent from JSON', () {
      final restored = AmtDevice.fromJson({
        'id': 'x',
        'ipAddress': '1.2.3.4',
      });
      expect(restored.isManual, isFalse);
    });
  });
}
