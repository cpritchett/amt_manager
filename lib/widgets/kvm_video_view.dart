import 'dart:async';
import 'dart:ui' as ui;
import 'package:material_ui/material_ui.dart';

import '../services/h264_decoder_service.dart';
import '../services/kvm_service.dart';

/// Use the dimensions of the displayed frame on both direct and relay paths.
class KvmVideoView extends StatefulWidget {
  final KvmService service;
  final Widget Function(Size, Widget) desktop;

  const KvmVideoView({super.key, required this.service, required this.desktop});

  @override
  State<KvmVideoView> createState() => _KvmVideoViewState();
}

class _KvmVideoViewState extends State<KvmVideoView> {
  late final StreamSubscription<DecodedPicture> _sub;
  ui.Image? _image;
  int _received = 0, _shown = 0;

  @override
  void initState() {
    super.initState();
    final first = widget.service.latest;
    if (first != null) _onFrame(first);
    _sub = widget.service.decodedFrames.listen(_onFrame, onDone: () {
      if (!mounted) return;
      // Discard an outstanding conversion too. A stale desktop must not
      // appear interactive after the stream closes.
      _shown = _received;
      _image?.dispose();
      setState(() => _image = null);
    });
  }

  @override
  void dispose() {
    _sub.cancel();
    _image?.dispose();
    super.dispose();
  }

  void _onFrame(DecodedPicture picture) {
    final number = ++_received;
    ui.decodeImageFromPixels(
        picture.rgba, picture.width, picture.height, ui.PixelFormat.rgba8888,
        (image) {
      if (!mounted || number <= _shown) {
        image.dispose();
        return;
      }
      _shown = number;
      _image?.dispose();
      setState(() => _image = image);
    });
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    if (image == null) {
      return const Center(
          child: Text('Waiting for video…',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white70)));
    }
    return widget.desktop(Size(image.width.toDouble(), image.height.toDouble()),
        RawImage(image: image, filterQuality: FilterQuality.low));
  }
}
