import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'group_refresh_screen.dart';
import '../providers/admin_preview.dart';
import '../models/capabilities.dart';
import '../models/credential.dart';
import '../models/device.dart';
import '../models/inventory_view.dart';
import '../providers/capability_provider.dart';
import '../providers/device_provider.dart';
import '../providers/storage_provider.dart';
import '../services/amt_service.dart';
import '../services/discovery_service.dart';
import '../services/manual_device_service.dart';
import '../services/relay_trust.dart';
import '../services/storage_service.dart';
import '../widgets/capability_filter.dart';
import '../widgets/certificate_dialog.dart';
import '../widgets/circuit_board.dart';
import '../widgets/device_card.dart';
import '../widgets/empty_state.dart';
import '../widgets/flow_text.dart';
import '../widgets/hardware.dart';
import '../widgets/saved_views.dart';

/// Main device list screen — shows discovered AMT devices
class DeviceListScreen extends ConsumerStatefulWidget {
  const DeviceListScreen({super.key});

  @override
  ConsumerState<DeviceListScreen> createState() => _DeviceListScreenState();
}

class _DeviceListScreenState extends ConsumerState<DeviceListScreen> {
  final _searchController = TextEditingController();
  final _scroll = ScrollController();
  final _searchFocus = FocusNode(debugLabel: 'Inventory search');

