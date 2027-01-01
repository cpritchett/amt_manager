import 'dart:async';
import 'dart:convert';

import 'package:amt_manager/demo.dart';
import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/providers/kvm_provider.dart';
import 'package:amt_manager/screens/kvm_screen.dart';
import 'package:amt_manager/services/device_reads.dart';
import 'package:amt_manager/services/kvm_consent.dart';
import 'package:amt_manager/services/relay_trust.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

const uri = WsmanConsent.resource;
final device = AmtDevice(
    id: 'lab', name: 'Lab', ipAddress: '192.0.2.10', lastSeen: DateTime(2026));

String response(String tag, String fields) =>
    '<s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope"><s:Body>'
    '<h:$tag xmlns:h="$uri">$fields</h:$tag></s:Body></s:Envelope>';

String status(int policy, int state) => response(
    'IPS_OptInService',
    '<h:OptInRequired>$policy</h:OptInRequired><h:OptInState>$state</h:OptInState>'
        '<h:OptInDisplayTimeout>60</h:OptInDisplayTimeout>');

class _Store extends Fake implements StorageService {
  @override
  Future<String?> getRelayServerUrl() async => 'https://relay.example';
  @override
  Future<String?> getRelayPin(String key) async => 'ab' * 32;
  @override
  Future<Map<String, String>> relayHeaders() async =>
      {'X-Relay-Token': 'fixture'};
}

class _Relay extends Fake implements RelayTrust {
  bool? secure;
  final actions = <String>[];
  @override
  Future<http.Client> clientFor(String url) async => MockClient((req) async {
        expect(req.url.toString(), 'https://relay.example/api/wsman/proxy');
        final payload = jsonDecode(req.body);
        expect(payload['deviceId'], 'lab');
        final action = payload['action'] as String;
        actions.add(action);
        return http.Response(
            jsonEncode({
              'status': 'ok',
              if (secure != null) 'consentTls': secure,
              'body': action.startsWith('Get@')
                  ? status(1, 0)
                  : response(
                      'StartOptIn_OUTPUT', '<h:ReturnValue>0</h:ReturnValue>')
            }),
            200);
      });
}

class _Peer implements KvmConnection, ConsentSource {
  int state = 0, starts = 0, cancels = 0, sent = 0, opens = 0, closes = 0;
  bool wait = false, neverConfirm = false;
  Completer<void>? delay;
  @override
  Future<KvmConsent?> consentFor(AmtDevice target) async =>
      WsmanConsent((action, resource, body) async {
        expect(resource, uri);
        if (action == 'Get') return status(0xffffffff, state);
        final method = action.split('/').last;
        expect(action, '$uri/$method');
        expect(body, startsWith('<h:${method}_INPUT xmlns:h="$uri">'));
        int result = 0;
        switch (method) {
          case 'StartOptIn':
            starts++;
            await delay?.future;
            state = wait ? 1 : 2;
          case 'SendOptInCode':
            sent++;
            if (body.contains('<h:OptInCode>1234</h:OptInCode>')) {
              if (!neverConfirm) state = 3;
            } else {
              result = 2066;
            }
          case 'CancelOptIn':
            cancels++;
            state = 0;
          default:
            fail('Unexpected consent operation');
        }
        return response(
            '${method}_OUTPUT', '<h:ReturnValue>$result</h:ReturnValue>');
      }, () => true, () {});
  @override
  Future<void> open(AmtDevice target, VoidCallback disconnected) async {
    opens++;
  }

  @override
  Future<void> close() async {
    closes++;
  }

  @override
  void send(List<int> bytes) {}
  @override
  Widget display(DesktopBuilder desktop) => const SizedBox();
}

