# Set up a relay

Run the relay on a host that can reach the AMT controllers. Keep it on a trusted management network. Anyone with its shared token can manage all registered devices and stop sessions.

## Start on loopback

Have your secret manager export a long random `RELAY_AUTH_TOKEN`. Keep the data directory private and outside the checkout. With Rust installed, run from the project root

```sh
umask 077
export RELAY_DATA_DIR="$HOME/.local/share/amt_manager-relay"
export RELAY_BIND=127.0.0.1
export RELAY_BACKGROUND_DISCOVERY=off
cargo run --locked --manifest-path relay-server/Cargo.toml
```

The listener uses HTTPS on port 3001. A missing or empty token prevents startup. Record the SHA-256 certificate fingerprint printed on the server. The generated certificate persists across restarts.

## Connect from another machine

1. Restrict inbound traffic to your trusted clients. Set `RELAY_BIND` to the host's management IP and restart. Leave automatic discovery disabled until you are ready to scan.
2. In **Settings**, enter the reachable HTTPS URL, for example `https://relay.mgmt.home.arpa:3001`, and the token.
3. Compare the displayed fingerprint with the server console before approving. A later mismatch blocks access. Verify any replacement independently. The relay pin and the [device pin](homelab.md) protect separate connections.

## Configuration

| Variable | Default and purpose |
| --- | --- |
| `RELAY_BIND` | `0.0.0.0` listens on all IPv4 interfaces. Choose a specific address. |
| `RELAY_PORT` | `3001` for HTTPS and WSS |
| `RELAY_BACKGROUND_DISCOVERY` | Enabled unless set to `off`. Manual discovery remains available. |
| `RELAY_AUTH_TOKEN` | Required shared secret for the [API](api.md) |
| `RELAY_DATA_DIR` | Platform app-data directory named `amt_manager-relay` |
| `RELAY_CRYPTO_KEY` | Optional 64 hex digits for stored credentials. Otherwise the relay generates `relay.key`. |
| `RELAY_TLS_CERT` and `RELAY_TLS_KEY` | Supply both PEM paths together or let the relay create `relay-cert.pem` and `relay-key.pem`. |

## Back up and recover

Stop the relay cleanly. Active sessions end and the service allows up to ten seconds for requests to drain. Preserve `relay-state.json` with its matching encryption key, the TLS identity and the [power journal](power.md). Protect the backup like a credential. The state file contains device records, pins and encrypted credentials. Losing the encryption key prevents recovery.

If startup reports a damaged snapshot or key, preserve the damaged directory for investigation. Restore a matching snapshot and key from backup before restarting. Verify the certificate and inspect the real device state before repeating a recent action. Clients need fresh session tickets after restart.
