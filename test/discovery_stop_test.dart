import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:amt_manager/bridge/api.dart' as api;
import 'package:amt_manager/bridge/api/stop.dart';
import 'package:amt_manager/bridge/frb_generated.dart';
import 'package:amt_manager/services/discovery_run.dart';
import 'package:amt_manager/services/discovery_service.dart';
import 'package:amt_manager/services/relay_trust.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:amt_manager/widgets/discovery_progress.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

const _url = 'https://relay.example';

class _Storage extends Fake implements StorageService {
  @override
  Future<String?> getRelayServerUrl() async => _url;
  @override
  Future<Map<String, String>> relayHeaders() async => {};
}

class _Client extends Fake implements http.Client {
  final started = Completer<void>();
  final reply = Completer<http.Response>();
  int closes = 0;
  int reads = 0;
  Object? postedBody;
  @override
  void close() => closes++;
  @override
  Future<http.Response> post(Uri url,
      {Map<String, String>? headers, Object? body, Encoding? encoding}) {
    postedBody = body;
    started.complete();
    return reply.future;
  }

  @override
  Future<http.Response> get(Uri url, {Map<String, String>? headers}) async {
    reads++;
    return http.Response('{"devices":[]}', 200);
  }
}

class _Trust extends Fake implements RelayTrust {
  final client = _Client();
  @override
  Future<http.Client> clientFor(String relayUrl) async => client;
}

void main() {
  test('stopping a normalized scan closes once and never reads inventory',
      () async {
    final trust = _Trust();
    final phases = <DiscoveryStage>[];
    final run = DiscoveryRun(phases.add);
    final service = DiscoveryService.forTest(
        storage: _Storage(), clientFor: trust.clientFor);
    final result =
        service.discover(range: ' 192.0.2.077 / 024 ', relay: _url, run: run);
    await trust.client.started.future;
    expect(jsonDecode(trust.client.postedBody! as String),
        {'range': '192.0.2.0/24'});
    run.cancel();
    run.cancel();
    expect(trust.client.closes, 1);
    trust.client.reply.complete(http.Response('{}', 200));
    await expectLater(result, throwsA(anything));
    expect(trust.client.reads, 0);
    expect(trust.client.closes, 1);
    expect(phases, [DiscoveryStage.relay]);
  });

  test('an invalid range never starts a cancellable relay scan', () async {
    final trust = _Trust();
    final phases = <DiscoveryStage>[];
    final service = DiscoveryService.forTest(
        storage: _Storage(), clientFor: trust.clientFor);
    await expectLater(
        service.discover(
            range: '192.0.2.5/15', relay: _url, run: DiscoveryRun(phases.add)),
        throwsFormatException);
    expect(phases, isEmpty);
    expect(trust.client.started.isCompleted, isFalse);
    expect(trust.client.reads, 0);
  });

  test('new run after cancellation can reach inventory and close normally',
      () async {
    final trust = _Trust();
    final phases = <DiscoveryStage>[];
    final run = DiscoveryRun(phases.add);
    final service = DiscoveryService.forTest(
        storage: _Storage(), clientFor: trust.clientFor);
    final first = DiscoveryRun(phases.add)..cancel();
    await expectLater(
        service.discover(relay: _url, run: first), throwsStateError);
    expect(trust.client.started.isCompleted, isFalse);
    trust.client.reply.complete(http.Response('{}', 200));
    expect(await service.discover(relay: _url, run: run), isEmpty);
    run.cancel();
    expect(trust.client.reads, 1);
    expect(trust.client.closes, 1);
    expect(phases, [DiscoveryStage.relay, DiscoveryStage.inventory]);
  });

  testWidgets(
      'elapsed time survives phase changes and the stop action is reachable',
      (tester) async {
    tester.view.physicalSize = const Size(320, 660);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var stopped = false;
    Widget panel(DiscoveryStage stage) => MaterialApp(
        home: Scaffold(
            body:
                DiscoveryProgress(stage: stage, onStop: () => stopped = true)));
    await tester.pumpWidget(panel(DiscoveryStage.local));
    expect(find.text('Scanning for AMT devices'), findsOneWidget);
    await tester.pumpWidget(panel(DiscoveryStage.relay));
    expect(find.text('Waiting for the relay'), findsOneWidget);
    await tester.pump(const Duration(seconds: 64));
    await tester.pumpWidget(panel(DiscoveryStage.inventory));
    expect(find.text('1:04'), findsOneWidget);
    expect(find.text('Getting the device list from the relay'), findsOneWidget);
    await tester.tap(find.text('Stop scan'));
    expect(stopped, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  final library = Platform.environment['AMT_TEST_CORE'];
  test('native stop can interrupt a pending loopback operation', () async {
    await RustLib.init(externalLibrary: ExternalLibrary.open(library!));
    final stop = DiscoveryStop.create();
    try {
      final work = api.discoverUntilStopped(
          timeoutSecs: BigInt.from(20), range: '127.0.0.1', stop: stop);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      stop.cancel();
      await expectLater(
          work.timeout(const Duration(seconds: 3)),
          throwsA(
              predicate((e) => e.toString().contains('Discovery cancelled'))));
    } finally {
      stop.dispose();
    }
  }, skip: library == null ? 'Requires AMT_TEST_CORE' : false);
}
