import 'package:material_ui/material_ui.dart';

import '../models/capabilities.dart';
import '../utils/theme.dart';
import '../widgets/hardware.dart';
import 'boot_plan.dart';

class AdminScreen extends StatefulWidget {
  const AdminScreen({super.key, required this.hosts});
  final List<SampleHost> hosts;

  @override
  State<AdminScreen> createState() => _AdminScreenState();
}

class _AdminScreenState extends State<AdminScreen> {
  late SampleHost focus = widget.hosts.first;
  late final selected = widget.hosts.where((h) => h.blocked == null).toSet();
  NextBoot target = NextBoot.network;
  BootPlan? plan;

  @override
  void dispose() {
    plan?.cancel();
    super.dispose();
  }

  Future<void> _confirm() async {
    final hosts = plan?.retry ?? selected.toList();
    if (hosts.isEmpty || plan?.running == true) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Change the next boot?'),
        scrollable: true,
        content:
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
              'Use ${target.label} for the next simulated restart only. The normal boot order won’t change.'),
          const SizedBox(height: 16),
          for (final host in hosts)
            Text('${host.device.name} · ${host.device.ipAddress}'),
          const SizedBox(height: 16),
          const Text('Offline demo · No commands leave this app.'),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Apply in demo')),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final run = plan ??= BootPlan(hosts, target);
    await run.run(() {
      if (mounted) setState(() {});
    }, wait: () => Future<void>.delayed(const Duration(milliseconds: 1100)));
  }

  Widget _row(SampleHost host, bool compact) {
    final active = focus == host;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final result = plan?.result(host);
    final subtitle = host.blocked ??
        result?.label ??
        (selected.contains(host) ? 'Selected' : 'Not selected');
    return Material(
      color: active ? colors.primary.withValues(alpha: .08) : colors.surface,
      child: InkWell(
        onTap: () {
          setState(() => focus = host);
          if (compact) {
            showModalBottomSheet<void>(
              context: context,
              useSafeArea: true,
              isScrollControlled: true,
              showDragHandle: true,
              builder: (context) => SafeArea(
                  child: SingleChildScrollView(
                      child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  _details(),
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Done')),
                ]),
              ))),
            );
          }
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(2, 10, 14, 10),
          child: Row(children: [
            Checkbox(
              semanticLabel: 'Include ${host.device.name}',
              value: selected.contains(host),
              onChanged: host.blocked != null || plan != null
                  ? null
                  : (yes) => setState(() {
                        focus = host;
                        if (yes == true) {
                          selected.add(host);
                        } else {
                          selected.remove(host);
                        }
                      }),
            ),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(host.device.name,
                      style: theme.textTheme.titleSmall
                          ?.copyWith(fontWeight: FontWeight.bold)),
                  Text(subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                          color: result == Outcome.unknown
                              ? AppTheme.unverified(context)
                              : result == Outcome.verified
                                  ? AppTheme.online(context)
                                  : colors.onSurfaceVariant)),
                ])),
            if (result == Outcome.staging)
              const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
            else
              Icon(
                  active
                      ? Icons.keyboard_arrow_right_rounded
                      : Icons.chevron_right_rounded,
                  color: active ? colors.primary : colors.onSurfaceVariant),
          ]),
        ),
      ),
    );
  }

  Widget _details() {
    final theme = Theme.of(context);
    final device = focus.device;
    final unknown = focus.profile == ManagementProfile.unknown;
    final outcome = plan?.result(focus);
    final next = outcome == Outcome.unknown
        ? 'Unknown · check boot settings'
        : plan?.overrideFor(focus)?.label ?? 'Local disk';
    final facts = [
      ('Management', focus.profile.label),
      ('Provisioning', focus.provisioning),
      ('Address', device.ipAddress),
      ('IPv4', unknown ? 'Not reported' : 'DHCP · 192.0.2.0/24'),
      ('DNS', unknown ? 'Not reported' : '192.0.2.53 · lab.example'),
      ('Next boot', next),
      ('Normal order', 'Local disk, then network'),
    ];
    return _panel(Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            HardwareArt(model: device.model, online: device.isOnline, size: 52),
            const SizedBox(width: 14),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(device.name,
                      style: theme.textTheme.titleLarge
                          ?.copyWith(fontWeight: FontWeight.w700)),
                  Text(device.model, style: theme.textTheme.bodyMedium),
                ])),
          ]),
          const SizedBox(height: 12),
          for (final (label, value) in facts) ...[
            const Divider(height: 1),
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Wrap(spacing: 12, runSpacing: 4, children: [
                  SizedBox(
                      width: 110,
                      child: Text(label,
                          style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant))),
                  Text(value, style: theme.textTheme.titleSmall),
                ])),
          ],
          if (focus.blocked != null)
            Text('${focus.blocked}. You can still view the sample settings.',
                style: TextStyle(color: AppTheme.unverified(context))),
        ])));
  }

  Widget _panel(Widget child) => Material(
        color: Theme.of(context).colorScheme.surface,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
                color: Theme.of(context).colorScheme.outlineVariant)),
        clipBehavior: Clip.antiAlias,
        child: child,
      );

  Widget _controls() {
    final run = plan;
    final text = Theme.of(context).textTheme;
    final hasUnknown =
        run?.hosts.any((h) => run.result(h) == Outcome.unknown) == true;
    final ready =
        run?.hosts.where((h) => run.result(h) == Outcome.verified).length ?? 0;
    final restarted =
        run?.hosts.where((h) => run.result(h) == Outcome.consumed).length ?? 0;
    return _panel(Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('One-time boot',
              style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          if (run == null) ...[
            Wrap(spacing: 8, runSpacing: 6, children: [
              for (final value in NextBoot.values)
                ChoiceChip(
                    selected: value == target,
                    label: Text(value.label),
                    onSelected: (_) => setState(() => target = value)),
            ]),
            const SizedBox(height: 12),
            const Text(
                'Choose how the selected devices will start next time. Select a device name to see its settings.'),
          ] else ...[
            Text(
                '${target.label} · ${ready + restarted} of ${run.hosts.length} confirmed'),
            if (hasUnknown)
              const Text(
                  'Nightingale didn’t respond. Check its boot settings before trying again.'),
            if (run.retry.isNotEmpty && !run.running)
              const Text(
                  'You can retry changes that were cancelled or didn’t take effect.'),
            if (restarted > 0)
              const Text(
                  'Restarted devices will use their normal boot order next time.'),
          ],
          const SizedBox(height: 16),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (run == null)
              FilledButton.icon(
                  onPressed: selected.isEmpty ? null : _confirm,
                  icon: const Icon(Icons.fact_check_outlined),
                  label: Text('Review (${selected.length})'))
            else if (run.running)
              OutlinedButton(
                  onPressed: () => setState(run.cancel),
                  child: const Text('Cancel remaining'))
            else ...[
              if (hasUnknown)
                FilledButton(
                    onPressed: () => setState(run.checkState),
                    child: const Text('Check boot settings')),
              if (run.retry.isNotEmpty)
                FilledButton(
                    onPressed: _confirm,
                    child: Text('Retry (${run.retry.length})')),
              if (ready > 0 && !hasUnknown)
                OutlinedButton(
                    onPressed: () => setState(run.restart),
                    child: const Text('Simulate restart')),
              TextButton(
                  onPressed: () => setState(() => plan = null),
                  child: const Text('Reset demo')),
            ],
          ]),
        ])));
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    Widget list(bool compact) => _panel(Column(children: [
          for (final host in widget.hosts) ...[
            if (host != widget.hosts.first) const Divider(height: 1),
            _row(host, compact),
          ],
        ]));
    final right =
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _controls(),
      const SizedBox(height: 16),
      _details(),
    ]);
    return Scaffold(
      appBar: AppBar(title: const Text('Boot options'), actions: const [
        Padding(padding: EdgeInsets.only(right: 18), child: OfflineLabel()),
      ]),
      body: SafeArea(
          child: SingleChildScrollView(
        padding: const EdgeInsets.all(18),
        child: Center(
            child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 960),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('Next boot',
                          style: text.headlineMedium?.copyWith(
                              fontWeight: FontWeight.w800, letterSpacing: -1)),
                      const SizedBox(height: 4),
                      const Text(
                          'Sample devices only. No commands leave this demo.'),
                      const SizedBox(height: 20),
                      LayoutBuilder(
                          builder: (context, box) => box.maxWidth >=
                                  760 *
                                      MediaQuery.textScalerOf(context).scale(1)
                              ? Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                      Expanded(flex: 4, child: list(false)),
                                      const SizedBox(width: 20),
                                      Expanded(flex: 6, child: right),
                                    ])
                              : Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                      list(true),
                                      const SizedBox(height: 16),
                                      _controls(),
                                    ])),
                    ]))),
      )),
    );
  }
}
