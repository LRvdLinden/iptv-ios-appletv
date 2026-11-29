import SwiftUI

/// Build 201: blokkerend scherm "Update available" als `app-update` zegt dat deze build te oud is.
struct UpdateRequiredView: View {
    @ObservedObject private var update = AppUpdate201.shared
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            Color.black.opacity(0.92).ignoresSafeArea()
            VStack(spacing: tvScaled(18)) {
                BingrLogo(size: tvScaled(34))
                Text(L("Update available"))
                    .font(.system(size: tvScaled(30), weight: .bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                if AppUpdate201.canOpenLink {
                    Text(L("Update Bingr to continue."))
                        .font(.system(size: tvScaled(16)))
                        .foregroundStyle(Theme.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    WideButton(title: L("Update"), icon: "arrow.down.circle", prominent: true) { openURL(update.link) }
                } else {
                    Text(L("Open the App Store and update Bingr."))
                        .font(.system(size: tvScaled(16)))
                        .foregroundStyle(Theme.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    // focusbare knop op Apple TV: opnieuw controleren na het bijwerken
                    WideButton(title: L("Try again"), icon: "arrow.clockwise") {
                        Task { await update.check(force: true) }
                    }
                }
            }
            .padding(.horizontal, Theme.edge)
            .frame(maxWidth: tvScaled(520))
        }
    }
}
