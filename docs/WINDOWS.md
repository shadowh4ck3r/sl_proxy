# SL_Proxy for Windows

A Windows app with the same engine and account as the iOS and Mac apps. SwiftUI does not exist on
Windows, so this is a separate app (Electron, in `windows/`) rather than a port of the Swift code.

## How it works
- **Engine:** `sing-box.exe` v1.11.15 (the core the iOS/Mac apps embed) runs as a child process and
  serves HTTP + SOCKS5 on `127.0.0.1:20080`. The config is built the same way as
  `SingBoxConfigBuilder.swift` (DNS that never depends on the proxy, `resolve` before forwarding).
- **Routing Windows through it:** the app sets the per-user Windows system proxy while connected and
  restores your previous settings on disconnect, on quit, and at next start if it was killed. This
  needs **no administrator rights** and no driver. Edge, Chrome and most apps follow it; programs
  that ignore the Windows proxy need `127.0.0.1:20080` set by hand.
- **Account:** the same SailorsLoot API as the other apps (`auth/login`, `proxies`, `proxies/purchase`,
  `proxies/history`, `user/balance`). No API keys, PHP or crypto code ships in the app. Only a
  revocable login token is kept, encrypted by Windows (DPAPI). The password is never stored.
- **Buying:** a purchase asks for confirmation, then saves the SOCKS5 login into Configs, selects it
  and connects.

## Included
Home (connect, routing mode, live traffic), Proxies (market, filters, 24H list), Configs (saved and
manual SOCKS5 servers), Settings (system proxy, port, DNS, always-direct domains, logs).

## Not included (yet)
- A full-tunnel (TUN/VPN) mode. It needs administrator rights and a signed driver; the system proxy
  covers browsers and most apps without them.
- VMess / VLESS / Trojan / Shadowsocks import, subscriptions, remote rule sets and iCloud backup.
- Windows on ARM (the build is x64; it runs on ARM Windows through emulation).

## Build in the cloud
Push to `feature/windows`, or run **Build Windows app** in the GitHub Actions tab. Download the
`SL-Proxy-Windows` artifact: `SL_Proxy-Setup-0.1.0.exe` (installer, per-user, no admin) and
`SL_Proxy-Portable-0.1.0.exe` (no install).

## First launch (not code-signed)
Windows SmartScreen warns about apps without a paid code-signing certificate: click **More info**
then **Run anyway**.

## Develop locally (optional, needs Node 20+)
    cd windows
    mkdir bin   # put sing-box.exe (v1.11.15, windows-amd64) in windows/bin/
    npm install
    npm test
    npm start
