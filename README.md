# V2RayXS 2.0: A Magpie-inspired Xray Gateway for macOS

V2RayXS 2.0 is a native **Swift + SwiftUI + AppKit** macOS menu-bar gateway for [Xray-core](https://github.com/XTLS/Xray-core) (`v26.12.22+`), redesigned around **Providers** and **Routing** concepts inspired by [yetone/magpie](https://github.com/yetone/magpie).

## Highlights

- **Menu Bar Quick Panel & Main Window**
  - Left-click the menu bar icon to open a compact **Quick Panel** (`NSPopover`) for instant Core toggle, mode switching (`Manual` / `PAC` / `Global` / `TUN`), Routing Profile selection, target search, latency ping, and subscription refresh.
  - Right-click the menu bar icon for quick actions, or open the full **Main Window** (`Gateway`, `Providers`, `Routing`, `Logs`, `Settings`) with adaptive Light / Dark / System appearance.
- **Providers**
  - **Subscription Providers**: manage multiple subscription URLs with auto-update on launch, per-provider refresh, error reporting, and node ID preservation.
  - **Manual Providers**: organize self-hosted and imported nodes (`vless://`, `vmess://` standard & v2rayN JSON, `trojan://`, `ss://` SIP002/2022/legacy, JSON snippets), edit via the structured GUI editor (`VLESS`, `VMess`, `Trojan`, `Shadowsocks`, `SOCKS`, `HTTP`, transports `tcp`/`xhttp`/`ws`/`grpc`/`httpupgrade`/`kcp`, `TLS`/`REALITY`, `Mux`) or Raw Outbound JSON editor.
  - **Custom Config Files**: keep standalone full Xray JSON files selectable as primary targets.
- **Routing**
  - **Routing Groups** (`group/<slug>`): pool nodes across enabled providers with optional regex/keyword filters and balancing strategies (`Least Ping` via Xray Observatory, `Round Robin`, `Random`, `Manual Pin`).
  - **Routing Profiles & Rules**: ships with built-in `Bypass CN & Private & Apple`, `Global Proxy`, and `Direct All` profiles plus custom ordered rules (`App/Process`, `Domain/Geosite`, `IP/GeoIP`, `Port`, `Network`, `InboundTag`, `Protocol` -> `Main Target` / `Direct` / `Block` / any `Routing Group` / any `Node`).
  - **Per-Application & Process Routing**: pick macOS `.app` bundles (automatically matched as `/Applications/App.app/` to cover the app and its helper subprocesses), exact binary paths, running apps, or process names (`curl`, `git-remote-https`, `self/`). Best used with TUN mode (or apps routed through the local SOCKS/HTTP listener).
  - **DNS & PAC**: configure DNS servers and manage local PAC templates (`${V2RAYXS_SOCKS}` / `${V2RAYXS_HTTP}` placeholders served at `http://127.0.0.1:8070/proxy.pac`).
- **Xray-core `v26.12.22` Ready**
  - Emits flat `settings` outbounds (no removed `settings.vnext` / `settings.servers` nesting or legacy `alterId` / `ota`).
  - Automatically migrates unencrypted v1 `NSUserDefaults` profiles, custom outbounds, subscriptions, custom configs, routing rule sets, and preferences to `~/Library/Application Support/V2RayXS/state_v2.json`.
  - Retains privileged helper (`v2rayx_sysconf`), native Xray TUN (`fd 3` FD passing + route whitelist sync), `tun2socks` fallback, and `TLSCertSha256` auto-pinning.

## Official Xray updates

V2RayXS checks the latest stable [XTLS/Xray-core release](https://github.com/XTLS/Xray-core/releases/latest) at startup and on demand under **Settings → Core & Helper → Check for Updates**. It downloads the matching macOS archive, verifies the SHA-256 digest from GitHub, checks the reported version and runs `-test` against the current configuration locally. An incompatible release triggers an alert and leaves the previous core selected. This check does not exercise live connections or TUN routing.

Restart V2RayXS to activate a verified update. At launch the app compares the executable and both data files with hashes stored in Keychain. If verification is unavailable or fails, the app uses its bundled core. The legacy `~/Library/Application Support/V2RayXS/xray-core` folder is ignored. Builds use a pinned fallback with checksums in `V2RayX/dlcorex.sh`.

## Requirements & Build

- Apple Silicon (arm64), macOS 13.0+
- Xcode with Swift 5 / macOS SDK

```bash
git clone --recursive https://github.com/darluc/V2RayXS.git
cd V2RayXS
xcodebuild -project V2RayXS.xcodeproj -scheme V2RayXS -configuration Release \
  ARCHS="arm64" ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO \
  MACOSX_DEPLOYMENT_TARGET=13.0 build
```

## License

GPL-3.0 License. Based on the original [Cenmrev/V2RayX](https://github.com/Cenmrev/V2RayX) and [tzmax/V2RayXS](https://github.com/tzmax/V2RayXS) projects.
