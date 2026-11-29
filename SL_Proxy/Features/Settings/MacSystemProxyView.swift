#if targetEnvironment(macCatalyst)
import SwiftUI
import UIKit

/// Mac Catalyst only: points macOS at the loopback proxy.
///
/// The Mac build has no Network Extension (that needs a paid Apple Developer account), so there
/// is no VPN. sing-box serves HTTP + SOCKS5 on one loopback port, and macOS can be told to use
/// it through the system proxy settings. Mac Catalyst apps cannot launch `networksetup`
/// themselves (`Process` is unavailable), so this screen hands the user the exact commands.
/// `scripts/mac-system-proxy.sh` does the same from a shell.
struct MacSystemProxyView: View {
    @EnvironmentObject private var tunnel: TunnelController
    @EnvironmentObject private var nodes: NodeStore

    /// "127.0.0.1:20080" -> ("127.0.0.1", "20080"), taken from the live endpoint so a fallback
    /// port is honoured.
    private var hostAndPort: (host: String, port: String) {
        let parts = tunnel.proxyEndpoint.split(separator: ":", omittingEmptySubsequences: true)
        guard parts.count >= 2, let port = parts.last else { return ("127.0.0.1", "20080") }
        return (parts.dropLast().joined(separator: ":"), String(port))
    }

    private var enableCommand: String {
        let (host, port) = hostAndPort
        return #"networksetup -listallnetworkservices | tail -n +2 | grep -v '^\*' | while IFS= read -r s; do networksetup -setwebproxy "$s" \#(host) \#(port); networksetup -setsecurewebproxy "$s" \#(host) \#(port); networksetup -setsocksfirewallproxy "$s" \#(host) \#(port); done"#
    }

    private var disableCommand: String {
        #"networksetup -listallnetworkservices | tail -n +2 | grep -v '^\*' | while IFS= read -r s; do networksetup -setwebproxystate "$s" off; networksetup -setsecurewebproxystate "$s" off; networksetup -setsocksfirewallproxystate "$s" off; done"#
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Proxy", value: tunnel.proxyEndpoint)
                LabeledContent("Engine", value: tunnel.isConnected ? "Running" : "Stopped")
            } header: {
                Text("Local proxy")
            } footer: {
                Text("HTTP, HTTPS and SOCKS5 are all served on this one address.")
                    .font(.caption2)
            }

            Section {
                Button("Copy command: turn system proxy ON") {
                    copy(enableCommand, message: "ON command copied. Paste it in Terminal.")
                }
                Button("Copy command: turn system proxy OFF") {
                    copy(disableCommand, message: "OFF command copied. Paste it in Terminal.")
                }
                Button("Open Network settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") {
                        UIApplication.shared.open(url)
                    }
                }
            } header: {
                Text("Route this Mac through SL_Proxy")
            } footer: {
                Text("Paste into Terminal while SL_Proxy is connected. Turn the system proxy OFF before you quit SL_Proxy or disconnect, otherwise this Mac keeps pointing at a closed port and has no internet. Apps that ignore the macOS system proxy need the address set by hand.")
                    .font(.caption2)
            }
        }
        .navigationTitle("Mac System Proxy")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func copy(_ text: String, message: String) {
        UIPasteboard.general.string = text
        nodes.toast = message
    }
}
#endif
