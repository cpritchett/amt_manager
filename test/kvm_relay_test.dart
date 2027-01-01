import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:amt_manager/services/kvm_service.dart';
import 'package:amt_manager/models/tab_session.dart';
import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/models/capabilities.dart';
import 'package:amt_manager/providers/capability_provider.dart';
import 'package:amt_manager/providers/storage_provider.dart';
import 'package:amt_manager/screens/desktop_tabs.dart';
import 'package:amt_manager/widgets/device_inventory_section.dart';
import 'package:amt_manager/services/device_inventory.dart';
import 'package:xterm/xterm.dart';
import 'package:amt_manager/widgets/kvm_video_view.dart';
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

class _SerialDevices extends DevicesNotifier {
  @override
  DevicesState build() => DevicesState(devices: [
        AmtDevice(
            id: 'd1',
            name: 'Atlas',
            ipAddress: '192.0.2.10',
            lastSeen: DateTime(2026))
      ]);
}

class _Storage extends Fake implements StorageService {
  @override
  Future<String?> getConfig(String key) async => null;
  @override
  Future<String?> getRelayServerUrl() async => 'https://relay.example';
  @override
  Future<Map<String, String>> relayHeaders() async =>
      {'Content-Type': 'application/json', 'X-Relay-Token': 'test'};
}

class _Sink extends Fake implements WebSocketSink {
  bool closed = false;
  int closeCalls = 0;
  final packets = <dynamic>[];

  @override
  void add(dynamic event) => packets.add(event);

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    closeCalls++;
    closed = true;
  }
}

class _Channel extends Fake implements WebSocketChannel {
  _Channel({Future<void>? readyFuture, this.throwOnCancel = false})
      : _readyFuture = readyFuture ?? Future.value();

  final incoming = StreamController<dynamic>();
  final Future<void> _readyFuture;
  final bool throwOnCancel;
  void Function(dynamic event)? lastOnData;
  @override
  final _Sink sink = _Sink();
  @override
  Stream<dynamic> get stream => throwOnCancel
      ? _ThrowingCancelStream(onListen: (cb) => lastOnData = cb)
      : incoming.stream;
  @override
  Future<void> get ready => _readyFuture;
}

class _Relay extends Fake implements RelayTrust {
  final requests = <String>[];
  _Relay({this.protocol = 'kvm'});
  final String protocol;
  var socket = _Channel();
  bool failUpgrade = false;
  bool legacy = false;
  bool hangStart = false;
  bool recordOnly = false;
  Uri? lastWsUri;

  @override
  Future<http.Client> clientFor(String relayUrl) async =>
      MockClient((request) async {
        if (!recordOnly) {
          expect(request.headers['X-Relay-Token'], 'test');
        }
        requests.add(request.url.path);
        if (request.url.path == '/api/$protocol/start') {
          if (hangStart) {
            await Completer<void>().future;
          }
          if (!recordOnly) {
            expect(jsonDecode(request.body), {'deviceId': 'd1'});
          }
          return http.Response(
              jsonEncode({
                'sessionId': 's1',
                if (protocol == 'kvm' && !legacy) 'videoFormat': 'rgba-v1',
                'wsUrl': '/ws/$protocol?session=s1&ticket=once',
              }),
              200);
        }
        if (!recordOnly) {
          expect(jsonDecode(request.body), {'sessionId': 's1'});
        }
        return http.Response('{}', 200);
      });

  @override
  Future<WebSocketChannel> connectWebSocket(Uri wsUri) async {
    lastWsUri = wsUri;
    if (!recordOnly) {
      expect(wsUri.toString(),
          'wss://relay.example/ws/$protocol?session=s1&ticket=once');
    }
    if (failUpgrade) throw StateError('upgrade failed');
    return socket;
  }
}

class _ThrowingCancelStream extends Stream<dynamic> {
  _ThrowingCancelStream({this.onListen});
  final void Function(void Function(dynamic event)? onData)? onListen;

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    onListen?.call(onData);
    return _ThrowingCancelSubscription();
  }
}

class _ThrowingCancelSubscription extends Fake
    implements StreamSubscription<dynamic> {
  @override
  Future<void> cancel() async => throw StateError('cancel failed');
}

