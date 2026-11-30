# Third-party notices

matveevVpn downloads and distributes sing-box 1.15.0-alpha.14 for macOS arm64 during
the build. sing-box is copyright 2022 nekohasekai and contributors and is
licensed under GPL-3.0-or-later with an additional naming restriction. Its
source and license are available at:

- https://github.com/SagerNet/sing-box
- https://github.com/SagerNet/sing-box/releases/tag/v1.15.0-alpha.14

The sing-box archive is pinned by SHA-256 in `Scripts/build-dmg.sh`.

Xray-core 26.3.27 is distributed for modern VLESS REALITY compatibility under
MPL-2.0. Its source and license are available at:

- https://github.com/XTLS/Xray-core
- https://github.com/XTLS/Xray-core/releases/tag/v26.3.27

The Xray archive is pinned by SHA-256 in `Scripts/build-dmg.sh`.
Its MPL-2.0 license is bundled as `Xray-LICENSE`.

Sparkle 2.9.6 is distributed under its permissive license and bundled notices.
The build pins its archive SHA-256 in `Scripts/fetch-sparkle.sh` and includes
Sparkle-LICENSE in the application's resources.

- https://github.com/sparkle-project/Sparkle
- https://github.com/sparkle-project/Sparkle/releases/tag/2.9.6

matveevVpn bundles 16 binary routing rule sets from MetaCubeX/meta-rules-dat
at revision `92c963c42623e576d128b7a6b18bfa882d380107`. The app downloads
updates for enabled presets through the VPN. The repository is licensed under GPL-3.0 and
incorporates data from the upstream projects listed in its notices.

- https://github.com/MetaCubeX/meta-rules-dat
- https://github.com/MetaCubeX/meta-rules-dat/tree/92c963c42623e576d128b7a6b18bfa882d380107/geo

Advertising blocking uses HaGeZi Multi PRO mini from the HaGeZi DNS Blocklists
repository. The pinned initial list and its GPL-3.0 license are bundled as
`Hagezi-LICENSE`; updates are fetched directly from the official repository.

- https://github.com/hagezi/dns-blocklists
