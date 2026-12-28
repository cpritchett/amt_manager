/// Serial-over-LAN session state
library;

class SerialSession {
  final String sessionId;
  final String deviceId;
  final int baudRate;
  final SerialState state;

  const SerialSession({
    required this.sessionId,
    required this.deviceId,
    this.baudRate = 115200,
    this.state = SerialState.disconnected,
  });

  bool get isConnected => state == SerialState.connected;

  SerialSession copyWith({
    String? sessionId,
    String? deviceId,
    int? baudRate,
    SerialState? state,
  }) {
    return SerialSession(
      sessionId: sessionId ?? this.sessionId,
      deviceId: deviceId ?? this.deviceId,
      baudRate: baudRate ?? this.baudRate,
      state: state ?? this.state,
    );
  }
}

enum SerialState {
  disconnected,
  connecting,
  connected,
  error,
}
