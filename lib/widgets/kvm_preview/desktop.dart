part of '../kvm_preview.dart';

class _Desktop extends StatelessWidget {
  const _Desktop(this.session);
  final KvmPreview session;

  @override
  Widget build(BuildContext context) {
    if (!session._powered || session._boot != null) {
      return ColoredBox(
          color: const Color(0xff101a2d),
          child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(session._powered ? Icons.memory : Icons.power_settings_new,
                size: 54, color: const Color(0xff9ac8ff)),
            const SizedBox(height: 18),
            Text(
                session._powered
                    ? 'Starting ${session._host}…'
                    : '${session._host} is off',
                style: const TextStyle(fontSize: 30, color: Colors.white)),
            if (!session._powered)
              const Text('Use Power to start the simulated desktop.',
                  style: TextStyle(fontSize: 20, color: Color(0xffc2d6ef))),
          ])));
    }
    final point = session._cursor;
    return Stack(children: [
      const Positioned.fill(
          child: RepaintBoundary(child: CustomPaint(painter: _Lake()))),
      Positioned(left: 0, right: 0, top: 0, height: 34, child: _menu()),
      for (final app in session._windows)
        Positioned.fromRect(
            key: ValueKey(app), rect: session._frame(app), child: _window(app)),
      Positioned(
          left: 355,
          top: 457,
          width: 250,
          height: 76,
          child: DecoratedBox(
              decoration: BoxDecoration(
                  color: const Color(0xdd14223b),
                  borderRadius: BorderRadius.circular(23),
                  border: Border.all(color: Colors.white24),
                  boxShadow: const [
                BoxShadow(blurRadius: 20, color: Colors.black26)
              ]))),
      for (final app in _App.values)
        Positioned.fromRect(rect: app.launcher, child: _launcher(app)),
      if (point != null)
        Positioned(
            left: point.dx,
            top: point.dy,
            child: const CustomPaint(size: Size(20, 25), painter: _Cursor())),
    ]);
  }

  Widget _menu() => Container(
      color: const Color(0x99111b35),
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: DefaultTextStyle.merge(
          style: const TextStyle(
              color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
          child: Row(children: [
            const Icon(Icons.dns_rounded, color: Color(0xff9be7dc), size: 18),
            const SizedBox(width: 9),
            ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 180),
                child: Text(session._host,
                    overflow: TextOverflow.ellipsis, maxLines: 1)),
            const Padding(
                padding: EdgeInsets.symmetric(horizontal: 14),
                child: Text('·')),
            Text(session._active?.label ?? 'Desktop'),
            const Spacer(),
            const Icon(Icons.keyboard_tab_rounded,
                size: 18, color: Colors.white70),
            const SizedBox(width: 8),
            const Text('Tab switches apps',
                style: TextStyle(color: Color(0xffdcdef4))),
            const SizedBox(width: 24),
            const Icon(Icons.cloud_off_outlined, size: 17, color: Colors.white),
            const SizedBox(width: 8),
            const Text('Offline demo'),
          ])));

  Widget _launcher(_App app) {
    final hover =
        app.launcher.contains(session._cursor ?? const Offset(-1, -1));
    return Column(mainAxisAlignment: MainAxisAlignment.center, children: [
      Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(13),
              border: Border.all(
                  color: hover ? Colors.white : Colors.white24, width: 1.5),
              gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Color.lerp(app.color, Colors.white, .28)!,
                    app.color
                  ])),
          child: Icon(app.icon, color: Colors.white, size: 26)),
      const SizedBox(height: 3),
      FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(app.label,
              style: TextStyle(
                  fontSize: 13,
                  color: Colors.white,
                  fontWeight: session._active == app
                      ? FontWeight.w800
                      : FontWeight.w500))),
    ]);
  }

  Widget _window(_App app) {
    final active = session._active == app;
    final terminal = app == _App.terminal;
    final ink = terminal ? const Color(0xffe2edff) : const Color(0xff263550);
    final editor = terminal ? session._terminal : session._notes;
    return DecoratedBox(
        decoration:
            BoxDecoration(borderRadius: BorderRadius.circular(16), boxShadow: [
          BoxShadow(
              color: const Color(0x55201932),
              offset: const Offset(0, 13),
              blurRadius: active ? 34 : 15)
        ]),
        child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: ColoredBox(
                color: terminal
                    ? const Color(0xff121e32)
                    : const Color(0xfffffdf9),
                child: Column(children: [
                  Container(
                      height: _titleHeight,
                      color: terminal
                          ? const Color(0xff23334b)
                          : const Color(0xfff2f3f7),
                      child: Row(children: [
                        const SizedBox(width: 16),
                        Icon(app.icon,
                            color:
                                terminal ? const Color(0xff8eb1ff) : app.color,
                            size: 20),
                        const SizedBox(width: 8),
                        Text(app.label,
                            style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: ink)),
                        const Spacer(),
                        SizedBox(
                            width: 42,
                            child: Icon(
                                session._maximized == app
                                    ? Icons.filter_none_rounded
                                    : Icons.crop_square_rounded,
                                size: 18,
                                color: ink)),
                        SizedBox(
                            width: 42,
                            child: Icon(Icons.close, size: 20, color: ink)),
                      ])),
                  Expanded(
                      child: app == _App.sketch
                          ? _sketch()
                          : Stack(fit: StackFit.expand, children: [
                              if (!terminal && editor.text.isEmpty) _welcome(),
                              Semantics(
                                  label: '${app.label} content',
                                  value: '${editor.history}${editor.text}',
                                  child: CustomPaint(
                                      painter: _EditorPainter(editor, active))),
                            ])),
                ]))));
  }

  Widget _welcome() => const Padding(
      padding: EdgeInsets.fromLTRB(31, 22, 18, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Type a note…',
            style:
                TextStyle(fontSize: 19, height: 1.5, color: Color(0xff66738c))),
        SizedBox(height: 42),
        Flexible(
            child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.topLeft,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Try your desktop',
                          style: TextStyle(
                              fontSize: 21,
                              color: Color(0xff273858),
                              fontWeight: FontWeight.w700)),
                      SizedBox(height: 10),
                      Text(
                          'Enable Keyboard to type here.\nEnable Mouse to drag this window,\nopen Sketch or try a command.',
                          style: TextStyle(
                              fontSize: 16,
                              height: 1.5,
                              color: Color(0xff506078))),
                    ]))),
      ]));

  Widget _sketch() => Column(children: [
        Container(
            height: 44,
            color: const Color(0xfff9faff),
            child: Row(children: [
              const SizedBox(width: 9),
              for (final color in _inks)
                SizedBox(
                    width: 38,
                    child: Center(
                        child: Container(
                            width: 25,
                            height: 25,
                            decoration: BoxDecoration(
                                color: color,
                                shape: BoxShape.circle,
                                border:
                                    Border.all(color: Colors.white, width: 2),
                                boxShadow: [
                                  if (color == session._ink)
                                    BoxShadow(color: color, spreadRadius: 2)
                                ])))),
              const Spacer(),
              const SizedBox(
                  width: 52,
                  child: Icon(Icons.undo_rounded,
                      size: 22, color: Color(0xff394a63))),
            ])),
        Expanded(
            child: Semantics(
                label: 'Sketch canvas',
                value: '${session._strokes.length} strokes',
                child: ClipRect(
                    child: CustomPaint(
                        painter: _InkPainter(session._strokes),
                        child: const SizedBox.expand())))),
      ]);
}

