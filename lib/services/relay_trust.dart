import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/io_client.dart';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'storage_service.dart';

/// Raised when a relay presents a certificate whose fingerprint does not match
/// the pin stored for that host. This is a hard failure — the connection is
/// refused and the user must re-pin explicitly (e.g. after reinstalling the
/// relay with a new self-signed certificate).
class RelayPinMismatchException implements Exception {
  final String host;
  final String pinned;
  final String presented;

  RelayPinMismatchException(this.host, this.pinned, this.presented);

  @override
  String toString() =>
      'Relay certificate mismatch for $host\npinned:    $pinned\npresented: $presented';
}

/// Callback invoked when an unknown relay certificate is first seen. The UI
/// shows the fingerprint and asks the user to confirm trust-on-first-use.
/// Returns true to pin and proceed, false to refuse the connection.
typedef TrustPrompt = Future<bool> Function(String host, String fingerprint);

/// Trust-on-first-use (TOFU) handling for relay TLS connections.
///
/// The relay always serves HTTPS/WSS with either an operator-provided or a
/// self-signed certificate. The app pins the leaf certificate's SHA-256
/// fingerprint per relay host (`host:port`):
/// - First contact: the fingerprint is shown to the user via
///   [onUnknownCertificate]; on confirmation it is persisted permanently in
///   app config.
/// - Later contacts: any mismatch is a hard failure ([RelayPinMismatchException]).
///
/// Plain `http://`/`ws://` URLs are rejected. The relay must use HTTPS/WSS.
class _PinnedRelayClient extends http.BaseClient {
  _PinnedRelayClient(this._inner, Uri origin)
      : _host = RelayTrust._normalizeHost(origin.host),
        _port = RelayTrust._effectivePort(origin);

  final http.Client _inner;
  final String _host;
  final int _port;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final url = request.url;
    if (url.scheme != 'https' ||
        RelayTrust._normalizeHost(url.host) != _host ||
        RelayTrust._effectivePort(url) != _port) {
      throw ArgumentError.value(
        url.toString(),
        'request.url',
        'Relay request must stay on https://$_host:$_port',
      );
    }
    request.followRedirects = false;
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

class _PinnedWsHttpClient implements HttpClient {
  _PinnedWsHttpClient(this._inner, Uri origin)
      : _host = RelayTrust._normalizeHost(origin.host),
        _port = RelayTrust._effectivePort(origin);

  final HttpClient _inner;
  final String _host;
  final int _port;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final scheme = url.scheme.toLowerCase();
    if ((scheme != 'https' && scheme != 'wss') ||
        RelayTrust._normalizeHost(url.host) != _host ||
        RelayTrust._effectivePort(url) != _port) {
      throw ArgumentError.value(
        url.toString(),
        'url',
        'Relay WebSocket request must stay on wss://$_host:$_port',
      );
    }
    final request = await _inner.openUrl(method, url);
    request.followRedirects = false;
    return request;
  }

  @override
  Duration? get connectionTimeout => _inner.connectionTimeout;

  @override
  set connectionTimeout(Duration? value) => _inner.connectionTimeout = value;

  @override
  set badCertificateCallback(
      bool Function(X509Certificate cert, String host, int port)? callback) {
    _inner.badCertificateCallback = callback;
  }

  @override
  void close({bool force = false}) => _inner.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Unexpected HttpClient call: ${invocation.memberName}');
}

