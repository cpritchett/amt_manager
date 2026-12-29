import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// Keep the demo warning readable when accessibility text displaces the title.
class OfflineLabel extends StatelessWidget {
  const OfflineLabel({super.key});

  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints:
            BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .6),
        child: Text('Offline demo',
            textAlign: TextAlign.end,
            style: Theme.of(context)
                .textTheme
                .labelLarge!
                .copyWith(color: Colors.white)),
      );
}

class RackMark extends StatelessWidget {
  const RackMark({super.key});

  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(9),
        child: SvgPicture.asset('assets/amt-manager.svg',
            width: 34, height: 34, excludeFromSemantics: true),
      );
}

/// A small, resolution-independent illustration of an AMT endpoint. The
/// indicator reflects controller reachability, independent of host power.
class HardwareArt extends StatelessWidget {
  const HardwareArt(
      {super.key, required this.model, required this.online, this.size = 48});
  final String model;
  final bool online;
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(
        size: Size.square(size),
        painter: _HardwarePainter(model.toLowerCase(), online),
      );
}

class _HardwarePainter extends CustomPainter {
  const _HardwarePainter(this.model, this.online);
  final String model;
  final bool online;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 100);
    final pen = Paint()..strokeJoin = StrokeJoin.round;
    const ice = Color(0xFFD0DEFF),
        steel = Color(0xFF829BCA),
        edge = Color(0xFF415C8B);
    const dark = Color(0xFF152E58), blue = Color(0xFF3166D7);
    final led = online ? const Color(0xFF56F1C3) : const Color(0xFF98AFD3);
    void face(List<Offset> points, Color a, Color b) {
      final path = Path()..addPolygon(points, true);
      pen.shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [a, b]).createShader(path.getBounds());
      canvas.drawPath(path, pen);
      pen.shader = null;
    }

    void line(Offset a, Offset b, double weight, Color c) {
      canvas.drawLine(
          a,
          b,
          pen
            ..color = c
            ..strokeWidth = weight
            ..strokeCap = StrokeCap.round);
    }

    canvas.drawOval(
        const Rect.fromLTWH(9, 72, 84, 17),
        Paint()
          ..color = const Color(0x2425519F)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5));
    if (model.contains('laptop') || model.contains('notebook')) {
      face(
          const [Offset(14, 9), Offset(84, 22), Offset(84, 73), Offset(14, 60)],
          edge,
          dark);
      face(const [
        Offset(18, 14),
        Offset(80, 26),
        Offset(80, 67),
        Offset(18, 56)
      ], ice, blue);
      face(
          const [Offset(14, 60), Offset(84, 73), Offset(66, 88), Offset(0, 74)],
          steel,
          ice);
      for (var i = 0.0; i < 3; i++) {
        line(Offset(19 - i * 4, 65 + i * 3), Offset(73 - i * 4, 75 + i * 3),
            1.5, edge);
      }
      return;
    }
    void chassis(double top, double depth) {
      final a = Offset(5, top + 16),
          b = Offset(58, top + 26),
          c = Offset(95, top + 10),
          d = Offset(42, top);
      final drop = Offset(0, depth);
      face([a, b, b + drop, a + drop], edge, dark);
      face([b, c, c + drop, b + drop], steel, edge);
      face([a, d, c, b], ice, steel);
      line(a, b, 1.6, ice);
      line(b, c, 1.5, steel);
      line(a + const Offset(7, 8), a + const Offset(24, 11), 2.5, dark);
      canvas.drawCircle(b + const Offset(-8, 6), 2.7, pen..color = led);
      for (var i = 0.0; i < 6; i++) {
        final start = b + Offset(7 + 4 * i, 4 - i * 1.7);
        line(start, start + Offset(0, depth * 0.44), 1.7, edge);
      }
    }

    if (model.contains('tower') || model.contains('desktop')) {
      canvas.translate(18, 0);
      canvas.scale(0.64, 1);
      chassis(4, 61);
    } else if (model.contains('server') || model.contains('rack')) {
      for (final y in [48.0, 28.0, 8.0]) {
        chassis(y, 16);
      }
    } else {
      chassis(22, 26);
    }
  }

  @override
  bool shouldRepaint(_HardwarePainter old) =>
      model != old.model || online != old.online;
}

/// The first-run view uses the same device art as the inventory.
class LabIllustration extends StatelessWidget {
  const LabIllustration({super.key});

  @override
  Widget build(BuildContext context) {
    return const FittedBox(
        fit: BoxFit.scaleDown,
        child: SizedBox(
            width: 252,
            height: 146,
            child: Stack(children: [
              Positioned(
                  top: 0,
                  left: 60,
                  child: HardwareArt(
                      model: 'rack server', online: false, size: 132)),
              Positioned(
                  bottom: 0,
                  left: 0,
                  child: HardwareArt(model: 'mini', online: false, size: 88)),
              Positioned(
                  bottom: 4,
                  right: 0,
                  child: HardwareArt(model: 'laptop', online: false, size: 86)),
            ])));
  }
}
