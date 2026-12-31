# Relay API

Use HTTPS. `GET /health` reports status, TLS and the certificate fingerprint without credentials. Compare fingerprints against a trusted server console. All `/api/` calls require `X-Relay-Token`. Send JSON for POST bodies.

## Inventory and actions

| Method and path | Purpose |
| --- | --- |
| `POST /api/discover` | Request discovery on the managed network |
| `GET /api/devices` | Read the `devices` array |
| `POST /api/devices` | Register a device with host, port, TLS settings and credentials |
| `DELETE /api/devices?deviceId=<id>` | Remove the device and stored credentials |
| `POST /api/credentials/validate` | Check credentials without saving |
| `POST /api/credentials` | Update credentials |
| `POST /api/power` | Submit a [journaled request](power.md) or read state |
| `POST /api/wsman/proxy` | Send an `action` in `Action@ResourceUri` form and an XML `body` for other WS-MAN operations |
| `POST /api/ider/start` and `POST /api/ider/stop` | Attach and detach virtual media |

For a read-only power check, replace both sample identifiers. Generate a new UUID v4 per observation.

```json
{
  "deviceId": "device-id",
  "requestId": "5a895df7-79f7-404b-bf35-f9502f6f3b2b",
  "command": "Status"
}
```

Match the response `requestId`. Check `outcome` and `replayed` before interpreting `powerState` or `retryOf`. The app sends `On`, `GracefulShutdown`, `ForceOff` and `ForceRestart` only after confirmation. Never automate retries after a timeout.

## Console sessions

1. POST `deviceId` to `/api/kvm/start` or `/api/serial/start`. Save `sessionId` and the returned `wsUrl`.
2. Open that path on the same WSS origin. The `/ws/kvm` or `/ws/serial` URL carries a session ID and a one-use ticket valid for 60 seconds. Keep query strings out of logs. Never put the shared token in the URL.
3. POST `sessionId` to `/api/kvm/stop` or `/api/serial/stop` to end a session. Disconnect, device removal, relay shutdown or the eight-hour limit also ends a bridge. Request a fresh grant after a failed upgrade or disconnect.

## KVM video

A successful `POST /api/kvm/start` returns `videoFormat: "rgba-v1"` alongside the one-use WebSocket URL. Clients must stop the session if the format is absent or unknown. Serial sessions are unchanged.

The relay consumes the CIRA opener and negotiates RFB 3.8 with the device. Each binary WebSocket message contains one complete image. The first four bytes are ASCII `AMT1`. Width and height follow as unsigned 32-bit big-endian integers, then exactly four bytes per pixel in RGBA row order. Each dimension must be between 1 and 8192 pixels. The image can contain at most 33,554,432 pixels.

After the first picture, send one RFB key (8 bytes) or pointer (6 bytes) event per binary message. The relay handles refresh requests. An invalid frame or event ends the session.