class RelayTrust {
  RelayTrust(
    this._storage, {
    @visibleForTesting
    Future<String> Function(String host, int port)? probeFingerprint,
    @visibleForTesting
    HttpClient Function(SecurityContext context)? httpClientFactory,
    @visibleForTesting
    Duration handshakeTimeout = _defaultHandshakeTimeout,
    @visibleForTesting
    Duration wsConnectTimeout = _defaultWsConnectTimeout,
  })  : _probeFingerprint = probeFingerprint,
        _httpClientFactory = httpClientFactory,
        _handshakeTimeout = handshakeTimeout,
        _wsConnectTimeout = wsConnectTimeout;
  static const Duration _defaultHandshakeTimeout = Duration(seconds: 10);
  static const Duration _defaultWsConnectTimeout = Duration(seconds: 15);
  static final RelayTrust instance = RelayTrust(StorageService());
  final StorageService _storage;
  final Future<String> Function(String host, int port)? _probeFingerprint;
  final HttpClient Function(SecurityContext context)? _httpClientFactory;
  final Duration _handshakeTimeout;
  final Duration _wsConnectTimeout;
  final Map<String, Future<String>> _trustInFlight = {};

  /// Set by the UI layer at startup so [clientFor]/[connectWebSocket] can ask
  /// the user to confirm unknown certificates.
  TrustPrompt? onUnknownCertificate;

  /// Normalized `host:port` storage key for an HTTPS/WSS relay URI.
  static String hostKeyFor(Uri uri) =>
      _hostKey(_normalizeHost(uri.host), _effectivePort(uri));

  @visibleForTesting
  static http.Client guardClient(http.Client inner, Uri origin) =>
      _PinnedRelayClient(inner, origin);

  // Require the approved leaf on the request socket, even for a CA chain.
  // Capture the pin per client. Removing it in Settings affects new clients.
  Future<HttpClient> _client(Uri uri) async {
    final normalizedHost = _normalizeHost(uri.host);
    final effectivePort = _effectivePort(uri);
    final expected = await _ensureTrusted(
      _hostKey(normalizedHost, effectivePort),
      normalizedHost,
      effectivePort,
    );
    final context = SecurityContext(withTrustedRoots: false);
    final client =
        _httpClientFactory?.call(context) ?? HttpClient(context: context);
    client.badCertificateCallback = (cert, host, port) =>
        _normalizeHost(host) == normalizedHost &&
        port == effectivePort &&
        _normalize(formatFingerprint(cert.der)) == _normalize(expected);
    return client;
  }

  /// HTTP client for the given relay URL, honouring stored pins.
  ///
  /// For `https://`, the certificate fingerprint is verified (and on first
  /// contact confirmed by the user) before any request is sent. Throws
  /// [RelayPinMismatchException] on mismatch or refusal.
  Future<http.Client> clientFor(String relayUrl) async {
    final uri = Uri.parse(relayUrl);
    if (uri.scheme != 'https') {
      throw ArgumentError.value(
        relayUrl,
        'relayUrl',
        'Relay URL must use https://',
      );
    }
    return _PinnedRelayClient(IOClient(await _client(uri)), uri);
  }

  /// WebSocket channel for the given relay URL, honouring stored pins.
  ///
  /// Uses an [HttpClient] with a custom [HttpClient.badCertificateCallback]
  /// passed to `WebSocket.connect` via `customClient`, because the default
  /// connector exposes no certificate hook.
  Future<WebSocketChannel> connectWebSocket(Uri wsUri) async {
    if (wsUri.scheme != 'wss') {
      throw ArgumentError.value(
        wsUri.toString(),
        'wsUri',
        'Relay WebSocket URL must use wss://',
      );
    }
    final httpClient = await _client(wsUri);
    httpClient.connectionTimeout = _wsConnectTimeout;
    final pinnedClient = _PinnedWsHttpClient(httpClient, wsUri);
    var connected = false;
    final connectFuture = WebSocket.connect(
      wsUri.toString(),
      customClient: pinnedClient,
    );
    try {
      final ws = await connectFuture.timeout(_wsConnectTimeout);
      connected = true;
      return IOWebSocketChannel(ws);
    } finally {
      pinnedClient.close(force: !connected);
      if (!connected) {
        // Avoid unhandled async errors or leaked sockets if connect completes late.
        connectFuture.then<void>(
          (ws) => ws.close().then<void>((_) {}, onError: (Object _) {}),
          onError: (Object _) {},
        );
      }
    }
  }

