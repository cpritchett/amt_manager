import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../models/capabilities.dart';
import '../utils/theme.dart';
import '../widgets/hardware.dart';
import 'change_lab.dart';

class LabScreen extends StatefulWidget {
  const LabScreen({super.key, required this.devices, required this.history});
  final List<LabDevice> devices;
  final LabHistory history;
  @override
  State<LabScreen> createState() => _LabScreenState();
}

class _LabScreenState extends State<LabScreen> {
  late LabDevice target = widget.devices.first;
  Future<void> confirm(Change action) async {
    final d = target;
    final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
              scrollable: true,
              title: Text('${action.label}?'),
              content: Text(
                  '${d.host.device.name} · ${d.address}\n\n${action.effect}\n\nThis only affects the demo.'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Cancel')),
                FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('Apply in demo'))
              ],
            ));
    if (!mounted || ok != true || d.reason(action) != null) return;
    final result = d.apply(action);
    setState(() {});
    await widget.history.record(d.host.device.name, action.label, result);
    if (mounted && target == d && d.unconfirmed == null) {
      notify(
          d,
          switch (result) {
            'Route lost' =>
              'Connection lost. Reconnect or restore the network settings.',
            'Access denied' => 'Access denied. No settings changed.',
            _ => '${action.label} · Done',
          });
    }
  }

  void notify(LabDevice d, String message) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
          SnackBar(content: Text('${d.host.device.name} · $message')));
  }

  Widget scenario(LabDevice d) {
    final action = d.unconfirmed;
    if (action != null) {
      return Card(
          child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${action.label} · Result unknown',
                        style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 8),
                    const Text(
                        'The connection dropped. Check the device settings before trying again.'),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Check settings'),
                        onPressed: () async {
                          final result = d.checkSettings();
                          setState(() {});
                          notify(d, result);
                          await widget.history.record(d.host.device.name,
                              'Check · ${action.label}', result);
                        })
                  ])));
    }
    return Wrap(
        spacing: 12,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('Next result', style: Theme.of(context).textTheme.titleSmall),
          PopupMenuButton<Scenario>(
              tooltip: 'Choose what happens on the next confirmed action',
              initialValue: d.next,
              onSelected: (value) => setState(() => d.next = value),
              itemBuilder: (_) => [
                    for (final option in Scenario.values)
                      PopupMenuItem(value: option, child: Text(option.label))
                  ],
              child: Container(
                  constraints: const BoxConstraints(minHeight: 48),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: Theme.of(context).colorScheme.outlineVariant)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Flexible(child: Text(d.next.label)),
                    const Icon(Icons.expand_more_rounded)
                  ]))),
        ]);
  }

  Widget section(IconData icon, String name, String value, String note,
      List<Change> actions) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    return Material(
        color: c.surface,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: c.outlineVariant)),
        child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    Icon(icon, color: c.primary, size: 21),
                    const SizedBox(width: 10),
                    Expanded(
                        child: Text(name,
                            style: theme.textTheme.titleSmall
                                ?.copyWith(color: c.onSurfaceVariant)))
                  ]),
                  const SizedBox(height: 10),
                  Text(value,
                      style: theme.textTheme.titleLarge
                          ?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Text(note,
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: c.onSurfaceVariant)),
                  const SizedBox(height: 14),
                  Wrap(spacing: 8, runSpacing: 6, children: [
                    for (final action in actions)
                      if (target.reason(action) == null)
                        OutlinedButton(
                            onPressed: () => confirm(action),
                            child: Text(action.label)),
                  ]),
                ])));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    final d = target;
    final locked = d.excluded == null
        ? null
        : d.host.profile == ManagementProfile.standard
            ? d.host.profile.label
            : d.excluded;
    final sections = [
      section(
          Icons.lan_outlined,
          'Network & DNS',
          d.address,
          d.pending
              ? 'DNS server · ${d.dns}. Reconnect to the new address or restore the original settings.'
              : 'DNS server · ${d.dns}. Switching subnets disconnects this session.',
          [Change.move, Change.reconnect, Change.restore]),
      section(
          Icons.admin_panel_settings_outlined,
          'Administrators',
          d.admins,
          'Verify the recovery login before disabling the original admin.',
          [Change.backup, Change.verify, Change.retire, Change.reinstate]),
      section(
          Icons.verified_user_outlined,
          'Device certificates',
          d.chain,
          'Trust the new root certificate first. Saved fingerprints won’t change.',
          [Change.trust, Change.renew, Change.revert]),
      if (d.hasPolicy)
        section(
            Icons.alarm_rounded,
            'Wake alarm',
            d.alarm,
            'The demo clock only moves when you advance it. Cancel a pending wake before removing the policy.',
            [Change.schedule, Change.cancelAlarm, Change.advance]),
      section(
          Icons.tune_rounded,
          'Provisioning',
          d.policy,
          d.host.needsConsent
              ? 'Client control · approval is required at the device.'
              : 'Admin control · simulated audit policy only.',
          [Change.consent, Change.provision, Change.undo]),
    ];
    return Scaffold(
        appBar: AppBar(title: const Text('Device lab'), actions: const [
          Padding(padding: EdgeInsets.only(right: 18), child: OfflineLabel())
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
                              Wrap(
                                  alignment: WrapAlignment.spaceBetween,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 14,
                                  runSpacing: 8,
                                  children: [
                                    Text('Configuration',
                                        style: theme.textTheme.headlineMedium
                                            ?.copyWith(
                                                fontWeight: FontWeight.w800,
                                                letterSpacing: -1)),
                                    historyButton(context, widget.history),
                                  ]),
                              const SizedBox(height: 14),
                              Material(
                                  color: AppTheme.navy,
                                  borderRadius: BorderRadius.circular(18),
                                  child: Padding(
                                      padding: const EdgeInsets.all(18),
                                      child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: [
                                            Row(children: [
                                              HardwareArt(
                                                  model: d.host.device.model,
                                                  online:
                                                      d.host.device.isOnline,
                                                  size: 56),
                                              const SizedBox(width: 16),
                                              Expanded(
                                                  child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                    Text(d.host.device.name,
                                                        style: theme.textTheme
                                                            .titleLarge
                                                            ?.copyWith(
                                                                color: Colors
                                                                    .white,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .bold)),
                                                    Text(
                                                        locked ??
                                                            (d.unconfirmed !=
                                                                    null
                                                                ? 'Result unknown'
                                                                : d.pending
                                                                    ? 'Disconnected'
                                                                    : d
                                                                            .needsConsent
                                                                        ? 'Consent required'
                                                                        : 'Online · ${d.host.profile.label}'),
                                                        style: theme.textTheme.bodyMedium?.copyWith(
                                                            color: d.unconfirmed !=
                                                                        null ||
                                                                    d.pending ||
                                                                    locked !=
                                                                        null ||
                                                                    d
                                                                        .needsConsent
                                                                ? const Color(
                                                                    0xffffd385)
                                                                : AppTheme
                                                                    .mint)),
                                                  ]))
                                            ]),
                                            const SizedBox(height: 12),
                                            Wrap(
                                                spacing: 8,
                                                runSpacing: 6,
                                                children: [
                                                  for (final item
                                                      in widget.devices)
                                                    ChoiceChip(
                                                        selected: item == d,
                                                        label: Text(item
                                                            .host.device.name),
                                                        onSelected: (_) =>
                                                            setState(() =>
                                                                target = item))
                                                ]),
                                          ]))),
                              const SizedBox(height: 16),
                              if (locked == null) ...[
                                scenario(d),
                                const SizedBox(height: 16),
                              ],
                              if (locked != null)
                                Text(
                                    '$locked. Choose another sample device to try these settings.')
                              else if (d.unconfirmed != null)
                                const SizedBox.shrink()
                              else if (d.needsConsent)
                                sections.last
                              else if (d.pending)
                                sections.first
                              else
                                LayoutBuilder(builder: (context, box) {
                                  final wide = box.maxWidth >=
                                      740 *
                                          MediaQuery.textScalerOf(context)
                                              .scale(1);
                                  return Wrap(
                                      spacing: 16,
                                      runSpacing: 16,
                                      children: [
                                        for (final item in sections)
                                          SizedBox(
                                              width: wide
                                                  ? (box.maxWidth - 16) / 2
                                                  : box.maxWidth,
                                              child: item)
                                      ]);
                                }),
                              const SizedBox(height: 14),
                              Text(
                                  'These changes only affect the demo. They reset when you leave Boot options.',
                                  style: theme.textTheme.bodySmall
                                      ?.copyWith(color: c.onSurfaceVariant)),
                            ]))))));
  }
}

