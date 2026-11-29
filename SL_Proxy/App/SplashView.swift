import SwiftUI

/// Full-screen splash shown for a moment at launch, then faded out. The artwork is downloaded by
/// `scripts/fetch-brand-assets.sh` into the `Splash` image set, which has a light and a dark
/// variant, so the image follows the device appearance on its own. Without it the in-app logo is
/// shown on the system background.
///
/// The artwork is shown whole (`scaledToFit`) and inset from the screen edges. It used to be
/// `scaledToFill`, which blew it up past the screen and cropped the ship and the footer.
struct SplashView: View {
    /// Share of the screen width the artwork may occupy. Lower = smaller splash.
    private static let artworkWidthFraction: CGFloat = 0.72

    var body: some View {
        #if targetEnvironment(macCatalyst)
        MacSplashView()
        #else
        phoneSplash
        #endif
    }

    private var phoneSplash: some View {
        ZStack {
            // The splash artwork has a white backdrop, so the page behind it is white too; a
            // system (black in dark mode) background would show the image as a white box.
            Color.white.ignoresSafeArea()
            GeometryReader { proxy in
                let width = proxy.size.width * Self.artworkWidthFraction
                Group {
                    if UIImage(named: "Splash") != nil {
                        Image("Splash")
                            .resizable()
                            .scaledToFit()
                    } else {
                        Image("Logo")
                            .resizable()
                            .scaledToFit()
                    }
                }
                .frame(width: width)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}


#if targetEnvironment(macCatalyst)
/// Mac splash. The phone splash is a portrait image and looks wrong in a landscape window, so the
/// Mac one is composed in SwiftUI from the logo: it fits any window size and stays sharp. A
/// landscape picture can replace it: set SPLASH_MAC_URL for `scripts/fetch-brand-assets.sh` (it
/// fills the `SplashMac` image set) and it is shown edge to edge instead.
private struct MacSplashView: View {
    var body: some View {
        GeometryReader { proxy in
            let unit = min(proxy.size.width, proxy.size.height)
            ZStack {
                if UIImage(named: "SplashMac") != nil {
                    Image("SplashMac")
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                } else {
                    Color(red: 0.05, green: 0.04, blue: 0.03)
                    RadialGradient(colors: [Brand.gold.opacity(0.30), .clear],
                                   center: .center, startRadius: 0, endRadius: unit * 0.75)
                    VStack(spacing: unit * 0.03) {
                        BrandLogo(height: min(max(unit * 0.16, 72), 150))
                        Text("SL_Proxy")
                            .font(.system(size: min(max(unit * 0.05, 24), 46), weight: .bold))
                            .foregroundColor(.white)
                        Text("Live SOCKS5 proxies, worldwide")
                            .font(.system(size: min(max(unit * 0.022, 12), 18)))
                            .foregroundColor(.white.opacity(0.6))
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
    }
}
#endif
