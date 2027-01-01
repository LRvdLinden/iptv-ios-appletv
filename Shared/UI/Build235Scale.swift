import Foundation

/// Build 235: lettergrootte meeschalen met de tekstgrootte van de gebruiker (Dynamic Type) voor vaste lettergroottes
/// (pure logica, alleen Foundation; de zelftest compileert dit bestand los). De weergave staat in `Build235Scaled.swift`.
enum Scale235 {
    /// Basisgroottes (pt) van de tekststijl body per instelling, van extra klein (0) tot accessibility 5 (11).
    /// Dit zijn de waarden uit de tabel van Apple voor de iPhone; `large` (index 3) is de standaard.
    static let bodySizes: [CGFloat] = [14, 15, 16, 17, 19, 21, 23, 28, 33, 40, 47, 53]

    static let standardIndex = 3
    /// Tot waar vaste lay-outs meeschalen (xxxLarge); daarboven wordt het niet groter (anders past de rij niet meer).
    static let defaultCap = 6

    /// Vermenigvuldiger voor instelling `index` (0...11), begrensd door `cap`. Buiten het bereik wordt bijgesteld.
    static func factor(index: Int, cap: Int = defaultCap) -> CGFloat {
        let top = Swift.min(Swift.max(cap, 0), bodySizes.count - 1)
        let i = Swift.min(Swift.max(index, 0), top)
        return bodySizes[i] / bodySizes[standardIndex]
    }

    /// Lettergrootte na schalen, afgerond op een halve punt.
    static func size(_ base: CGFloat, index: Int, cap: Int = defaultCap) -> CGFloat {
        (base * factor(index: index, cap: cap) * 2).rounded() / 2
    }
}
