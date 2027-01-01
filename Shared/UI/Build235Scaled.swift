import SwiftUI

/// Build 235: toegankelijkheid. Vaste lettergroottes (`.font(.system(size:))`) in lijst- en detailschermen schalen
/// mee met de tekstgrootte van iPhone en iPad (Instellingen, Weergave en helderheid, Tekstgrootte), tot `Scale235.defaultCap`.
/// Op Apple TV en de Mac is er geen Dynamic Type van de gebruiker: daar blijft de grootte precies zoals hij was.
/// Gebruik: `.scaledFont(tvScaled(14), weight: .semibold)` in plaats van `.font(.system(size: tvScaled(14), weight: .semibold))`.
private struct ScaledFont235: ViewModifier {
    let size: CGFloat
    let weight: Font.Weight
    let design: Font.Design
    let cap: Int
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var typeSize

    private var index: Int {
        switch typeSize {
        case .xSmall: return 0
        case .small: return 1
        case .medium: return 2
        case .large: return 3
        case .xLarge: return 4
        case .xxLarge: return 5
        case .xxxLarge: return 6
        case .accessibility1: return 7
        case .accessibility2: return 8
        case .accessibility3: return 9
        case .accessibility4: return 10
        case .accessibility5: return 11
        @unknown default: return Scale235.standardIndex
        }
    }

    func body(content: Content) -> some View {
        content.font(.system(size: Scale235.size(size, index: index, cap: cap), weight: weight, design: design))
    }
    #else
    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight, design: design))
    }
    #endif
}

extension View {
    /// Vaste lettergrootte die op iPhone en iPad meeschaalt met de tekstgrootte van de gebruiker.
    func scaledFont(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default,
                    cap: Int = Scale235.defaultCap) -> some View {
        modifier(ScaledFont235(size: size, weight: weight, design: design, cap: cap))
    }
}
