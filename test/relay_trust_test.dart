import 'dart:async';
import 'dart:io';

import 'package:amt_manager/services/relay_trust.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _MemoryPins extends Fake implements StorageService {
  final Map<String, String> pins = {};
  int getCalls = 0;
  int setCalls = 0;
  Future<void> Function(String hostKey)? onGetPin;

  @override
  Future<String?> getRelayPin(String hostKey) async {
    getCalls++;
    await onGetPin?.call(hostKey);
    return pins[hostKey];
  }

  @override
  Future<void> setRelayPin(String hostKey, String fingerprint) async {
    setCalls++;
    pins[hostKey] = fingerprint;
  }
}

class _TrackingHttpClient extends Fake implements HttpClient {
  _TrackingHttpClient(this._inner);

  final HttpClient _inner;
  final List<bool> closeForceCalls = [];
  Duration? seenConnectionTimeout;

  @override
  Duration? get connectionTimeout => _inner.connectionTimeout;

  @override
  set connectionTimeout(Duration? value) {
    seenConnectionTimeout = value;
    _inner.connectionTimeout = value;
  }

  @override
  set badCertificateCallback(
      bool Function(X509Certificate cert, String host, int port)? callback) {
    _inner.badCertificateCallback = callback;
  }

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      _inner.openUrl(method, url);

  @override
  void close({bool force = false}) {
    closeForceCalls.add(force);
    _inner.close(force: force);
  }
}

