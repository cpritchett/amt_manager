import 'package:material_ui/material_ui.dart';

import '../models/device.dart';
import '../services/storage_service.dart';

enum CertStatus { unpinned, pinned, mismatch }

/// Snapshot of certificate state loaded for the certificate dialog.
class CertState {
  final String current;
  final String? pin;
  final CertStatus status;

  const CertState(
      {required this.current, required this.pin, required this.status});
}

/// Normalize fingerprints so formats can be compared: Rust core emits
/// lowercase hex without colons; UI formatting uses uppercase with colons.
String normalizeFingerprint(String fp) => fp.replaceAll(':', '').toUpperCase();

/// Certificate management dialog — shows the device's TLS certificate
/// fingerprint and lets the operator pin it (trust-on-first-use).
///
/// Returns `true` when a pin was stored or removed by the operator, so the
/// caller can react (e.g. retry a connection after pinning).
Future<bool> showCertificateDialog(
  BuildContext context, {
  required AmtDevice device,
  String? observedFingerprint,
  StorageService? service,
}) async {
  final storage = service ?? StorageService();
  final reading = _loadCertState(storage, device, observedFingerprint);
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => FutureBuilder<CertState>(
      future: reading,
      builder: (ctx, snap) {
        if (snap.hasError) {
          return AlertDialog(
              title: const Text('Unable to read the saved pin'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('Close'))
              ]);
        }
        if (!snap.hasData) {
          return const AlertDialog(
            content: Row(
              children: [
                CircularProgressIndicator(),
                SizedBox(width: 16),
                Text('Loading certificate…'),
              ],
            ),
          );
        }
        final state = snap.data!;
        final canPin = RegExp(r'^[0-9A-F]{64}$')
            .hasMatch(normalizeFingerprint(state.current));
        return AlertDialog(
          scrollable: true,
          title: Text('TLS certificate — ${device.name}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${device.ipAddress}:${device.managementPort}'),
              const SizedBox(height: 12),
              if (state.status == CertStatus.mismatch) ...[
                const Text('Previously trusted fingerprint'),
                SelectableText(state.pin!,
                    style:
                        const TextStyle(fontFamily: 'monospace', fontSize: 12)),
                const SizedBox(height: 12),
              ],
              Text('Current fingerprint',
                  style: Theme.of(ctx).textTheme.labelLarge),
              const SizedBox(height: 4),
              SelectableText(
                state.current.isEmpty ? 'Not yet captured' : state.current,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
              const SizedBox(height: 12),
              Text('Pin status', style: Theme.of(ctx).textTheme.labelLarge),
              const SizedBox(height: 4),
              switch (state.status) {
                CertStatus.pinned => const Text(
                    'Pinned. AMT Manager blocks connections if the fingerprint changes.',
                    style: TextStyle(color: Colors.green),
                  ),
                CertStatus.mismatch => Text(
                    'Certificate changed. Verify the new fingerprint independently before replacing your pin.',
                    style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
                          color: Colors.red,
                        ),
                  ),
                CertStatus.unpinned => Text(canPin
                    ? 'Compare this fingerprint with a trusted source before pinning it.'
                    : 'No valid fingerprint is available to pin.'),
              },
            ],
          ),
          actions: [
            if (state.pin != null && state.status != CertStatus.mismatch)
              TextButton(
                onPressed: () async {
                  await storage.deleteDevicePin(device.id);
                  if (ctx.mounted) Navigator.pop(ctx, true);
                },
                child: const Text('Unpin'),
              ),
            if (canPin && state.status != CertStatus.pinned)
              FilledButton(
                onPressed: () async {
                  await storage.setDevicePin(device.id, state.current);
                  if (ctx.mounted) Navigator.pop(ctx, true);
                },
                child: Text(state.status == CertStatus.mismatch
                    ? 'Replace verified pin'
                    : 'Pin fingerprint'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Close'),
            ),
          ],
        );
      },
    ),
  );
  return result ?? false;
}

Future<CertState> _loadCertState(
  StorageService storage,
  AmtDevice device,
  String? observedFingerprint,
) async {
  // A live observation takes precedence over discovery or cached data.
  var current = observedFingerprint?.isNotEmpty == true
      ? observedFingerprint!
      : device.certFingerprint;
  if (current.isEmpty) {
    current = await storage.getDeviceCertFingerprint(device.id) ?? '';
  }
  final pin = await storage.getDevicePin(device.id);
  CertStatus status = CertStatus.unpinned;
  if (pin != null) {
    status = normalizeFingerprint(pin) == normalizeFingerprint(current)
        ? CertStatus.pinned
        : CertStatus.mismatch;
  }
  return CertState(current: current, pin: pin, status: status);
}
