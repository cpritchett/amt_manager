/// KVM session state — tracks remote desktop session
library;

class KvmSession {
  final String sessionId;
  final String deviceId;
  final KvmState state;
  final int width;
  final int height;
  final int fps;

  const KvmSession({
    required this.sessionId,
    required this.deviceId,
    this.state = KvmState.disconnected,
    this.width = 1920,
    this.height = 1080,
    this.fps = 30,
  });

  bool get isConnected => state == KvmState.connected;
  bool get isConnecting => state == KvmState.connecting;

  KvmSession copyWith({
    String? sessionId,
    String? deviceId,
    KvmState? state,
    int? width,
    int? height,
    int? fps,
  }) {
    return KvmSession(
      sessionId: sessionId ?? this.sessionId,
      deviceId: deviceId ?? this.deviceId,
      state: state ?? this.state,
      width: width ?? this.width,
      height: height ?? this.height,
      fps: fps ?? this.fps,
    );
  }
}

/// KVM session states
enum KvmState {
  disconnected,
  connecting,
  connected,
  paused,
  error,
}
