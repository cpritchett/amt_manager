import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../models/capabilities.dart';
import '../models/device.dart';
import '../providers/capability_provider.dart';
import '../providers/device_provider.dart';

/// The caller snapshots its visible rows. A later search or capability update
/// cannot add a target to this review. Replacement records require a new review.
class GroupRefreshScreen extends ConsumerStatefulWidget {
  const GroupRefreshScreen({super.key, required this.devices});
  final List<AmtDevice> devices;
  @override
  ConsumerState<GroupRefreshScreen> createState() => _GroupRefreshScreenState();
}

enum _Phase { pending, reading, complete, unknown, skipped, cancelled }

class _GroupRefreshScreenState extends ConsumerState<GroupRefreshScreen> {
  static const _limit = 32;
  final _selected = <AmtDevice>{};
  final _outcomes = <AmtDevice, _Phase>{};
  final _reports = <AmtDevice, DeviceCapabilities>{};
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
      final provider = capabilitiesProvider(target);
      // Keep offscreen rows alive for this read, even with a profile filter.
      invalidateCapabilities(ref, target);
      final subscription = ref.listenManual(provider, (_, __) {});
      DeviceCapabilities? result;
      try {
        result = await ref.read(provider.future);
      } catch (_) {
        // Do not show exception text or mistake a failed read for no KVM.
      } finally {
        subscription.close();
      }
      if (!mounted) return;
      setState(() {
        if (!_current(target)) {
          _outcomes[target] = _Phase.skipped;
        } else if (result == null ||
            result.profile == ManagementProfile.unknown ||
            result.kvm == Availability.unknown) {
          _outcomes[target] = _Phase.unknown;
        } else {
          _reports[target] = result;
          _outcomes[target] = _Phase.complete;
        }
      });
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
    final rows = _reviewing ? widget.devices : _outcomes.keys.toList();
    final retry = rows
        .where((d) =>
            current.contains(d) &&
            {_Phase.unknown, _Phase.cancelled}.contains(_outcomes[d]))
        .toList();
    int count(_Phase phase) => _outcomes.values.where((v) => v == phase).length;
    final summary = [
      if (_reports.isNotEmpty) '${_reports.length} verified',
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
                                                  : '${_reports.length} of ${rows.length} verified',
                                          style: theme.textTheme.headlineSmall
                                              ?.copyWith(
                                                  fontWeight:
                                                      FontWeight.bold))),
                                  if (!_reviewing &&
                                      summary.isNotEmpty &&
                                      (_busy || _reports.length != rows.length))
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
                                      ? '${demo ? 'Offline demo. ' : ''}Choose up to $_limit devices to check their management profiles and KVM status. No settings will change.'
                                      : _busy
                                          ? 'Devices are checked one at a time. If you cancel, the current check may still finish.'
                                          : 'You can retry cancelled checks and devices with an unknown status.'),
                                  const SizedBox(height: 14),
                                  if (_busy)
                                    LinearProgressIndicator(
                                        value: done / rows.length),
                                  const SizedBox(height: 8),
                                  Wrap(spacing: 8, runSpacing: 6, children: [
                                    if (_reviewing) ...[
                                      FilledButton.icon(
                                          onPressed: targets.isEmpty
                                              ? null
                                              : () => _run(targets),
                                          icon:
                                              const Icon(Icons.refresh_rounded),
                                          label: Text(
                                              'Check selected (${targets.length})')),
                                      if (eligible.length <= _limit &&
                                          eligible.isNotEmpty)
                                        TextButton(
                                            onPressed: () => setState(() {
                                                  if (targets.length ==
                                                      eligible.length) {
                                                    _selected.clear();
                                                  } else {
                                                    _selected.addAll(eligible);
                                                  }
                                                }),
                                            child: Text(targets.length ==
                                                    eligible.length
                                                ? 'Clear selection'
                                                : 'Select all')),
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
