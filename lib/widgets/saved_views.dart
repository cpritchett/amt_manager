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
  bool _failed = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (!ref.read(demoModeProvider)) _load();
  }

  Future<void> _load() async {
    setState(() => _busy = true);
    try {
      final raw = await ref.read(storageProvider).getConfig(_key);
      _views = decodeViews(raw);
      _failed = false;
    } catch (_) {
      // Don't overwrite stored views if we couldn't read them.
      _failed = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _commit(SavedViews next, String? selected) async {
    setState(() => _busy = true);
    try {
      if (!ref.read(demoModeProvider)) {
        await ref.read(storageProvider).setConfig(_key, encodeViews(next));
      }
      if (!mounted) return;
      _views = next;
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
    }, name);
  }

  Future<void> _delete(String name) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Delete saved view?'),
        content: Text(
            '“$name” will be removed. Your devices and current filters will stay as they are.'),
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
    await _commit({..._views}..remove(name), null);
  }

  @override
  Widget build(BuildContext context) {
    final selected = widget.selected;
    final hasViews = _views.isNotEmpty;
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
        if (selected != null) ...[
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
