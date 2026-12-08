<p align="center">
  <img src="docs/images/app-icon.png" width="128" height="128" alt="Mew app icon">
</p>

<h1 align="center">Mew</h1>

<p align="center"><em>A native macOS SwiftUI menu bar proxy client powered by mihomo (macOS 14+).</em></p>

## First Open (Ad-Hoc Releases)

Until releases are signed with a paid Apple Developer ID and notarized, macOS Gatekeeper blocks the app on first launch:

1. Download the DMG for your Mac (`arm64` for Apple silicon, `x86_64` for Intel) and drag **Mew.app** into **Applications** (`/Applications/Mew.app`).
2. Try opening **Mew** once, then dismiss the Gatekeeper prompt.
3. Open **System Settings › Privacy & Security**, scroll down to the Security section, and click **Open Anyway**.
4. Confirm to launch Mew. Subsequent updates install in-place through Sparkle.

## System Proxy & TUN Mode (Privileged Helper)

Mew bundles an `SMAppService` LaunchDaemon (`network-helper`) to manage macOS system proxy settings and TUN mode:

1. When enabling System Proxy or TUN mode from the menu bar panel, approve Mew's background item in **System Settings › General › Login Items** (or **Login Items & Extensions** on macOS 15+).
2. Without helper approval, Mew still runs normally in unprivileged local proxy-port mode (configure apps manually to point at Mew's local HTTP/SOCKS ports).

## Security Model (Ad-Hoc Builds)

- **Without a paid Apple Developer ID (`TEAM_ID` empty):** `network-helper` authorizes incoming XPC connections from the host `Mew.app` bundle by matching the active console user (`UID`) and re-reading the host bundle's dynamic code directory hash (`CDHash`) on each connection.
- **Trust boundary:** Anyone who can modify `/Applications/Mew.app` (or the installed app bundle) can replace the app and leverage the registered helper. Keep `Mew.app` in `/Applications` owned by an administrator, or build with a Developer ID (`TEAM_ID`) so XPC caller verification tightens to `anchor apple generic` plus Team ID.

## Development

- Build & daily workflow: [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)
- Module layout & boundaries: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- Release signing & shipping: [docs/RELEASING.md](docs/RELEASING.md)

## License

Mew is licensed under the [GNU General Public License v3.0](LICENSE). See [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) for bundled components and open-source attributions.
