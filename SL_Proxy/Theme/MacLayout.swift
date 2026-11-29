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
