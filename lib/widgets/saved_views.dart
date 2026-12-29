import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../models/inventory_view.dart';
import '../providers/device_provider.dart';
import '../providers/storage_provider.dart';

class SavedViewsButton extends ConsumerStatefulWidget {
  const SavedViewsButton({
    super.key,
    required this.filters,
    required this.selected,
    required this.onApply,
  });

  final InventoryFilters filters;
  final String? selected;
  final void Function(String? name, InventoryFilters filters) onApply;

  @override
  ConsumerState<SavedViewsButton> createState() => _SavedViewsButtonState();
}

class _SavedViewsButtonState extends ConsumerState<SavedViewsButton> {
  static const _key = 'inventory_views_v1';
  SavedViews _views = {};
  String? _defaultName;
  bool _failed = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (!ref.read(demoModeProvider)) _load(atLaunch: true);
  }

  void _openDefault() {
    final name = _defaultName;
    widget.onApply(name, _views[name] ?? allDevices);
  }

  Future<void> _load({bool atLaunch = false}) async {
    setState(() => _busy = true);
    try {
      final raw = await ref.read(storageProvider).getConfig(_key);
      if (!mounted) return;
      final saved = decodeViews(raw);
      _views = saved.views;
      _defaultName = saved.defaultName;
      _failed = false;
    } catch (_) {
      // Don't overwrite stored views if we couldn't read them.
      _failed = true;
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    // A retry or a slow read must not replace filters the user just set.
    if (atLaunch &&
        _defaultName != null &&
        widget.filters == allDevices &&
        ref.read(searchQueryProvider).isEmpty) {
      _openDefault();
    }
  }

  Future<void> _commit(SavedViews next, String? selected,
      {required String? defaultName}) async {
    setState(() => _busy = true);
    try {
      if (!ref.read(demoModeProvider)) {
        await ref
            .read(storageProvider)
            .setConfig(_key, encodeViews(next, defaultName: defaultName));
      }
      if (!mounted) return;
      _views = next;
      _defaultName = defaultName;
      // Saving, renaming and deleting never change the live filters.
      widget.onApply(selected, widget.filters);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text(
                'Could not save views. Your previous views are unchanged.')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit([String? original]) async {
    final filters = widget.filters;
    final demo = ref.read(demoModeProvider);
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _NameViewDialog(
        original: original,
        names: _views.keys,
        filters: filters,
        demo: demo,
      ),
    );
    if (!mounted || name == null) return;
    await _commit({
      for (final entry in _views.entries)
        if (entry.key == original) name: filters else entry.key: entry.value,
      if (original == null) name: filters,
    }, name,
        defaultName:
            original != null && original == _defaultName ? name : _defaultName);
  }

  Future<void> _delete(String name) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Delete saved view?'),
        content: Text(name == _defaultName
            ? '“$name” will be removed. The launch view will return to All devices. Your current filters will stay as they are.'
            : '“$name” will be removed. Your devices and current filters will stay as they are.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await _commit({..._views}..remove(name), null,
        defaultName: name == _defaultName ? null : _defaultName);
  }

  @override
  Widget build(BuildContext context) {
    final selected = widget.selected;
    final hasViews = _views.isNotEmpty;
    final isDefault = selected != null && selected == _defaultName;
    final demo = ref.watch(demoModeProvider);
    final modified = selected != null && _views[selected] != widget.filters;
    if (_failed) {
      return TextButton.icon(
        onPressed: _busy ? null : _load,
        icon: const Icon(Icons.refresh_rounded),
        label: const Text('Retry loading views'),
      );
    }
    return MenuAnchor(
      crossAxisUnconstrained: false,
      alignmentOffset: const Offset(0, 4),
      menuChildren: [
        MenuItemButton(
          leadingIcon: const Icon(Icons.devices_rounded, size: 18),
          onPressed: () => widget.onApply(null, allDevices),
          child: const Text('All devices'),
        ),
        for (final entry in _views.entries)
          MenuItemButton(
            leadingIcon: Icon(
                selected == entry.key && !modified
                    ? Icons.check_rounded
                    : Icons.bookmark_border_rounded,
                size: 18),
            trailingIcon: entry.key == _defaultName
                ? Icon(Icons.home_rounded,
                    size: 18,
                    color: Theme.of(context).colorScheme.primary,
                    semanticLabel: 'Launch default')
                : null,
            onPressed: () => widget.onApply(entry.key, entry.value),
            child: Semantics(
              selected: selected == entry.key && !modified,
              child: Text(entry.key),
            ),
          ),
        const Divider(),
        MenuItemButton(
          onPressed: _edit,
          leadingIcon: const Icon(Icons.add_rounded, size: 18),
          child: const Text('Save as new view…'),
        ),
        if (demo && _defaultName != null)
          MenuItemButton(
            onPressed: _openDefault,
            leadingIcon: const Icon(Icons.play_arrow_rounded, size: 18),
            child: const Text('Preview launch'),
          ),
        if (selected != null) ...[
          if (!modified || isDefault)
            MenuItemButton(
              onPressed: () => _commit(_views, selected,
                  defaultName: isDefault ? null : selected),
              leadingIcon: Icon(
                  isDefault ? Icons.home_rounded : Icons.home_outlined,
                  size: 18),
              child: Text(isDefault ? 'Clear default' : 'Make default'),
            ),
          MenuItemButton(
            onPressed: () => _edit(selected),
            leadingIcon: const Icon(Icons.edit_outlined, size: 18),
            child: Text(modified ? 'Update view…' : 'Rename view…'),
          ),
          MenuItemButton(
            onPressed: () => _delete(selected),
            leadingIcon: const Icon(Icons.delete_outline_rounded, size: 18),
            child: const Text('Delete view…'),
          ),
        ],
      ],
      builder: (context, controller, _) => Tooltip(
        message: !hasViews
            ? 'Save current filters'
            : modified
                ? 'Saved views · Unsaved changes'
                : 'Saved views',
        child: TextButton.icon(
          onPressed: _busy
              ? null
              : _views.isEmpty
                  ? _edit
                  : () => controller.isOpen
                      ? controller.close()
                      : controller.open(),
          icon: Icon(
              _views.isEmpty
                  ? Icons.bookmark_add_outlined
                  : selected == null
                      ? Icons.bookmarks_outlined
                      : isDefault
                          ? Icons.home_rounded
                          : Icons.bookmark_rounded,
              size: 18),
          label: Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(
                child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 180),
              child: Text(
                  selected ?? (_views.isEmpty ? 'Save view' : 'Saved views'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
            )),
            if (modified) const Text(' *'),
            if (_views.isNotEmpty)
              const Icon(Icons.expand_more_rounded, size: 18),
          ]),
        ),
      ),
    );
  }
}

