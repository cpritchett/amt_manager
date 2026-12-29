part of '../kvm_preview.dart';

/// Keep selection and scrolling in simulated pixels. A native text field here
/// would accept host keyboard events even when KVM forwarding was disabled.
class _Editor {
  _Editor({this.terminal = false});
  final bool terminal;
  final _layout = TextPainter(textDirection: TextDirection.ltr);
  String text = '', history = '';
  int _caret = 0;
  double _scroll = 0;
  Size _size = Size.zero;
  bool _reveal = true;
  String get _prefix => terminal ? '$history› ' : '';
  Offset get _padding => terminal ? const Offset(18, 14) : const Offset(24, 22);
  double get _limit => math.max(0, _layout.height - _size.height + 4);

  void submit(String output, {required bool clear}) {
    history =
        clear ? '' : '$_prefix$text\n${output.isEmpty ? '' : '$output\n'}';
    if (history.length > 8192) {
      history = history.substring(history.length - 8192);
    }
    text = '';
    _caret = 0;
    _reveal = true;
  }

  void scroll(double delta) {
    if (_size.isEmpty) return;
    _scroll = (_scroll + delta).clamp(0, _limit);
  }

  void place(Offset point) {
    if (_size.isEmpty) return;
    final position =
        _layout.getPositionForOffset(point - _padding + Offset(0, _scroll));
    _caret = (position.offset - _prefix.length).clamp(0, text.length);
    _reveal = true;
  }

  void edit(int key) {
    switch (key) {
      case 0xff08:
        if (_caret == 0) return;
        text = text.replaceRange(_caret - 1, _caret, '');
        _caret--;
      case 0xffff:
        if (_caret >= text.length) return;
        text = text.replaceRange(_caret, _caret + 1, '');
      case 0xff51:
        if (_caret > 0) _caret--;
      case 0xff53:
        if (_caret < text.length) _caret++;
      case 0xff50:
        _caret = 0;
      case 0xff57:
        _caret = text.length;
      case 0xff52 || 0xff54:
        if (_size.isEmpty) return;
        final dy = _layout.preferredLineHeight * (key == 0xff52 ? -.5 : 1.5);
        place(_caretPoint + _padding + Offset(0, dy - _scroll));
      default:
        if (key != 0xff0d && (key < 32 || key > 0xff)) return;
        if (text.length >= (terminal ? 512 : 4096)) return;
        text = text.replaceRange(
            _caret, _caret, key == 0xff0d ? '\n' : String.fromCharCode(key));
        _caret++;
    }
    _reveal = true;
  }

  Offset get _caretPoint => _layout.getOffsetForCaret(
      TextPosition(offset: _prefix.length + _caret), Rect.zero);

  void paint(Canvas canvas, Size size, bool focused) {
    final viewport =
        EdgeInsets.symmetric(horizontal: _padding.dx, vertical: _padding.dy)
            .deflateRect(Offset.zero & size);
    if (_size != viewport.size) _reveal = true;
    _size = viewport.size;
    _layout
      ..text = TextSpan(
          text: '$_prefix$text',
          style: TextStyle(
              fontFamily: terminal ? 'Menlo' : 'Roboto',
              color:
                  terminal ? const Color(0xffcaf6e8) : const Color(0xff222e48),
              fontSize: terminal ? 16 : 19,
              height: 1.5))
      ..layout(maxWidth: _size.width - 3);
    final caret = _caretPoint;
    final height = _layout.preferredLineHeight;
    if (_reveal) {
      _scroll = _scroll.clamp(caret.dy + height - _size.height, caret.dy);
      _reveal = false;
    }
    _scroll = _scroll.clamp(0, _limit);
    canvas.save();
    canvas.clipRect(viewport);
    final origin = viewport.topLeft - Offset(0, _scroll);
    _layout.paint(canvas, origin);
    if (focused) {
      canvas.drawRect(
          Rect.fromLTWH(
              origin.dx + caret.dx, origin.dy + caret.dy + 2, 2, height - 4),
          Paint()
            ..color =
                terminal ? const Color(0xff73f3ca) : const Color(0xff3464da));
    }
    canvas.restore();
    if (_limit > 0) {
      final thumb = _size.height * _size.height / _layout.height;
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTWH(
                  size.width - 9,
                  viewport.top + (_size.height - thumb) * _scroll / _limit,
                  4,
                  thumb),
              const Radius.circular(2)),
          Paint()..color = const Color(0x808699b4));
    }
  }
}

class _EditorPainter extends CustomPainter {
  const _EditorPainter(this.editor, this.focused);
  final _Editor editor;
  final bool focused;
  @override
  void paint(Canvas canvas, Size size) => editor.paint(canvas, size, focused);
  @override
  bool shouldRepaint(_EditorPainter oldDelegate) => true;
}