Widget historyButton(BuildContext context, LabHistory history) =>
    TextButton.icon(
        onPressed: () => Navigator.push(context,
            MaterialPageRoute<void>(builder: (_) => _HistoryScreen(history))),
        icon: const Icon(Icons.history),
        label: const Text('Activity'));

class _HistoryScreen extends StatefulWidget {
  const _HistoryScreen(this.history);
  final LabHistory history;
  @override
  State<_HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<_HistoryScreen> {
  @override
  Widget build(BuildContext context) {
    final h = widget.history;
    final rows = h.rows;
    return Scaffold(
        appBar: AppBar(title: const Text('Demo activity')),
        body: SafeArea(
            child: Center(
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 800),
                    child:
                        ListView(padding: const EdgeInsets.all(18), children: [
                      Text(
                          '${h.storage} · ${rows.length} of ${LabHistory.limit} events'),
                      if (rows.isEmpty)
                        const Padding(
                            padding: EdgeInsets.symmetric(vertical: 30),
                            child: Text(
                                'Changes you make in the demo will appear here.'))
                      else ...[
                        Wrap(spacing: 12, children: [
                          OutlinedButton.icon(
                              onPressed: () async {
                                final messenger = ScaffoldMessenger.of(context);
                                try {
                                  await Clipboard.setData(
                                      ClipboardData(text: h.export()));
                                  if (mounted) {
                                    messenger.showSnackBar(const SnackBar(
                                        content: Text('Demo report copied')));
                                  }
                                } on PlatformException {
                                  if (mounted) {
                                    messenger.showSnackBar(const SnackBar(
                                        content: Text(
                                            'Couldn’t copy the report to the clipboard.')));
                                  }
                                }
                              },
                              icon: const Icon(Icons.copy_outlined),
                              label: const Text('Copy JSON')),
                          TextButton(
                              onPressed: () async {
                                if (await showDialog<bool>(
                                        context: context,
                                        builder: (ctx) => AlertDialog(
                                                title: const Text(
                                                    'Clear demo history?'),
                                                actions: [
                                                  TextButton(
                                                      onPressed: () =>
                                                          Navigator.pop(ctx),
                                                      child:
                                                          const Text('Cancel')),
                                                  FilledButton(
                                                      onPressed: () =>
                                                          Navigator.pop(
                                                              ctx, true),
                                                      child:
                                                          const Text('Clear')),
                                                ])) ==
                                    true) {
                                  await h.clear();
                                  if (mounted) setState(() {});
                                }
                              },
                              child: const Text('Clear history')),
                        ]),
                        for (final row in rows) ...[
                          const Divider(),
                          Text('${row["device"]} · ${row["operation"]}',
                              style: Theme.of(context).textTheme.titleMedium),
                          Text(
                              '${row["result"]} · ${DateTime.parse(row["utc"]!).toLocal().toString().split(".").first}'),
                        ]
                      ],
                    ])))));
  }
}
