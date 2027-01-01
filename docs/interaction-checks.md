# Reviewing the management flows

Run `flutter test test/recovery_test.dart test/kvm_screen_test.dart`. The
fixtures include 5,000 hosts, timeouts, failed validation and a simulated
console. They send no management traffic. The accessibility test navigates
using labels and actions on Flutter's semantics tree, independently of taps
at screen coordinates.

## Manual accessibility pass

Run `flutter run -t lib/demo.dart` for the inventory and viewer. Use a test
profile and an isolated relay fixture for the live-only dialogs. Cancel
before submitting any real operation.

- Use Tab, Shift-Tab and Enter to search, filter, open a host and return.
  Check that the focus indicator remains visible in both themes. Verify
  the name and address still identify the same machine after a refresh.
- Open credentials, reveal and conceal a sample password, then cancel. Check
  that Escape returns focus to the opener. Confirm power and removal name
  the target, default to cancellation and allow backing out without a write.
- Start KVM in view-only mode, leave fullscreen and reconnect. Check keyboard
  capture releases on focus loss. In serial, confirm reconnect follows a
  dropped connection without resending earlier input.
- Repeat using VoiceOver or TalkBack. Listen for the host, endpoint, trust
  state, action names, pending state and recovery messages. Confirm passwords
  stay masked and reading order follows the layout. Record OS, screen reader,
  theme, text size and any blockers in the review.
- At 340 logical pixels and 180% text size, check wrapping, scrolling and
  reachability of actions. Review contrast of suggestions, errors and focus
  highlights by eye alongside Flutter's contrast and tap-label guidelines.

## Copy and translation

Keep management labels as named entries in `lib/widgets/flow_text.dart` and
safe failure messages in `lib/services/recovery.dart`. Extract complete
messages as each flow changes. Keep device names, addresses, passwords,
protocol constants and server diagnostics outside translation. For new
languages, export the stable entry names as ARB keys, give dynamic values
typed placeholders, and review the generated translations with a fluent
speaker before enabling that locale. Review destructive action verbs and
their consequences together.

The English expansion locale `en-XA` marks and lengthens the extracted
strings. The phone test selects it for inventory, credentials, power and
KVM. Check a new locale on these surfaces and add a regression test for any
clipping before adding further translations.

## Desktop tabs

In the offline demo, follow the [two-device walkthrough](demo.md). Use the tab shortcuts with the KVM keyboard enabled. Make sure that a power confirmation stays on the named device. Cancel a request to close a connected tab, then close it and check the other tab.

Run the interaction tests and refresh the [desktop tabs screenshot](console.md#desktop-tabs) from the repository root.

```sh
flutter test --no-pub test/desktop_tabs_test.dart test/kvm_relay_test.dart
flutter test --no-pub --update-goldens tool/visual/desktop_tabs_test.dart
```

Run the second command without `--update-goldens` on the same host to compare a new render with the saved image.