class _InkPainter extends CustomPainter {
  const _InkPainter(this.strokes);
  final List<_Stroke> strokes;

  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round;
    for (final stroke in strokes) {
      pen.color = stroke.ink;
      if (stroke.points.isEmpty) continue;
      canvas.drawCircle(stroke.points.first, 2.5, pen);
      for (var i = 1; i < stroke.points.length; i++) {
        canvas.drawLine(stroke.points[i - 1], stroke.points[i], pen);
      }
    }
  }

  @override
  bool shouldRepaint(_InkPainter oldDelegate) => true;
}

class _Cursor extends CustomPainter {
  const _Cursor();

  @override
  void paint(Canvas canvas, Size size) {
    final shape = Path()
      ..moveTo(1, 1)
      ..lineTo(2, 21)
      ..lineTo(7, 16)
      ..lineTo(11, 24)
      ..lineTo(15, 22)
      ..lineTo(11, 14)
      ..lineTo(19, 14)
      ..close();
    canvas.drawShadow(shape, Colors.black, 3, false);
    canvas.drawPath(shape, Paint()..color = const Color(0xff15233b));
    canvas.drawPath(
        shape,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..strokeJoin = StrokeJoin.round
          ..color = Colors.white);
  }

  @override
  bool shouldRepaint(_Cursor oldDelegate) => false;
}
