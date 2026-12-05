# Changelog

## 1.4.3

- Promotes 1.4.3-beta.12 to the stable channel with build 1436 and system component 34.
- Manage subscriptions and choose servers in the main window. Resize the window vertically to show more servers.
- Import Hysteria 2 and mixed VLESS/Hysteria 2 subscriptions, including Happ JSON.
- Start selective routing with bundled rules when GitHub is unavailable and reuse cached updates on later starts.
- Improve automatic DNS recovery, show connection diagnostics, and redact connection links from exported runtime logs.
- Restore a missing system component on launch using the saved subscription and server.

## 1.4.3-beta.12

- Drag the top or bottom edge of the main window to show more or fewer servers. The window keeps its width and stops shrinking while the server list and connection controls are still visible.

## 1.4.3-beta.11

- Start selective routing with bundled domain and IP rules when GitHub is unavailable. Updated rules are cached and take priority on later starts.
- Skip redundant server probes during recovery, reserve time for TCP probes, and reuse the server list during status checks.
- Manage subscriptions in the main window. The refresh interval is in Settings → General.
- Redact connection links from exported runtime diagnostics.

## 1.4.3-beta.10

- After an update, the app restores a missing VPN component using the saved subscription and server. macOS may ask for administrator approval. The previous connection preference is preserved.
- The power button and menu bar control connect or disconnect directly. Open Add Subscription from the main window or Settings when you want to add a provider.
- If a provider removes the selected server, choose its replacement in the main server list.

## 1.4.3-beta.9

- Manage subscriptions from the main window. A single subscription shows its servers directly. Multiple subscriptions expand in place, with the active subscription and selected server first.
- Add subscriptions without choosing a server, or select a server from any subscription to connect. The subscription menu offers Remove with confirmation.
- Check latency across all saved subscriptions with the stopwatch. Schedule HTTPS subscription refreshes in Settings.
- Show traffic speeds on one line, center the power button and show the installed version in Settings → Updates.
- Encode Happ Hysteria 2 credentials consistently across supported macOS versions.

## 1.4.3-beta.8

- Import direct Hysteria 2 links and HTTPS subscriptions with Hysteria 2 or mixed VLESS/Hysteria 2 servers, including Happ JSON.
- Verify Hysteria 2 server certificates using the fingerprint supplied in the link. The beta bundles sing-box 1.15.0-alpha.14 and updates the system component to 33.

## 1.4.3-beta.7

- Retry direct DNS queries with Cloudflare DNS over HTTPS when Google DNS times out or reports a resolver failure.
- Show DNS response times, errors and recent connection events under Settings → Diagnostics → Connection details. Include this history in log exports. Uses system component 32.

## 1.4.3-beta.6

- Add an opt-in sing-box engine for compatible TCP REALITY profiles so users can compare VPN and DNS behavior with Xray.
- Include the selected runtime engine in connection diagnostics. Uses system component 31.

## 1.4.3-beta.5

- Restore system DNS and retry automatically when both DNS paths repeatedly fail. Uses system component 31.

## 1.4.3-beta.4

- Include Sparkle update errors and their underlying network causes in exported logs.
- Record manual update checks and the selected stable/beta channel.
- Keep system component 30 and the subscription and DNS improvements from the previous beta.

## 1.4.3-beta.1

- Add, name, remove and switch subscriptions in Settings. Each subscription remembers its selected server.
- Re-enable subscription controls when the editor closes and offer to reopen the editor while it is open.
- Show the VPN as connected with a warning when only the direct DNS check fails.
- Preserve the DNS override during same-network server changes and reapply it when the network changes. Uses system component 30.

## 1.4.2

- Allows DNS replies to take up to three seconds and probes VPN/direct DNS concurrently, preserving operation and rollback deadlines.
- Uses system component 29 so existing installations receive the DNS controller fix.
- Removes VLESS connection credentials from new diagnostics and sanitizes legacy app logs on launch.
- Resolves the Xray transport uplink using IPv4 to avoid unusable IPv6 paths.

## 1.4.1

- Installs the system component without Apple Command Line Tools. The installer no longer calls the `python3` and `lipo` developer-tool stubs, which fail for an administrator install when no GUI session can request the tools.
- Keeps system component 28. Machines that already have it are not reinstalled; a failed installation retries with the updated app.

## 1.4.0

- Promotes 1.4.0-beta.6 to the stable update channel, with build 1420.
- Includes the redesigned interface, streamlined first-run setup, modern REALITY/XHTTP support and bounded recovery from the 1.4.0 beta series.
- Automatically updates older system components to version 28 on launch, with administrator authorization and a fresh attempt after cancellation or failure.
- Preserves subscriptions, selected server, custom domains and routing settings. Removes application-name and executable-path routing rules; custom rules now use domains only.
- Includes beta.6 network/DNS readiness checks, wake recovery and visible background connection progress.

