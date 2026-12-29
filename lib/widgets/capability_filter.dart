import 'package:material_ui/material_ui.dart';

import 'flow_text.dart';

/// A single-choice menu. Null removes just this filter.
class CapabilityFilter<T extends Enum> extends StatelessWidget {
  const CapabilityFilter({
    super.key,
    required this.title,
    required this.tooltip,
    required this.anyLabel,
    required this.options,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String title, tooltip, anyLabel;
  final List<T> options;
  final String Function(T) label;
  final T? value;
  final ValueChanged<T?> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final current = value;
    return MenuAnchor(
      alignmentOffset: const Offset(0, 4),
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(colors.surface),
        side: WidgetStatePropertyAll(BorderSide(color: colors.outlineVariant)),
        shadowColor:
            WidgetStatePropertyAll(colors.shadow.withValues(alpha: 0.22)),
        shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
      ),
      menuChildren: [
        for (final option in <T?>[null, ...options])
          MenuItemButton(
            onPressed: () => onChanged(option),
            leadingIcon: SizedBox.square(
              dimension: 18,
              child: option == current
                  ? Icon(Icons.check_rounded, size: 18, color: colors.primary)
                  : null,
            ),
            child: Semantics(
              selected: option == current,
              child: Text(localized(
                  context, option == null ? anyLabel : label(option))),
            ),
          ),
      ],
      builder: (context, controller, child) => Tooltip(
        message: localized(context, tooltip),
        child: OutlinedButton(
          onPressed: () =>
              controller.isOpen ? controller.close() : controller.open(),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(48, 40),
            padding: const EdgeInsetsDirectional.only(start: 13, end: 9),
            foregroundColor:
                current == null ? colors.onSurfaceVariant : colors.primary,
            side: BorderSide(
                color:
                    current == null ? colors.outlineVariant : colors.primary),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(
                child: Text(localized(
                    context, current == null ? title : label(current)))),
            const SizedBox(width: 6),
            const Icon(Icons.expand_more_rounded, size: 18),
          ]),
        ),
      ),
    );
  }
}
