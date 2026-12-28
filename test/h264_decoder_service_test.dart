import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:amt_manager/services/h264_decoder_service.dart';

void main() {
  group('H264DecoderService', () {
    test('open returns false when Rust core is not initialized', () {
      // In unit tests the native library is never loaded, so open() must
      // degrade gracefully instead of throwing.
      final service = H264DecoderService();
      expect(service.isOpen, isFalse);
      expect(service.open(), isFalse);
      expect(service.isOpen, isFalse);
    });

    test('feed before open is a no-op', () {
      final service = H264DecoderService();
      // Should not throw even though no session exists.
      service.feed(Uint8List.fromList([0x00, 0x01, 0x02]));
      expect(service.isOpen, isFalse);
    });

    test('close without open completes cleanly', () async {
      final service = H264DecoderService();
      await service.close();
      expect(service.isOpen, isFalse);
    });
  });

  group('DecodedPicture', () {
    test('carries dimensions, pixels and metadata', () {
      final picture = DecodedPicture(
        width: 2,
        height: 1,
        rgba: Uint8List(0),
        sequence: 7,
        keyframe: true,
      );
      expect(picture.width, 2);
      expect(picture.height, 1);
      expect(picture.rgba, isEmpty);
      expect(picture.sequence, 7);
      expect(picture.keyframe, isTrue);
    });
  });
}