void main() {
  testWidgets(
      'Back from a connected serial console restores the address in the open tab',
      (tester) async {
    final relay = _Relay(protocol: 'serial');
    final storage = _Storage();
    await tester.pumpWidget(ProviderScope(
        overrides: [
          devicesProvider.overrideWith(_SerialDevices.new),
          storageProvider.overrideWithValue(storage),
          capabilitiesProvider.overrideWith((ref, d) async =>
              const DeviceCapabilities(serial: Availability.enabled)),
          inventoryProvider.overrideWith(
              (ref, d) async => DeviceInventory.demo(d.amtVersion)),
        ],
        child:
            MaterialApp(home: DesktopTabs(route: (settings, device, session) {
          expect(settings.name, '/device/d1/terminal');
          return MaterialPageRoute<void>(
              builder: (_) => TerminalScreen(
                  deviceId: device.id,
                  storage: storage,
                  relay: relay,
                  session: session));
        }))));
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap(find.text('Atlas'));
    await tap(find.text('Terminal'));
    await tap(find.text('Connect'));
    final label = find.byTooltip('Atlas · 192.0.2.10:16993');
    expect(find.descendant(of: label, matching: find.text('Serial connected')),
        findsOneWidget);
    await tap(find.byTooltip('Back'));
    await tap(find.text('Disconnect').last);
    expect(find.text('Overview'), findsOneWidget);
    expect(find.descendant(of: label, matching: find.text('192.0.2.10:16993')),
        findsOneWidget);
    expect(relay.requests, ['/api/serial/start', '/api/serial/stop']);
    await tap(find.byTooltip('Close Atlas'));
    expect(find.byType(AlertDialog), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets(
      'serial keeps reading but blocks output until input is enabled again',
      (tester) async {
    final relay = _Relay(protocol: 'serial');
    final tab = TabSession()..active = true;
    await tester.pumpWidget(ProviderScope(
        overrides: [devicesProvider.overrideWith(_Devices.new)],
        child: MaterialApp(
            home: TerminalScreen(
                deviceId: 'd1',
                storage: _Storage(),
                relay: relay,
                session: tab))));
    await tester.tap(find.text('Connect'));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(tab.value, SessionStatus.serial);
    final terminal =
        tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
    terminal.onOutput!('a');
    tab.hide();
    terminal.onOutput!('b');
    relay.socket.incoming.add('still connected');
    await tester.pump();
    expect(terminal.buffer.getText(), contains('still connected'));
    tab.active = true;
    terminal.onOutput!('c');
    expect(relay.socket.sink.packets, [utf8.encode('a')]);
    await tester.tap(find.text('Enable input'));
    await tester.pump();
    terminal.onOutput!('d');
    expect(relay.socket.sink.packets.last, utf8.encode('d'));
    relay.socket.incoming.addError(StateError('offline'));
    await tester.pump();
    expect(tab.value, SessionStatus.lost);
    expect(relay.socket.sink.closed, isTrue);
  });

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

  // The same two pixels as the TLS device in relay-server/src/tests.rs.
  final snapshot = Uint8List.fromList(
      [65, 77, 84, 49, 0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 224, 255, 224, 0, 0, 255]);
  test('a legacy relay is stopped before opening its raw socket', () async {
    final relay = _Relay()..legacy = true;
    final service = KvmService(relay: relay, storage: _Storage());
    await expectLater(
        service.startSession('d1', 'https://relay.example'), throwsStateError);
    expect(relay.lastWsUri, isNull);
    expect(relay.requests, ['/api/kvm/start', '/api/kvm/stop']);
  });
  test('invalid relay pictures disconnect without enabling input', () async {
    for (final bad in [
      snapshot.sublist(1),
      [...snapshot]..[7] = 0,
      [...snapshot]..[4] = 1,
      [...snapshot]..[0] = 0,
      snapshot.sublist(0, 16)
    ]) {
      final relay = _Relay();
      final service = KvmService(relay: relay, storage: _Storage());
      final ended = Completer<void>();
      service.onDisconnected = () => ended.complete();
      await service.startSession('d1', 'https://relay.example');
      relay.socket.incoming.add(bad);
      await ended.future;
      expect(service.latest, isNull);
      expect(service.frameCount, 0);
      await service.stopSession();
    }
  });

  testWidgets('a picture received before the view opens is rendered',
      (tester) async {
    final relay = _Relay();
    final service = KvmService(relay: relay, storage: _Storage());
    await service.startSession('d1', 'https://relay.example');
    final first = service.decodedFrames.first;
    relay.socket.incoming.add(snapshot);
    await first;
    Size? desktopSize;
    await tester.pumpWidget(MaterialApp(
        home: KvmVideoView(
            service: service,
            desktop: (size, image) {
              desktopSize = size;
              return image;
            })));
    for (var i = 0; i < 50 && desktopSize == null; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(desktopSize, const Size(2, 1));
    expect(find.byType(RawImage), findsOneWidget);
    await service.stopSession();
    await tester.pump();
    expect(find.byType(RawImage), findsNothing);
  });

  test('relay input and remote close use the same session', () async {
    final relay = _Relay();
    final service = KvmService(relay: relay, storage: _Storage());
    var disconnects = 0;
    service.onDisconnected = () => disconnects++;
    await service.startSession('d1', 'https://relay.example');
    const event = [5, 1, 0, 1, 0, 2];
    service.sendInput(event);
    expect(relay.socket.sink.packets, isEmpty);
    final first = service.decodedFrames.first;
    relay.socket.incoming.add(snapshot);
    final picture = await first;
    expect([picture.width, picture.height], [2, 1]);
    expect(picture.rgba, [0, 0, 224, 255, 224, 0, 0, 255]);
    expect(service.latest, same(picture));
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

  test('normalizes uppercase HTTPS scheme to wss', () async {
    final relay = _Relay();
    final service = KvmService(relay: relay, storage: _Storage());
    await service.startSession('d1', 'HTTPS://relay.example');
    expect(relay.lastWsUri?.scheme, 'wss');
    await service.stopSession();
  });

  test('stopSession is idempotent and safe before startSession', () async {
    final fresh = KvmService(relay: _Relay(), storage: _Storage());
    await fresh.stopSession();
    await fresh.stopSession();

    final relay = _Relay();
    final service = KvmService(relay: relay, storage: _Storage());
    await service.startSession('d1', 'https://relay.example');
    await service.stopSession();
    await service.stopSession();
    expect(relay.socket.sink.closeCalls, 1);
    expect(relay.requests, ['/api/kvm/start', '/api/kvm/stop']);
  });

  test('stopSession closes WebSocket sink and stops relay when cancel throws',
      () async {
    final relay = _Relay();
    final throwingChannel = _Channel(throwOnCancel: true);
    relay.socket = throwingChannel;
    final service = KvmService(relay: relay, storage: _Storage());
    await service.startSession('d1', 'https://relay.example');
    await expectLater(service.stopSession(), throwsStateError);
    expect(throwingChannel.sink.closed, isTrue);
    expect(relay.requests, ['/api/kvm/start', '/api/kvm/stop']);
    // Late data after the session is closed must not throw.
    throwingChannel.lastOnData?.call([0x80, 0x00, 0x00, 0x01, 0x42]);
  });

  testWidgets('startSession times out hanging start POST after 20s',
      (tester) async {
    final relay = _Relay()
      ..hangStart = true
      ..recordOnly = true;
    final service = KvmService(relay: relay, storage: _Storage());
    Object? caught;
    var done = false;
    final future =
        service.startSession('d1', 'https://relay.example').then<void>(
      (_) => done = true,
      onError: (Object e) {
        caught = e;
        done = true;
      },
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 21));
    await tester.pump();
    expect(done, isTrue);
    await future;
    expect(caught, isA<TimeoutException>());
    await service.stopSession();
  });

  testWidgets('startSession times out hanging WebSocket ready after 15s',
      (tester) async {
    final relay = _Relay()..recordOnly = true;
    relay.socket = _Channel(readyFuture: Completer<void>().future);
    final service = KvmService(relay: relay, storage: _Storage());
    Object? caught;
    var done = false;
    final future =
        service.startSession('d1', 'https://relay.example').then<void>(
      (_) => done = true,
      onError: (Object e) {
        caught = e;
        done = true;
      },
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 16));
    await tester.pump();
    expect(done, isTrue);
    await future;
    expect(caught, isA<TimeoutException>());
    await tester.runAsync(() => service.stopSession());
    expect(relay.socket.sink.closed, isTrue);
    expect(relay.requests, ['/api/kvm/start', '/api/kvm/stop']);
  });
}
