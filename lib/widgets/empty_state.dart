import 'package:material_ui/material_ui.dart';

class EmptyState extends StatelessWidget {
  const EmptyState(
      {super.key,
      required this.illustration,
      required this.title,
      required this.subtitle,
      this.action});
  final Widget illustration;
  final String title, subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
        child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Padding(
                padding:
                    const EdgeInsets.symmetric(vertical: 36, horizontal: 16),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  illustration,
                  const SizedBox(height: 16),
                  Text(title,
                      style: theme.textTheme.titleLarge,
                      textAlign: TextAlign.center),
                  const SizedBox(height: 8),
                  Text(subtitle,
                      style: theme.textTheme.bodyMedium!
                          .copyWith(color: theme.colorScheme.onSurfaceVariant),
                      textAlign: TextAlign.center),
                  if (action != null) ...[const SizedBox(height: 16), action!],
                ]))));
  }
}
