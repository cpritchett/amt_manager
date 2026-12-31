import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import '../models/capabilities.dart';
import '../models/device.dart';
import '../providers/capability_provider.dart';
import '../providers/device_provider.dart';
import '../services/device_inventory.dart';
import '../widgets/device_inventory_section.dart' show inventoryProvider;

/// The caller snapshots its visible rows. A later search or capability update
/// cannot add a target to this review. Replacement records require a new review.
class GroupRefreshScreen extends ConsumerStatefulWidget {
  const GroupRefreshScreen({super.key, required this.devices});
  final List<AmtDevice> devices;
  @override
  ConsumerState<GroupRefreshScreen> createState() => _GroupRefreshScreenState();
}

enum _Phase { pending, reading, complete, partial, unknown, skipped, cancelled }

class _GroupRefreshScreenState extends ConsumerState<GroupRefreshScreen> {
  static const _limit = 32;
  final _selected = <AmtDevice>{};
  final _outcomes = <AmtDevice, _Phase>{};
  final _reports = <AmtDevice, DeviceCapabilities>{};
  final _inventory = <AmtDevice, DeviceInventory>{};
  final _search = TextEditingController();
  bool _hardware = false;
  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<_Phase> _check(AmtDevice target) async {
    if (_hardware) {
      if (ref.read(demoModeProvider) && !target.isOnline) {
        return _Phase.unknown;
      }
      final provider = inventoryProvider(target);
      ref.invalidate(provider);
      final subscription = ref.listenManual(provider, (_, __) {});
      try {
        final result = await ref.read(provider.future);
        if (!mounted || !_current(target)) return _Phase.skipped;
        _inventory[target] = result;
        return result.logNote == 'Event log read failed' ||
                [...result.hardware, ...result.boot]
                    .any((r) => r.value == InventoryProbe.failed)
            ? _Phase.partial
            : _Phase.complete;
      } finally {
        subscription.close();
      }
    }
    final provider = capabilitiesProvider(target);
    invalidateCapabilities(ref, target);
    final subscription = ref.listenManual(provider, (_, __) {});
    try {
      final result = await ref.read(provider.future);
      if (result.profile == ManagementProfile.unknown ||
          result.kvm == Availability.unknown) {
        return _Phase.unknown;
      }
      _reports[target] = result;
      return _Phase.complete;
    } finally {
      subscription.close();
    }
  }

  bool _busy = false;
  bool _stopped = false;
  bool get _reviewing => _outcomes.isEmpty;

  bool _current(AmtDevice d) => ref.read(devicesProvider).devices.contains(d);

  Future<void> _run(List<AmtDevice> queue) async {
    if (_busy || queue.isEmpty || queue.length > _limit) return;
    setState(() {
      _stopped = false;
      _busy = true;
      for (final target in queue) {
        _inventory.remove(target);
        _outcomes[target] = _Phase.pending;
      }
    });
    // Serial dispatch also shares the app-wide pool with individual rows.
    for (final target in queue) {
      if (!mounted || _stopped) break;
      if (!_current(target)) {
        setState(() => _outcomes[target] = _Phase.skipped);
        continue;
      }
      setState(() => _outcomes[target] = _Phase.reading);
      var outcome = _Phase.unknown;
      try {
        outcome = await _check(target);
      } catch (_) {
        // Never expose device or credential errors in the group report.
      }
      if (!mounted) return;
      setState(() =>
          _outcomes[target] = _current(target) ? outcome : _Phase.skipped);
    }
    if (mounted) setState(() => _busy = false);
  }

  void _cancel() => setState(() {
        _stopped = true;
        _outcomes.updateAll((_, status) =>
            status == _Phase.pending ? _Phase.cancelled : status);
      });

