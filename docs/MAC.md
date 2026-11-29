# SL_Proxy for Mac (Mac Catalyst)

The Mac app is the same user-space loopback proxy as the iOS build: sing-box runs inside the app
and serves HTTP + SOCKS5 on `127.0.0.1:<port>` (default 20080). It is built from the
`SL_Proxy_Mac` target in `project.yml` for macOS 13 and later, Apple Silicon and Intel.

## What is left out of the Mac build
- Cellular card, Carrier Profile, Data Budget and the `.mobileconfig` profiles (no SIM on a Mac).
  The UI is removed with `#if !targetEnvironment(macCatalyst)`; the inert engine types
  (`ProfileVerifier`, `DataBudgetTracker`) still compile because `TunnelController` owns them.
- The background audio keep-alive (macOS does not suspend the app).
- Network Extension / VPN. It needs a paid Apple Developer account. Instead, point macOS at the
  proxy: Settings > Advanced & Pro > Mac System Proxy (copyable commands) or
  `scripts/mac-system-proxy.sh on|off|status`.
- iCloud Backup. It needs the iCloud entitlement, which an ad-hoc build cannot carry; the screen
  reports the missing entitlement.

## Build in the cloud (GitHub Actions)
Run the "Build Mac app" workflow (`.github/workflows/build-mac.yml`). Download the
`SL-Proxy-Mac` artifact: a `.dmg` and a `.zip`.

## Build in Terminal (on a Mac with Xcode 16, Go, XcodeGen)
    brew install xcodegen go
    make libbox-mac     # builds Frameworks/Libbox.xcframework with the maccatalyst slice
    make mac            # archive, ad-hoc sign, zip + dmg in build/mac/

## First launch (not notarized)
macOS blocks apps that are not notarized. Open the dmg, drag SL_Proxy to Applications, then
right-click > Open > Open, or run `xattr -cr /Applications/SL_Proxy.app`.
Notarization needs a paid Apple Developer account.

## Always turn the system proxy off before quitting
If macOS is still pointed at `127.0.0.1:<port>` when SL_Proxy is not running, the Mac has no
internet. `scripts/mac-system-proxy.sh off` fixes it.
