import 'dart:async';
import 'dart:convert';

import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/services/amt_service.dart';
import 'package:amt_manager/services/recovery.dart';
import 'package:amt_manager/services/relay_trust.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _Store extends Fake implements StorageService {
  String? url = 'https://relay.example';
  final pins = <String, String>{};
  @override
  Future<String?> getRelayServerUrl() async => url;
  @override
  Future<Map<String, String>> relayHeaders() async => {};
  @override
  Future<String?> getDevicePin(String id) async => pins[id];
  @override
  Future<void> setDevicePin(String id, String fingerprint) async {
    pins[id] = fingerprint;
  }

  @override
  Future<void> setDeviceCertFingerprint(String id, String value) async {}
  @override
  Future<String?> getPassword(String id) async => 'stored';
}

class _Client extends MockClient {
  _Client(super.handler, this.closed);
  final void Function() closed;
  @override
  void close() {
    closed();
    super.close();
  }
}

class _Trust extends Fake implements RelayTrust {
  final requests = <http.Request>[];
  int status = 200;
  int closed = 0;
  bool stall = false;
  String fingerprint = 'ab' * 32;
  @override
  Future<http.Client> clientFor(String url) async {
    expect(url, 'https://relay.example');
    return _Client((request) async {
      requests.add(request);
      if (stall) return Completer<http.Response>().future;
      if (request.url.path.endsWith('/certificate')) {
        return http.Response(jsonEncode({'fingerprint': fingerprint}), 200);
      }
      return http.Response(
          '{"status":"ok","device":{"id":"registered","uuid":"aabbccdd-1234-4321-aaaa-bbccddeeff00","macAddress":"02:00:00:00:00:01"}}',
          status);
    }, () => closed++);
  }
}

void main() {
  final device = AmtDevice(
      id: 'local',
      name: 'Lab',
      ipAddress: 'lab.example',
      httpsPort: 4443,
      lastSeen: DateTime.utc(2026));
  late _Store store;
  late _Trust trust;
  late AmtService service;
  setUp(() {
    store = _Store();
    trust = _Trust();
    service = AmtService(
        storage: store,
        relayTrust: trust,
        timeout: const Duration(milliseconds: 150));
  });
  tearDown(() => expect(trust.closed, trust.requests.length));

  test('observation alone never authenticates or approves a device', () async {
    await expectLater(
        service.validateCredentials(device, 'operator', 'fixture'),
        throwsA(isA<CertificatePinRequiredException>()));
    expect(jsonDecode(trust.requests.single.body),
        {'host': 'lab.example', 'port': 4443});
    expect(store.pins, isEmpty);
    store.pins[device.id] = 'cd' * 32;
    await expectLater(
        service.validateCredentials(device, 'operator', 'fixture'),
        throwsA(isA<CertificatePinRequiredException>()));
    expect(store.pins[device.id], 'cd' * 32);
    expect(trust.requests.every((r) => r.url.path.endsWith('/certificate')),
        isTrue);
  });

  test(
      'only the approved identity and typed credentials reach validation and enrollment',
      () async {
    store.pins[device.id] = List.filled(32, 'AB').join(':');
    expect(
        await service.connect(device,
            overrideUsername: 'operator', overridePassword: 'typed'),
        isTrue);
    final saved = await service.registerDevice(device, 'operator', 'typed');
    expect(saved.id, 'registered');
    expect(saved.uuid, 'aabbccdd-1234-4321-aaaa-bbccddeeff00');
    expect(saved.macAddress, '02:00:00:00:00:01');
    expect(store.pins['registered'], store.pins[device.id]);
    expect(trust.requests.map((r) => r.url.path), [
      '/api/devices/certificate',
      '/api/credentials/validate',
      '/api/devices/certificate',
      '/api/devices'
    ]);
    for (final index in [1, 3]) {
      expect(jsonDecode(trust.requests[index].body), {
        'host': 'lab.example',
        'port': 4443,
        'username': 'operator',
        'password': 'typed',
        'useTls': true,
        'certificatePin': trust.fingerprint
      });
    }
    trust.status = 401;
    await expectLater(
        service.connect(device,
            overrideUsername: 'operator', overridePassword: 'invalid'),
        throwsA(Failure.denied));
  });

  test(
      'invalid properties are local errors and valid property text is XML encoded',
      () async {
    for (final key in ['', 'x:tag', 'two words', '<a>', '1bad']) {
      await expectLater(service.setSetting(device, 'urn:test', {key: 'v'}),
          throwsFormatException);
    }
    expect(trust.requests, isEmpty);
    expect(await service.setSetting(device, 'urn:test', {'DisplayName': '<&>'}),
        isTrue);
    expect(jsonDecode(trust.requests.single.body)['body'],
        '<n:Properties xmlns:n="urn:test"><n:DisplayName>&lt;&amp;&gt;</n:DisplayName></n:Properties>');
  });

  test(
      'relay methods close on timeout and rejection, never use an implicit destination',
      () async {
    store.url = null;
    await expectLater(service.startKvm(device), throwsA(Failure.relay));
    await expectLater(service.stopKvm('s'), throwsA(Failure.relay));
    expect(trust.requests, isEmpty);
    store.url = 'https://relay.example';
    trust.stall = true;
    await expectLater(
        service.enumerate(device), throwsA(isA<TimeoutException>()));
    trust.stall = false;
    trust.status = 403;
    await expectLater(
        service.getSetting(device, 'urn:test'), throwsA(Failure.denied));
    await expectLater(service.startKvm(device), throwsA(Failure.denied));
    await expectLater(service.stopKvm('s'), throwsA(Failure.denied));
    expect(trust.requests, hasLength(4));
  });
}