  String _status(AmtDevice device) => switch (_outcomes[device]) {
        _Phase.pending => 'Waiting',
        _Phase.partial => 'Partial · some reads failed',
        _Phase.complete when _hardware => _inventory[device]!.logNote ??
            '${_inventory[device]!.events.length} recent events',
        _Phase.reading => 'Checking…',
        _Phase.unknown => 'Unknown · check access or connectivity',
        _Phase.skipped => 'Skipped · device changed or removed',
        _Phase.cancelled => 'Cancelled · no check sent',
        _Phase.complete =>
          '${_reports[device]!.profile.label} · ${_reports[device]!.kvm.kvmLabel}',
        null => '',
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final demo = ref.watch(demoModeProvider);
    final current = ref.watch(devicesProvider).devices.toSet();
    final eligible = widget.devices.where(current.contains).toList();
    final targets = eligible.where(_selected.contains).toList();
    final query = _search.text.trim().toLowerCase();
    final rows = _reviewing
        ? widget.devices
            .where((d) => [d.name, d.ipAddress, ...d.tags]
                .any((v) => v.toLowerCase().contains(query)))
            .toList()
        : _outcomes.keys.toList();
    final visible = rows.where(current.contains).toSet();
    final hidden = targets.where((d) => !visible.contains(d)).length;
    final all = visible.every(_selected.contains);
    final retry = rows
        .where((d) =>
            current.contains(d) &&
            {_Phase.unknown, _Phase.partial, _Phase.cancelled}
                .contains(_outcomes[d]))
        .toList();
    int count(_Phase phase) => _outcomes.values.where((v) => v == phase).length;
    final summary = [
      if (count(_Phase.complete) > 0)
        '${count(_Phase.complete)} ${_hardware ? "complete" : "verified"}',
      if (count(_Phase.partial) > 0) '${count(_Phase.partial)} partial',
      if (count(_Phase.unknown) > 0) '${count(_Phase.unknown)} unknown',
      if (count(_Phase.skipped) > 0) '${count(_Phase.skipped)} skipped',
      if (count(_Phase.cancelled) > 0) '${count(_Phase.cancelled)} cancelled',
    ].join(' · ');
    final done = _outcomes.values
        .where((e) => !{_Phase.pending, _Phase.reading}.contains(e))
        .length;
    return Scaffold(
        appBar: AppBar(title: const Text('Check devices')),
        body: SafeArea(
            child: Center(
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 820),
                    child: ListView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 20, 16, 36),
                        itemCount: rows.length + 1,
                        itemBuilder: (context, index) {
                          if (index == 0) {
                            return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Semantics(
                                      liveRegion: true,
                                      child: Text(
                                          _reviewing
                                              ? '${targets.length} selected'
                                              : _busy
                                                  ? '$done of ${rows.length} finished'
                                                  : '${count(_Phase.complete)} of ${rows.length} ${_hardware ? "complete" : "verified"}',
                                          style: theme.textTheme.headlineSmall
                                              ?.copyWith(
                                                  fontWeight:
                                                      FontWeight.bold))),
                                  if (!_reviewing &&
                                      summary.isNotEmpty &&
                                      (_busy ||
                                          count(_Phase.complete) !=
                                              rows.length))
                                    Padding(
                                      padding: const EdgeInsets.only(top: 6),
                                      child: Text(summary,
                                          style: theme.textTheme.labelLarge
                                              ?.copyWith(
                                                  color: theme
                                                      .colorScheme.primary)),
                                    ),
                                  const SizedBox(height: 6),
                                  Text(_reviewing
                                      ? '${demo ? 'Offline demo. ' : ''}Choose up to $_limit devices. These checks won’t change device settings.'
                                      : _busy
                                          ? 'Devices are checked one at a time. If you cancel, the current check may still finish.'
                                          : _hardware
                                              ? 'Expand a device to see hardware, boot settings and events.'
                                              : 'You can retry cancelled checks and devices with an unknown status.'),
                                  const SizedBox(height: 14),
                                  if (_reviewing) ...[
                                    Wrap(spacing: 8, runSpacing: 4, children: [
                                      for (final option in [false, true])
                                        ChoiceChip(
                                            label: Text(option
                                                ? 'Hardware & events'
                                                : 'Profile & KVM'),
                                            selected: option == _hardware,
                                            onSelected: (_) => setState(
                                                () => _hardware = option)),
                                    ]),
                                    const SizedBox(height: 12),
                                    TextField(
                                        controller: _search,
                                        onChanged: (_) => setState(() {}),
                                        decoration: InputDecoration(
                                            hintText: 'Name, address or tag',
                                            prefixIcon:
                                                const Icon(Icons.search),
                                            suffixIcon: query.isEmpty
                                                ? null
                                                : IconButton(
                                                    tooltip: 'Clear search',
                                                    icon:
                                                        const Icon(Icons.close),
                                                    onPressed: () => setState(
                                                        _search.clear)))),
                                    if (hidden > 0)
                                      Padding(
                                          padding:
                                              const EdgeInsets.only(top: 8),
                                          child: Text(
                                              '$hidden selected outside this search. Review all selections before checking.')),
                                    if (rows.isEmpty)
                                      const Text('No matching devices'),
                                  ],
                                  if (_busy)
                                    LinearProgressIndicator(
                                        value: done / rows.length),
                                  const SizedBox(height: 8),
                                  Wrap(spacing: 8, runSpacing: 6, children: [
                                    if (_reviewing) ...[
                                      FilledButton.icon(
                                          onPressed: targets.isEmpty
                                              ? null
                                              : hidden > 0
                                                  ? () =>
                                                      setState(_search.clear)
                                                  : () => _run(targets),
                                          icon: Icon(hidden > 0
                                              ? Icons.list_alt
                                              : Icons.refresh_rounded),
                                          label: Text(hidden > 0
                                              ? 'Review selected (${targets.length})'
                                              : 'Check selected (${targets.length})')),
                                      if (visible.isNotEmpty &&
                                          hidden + visible.length <= _limit)
                                        TextButton(
                                            onPressed: () => setState(() {
                                                  if (all) {
                                                    _selected
                                                        .removeAll(visible);
                                                  } else {
                                                    _selected.addAll(visible);
                                                  }
                                                }),
                                            child: Text(query.isEmpty
                                                ? (all
                                                    ? 'Clear selection'
                                                    : 'Select all')
                                                : (all
                                                    ? 'Clear matches'
                                                    : 'Select matches'))),
                                    ] else if (_busy)
                                      OutlinedButton(
                                          onPressed: _stopped ? null : _cancel,
                                          child: Text(_stopped
                                              ? 'Stopping…'
                                              : 'Cancel remaining'))
                                    else ...[
                                      if (retry.isNotEmpty)
                                        FilledButton.icon(
                                            onPressed: () => _run(retry),
                                            icon: const Icon(Icons.replay),
                                            label: Text(
                                                'Retry unresolved (${retry.length})')),
                                      TextButton(
                                          onPressed: () =>
                                              Navigator.pop(context),
                                          child: const Text('Done')),
                                    ],
                                  ]),
                                  const SizedBox(height: 16),
                                ]);
                          }
                          final d = rows[index - 1];
                          final present = current.contains(d);
                          final selected = present && _selected.contains(d);
                          final endpoint =
                              '${d.ipAddress} · ${d.useTls ? "HTTPS" : "HTTP"} ${d.managementPort}';
                          final name = Text(d.name,
                              style: theme.textTheme.titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w600));
                          final data = _inventory[d];
                          if (data != null && _outcomes[d] != _Phase.skipped) {
                            return _inventoryCard(context, name,
                                '$endpoint\n${_status(d)}', data);
                          }
                          return Card(
                              margin: const EdgeInsets.only(bottom: 8),
                              clipBehavior: Clip.antiAlias,
                              child: _reviewing
                                  ? CheckboxListTile(
                                      selected: selected,
                                      value: selected,
                                      title: name,
                                      subtitle: Text(present
                                          ? endpoint
                                          : 'Device changed or removed'),
                                      onChanged: !present ||
                                              (!selected &&
                                                  targets.length >= _limit)
                                          ? null
                                          : (on) => setState(() {
                                                if (on == true) {
                                                  _selected.add(d);
                                                } else {
                                                  _selected.remove(d);
                                                }
                                              }))
                                  : ListTile(
                                      title: name,
                                      subtitle:
                                          Text('$endpoint\n${_status(d)}'),
                                      isThreeLine: true,
                                      trailing: Icon(
                                          switch (_outcomes[d]) {
                                            _Phase.complete => Icons
                                                .check_circle_outline_rounded,
                                            _Phase.pending ||
                                            _Phase.reading =>
                                              Icons.schedule_rounded,
                                            _ => Icons.info_outline_rounded,
                                          },
                                          color: _outcomes[d] == _Phase.complete
                                              ? theme.colorScheme.primary
                                              : theme.colorScheme
                                                  .onSurfaceVariant)));
                        })))));
  }
}

Widget _inventoryCard(
    BuildContext context, Widget name, String subtitle, DeviceInventory data) {
  final theme = Theme.of(context);
  final time = DateFormat('MMM d, HH:mm:ss');
  Widget heading(String title) => Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 4),
      child: Text(title,
          style: theme.textTheme.labelLarge
              ?.copyWith(color: theme.colorScheme.primary)));
  return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ExpansionTile(
          title: name,
          subtitle: Text(subtitle),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            Text('${data.origin} · ${time.format(data.at.toLocal())} local',
                style: theme.textTheme.bodySmall),
            for (final (label, readings) in [
              ('Hardware', data.hardware),
              ('Boot settings', data.boot)
            ]) ...[
              heading(label),
              for (final r in readings) Text('${r.label} · ${r.value}'),
            ],
            heading('Events'),
            if (data.logNote != null) Text(data.logNote!),
            if (data.events.isEmpty && data.logNote == null)
              const Text('No recent events'),
            for (final event in data.events)
              Text(
                  '${event.category} · ${event.time == null ? "Time unknown" : time.format(event.time!.toLocal())}'),
          ]));
}
