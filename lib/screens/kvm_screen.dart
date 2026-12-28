import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart'
    show PointerScrollEvent, kPrimaryMouseButton, kSecondaryMouseButton;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/kvm_session.dart';
import '../providers/kvm_provider.dart';
import '../services/kvm_input.dart';
import '../services/rud_parser.dart';
import '../widgets/kvm_video_view.dart';

/// KVM remote desktop screen with WebRTC video rendering
class KvmScreen extends ConsumerStatefulWidget {
  final String deviceId;

  const KvmScreen({super.key, required this.deviceId});

  @override
  ConsumerState<KvmScreen> createState() => _KvmScreenState();
}

class _KvmScreenState extends ConsumerState<KvmScreen> {
  /// Whether keyboard input is forwarded to the device. Off by default so
  /// typing in this app never accidentally reaches a remote machine.
  bool _inputEnabled = false;

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(kvmSessionProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Remote desktop'),
      ),
      body: Column(
        children: [
          // Video display area. Wrapped in a focus scope so keyboard input
          // can be forwarded to the device when explicitly enabled.
          Expanded(
            child: Focus(
              autofocus: true,
              onKeyEvent: (node, event) {
                _handleKeyEvent(event);
                return KeyEventResult.ignored;
              },
              child: Listener(
                // Raw pointer events give correct ordering and continuous
                // motion: moves stream on every hover/drag, and button
                // state is tracked explicitly so press always precedes
                // release. (The previous GestureDetector onTap fired AFTER
                // onTapUp, sending release-then-press — the device never
                // saw a valid click — and onScaleUpdate only fired during
                // drag gestures, so plain mouse movement was never sent.)
                onPointerHover: (e) =>
                    _sendMouseMove(_toVideoCoords(e.position)),
                onPointerDown: (e) {
                  final pos = _toVideoCoords(e.position);
                  if (e.buttons == kPrimaryMouseButton) {
                    _sendMouseButton(pos, KvmInputEncoder.buttonLeft,
                        isDown: true);
                  } else if (e.buttons == kSecondaryMouseButton) {
                    _sendMouseButton(pos, KvmInputEncoder.buttonRight,
                        isDown: true);
                  }
                },
                onPointerUp: (e) {
                  final pos = _toVideoCoords(e.position);
                  if (e.buttons == kPrimaryMouseButton) {
                    _sendMouseButton(pos, KvmInputEncoder.buttonLeft,
                        isDown: false);
                  } else if (e.buttons == kSecondaryMouseButton) {
                    _sendMouseButton(pos, KvmInputEncoder.buttonRight,
                        isDown: false);
                  }
                },
                onPointerMove: (e) =>
                    _sendMouseMove(_toVideoCoords(e.position)),
                onPointerSignal: (e) {
                  if (e is PointerScrollEvent) {
                    final delta = (-e.scrollDelta.dy).round();
                    if (delta != 0) {
                      _sendMouseWheel(_toVideoCoords(e.position), delta);
                    }
                  }
                },
                behavior: HitTestBehavior.opaque,
                child: Container(
                  color: Colors.black,
                  child: Center(
                    child: switch (session.state) {
                      KvmState.connecting => const CircularProgressIndicator(
                          semanticsLabel: 'Connecting to KVM'),
                      KvmState.connected ||
                      KvmState.paused =>
                        _buildVideoDisplay(session),
                      _ => SingleChildScrollView(
                          child: _buildStartScreen(context,
                              failed: session.state == KvmState.error)),
                    },
                  ),
                ),
              ),
            ),
          ),

          // Control bar
          if (session.state == KvmState.connected ||
              session.state == KvmState.paused)
            SafeArea(top: false, child: _buildControlBar(session)),
        ],
      ),
    );
  }

  Widget _buildVideoDisplay(KvmSession session) {
    // Render decoded H.264 video from the Rust core decoder, with a stats
    // overlay fed by the raw RUD frame stream.
    final kvm = ref.read(kvmServiceProvider);
    return Stack(
      children: [
        Positioned.fill(
          child: KvmVideoView(frames: kvm.decodedFrames),
        ),
        StreamBuilder<RudFrame>(
          stream: kvm.videoFrames,
          builder: (context, snapshot) {
            if (!snapshot.hasData && kvm.frameCount == 0) {
              return const SizedBox.shrink();
            }
            final frame = snapshot.data;
            return Positioned(
              left: 8,
              bottom: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  'Frame ${kvm.frameCount}'
                  '${frame != null ? ': ${frame.payload.length} bytes' : ''}'
                  '${frame?.isKeyframe == true ? ' (keyframe)' : ''} · '
                  '${kvm.keyframeCount} keyframes · ${kvm.resyncCount} resyncs',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildStartScreen(BuildContext context, {required bool failed}) {
    // Capture context before the async gap to satisfy lint rules
    final scaffoldMessenger = ScaffoldMessenger.of(context);
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(failed ? Icons.error_outline : Icons.monitor_rounded,
            size: 56, color: const Color(0xFFA5C7FF)),
        const SizedBox(height: 16),
        Text(
          failed ? 'Connection failed' : 'Ready to connect',
          style: const TextStyle(fontSize: 18, color: Colors.white),
        ),
        const SizedBox(height: 24),
        FilledButton.icon(
          onPressed: () async {
            try {
              await ref
                  .read(kvmSessionProvider.notifier)
                  .start(widget.deviceId);
            } catch (e) {
              // Check mounted synchronously before using context across the async gap
              if (mounted) {
                scaffoldMessenger.showSnackBar(
                  SnackBar(content: Text('Failed to start KVM: $e')),
                );
              }
            }
          },
          icon: const Icon(Icons.play_arrow),
          label: Text(failed ? 'Try again' : 'Start KVM'),
        ),
      ],
    );
  }

  Widget _buildControlBar(KvmSession session) {
    final connected =
        session.state == KvmState.connected || session.state == KvmState.paused;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.1),
            blurRadius: 4,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: Wrap(
        spacing: 8,
        alignment: WrapAlignment.center,
        children: [
          // Keyboard toggle: when enabled, physical key events are encoded
          // and forwarded to the device through the relay tunnel.
          FilterChip(
            label: Text(_inputEnabled ? 'Keyboard: on' : 'Keyboard: off'),
            selected: _inputEnabled,
            onSelected: connected
                ? (value) => setState(() => _inputEnabled = value)
                : null,
          ),
          if (connected)
            _controlButton(
              Icons.stop,
              'Stop',
              () => ref.read(kvmSessionProvider.notifier).stop(),
              color: Colors.red,
            ),
        ],
      ),
    );
  }

  /// Map a Flutter key event to an RFB key message and send it.
  ///
  /// Uses the event's produced [KeyEvent.character] when available (the
  /// exact character including shift/caps state), mirroring the original
  /// client's `charCodeAt(3)` rule; falls back to the lowercased key label
  /// for named keys ('enter', 'shift left', ...). Flutter's keyLabel is
  /// UPPERCASE for letters, so encoding from it alone would send lowercase
  /// keysyms for every letter press.
  void _handleKeyEvent(KeyEvent event) {
    if (!_inputEnabled) return;
    final kvm = ref.read(kvmServiceProvider);
    final String label =
        event.character ?? event.logicalKey.keyLabel.toLowerCase();
    Uint8List? data;
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      data = KvmInputEncoder.encodeKey(label, isDown: true);
    } else if (event is KeyUpEvent) {
      data = KvmInputEncoder.encodeKey(label, isDown: false);
    }
    if (data != null) {
      kvm.sendInput(data);
    }
  }

  /// Map a pointer position (relative to the Listener) into desktop pixel
  /// coordinates, accounting for the letterboxed video scaling.
  ///
  /// The video is painted centered and scaled-to-fit inside the available
  /// area (see KvmVideoView's painter), so widget-space positions must be
  /// un-letterboxed before being sent as absolute RFB pointer coordinates.
  /// Falls back to the raw position when no frame has arrived yet.
  Offset _toVideoCoords(Offset position) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return position;
    final area = box.size;
    // Desktop dimensions come from the most recent decoded picture; the
    // service tracks them via the frame stream. Until one arrives, assume
    // the widget area maps 1:1 (positions stay in range regardless).
    final desktop = ref.read(kvmServiceProvider).desktopSize;
    if (desktop == null || desktop.isEmpty) return position;
    final scale = (area.width / desktop.width) < (area.height / desktop.height)
        ? area.width / desktop.width
        : area.height / desktop.height;
    final destWidth = desktop.width * scale;
    final destHeight = desktop.height * scale;
    final offsetX = (area.width - destWidth) / 2;
    final offsetY = (area.height - destHeight) / 2;
    final dx = (position.dx - offsetX) / scale;
    final dy = (position.dy - offsetY) / scale;
    return Offset(
      dx.clamp(0, desktop.width - 1),
      dy.clamp(0, desktop.height - 1),
    );
  }

  /// Send an absolute pointer move when input forwarding is enabled.
  void _sendMouseMove(Offset position) {
    if (!_inputEnabled) return;
    ref
        .read(kvmServiceProvider)
        .sendInput(KvmInputEncoder.encodeMouseMove(position.dx, position.dy));
  }

  /// Send a button press/release at the given position.
  void _sendMouseButton(Offset position, int button, {required bool isDown}) {
    if (!_inputEnabled) return;
    ref.read(kvmServiceProvider).sendInput(KvmInputEncoder.encodeMouseButton(
          position.dx,
          position.dy,
          button,
          isDown: isDown,
        ));
  }

  /// Send a wheel scroll at the last known pointer position. RFB wheel
  /// events are pairs (bit set, bit cleared), so two messages go out.
  void _sendMouseWheel(Offset position, int delta) {
    if (!_inputEnabled || delta == 0) return;
    final kvm = ref.read(kvmServiceProvider);
    for (final msg
        in KvmInputEncoder.encodeMouseWheel(position.dx, position.dy, delta)) {
      kvm.sendInput(msg);
    }
  }

  Widget _controlButton(IconData icon, String label, VoidCallback onPressed,
      {Color? color}) {
    return InkWell(
      onTap: onPressed,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: (color ?? Theme.of(context).colorScheme.primaryContainer)
              .withValues(alpha: 0.3),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 24, color: color),
            const SizedBox(height: 2),
            Text(label, style: const TextStyle(fontSize: 10)),
          ],
        ),
      ),
    );
  }
}
