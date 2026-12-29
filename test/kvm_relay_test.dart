import 'dart:async';
import 'dart:convert';

import 'package:amt_manager/services/kvm_service.dart';
import 'package:amt_manager/screens/terminal_screen.dart';
import 'package:amt_manager/providers/device_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:amt_manager/services/relay_trust.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class _Devices extends DevicesNotifier {
  @override
  DevicesState build() => const DevicesState();
}

class _Storage extends Fake implements StorageService {
  @override
  Future<String?> getRelayServerUrl() async => 'https://relay.example';
  @override
  Future<Map<String, String>> relayHeaders() async =>
      {'Content-Type': 'application/json', 'X-Relay-Token': 'test'};
}

class _Sink extends Fake implements WebSocketSink {
  bool closed = false;
  final packets = <dynamic>[];

  @override
  void add(dynamic event) => packets.add(event);

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    closed = true;
  }
}

class _Channel extends Fake implements WebSocketChannel {
  final incoming = StreamController<dynamic>();
  @override
  final _Sink sink = _Sink();
  @override
  Stream<dynamic> get stream => incoming.stream;
  @override
  Future<void> get ready => Future.value();
}

class _Relay extends Fake implements RelayTrust {
  final requests = <String>[];
  _Relay({this.protocol = 'kvm'});
  final String protocol;
  var socket = _Channel();
  bool failUpgrade = false;

  @override
  Future<http.Client> clientFor(String relayUrl) async =>
      MockClient((request) async {
        expect(request.headers['X-Relay-Token'], 'test');
        requests.add(request.url.path);
        if (request.url.path == '/api/$protocol/start') {
          expect(jsonDecode(request.body), {'deviceId': 'd1'});
          return http.Response(
              jsonEncode({
                'sessionId': 's1',
                'wsUrl': '/ws/$protocol?session=s1&ticket=once',
              }),
              200);
        }
        expect(jsonDecode(request.body), {'sessionId': 's1'});
        return http.Response('{}', 200);
      });

  @override
  Future<WebSocketChannel> connectWebSocket(Uri wsUri) async {
    expect(wsUri.toString(),
        'wss://relay.example/ws/$protocol?session=s1&ticket=once');
    if (failUpgrade) throw StateError('upgrade failed');
    return socket;
  }
}

void main() {
  testWidgets(
      'serial drops its listener, closes its socket and reconnects with a fresh grant',
      (tester) async {
    final relay = _Relay(protocol: 'serial')..failUpgrade = true;
    await tester.pumpWidget(ProviderScope(
        overrides: [devicesProvider.overrideWith(_Devices.new)],
        child: MaterialApp(
            home: TerminalScreen(
                deviceId: 'd1', storage: _Storage(), relay: relay))));
    Future<void> connect(String label) async {
      await tester.tap(find.text(label));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();
    }

    await connect('Connect');
    expect(find.textContaining('Relay unavailable'), findsOneWidget);
    expect(relay.requests.last, '/api/serial/stop');
    relay.failUpgrade = false;
    await connect('Reconnect');
    expect(find.text('Disconnect'), findsOneWidget);
    expect(relay.socket.incoming.hasListener, isTrue);
    relay.socket.incoming.addError(StateError('offline'));
    await tester.pump();
    await tester.pump();
    expect(relay.socket.incoming.hasListener, isFalse);
    expect(relay.socket.sink.closed, isTrue);
    relay.socket = _Channel();
    await connect('Reconnect');
    expect(relay.socket.incoming.hasListener, isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(relay.socket.incoming.hasListener, isFalse);
    expect(relay.socket.sink.closed, isTrue);
    expect(relay.requests, [
      for (var i = 0; i < 3; i++) ...['/api/serial/start', '/api/serial/stop']
    ]);
  });

  test('relay input and remote close use the same session', () async {
    final relay = _Relay();
    final service = KvmService(relay: relay, storage: _Storage());
    var disconnects = 0;
    service.onDisconnected = () => disconnects++;
    await service.startSession('d1', 'https://relay.example');
    const event = [5, 1, 0, 1, 0, 2];
    service.sendInput(event);
    expect(relay.socket.sink.packets, [event]);
    relay.socket.incoming.addError(StateError('connection lost'));
    await relay.socket.incoming.close();
    expect(disconnects, 1);
    await service.stopSession();
    expect(relay.socket.sink.closed, isTrue);
    expect(relay.requests, ['/api/kvm/start', '/api/kvm/stop']);
  });

  test('a failed upgrade still releases the relay registration', () async {
    final relay = _Relay()..failUpgrade = true;
    final service = KvmService(relay: relay, storage: _Storage());
    await expectLater(
        service.startSession('d1', 'https://relay.example'), throwsStateError);
    await service.stopSession();
    expect(relay.requests, ['/api/kvm/start', '/api/kvm/stop']);
  });
}
