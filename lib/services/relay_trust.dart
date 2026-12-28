import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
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
class RelayTrust {
  RelayTrust._();
  static final RelayTrust instance = RelayTrust._();

  final StorageService _storage = StorageService();

  /// Set by the UI layer at startup so [clientFor]/[connectWebSocket] can ask
  /// the user to confirm unknown certificates.
  TrustPrompt? onUnknownCertificate;

  /// In-memory mirror of stored pins so synchronous certificate callbacks can
  /// enforce them without awaiting storage.
  final Map<String, String> _pinCache = {};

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
    final hostKey = _hostKey(uri.host, uri.port);
    await _ensureTrusted(hostKey, uri.host, uri.port);
    final ioClient = HttpClient();
    // Enforce the pin during the actual handshake too, so a hostile server
    // swapping certificates between the probe and the request cannot slip by.
    ioClient.badCertificateCallback =
        (cert, host, port) => _pinMatches(hostKey, cert.der);
    return IOClient(ioClient);
  }

  /// WebSocket channel for the given relay URL, honouring stored pins.
  ///
  /// Uses an [HttpClient] with a custom [HttpClient.badCertificateCallback]
  /// passed to `WebSocket.connect` via [IOWebSocketChannel.connect]'s
  /// `customClient` parameter, because the default connector exposes no
  /// certificate hook.
  Future<WebSocketChannel> connectWebSocket(Uri wsUri) async {
    if (wsUri.scheme != 'wss') {
      throw ArgumentError.value(
        wsUri.toString(),
        'wsUri',
        'Relay WebSocket URL must use wss://',
      );
    }
    final hostKey = _hostKey(wsUri.host, wsUri.port);
    await _ensureTrusted(hostKey, wsUri.host, wsUri.port);
    final httpClient = HttpClient();
    httpClient.badCertificateCallback =
        (cert, host, port) => _pinMatches(hostKey, cert.der);
    return IOWebSocketChannel.connect(
      wsUri,
      customClient: httpClient,
    );
  }

  /// Verify (and on first contact, capture + confirm) the relay's certificate
  /// fingerprint for [hostKey]. Throws [RelayPinMismatchException] on mismatch
  /// or when the user declines to trust an unknown certificate.
  Future<void> _ensureTrusted(String hostKey, String host, int port) async {
    final fingerprint = await _tlsFingerprint(host, port);
    final pinned = await _storage.getRelayPin(hostKey) ?? _pinCache[hostKey];
    if (pinned != null) {
      if (_normalize(fingerprint) != _normalize(pinned)) {
        throw RelayPinMismatchException(hostKey, pinned, fingerprint);
      }
      _pinCache[hostKey] = pinned;
      return;
    }
    final prompt = onUnknownCertificate;
    if (prompt == null || !await prompt(hostKey, fingerprint)) {
      throw RelayPinMismatchException(hostKey, '(unconfirmed)', fingerprint);
    }
    await _storage.setRelayPin(hostKey, fingerprint);
    _pinCache[hostKey] = fingerprint;
  }

  /// Synchronous pin check used inside certificate callbacks.
  bool _pinMatches(String hostKey, Uint8List der) {
    final fingerprint = formatFingerprint(der);
    final pinned = _pinCache[hostKey];
    if (pinned == null) return false;
    return _normalize(fingerprint) == _normalize(pinned);
  }

  /// Connect over TLS and return the leaf certificate's SHA-256 fingerprint
  /// (colon-separated uppercase hex), without validating the chain.
  Future<String> _tlsFingerprint(String host, int port) async {
    final socket = await SecureSocket.connect(
      host,
      port,
      // TOFU: chain validation is replaced by our own fingerprint check.
      onBadCertificate: (_) => true,
    );
    try {
      final cert = socket.peerCertificate;
      if (cert == null) {
        throw RelayPinMismatchException(
            '$host:$port', '(none)', '(no peer certificate)');
      }
      return formatFingerprint(cert.der);
    } finally {
      await socket.close();
    }
  }

  static String _hostKey(String host, int port) => '$host:$port';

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