void main() {
  test('none, KVM and all policies respect every defined state', () async {
    for (final (policy, raw, expected) in [
      (0, 0, ConsentState.ready),
      (1, 0, ConsentState.required),
      (0xffffffff, 1, ConsentState.requested),
      (1, 2, ConsentState.displayed),
      (1, 3, ConsentState.ready),
      (1, 4, ConsentState.ready),
    ]) {
      final client = WsmanConsent(
          (a, u, b) async => status(policy, raw), () => true, () {});
      final info = await client.status();
      expect(info.state, expected);
      expect(info.timeout, const Duration(minutes: 1));
    }
  });
  test(
      'malformed replies, reserved states and unsafe code requests fail closed',
      () async {
    for (final xml in [
      null,
      status(2, 0),
      status(1, 6),
      '<html/>',
      response('IPS_OptInService', '')
    ]) {
      final c = WsmanConsent((a, u, b) async => xml, () => true, () {});
      await expectLater(c.status(), throwsA(ConsentFailure.unavailable));
    }
    final c =
        WsmanConsent((a, u, b) async => fail('no writes'), () => false, () {});
    await expectLater(c.submit('12345a'), throwsFormatException);
    await expectLater(c.submit('123456'), throwsA(ConsentFailure.insecure));
    await expectLater(c.request(), throwsA(ConsentFailure.insecure));
  });
  test('relay must confirm device TLS and read clients cannot request codes',
      () async {
    for (final secure in [null, false, true]) {
      final relay = _Relay()..secure = secure;
      final reads = DeviceReads(device, _Store(), relay);
      final read = (await reads.open())!;
      expect(() => read('$uri/StartOptIn', uri, ''), throwsArgumentError);
      reads.close();
      final channel =
          (await DeviceReads(device, _Store(), relay).openConsent())!;
      if (secure == true) {
        await channel.status();
        await channel.request();
      } else {
        await expectLater(channel.status(), throwsA(ConsentFailure.insecure));
        await expectLater(channel.request(), throwsA(ConsentFailure.insecure));
      }
      expect(relay.actions,
          ['Get@$uri', if (secure == true) '$uri/StartOptIn@$uri']);
      channel.close();
    }
  });

  Future<void> tap(WidgetTester t, String text) async {
    await t.tap(find.text(text).first);
    await t.pumpAndSettle();
  }

  Future<void> start(WidgetTester t, _Peer peer) async {
    await t.pumpWidget(ProviderScope(
        overrides: [kvmFactoryProvider.overrideWithValue(() => peer)],
        child: MaterialApp(home: KvmScreen(device: device))));
    await tap(t, 'Start KVM');
  }

  testWidgets('the code must be six digits and accepted before KVM opens',
      (t) async {
    final peer = _Peer();
    await start(t, peer);
    expect(peer.starts, 0);
    await tap(t, 'Request code');
    await t.enterText(find.byType(TextField), '123');
    await tap(t, 'Connect');
    expect(peer.sent, 0);
    await t.enterText(find.byType(TextField), '123456');
    await tap(t, 'Connect');
    expect(peer.opens, 0);
    expect(find.textContaining('rejected'), findsOneWidget);
    expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    await t.enterText(find.byType(TextField), '001234');
    await tap(t, 'Connect');
    expect([peer.starts, peer.sent, peer.opens, peer.cancels], [1, 2, 1, 0]);
    expect(find.text('View only'), findsOneWidget);
  });

  testWidgets('reconnect with existing permission needs no new prompt',
      (t) async {
    final peer = _Peer()..state = 3;
    await start(t, peer);
    await tap(t, 'Reconnect');
    expect([peer.opens, peer.starts], [2, 0]);
  });
  testWidgets('cancel never stops another operator’s prompt', (t) async {
    final peer = _Peer()..state = 2;
    await start(t, peer);
    await tap(t, 'Cancel');
    expect([peer.starts, peer.cancels, peer.opens], [0, 0, 0]);
    expect(find.text('Start KVM'), findsOneWidget);
  });
  testWidgets('waiting for display and cancelling releases our prompt once',
      (t) async {
    final peer = _Peer()..wait = true;
    await start(t, peer);
    await tap(t, 'Request code');
    expect(find.byType(TextField), findsNothing);
    peer.state = 2;
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    await tap(t, 'Cancel');
    expect([peer.starts, peer.cancels, peer.opens], [1, 1, 0]);
  });
  testWidgets('display deadline clears input and does not open KVM', (t) async {
    final peer = _Peer();
    await start(t, peer);
    await tap(t, 'Request code');
    await t.enterText(find.byType(TextField), '1234');
    await t.pump(const Duration(seconds: 61));
    await t.pumpAndSettle();
    expect(find.textContaining('expired'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(peer.opens, 0);
  });
  testWidgets('a success response alone does not open the console', (t) async {
    final peer = _Peer()..neverConfirm = true;
    await start(t, peer);
    await tap(t, 'Request code');
    await t.enterText(find.byType(TextField), '001234');
    await tap(t, 'Connect');
    expect(find.text(ConsentFailure.uncertain.message), findsOneWidget);
    expect([peer.sent, peer.opens], [1, 0]);
  });
  testWidgets('leaving during StartOptIn cancels a late prompt', (t) async {
    final peer = _Peer()..delay = Completer<void>();
    await start(t, peer);
    await t.tap(find.text('Request code'));
    await t.pump();
    await t.pumpWidget(const SizedBox());
    peer.delay!.complete();
    await t.pumpAndSettle();
    expect([peer.starts, peer.cancels, peer.opens, peer.closes], [1, 1, 0, 1]);
  });
  testWidgets(
      'a missing StartOptIn reply never repeats the request or opens KVM',
      (t) async {
    final peer = _Peer()..delay = Completer<void>();
    await start(t, peer);
    await t.tap(find.text('Request code'));
    await t.pump();
    await t.pump(const Duration(seconds: 11));
    await t.pumpAndSettle();
    expect(find.text(ConsentFailure.uncertain.message), findsOneWidget);
    peer.delay!.complete();
    await t.pumpAndSettle();
    expect([peer.starts, peer.sent, peer.opens], [1, 0, 0]);
  });

  testWidgets('offline demo accepts its sample code without a device',
      (t) async {
    await t.pumpWidget(const OfflineDemo());
    await t.pumpAndSettle();
    for (final label in ['Nightingale', 'KVM', 'Start KVM', 'Request code']) {
      await t.ensureVisible(find.text(label).first);
      await tap(t, label);
    }
    await t.enterText(find.byType(TextField), '042681');
    await tap(t, 'Connect');
    expect(find.text('View only'), findsOneWidget);
  });
}
