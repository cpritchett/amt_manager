part of '../kvm_preview.dart';

/// A deterministic landscape at the simulated framebuffer's native resolution.
class _Lake extends CustomPainter {
  const _Lake();

  @override
  void paint(Canvas canvas, Size size) {
    final random = math.Random(32);
    final brush = Paint();
    void gradient(Rect area, List<Color> colors) {
      canvas.drawRect(
          area,
          brush
            ..shader = LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: colors)
                .createShader(area));
      brush.shader = null;
    }

    gradient(const Rect.fromLTWH(0, 0, 960, 326), const [
      Color(0xff253677),
      Color(0xff906eaf),
      Color(0xffffae99),
      Color(0xffffd990)
    ]);
    const sun = Offset(707, 208);
    for (var i = 0; i < 68; i++) {
      canvas.drawCircle(
          Offset(random.nextDouble() * 960, random.nextDouble() * 150),
          random.nextDouble() * .95,
          brush..color = const Color(0x99ffebd5));
    }
    canvas.drawCircle(
        sun,
        150,
        brush
          ..shader = const RadialGradient(
                  colors: [Color(0xaaffd473), Color(0x00ffa16a)])
              .createShader(Rect.fromCircle(center: sun, radius: 150)));
    brush.shader = null;
    canvas.drawCircle(sun, 46, brush..color = const Color(0xffffefbd));
    for (var i = 0; i < 16; i++) {
      final width = 24 + random.nextDouble() * 141;
      final x = random.nextDouble() * 960;
      final y = 110 + random.nextDouble() * 100;
      canvas.drawOval(Rect.fromLTWH(x, y, width, 1 + random.nextDouble() * 3),
          brush..color = const Color(0x44ffdbbc));
    }

    void ridge(Color color, List<Offset> peaks) {
      final path = Path()..moveTo(0, 326);
      for (final peak in peaks) {
        path.lineTo(peak.dx, peak.dy);
      }
      canvas.drawPath(
          path
            ..lineTo(960, 326)
            ..close(),
          brush..color = color);
    }

    ridge(const Color(0xffa36d8e), const [
      Offset(0, 100),
      Offset(312, 254),
      Offset(434, 147),
      Offset(504, 214),
      Offset(568, 175),
      Offset(616, 232),
      Offset(638, 228),
      Offset(694, 264),
      Offset(743, 247),
      Offset(793, 196),
      Offset(826, 213),
      Offset(918, 124),
      Offset(960, 154)
    ]);
    ridge(const Color(0xff665888), const [
      Offset(0, 180),
      Offset(292, 106),
      Offset(505, 263),
      Offset(538, 249),
      Offset(629, 277),
      Offset(686, 308),
      Offset(745, 290),
      Offset(807, 245),
      Offset(851, 228),
      Offset(910, 166),
      Offset(960, 176)
    ]);
    ridge(const Color(0xff374c79), const [
      Offset(0, 134),
      Offset(414, 257),
      Offset(516, 279),
      Offset(641, 323),
      Offset(721, 326),
      Offset(842, 274),
      Offset(960, 209)
    ]);

    gradient(const Rect.fromLTWH(0, 325, 960, 215), const [
      Color(0xffffc095),
      Color(0xffac789a),
      Color(0xff4e6293),
      Color(0xff223a61)
    ]);
    for (var i = 0; i < 260; i++) {
      final dy = random.nextDouble() * 190;
      final x = 707 + (random.nextDouble() - .5) * (75 + dy * 1.45);
      canvas.drawOval(
          Rect.fromCenter(
              center: Offset(x, 326 + dy),
              width: 4 + random.nextDouble() * 42,
              height: .5 + random.nextDouble() * 2),
          brush
            ..color = const Color(0xffffe6ae)
                .withValues(alpha: .65 * (1 - dy / 190)));
    }
    void forest(
        double start, double end, double near, double far, Color color) {
      final shore = Path()..moveTo(start, 540);
      brush.color = color;
      for (var i = 0; i <= 100; i++) {
        final t = i / 100;
        final x = start + (end - start) * t;
        final y = near + (far - near) * t + 7 * math.sin(11 * t);
        shore.lineTo(x, y);
        final h = (30 + random.nextDouble() * 115) * (1.08 - t);
        final tree = Path();
        for (var j = 0; j < 4; j++) {
          final tip = y - h + h * j * .17;
          final radius = h * (.053 + j * .032);
          tree
            ..moveTo(x, tip)
            ..lineTo(x - radius, tip + (.32 + .075 * j) * h)
            ..lineTo(x + radius, tip + (.32 + .075 * j) * h)
            ..close();
        }
        canvas.drawPath(tree, brush);
      }
      canvas.drawPath(
          shore
            ..quadraticBezierTo(end + (end - start) * .12, far + 3,
                end + (start - end) * .4, far + 21)
            ..lineTo(start, 540)
            ..close(),
          brush);
    }

    forest(0, 603, 237, 418, const Color(0xff253a63));
    forest(960, 793, 309, 398, const Color(0xff26385e));
    forest(960, 660, 401, 565, const Color(0xff142742));
    forest(0, 610, 358, 565, const Color(0xff11233f));
  }

  @override
  bool shouldRepaint(_Lake oldDelegate) => false;
}
