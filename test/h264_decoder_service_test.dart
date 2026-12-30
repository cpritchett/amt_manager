import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:amt_manager/services/h264_decoder_service.dart';

class _CountingBackend implements H264Backend {
  int opens = 0;
  int feeds = 0;
  int polls = 0;
  final closed = <BigInt>[];
  bool ready = true;
  bool failPoll = false;
  bool failClose = false;
  int sequence = 0;

  @override
  BigInt open() {
    opens++;
    // Reuse the handle to expose callbacks that outlive their session.
    return BigInt.one;
  }

  @override
  bool feed(BigInt id, Uint8List payload) {
    feeds++;
    return ready;
  }

  @override
  DecodedPicture nextFrame(BigInt id) {
    polls++;
    if (failPoll) throw StateError('session gone');
    return DecodedPicture(
        width: 1,
        height: 1,
        rgba: Uint8List(4),
        sequence: sequence,
        keyframe: true);
  }

  @override
  void close(BigInt id) {
    closed.add(id);
    if (failClose) throw StateError('already released');
  }
}

void main() {
  group('H264DecoderService', () {
    testWidgets(
        'poll failure releases once, closes the stream and allows a fresh session',
        (tester) async {
      final backend = _CountingBackend();
      final decoder = H264DecoderService(backend: backend);
      expect(decoder.open(), isTrue);
      expect(decoder.open(), isTrue);
      expect(backend.opens, 1);
      final old = <int>[];
      var ended = 0;
      decoder.frames
          .listen((frame) => old.add(frame.sequence), onDone: () => ended++);
      decoder.feed(Uint8List(1));
      await tester.pump(const Duration(milliseconds: 33));
      expect(old, [0]);
      backend.failPoll = true;
      backend.failClose = true;
      decoder.feed(Uint8List(1));
      await tester.pump(const Duration(milliseconds: 33));
      expect(decoder.isOpen, isFalse);
      expect(ended, 1);
      expect(backend.closed, [BigInt.one]);
      decoder.feed(Uint8List(1));
      await tester.pump(const Duration(seconds: 2));
      expect(backend.feeds, 2);
      expect(backend.polls, 2);
      await decoder.close();
      await decoder.close();
      expect(backend.closed, [BigInt.one]);
      backend.failPoll = false;
      backend.failClose = false;
      expect(decoder.open(), isTrue);
      final fresh = <int>[];
      decoder.frames.listen((frame) => fresh.add(frame.sequence));
      decoder.feed(Uint8List(1));
      await tester.pump(const Duration(milliseconds: 33));
      expect(fresh, [0]);
      expect(old, [0]);
      expect(backend.polls, 3);
      await decoder.close();
      await decoder.close();
      expect(backend.closed, [BigInt.one, BigInt.one]);
      expect(backend.opens, 2);
    });

    testWidgets(
        'idle ticks and incomplete slices skip picture copies and bursts coalesce',
        (tester) async {
      final backend = _CountingBackend()..ready = false;
      final decoder = H264DecoderService(backend: backend)..open();
      final frames = <int>[];
      decoder.frames.listen((frame) => frames.add(frame.sequence));
      decoder.feed(Uint8List(1));
      await tester.pump(const Duration(seconds: 1));
      expect(backend.polls, 0);
      backend.ready = true;
      for (var i = 0; i < 10; i++) {
        backend.sequence = i;
        decoder.feed(Uint8List(1));
      }
      backend.ready = false;
      decoder.feed(Uint8List(1));
      await tester.pump(const Duration(seconds: 1));
      expect(frames, [9]);
      expect(backend.polls, 1);
      backend.ready = true;
      decoder.feed(Uint8List(1));
      await tester.pump(const Duration(milliseconds: 33));
      expect(frames, [9]);
      await decoder.close();
    });

    testWidgets('a pending close cannot tear down a reopened handle',
        (tester) async {
      final backend = _CountingBackend();
      final decoder = H264DecoderService(backend: backend)..open();
      final previous = decoder.frames.listen((_) {})..pause();
      decoder.feed(Uint8List(1));
      await tester.pump(const Duration(milliseconds: 20));
      final closing = decoder.close();
      expect(decoder.open(), isTrue);
      decoder.feed(Uint8List(1));
      previous.resume();
      await closing;
      await tester.pump(const Duration(milliseconds: 13));
      expect(backend.polls, 0);
      expect(decoder.isOpen, isTrue);
      await tester.pump(const Duration(milliseconds: 20));
      expect(backend.polls, 1);
      await decoder.close();
      expect(backend.closed.length, 2);
    });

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
