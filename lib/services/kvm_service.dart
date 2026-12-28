import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Size;
import 'package:web_socket_channel/web_socket_channel.dart';
import '../bridge/api.dart' as bridge;
import '../models/kvm_session.dart';
import 'h264_decoder_service.dart';
import 'relay_trust.dart';
import 'rud_parser.dart';
import 'storage_service.dart';

/// Service for managing KVM (WebRTC) streaming sessions
class KvmService {
  WebSocketChannel? _wsChannel;
  String? _sessionId;
  final _frameController = StreamController<RudFrame>.broadcast();
  final StorageService _storage = StorageService();
  final RudParser _parser = RudParser();
  StreamSubscription<dynamic>? _subscription;

  /// Handle of the direct CIRA KVM session, or null when running in relay
  /// mode.
  BigInt? _directSessionId;

  /// Desktop dimensions of the most recent direct-mode frame, used to map
  /// widget-space pointer coordinates onto absolute screen pixels.
  Size? _desktopSize;

  /// The desktop size reported by the device, or null before the first
  /// frame arrives (or in relay mode).
  Size? get desktopSize => _desktopSize;

  /// Polls the Rust-side KVM pump while a direct session is open.
  Timer? _pollTimer;

  /// H.264 decoder backed by the Rust core (openh264). Used by the relay
  /// path only; the direct path decodes RFB tiles inside the Rust core.
  final H264DecoderService _decoder = H264DecoderService();

  /// Unified stream of rendered pictures for [KvmVideoView]. Direct (RFB)
  /// sessions push decoded snapshots here from the poll timer; relay
  /// sessions pipe the H.264 decoder output into it.
  final _pictureController = StreamController<DecodedPicture>.broadcast();

  /// Subscription piping relay-mode H.264 pictures into [_pictureController].
  StreamSubscription<DecodedPicture>? _decoderSubscription;

  /// Number of RFB desktop snapshots delivered on the direct path.
  int _rfbFrameCount = 0;

  /// Stream of parsed AMT RUD video frames from the device (relay path).
  Stream<RudFrame> get videoFrames => _frameController.stream;

  /// Stream of decoded pictures ready for rendering, from either the direct
  /// RFB path or the relay H.264 path.
  Stream<DecodedPicture> get decodedFrames => _pictureController.stream;

  /// The active decode session, or null when H.264 decoding is unavailable.
  H264DecoderService? get decoder => _decoder.isOpen ? _decoder : null;

  /// Whether H.264 decoding is active for the current session.
  bool get decodingActive => _decoder.isOpen;

  /// Raw statistics about the incoming stream, for UI display.
  int get frameCount => _directSessionId != null ? _rfbFrameCount : _parser.frameCount;
  int get keyframeCount => _parser.keyframeCount;
  int get resyncCount => _parser.resyncCount;

  /// Start a KVM session directly against the device's CIRA redirection
  /// port (desktop mode; no relay involved).
  ///
  /// [username] defaults to 'admin' when null. [certFingerprint] is an
  /// optional lowercase hex SHA-256 pin enforced during the TLS handshake.
  Future<KvmSession> startDirectSession(
    String deviceId, {
    required String host,
    String? username,
    required String password,
    bool useTls = false,
    String? certFingerprint,
  }) async {
    final sessionId = await bridge.kvmOpenSession(
      host: host,
      username: username ?? 'admin',
      password: password,
      useTls: useTls,
      certFingerprint: certFingerprint,
    );

    _directSessionId = sessionId;
    _sessionId = 'direct-$deviceId';
    _rfbFrameCount = 0;

    // Poll the Rust-side KVM pump for decoded RFB snapshots and disconnects.
    // The Rust core already runs the full RFB conversation and decodes tiles
    // into RGBA frames, so no RudParser/H.264 stage is involved here.
    _pollTimer = Timer.periodic(const Duration(milliseconds: 30), (_) {
      final id = _directSessionId;
      if (id == null) return;
      try {
        if (bridge.kvmIsClosed(sessionId: id)) {
          _stopPolling();
          return;
        }
        final frames = bridge.kvmRead(sessionId: id);
        for (final frame in frames) {
          _rfbFrameCount++;
          _desktopSize = Size(frame.width.toDouble(), frame.height.toDouble());
          if (_pictureController.isClosed) continue;
          _pictureController.add(DecodedPicture(
            width: frame.width,
            height: frame.height,
            rgba: frame.rgba,
            sequence: frame.sequence.toInt(),
            keyframe: false,
          ));
        }
      } catch (_) {
        // Session vanished underneath us; stop polling quietly.
        _stopPolling();
      }
    });

    return KvmSession(
      sessionId: _sessionId!,
      deviceId: deviceId,
      state: KvmState.connected,
    );
  }

