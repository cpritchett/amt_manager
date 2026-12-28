import 'dart:async';
import 'dart:typed_data';

import '../bridge/api.dart' as bridge;
import '../bridge/frb_generated.dart';

/// One decoded picture: RGBA pixels plus metadata.
class DecodedPicture {
  /// Pixel width.
  final int width;

  /// Pixel height.
  final int height;

  /// Packed RGBA bytes, row-major (`width * height * 4` long).
  final Uint8List rgba;

  /// Monotonic sequence number within the decode session.
  final int sequence;

  /// True when the picture came from an IDR (keyframe).
  final bool keyframe;

  const DecodedPicture({
    required this.width,
    required this.height,
    required this.rgba,
    required this.sequence,
    required this.keyframe,
  });
}

/// Client-side wrapper around the Rust openh264 decode session.
///
/// RUD video payloads are fed in with [feed]; decoded pictures arrive on
/// [frames] as RGBA byte buffers ready for rendering. Decoding happens in
/// rust-core (openh264) so no platform player or texture widget is needed.
class H264DecoderService {
  BigInt? _sessionId;
  final StreamController<DecodedPicture> _frames =
      StreamController<DecodedPicture>.broadcast();
  Timer? _pollTimer;
  int _lastSequence = -1;

  /// Stream of decoded pictures for rendering.
  Stream<DecodedPicture> get frames => _frames.stream;

  /// Whether a decode session is currently open.
  bool get isOpen => _sessionId != null;

  /// Open a decode session backed by the Rust core.
  ///
  /// Returns false when the Rust core is unavailable (relay-only fallback
  /// mode); callers should degrade to stats-only display in that case.
  bool open() {
    if (isOpen) return true;
    if (!RustLib.instance.initialized) return false;
    _sessionId = bridge.h264OpenSession();
    _lastSequence = -1;
    // Poll for new pictures at ~30 Hz. AMT KVM delivers at most ~30 fps,
    // and polling avoids needing a Rust→Dart stream channel for now.
    _pollTimer ??=
        Timer.periodic(const Duration(milliseconds: 33), (_) => _poll());
    return true;
  }

  /// Feed one RUD video payload into the decoder.
  void feed(Uint8List payload) {
    final id = _sessionId;
    if (id == null) return;
    try {
      bridge.h264SessionFeed(sessionId: id, data: payload);
    } catch (_) {
      // Corrupt slices are recoverable; wait for the next keyframe.
    }
  }

  /// Close the session and stop polling.
  Future<void> close() async {
    final id = _sessionId;
    _sessionId = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    if (id != null) {
      try {
        bridge.h264SessionClose(sessionId: id);
      } catch (_) {
        // Session already gone on the Rust side; ignore.
      }
    }
    await _frames.close();
  }

  void _poll() {
    final id = _sessionId;
    if (id == null) return;
    try {
      final frame = bridge.h264SessionNextFrame(sessionId: id);
      if (frame == null) return;
      final seq = frame.sequence.toInt();
      if (seq == _lastSequence) return;
      _lastSequence = seq;
      if (!_frames.isClosed) {
        _frames.add(DecodedPicture(
          width: frame.width,
          height: frame.height,
          rgba: frame.rgba,
          sequence: seq,
          keyframe: frame.keyframe,
        ));
      }
    } catch (_) {
      // Session torn down underneath us; stop polling.
      _pollTimer?.cancel();
      _pollTimer = null;
    }
  }
}
