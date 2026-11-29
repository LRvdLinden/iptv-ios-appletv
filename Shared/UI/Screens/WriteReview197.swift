import SwiftUI

#if !os(tvOS)
/// Build 197: bovenaan in Instellingen (alleen iPhone, iPad en Mac; Apple TV heeft geen App Store-recensies):
/// een rij die de App Store op het recensiescherm van Bingr opent (`Build197.writeReviewURL`).
struct WriteReviewSection: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            Button { openURL(Build197.writeReviewURL) } label: {
                HStack {
                    Label { Text(L("Write a review")).foregroundStyle(Color.primary) } icon: { Image(systemName: "star.bubble") }
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(L("Opens the App Store"))
        }
    }
}
#endif
