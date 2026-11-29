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

    /// Mac window chrome: the whole app becomes a centred column on the brand background instead of
    /// a phone UI stretched over the window, and the window cannot shrink to a sliver. Raise
    /// `maxWidth` to let the app use more of a large display. No effect on iOS.
    @ViewBuilder
    func macWindowColumn(maxWidth: CGFloat = 1000) -> some View {
        #if targetEnvironment(macCatalyst)
        ZStack {
            Brand.background
            self.frame(maxWidth: maxWidth)
        }
        .onAppear {
            let scene = UIApplication.shared.connectedScenes.first { $0 is UIWindowScene } as? UIWindowScene
            scene?.sizeRestrictions?.minimumSize = CGSize(width: 820, height: 620)
        }
        #else
        self
        #endif
    }
}
