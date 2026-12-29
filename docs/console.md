# Remote consoles

Coordinate access with the person using the machine. Check that the device supports the selected feature, that redirection is configured and that its TLS certificate is verified. The direct and relay paths use the Rust core for redirection on port 16995.

## Keyboard, video and mouse

Open **KVM → Start KVM**. Sessions begin in **View only** with local input forwarding off. The direct client can send a synthetic Ctrl press and release to wake video. Treat even an initial connection as potentially visible on the host.

- Enable **Mouse** and **Keyboard** separately once video appears. Click the display to focus. Switching away releases held input and restores view-only mode.
- **Fullscreen** fills the app window. Escape, Back or the exit icon restores the controls.
- **Reconnect** closes the session and requests a new one for the same target. **Stop** ends it and leaves the viewer open. A [power action](power.md) may interrupt video.

If the relay shows statistics without a picture, check that the native H.264 decoder loaded. For input practice, use the [offline desktop](demo.md).

## Serial and virtual media

**Serial over LAN** opens a terminal. The device controls the baud rate. After a disconnect, reconnect and inspect the prompt before typing. Previous input is not replayed.

**IDE redirection (IDER)** requests ISO attach or detach, preferring the relay when configured. Confirm that the image path is available on the system handling the request. Check the actual mount on the host before relying on it.

Video, input, serial and media behavior still need hardware testing. Screen sharing and file transfer remain on the [KVM roadmap](https://github.com/nlistgarten/amt_manager/issues/9).
