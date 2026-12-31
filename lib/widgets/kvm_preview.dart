import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/device.dart';
import '../providers/kvm_provider.dart';
import '../services/kvm_input.dart';
import '../services/kvm_consent.dart';
import 'power_dialog.dart';

part 'kvm_preview/desktop.dart';
part 'kvm_preview/editor.dart';
part 'kvm_preview/wallpaper.dart';

enum _App {
  notes('Notes', Icons.sticky_note_2_rounded, Color(0xfff0a32d),
      Rect.fromLTWH(80, 94, 392, 290)),
  sketch('Sketch', Icons.brush_rounded, Color(0xffec6489),
      Rect.fromLTWH(322, 68, 510, 362)),
  terminal('Terminal', Icons.terminal_rounded, Color(0xff4266cf),
      Rect.fromLTWH(246, 118, 534, 296));

  const _App(this.label, this.icon, this.color, this.initial);
  final String label;
  final IconData icon;
  final Color color;
  final Rect initial;

  Rect get launcher => Rect.fromLTWH(363 + index * 78, 459, 78, 72);
}

const _screen = Size(960, 540);
const _workspace = Rect.fromLTWH(8, 42, 944, 402);
const _titleHeight = 42.0;
const _inks = [
  Color(0xff233457),
  Color(0xff3367db),
  Color(0xff06836f),
  Color(0xffec525e),
  Color(0xfff49c2c)
];

typedef _Stroke = ({Color ink, List<Offset> points});

/// A throwaway desktop per connection. Every interaction comes back through
/// the KVM encoder, including clicks on the dock and window controls.
class KvmPreview extends ChangeNotifier implements SimulatedKvm, ConsentSource {
  @override
  Future<KvmConsent?> consentFor(AmtDevice target) async =>
      target.id == 'Nightingale' ? _DemoConsent() : null;

  final _windows = [_App.notes];
  final _bounds = {for (final app in _App.values) app: app.initial};
  final _notes = _Editor();
  final _terminal = _Editor(terminal: true);
  final _strokes = <_Stroke>[];
  Color _ink = _inks[1];
  _App? _maximized;
  Offset? _cursor, _drag;
  bool _down = false, _drawing = false, _powered = true;
  String _host = '';
  Timer? _boot;
  _App? get _active => _windows.lastOrNull;
  Rect _frame(_App app) => app == _maximized ? _workspace : _bounds[app]!;

  @override
  Future<void> open(AmtDevice target, VoidCallback disconnected) async {
    _host = target.name;
    _terminal.history = 'Welcome to $_host. Type help for commands.\n';
  }

  @override
  Future<void> close() async {
    _boot?.cancel();
    _notes._layout.dispose();
    _terminal._layout.dispose();
    dispose();
  }

  @override
  void simulatePower(PowerChoice choice) {
    if (choice == PowerChoice.on && _powered) return;
    _boot?.cancel();
    _boot = null;
    _powered = choice == PowerChoice.restart || choice == PowerChoice.on;
    _cursor = _drag = null;
    _down = _drawing = false;
    if (_powered) {
      _boot = Timer(const Duration(milliseconds: 950), () {
        _boot = null;
        notifyListeners();
      });
    }
    notifyListeners();
  }

  @override
  Widget display(DesktopBuilder desktop) => desktop(
      _screen,
      IgnorePointer(
          child: MediaQuery.withNoTextScaling(
              child: ListenableBuilder(
                  listenable: this,
                  builder: (context, child) =>
                      ClipRect(child: _Desktop(this))))));

  @override
  void send(List<int> bytes) {
    if (!_powered || _boot != null) return;
    if (bytes.first == KvmInputEncoder.keyEvent) {
      if (bytes[1] == 0) return;
      _key((bytes[4] << 24) | (bytes[5] << 16) | (bytes[6] << 8) | bytes[7]);
    } else if (bytes.first == KvmInputEncoder.pointerEvent) {
      final point = Offset((bytes[2] * 256 + bytes[3]).toDouble(),
          (bytes[4] * 256 + bytes[5]).toDouble());
      _pointer(point, bytes[1]);
    }
    notifyListeners();
  }

  void _focus(_App app) {
    _windows
      ..remove(app)
      ..add(app);
    _drag = null;
    _drawing = false;
  }

