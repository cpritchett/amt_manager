import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

const appVersionLabel = 'AMT Manager 0.0.1';

enum SettingsRead { loading, unavailable, ready }

/// Only closed-set values can reach the preview and the clipboard. Do not pass
/// log lines, platform error text, device objects or storage maps here.
class SupportReport {
  const SupportReport({
    required this.platform,
    required this.native,
    required this.settings,
    required this.relayConfigured,
    required this.relayPins,
    required this.devicePins,
  });

  final TargetPlatform platform;
  final bool native;
  final SettingsRead settings;
  final bool relayConfigured;
  final bool relayPins;
  final bool devicePins;

  String get text {
    String flag(bool present) => present ? 'yes' : 'no';
    return [
      appVersionLabel,
      'Platform: ${platform.name}',
      'Native core: ${native ? 'loaded' : 'unavailable'}',
      'Settings: ${settings.name}',
      if (settings == SettingsRead.ready) ...[
        'Relay configured: ${flag(relayConfigured)}',
        'Relay pins saved: ${flag(relayPins)}',
        'Device pins saved: ${flag(devicePins)}',
      ],
    ].join('\n');
  }

  String get guidance => switch (settings) {
        SettingsRead.loading =>
          'Wait for settings to finish loading, then reopen this report.',
        SettingsRead.unavailable =>
          'Unlock the system keychain and retry loading settings. Keep the original database and keys together for recovery.',
        SettingsRead.ready when !native && !relayConfigured =>
          'To connect directly, reinstall the full app. You can also set up an HTTPS relay in Settings.',
        SettingsRead.ready when !native =>
          'You can connect through the relay only. Check its address and verify its certificate before connecting.',
        SettingsRead.ready =>
          'Direct connections are supported. This report doesn’t test the network or contact any devices.',
      };
}

class SupportReportDialog extends StatefulWidget {
  const SupportReportDialog({super.key, required this.report});
  final SupportReport report;

  @override
  State<SupportReportDialog> createState() => _SupportReportDialogState();
}

class _SupportReportDialogState extends State<SupportReportDialog> {
  String? _feedback;

  Future<void> _copy() async {
    String status;
    try {
      await Clipboard.setData(ClipboardData(text: widget.report.text));
      status = 'Copied to clipboard';
    } catch (_) {
      status = 'Could not copy. Select the report text to copy it manually.';
    }
    if (mounted) setState(() => _feedback = status);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: const Text('Support report'),
      content: SizedBox(
        width: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.report.guidance),
            const SizedBox(height: 16),
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surfaceContainerLow,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: colors.outlineVariant),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: SelectableText(widget.report.text,
                    style: theme.textTheme.bodyMedium!
                        .copyWith(fontFamily: 'monospace', height: 1.6)),
              ),
            ),
            const SizedBox(height: 16),
            Text('Only the text in the box is copied. Nothing is uploaded.',
                style: theme.textTheme.bodySmall!
                    .copyWith(color: colors.onSurfaceVariant)),
            if (_feedback != null) ...[
              const SizedBox(height: 8),
              Semantics(liveRegion: true, child: Text(_feedback!)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close')),
        FilledButton.icon(
            onPressed: _copy,
            icon: const Icon(Icons.copy_outlined, size: 18),
            label: const Text('Copy report')),
      ],
    );
  }
}
