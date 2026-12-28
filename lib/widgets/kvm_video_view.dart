import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../services/h264_decoder_service.dart';

/// Renders decoded H.264 pictures from the Rust core decoder.
///
/// Each [DecodedPicture] carries raw RGBA bytes; we upload them
/// into a reusable [ui.Image] and paint it scaled to fit, letterboxed.
class KvmVideoView extends StatefulWidget {
  /// Stream of decoded pictures to render.
  final Stream<DecodedPicture> frames;

  const KvmVideoView({super.key, required this.frames});

  @override
  State<KvmVideoView> createState() => _KvmVideoViewState();
}

class _KvmVideoViewState extends State<KvmVideoView> {
  StreamSubscription<DecodedPicture>? _sub;
  ui.Image? _image;
  Size _imageSize = Size.zero;

  @override
  void initState() {
    super.initState();
    _sub = widget.frames.listen(_onFrame);
  }

  @override
  void dispose() {
    _sub?.cancel();
    _image?.dispose();
    _image = null;
    super.dispose();
  }

  Future<void> _onFrame(DecodedPicture picture) async {
    if (!mounted) return;
    // ui.Image is immutable, so each frame needs a fresh texture. The old
    // one is disposed after the new one is ready to avoid flicker.
    final buffer = await ui.ImmutableBuffer.fromUint8List(picture.rgba);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: picture.width,
      height: picture.height,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final codec = await descriptor.instantiateCodec();
    final frame = await codec.getNextFrame();
    if (!mounted) {
      frame.image.dispose();
      return;
    }
    _image?.dispose();
    setState(() {
      _image = frame.image;
      _imageSize = Size(picture.width.toDouble(), picture.height.toDouble());
    });
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    if (image == null) {
      return const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.monitor, size: 80, color: Colors.white30),
            SizedBox(height: 16),
            Text(
              'Waiting for video...',
              style: TextStyle(color: Colors.white54),
            ),
          ],
        ),
      );
    }
    return CustomPaint(
      painter: _VideoPainter(image: image, imageSize: _imageSize),
      size: Size.infinite,
    );
  }
}

/// Paints a [ui.Image] centered and letterboxed inside the available area.
class _VideoPainter extends CustomPainter {
  final ui.Image image;
  final Size imageSize;

  const _VideoPainter({required this.image, required this.imageSize});

  @override
  void paint(Canvas canvas, Size size) {
    if (imageSize.isEmpty) return;
    final scale = (size.width / imageSize.width).clamp(0.0, double.infinity) <
            (size.height / imageSize.height)
        ? size.width / imageSize.width
        : size.height / imageSize.height;
    final destWidth = imageSize.width * scale;
    final destHeight = imageSize.height * scale;
    final dst = Rect.fromLTWH(
      (size.width - destWidth) / 2,
      (size.height - destHeight) / 2,
      destWidth,
      destHeight,
    );
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, imageSize.width, imageSize.height),
      dst,
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  @override
  bool shouldRepaint(_VideoPainter oldDelegate) =>
      oldDelegate.image != image || oldDelegate.imageSize != imageSize;
}
