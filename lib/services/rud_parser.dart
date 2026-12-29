import 'dart:typed_data';

/// One complete AMT Redirection Video (RUD) frame extracted from the byte
/// stream tunneled through the relay.
class RudFrame {
  /// Raw first header byte (version + flags).
  final int headerByte;

  /// True when the frame's keyframe flag bit is set.
  final bool isKeyframe;

  /// Encoded video payload (H.264 data for video frames).
  final Uint8List payload;

  const RudFrame({
    required this.headerByte,
    required this.isKeyframe,
    required this.payload,
  });
}

/// Incremental parser for AMT RUD framing.
///
/// Each RUD packet begins with a 4-byte header:
///   * byte 0: version (high nibble) and flags; bit 0x80 marks a keyframe
///   * bytes 1-3: 24-bit big-endian payload length
///
/// Frames may arrive split across WebSocket messages, so callers feed
/// arbitrary chunks and receive zero or more complete frames. Data that
/// cannot be framed (implausible lengths) is skipped one byte at a time
/// until a valid header is found.
class RudParser {
  static const int headerSize = 4;

  /// Sanity cap so a corrupted length field cannot allocate huge buffers.
  static const int maxFrameSize = 4 * 1024 * 1024;

  /// Hard cap on pending buffered bytes to prevent unbounded memory growth.
  static const int maxBufferSize = 2 * maxFrameSize;

  static const int _compactThreshold = 64 * 1024;

  Uint8List _buffer = Uint8List(0);
  int _readOffset = 0;
  int _writeOffset = 0;

  int get _pendingLength => _writeOffset - _readOffset;

  int _totalFrames = 0;
  int _keyframes = 0;
  int _resyncs = 0;

  /// Total complete frames parsed since [reset].
  int get frameCount => _totalFrames;

  /// Frames whose keyframe flag was set.
  int get keyframeCount => _keyframes;

  /// Number of times the parser had to resync after bad data.
  int get resyncCount => _resyncs;

  /// Feed a chunk of the byte stream; returns any frames completed by it.
  List<RudFrame> feed(List<int> chunk) {
    if (chunk.isEmpty) return const [];
    if (chunk.length > maxBufferSize ||
        _pendingLength + chunk.length > maxBufferSize) {
      // Drop oversized input cleanly instead of growing memory unboundedly.
      _readOffset = 0;
      _writeOffset = 0;
      _resyncs += 1;
      return const [];
    }

    _append(chunk);
    final frames = <RudFrame>[];

    while (_pendingLength >= headerSize) {
      final headerByte = _buffer[_readOffset];
      final length = (_buffer[_readOffset + 1] << 16) |
          (_buffer[_readOffset + 2] << 8) |
          _buffer[_readOffset + 3];

      if (length == 0 || length > maxFrameSize) {
        // Implausible length: drop one byte and try to resync.
        _readOffset += 1;
        _resyncs += 1;
        continue;
      }

      if (_pendingLength - headerSize < length) {
        break; // Incomplete frame; wait for more data.
      }

      // Copy out of the reusable ring/cursor buffer so future compaction
      // cannot overwrite emitted payloads.
      final payloadStart = _readOffset + headerSize;
      final payload = _buffer.sublist(payloadStart, payloadStart + length);
      final isKeyframe = (headerByte & 0x80) != 0;
      frames.add(RudFrame(
        headerByte: headerByte,
        isKeyframe: isKeyframe,
        payload: payload,
      ));
      _totalFrames += 1;
      if (isKeyframe) _keyframes += 1;
      _readOffset = payloadStart + length;
    }

    if (_readOffset == _writeOffset) {
      _readOffset = 0;
      _writeOffset = 0;
    } else if (_readOffset >= _compactThreshold &&
        _readOffset >= _pendingLength) {
      _compact();
    }
    return frames;
  }

  void _append(List<int> chunk) {
    final pending = _pendingLength;
    final needed = pending + chunk.length;
    if (_buffer.length - _writeOffset < chunk.length) {
      if (needed <= _buffer.length) {
        _compact();
      } else {
        var newCapacity = _buffer.isEmpty ? 1024 : _buffer.length * 2;
        if (newCapacity < needed) newCapacity = needed;
        if (newCapacity > maxBufferSize) newCapacity = maxBufferSize;
        final next = Uint8List(newCapacity);
        if (pending > 0) {
          next.setRange(0, pending, _buffer, _readOffset);
        }
        _buffer = next;
        _readOffset = 0;
        _writeOffset = pending;
      }
    }
    _buffer.setRange(_writeOffset, _writeOffset + chunk.length, chunk);
    _writeOffset += chunk.length;
  }

  void _compact() {
    final pending = _pendingLength;
    if (pending > 0 && _readOffset > 0) {
      _buffer.setRange(0, pending, _buffer, _readOffset);
    }
    _readOffset = 0;
    _writeOffset = pending;
  }

  /// Clear buffered data and statistics (e.g. when a session restarts).
  void reset() {
    _buffer = Uint8List(0);
    _readOffset = 0;
    _writeOffset = 0;
    _totalFrames = 0;
    _keyframes = 0;
    _resyncs = 0;
  }
}