  void _key(int key) {
    if (key == 0xff09) {
      _focus(_App.values[((_active?.index ?? -1) + 1) % _App.values.length]);
      return;
    }
    switch (_active) {
      case _App.notes:
        _notes.edit(key);
      case _App.terminal:
        if (key == 0xff0d) {
          _runCommand();
        } else {
          _terminal.edit(key);
        }
      case _App.sketch:
        if (key == 0xff08 && _strokes.isNotEmpty) {
          _drawing = false;
          _strokes.removeLast();
        }
        if (key >= 49 && key < 49 + _inks.length) _ink = _inks[key - 49];
      case null:
        break;
    }
  }

  // This is an in-memory command palette. Never pass input to a shell.
  void _runCommand() {
    final line = _terminal.text.trim();
    final output = switch (line) {
      'help' =>
        'hostname   whoami   date   ls   cat notes.txt\necho <text>   notes   sketch   clear',
      'hostname' => _host,
      'whoami' => 'guest',
      'date' => DateTime.now().toString().split('.').first,
      'ls' => 'notes.txt',
      'cat notes.txt' => _notes.text,
      'notes' || 'sketch' || 'clear' || '' => '',
      _ when line.startsWith('echo ') => line.substring(5),
      _ => 'Unknown command. Type help to see what works here.',
    };
    if (line == 'notes' || line == 'sketch') {
      _focus(line == 'notes' ? _App.notes : _App.sketch);
    }
    _terminal.submit(output, clear: line == 'clear');
  }

  void _pointer(Offset point, int mask) {
    _cursor = point;
    final held = mask & KvmInputEncoder.buttonLeft != 0;
    final press = held && !_down;
    _down = held;
    if (!held) {
      _drag = null;
      _drawing = false;
    }
    if (press) {
      for (final app in _App.values) {
        if (app.launcher.contains(point)) {
          _focus(app);
          return;
        }
      }
    }
    final drag = _drag;
    if (drag != null && _active != null) {
      final r = _frame(_active!);
      final origin = point - drag;
      _bounds[_active!] = Offset(
              origin.dx.clamp(_workspace.left, _workspace.right - r.width),
              origin.dy.clamp(_workspace.top, _workspace.bottom - r.height)) &
          r.size;
      return;
    }
    final app =
        _windows.reversed.where((a) => _frame(a).contains(point)).firstOrNull;
    if (app == null) return;
    final r = _frame(app);
    final local = point - r.topLeft;
    if (press) {
      _focus(app);
      if (local.dy < _titleHeight) {
        if (local.dx >= r.width - 42) {
          _windows.remove(app);
          if (_maximized == app) _maximized = null;
        } else if (local.dx >= r.width - 84) {
          _maximized = _maximized == app ? null : app;
        } else if (_maximized != app) {
          _drag = local;
        }
        return;
      }
    }
    final body = local - const Offset(0, _titleHeight);
    if (app == _App.sketch) {
      if (press && body.dy < 44) {
        final index = ((body.dx - 9) / 38).floor();
        if (index >= 0 && index < _inks.length) _ink = _inks[index];
        if (body.dx >= r.width - 52 && _strokes.isNotEmpty) {
          _strokes.removeLast();
        }
        return;
      }
      if (press) {
        if (_strokes.length >= 128) _strokes.removeAt(0);
        _strokes.add((ink: _ink, points: []));
        _drawing = true;
      }
      if (_drawing && body.dy >= 44 && _strokes.last.points.length < 4096) {
        _strokes.last.points.add(body - const Offset(0, 44));
      }
    } else {
      final editor = app == _App.notes ? _notes : _terminal;
      if (press) editor.place(body);
      if (mask & KvmInputEncoder.wheelDown != 0) editor.scroll(42);
      if (mask & KvmInputEncoder.wheelUp != 0) editor.scroll(-42);
    }
  }
}

/// One sample host requires consent so Atlas still opens immediately.
class _DemoConsent implements KvmConsent {
  var state = ConsentState.required;

  @override
  Future<ConsentStatus> status() async =>
      (state: state, timeout: const Duration(minutes: 2));

  @override
  Future<void> request() async => state = ConsentState.displayed;

  @override
  Future<bool> submit(String code) async {
    if (code != '042681') return false;
    state = ConsentState.ready;
    return true;
  }

  @override
  Future<void> cancel() async => state = ConsentState.required;

  @override
  void close() {}
}
