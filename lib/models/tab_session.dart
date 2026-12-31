import 'package:flutter/foundation.dart';

enum SessionStatus {
  idle(''),
  opening('Connecting…'),
  kvm('KVM connected'),
  serial('Serial connected'),
  lost('Disconnected');

  const SessionStatus(this.label);
  final String label;
  bool get needsConfirmation =>
      this == opening || this == kvm || this == serial;
}

/// Each desktop navigator owns one of these. The route still owns the transport.
class TabSession extends ValueNotifier<SessionStatus> {
  TabSession() : super(SessionStatus.idle);

  bool active = false;
  VoidCallback? releaseInput;

  void hide() {
    releaseInput?.call();
    active = false;
  }
}