  /// Verify (and on first contact, capture + confirm) the relay's certificate
  /// fingerprint for [hostKey]. Serialized per normalized host key so
  /// concurrent requests neither stack prompts nor overwrite a persisted pin.
  /// Throws [RelayPinMismatchException] on mismatch or when the user declines
  /// to trust an unknown certificate.
  Future<String> _ensureTrusted(String hostKey, String host, int port) {
    final normalizedHost = _normalizeHost(host);
    final normalizedKey = _hostKey(normalizedHost, port);
    final existing = _trustInFlight[normalizedKey];
    if (existing != null) return existing;
    late final Future<String> future;
    future = _ensureTrustedUnlocked(normalizedKey, normalizedHost, port)
        .whenComplete(() {
      if (identical(_trustInFlight[normalizedKey], future)) {
        _trustInFlight.remove(normalizedKey);
      }
    });
    _trustInFlight[normalizedKey] = future;
    return future;
  }

  Future<String> _ensureTrustedUnlocked(
      String hostKey, String host, int port) async {
    final fingerprint =
        await (_probeFingerprint?.call(host, port) ?? _tlsFingerprint(host, port));
    final pinned = await _storage.getRelayPin(hostKey);
    if (pinned != null) {
      if (_normalize(fingerprint) != _normalize(pinned)) {
        throw RelayPinMismatchException(hostKey, pinned, fingerprint);
      }
      return pinned;
    }
    final prompt = onUnknownCertificate;
    if (prompt == null || !await prompt(hostKey, fingerprint)) {
      throw RelayPinMismatchException(hostKey, '(unconfirmed)', fingerprint);
    }
    // Re-check after awaiting the prompt so a pin persisted elsewhere is never
    // overwritten.
    final latestPin = await _storage.getRelayPin(hostKey);
    if (latestPin != null) {
      if (_normalize(fingerprint) != _normalize(latestPin)) {
        throw RelayPinMismatchException(hostKey, latestPin, fingerprint);
      }
      return latestPin;
    }
    await _storage.setRelayPin(hostKey, fingerprint);
    return fingerprint;
  }

  /// Connect over TLS and return the leaf certificate's SHA-256 fingerprint
  /// (colon-separated uppercase hex), without validating the chain.
  Future<String> _tlsFingerprint(String host, int port) async {
    final raw = await Socket.connect(host, port, timeout: _handshakeTimeout);
    SecureSocket? secure;
    final upgrade = SecureSocket.secure(
      raw,
      // TOFU: chain validation is replaced by our own fingerprint check.
      onBadCertificate: (_) => true,
    );
    try {
      secure = await upgrade.timeout(_handshakeTimeout);
      final cert = secure.peerCertificate;
      if (cert == null) {
        throw RelayPinMismatchException(
            _hostKey(host, port), '(none)', '(no peer certificate)');
      }
      return formatFingerprint(cert.der);
    } finally {
      if (secure != null) {
        secure.destroy();
      } else {
        raw.destroy();
        // Avoid unhandled async errors if the timed-out handshake settles late.
        upgrade.then<void>((s) => s.destroy(), onError: (Object _) {});
      }
    }
  }

  static int _effectivePort(Uri uri) => uri.port == 0 ? 443 : uri.port;

  static String _normalizeHost(String host) {
    var normalized = host.trim().toLowerCase();
    while (normalized.endsWith('.')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }

  static String _hostKey(String host, int port) =>
      '${_normalizeHost(host)}:$port';

  /// SHA-256 fingerprint of a DER-encoded certificate as colon-separated
  /// uppercase hex pairs (matches what most TLS inspection tools display).
  static String formatFingerprint(Uint8List der) {
    final digest = sha256.convert(der);
    final parts = digest.bytes
        .map((b) => b.toRadixString(16).toUpperCase().padLeft(2, '0'));
    return parts.join(':');
  }

  static String _normalize(String fp) => fp.replaceAll(':', '').toUpperCase();
}