## 1.4.0-beta.6

- Waits for physical networking before starting engines and applying DNS at boot.
- Checks diagnostic DNS without cache and requires VPN and direct DNS readiness before publishing running; preserves the tunnel while direct DNS recovers.
- Excludes blocking operations from watchdog gaps and detects wake during startup separately.
- Makes the controller own current-node recovery and the app own alternate-node failover, without intermediate stopped states.
- Shows network/DNS waiting for accepted connection requests and command-specific errors instead of configuration rollback messages on Connect.
- Shows a spinner and specific status while the service connects or waits to retry, with Disconnect available; clears connection errors after background success.
- Uses system component 28.

## 1.4.0-beta.5

- Automatically updates outdated system components at launch, with progress and a fresh attempt on the next launch after cancellation or failure.
- Removes the separate component Update button; configuration controls wait for the required component.
- Preserves customized legacy domain lists even when they match old bundled defaults.
- Keeps Disconnect and Reset compatible with the 1.3.5 system component until it is upgraded.
- Adds a Change server shortcut beside Servers in the main window.
- Limits Custom rules to a single Domains editor and preserves saved custom domains.
- Removes application-name and executable-path rules from settings and generated configurations.
- Removes rules import/export and the routing-rule inspector from Settings.
- Updates routing documentation and interaction checks to match the simplified interface.

## 1.4.0-beta.4

- Fixes quarantine on installed helpers and launchd plist.
- Restores the full previous installation after failure, including native Xray.
- Separates stopped component installation from the connection attempt.
- Uses component 27 and the existing beta.3 runtime/network configuration.

## 1.3.4

- Ignores `REACH` summary lines when selecting the physical IPv4 interface in
  the privileged controller and DNS manager, avoiding a failed DNS restore after
  network changes.
- Reports physical-network availability accurately in exported diagnostics.
- Refines settings and routing layouts while retaining the main window's
  existing connection controls.

## 1.3.3

- Lets Sparkle own the complete terminate-install-relaunch sequence instead of
  force-exiting from the pre-install delegate callback, restoring automatic
  application relaunch after an update.
- Waits for the previous launch daemon to finish booting out before registering
  its replacement and retries transient `launchctl bootstrap` failures.
- Uses the same guarded launch-daemon restart path during installer rollback.
- Distinguishes a cancelled administrator prompt from an actual installation
  failure and points failed installations to the diagnostic log.

## 1.3.2

- Adds an always-available Stop Recovery action while automatic retry and node
  failover are running. Stopping recovery saves the VPN as off, cancels the
  current recovery task and unlocks the interface.
- Captures unexpected sing-box and Xray exit status in a user-readable runtime
  diagnostic snapshot before the controller retries.
- Includes privileged runtime diagnostics in exported logs when available.
- Preserves the latest runtime failure when the VPN is turned off, so cancelling
  recovery does not erase the evidence needed for support.
- Includes the system installer output when installation or authorization fails.
- Gives every exported diagnostic log a sortable local date-and-time filename.

## 1.3.1

- Reopens the main window when the Dock icon is clicked after closing the window.

- Keeps the desired VPN state enabled after startup or automatic recovery fails,
  and continues retrying every 30 seconds instead of stopping after a fixed limit.
- Retries immediately when the physical network returns after system sleep.

## 1.3.0

- Promotes the source-based HaGeZi Multi PRO mini ad-blocking implementation
  to the 1.3.0 release, with a pinned bundled fallback and validated refreshes
  through the VPN every eight hours.
- Preserves selectable service presets, custom routing and both sing-box and
  Xray transport modes.

## 1.2.7

- Replaces the narrower MetaCubeX advertising category with the official HaGeZi Multi PRO mini list, including the VideoRoll network observed on Lordfilm mirrors.
- Bundles a pinned, checksum-verified initial list and validates updates fetched directly from HaGeZi through the VPN every eight hours.

## 1.2.6

- Replaces the Selective-mode DHCP resolver with numeric direct DNS-over-HTTPS after runtime logs showed DHCP discovery timing out behind the macOS tunnel DNS override.
- Reuses that direct resolver for VPN-node hostname bootstrap instead of keeping a duplicate resolver.
- Includes the application version in startup log entries.

## 1.2.5

- Adds a default-on list of selectable service presets for services unavailable or restricted in Russia.
- Downloads compact MetaCubeX rule sets through the VPN, caches them locally and refreshes them daily.
- Adds optional DNS-level advertising and tracker blocking with the MetaCubeX `category-ads-all` rule set.
- Keeps custom domain, process-name and executable-path routing available alongside presets.
- Removes the hidden bundled default-rule file and migrates its unchanged routes to the visible preset selection.

