import 'package:material_ui/material_ui.dart';

/// English source messages for the management flows. en-XA is a test locale
/// that exposes truncation without changing user-entered names or addresses.
enum FlowText {
  search('Search devices'),
  empty('No devices found'),
  noMatches('No matching devices'),
  clear('Clear filters'),
  retry('Retry scan'),
  credentials('AMT credentials'),
  username('Username'),
  password('Password'),
  checking('Checking credentials…'),
  saving('Saving…'),
  save('Save'),
  cancel('Cancel'),
  remove('Remove device'),
  power('Power controls for'),
  start('Start KVM'),
  reconnect('Reconnect'),
  retryKvm('Try again');

  const FlowText(this.english);
  final String english;

  String of(BuildContext context) => localized(context, english);
}

String localized(BuildContext context, String source) {
  if (Localizations.localeOf(context).countryCode != 'XA') return source;
  return '⟦$source · ${source.split(' ').first}⟧';
}
