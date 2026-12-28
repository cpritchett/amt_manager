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
