import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:amt_manager/services/kvm_input.dart';
import 'package:amt_manager/services/rud_parser.dart';

void main() {
  group('RudParser', () {
    test('parses a complete frame from one chunk', () {
      final parser = RudParser();
      // header: version/flags byte 0x81 (keyframe), length 3
      final data = [0x81, 0x00, 0x00, 0x03, 0xAA, 0xBB, 0xCC];
      final frames = parser.feed(data);
      expect(frames.length, 1);
      expect(frames.single.isKeyframe, isTrue);
      expect(frames.single.payload, [0xAA, 0xBB, 0xCC]);
      expect(parser.frameCount, 1);
      expect(parser.keyframeCount, 1);
      expect(parser.resyncCount, 0);
    });

    test('reassembles frames split across chunks', () {
      final parser = RudParser();
      final data = [0x01, 0x00, 0x00, 0x04, 0x01, 0x02, 0x03, 0x04];
      expect(parser.feed(data.sublist(0, 3)), isEmpty);
      expect(parser.feed(data.sublist(3, 6)), isEmpty);
      final frames = parser.feed(data.sublist(6));
      expect(frames.length, 1);
      expect(frames.single.payload, [0x01, 0x02, 0x03, 0x04]);
      expect(frames.single.isKeyframe, isFalse);
    });

    test('handles multiple frames in one chunk', () {
      final parser = RudParser();
      final data = [
        0x00, 0x00, 0x00, 0x02, 0xDE, 0xAD, // frame 1
        0x80, 0x00, 0x00, 0x01, 0xBE, // frame 2 (keyframe)
      ];
      final frames = parser.feed(data);
      expect(frames.length, 2);
      expect(frames[0].payload, [0xDE, 0xAD]);
      expect(frames[1].isKeyframe, isTrue);
      expect(parser.keyframeCount, 1);
    });

    test('resyncs after garbage bytes', () {
      final parser = RudParser();
      final data = [0xFF, 0xFF, 0x00, 0x00, 0x00, 0x01, 0x42];
      final frames = parser.feed(data);
      expect(frames.length, 1);
      expect(frames.single.payload, [0x42]);
      expect(parser.resyncCount, greaterThan(0));
    });

    test('skips implausible lengths without hanging', () {
      final parser = RudParser();
      // Length field claims 16 MB — beyond maxFrameSize.
      final data = [0x00, 0xFF, 0xFF, 0xFF, 0x01, 0x02];
      final frames = parser.feed(data);
      expect(frames, isEmpty);
      expect(parser.resyncCount, greaterThan(0));
    });

    test('reset clears state', () {
      final parser = RudParser();
      parser.feed([0x00, 0x00, 0x00, 0x01, 0x01]);
      parser.reset();
      expect(parser.frameCount, 0);
      expect(parser.resyncCount, 0);
    });

    test('empty chunk is a no-op', () {
      final parser = RudParser();
      expect(parser.feed(const []), isEmpty);
      expect(parser.frameCount, 0);
      expect(parser.resyncCount, 0);
    });

    test('drops oversized chunks cleanly without unbounded buffering', () {
      final parser = RudParser();
      final oversized = Uint8List(RudParser.maxBufferSize + 1);
      expect(parser.feed(oversized), isEmpty);
      expect(parser.resyncCount, 1);
      final frames = parser.feed([0x80, 0x00, 0x00, 0x02, 0xCA, 0xFE]);
      expect(frames.length, 1);
      expect(frames.single.payload, [0xCA, 0xFE]);
    });

    test('drops pending buffer when combined size exceeds maxBufferSize', () {
      final parser = RudParser();
      final partial = Uint8List(RudParser.headerSize + RudParser.maxFrameSize - 1);
      partial[0] = 0x00;
      partial[1] = (RudParser.maxFrameSize >> 16) & 0xff;
      partial[2] = (RudParser.maxFrameSize >> 8) & 0xff;
      partial[3] = RudParser.maxFrameSize & 0xff;
      expect(parser.feed(partial), isEmpty);

      final overflow = Uint8List(RudParser.maxFrameSize);
      expect(parser.feed(overflow), isEmpty);
      expect(parser.resyncCount, 1);

      final frames = parser.feed([0x00, 0x00, 0x00, 0x01, 0x77]);
      expect(frames.length, 1);
      expect(frames.single.payload, [0x77]);
    });

    test('emitted payload bytes are not overwritten by compaction', () {
      final parser = RudParser();
      final firstPayload = List<int>.filled(70 * 1024, 0x11);
      final firstFrame = [
        0x00,
        (firstPayload.length >> 16) & 0xff,
        (firstPayload.length >> 8) & 0xff,
        firstPayload.length & 0xff,
        ...firstPayload,
        0x00, 0x00, 0x00, 0x02, 0xAA, // partial trailing frame
      ];
      final first = parser.feed(firstFrame);
      expect(first.length, 1);
      final savedPayload = first.single.payload;

      final second = parser.feed([0xBB, 0x00, 0x00, 0x00, 0x02, 0x22, 0x33]);
      expect(second.length, 2);
      expect(second[0].payload, [0xAA, 0xBB]);
      expect(second[1].payload, [0x22, 0x33]);
      // Original payload remains intact after compaction.
      expect(savedPayload.length, firstPayload.length);
      expect(savedPayload.every((b) => b == 0x11), isTrue);
    });

    test('compacts overlapping in-place pending range without corrupting bytes',
        () {
      final parser = RudParser();
      // Frame 1: 4-byte header + 96-byte payload = 100 bytes consumed.
      final frame1Payload = List<int>.generate(96, (i) => i & 0xff);
      // Frame 2: 4-byte header + 800-byte payload, split so 400 bytes are
      // buffered (> 100 bytes consumed => overlapping in-place setRange).
      final frame2Payload =
          List<int>.generate(800, (i) => (i * 31 + 7) & 0xff);
      final chunk1 = <int>[
        0x00, 0x00, 0x00, 96, ...frame1Payload,
        0x80, 0x00, (800 >> 8) & 0xff, 800 & 0xff, ...frame2Payload.sublist(0, 396),
      ];
      final first = parser.feed(chunk1);
      expect(first.length, 1);
      expect(first.single.payload, frame1Payload);

      // Buffer grew to 1024; 500 bytes written => 524 bytes free at tail.
      // Feeding 404 remaining bytes plus a 200-byte frame (604 > 524)
      // while 400 + 604 = 1004 <= 1024 triggers in-place overlapping _compact().
      final frame3Payload =
          List<int>.generate(196, (i) => (i * 17 + 3) & 0xff);
      final chunk2 = <int>[
        ...frame2Payload.sublist(396),
        0x00, 0x00, 0x00, 196, ...frame3Payload,
      ];
      final second = parser.feed(chunk2);
      expect(second.length, 2);
      expect(second[0].isKeyframe, isTrue);
      expect(second[0].payload, frame2Payload);
      expect(second[1].payload, frame3Payload);
    });
  });

  group('KvmInputEncoder keyboard (RFB)', () {
    test('encodes a letter key press and release', () {
      // 'a' -> keysym 0x61; down flag 1, up flag 0.
      expect(KvmInputEncoder.encodeKey('a', isDown: true), [0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x61]);
      expect(KvmInputEncoder.encodeKey('A', isDown: false), [0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x61]);
    });

    test('keeps uppercase keysyms when shift is held', () {
      expect(KvmInputEncoder.encodeKey('A', isDown: true, shift: true), [0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x41]);
    });

    test('encodes named keys with X11 keysyms', () {
      // Enter = 0xff0d, big-endian uint32.
      expect(KvmInputEncoder.encodeKey('enter', isDown: true), [0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0xff, 0x0d]);
      // Arrow up = 0xff52.
      expect(KvmInputEncoder.encodeKey('up', isDown: true), [0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0xff, 0x52]);
      // F1 = 0xffbe.
      expect(KvmInputEncoder.encodeKey('f1', isDown: true), [0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0xff, 0xbe]);
    });

    test('encodes side-specific modifier labels from Flutter keyLabels', () {
      // Flutter reports 'Shift Left'/'Control Left'/'Alt Left'; the screen
      // lowercases them before lookup. These must resolve, not drop.
      expect(KvmInputEncoder.encodeKey('shift left', isDown: true), [0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0xff, 0xe1]);
      expect(KvmInputEncoder.encodeKey('control left', isDown: true), [0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0xff, 0xe3]);
      expect(KvmInputEncoder.encodeKey('alt left', isDown: true), [0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0xff, 0xe9]);
      // Space arrives as a single space character (keysym 32).
      expect(KvmInputEncoder.encodeKey(' ', isDown: true), [0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20]);
    });

    test('drops unsupported keys', () {
      // Named keys outside the table have no keysym mapping. Single
      // characters always map to their ASCII code, like the original client.
      expect(KvmInputEncoder.keysymForKey('f13'), isNull);
      expect(KvmInputEncoder.encodeKey('volume up', isDown: true), isNull);
      expect(KvmInputEncoder.encodeKey('q', isDown: true)![7], 'q'.codeUnits.first);
    });

    test('uses correct X11 keysyms for lock, pause, and alt graph keys', () {
      expect(KvmInputEncoder.keysymForKey('pause'), 0xff13);
      expect(KvmInputEncoder.keysymForKey('caps lock'), 0xffe5);
      expect(KvmInputEncoder.keysymForKey('num lock'), 0xff7f);
      expect(KvmInputEncoder.keysymForKey('scroll lock'), 0xff14);
      expect(KvmInputEncoder.keysymForKey('alt graph'), 0xfe03);
    });

    test('lowercases multi-char labels even when shift is held', () {
      expect(KvmInputEncoder.keysymForKey('Enter', shift: true), 0xff0d);
      expect(KvmInputEncoder.keysymForKey('Shift Left', shift: true), 0xffe1);
      expect(KvmInputEncoder.keysymForKey('Caps Lock', shift: true), 0xffe5);
    });

    test('encodes Unicode code points above 0xFF with 0x01000000 offset', () {
      expect(KvmInputEncoder.keysymForKey('é'), 0x00e9);
      expect(KvmInputEncoder.keysymForKey('€'), 0x010020ac);
      expect(KvmInputEncoder.keysymForKey('😀', shift: true), 0x0101f600);
    });
  });

  group('KvmInputEncoder pointer (RFB)', () {
    test('encodes absolute pointer moves', () {
      final data = KvmInputEncoder.encodeMouseMove(300, 200);
      expect(data[0], KvmInputEncoder.pointerEvent);
      expect(data[1], 0); // no buttons
      expect((data[2] << 8) | data[3], 300);
      expect((data[4] << 8) | data[5], 200);
      expect(data, [5, 0, 1, 44, 0, 200]);
    });

    test('clamps out-of-range coordinates', () {
      final data = KvmInputEncoder.encodeMouseMove(-5, 70000);
      expect((data[2] << 8) | data[3], 0);
      expect((data[4] << 8) | data[5], 0xFFFF);
    });

    test('maps non-finite coordinates to zero', () {
      final nanMove = KvmInputEncoder.encodeMouseMove(double.nan, double.infinity);
      expect((nanMove[2] << 8) | nanMove[3], 0);
      expect((nanMove[4] << 8) | nanMove[5], 0);

      final negInf = KvmInputEncoder.encodeMouseMove(double.negativeInfinity, 10);
      expect((negInf[2] << 8) | negInf[3], 0);
      expect((negInf[4] << 8) | negInf[5], 10);
    });

    test('encodes button press and release via mask bits', () {
      final down = KvmInputEncoder.encodeMouseButton(
        10,
        20,
        KvmInputEncoder.buttonRight,
        isDown: true,
      );
      expect(down[1], KvmInputEncoder.buttonRight);

      final up = KvmInputEncoder.encodeMouseButton(
        10,
        20,
        KvmInputEncoder.buttonLeft,
        isDown: false,
      );
      expect(up[1], 0);
    });

    test('encodes wheel scroll as a pair of events', () {
      final events = KvmInputEncoder.encodeMouseWheel(50, 60, 3);
      expect(events.length, 2);
      expect(events[0][1], KvmInputEncoder.wheelUp);
      expect(events[1][1], 0);

      final downEvents = KvmInputEncoder.encodeMouseWheel(50, 60, -2);
      expect(downEvents[0][1], KvmInputEncoder.wheelDown);
      expect(downEvents[1][1], 0);
    });
  });
}
