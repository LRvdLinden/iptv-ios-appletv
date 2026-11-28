import SwiftUI

/// Build 196: rode banner "Nieuwe aflevering" / "Nieuwe afleveringen" midden onderaan een seriecover (Verder kijken en
/// Mijn lijst). Een vaste rode kleur met witte tekst (leesbaar op elke cover, ook bij een ander accent); de onderkant
/// volgt de afgeronde hoek van de cover. Alleen een overlay: de kaart verandert niet van grootte of focus.
struct NewEpisodeBanner: View {
    let count: Int

    static let red = Color(red: 0.86, green: 0.10, blue: 0.13)

    var body: some View {
        if let kind = Build196.bannerKind(count: count) {
            let text = kind == .one ? L("New episode") : L("New episodes")
            Text(text)
                .font(.system(size: tvScaled(9.5), weight: .heavy))
                .foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.6)
                .padding(.horizontal, 4).padding(.vertical, tvScaled(3.5))
                .frame(maxWidth: .infinity)
                .background(Self.red, in: UnevenRoundedRectangle(bottomLeadingRadius: tvScaled(4), bottomTrailingRadius: tvScaled(4)))
                .accessibilityLabel(text)
        }
    }
}

/// Build 196: aantal nieuwe afleveringen per serie in Mijn lijst (alle servers), door de achtergrondverversing van Home
/// gevuld (elke 2 uur, de hele lijst) en door de rijen gelezen. Alleen publiceren als er iets verandert, zodat de lijst
/// niet haperen of verspringen.
@MainActor
final class NewEpisodeCounts: ObservableObject {
    static let shared = NewEpisodeCounts()
    @Published private(set) var counts: [String: Int] = [:]

    func replace(_ new: [String: Int]) {
        let clean = new.filter { $0.value > 0 }
        if clean != counts { counts = clean }
    }

    /// Aantal voor een serie; `active` = de open server (series zonder eigen server)
    func count(for s: Series, active: UUID?) -> Int {
        counts[Build196.countKey(server: (s.sourceID ?? active)?.uuidString, series: s.id)] ?? 0
    }
}