## 1.2.4

- Prevents a failed service install or repair from being misclassified as an unexpected tunnel crash and immediately starting automatic recovery.
- Suppresses recovery for 30 seconds after a failed managed operation so rollback can settle without competing restart and failover commands.
- Waits up to 15 seconds for the previous controller to become ready after installer rollback and records an explicit rollback error if it does not.

## 1.2.3

- Restores the macOS system DNS override in Selective mode after real-world testing showed that native TUN DNS alone could intermittently leave routed sites unreachable.
- Waits for the VPN-routed tunnel DNS probe to succeed before reporting the connection as running.
- Fails startup with an explicit bounded-log event when tunnel DNS does not become ready, instead of briefly exposing a connected state with unusable routed sites.
- Extends controller response and installation readiness deadlines to 15 seconds for the additional health check.

## 1.2.2

- Adds optional Happ subscription compatibility for providers that select responses by User-Agent or enforce device limits, importing VLESS outbounds from Happ/Xray JSON with a stable random provider-scoped identifier.
- Preserves the physical network service's DNS configuration in Selective mode, reducing interference with OpenVPN and other independently routed VPN clients.
- Keeps the existing tunnel DNS override in All Traffic mode and restores any stale override when entering Selective mode.
- Logs physical-network and default-route transitions so intermittent multi-VPN startup conflicts can be diagnosed after they occur.

## 1.2.1

- Measures direct, physical-interface ICMP latency for subscription nodes at launch and refreshes a node's result when selected, with a labelled direct TCP fallback when ICMP is blocked.
- Refreshes all visible node measurements every time a node selector is opened.
- Detects repeated tunnel health failures and performs bounded restart/node failover with a persistent circuit breaker.
- Turns the VPN off with an explicit error after automatic recovery is exhausted.
- Replaces copied diagnostic/error reports with an unredacted, unchanged log export from Settings and error notifications; failure logs include physical-network state, VLESS transport/security details and recent raw runtime errors.
- Keeps application and privileged runtime log files within a strict 3 MB limit.

## 1.2.0

- Stops subscription downloads and controller connection attempts after 10 seconds.
- Offers a privacy-redacted error report when loading a subscription or changing the VPN connection fails.
- Accepts direct VLESS links, URL-safe Base64 subscriptions and supported VLESS entries in mixed subscription lists.
- Redesigns the app around a compact 420-point main window and tighter supporting windows.
- Moves node selection into a stable-width picker on the main screen.
- Integrates one combined traffic graph into the current-node card.
- Gives download and upload readouts independent fixed-width, monospaced layouts.
- Replaces the main text actions with a compact four-icon dock with hover feedback and tooltips.
- Displays connection state and operation progress in the power button without resizing the window.
- Replaces the mode segments with a compact Routing switch: on is selective, off is all traffic.
- Dims the graph and speed indicators while disconnected.
- Moves Uninstall into Settings and fixes clipped controls and inconsistent spacing.
- Recovers legacy subscriptions even when their old routing-rules file is missing.

## 1.1.11

- Keeps the main window fitted to its content height so vertical resizing no
  longer creates empty space above and below the interface.

## 1.1.10

- Adds VLESS XHTTP over REALITY and TLS through the private Xray transport.
- Preserves XHTTP mode, host, path and extra JSON parameters from subscription links.
- Supports TLS ALPN lists and the legacy `splithttp` transport name for XHTTP nodes.
- Accepts `type=raw` as the standard TCP transport alias and preserves ALPN on every TLS transport.
- Rejects malformed XHTTP hosts before they can reach Xray.

## 1.1.9

- Supports modern VLESS REALITY servers that enforce current Xray client
  versions, including RAW/TCP with XTLS Vision and post-quantum verification.
- Uses a private loopback Xray transport for REALITY while retaining sing-box
  for the macOS TUN, DNS interception and selective application routing.
- Applies, rolls back and monitors the two runtime processes as one transaction.

## 1.1.8

- Adds editable default routes for YouTube, Telegram, ChatGPT, Claude and Cursor
  on fresh installations.
- Includes application bundle expressions so Cursor, Telegram, ChatGPT and
  Claude helper processes follow their parent application through the VPN.
- Restores the bundled routing defaults on an explicit settings reset without
  replacing rules already saved by existing users during an update.

## 1.1.7

- Removes the unused vertical margins around the main interface and reduces the
  outer margins in the main window and sheets.
- Keeps the notifications toggle selected while macOS permission is requested.
- Synchronizes the saved notification preference with the current system
  permission and explains when notifications are disabled in System Settings.

