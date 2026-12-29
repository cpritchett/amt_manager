import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../models/device.dart';
import '../providers/capability_provider.dart';
import '../providers/device_provider.dart';
import '../providers/storage_provider.dart';
import '../services/device_inventory.dart';
import '../services/device_reads.dart';

final inventoryProvider = FutureProvider.autoDispose
    .family<DeviceInventory, AmtDevice>((ref, target) async {
  if (ref.watch(demoModeProvider)) {
    return DeviceInventory.demo(target.amtVersion);
  }
  final session = DeviceReads(
      target, ref.watch(storageProvider), ref.watch(capabilityRelayProvider));
  ref.onDispose(session.close);
  try {
    final read = await session
        .open(distinguishFaults: true)
        .timeout(const Duration(seconds: 12));
    if (read == null || !session.active) {
      throw StateError('Check credentials and certificate approval.');
    }
    return await InventoryProbe(read)
        .run(session.direct ? 'Direct WS-MAN' : 'HTTPS relay')
        .timeout(const Duration(seconds: 30));
  } finally {
    session.close();
  }
});

class DeviceInventoryScreen extends ConsumerWidget {
  const DeviceInventoryScreen({super.key, required this.device});
  final AmtDevice device;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = inventoryProvider(device);
    final state = ref.watch(provider);
    final snapshot = state.value;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    void refresh() => ref.invalidate(provider);
    return Scaffold(
      appBar: AppBar(
          title: Text(device.name, overflow: TextOverflow.ellipsis),
          actions: [
            IconButton(
                tooltip: 'Refresh inventory',
                onPressed: state.isLoading ? null : refresh,
                icon: const Icon(Icons.refresh)),
            const SizedBox(width: 8),
          ]),
      body: SafeArea(
          child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1050),
            child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 24, 18, 36),
                children: [
                  Text('Hardware & events',
                      style: theme.textTheme.headlineSmall
                          ?.copyWith(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  if (snapshot != null)
                    Text(
                        '${snapshot.origin}  ·  ${DateFormat('MMM d, HH:mm:ss').format(snapshot.at.toLocal())} local',
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(color: colors.onSurfaceVariant)),
                  const SizedBox(height: 18),
                  if (state.isLoading)
                    const LinearProgressIndicator(
                        semanticsLabel: 'Reading device inventory'),
                  if (state.hasError)
                    Card(
                        child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                      'Could not refresh inventory. Check connectivity, credentials and certificate approval.'),
                                  if (snapshot != null)
                                    const Text('Showing the previous reading.'),
                                  TextButton(
                                      onPressed: refresh,
                                      child: const Text('Try again')),
                                ]))),
                  if (snapshot != null)
                    LayoutBuilder(builder: (context, box) {
                      final facts = Column(children: [
                        _panel(context, 'Hardware', Icons.memory_rounded,
                            snapshot.hardware),
                        const SizedBox(height: 14),
                        _panel(context, 'Boot settings',
                            Icons.settings_power_rounded, snapshot.boot,
                            note:
                                'Read only. These flags do not establish the permanent boot order or confirm a one-time override.'),
                      ]);
                      final events =
                          _Events(key: ValueKey(snapshot), snapshot: snapshot);
                      if (box.maxWidth >= 810 &&
                          MediaQuery.textScalerOf(context).scale(14) < 20) {
                        return Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(child: facts),
                              const SizedBox(width: 16),
                              Expanded(child: events),
                            ]);
                      }
                      return Column(children: [
                        facts,
                        const SizedBox(height: 14),
                        events
                      ]);
                    }),
                ])),
      )),
    );
  }

  Widget _panel(
      BuildContext context, String title, IconData icon, List<Reading> rows,
      {String? note}) {
    final theme = Theme.of(context);
    return _Panel(title: title, icon: icon, children: [
      for (final row in rows)
        Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(row.label,
                  style: theme.textTheme.labelLarge
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              const SizedBox(height: 3),
              Text(row.value,
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w600)),
            ])),
      if (note != null) ...[
        const SizedBox(height: 8),
        Text(note, style: theme.textTheme.bodySmall)
      ],
      const SizedBox(height: 6),
      ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: EdgeInsets.zero,
          title: const Text('Data sources'),
          children: [
            for (final source in rows.map((r) => r.resource).toSet())
              Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(source, style: theme.textTheme.bodySmall))),
          ]),
    ]);
  }
}

class _Panel extends StatelessWidget {
  const _Panel(
      {required this.title, required this.icon, required this.children});
  final String title;
  final IconData icon;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
        child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    Icon(icon, color: theme.colorScheme.primary),
                    const SizedBox(width: 10),
                    Expanded(
                        child: Text(title,
                            style: theme.textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.bold)))
                  ]),
                  const SizedBox(height: 12),
                  const Divider(),
                  ...children,
                ])));
  }
}

class _Events extends StatefulWidget {
  const _Events({super.key, required this.snapshot});
  final DeviceInventory snapshot;
  @override
  State<_Events> createState() => _EventsState();
}

class _EventsState extends State<_Events> {
  int? severity;
  @override
  Widget build(BuildContext context) {
    final all = widget.snapshot.events;
    final codes = all.map((e) => e.severity).toSet().toList()..sort();
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return _Panel(
        title: 'Device events',
        icon: Icons.history_rounded,
        children: [
          const SizedBox(height: 8),
          Text('AMT message log · UTC', style: muted),
          if (widget.snapshot.logNote case final note?)
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(note)),
          if (all.isEmpty && widget.snapshot.logNote == null)
            const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text('No records in the device log.')),
          if (codes.length > 1)
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Wrap(spacing: 8, runSpacing: 4, children: [
                  for (final code in <int?>[null, ...codes])
                    ChoiceChip(
                        label: Text(
                            code == null ? 'All events' : 'Severity $code'),
                        selected: severity == code,
                        onSelected: (_) => setState(() => severity = code)),
                ])),
          for (final e in all
              .where((e) => severity == null || e.severity == severity)) ...[
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(e.category,
                          style: theme.textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 3),
                      Text(
                          e.time == null
                              ? 'Time not reported'
                              : DateFormat('yyyy-MM-dd  HH:mm:ss')
                                  .format(e.time!),
                          style: theme.textTheme.bodyMedium),
                      const SizedBox(height: 6),
                      Text(
                          'Source ${e.source}  ·  Severity ${e.severity}  ·  Type ${e.type} / ${e.offset}',
                          style: muted),
                    ])),
            const Divider(),
          ],
        ]);
  }
}
