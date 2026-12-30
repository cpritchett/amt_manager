import 'dart:convert';

import 'package:amt_manager/main.dart';
import 'package:amt_manager/providers/device_provider.dart';
import 'package:amt_manager/providers/storage_provider.dart';
import 'package:amt_manager/services/discovery_service.dart';
import 'package:amt_manager/services/recovery.dart';
import 'package:amt_manager/services/relay_trust.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

const url = 'https://relay.example:3001';

class _Settings extends Fake implements StorageService {
  String endpoint = url;
  @override
  Future<String?> getConfig(String key) async => null;
  @override
  Future<String?> getRelayServerUrl() async => endpoint;
  @override
  Future<Map<String, String>> relayHeaders() async =>
      {'X-Relay-Token': 'fixture'};
}

class _Relay extends Fake implements RelayTrust {
  final requests = <http.Request>[];
  int status = 200;
  @override
  Future<http.Client> clientFor(String relayUrl) async {
    expect(relayUrl, url);
    return MockClient((request) async {
      requests.add(request);
      if (request.method == 'POST') {
        return http.Response('{"status":"ok","count":0}', status);
      }
      return http.Response('{"devices":[]}', 200);
    });
  }
}

class _Empty extends DevicesNotifier {
  @override
  DevicesState build() => const DevicesState();
}

void main() {
  test('every reviewed scope is canonical and stable', () {
    for (final entry in {
      ' 192.0.2.077/24 ': '192.0.2.0/24',
      '192.0.2.255/31': '192.0.2.254/31',
      '255.255.255.255/32': '255.255.255.255/32',
      '198.051.100.199 / 025': '198.51.100.128/25',
      '192.0.255.255/16': '192.0.0.0/16',
      '192.000.002.010': '192.0.2.10',
      ' 192.0.2.001 - 192.0.2.009 ': '192.0.2.1-192.0.2.9',
      '192.0.0.0-192.0.255.255': '192.0.0.0-192.0.255.255',
    }.entries) {
      final result = DiscoveryService.canonicalizeScanRange(entry.key);
      expect(result, entry.value);
      expect(DiscoveryService.canonicalizeScanRange(result!), result);
      expect(DiscoveryService.validateScanRange(entry.key), isNull);
    }
  });

  test('invalid or oversized input never sends an automatic request', () async {
    final relay = _Relay();
    final service = DiscoveryService.forTest(
        storage: _Settings(), clientFor: relay.clientFor);
    for (final value in [
      '192.0.2.+1',
      '192.0.2. 1',
      '192.0.2.256',
      '192.0.2.1/0x18',
      '192.0.2.1/+24',
      '192.0.2.1/15',
      '192.0.2.1/33',
      '192.0.2.1/24/24',
      '192.0.2.10-192.0.2.9',
      '192.0.0.0-192.1.0.0',
      '192.0.2.1-',
    ]) {
      expect(DiscoveryService.validateScanRange(value), isNotNull,
          reason: value);
      await expectLater(
          service.discover(range: value, relay: url), throwsFormatException);
    }
    expect(relay.requests, isEmpty);
  });

  test('transport independently normalizes input and preserves automatic mode',
      () async {
    final relay = _Relay();
    final settings = _Settings();
    final service =
        DiscoveryService.forTest(storage: settings, clientFor: relay.clientFor);
    for (final input in ['192.0.2.77/24', '192.0.2.002-192.0.2.007', null]) {
      await service.discover(range: input, relay: url);
    }
    expect(relay.requests.where((r) => r.method == 'POST').map((r) => r.body), [
      '{"range":"192.0.2.0/24"}',
      '{"range":"192.0.2.2-192.0.2.7"}',
      '{"range":null}'
    ]);
    settings.endpoint = 'https://changed.example';
    await expectLater(service.discover(range: '192.0.2.1', relay: url),
        throwsA(Failure.relay));
    expect(relay.requests, hasLength(6));
  });

  testWidgets('only the confirmed scope is posted, including a retry',
      (t) async {
    final settings = _Settings();
    final relay = _Relay()..status = 503;
    await t.pumpWidget(ProviderScope(overrides: [
      storageProvider.overrideWithValue(settings),
      devicesProvider.overrideWith(_Empty.new),
      discoveryProvider.overrideWithValue(DiscoveryService.forTest(
          storage: settings, clientFor: relay.clientFor)),
    ], child: const AmtManagerApp()));
    await t.pumpAndSettle();
    Future<void> tap(String label) async {
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await tap('Scan network');
    await tap('Scan');
    expect(find.text('Enter a range or choose Scan local network'),
        findsOneWidget);
    await t.enterText(find.byType(TextField).last, '192.0.2.077/24');
    await tap('Scan');
    expect(find.text('192.0.2.0/24'), findsOneWidget);
    await tap('Cancel');
    expect(relay.requests, isEmpty);
    await tap('Scan network');
    await tap('Scan local network');
    expect(find.text('Local subnet and multicast discovery'), findsOneWidget);
    await tap('Cancel');
    expect(relay.requests, isEmpty);
    await tap('Scan network');
    await t.enterText(find.byType(TextField).last, '192.0.2.001 - 192.0.2.009');
    await tap('Scan');
    const expected = '192.0.2.1-192.0.2.9';
    for (var i = 0; i < 2; i++) {
      if (i == 1) await tap('Retry scan');
      final label = t.widget<Text>(find.text(expected)).data!;
      expect(relay.requests, hasLength(i));
      await tap('Start scan');
      expect(relay.requests, hasLength(i + 1));
      expect(relay.requests.last.url.toString(), '$url/api/discover');
      expect(relay.requests.last.bodyBytes,
          utf8.encode(jsonEncode({'range': label})));
    }
  });
}
