import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../models/capabilities.dart';
import '../models/device.dart';
import '../providers/capability_provider.dart';
import 'flow_text.dart';
import 'hardware.dart';

/// Keep the labels and rows on the same grid. On phones each device stacks
/// its connection details under its name instead.
class DeviceColumns extends StatelessWidget {
  const DeviceColumns(
      {super.key,
      required this.identity,
      required this.address,
      required this.profile,
      required this.version,
      required this.status});
  final Widget identity, address, profile, version, status;

  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(flex: 4, child: identity),
        Expanded(flex: 4, child: address),
        Expanded(flex: 4, child: profile),
        Expanded(flex: 2, child: version),
        SizedBox(width: 114, child: status),
        const SizedBox(width: 24),
      ]);
}

class DeviceTableHeader extends StatelessWidget {
  const DeviceTableHeader({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      color: theme.colorScheme.surfaceContainerLow,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      child: DefaultTextStyle(
        style: theme.textTheme.labelMedium!.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600),
        child: const DeviceColumns(
            identity: Text('Device'),
            address: Text('Management address'),
            profile: Text('Management profile'),
            version: Text('Firmware'),
            status: Text('Controller')),
      ),
    );
  }
}

class DeviceStatus extends StatelessWidget {
  const DeviceStatus({super.key, required this.online});
  final bool online;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = online
        ? (theme.brightness == Brightness.dark
            ? const Color(0xFF6DE3C4)
            : const Color(0xFF087561))
        : theme.colorScheme.onSurfaceVariant;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(online ? Icons.circle : Icons.circle_outlined,
          size: 10, color: color),
      const SizedBox(width: 7),
      Flexible(
          child: Text(online ? 'Online' : 'Unverified',
              style: theme.textTheme.labelMedium!
                  .copyWith(color: color, fontWeight: FontWeight.w600))),
    ]);
  }
}

class DeviceCard extends ConsumerWidget {
  final AmtDevice device;
  final int? dragIndex;
  final bool wide;

  const DeviceCard(
      {super.key, required this.device, this.dragIndex, this.wide = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final muted =
        theme.textTheme.bodySmall!.copyWith(color: colors.onSurfaceVariant);
    final check = ref.watch(capabilitiesProvider(device));
    final caps = check.value ?? const DeviceCapabilities();
    final profileName = localized(context,
        check.isLoading && !check.hasValue ? 'Checking…' : caps.profile.label);
    final kvm = switch (caps.kvm) {
      Availability.enabled => 'KVM enabled',
      Availability.disabled => 'KVM disabled',
      Availability.unsupported => 'No KVM',
      Availability.unknown => null,
    };
    final kvmLabel = kvm == null ? null : localized(context, kvm);
    final profile = Text(profileName,
        style: (wide ? theme.textTheme.bodyMedium : theme.textTheme.bodySmall)!
            .copyWith(
                fontWeight: FontWeight.w600,
                color: caps.profile == ManagementProfile.unknown
                    ? colors.onSurfaceVariant
                    : colors.onSurface));
    final name = Text(device.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style:
            theme.textTheme.titleSmall!.copyWith(fontWeight: FontWeight.w700));
    final tags = device.tags.isEmpty ? device.model : device.tags.join(' · ');
    final address = Row(children: [
      Tooltip(
          message: device.useTls ? 'TLS configured' : 'Unencrypted HTTP',
          child: Icon(
              device.useTls ? Icons.lock_outline : Icons.lock_open_outlined,
              size: 15,
              color: device.useTls ? colors.onSurfaceVariant : colors.error)),
      const SizedBox(width: 6),
      Flexible(
          child: Text('${device.ipAddress}:${device.managementPort}',
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium!.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()]))),
    ]);
    final version = Text(
        device.amtVersion.isEmpty
            ? 'Unknown'
            : wide
                ? device.amtVersion
                : 'Firmware ${device.amtVersion}',
        style: wide ? theme.textTheme.bodyMedium : muted);
    final status = DeviceStatus(online: device.isOnline);
    final art =
        HardwareArt(model: device.model, online: device.isOnline, size: 44);
    final grip = dragIndex == null
        ? art
        : ReorderableDragStartListener(
            index: dragIndex!,
            child: MouseRegion(
                cursor: SystemMouseCursors.grab,
                child: Tooltip(message: 'Drag to reorder', child: art)));
    final identity = Row(children: [
      if (wide) ...[grip, const SizedBox(width: 14)],
      Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        name,
        if (tags.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(tags, style: muted, overflow: TextOverflow.ellipsis)
        ],
      ])),
      const SizedBox(width: 8),
    ]);
    final summary = [profileName, if (kvmLabel != null) kvmLabel].join(', ');
    void open() => Navigator.pushNamed(
        context, '/device/${Uri.encodeComponent(device.id)}');
    return Semantics(
        button: true,
        excludeSemantics: true,
        onTap: open,
        label:
            '${device.name}, ${device.ipAddress}:${device.managementPort}, ${device.isOnline ? 'Online' : 'Unverified'}, ${device.useTls ? 'TLS' : 'Unencrypted HTTP'}, ${device.amtVersion}, $summary',
        child: Material(
            color: colors.surface,
            child: InkWell(
              focusColor: colors.primary.withValues(alpha: 0.18),
              onTap: open,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                decoration: BoxDecoration(
                    border:
                        Border(top: BorderSide(color: colors.outlineVariant))),
                child: Stack(alignment: Alignment.centerRight, children: [
                  if (wide)
                    DeviceColumns(
                        identity: identity,
                        address: address,
                        profile: Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              profile,
                              if (kvmLabel != null) ...[
                                const SizedBox(height: 3),
                                Text(kvmLabel, style: muted),
                              ],
                            ],
                          ),
                        ),
                        version: version,
                        status: status)
                  else
                    Padding(
                        padding: const EdgeInsets.only(right: 20),
                        child: Row(children: [
                          grip,
                          const SizedBox(width: 12),
                          Expanded(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                identity,
                                const SizedBox(height: 5),
                                address,
                                const SizedBox(height: 6),
                                Wrap(spacing: 10, runSpacing: 3, children: [
                                  profile,
                                  if (kvmLabel != null)
                                    Text(kvmLabel, style: muted),
                                ]),
                                const SizedBox(height: 6),
                                Wrap(
                                    spacing: 14,
                                    runSpacing: 5,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      status,
                                      if (device.amtVersion.isNotEmpty) version
                                    ]),
                              ]))
                        ])),
                  Icon(Icons.chevron_right,
                      size: 20, color: colors.onSurfaceVariant),
                ]),
              ),
            )));
  }
}
