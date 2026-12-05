# matveevVpn 1.4.3

Stable release of 1.4.3-beta.12, available through the standard update channel.

- Manage subscriptions and choose servers in the main window. Drag the top or
  bottom edge of the window to show more or fewer servers.
- Import direct Hysteria 2 links and HTTPS subscriptions with Hysteria 2 or mixed
  VLESS and Hysteria 2 servers, including Happ JSON.
- Start selective routing with bundled rules when GitHub is unavailable. The
  app caches rule updates for later starts.
- Recover automatically from repeated DNS failures and see recent connection
  events in Settings → Diagnostics. Exported runtime diagnostics redact
  connection links.

**Upgrade notes.** Build **1436** updates both stable and beta installations.
The app installs system component **34** if it is missing or outdated. macOS
may ask for administrator approval. Saved subscriptions, the selected server
and connection preferences are preserved.

Requires an Apple Silicon Mac running macOS 13 or later.
