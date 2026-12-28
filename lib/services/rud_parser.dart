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

  final BytesBuilder _buffer = BytesBuilder(copy: false);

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
    _buffer.add(chunk);
    final data = _buffer.toBytes();
    final frames = <RudFrame>[];
    var offset = 0;

    while (data.length - offset >= headerSize) {
      final headerByte = data[offset];
      final length =
          (data[offset + 1] << 16) | (data[offset + 2] << 8) | data[offset + 3];

      if (length == 0 || length > maxFrameSize) {
        // Implausible length: drop one byte and try to resync.
        offset += 1;
        _resyncs += 1;
        continue;
      }

      if (data.length - offset - headerSize < length) {
        break; // Incomplete frame; wait for more data.
      }

      final payload = Uint8List.sublistView(
        data,
        offset + headerSize,
        offset + headerSize + length,
      );
      final isKeyframe = (headerByte & 0x80) != 0;
      frames.add(RudFrame(
        headerByte: headerByte,
        isKeyframe: isKeyframe,
        payload: payload,
      ));
      _totalFrames += 1;
      if (isKeyframe) _keyframes += 1;
      offset += headerSize + length;
    }

    // Keep any trailing partial frame for the next feed().
    _buffer.clear();
    _buffer.add(data.sublist(offset));
    return frames;
  }

  /// Clear buffered data and statistics (e.g. when a session restarts).
  void reset() {
    _buffer.clear();
    _totalFrames = 0;
    _keyframes = 0;
    _resyncs = 0;
  }
}
