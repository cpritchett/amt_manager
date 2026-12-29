import 'package:material_ui/material_ui.dart';

/// Decorative PCB traces for the app bar and device artwork. No status data.
class CircuitBoard extends StatelessWidget {
  const CircuitBoard({super.key});

  @override
  Widget build(BuildContext context) => const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: [
            Color(0xFF0B1A32),
            Color(0xFF13325C),
            Color(0xFF102549)
          ]),
        ),
        child: CustomPaint(painter: _Traces(), child: SizedBox.expand()),
      );
}

class _Traces extends CustomPainter {
  const _Traces();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    // Keep the left edge quiet behind the title. Fit the same artwork into a
    // phone banner and a wide window without distorting the vias.
    final w = (size.width * (size.width < 550 ? .54 : .75)).clamp(0.0, 760.0);
    if (w == 0) return;
    canvas.translate(size.width - w, size.height / 2);
    final color = const LinearGradient(colors: [
      Color(0x003E92EF),
      Color(0x9468A5F7),
      Color(0x66448FE0),
      Color(0x003E92EF)
    ]).createShader(Rect.fromLTWH(0, -1, w, 2));
    final ink = Paint()
      ..shader = color
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;
    void trace(double start, double y, double elbow, double rise, double end) {
      final point = Offset(end * w, y + rise);
      canvas.drawPath(
          Path()
            ..moveTo(start * w, y)
            ..lineTo(elbow * w, y)
            ..lineTo(elbow * w + rise.abs(), point.dy)
            ..lineTo(point.dx - 3, point.dy),
          ink);
      canvas.drawCircle(point, 3, ink);
    }

    for (final sign in [-1.0, 1.0]) {
      trace(0, sign * 9, .21, sign * 24, .48);
      trace(0, sign * 17, .20, sign * 32, .44);
      trace(0, sign * 25, .19, sign * 40, .39);
      trace(.34, sign * 22, .54, -sign * 16, .82);
      trace(.52, sign * 50, .65, -sign * 30, .96);
    }
    trace(0, 0, .37, -10, .49);
    trace(.27, 9, .47, 0, .55);
    for (final p in [
      Offset(w * .34, -22),
      Offset(w * .49, -10),
      Offset(w * .55, 9)
    ]) {
      canvas.drawCircle(p, 4.5, Paint()..color = const Color(0x3551E1DA));
      canvas.drawCircle(p, 2, Paint()..color = const Color(0xFFA1F6E6));
    }
  }

  @override
  bool shouldRepaint(_Traces oldDelegate) => false;
}
