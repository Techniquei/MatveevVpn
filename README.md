# matveevVpn

Native VLESS and Hysteria 2 VPN client for Apple Silicon Macs. Requires macOS 13 or newer.

## Features

- Selective routing with per-service presets for commonly restricted services in Russia.
- Custom domain routing alongside presets, including subdomains.
- Optional DNS-level advertising and tracker blocking.
- All Traffic mode with private and local networks kept direct.
- Native TUN, DNS interception and VPN-side DNS re-resolution.
- HTTPS subscriptions or direct VLESS and Hysteria 2 links, measured node latency and settings that survive app updates.
- Modern REALITY and XHTTP through Xray-core; sing-box handles TUN and routing.
- Connection diagnostics, traffic graphs, menu-bar controls and launch at login.
- Atomic configuration reload, automatic rollback and bounded node failover.
- A private application event log capped at 3 MB, exported with a sortable date-and-time filename together with the latest available privileged runtime diagnostics.
- Signed Sparkle update feed.

## Supported connection links

Subscriptions may contain plain, standard Base64 or URL-safe Base64-encoded
`vless://`, `hysteria2://` and `hy2://` links, including mixed lists.
The optional **Happ subscription compatibility** setting requests a Happ-specific
response and extracts VLESS and Hysteria 2 outbounds from Happ/Xray JSON subscriptions. It does
so with a stable random device identifier scoped to the provider domain; it does
not use hardware identifiers or import provider-specific routing.

Hysteria 2 supports password or username/password authentication, a single UDP port,
SNI, certificate fingerprints (`pinSHA256`) and Salamander or Gecko obfuscation.

### VLESS parameters

| Area | Supported values and parameters |
| --- | --- |
| Server | UUID, hostname or IP, port, node name in the URL fragment |
| Flow | `flow`, including `xtls-rprx-vision` |
| RAW/TCP | omitted `type`, `type=tcp`, `type=raw` |
| WebSocket | `type=ws`, `path`, `host` |
| gRPC | `type=grpc`, `serviceName` |
| XHTTP | `type=xhttp` or `type=splithttp`, `path`, `host`, `mode`, `extra` |
| TLS | `security=tls`, `sni`, `fp`, `alpn` |
| REALITY | `security=reality`, `pbk`, `sid`, `sni`, `fp`, `spx`, optional `pqv` |

XHTTP supports `auto`, `packet-up`, `stream-up` and `stream-one` modes. Its
URL-encoded `extra` value is passed to Xray as a JSON object. ALPN lists such as
`h2,http/1.1` are preserved across TLS transports.

## Install

Download the latest DMG from [Releases](https://github.com/Techniquei/MatveevVpn/releases/latest),
drag `matveevVpn` to Applications and open it. In the main window, click **Add
subscription**, paste an HTTPS subscription or a direct VLESS or Hysteria 2
link, then choose **Add and Connect**. The app validates the link, installs the
VPN component if needed and connects to the first server. Use the main list to
choose another server.

With a saved server, the app checks the system component at launch and restores
a missing component or updates an outdated one. macOS requests administrator
approval for installation and repair. The app preserves your subscriptions,
selected server and previous connection preference.

In **Routing → Custom rules → Domains**, enter one domain per line, such as
`example.com` or `*.example.com`. Both match the base domain and its subdomains.
Choose **Save and Apply** to activate changes. Existing custom domains survive
updates; old application-name and executable-path rules are ignored.

Service presets use binary rule sets from
[MetaCubeX/meta-rules-dat](https://github.com/MetaCubeX/meta-rules-dat). The app bundles all 16 sets so a first connection can apply the selected rules
when GitHub is unavailable. sing-box refreshes selected sets in the background
through the VPN and uses its latest cached copy on restart. The update interval is one day. Ad blocking uses the official
[HaGeZi Multi PRO mini](https://github.com/hagezi/dns-blocklists) domain list. A
pinned copy works immediately, then the app validates and refreshes it through
the VPN every eight hours. DNS-level blocking removes many third-party banners,
trackers and ad inserts, but cannot remove ads served from the same domain as the
requested video.

Current builds are ad-hoc signed and not notarized by Apple. If macOS blocks the
app, allow it in System Settings → Privacy & Security. The tunnel is IPv4-only.

## Build

```sh
./Scripts/validate.sh
./Scripts/build-dmg.sh
```

The build downloads pinned, SHA-256-verified sing-box, Xray-core and Sparkle
artifacts. Output is written to `dist/`.

See [architecture](docs/ARCHITECTURE.md), [release instructions](docs/RELEASING.md)
and [security policy](SECURITY.md).

## Privacy and license

No analytics are included. Subscription credentials and settings remain on the
Mac. Optional IP diagnostics contact ipify only when requested or after a
connection change.

GPL-3.0-or-later. Third-party notices are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
