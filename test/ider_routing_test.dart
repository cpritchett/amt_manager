import 'dart:convert';

import 'package:amt_manager/bridge/api.dart';
import 'package:amt_manager/models/credential.dart';
import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/services/amt_service.dart';
import 'package:amt_manager/services/relay_trust.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _Storage extends Fake implements StorageService {
  String? url = 'https://relay.example';
  String saved = '';
  @override
  Future<String?> getRelayServerUrl() async => url;
  @override
  Future<void> setConfig(String key, String value) async {
    expect(key, 'ider_session_device');
    saved = value;
  }

  @override
  Future<String?> getPassword(String deviceId) async => 'fixture';
  @override
  Future<AmtCredential?> getCredential(String deviceId) async => null;
  @override
  Future<Map<String, String>> relayHeaders() async => {};
}

class _Relay extends Fake implements RelayTrust {
  final paths = <String>[];
  @override
  Future<http.Client> clientFor(String relayUrl) async =>
      MockClient((request) async {
        paths.add(request.url.path);
        final body = jsonDecode(request.body);
        if (request.url.path.endsWith('/start')) {
          expect(body['deviceId'], 'device');
          return http.Response('{"sessionId":"remote"}', 200);
        }
        expect(request.url.queryParameters['deviceId'], 'device');
        expect(body['sessionId'], 'remote');
        return http.Response('{}', 200);
      });
}

class _Core extends Fake implements NativeMedia {
  final calls = <String>[];
  bool fail = false;
  @override
  get start => _start;
  Future<IderSession> _start(
      {required String deviceId,
      required String host,
      required int port,
      required String username,
      required String password,
      required bool useTls,
      String? certificatePin,
      required String isoPath}) async {
    calls.add('attach $host');
    if (fail) throw StateError('lost reply');
    return IderSession(
        sessionId: 'local',
        deviceId: deviceId,
        isoPath: isoPath,
        status: 'Attached');
  }

  @override
  get stop => _stop;
  Future<void> _stop(
      {required String host,
      required int port,
      required String username,
      required String password,
      required bool useTls,
      String? certificatePin,
      required String sessionId}) async {
    calls.add('detach $sessionId');
  }
}

void main() {
  final device = AmtDevice(
      id: 'device',
      name: 'Test',
      ipAddress: '192.0.2.10',
      useTls: false,
      lastSeen: DateTime(2026));
  late _Storage storage;
  late _Relay relay;
  late _Core core;
  late bool direct;
  late IderService service;
  setUp(() {
    storage = _Storage();
    relay = _Relay();
    core = _Core();
    direct = true;
    service = IderService(
        storage: storage, relay: relay, native: () => direct ? core : null);
  });

  test('native device with a configured relay never contacts it', () async {
    await service.attachIso(device, 'demo.iso');
    direct = false;
    await expectLater(
        service.detachIso(device, storage.saved), throwsStateError);
    direct = true;
    await service.detachIso(device, storage.saved);
    expect(core.calls, ['attach 192.0.2.10', 'detach local']);
    expect(relay.paths, isEmpty);
  });
  test('lost native response does not replay the mount via the relay',
      () async {
    core.fail = true;
    await expectLater(service.attachIso(device, 'demo.iso'), throwsStateError);
    expect(relay.paths, isEmpty);
    expect(storage.saved, isEmpty);
  });
  test('relay mount stays on the original endpoint after settings change',
      () async {
    direct = false;
    await service.attachIso(device, 'demo.iso');
    direct = true;
    storage.url = 'https://other.example';
    await expectLater(
        service.detachIso(device, storage.saved), throwsA(anything));
    storage.url = 'https://relay.example';
    await service.detachIso(device, storage.saved);
    expect(relay.paths, ['/api/ider/start', '/api/ider/stop']);
    expect(core.calls, isEmpty);
  });
  test('older session IDs still detach', () async {
    await service.detachIso(device, 'old');
    expect(core.calls, ['detach old']);
  });
}
