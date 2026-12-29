import 'dart:io';
import 'dart:convert';
import 'package:amt_manager/services/relay_trust.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _Pins extends Fake implements StorageService {
  String? pin;
  @override
  Future<String?> getRelayPin(String hostKey) async => pin;
  @override
  Future<void> setRelayPin(String hostKey, String fingerprint) async {
    pin = fingerprint;
  }
}

void main() {
  final binary = Platform.environment['AMT_TEST_RELAY'];
  test('confirm a real relay leaf, refuse a change, then re-pin explicitly',
      () async {
    final dir = await Directory.systemTemp.createTemp('amt-tls-');
    final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = listener.port;
    await listener.close();
    final url = 'https://127.0.0.1:$port';
    Process? process;
    Future<void> start(String identity) async {
      process = await Process.start(binary!, [],
          includeParentEnvironment: false,
          environment: {
            'RELAY_DATA_DIR': '${dir.path}/$identity',
            'RELAY_PORT': '$port',
            'RELAY_AUTH_TOKEN': 'fixture-only',
            'RELAY_BACKGROUND_DISCOVERY': 'off',
            'RELAY_BIND': '127.0.0.1',
          });
      process!.stdout.drain<void>();
      process!.stderr.drain<void>();
      for (var n = 0; n < 120; n++) {
        try {
          (await Socket.connect('127.0.0.1', port)).destroy();
          return;
        } on SocketException {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
      fail('Relay did not start');
    }

    Future<void> stop() async {
      process?.kill();
      await process?.exitCode;
      process = null;
    }

    addTearDown(() async {
      await stop();
      await dir.delete(recursive: true);
    });
    final pins = _Pins();
    final trust = RelayTrust(pins);
    Future<void> health() async {
      final client = await trust.clientFor(url);
      try {
        final reply = await client.get(Uri.parse('$url/health'));
        expect(jsonDecode(reply.body)['certFingerprint'], pins.pin);
      } finally {
        client.close();
      }
    }

    await start('first');
    await expectLater(health(), throwsA(isA<RelayPinMismatchException>()));
    expect(pins.pin, isNull);
    var approvals = 0;
    trust.onUnknownCertificate = (host, fp) async {
      approvals++;
      return true;
    };
    await health();
    final original = pins.pin;
    await stop();
    await start('first');
    await health();
    await stop();
    await start('renewed');
    await expectLater(health(), throwsA(isA<RelayPinMismatchException>()));
    expect(approvals, 1);
    expect(pins.pin, original);
    pins.pin = null;
    await health();
    expect(approvals, 2);
    expect(pins.pin, isNot(original));
  },
      skip: binary == null
          ? 'Set AMT_TEST_RELAY to the local relay binary'
          : false);
}
