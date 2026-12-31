# Remote consoles

Coordinate access with the person using the machine. Check that the device supports the selected feature, that redirection is configured and that its TLS certificate is verified. The direct and relay paths use the Rust core for redirection on port 16995.

## Why a control is disabled

The device list checks up to three controllers at a time as rows load. It uses saved access for read-only requests, either directly or through the trusted relay. Scrolling and filtering reuse the results. A [profile or KVM filter](homelab.md#find-it-again) also checks devices beyond the visible rows that match your search and selected view. After a firmware change, open the device and choose **Refresh capabilities** to update both views. The app never enables a service for you.

| Device reports | What to expect |
| --- | --- |
| **Standard Manageability** | Remote KVM is unavailable. The app checks serial and virtual media separately. |
| **Intel AMT** | KVM can still be disabled in firmware or in the redirection settings. |
| **Profile unknown** | Check your credentials and certificate trust. If the controller omits its profile, the app still uses any service states it can read. |

An unreadable setting leaves the control available to try. A disabled redirection listener blocks KVM, Terminal and IDER. The profile alone never disables power. The [offline demo](demo.md) includes examples of each profile.

![Beacon reports Standard Manageability and explains why KVM is unavailable](images/standard.png)

The check uses Intel’s [registered profile and subsystem identifiers](https://software.intel.com/sites/manageability/AMT_Implementation_and_Reference_Guide/WordDocuments/supportforotherintelplatforms.htm), [KVM settings](https://software.intel.com/sites/manageability/AMT_Implementation_and_Reference_Guide/WordDocuments/managingthekvmfeature.htm), [redirection listener](https://software.intel.com/sites/manageability/AMT_Implementation_and_Reference_Guide/WordDocuments/changethelistenerenabledsetting.htm) and [serial and media states](https://software.intel.com/sites/manageability/AMT_Implementation_and_Reference_Guide/HTMLDocuments/WS-Management_Class_Reference/AMT_RedirectionService.htm).

## Request local consent

Choose **KVM → Start KVM**. If the device requires consent, make sure the person at the computer agrees to share the screen. Use HTTPS with a verified device certificate. If you use a relay, update it too. The app needs the relay to confirm that its connection to the device uses TLS before it sends a code.

1. Check the device name and address. Choose **Request code**. If a code is already on screen, the app skips this step.
2. Ask the person at the computer for the six digits on their display. Include any leading zeros. Enter the code and choose **Connect**.
3. If the device rejects the code, check the digits before trying again. If the prompt expires, return to KVM and start a new request.

**Cancel** leaves the viewer disconnected. The app tries to dismiss a pending request that it started. If the connection fails, the device can keep the prompt on screen until it expires. The app does not save the code or change the device’s [consent policy](https://software.intel.com/sites/manageability/AMT_Implementation_and_Reference_Guide/HTMLDocuments/WS-Management_Class_Reference/IPS_OptInService.htm). A reconnect can reuse consent while the device still reports it as valid.

[One AMT 16 test](https://github.com/nlistgarten/amt_manager/issues/9#issuecomment-8261807660) confirmed direct video after the tester submitted a code outside the app. The in-app prompt still needs a physical test. You can [try it offline](demo.md#try-a-consent-code).

## Keyboard, video and mouse

Open **KVM → Start KVM**. Sessions begin in **View only** with local input forwarding off. The direct client can send a synthetic Ctrl press and release to wake video. Treat even an initial connection as potentially visible on the host.

- Enable **Mouse** and **Keyboard** separately once video appears. Click the display to focus. Switching away releases held input and restores view-only mode.
- **Fullscreen** fills the app window. Escape, Back or the exit icon restores the controls.
- **Reconnect** closes the session and requests a new one for the same target. **Stop** ends it and leaves the viewer open. A [power action](power.md) may interrupt video.

Update the relay and app together. Both use the Rust RFB client to negotiate video with the device. The relay sends full desktop images to Flutter, so phones can show video without a native decoder. Full images can use substantial bandwidth. The relay keeps only the latest pending frame for slow viewers. A relay connection never sends a synthetic wake key. For input practice, use the [offline desktop](demo.md).

## Serial and virtual media

**Serial over LAN** opens a terminal. The device controls the baud rate. After a disconnect, reconnect and inspect the prompt before typing. Previous input is not replayed.

**IDE redirection (IDER)** requests ISO attach or detach, preferring the relay when configured. Confirm that the image path is available on the system handling the request. Check the actual mount on the host before relying on it.

Video, input, serial and media behavior still need hardware testing. Screen sharing and file transfer remain on the [KVM roadmap](https://github.com/nlistgarten/amt_manager/issues/9).
