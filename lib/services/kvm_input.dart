import 'dart:typed_data';

/// Encodes local input events into the RFB (VNC 3.8) message format that
/// Intel AMT expects on the KVM redirection channel.
///
/// After the CIRA `0x41` opener the device speaks RFB. Input messages are:
/// * Key events: `[0x04, downFlag, 0x00, 0x00] + uint32 BE keysym`, where
///   keysyms follow the X11 conventions used by the original MeshCommander
///   client.
/// * Pointer events: `[0x05, buttonMask] + uint16 BE x + uint16 BE y`.
///   Button mask bits: left 0x01, middle 0x02, right 0x04, wheel-up 0x08,
///   wheel-down 0x10. Wheel scrolls are sent as a pair of events (mask set,
///   then cleared), exactly like the original client.
class KvmInputEncoder {
  KvmInputEncoder._();

  // --- RFB message types ---------------------------------------------------
  static const int keyEvent = 0x04;
  static const int pointerEvent = 0x05;

  // --- RFB pointer button mask bits ----------------------------------------
  static const int buttonLeft = 0x01;
  static const int buttonMiddle = 0x02;
  static const int buttonRight = 0x04;
  static const int wheelUp = 0x08;
  static const int wheelDown = 0x10;

  /// X11 keysyms for named keys, indexed by Flutter's DOM-style
  /// [LogicalKeyboardKey.keyLabel] (the same naming convention the original
  /// JS client used). Single-character labels map to their ASCII code and
  /// need no table entry.
  static const Map<String, int> _keysyms = <String, int>{
    'pause': 0xff13,
    'caps lock': 0xffe5,
    'escape': 0xff1b,
    ',': 44,
    '-': 45,
    '.': 46,
    '/': 47,
    ';': 59,
    '=': 61,
    '[': 91,
    '\\': 92,
    ']': 93,
    '`': 96,
    'num lock': 0xff7f,
    'scroll lock': 0xff14,
    'backspace': 0xff08,
    'tab': 0xff09,
    'enter': 0xff0d,
    'delete': 0xffff,
    'home': 0xff50,
    'arrow left': 0xff51,
    'arrow up': 0xff52,
    'arrow right': 0xff53,
    'arrow down': 0xff54,
    'space': 0x20,
    'meta left': 0xffe7,
    'meta right': 0xffe8,
    'left': 0xff51,
    'up': 0xff52,
    'right': 0xff53,
    'down': 0xff54,
    'end': 0xff57,
    'page up': 0xff55,
    'page down': 0xff56,
    'insert': 0xff63,
    // Modifier keys: Flutter labels are 'Shift Left'/'Control Left'/etc.,
    // lowercased by the caller; keep both the side-specific and generic
    // forms so either naming resolves.
    'shift left': 0xffe1,
    'shift right': 0xffe2,
    'shift': 0xffe1,
    'control left': 0xffe3,
    'control right': 0xffe4,
    'control': 0xffe3,
    'alt left': 0xffe9,
    'alt right': 0xffea,
    'alt graph': 0xfe03, // AltGr
    'alt': 0xffe9,
    'meta': 0xffe7, // Windows / Command key
    'f1': 0xffbe,
    'f2': 0xffbf,
    'f3': 0xffc0,
    'f4': 0xffc1,
    'f5': 0xffc2,
    'f6': 0xffc3,
    'f7': 0xffc4,
    'f8': 0xffc5,
    'f9': 0xffc6,
    'f10': 0xffc7,
    'f11': 0xffc8,
    'f12': 0xffc9,
  };

  /// Resolve an X11 keysym for a Flutter key label.
  ///
  /// When [shift] is held, single-character labels keep their given case so
  /// shifted letters produce uppercase keysyms (mirrors the original
  /// client's `charCodeAt(3) + (noShift ? 32 : 0)` rule). Returns null for
  /// unmappable keys.
  static int? keysymForKey(String keyLabel, {bool shift = false}) {
    final runes = keyLabel.runes;
    if (runes.length == 1) {
      final resolved = shift ? keyLabel : keyLabel.toLowerCase();
      final cp = resolved.runes.first;
      return cp <= 0xff ? cp : (0x01000000 | cp);
    }
    return _keysyms[keyLabel.toLowerCase()];
  }

  /// Encode a key press (`isDown: true`) or release (`isDown: false`).
  ///
  /// Returns null when the key has no keysym mapping.
  static Uint8List? encodeKey(
    String keyLabel, {
    required bool isDown,
    bool shift = false,
  }) {
    final int? keysym = keysymForKey(keyLabel, shift: shift);
    if (keysym == null) return null;
    final data = Uint8List(8);
    data[0] = keyEvent;
    data[1] = isDown ? 0x01 : 0x00;
    data[2] = 0x00;
    data[3] = 0x00;
    // Big-endian uint32 keysym.
    data[4] = (keysym >> 24) & 0xff;
    data[5] = (keysym >> 16) & 0xff;
    data[6] = (keysym >> 8) & 0xff;
    data[7] = keysym & 0xff;
    return data;
  }

  /// Clamp a coordinate into the uint16 range RFB allows.
  static int _clampCoord(double value) =>
      value.isFinite ? value.clamp(0, 0xFFFF).round() : 0;

  /// Encode a pointer event with the given [buttonMask].
  static Uint8List encodePointer(
    double x,
    double y, {
    required int buttonMask,
  }) {
    final data = Uint8List(6);
    data[0] = pointerEvent;
    data[1] = buttonMask & 0xff;
    // Big-endian uint16 coordinates.
    final int cx = _clampCoord(x);
    final int cy = _clampCoord(y);
    data[2] = (cx >> 8) & 0xff;
    data[3] = cx & 0xff;
    data[4] = (cy >> 8) & 0xff;
    data[5] = cy & 0xff;
    return data;
  }

  /// Encode a plain pointer move (no buttons held).
  static Uint8List encodeMouseMove(double x, double y) =>
      encodePointer(x, y, buttonMask: 0);

  /// Encode a button press or release. [button] is one of the mask-bit
  /// constants ([buttonLeft], [buttonMiddle], [buttonRight]).
  static Uint8List encodeMouseButton(
    double x,
    double y,
    int button, {
    required bool isDown,
  }) {
    return encodePointer(x, y, buttonMask: isDown ? button : 0);
  }

  /// Encode a wheel scroll as the pair of pointer events the original
  /// client sends: first with the wheel bit set, then with it cleared.
  /// Positive [delta] scrolls up, negative scrolls down.
  static List<Uint8List> encodeMouseWheel(double x, double y, int delta) {
    final int wheelBit = delta > 0 ? wheelUp : wheelDown;
    return <Uint8List>[
      encodePointer(x, y, buttonMask: wheelBit),
      encodePointer(x, y, buttonMask: 0),
    ];
  }
}
