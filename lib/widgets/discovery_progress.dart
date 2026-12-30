import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/discovery_run.dart';

/// Keep elapsed time local so a clock tick never refreshes inventory rows.
class DiscoveryProgress extends StatefulWidget {
  const DiscoveryProgress(
      {super.key, required this.stage, required this.onStop});
  final DiscoveryStage stage;
  final VoidCallback onStop;

  @override
  State<DiscoveryProgress> createState() => _DiscoveryProgressState();
}

class _DiscoveryProgressState extends State<DiscoveryProgress> {
  late final Timer _timer;
  int _seconds = 0;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (tick) {
      setState(() => _seconds = tick.tick);
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 10, 12),
        child: Column(children: [
          Row(children: [
            Icon(Icons.radar_rounded, color: colors.primary, size: 22),
            const SizedBox(width: 12),
            Expanded(
              child: Wrap(
                spacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Semantics(
                    liveRegion: true,
                    child: Text(widget.stage.label,
                        style: theme.textTheme.titleSmall),
                  ),
                  Text(
                      '${_seconds ~/ 60}:${(_seconds % 60).toString().padLeft(2, '0')}',
                      style: theme.textTheme.labelMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()])),
                ],
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
                onPressed: widget.onStop, child: const Text('Stop scan')),
          ]),
          const SizedBox(height: 6),
          const LinearProgressIndicator(
              semanticsLabel: 'Discovering AMT devices', minHeight: 3),
        ]),
      ),
    );
  }
}