void main() {
  group('RelayTrust.guardClient', () {
    test('disables redirects and allows normalized same-origin HTTPS requests',
        () async {
      bool? seenFollowRedirects;
      final inner = MockClient((request) async {
        seenFollowRedirects = request.followRedirects;
        return http.Response('ok', 200);
      });
      final client = RelayTrust.guardClient(
        inner,
        Uri.parse('https://RELAY.EXAMPLE.:443'),
      );
      final response = await client.get(
        Uri.parse('https://relay.example/api/devices'),
        headers: {'X-Relay-Token': 'test-token'},
      );
      expect(response.statusCode, 200);
      expect(seenFollowRedirects, isFalse);
      client.close();
    });

    test('rejects http downgrade, different host, and different port',
        () async {
      var forwarded = 0;
      final inner = MockClient((request) async {
        forwarded++;
        return http.Response('ok', 200);
      });
      final client = RelayTrust.guardClient(
        inner,
        Uri.parse('https://relay.example:8443'),
      );
      expect(
        () => client.get(Uri.parse('http://relay.example:8443/api/devices')),
        throwsArgumentError,
      );
      expect(
        () => client.get(Uri.parse('https://evil.example:8443/api/devices')),
        throwsArgumentError,
      );
      expect(
        () => client.get(Uri.parse('https://relay.example:443/api/devices')),
        throwsArgumentError,
      );
      expect(forwarded, 0);
      client.close();
    });
  });

  group('RelayTrust scheme checks and hostKeyFor', () {
    test('clientFor rejects non-https URLs and connectWebSocket rejects non-wss',
        () async {
      final trust = RelayTrust(_MemoryPins());
      await expectLater(
        trust.clientFor('http://relay.example'),
        throwsArgumentError,
      );
      await expectLater(
        trust.connectWebSocket(Uri.parse('ws://relay.example/ws')),
        throwsArgumentError,
      );
    });

    test('hostKeyFor normalizes host and defaults missing port to 443', () {
      expect(
        RelayTrust.hostKeyFor(Uri.parse('wss://RELAY.EXAMPLE./ws')),
        'relay.example:443',
      );
      expect(
        RelayTrust.hostKeyFor(Uri.parse('https://RELAY.EXAMPLE.')),
        'relay.example:443',
      );
      expect(
        RelayTrust.hostKeyFor(Uri.parse('wss://relay.example:8443/ws')),
        'relay.example:8443',
      );
    });
  });

  group('RelayTrust TOFU normalization and serialization', () {
    test('serializes concurrent prompts per normalized host key', () async {
      final storage = _MemoryPins();
      var probes = 0;
      var prompts = 0;
      final promptGate = Completer<void>();
      final trust = RelayTrust(
        storage,
        probeFingerprint: (host, port) async {
          probes++;
          return 'AA:BB:CC';
        },
      );
      trust.onUnknownCertificate = (hostKey, fp) async {
        prompts++;
        expect(hostKey, 'relay.example:443');
        expect(fp, 'AA:BB:CC');
        await promptGate.future;
        return true;
      };

      final first = trust.clientFor('https://RELAY.EXAMPLE.');
      final second = trust.clientFor('https://relay.example:443');
      await Future<void>.delayed(Duration.zero);
      expect(probes, 1);
      expect(prompts, 1);
      promptGate.complete();

      final clients = await Future.wait([first, second]);
      for (final client in clients) {
        client.close();
      }
      expect(storage.pins, {'relay.example:443': 'AA:BB:CC'});
      expect(storage.setCalls, 1);
    });

    test('concurrent calls for different host keys do not block each other',
        () async {
      final storage = _MemoryPins();
      final seenHosts = <String>[];
      final releaseAll = Completer<void>();
      final trust = RelayTrust(
        storage,
        probeFingerprint: (host, port) async {
          seenHosts.add('$host:$port');
          return 'AA:BB:CC';
        },
      );
      trust.onUnknownCertificate = (hostKey, fp) async {
        if (seenHosts.length == 2 && !releaseAll.isCompleted) {
          releaseAll.complete();
        }
        await releaseAll.future.timeout(const Duration(seconds: 2));
        return true;
      };

      final clients = await Future.wait([
        trust.clientFor('https://relay-a.example:443'),
        trust.clientFor('https://relay-b.example:443'),
      ]);
      for (final client in clients) {
        client.close();
      }
      expect(seenHosts.toSet(), {'relay-a.example:443', 'relay-b.example:443'});
    });

    test('does not overwrite a pin persisted while awaiting prompt (match)',
        () async {
      final storage = _MemoryPins();
      final trust = RelayTrust(
        storage,
        probeFingerprint: (host, port) async => 'AA:BB:CC',
      );
      trust.onUnknownCertificate = (hostKey, fp) async {
        // Simulate another instance saving the same pin before user confirms.
        storage.pins[hostKey] = 'aa:bb:cc';
        return true;
      };

      final client = await trust.clientFor('https://RELAY.EXAMPLE.');
      client.close();
      expect(storage.setCalls, 0);
      expect(storage.pins['relay.example:443'], 'aa:bb:cc');
    });

    test('does not overwrite a pin persisted while awaiting prompt (mismatch)',
        () async {
      final storage = _MemoryPins();
      final trust = RelayTrust(
        storage,
        probeFingerprint: (host, port) async => 'AA:BB:CC',
      );
      trust.onUnknownCertificate = (hostKey, fp) async {
        storage.pins[hostKey] = 'DD:EE:FF';
        return true;
      };

      await expectLater(
        trust.clientFor('https://relay.example'),
        throwsA(isA<RelayPinMismatchException>()),
      );
      expect(storage.setCalls, 0);
      expect(storage.pins['relay.example:443'], 'DD:EE:FF');
    });

    test('clears in-flight lock after failure so retry proceeds', () async {
      final storage = _MemoryPins();
      var attempts = 0;
      final trust = RelayTrust(
        storage,
        probeFingerprint: (host, port) async => 'AA:BB:CC',
      );
      trust.onUnknownCertificate = (hostKey, fp) async {
        attempts++;
        return attempts > 1;
      };

      await expectLater(
        trust.clientFor('https://relay.example'),
        throwsA(isA<RelayPinMismatchException>()),
      );
      final client = await trust.clientFor('https://relay.example');
      client.close();
      expect(attempts, 2);
      expect(storage.pins['relay.example:443'], 'AA:BB:CC');
    });

    test(
        'onUnknownCertificate throwing unexpected error does not wedge concurrent callers',
        () async {
      final storage = _MemoryPins();
      var attempts = 0;
      final gate = Completer<void>();
      final trust = RelayTrust(
        storage,
        probeFingerprint: (host, port) async => 'AA:BB:CC',
      );
      trust.onUnknownCertificate = (hostKey, fp) async {
        attempts++;
        if (attempts == 1) {
          await gate.future;
          throw StateError('dialog crashed');
        }
        return true;
      };

      final first = trust.clientFor('https://relay.example');
      final second = trust.clientFor('https://RELAY.EXAMPLE.:443');
      await Future<void>.delayed(Duration.zero);
      gate.complete();

      await expectLater(first, throwsA(isA<StateError>()));
      await expectLater(second, throwsA(isA<StateError>()));

      // Lock must be released so a subsequent retry succeeds.
      final client = await trust.clientFor('https://relay.example');
      client.close();
      expect(attempts, 2);
      expect(storage.pins['relay.example:443'], 'AA:BB:CC');
    });

    test('connectWebSocket without explicit port uses normalized :443 pin',
        () async {
      final storage = _MemoryPins()..pins['relay.example:443'] = 'AA:BB:CC';
      int? probedPort;
      final created = <_TrackingHttpClient>[];
      final trust = RelayTrust(
        storage,
        probeFingerprint: (host, port) async {
          probedPort = port;
          return 'AA:BB:CC';
        },
        httpClientFactory: (ctx) {
          final wrapped = _TrackingHttpClient(HttpClient(context: ctx));
          created.add(wrapped);
          return wrapped;
        },
        wsConnectTimeout: const Duration(milliseconds: 150),
      );

      // Connection will fail (no server on relay.example:443), so assert the
      // pin lookup and probe port used 443 rather than 0, and client closed.
      await expectLater(
        trust.connectWebSocket(Uri.parse('wss://RELAY.EXAMPLE./ws')),
        throwsA(anything),
      );
      expect(probedPort, 443);
      expect(storage.getCalls, 1);
      expect(created.single.closeForceCalls, [true]);
      expect(
        created.single.seenConnectionTimeout,
        const Duration(milliseconds: 150),
      );
    });
  });

  group('RelayTrust loopback TLS and WebSocket', () {
    Directory? tempDir;
    SecurityContext? serverContext;

    setUpAll(() async {
      tempDir = await Directory.systemTemp.createTemp('amt-relay-trust-test-');
      final certPath = '${tempDir!.path}/cert.pem';
      final keyPath = '${tempDir!.path}/key.pem';
      final result = await Process.run('openssl', [
        'req',
        '-x509',
        '-newkey',
        'rsa:2048',
        '-keyout',
        keyPath,
        '-out',
        certPath,
        '-days',
        '1',
        '-nodes',
        '-subj',
        '/CN=127.0.0.1',
      ]);
      if (result.exitCode != 0) {
        fail('openssl failed: ${result.stderr}');
      }
      serverContext = SecurityContext()
        ..useCertificateChain(certPath)
        ..usePrivateKey(keyPath);
    });

    tearDownAll(() async {
      await tempDir?.delete(recursive: true);
    });

    test('clientFor does not follow redirect from https to http', () async {
      var httpTargetHit = false;
      final httpTarget = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      httpTarget.listen((req) {
        httpTargetHit = true;
        req.response.write('leaked');
        req.response.close();
      });
      final httpsServer = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        serverContext!,
      );
      httpsServer.listen((req) {
        req.response.statusCode = HttpStatus.found;
        req.response.headers.set(
          HttpHeaders.locationHeader,
          'http://127.0.0.1:${httpTarget.port}/steal',
        );
        req.response.close();
      });
      addTearDown(() async {
        await httpsServer.close(force: true);
        await httpTarget.close(force: true);
      });

      final storage = _MemoryPins();
      final trust = RelayTrust(storage)
        ..onUnknownCertificate = (host, fp) async => true;
      final client =
          await trust.clientFor('https://127.0.0.1:${httpsServer.port}');
      try {
        final response = await client.get(
          Uri.parse('https://127.0.0.1:${httpsServer.port}/start'),
          headers: {'X-Relay-Token': 'test-token'},
        );
        expect(response.statusCode, HttpStatus.found);
        expect(httpTargetHit, isFalse);
      } finally {
        client.close();
      }
    });

    test('connectWebSocket closes HttpClient with force=false on success',
        () async {
      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        serverContext!,
      );
      server.listen((req) async {
        if (WebSocketTransformer.isUpgradeRequest(req)) {
          final ws = await WebSocketTransformer.upgrade(req);
          ws.add('pong');
          await ws.close();
        } else {
          req.response.statusCode = HttpStatus.internalServerError;
          await req.response.close();
        }
      });
      addTearDown(() => server.close(force: true));

      final created = <_TrackingHttpClient>[];
      final storage = _MemoryPins();
      final trust = RelayTrust(
        storage,
        httpClientFactory: (ctx) {
          final wrapped = _TrackingHttpClient(HttpClient(context: ctx));
          created.add(wrapped);
          return wrapped;
        },
      )..onUnknownCertificate = (host, fp) async => true;

      final channel = await trust
          .connectWebSocket(Uri.parse('wss://127.0.0.1:${server.port}/ws'));
      expect(await channel.stream.first, 'pong');
      await channel.sink.close();
      expect(created.single.closeForceCalls, [false]);
    });

    test('connectWebSocket closes HttpClient with force=true on failure',
        () async {
      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        serverContext!,
      );
      server.listen((req) async {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      });
      addTearDown(() => server.close(force: true));

      final created = <_TrackingHttpClient>[];
      final storage = _MemoryPins();
      final trust = RelayTrust(
        storage,
        httpClientFactory: (ctx) {
          final wrapped = _TrackingHttpClient(HttpClient(context: ctx));
          created.add(wrapped);
          return wrapped;
        },
      )..onUnknownCertificate = (host, fp) async => true;

      await expectLater(
        trust.connectWebSocket(Uri.parse('wss://127.0.0.1:${server.port}/ws')),
        throwsA(isA<WebSocketException>()),
      );
      expect(created.single.closeForceCalls, [true]);
    });

    test('tlsFingerprint probe destroys socket cleanly on non-TLS peer',
        () async {
      final raw = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      raw.listen((socket) {
        socket.write('not-tls');
        socket.flush();
      });
      addTearDown(raw.close);

      final trust = RelayTrust(_MemoryPins())
        ..onUnknownCertificate = (host, fp) async => true;
      await expectLater(
        trust
            .clientFor('https://127.0.0.1:${raw.port}')
            .timeout(const Duration(seconds: 5)),
        throwsA(anyOf(isA<HandshakeException>(), isA<TlsException>())),
      );
    });

    test('connectWebSocket rejects 302 redirect to http without following it',
        () async {
      var httpTargetHit = false;
      final httpTarget = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      httpTarget.listen((req) {
        httpTargetHit = true;
        req.response.write('leaked');
        req.response.close();
      });
      final httpsServer = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        serverContext!,
      );
      httpsServer.listen((req) {
        req.response.statusCode = HttpStatus.found;
        req.response.headers.set(
          HttpHeaders.locationHeader,
          'http://127.0.0.1:${httpTarget.port}/steal',
        );
        req.response.close();
      });
      addTearDown(() async {
        await httpsServer.close(force: true);
        await httpTarget.close(force: true);
      });

      final created = <_TrackingHttpClient>[];
      final trust = RelayTrust(
        _MemoryPins(),
        httpClientFactory: (ctx) {
          final wrapped = _TrackingHttpClient(HttpClient(context: ctx));
          created.add(wrapped);
          return wrapped;
        },
      )..onUnknownCertificate = (host, fp) async => true;

      await expectLater(
        trust.connectWebSocket(
            Uri.parse('wss://127.0.0.1:${httpsServer.port}/ws')),
        throwsA(isA<WebSocketException>()),
      );
      expect(httpTargetHit, isFalse);
      expect(created.single.closeForceCalls, [true]);
    });

    test('connectWebSocket times out a stalled upgrade and force-closes client',
        () async {
      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        serverContext!,
      );
      final heldResponses = <HttpResponse>[];
      server.listen((req) {
        // Hold the upgrade response open indefinitely.
        heldResponses.add(req.response);
      });
      addTearDown(() async {
        for (final r in heldResponses) {
          await r.detachSocket().then((s) => s.destroy(), onError: (_) {});
        }
        await server.close(force: true);
      });

      final created = <_TrackingHttpClient>[];
      final trust = RelayTrust(
        _MemoryPins(),
        wsConnectTimeout: const Duration(milliseconds: 150),
        httpClientFactory: (ctx) {
          final wrapped = _TrackingHttpClient(HttpClient(context: ctx));
          created.add(wrapped);
          return wrapped;
        },
      )..onUnknownCertificate = (host, fp) async => true;

      await expectLater(
        trust
            .connectWebSocket(Uri.parse('wss://127.0.0.1:${server.port}/ws'))
            .timeout(const Duration(seconds: 5)),
        throwsA(isA<TimeoutException>()),
      );
      expect(created.single.closeForceCalls, [true]);
    });

    test('tlsFingerprint times out against a silent peer stalling TLS handshake',
        () async {
      final sockets = <Socket>[];
      final raw = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      raw.listen((socket) {
        // Accept TCP and stay silent so TLS handshake never completes.
        sockets.add(socket);
      });
      addTearDown(() async {
        for (final s in sockets) {
          s.destroy();
        }
        await raw.close();
      });

      final trust = RelayTrust(
        _MemoryPins(),
        handshakeTimeout: const Duration(milliseconds: 150),
      )..onUnknownCertificate = (host, fp) async => true;

      await expectLater(
        trust
            .clientFor('https://127.0.0.1:${raw.port}')
            .timeout(const Duration(seconds: 5)),
        throwsA(isA<TimeoutException>()),
      );
      // Confirm in-flight lock was released after timeout.
      await expectLater(
        trust
            .clientFor('https://127.0.0.1:${raw.port}')
            .timeout(const Duration(seconds: 5)),
        throwsA(isA<TimeoutException>()),
      );
    });
  });
}