## 1.1.6

- Fixes a DNS recursion introduced in 1.1.5: the direct/bootstrap resolver now
  reads DNS servers from DHCP instead of calling the overridden macOS resolver.
- Keeps VPN-node hostname resolution independent from the tunnel DNS, restoring
  the bootstrap order used by the working 1.0.4 release.
- Uses a numeric direct DNS-over-HTTPS bootstrap for the VPN node, avoiding both
  blocked UDP resolvers and dependency on the active macOS resolver.
- Adds an explicit tunnel DNS reachability result to Connection Diagnostics.

## 1.1.5

- Works around the macOS sing-box CLI DNS limitation by temporarily assigning
  the tunnel resolver to the active network service while the VPN is on.
- Saves and restores the user's automatic or custom DNS servers on turn-off,
  restart, network changes, service repair and uninstall.
- Keeps the saved DNS state across controller crashes so recovery cannot replace
  the user's original resolver settings with the temporary tunnel address.
- Selects the underlying physical network service even when another macOS VPN
  owns the default route, and watches that interface for network changes.

## 1.1.4

- Automatically terminates the old app process after Sparkle has prepared an
  update, with a short fallback for AppKit termination stalls.
- Removes live traffic rates from the menu bar quick-access menu; the detailed
  download/upload graph remains available in the main window.
- Rejects a cached sing-box binary whose version does not match the release,
  preventing an incompatible runtime from entering a DMG.

## 1.1.3

- Updated sing-box to 1.14.0 and enabled native TUN DNS hijacking on macOS so
  the active resolver no longer remains the local router.
- Restored `prefer_ipv4`; using `ipv4_only` for browser DNS queries could surface
  false NXDOMAIN results.
- Re-resolves VPN-routed destinations through VPN DNS after protocol sniffing,
  preventing locally filtered or poisoned DNS answers from being sent through
  an otherwise healthy tunnel.
- Applies secure destination resolution to domain, application and path rules,
  and to every sniffed hostname in All Traffic mode.

## 1.1.2

- Restored the proven IPv4-only TUN layout from 1.0.4 after real-world logs
  showed unsupported IPv6 destinations stalling application connections.
- DNS now returns IPv4 results only while the VPN is active.
- Private IPv4 networks bypass TUN again, preserving LAN and mesh routes.
- Diagnostics compare an explicitly direct IPv4 probe with an explicitly
  VPN-routed IPv4 probe.

## 1.1.1

- Restored reliable VPN-node hostname bootstrap through the macOS system
  resolver instead of requiring direct UDP access to 1.1.1.1.
- Added regression coverage preventing an external bootstrap DNS dependency.
- Made the diagnostic IPv4/IPv6 probes explicitly use the VPN in Selective mode.
- Automatically reconciles an older generated config after an app-only update,
  without reinstalling the privileged controller.

## 1.0.4

- Automatically restores the tunnel after Mac sleep, network-interface changes,
  or an unexpectedly missing TUN interface.
- Clean restarts remove only stale routes belonging to matveevVpn's own TUN and
  refresh the macOS DNS cache before recreating the tunnel.
- Applies routing and node changes transactionally and restores the last working
  configuration if the new sing-box process cannot start.

## 1.0.3

- Added native node selection from the saved subscription.
- Node changes are validated and applied without Terminal or an administrator
  password.

## 1.0.2

- Changed traffic lines to a step graph so peaks stay vertical instead of
  leaning between samples.
- Made upload traffic a distinct pink line matching its speed label.

## 1.0.1

- Documented the domain rules commonly needed for YouTube.
- The app now detects completed setup automatically when it becomes active.
- Initial service startup now waits for macOS and sing-box readiness instead of
  failing after a fixed three-second delay.

## 1.0.0

- First public release.
- Native English macOS interface.
- Selective VLESS routing by domain suffix and application process name.
- Editable rules with validation and live application.
- Passwordless normal operation after the one-time privileged setup.
- Stable 60-second tunnel traffic graph with explicit byte-per-second labels.
- Embedded uninstall action and clean DMG distribution.
# 1.1.0

- Persistent private settings, canonical 1.0 migration and stable node identity.
- Native subscription setup, refresh and editing; remove Terminal setup.
- Transactional configuration commits, rollback and interrupted-change recovery.
- Selective / All Traffic, IPv6, DNS ordering and application path rules.
- Wildcard domains, clear/revert routing actions and explicit settings reset.
- Menu bar controls, login launch, failure notifications and node reachability.
- Connection diagnostics, rule explanations and credential-free rules export.
- Sparkle signed updates and signed release appcast pipeline.
