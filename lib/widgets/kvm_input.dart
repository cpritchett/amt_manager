import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../services/kvm_input.dart';

/// Input state belongs to one connection. Remember the keysym used for each
/// physical press so releasing Shift before a letter cannot leave it down.
class KvmInput {
  KvmInput(this.send);

  final void Function(List<int>) send;
  final _held = <PhysicalKeyboardKey, String>{};
  bool keyboard = false, mouse = false;
  int? _pointer;
  int _buttons = 0;
  Offset _last = Offset.zero;

  KeyEventResult handleKey(KeyEvent event) {
    if (!keyboard) return KeyEventResult.ignored;
    final physical = event.physicalKey;
    final down = event is! KeyUpEvent;
    String? label = _held[physical];
    if (event is KeyDownEvent) {
      final char = event.character;
      label = char != null &&
              char.length == 1 &&
              char.codeUnitAt(0) >= 32 &&
              char.codeUnitAt(0) != 127
          ? char
          : event.logicalKey.keyLabel.toLowerCase();
    }
    if (label == null) return KeyEventResult.ignored;
    final data = KvmInputEncoder.encodeKey(label, isDown: down, shift: true);
    if (data == null) return KeyEventResult.ignored;
    if (down) {
      _held[physical] = label;
    } else {
      _held.remove(physical);
    }
    send(data);
    return KeyEventResult.handled;
  }

  void releaseKeys() {
    for (final label in _held.values.toList().reversed) {
      send(KvmInputEncoder.encodeKey(label, isDown: false, shift: true)!);
    }
    _held.clear();
  }

  void _emit(int mask) =>
      send(KvmInputEncoder.encodePointer(_last.dx, _last.dy, buttonMask: mask));

  void releaseMouse() {
    _pointer = null;
    if (_buttons != 0) _emit(0);
    _buttons = 0;
  }

  void reset() {
    keyboard = mouse = false;
    releaseKeys();
    releaseMouse();
  }

  void pointer(PointerEvent event, Size size) {
    if (!mouse ||
        (_pointer != null &&
            event.pointer != _pointer &&
            event is! PointerScrollEvent)) {
      return;
    }
    if (event is PointerCancelEvent) {
      releaseMouse();
      return;
    }
    if ((event is PointerUpEvent || event is PointerMoveEvent) &&
        _pointer == null) {
      return;
    }
    final position = event.localPosition;
    _last = Offset(position.dx.clamp(0, size.width - 1),
        position.dy.clamp(0, size.height - 1));
    if (event is PointerScrollEvent) {
      if (event.scrollDelta.dy == 0) return;
      _emit(_buttons |
          (event.scrollDelta.dy < 0
              ? KvmInputEncoder.wheelUp
              : KvmInputEncoder.wheelDown));
      _emit(_buttons);
      return;
    }
    if (event is PointerUpEvent) {
      releaseMouse();
      return;
    }
    if (event is PointerDownEvent) _pointer = event.pointer;
    if (event is PointerDownEvent || event is PointerMoveEvent) {
      _buttons = (event.buttons & kPrimaryMouseButton != 0
              ? KvmInputEncoder.buttonLeft
              : 0) |
          (event.buttons & kSecondaryMouseButton != 0
              ? KvmInputEncoder.buttonRight
              : 0) |
          (event.buttons & kMiddleMouseButton != 0
              ? KvmInputEncoder.buttonMiddle
              : 0);
    }
    _emit(_buttons);
  }

  /// Hit-test inside the fitted image. Flutter transforms events to display
  /// pixels and excludes letterboxing, even when the window is resized.
  Widget desktop(Size pixels, Widget image) => FittedBox(
        fit: BoxFit.contain,
        child: SizedBox.fromSize(
            size: pixels,
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (event) => pointer(event, pixels),
              onPointerMove: (event) => pointer(event, pixels),
              onPointerUp: (event) => pointer(event, pixels),
              onPointerCancel: (event) => pointer(event, pixels),
              onPointerHover: (event) => pointer(event, pixels),
              onPointerSignal: (event) {
                if (event is PointerScrollEvent) pointer(event, pixels);
              },
              child: image,
            )),
      );
}