  void _findDevice() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _searchFocus.requestFocus();
    _searchController.selection = TextSelection(
        baseOffset: 0, extentOffset: _searchController.text.length);
  }

  @override
  void dispose() {
    _scroll.dispose();
    _searchFocus.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _showFullError(BuildContext context, String title, Object error) {
    final message = error.toString();
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520, maxHeight: 360),
          child: SingleChildScrollView(
            child: SelectableText(
              message,
              style: TextStyle(
                color: Theme.of(ctx).colorScheme.error,
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  /// Prompt the operator to confirm a device's TLS certificate fingerprint.
  ///
  /// Shows the certificate dialog directly (with the freshly observed
  /// fingerprint) and returns `true` when a pin was stored for the device,
  /// so the caller can retry the connection.
  Future<bool> _promptCertificatePin(
    BuildContext context,
    CertificatePinRequiredException error,
  ) async {
    final storage = StorageService();
    if (!context.mounted) return false;

    // Show the same certificate dialog used on the device detail page, with
    // the observed fingerprint pre-loaded so the operator can pin it here.
    final changed = await showCertificateDialog(
      context,
      device: error.device,
      observedFingerprint: error.observedFingerprint,
    );
    if (!changed) return false;

    // The operator may have pinned or unpinned in the dialog; check whether
    // a pin now exists so the connection can be retried.
    final pin = await storage.getDevicePin(error.device.id);
    return pin != null && pin.isNotEmpty;
  }

  DeviceScope _view = DeviceScope.all;
  ManagementProfile? _profile;
  Availability? _kvm;

  String? _selectedView;

  void _reset() => _applyView(null, allDevices);

  void _applyView(String? name, InventoryFilters filters) {
    if (_searchController.text != filters.query) {
      _searchController.value = TextEditingValue(
          text: filters.query,
          selection: TextSelection.collapsed(offset: filters.query.length));
      ref.read(searchQueryProvider.notifier).setQuery(filters.query);
    }
    setState(() {
      _selectedView = name;
      _view = filters.scope;
      _profile = filters.profile;
      _kvm = filters.kvm;
    });
  }

  bool get _byCapability => _profile != null || _kvm != null;

  (List<AmtDevice>, int) _matchingDevices() {
    final candidates = ref.watch(filteredDevicesProvider).where(_view.matches);
    if (!_byCapability) return (candidates.toList(), 0);

    // Reuse the rows' checks. Start only a few unseen devices at a time,
    // so typing a narrower search doesn't leave a whole subnet queued.
    final matches = <AmtDevice>[];
    var pending = 0;
    for (final device in candidates) {
      final provider = capabilitiesProvider(device);
      if (pending >= maxCapabilityChecks && !ref.read(provider.exists)) {
        pending++;
        continue;
      }
      final check = ref.watch(provider);
      if (check.isLoading) {
        pending++;
        continue;
      }
      final caps = check.value ?? const DeviceCapabilities();
      if ((_profile == null || caps.profile == _profile) &&
          (_kvm == null || caps.kvm == _kvm)) {
        matches.add(device);
      }
    }
    return (matches, pending);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final state = ref.watch(devicesProvider);
    final demo = ref.watch(demoModeProvider);
    final preview = ref.watch(adminPreviewProvider);
    final query = ref.watch(searchQueryProvider);
    final filtered =
        _byCapability || query.isNotEmpty || _view != DeviceScope.all;
    final (devices, pending) = _matchingDevices();
    final reorder =
        !filtered && !demo && !state.isLoading && devices.length > 1;
    final width = MediaQuery.sizeOf(context).width;
    final scale =
        (MediaQuery.textScalerOf(context).scale(14) / 14).clamp(1.0, 4.0);
    final wide = width.clamp(0, 1220) >= 900 * scale;
    final gutter = width < 600 ? 16.0 : 36.0;

    final views = DecoratedBox(
        decoration: BoxDecoration(
            color: colors.surfaceContainerLow,
            borderRadius: BorderRadius.circular(12)),
        child: Wrap(spacing: 2, runSpacing: 4, children: [
          for (final view in DeviceScope.values)
            TextButton(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                minimumSize: const Size(44, 40),
                foregroundColor:
                    view == _view ? colors.onPrimary : colors.onSurfaceVariant,
                backgroundColor: view == _view ? colors.primary : null,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: () => setState(() => _view = view),
              child: Semantics(
                  selected: _view == view,
                  child: Text(
                      '${view.label}  ${state.devices.where(view.matches).length}')),
            ),
        ]));
    final filters = Wrap(
      spacing: 20,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        views,
        Wrap(spacing: 8, runSpacing: 6, children: [
          CapabilityFilter<ManagementProfile>(
            title: 'Profile',
            tooltip: 'Filter by management profile',
            anyLabel: 'All profiles',
            options: ManagementProfile.values,
            label: (profile) => profile.label,
            value: _profile,
            onChanged: (value) => setState(() => _profile = value),
          ),
          CapabilityFilter<Availability>(
            title: 'KVM',
            tooltip: 'Filter by KVM availability',
            anyLabel: 'Any KVM status',
            options: Availability.values,
            label: (status) => status.kvmLabel,
            value: _kvm,
            onChanged: (value) => setState(() => _kvm = value),
          ),
        ]),
      ],
    );
    final search = TextField(
      controller: _searchController,
      focusNode: _searchFocus,
      style: theme.textTheme.bodyMedium,
      decoration: InputDecoration(
        hintText: FlowText.search.of(context),
        prefixIcon: const Icon(Icons.search_rounded, size: 21),
        suffixIcon: query.isNotEmpty
            ? IconButton(
                tooltip: 'Clear search',
                icon: const Icon(Icons.close),
                onPressed: () {
                  _searchController.clear();
                  ref.read(searchQueryProvider.notifier).setQuery('');
                })
            : wide && scale <= 1.1
                ? ExcludeSemantics(
                    child: Center(
                        widthFactor: 1,
                        child: Padding(
                            padding: const EdgeInsets.only(right: 14),
                            child: Text(
                                theme.platform == TargetPlatform.macOS
                                    ? '⌘ F'
                                    : 'Ctrl F',
                                style: theme.textTheme.labelMedium!.copyWith(
                                    color: colors.onSurfaceVariant)))))
                : null,
        isDense: true,
      ),
      onChanged: ref.read(searchQueryProvider.notifier).setQuery,
    );
    final saved = devices.where((d) => demo || d.isManual).toList();
    final compactPreview = width < 360 * scale;
    final openPreview = !demo || preview == null || saved.isEmpty
        ? null
        : () {
            final page = preview(List.unmodifiable(saved));
            Navigator.push(
                context, MaterialPageRoute<void>(builder: (_) => page));
          };
    final actions = Wrap(
        alignment: WrapAlignment.center,
        spacing: 10,
        runSpacing: 6,
        children: [
          OutlinedButton.icon(
              onPressed: state.isLoading
                  ? null
                  : () => _showAdvancedScanDialog(context),
              icon: const Icon(Icons.radar_rounded, size: 19),
              label: const Text('Scan network')),
          FilledButton.icon(
              onPressed: () => _showAddDeviceDialog(context),
              icon: const Icon(Icons.add_rounded, size: 20),
              label: const Text('Add device')),
        ]);

    final toolbar = SliverPadding(
        padding: EdgeInsets.fromLTRB(gutter, wide ? 24 : 16, gutter, 14),
        sliver: SliverToBoxAdapter(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 16,
                runSpacing: 14,
                children: [
                  Wrap(
                    spacing: 12,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('Devices',
                          style: theme.textTheme.headlineMedium!.copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: -1.1)),
                      SavedViewsButton(
                        filters: (
                          scope: _view,
                          query: query,
                          profile: _profile,
                          kvm: _kvm
                        ),
                        selected: _selectedView,
                        onApply: _applyView,
                      ),
                    ],
                  ),
                  if (state.devices.isNotEmpty)
                    Wrap(spacing: 10, runSpacing: 6, children: [
                      if (saved.isNotEmpty)
                        OutlinedButton.icon(
                            onPressed: state.isLoading
                                ? null
                                : () => Navigator.push(
                                    context,
                                    MaterialPageRoute<void>(
                                        builder: (_) => GroupRefreshScreen(
                                            devices: saved))),
                            icon: const Icon(Icons.checklist_rounded, size: 19),
                            label: const Text('Check devices')),
                      if (openPreview != null && !compactPreview)
                        FilledButton.icon(
                          onPressed: openPreview,
                          icon: const Icon(Icons.tune_rounded, size: 19),
                          label: const Text('Rehearse boot'),
                        ),
                      if (!demo) actions,
                    ]),
                ]),
            if (state.devices.isNotEmpty || filtered) ...[
              SizedBox(height: wide ? 18 : 12),
              if (wide)
                Row(children: [
                  Expanded(child: filters),
                  const SizedBox(width: 16),
                  SizedBox(width: width < 1050 ? 250 : 310, child: search)
                ])
              else ...[search, const SizedBox(height: 10), filters],
            ],
            if (_byCapability && (pending > 0 || devices.isNotEmpty))
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    [
                      if (devices.isNotEmpty)
                        '${devices.length} ${devices.length == 1 ? 'match' : 'matches'}',
                      if (pending > 0)
                        'Checking $pending ${pending == 1 ? 'device' : 'devices'}…',
                    ].join(' · '),
                    style: theme.textTheme.bodySmall!
                        .copyWith(color: colors.onSurfaceVariant),
                  ),
                  TextButton(
                    onPressed: _reset,
                    child: Text(FlowText.clear.of(context)),
                  ),
                ],
              ),
            if (state.isLoading) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(
                  semanticsLabel: 'Discovering AMT devices'),
              Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                      onPressed: ref.read(devicesProvider.notifier).discardScan,
                      child: const Text('Discard scan results')))
            ],
            if (state.error != null) ...[
              const SizedBox(height: 12),
              Material(
                  color: colors.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Semantics(
                                liveRegion: true,
                                child: Text(
                                    [
                                      if (state.failedScan?.isNotEmpty == true)
                                        state.failedScan!,
                                      localized(context, state.error!),
                                      if (state.devices.isNotEmpty &&
                                          state.failedScan != null)
                                        'Showing saved results.',
                                    ].join(' '),
                                    style: TextStyle(
                                        color: colors.onErrorContainer))),
                            if (state.failedScan != null)
                              TextButton.icon(
                                  style: TextButton.styleFrom(
                                      foregroundColor: colors.onErrorContainer),
                                  onPressed: () =>
                                      _reviewScope(state.failedScan!),
                                  icon: const Icon(Icons.refresh),
                                  label: Text(FlowText.retry.of(context))),
                          ]))),
            ],
          ]),
        ));

    return CallbackShortcuts(
        bindings: {
          if (state.devices.isNotEmpty || filtered) ...{
            const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                _findDevice,
            const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
                _findDevice,
          },
        },
        child: FocusScope(
            autofocus: true,
            child: Scaffold(
              appBar: AppBar(
                toolbarHeight: wide ? 76 : (36 * scale).clamp(64.0, 144.0),
                flexibleSpace: width >= 560 ? const CircuitBoard() : null,
                titleSpacing: gutter,
                title: width < 310 * scale
                    ? Semantics(label: 'AMT Manager', child: const RackMark())
                    : const Row(children: [
                        RackMark(),
                        SizedBox(width: 11),
                        Flexible(
                            child: Text('AMT Manager',
                                maxLines: 1, overflow: TextOverflow.ellipsis)),
                      ]),
                actions: [
                  if (demo)
                    Padding(
                      padding: EdgeInsets.only(right: gutter),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        if (openPreview != null && compactPreview)
                          IconButton(
                              tooltip: 'Rehearse boot',
                              onPressed: openPreview,
                              icon: const Icon(Icons.tune_rounded)),
                        if (width > 360 * scale) ...[
                          const Icon(Icons.cloud_off_outlined, size: 18),
                          const SizedBox(width: 8),
                        ],
                        const OfflineLabel(),
                      ]),
                    )
                  else ...[
                    IconButton(
                        tooltip: 'Refresh',
                        icon: const Icon(Icons.refresh_rounded),
                        onPressed: state.isLoading
                            ? null
                            : () => _showAdvancedScanDialog(context)),
                    IconButton(
                        tooltip: 'Settings',
                        icon: const Icon(Icons.settings_outlined),
                        onPressed: () =>
                            Navigator.pushNamed(context, '/settings')),
                    SizedBox(width: gutter - 8),
                  ],
                ],
              ),
              body: SafeArea(
                  top: false,
                  child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1220),
                        child: CustomScrollView(
                          controller: _scroll,
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          slivers: [
                            toolbar,
                            if (devices.isNotEmpty)
                              _inventory(devices,
                                  wide: wide, reorder: reorder, gutter: gutter)
                            else if (!filtered)
                              SliverFillRemaining(
                                  hasScrollBody: false,
                                  child: EmptyState(
                                      illustration: const LabIllustration(),
                                      action: demo
                                          ? null
                                          : Wrap(
                                              alignment: WrapAlignment.center,
                                              children: [actions]),
                                      title: state.isLoading
                                          ? 'Looking for devices'
                                          : state.failedScan != null
                                              ? 'Scan incomplete'
                                              : FlowText.empty.of(context),
                                      subtitle: state.isLoading
                                          ? 'Waiting for the reviewed scan to finish.'
                                          : 'Scan your management network or add a device by hostname or IP address.'))
                            else if (pending == 0)
                              SliverToBoxAdapter(
                                  child: EmptyState(
                                      illustration: Icon(
                                          Icons.search_off_rounded,
                                          size: 44,
                                          color: colors.primary),
                                      title: FlowText.noMatches.of(context),
                                      subtitle:
                                          'Try a different search or filter.',
                                      action: TextButton(
                                          onPressed: _reset,
                                          child: Text(
                                              FlowText.clear.of(context))))),
                          ],
                        ),
                      ))),
            )));
  }

  Widget _inventory(List<AmtDevice> devices,
      {required bool wide, required bool reorder, required double gutter}) {
    final colors = Theme.of(context).colorScheme;
    return SliverPadding(
        padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 32),
        sliver: DecoratedSliver(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              color: colors.surface,
              boxShadow: [
                BoxShadow(
                    color: colors.shadow.withValues(alpha: 0.05),
                    blurRadius: 18,
                    offset: const Offset(0, 5))
              ],
            ),
            sliver: SliverMainAxisGroup(slivers: [
              if (wide)
                const SliverToBoxAdapter(
                    child: ClipRRect(
                        borderRadius:
                            BorderRadius.vertical(top: Radius.circular(16)),
                        child: DeviceTableHeader())),
              SliverReorderableList(
                itemCount: devices.length,
                onReorderItem: (from, to) {
                  if (reorder) {
                    ref.read(devicesProvider.notifier).reorderDevice(from, to);
                  }
                },
                itemBuilder: (context, index) {
                  final device = devices[index];
                  return ClipRRect(
                    key: ValueKey(device.id),
                    borderRadius: BorderRadius.vertical(
                        top: !wide && index == 0
                            ? const Radius.circular(16)
                            : Radius.zero,
                        bottom: index == devices.length - 1
                            ? const Radius.circular(16)
                            : Radius.zero),
                    child: DeviceCard(
                        device: device,
                        wide: wide,
                        dragIndex: reorder ? index : null),
                  );
                },
              ),
            ])));
  }

  Future<void> _reviewScope(String range) async {
    final direct = DiscoveryService.direct;
    String? relay;
    try {
      if (!direct) relay = await ref.read(storageProvider).getRelayServerUrl();
    } catch (_) {
      relay = null;
    }
    if (!mounted) return;
    final endpoint = Uri.tryParse(relay ?? '');
    final configured = direct ||
        (endpoint != null &&
            endpoint.scheme == 'https' &&
            endpoint.host.isNotEmpty);
    final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: const Text('Review network scope'),
                scrollable: true,
                content: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                          direct
                              ? 'From this device'
                              : configured
                                  ? 'From relay ${endpoint!.host}:${endpoint.port}'
                                  : 'Configure an HTTPS relay in Settings first.',
                          style: Theme.of(ctx).textTheme.titleMedium),
                      const SizedBox(height: 12),
                      Text(range.isEmpty
                          ? 'Automatic local subnet and local multicast'
                          : range),
                      if (!direct)
                        const Text(
                            'Use a current relay. Older versions may also send local multicast. The relay returns its full inventory.'),
                      const SizedBox(height: 12),
                      const Text(
                          'Only scan networks you administer. Discarding results keeps the current list. Requests already sent may finish.'),
                    ]),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed:
                          configured ? () => Navigator.pop(ctx, true) : null,
                      child: const Text('Start scan')),
                ]));
    if (mounted && proceed == true) {
      await ref
          .read(devicesProvider.notifier)
          .refresh(range: range.isEmpty ? null : range, relay: relay);
    }
  }

  void _showAdvancedScanDialog(BuildContext context) {
    final rangeController = TextEditingController();
    String? errorText;

    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          Future<void> scan({required bool local}) async {
            final range = local ? '' : rangeController.text.trim();
            if (!local) {
              final validation = DiscoveryService.validateScanRange(range);
              if (validation != null) {
                setDialogState(() => errorText = validation);
                return;
              }
            }
            Navigator.pop(ctx);
            await _reviewScope(range);
          }

          return AlertDialog(
            title: const Text('Scan network'),
            scrollable: true,
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Scan a specific network, subnet, IP address, or IP range.',
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: rangeController,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: 'Network or subnet',
                      hintText: '192.168.1.0/24',
                      helperText:
                          'Examples: 192.168.1.0/24, 192.168.1.50, or 192.168.1.1-192.168.1.254',
                      helperMaxLines: 3,
                    ),
                    onSubmitted: (_) => scan(local: false),
                  ),
                  if (errorText != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      errorText!,
                      style: TextStyle(
                        color: Theme.of(ctx).colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => scan(local: true),
                child: const Text('Scan local network'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => scan(local: false),
                child: const Text('Scan'),
              ),
            ],
          );
        },
      ),
    );
  }

  /// Dialog for manually adding a device by IP address or hostname,
  /// mirroring MeshCommander's "Add Computer" flow.
  /// Ask the operator whether to update an existing device that shares the
  /// same stable id as the host being added. Returns `true` to proceed with
  /// the update, `false` to cancel.
  Future<bool> _confirmUpdateExistingDevice(BuildContext context) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Device already exists'),
        content: const Text(
          'A device with this address is already in your list. '
          'Do you want to update it with the new details?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Update'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  void _showAddDeviceDialog(BuildContext context) {
    final hostController = TextEditingController();
    final nameController = TextEditingController();
    final portController = TextEditingController(text: '16993');
    final usernameController = TextEditingController(text: 'admin');
    final passwordController = TextEditingController();
    bool useTls = true;
    bool showPassword = false;
    String? errorText;
    bool connecting = false;
    bool saving = false;
    // Incremented whenever the user cancels an in-flight connection so any
    // still-running submit() can detect that its result is stale.
    int cancelToken = 0;
    void Function(void Function())? updateDialog;
    BuildContext? addDialogCtx;

    // Clears the captured dialog references when a dialog is dismissed so
    // a stale StatefulBuilder can never receive setState calls.
    void clearDialogRefs() {
      updateDialog = null;
      addDialogCtx = null;
    }

    Future<void> submit() async {
      if (connecting) return; // Prevent duplicate submissions.
      final tokenAtStart = cancelToken;
      // True once the user has cancelled this submission's connection work.
      bool isCancelled() => cancelToken != tokenAtStart;
      // Applies dialog state only while this submission is still active and
      // its dialog is still mounted; a dismissed or replaced dialog must not
      // receive setState calls.
      void dialogState(void Function() fn) {
        if (isCancelled()) return;
        final ctx = addDialogCtx;
        if (ctx == null || !ctx.mounted) return;
        updateDialog?.call(fn);
      }

      final port = int.tryParse(portController.text.trim());
      if (port == null || port < 1 || port > 65535) {
        dialogState(() => errorText = 'Port must be between 1 and 65535');
        return;
      }
      final validationError =
          ManualDeviceService.validateHost(hostController.text);
      if (validationError != null) {
        dialogState(() => errorText = validationError);
        return;
      }
      final username = usernameController.text.trim();
      final password = passwordController.text;
      if (username.isEmpty) {
        dialogState(() => errorText = 'Enter a username');
        return;
      }
      if (password.isEmpty) {
        dialogState(() => errorText = 'Enter a password');
        return;
      }
      dialogState(() => errorText = null);
      try {
        final host = hostController.text.trim();
        final deviceId = ManualDeviceService.stableDeviceId(host);
        final temporaryDevice = AmtDevice(
          id: deviceId,
          name: nameController.text.trim().isEmpty
              ? host
              : nameController.text.trim(),
          ipAddress: host,
          httpPort: useTls ? 16992 : port,
          httpsPort: useTls ? port : 16993,
          useTls: useTls,
          tags: const ['manual'],
          isManual: true,
          lastSeen: DateTime.now(),
        );

        // If a device with the same stable id already exists (e.g. it was
        // discovered by a scan or added earlier), ask before overwriting.
        final existingDevice = ref
            .read(devicesProvider)
            .devices
            .where((d) => d.id == deviceId)
            .firstOrNull;
        if (existingDevice != null) {
          final update = await _confirmUpdateExistingDevice(context);
          if (!context.mounted || isCancelled()) return;
          if (!update) return;
        }
        dialogState(() => connecting = true);
        // Validate credentials first; the stored device is only updated or
        // added after a successful connection below.
        await AmtService().validateCredentials(
          temporaryDevice,
          username,
          password,
        );

        final storage = StorageService();

        if (isCancelled() || !context.mounted) return;

        // Keep the dialog open while connecting so the user sees progress,
        // cannot resubmit, and can cancel the pending connection.
        dialogState(() => errorText = null);
        bool connected = false;
        try {
          // Pass the typed credentials through so the connection test does
          // not depend on stored credentials, which do not exist yet for a
          // first-time add.
          connected = await ref.read(devicesProvider.notifier).connectToDevice(
                temporaryDevice,
                overrideUsername: username,
                overridePassword: password,
              );
        } on CertificatePinRequiredException catch (pinError) {
          if (isCancelled() || !context.mounted) return;
          // The device needs its certificate confirmed before it can be
          // used. Show the certificate dialog directly, which also
          // re-attempts the connection once the pin is stored.
          final confirmed = await _promptCertificatePin(context, pinError);
          if (isCancelled() || !context.mounted) return;
          if (confirmed) {
            connected =
                await ref.read(devicesProvider.notifier).connectToDevice(
                      temporaryDevice,
                      overrideUsername: username,
                      overridePassword: password,
                    );
          }
        }
        // If the user cancelled while the connection was in flight, leave
        // the dialog up so they can adjust and retry; just drop this result.
        if (isCancelled()) return;
        if (!context.mounted) return;
        if (!connected) {
          dialogState(() => connecting = false);
          final error = ref.read(devicesProvider).error ?? 'Connection failed';
          _showFullError(context, 'Device connection failed', error);
          return;
        }

        // After verification the write cannot be cancelled partway through.
        dialogState(() => saving = true);
        final AmtDevice device;
        if (existingDevice != null) {
          // Update the existing entry in place so its position and any
          // stored pin are preserved.
          device = await ref.read(devicesProvider.notifier).updateDevice(
                temporaryDevice.copyWith(id: existingDevice.id),
              );
        } else {
          device = await ref.read(devicesProvider.notifier).addManualDevice(
                host: host,
                name: nameController.text,
                httpsPort: port,
                useTls: useTls,
              );
        }
        final now = DateTime.now();
        try {
          await storage.saveCredential(AmtCredential(
            deviceId: device.id,
            username: username,
            passwordEncrypted: password,
            createdAt: now,
            updatedAt: now,
          ));
        } catch (e) {
          dialogState(() {
            connecting = false;
            saving = false;
          });
          if (!isCancelled() && context.mounted) {
            _showFullError(context, 'Credential storage failed', e);
          }
          return;
        }

        try {
          final relayUrl = await storage.getRelayServerUrl();
          if (relayUrl != null) {
            final client = await RelayTrust.instance.clientFor(relayUrl);
            await client
                .post(
                  Uri.parse('$relayUrl/api/credentials'),
                  headers: await storage.relayHeaders(),
                  body: jsonEncode({
                    'host': device.ipAddress,
                    'port': device.managementPort,
                    'username': username,
                    'password': password,
                    'useTls': device.useTls,
                  }),
                )
                .timeout(const Duration(seconds: 10));
          }
        } catch (_) {
          // Local credentials are still usable for direct desktop connections.
        }

        if (isCancelled() || !context.mounted) return;
        // Publish the online record once the profile check can use saved access.
        ref.read(devicesProvider.notifier).markOnline(device.id);
        Navigator.pop(context);
        _reset();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(existingDevice != null
                ? 'Updated and connected to ${hostController.text.trim()}'
                : 'Added and connected to ${hostController.text.trim()}'),
          ),
        );
      } catch (e) {
        dialogState(() {
          connecting = false;
          saving = false;
          errorText = 'Could not add device';
        });
        if (!isCancelled() && context.mounted) {
          _showFullError(context, 'Could not add device', e);
        }
      }
    }

    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          updateDialog = setDialogState;
          addDialogCtx = ctx;
          return PopScope(
            canPop: !connecting,
            child: _buildAddDeviceDialog(
              ctx,
              hostController: hostController,
              nameController: nameController,
              portController: portController,
              usernameController: usernameController,
              passwordController: passwordController,
              useTls: useTls,
              showPassword: showPassword,
              errorText: errorText,
              connecting: connecting,
              onSubmit: submit,
              onCancel: saving
                  ? null
                  : () {
                      if (connecting) {
                        // Cancel the in-flight connection but keep the dialog up
                        // so the user can adjust and retry.
                        cancelToken++;
                        connecting = false;
                        setDialogState(
                            () => errorText = 'Connection cancelled');
                      } else {
                        clearDialogRefs();
                        Navigator.pop(ctx);
                      }
                    },
              onToggleShowPassword: () =>
                  setDialogState(() => showPassword = !showPassword),
              onTlsChanged: (value) {
                setDialogState(() {
                  useTls = value;
                  portController.text = value ? '16993' : '16992';
                });
              },
            ),
          );
        },
      ),
    ).whenComplete(clearDialogRefs);
  }

  /// Builds the manual connection form.
  Widget _buildAddDeviceDialog(
    BuildContext ctx, {
    required TextEditingController hostController,
    required TextEditingController nameController,
    required TextEditingController portController,
    required TextEditingController usernameController,
    required TextEditingController passwordController,
    required bool useTls,
    required bool showPassword,
    required String? errorText,
    required bool connecting,
    required VoidCallback onSubmit,
    required VoidCallback? onCancel,
    required VoidCallback onToggleShowPassword,
    required ValueChanged<bool> onTlsChanged,
  }) {
    return AlertDialog(
      title: const Text('Add device'),
      content: SizedBox(
        width: 420,
        height: 440,
        child: SingleChildScrollView(
          child: AbsorbPointer(
              absorbing: connecting,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: hostController,
                    decoration: const InputDecoration(
                      labelText: 'IP address or hostname',
                      hintText: '192.168.1.100',
                    ),
                    autofocus: true,
                    onSubmitted: (_) => onSubmit(),
                  ),
                  if (errorText != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      constraints: const BoxConstraints(maxHeight: 160),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Theme.of(ctx).colorScheme.errorContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: SingleChildScrollView(
                        child: SelectableText(
                          errorText,
                          style: TextStyle(
                            color: Theme.of(ctx).colorScheme.onErrorContainer,
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  TextField(
                    controller: nameController,
                    decoration: const InputDecoration(
                      labelText: 'Name (optional)',
                      hintText: 'Defaults to the IP address',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: portController,
                    decoration: const InputDecoration(
                      labelText: 'AMT port',
                      helperText: 'TLS: 16993, HTTP: 16992',
                    ),
                    keyboardType: TextInputType.number,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('TLS'),
                    subtitle:
                        Text(useTls ? 'Use HTTPS' : 'HTTP is unencrypted'),
                    value: useTls,
                    onChanged: onTlsChanged,
                  ),
                  const Divider(),
                  TextField(
                    controller: usernameController,
                    decoration: const InputDecoration(
                      labelText: 'Username',
                      hintText: 'admin',
                    ),
                    onSubmitted: (_) => onSubmit(),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: passwordController,
                    obscureText: !showPassword,
                    decoration: InputDecoration(
                      labelText: 'Password',
                      suffixIcon: IconButton(
                        icon: Icon(showPassword
                            ? Icons.visibility_off
                            : Icons.visibility),
                        tooltip:
                            showPassword ? 'Hide password' : 'Show password',
                        onPressed: onToggleShowPassword,
                      ),
                    ),
                    onSubmitted: (_) => onSubmit(),
                  ),
                ],
              )),
        ),
      ),
      actions: [
        if (connecting)
          const SizedBox.square(
              dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
        TextButton(
          onPressed: onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: connecting ? null : onSubmit,
          child: Text(onCancel == null
              ? 'Saving…'
              : connecting
                  ? 'Connecting…'
                  : 'Connect'),
        ),
      ],
    );
  }
}