  /// Start a KVM session with an AMT device via relay server
  Future<KvmSession> startSession(String deviceId, String relayUrl) async {
    // Request session from relay server (TLS pins enforced for https URLs)
    final client = await RelayTrust.instance.clientFor(relayUrl);
    final response = await client.post(
      Uri.parse('$relayUrl/api/kvm/start'),
      headers: await _storage.relayHeaders(),
      body: jsonEncode({'deviceId': deviceId}),
    );

    if (response.statusCode != 200) {
      throw Exception('Failed to start KVM session');
    }

    final data = jsonDecode(response.body) as Map<String, dynamic>;
    _sessionId = data['sessionId'] as String;
    final wsUrl = data['wsUrl'] as String;

    // Connect with the short-lived, one-use ticket returned by the start
    // endpoint. The long-lived relay bearer token is never placed in a URL.
    final wsBase = Uri.parse(relayUrl.replaceFirst('http', 'ws'));
    final wsTarget = Uri.parse(wsUrl);
    final wsUri = wsBase.replace(
      path: wsTarget.path,
      queryParameters: wsTarget.queryParameters,
    );
    _wsChannel = await RelayTrust.instance.connectWebSocket(wsUri);
    _parser.reset();

    // Open the Rust-side H.264 decode session when the native library is
    // available; otherwise the UI falls back to stats-only display. Pipe
    // decoded pictures into the unified render stream either way.
    _decoder.open();
    _decoderSubscription = _decoder.frames.listen((picture) {
      if (!_pictureController.isClosed) {
        _pictureController.add(picture);
      }
    });

    // Listen for incoming video data and parse AMT RUD framing so the UI
    // receives whole frames instead of arbitrary tunnel chunks.
    _subscription = _wsChannel!.stream.listen(
      (message) {
        if (message is List<int>) {
          for (final frame in _parser.feed(message)) {
            _frameController.add(frame);
            if (_decoder.isOpen) {
              _decoder.feed(frame.payload);
            }
          }
        }
      },
      onError: (error) {
        // Log error but don't crash
      },
      onDone: () {
        // WebSocket closed
      },
    );

    return KvmSession(
      sessionId: _sessionId!,
      deviceId: deviceId,
      state: KvmState.connected,
    );
  }

  /// Send input event (keyboard/mouse) to the device
  void sendInput(List<int> data) {
    final direct = _directSessionId;
    if (direct != null) {
      bridge.kvmWrite(sessionId: direct, data: data);
      return;
    }
    _wsChannel?.sink.add(data);
  }

  /// Stop polling the Rust-side KVM pump.
  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  /// Stop the KVM session
  Future<void> stopSession() async {
    await _subscription?.cancel();
    _subscription = null;
    await _wsChannel?.sink.close();
    _wsChannel = null;
    _sessionId = null;
    _stopPolling();
    final direct = _directSessionId;
    if (direct != null) {
      try {
        bridge.kvmClose(sessionId: direct);
      } catch (_) {
        // Session already gone on the Rust side; nothing to clean up.
      }
      _directSessionId = null;
      _desktopSize = null;
    }
    await _decoderSubscription?.cancel();
    _decoderSubscription = null;
    _parser.reset();
    await _decoder.close();
    if (!_frameController.isClosed) {
      await _frameController.close();
    }
    if (!_pictureController.isClosed) {
      await _pictureController.close();
    }
  }
}
