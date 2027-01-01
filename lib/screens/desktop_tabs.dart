import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../models/device.dart';
import '../models/tab_session.dart';
import '../providers/device_provider.dart';
import '../utils/theme.dart';
import 'device_detail_screen.dart';
import 'device_list_screen.dart';

class _DeviceTab {
  _DeviceTab(this.device);
  AmtDevice device;
  final session = TabSession();
  final label = GlobalKey();
}

class DesktopTabs extends ConsumerStatefulWidget {
  const DesktopTabs({super.key, required this.route});
  final Route<dynamic> Function(RouteSettings, AmtDevice, TabSession) route;

  @override
  ConsumerState<DesktopTabs> createState() => _DesktopTabsState();
}

class _DesktopTabsState extends ConsumerState<DesktopTabs> {
  final _tabs = <_DeviceTab>[];
  _DeviceTab? _selected; // null is the pinned inventory.

  @override
  void initState() {
    super.initState();
    // Reserve local shortcuts before the remote keyboard or xterm sees them.
    FocusManager.instance.addEarlyKeyEventHandler(_shortcut);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_shortcut);
    super.dispose();
  }

  KeyEventResult _shortcut(KeyEvent event) {
    if (_tabs.isEmpty || ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    final cycle =
        keys.isControlPressed && event.logicalKey == LogicalKeyboardKey.tab;
    final close = event.logicalKey == LogicalKeyboardKey.keyW &&
        (keys.isControlPressed ||
            (Theme.of(context).platform == TargetPlatform.macOS &&
                keys.isMetaPressed));
    if (keys.isAltPressed || (!cycle && (!close || keys.isShiftPressed))) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) {
      if (cycle) {
        final order = [null, ..._tabs];
        final delta = keys.isShiftPressed ? -1 : 1;
        _select(order[(order.indexOf(_selected) + delta) % order.length]);
      } else if (_selected case final tab?) {
        _close(tab);
      }
    }
    return KeyEventResult.handled;
  }

  void _select(_DeviceTab? tab) {
    if (tab == _selected) return;
    _selected?.session.hide();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _selected = tab;
      tab?.session.active = true;
    });
    _revealSelected();
  }

  void _revealSelected() {
    final tab = _selected;
    if (tab != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final label = tab.label.currentContext;
        if (label != null && tab == _selected) {
          Scrollable.ensureVisible(label, alignment: .5);
        }
      });
    }
  }

  void _open(AmtDevice device) {
    final existing = _tabs.where((t) => t.device.id == device.id).firstOrNull;
    final tab = existing ?? _DeviceTab(device);
    if (existing == null) _tabs.add(tab);
    _select(tab);
  }

  Future<void> _pick() async {
    _selected?.session.releaseInput?.call();
    final devices = ref.read(devicesProvider).devices;
    final selected = await showDialog<AmtDevice>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Open device'),
        children: [
          if (devices.isEmpty)
            const Padding(
                padding: EdgeInsets.all(24), child: Text('No saved devices.')),
          for (final d in devices)
            ListTile(
              leading: const Icon(Icons.dns_outlined),
              title: Text(d.name),
              subtitle: Text('${d.ipAddress}:${d.managementPort}'),
              onTap: () => Navigator.pop(ctx, d),
            ),
        ],
      ),
    );
    if (mounted && selected != null) _open(selected);
  }

  Future<void> _close(_DeviceTab tab) async {
    if (tab.session.value.needsConfirmation) {
      _selected?.session.releaseInput?.call();
      final d = tab.device;
      final close = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text('Disconnect ${d.name}?'),
          content: Text(
              'Closing this tab ends the session with ${d.ipAddress}:${d.managementPort}.'),
          actions: [
            TextButton(
                autofocus: true,
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Disconnect and close')),
          ],
        ),
      );
      if (!mounted || close != true || !_tabs.contains(tab)) return;
    }
    if (tab == _selected) {
      final index = _tabs.indexOf(tab);
      _select(index > 0 ? _tabs[index - 1] : _tabs.elementAtOrNull(1));
    }
    setState(() => _tabs.remove(tab));
  }

  Widget _page(_DeviceTab? tab, Widget child) {
    final active = _selected == tab;
    return Offstage(
      key: ObjectKey(tab),
      offstage: !active,
      child: ExcludeFocus(
        excluding: !active,
        child:
            TickerMode(enabled: active, child: ScaffoldMessenger(child: child)),
      ),
    );
  }

  Widget _navigator(_DeviceTab tab) => Navigator(
        onGenerateRoute: (settings) {
          if (settings.name == '/') {
            return MaterialPageRoute<void>(
              builder: (_) => DeviceDetailScreen(
                device: tab.device,
                session: tab.session,
                onUpdated: (d) => setState(() => tab.device = d),
                onRemoved: () => _close(tab),
              ),
            );
          }
          final route = widget.route(settings, tab.device, tab.session);
          route.popped.then((_) {
            if (mounted && _tabs.contains(tab)) {
              tab.session.value = SessionStatus.idle;
            }
          });
          return route;
        },
      );

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      if (_tabs.isNotEmpty)
        Material(
          color: AppTheme.navy,
          child: SafeArea(
              bottom: false,
              child: Row(children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Semantics(
                      selected: _selected == null,
                      child: TextButton.icon(
                        onPressed: () => _select(null),
                        style: TextButton.styleFrom(
                            foregroundColor: _selected == null
                                ? AppTheme.mint
                                : Colors.white),
                        icon: const Icon(Icons.dns_outlined, size: 19),
                        label: const Text('Devices'),
                      )),
                ),
                Expanded(
                  child: NotificationListener<ScrollMetricsNotification>(
                      onNotification: (_) {
                        _revealSelected();
                        return false;
                      },
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                            children: [for (final tab in _tabs) _label(tab)]),
                      )),
                ),
                IconButton(
                    tooltip: 'Open device',
                    onPressed: _pick,
                    color: Colors.white,
                    icon: const Icon(Icons.add)),
                const SizedBox(width: 6),
              ])),
        ),
      Expanded(
          child: Stack(fit: StackFit.expand, children: [
        _page(null, DeviceListScreen(onOpen: _open)),
        for (final tab in _tabs) _page(tab, _navigator(tab)),
      ])),
    ]);
  }

  Widget _label(_DeviceTab tab) {
    final d = tab.device;
    final selected = tab == _selected;
    final address = '${d.ipAddress}:${d.managementPort}';
    final duplicate =
        _tabs.any((other) => other != tab && other.device.name == d.name);
    return ValueListenableBuilder(
      key: tab.label,
      valueListenable: tab.session,
      builder: (context, status, _) {
        final subtitle = status == SessionStatus.idle ? address : status.label;
        final title = duplicate && status != SessionStatus.idle
            ? '${d.name} · $address'
            : d.name;
        return Container(
          margin: const EdgeInsets.fromLTRB(2, 6, 2, 4),
          width: duplicate ? 290 : 222,
          child: Material(
            borderRadius: BorderRadius.circular(10),
            color: selected
                ? Colors.white.withValues(alpha: .14)
                : Colors.transparent,
            child: Row(children: [
              Expanded(
                  child: Semantics(
                selected: selected,
                button: true,
                child: Tooltip(
                  message: '${d.name} · $address',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => _select(tab),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 7, 0, 7),
                      child: Row(children: [
                        Icon(
                            status == SessionStatus.lost
                                ? Icons.link_off
                                : Icons.desktop_windows_outlined,
                            color: selected ? AppTheme.mint : AppTheme.ice,
                            size: 18),
                        const SizedBox(width: 10),
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                              Text(title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14)),
                              Text(subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: status == SessionStatus.lost
                                          ? const Color(0xffffcf86)
                                          : status.needsConfirmation
                                              ? AppTheme.mint
                                              : AppTheme.ice)),
                            ])),
                      ]),
                    ),
                  ),
                ),
              )),
              IconButton(
                tooltip: 'Close ${d.name}${duplicate ? ' ($address)' : ''}',
                icon: const Icon(Icons.close, size: 17, color: AppTheme.ice),
                onPressed: () => _close(tab),
              ),
            ]),
          ),
        );
      },
    );
  }
}
