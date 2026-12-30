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

/// The synchronous native session operations used by the decoder.
abstract interface class H264Backend {
  BigInt? open();
  bool feed(BigInt id, Uint8List payload);
  DecodedPicture? nextFrame(BigInt id);
  void close(BigInt id);
}

class _NativeBackend implements H264Backend {
  const _NativeBackend();

  @override
  BigInt? open() =>
      RustLib.instance.initialized ? bridge.h264OpenSession() : null;

  @override
  bool feed(BigInt id, Uint8List payload) =>
      bridge.h264SessionFeed(sessionId: id, data: payload);

  @override
  DecodedPicture? nextFrame(BigInt id) {
    final frame = bridge.h264SessionNextFrame(sessionId: id);
    if (frame == null) return null;
    return DecodedPicture(
      width: frame.width,
      height: frame.height,
      rgba: frame.rgba,
      sequence: frame.sequence.toInt(),
      keyframe: frame.keyframe,
    );
  }

  @override
  void close(BigInt id) => bridge.h264SessionClose(sessionId: id);
}

/// Client-side wrapper around a Rust openh264 decode session.
class H264DecoderService {
  H264DecoderService({H264Backend? backend})
      : _backend = backend ?? const _NativeBackend();

  final H264Backend _backend;
  BigInt? _sessionId;
  var _frames = StreamController<DecodedPicture>.broadcast();
  Timer? _pollTimer;
  bool _pictureReady = false;
  int? _lastSequence;

  /// Each session ends its stream on close or polling failure.
  /// Subscribe again after a successful reopen.
  Stream<DecodedPicture> get frames => _frames.stream;

  bool get isOpen => _sessionId != null;

  /// Opening twice reuses the live session. An unavailable native backend
  /// returns false so the caller can show stream statistics alone.
  bool open() {
    if (isOpen) return true;
    final id = _backend.open();
    if (id == null) return false;
    if (_frames.isClosed) {
      _frames = StreamController<DecodedPicture>.broadcast();
    }
    _sessionId = id;
    _pollTimer = Timer.periodic(const Duration(milliseconds: 33), _poll);
    return true;
  }

  void feed(Uint8List payload) {
    final id = _sessionId;
    if (id == null) return;
    try {
      // Keep a pending picture across intervening partial slices. Multiple
      // pictures before the next tick coalesce into a single native read.
      if (_backend.feed(id, payload)) _pictureReady = true;
    } catch (_) {
      // Corrupt slices are recoverable. Wait for the next keyframe.
    }
  }

  /// Relinquish ownership before calling into native code or notifying
  /// listeners. An old stream finishing cannot close a reopened session.
  Future<void> close() {
    final id = _sessionId;
    _sessionId = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    _lastSequence = null;
    _pictureReady = false;
    final done = _frames.close();
    if (id != null) {
      try {
        _backend.close(id);
      } catch (_) {
        // The native side may have already discarded a failed session.
      }
    }
    return done;
  }

  void _poll(Timer timer) {
    final id = _sessionId;
    if (timer != _pollTimer || id == null || !_pictureReady) return;
    _pictureReady = false;
    try {
      final frame = _backend.nextFrame(id);
      if (frame == null || frame.sequence == _lastSequence) return;
      _lastSequence = frame.sequence;
      _frames.add(frame);
    } catch (_) {
      unawaited(close());
    }
  }
}
