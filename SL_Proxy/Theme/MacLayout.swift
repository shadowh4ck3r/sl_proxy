import SwiftUI

extension View {
    /// Phone layouts stretched across a Mac window look wrong (edge-to-edge buttons, huge rows).
    /// Caps the view at `width` and centres it. No effect on iOS.
    @ViewBuilder
    func macReadableWidth(_ width: CGFloat = 560) -> some View {
        #if targetEnvironment(macCatalyst)
        self.frame(maxWidth: width).frame(maxWidth: .infinity)
        #else
        self
        #endif
    }

    /// Mac window setup: the window cannot shrink to a sliver. The layout itself is the sidebar
    /// shell in `ContentView`. No effect on iOS.
    @ViewBuilder
    func macWindowSetup() -> some View {
        #if targetEnvironment(macCatalyst)
        self.onAppear {
            let scene = UIApplication.shared.connectedScenes.first { $0 is UIWindowScene } as? UIWindowScene
            scene?.sizeRestrictions?.minimumSize = CGSize(width: 900, height: 640)
        }
        #else
        self
        #endif
    }
}

/// The card list of the Proxies screen. iPhone: one column, as before. Mac: as many columns as
/// fit (cards are at least 460 pt wide), so a wide window is filled instead of stretching one card
/// across the whole width.
struct AdaptiveCardColumns<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        #if targetEnvironment(macCatalyst)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 460), spacing: 12, alignment: .top)], spacing: 12) {
            content
        }
        #else
        LazyVStack(spacing: 12) {
            content
        }
        #endif
    }
}