class _NameViewDialog extends StatefulWidget {
  const _NameViewDialog(
      {required this.original,
      required this.names,
      required this.filters,
      required this.demo});
  final String? original;
  final Iterable<String> names;
  final InventoryFilters filters;
  final bool demo;

  @override
  State<_NameViewDialog> createState() => _NameViewDialogState();
}

class _NameViewDialogState extends State<_NameViewDialog> {
  final _form = GlobalKey<FormState>();
  late String _name = widget.original ?? '';

  void _save() {
    if (_form.currentState!.validate()) Navigator.pop(context, _name.trim());
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        scrollable: true,
        title: Text(widget.original == null ? 'Save view' : 'Edit saved view'),
        content: SizedBox(
          width: 360,
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(widget.filters.summary),
                const SizedBox(height: 20),
                TextFormField(
                  initialValue: _name,
                  autofocus: true,
                  maxLength: 48,
                  decoration: const InputDecoration(labelText: 'View name'),
                  onChanged: (value) => _name = value,
                  onFieldSubmitted: (_) => _save(),
                  validator: (value) {
                    final key = value!.trim().toLowerCase();
                    if (key.isEmpty) return 'Enter a name.';
                    if (key == 'all devices' ||
                        widget.names.any((name) =>
                            name != widget.original &&
                            name.toLowerCase() == key)) {
                      return 'This name is already in use.';
                    }
                    return null;
                  },
                ),
                Text(
                    widget.demo
                        ? 'Available until you close the demo.'
                        : 'Saved on this device, including your search text.',
                    style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(onPressed: _save, child: const Text('Save')),
        ],
      );
}
