import 'package:material_ui/material_ui.dart';
import '../models/device.dart';
import '../providers/kvm_provider.dart';
import '../services/kvm_input.dart';

/// Offline loopback for the demo entry point. Only count key presses. Never
/// display the text a user typed or retain the input packets.
class KvmPreview extends ChangeNotifier implements KvmConnection {
  int _keys = 0, _clicks = 0, _scrolls = 0, _buttons = 0;
  Offset? _position;

  @override
  Future<void> open(AmtDevice target, VoidCallback disconnected) async {}

  @override
  Future<void> close() async => dispose();

  @override
  void send(List<int> bytes) {
    if (bytes.first == KvmInputEncoder.keyEvent) {
      if (bytes[1] == 1) _keys++;
    } else {
      final mask = bytes[1];
      if (mask & 7 != 0 && _buttons == 0) _clicks++;
      if (mask & 24 != 0) _scrolls++;
      _buttons = mask & 7;
      _position = Offset((bytes[2] * 256 + bytes[3]).toDouble(),
          (bytes[4] * 256 + bytes[5]).toDouble());
    }
    notifyListeners();
  }

  @override
  Widget display(DesktopBuilder desktop) => desktop(
      const Size(960, 540),
      MediaQuery.withNoTextScaling(
          child: ListenableBuilder(
              listenable: this,
              builder: (context, _) {
                final point = _position;
                return DecoratedBox(
                    decoration: const BoxDecoration(
                        gradient: RadialGradient(
                            center: Alignment(.6, -.6),
                            radius: 1.35,
                            colors: [
                          Color(0xff214884),
                          Color(0xff132c55),
                          Color(0xff0c1b35)
                        ])),
                    child: Stack(children: [
                      const Positioned.fill(
                          child: CustomPaint(painter: _Grid())),
                      Center(
                          child:
                              Column(mainAxisSize: MainAxisSize.min, children: [
                        const Icon(Icons.touch_app_outlined,
                            color: Color(0xff71edcf), size: 48),
                        const SizedBox(height: 12),
                        const Text('Input monitor',
                            style: TextStyle(
                                fontSize: 40,
                                letterSpacing: -1,
                                fontWeight: FontWeight.w700,
                                color: Colors.white)),
                        Text(
                            point == null && _keys == 0
                                ? 'Enable keyboard or mouse to test input locally.'
                                : 'Reconnect to clear the counters.',
                            style: const TextStyle(
                                fontSize: 21, color: Color(0xffc0d5f6))),
                        const SizedBox(height: 38),
                        Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              _counter('Key presses', _keys),
                              _counter('Clicks', _clicks),
                              _counter('Scrolls', _scrolls),
                            ]),
                      ])),
                      Positioned(
                          left: 26,
                          bottom: 22,
                          child: Text(
                              point == null
                                  ? '960 × 540'
                                  : 'X  ${point.dx.toInt()}     Y  ${point.dy.toInt()}',
                              style: const TextStyle(
                                  fontSize: 18, color: Color(0xffc0d5f6)))),
                      const Positioned(
                          right: 26,
                          bottom: 22,
                          child: Text('OFFLINE DEMO',
                              style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 2,
                                  fontSize: 16,
                                  color: Color(0xff71edcf)))),
                      if (point != null)
                        Positioned(
                            left: point.dx - 14,
                            top: point.dy - 14,
                            child: Icon(
                                _buttons == 0 ? Icons.gps_fixed : Icons.circle,
                                size: 28,
                                color: const Color(0xff71edcf))),
                    ]));
              })));

  Widget _counter(String label, int count) => SizedBox(
      width: 170,
      child: Column(children: [
        Text('$count',
            style: const TextStyle(
                color: Colors.white,
                fontSize: 34,
                fontWeight: FontWeight.w600)),
        Text(label,
            style: const TextStyle(color: Color(0xffb8cdf2), fontSize: 18)),
      ]));
}

class _Grid extends CustomPainter {
  const _Grid();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0x3368a1f4);
    for (double x = 15; x < size.width; x += 30) {
      for (double y = 15; y < size.height; y += 30) {
        canvas.drawCircle(Offset(x, y), 1.2, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_Grid oldDelegate) => false;
}
