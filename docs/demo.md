# Try the offline demo

Use the [build guide](build.md) to prepare your machine. From the repository root, run

```sh
flutter pub get
flutter run -d macos -t lib/demo.dart
```

Substitute a configured target from `flutter devices` if needed. The demo skips discovery, saved credentials and Rust initialization. The platform build may still compile the Rust library.

Open **Atlas → KVM → Start KVM**. Enable **Keyboard** and **Mouse** and click inside the display. Use sample text because anyone watching can see what you type.

![Offline desktop with Notes, Sketch and Terminal](images/kvm.png)

On a desktop computer, try [switching tabs](console.md#desktop-tabs). Write a note on Atlas. Choose **+** and open Beacon. Scroll to **Device events** and select a severity. Return to Atlas and look for your note. Enable **Keyboard** to keep typing. When you close Atlas, Beacon keeps its event filter.

1. Write a line in **Notes**. Click **Terminal** in the dock and enter `cat notes.txt`. Try `help` or `hostname`. The built-in commands cannot access your shell or files.
2. Open **Sketch**. Choose a color with keys 1–5, drag to draw and press Backspace to undo a stroke.
3. Drag a title bar to move a window. Use Tab to switch apps and the square button to resize a window.
4. Choose **Power** to simulate a shutdown, power on or restart. Only this desktop changes.

**Reconnect** starts a fresh session in view-only mode. Reconnecting, stopping or closing the console discards the desktop. For a protocol test, run the separate [AMT simulator](simulator.md).

## Try a consent code

Choose **Nightingale → KVM → Start KVM → Request code**. Enter `042681` and choose **Connect**. The console starts in view-only mode. Try a wrong code, cancel a request or let the two-minute timer expire. Atlas still opens without a code.

![Nightingale shows the demo code above the six-digit input](images/kvm-consent.png)

On a [real device](console.md#request-local-consent), only the person at the remote computer sees the code. The app never shows a sample code for a live connection.

## Compare machine profiles

In **Devices**, choose **Profile → Intel AMT** and **KVM → KVM enabled**. You’ll see **Atlas**, **Nightingale** and **Orion**. Choose **Online** to narrow the list to Atlas and Nightingale. Switch to **KVM disabled** to find **Juniper**.

Choose **Clear filters** before trying **No KVM** to find **Beacon**, which has Standard Manageability. **KVM unknown** finds **Workshop**. These profiles are fixtures. [Learn how live capability checks work](console.md#why-a-control-is-disabled).

To read hardware and events for all six machines, clear the filters and follow the [group check walkthrough](homelab.md#check-a-group). To try a script on one machine, open [Atlas → Script preview](script-preview.md).

## Try saved views

Set **Intel AMT** and **KVM enabled**, choose **Save view** and name it **Remote consoles**. Select **Manual**, then open **Remote consoles → Save as new view** and name it **Media lab**. Use the menu to switch between three machines and just Nightingale.

Select **Remote consoles**, open its menu again and choose **Make default**. Switch to **Media lab**, then choose **Show default view**. The demo returns to the three remote consoles.

Demo views and the launch choice disappear when you close the demo. The regular app [remembers your launch view](homelab.md#choose-a-launch-view) on this device.

## Try a one-time boot change

Clear filters, then select **Boot options**. At large text sizes, use the tuning icon beside **Offline demo**. Only devices visible when you opened the page are included. Select a device name to inspect the sample network, DNS, provisioning mode and normal boot order. Checkboxes select targets separately. The demo determines which devices you can select.

1. Keep **Atlas** and **Nightingale** selected. Compare the reasons the other four machines are excluded. Try selecting just one eligible machine and check the names and addresses under **Review**. Cancel to go back without applying changes.
2. Choose **Network (PXE)**, review and choose **Apply in demo**. **Cancel remaining** stops unfinished work. Atlas confirms its change. The first request to Nightingale gets no reply. Select **Check boot settings** to learn whether the change took effect. Review the list again to retry only the changes that were cancelled or didn’t take effect.
3. Choose **Simulate restart**. The devices with confirmed changes boot from the network once. Check **Next boot** to see that they’ll use the local disk again. **Reset demo** clears this run.
4. Repeat with **BIOS setup**. This time Nightingale applied the setting before losing the reply. Checking the setting confirms the change and avoids a second attempt.

Leaving **Boot options** resets the simulated settings. The demo never contacts a real device. Actual boot options and recovery steps depend on the firmware.

## Try the recovery options

Open **Boot options → Device lab** with filters cleared. These exercises are independent of the boot plan. Each confirmation identifies the target and effect. No real credentials, keys or network addresses are requested.

![Device lab with Atlas selected and controls for network, administrators, device certificates and provisioning](images/lab.png)

- On Atlas, **Switch subnet** changes both the sample IP and DNS. The demo disconnects. Select **Reconnect** to use the new address or **Restore network settings** to go back.
- Use **Add recovery admin** and **Verify recovery login** before you disable the original admin. You can enable the account again.
- Trust a second root certificate, replace the device certificate and restore the original chain. The app keeps its saved fingerprints.
- Choose Juniper to grant simulated console consent before applying the audit policy. Compare the unavailable controls on Beacon and Orion. Real devices may have different requirements.

### Test a lost connection or denied change

On Atlas, open **Next result** and choose **Disconnect after change**. Apply the lab policy. While the outcome is unknown, the demo blocks further actions on Atlas. Choose **Check settings** to find out whether the change took effect. This check never repeats the action. Try **Disconnect before change** or **Access denied** when removing the policy. Compare the results in **Activity**.

Each selection applies to the next confirmed action on that device. Cancelling a confirmation leaves the scenario in place. Switching devices keeps their results separate.

### Try a wake alarm

Apply the lab policy, then choose **Schedule wake**. The demo uses a fixed clock. Cancel the alarm to keep the device asleep or choose **Advance to 07:00** to fire it once. Clear any pending alarm before removing the policy. Nothing runs on your computer’s clock or changes a real machine.

## Review a larger fleet

Choose **Add 24 sample devices** under **Boot options**. You can change the next boot on 17 of them. Review the selected devices, start the changes, then choose **Cancel remaining**. Check each result before retrying. The sample fleet is separate from discovery.

**Activity** shows the latest 100 demo events, including changes, lost replies,
status checks and cancellations. Choose **Copy JSON** to put the simulated report on
the clipboard. History stays in memory unless you start the offline entrypoint with

```sh
flutter run -t lib/demo.dart --dart-define=DEMO_HISTORY=true
```

That option keeps only the report in `amt-demo-history.json` under application
support. It never restores or replays commands. **Clear history** removes the
events. A damaged report is preserved and the demo falls back to session history.
