import 'dart:async';
import 'dart:io';

import 'relay_trust.dart';

/// Only display a known message. Network errors can contain credentials,
/// signed URLs or untrusted response bodies.
enum Failure implements Exception {
  denied('Access denied. Check the account and relay token.'),
  offline('Device or network offline. Check the address and connection.'),
  relay('Relay unavailable. Check the relay address in Settings.'),
  timeout('Connection timed out. Check the network and try again.'),
  trust('Verify the certificate fingerprint before reconnecting.'),
  cancelled('Cancelled. No connection was made.'),
  expired('Session ended. Reconnect to request a new session.'),
  unknown('Could not connect. Check the target and try again.');

  const Failure(this.message);
  final String message;

  static void checkRelay(int status) {
    if (status == 401 || status == 403) throw denied;
    if (status == 408 || status == 504) throw timeout;
    if (status < 200 || status >= 300) throw relay;
  }

  static Failure from(Object error, {bool viaRelay = false}) {
    if (error is Failure) return error;
    if (error is RelayPinMismatchException) {
      return error.pinned == '(unconfirmed)' ? cancelled : trust;
    }
    if (error is TimeoutException) return timeout;
    if (error is HandshakeException) return trust;
    final detail = error.toString().toLowerCase();
    if (detail.contains('cancel')) return cancelled;
    if (detail.contains('timed out') || detail.contains('timeout')) {
      return timeout;
    }
    if (detail.contains('certificate') || detail.contains('fingerprint')) {
      return trust;
    }
    if (RegExp(r'\b(?:401|403)\b|permission|authenticat|credentials|access denied')
        .hasMatch(detail)) {
      return denied;
    }
    if (viaRelay || detail.contains('relay')) return relay;
    if (error is SocketException ||
        detail.contains('unreachable') ||
        detail.contains('refused')) {
      return offline;
    }
    return unknown;
  }
}
