import Foundation

/// Build 202 (versie 1.1.4): iPhone Duo, aanvulling op build 179. Pure logica, alleen Foundation (de zelftest compileert
/// dit bestand los van de app). Zie docs/IPHONE_DUO.md.
///
/// - Vaste afstanden van zwevende knoppen tot de bovenrand (sluitknop en trailerknoppen op de detailpagina, de balk met
///   de titel) zijn gekozen voor de statusbalk van een gewone iPhone. Op de iPhone Duo kan het bovenste veilige gebied
///   anders zijn (camera, statusbalk). De vaste waarde blijft gelden zolang het veilige gebied normaal is (alle bestaande
///   iPhones en iPads: hooguit ~62 pt); is het duidelijk groter, dan volgt de knop het veilige gebied.
/// - Knoppen in werkbalken (Annuleer, Sluit, Klaar, Bewaar) hebben alleen een titel. Een werkbalkknop met alleen een
///   titel toont het systeem niet in een verticale balk (Apple: "Preparing your app for iPhone Duo"); sheets op het
///   buitenscherm krijgen hun balk standaard verticaal. Dan krijgt de knop ook een symbool.
enum Duo202 {
    /// Marge boven de vaste waarde waarbinnen het veilige gebied nog als "gewone iPhone" telt
    static let normalTopSlack: Double = 16

    /// Afstand van de bovenrand voor een zwevende knop: `base` (de vaste waarde van vóór build 202) tenzij het
    /// bovenste veilige gebied (`safeTop`) duidelijk groter is dan `base`; dan het veilige gebied zelf. Onbekend of
    /// negatief (0) geeft `base`.
    static func overlayTop(base: Double, safeTop: Double) -> Double {
        guard safeTop.isFinite, safeTop > base + normalTopSlack else { return base }
        return safeTop
    }

    /// Soort werkbalkknop, voor het symbool als de balk verticaal staat
    enum BarKind: Equatable { case cancel, close, done, save }

    static func symbol(_ kind: BarKind) -> String {
        switch kind {
        case .cancel, .close: return "xmark"
        case .done, .save: return "checkmark"
        }
    }

    /// Een verticale balk (`toolbarVerticalEdge` is gezet) toont geen knop met alleen een titel: dan titel én symbool.
    static func needsSymbol(verticalBar: Bool) -> Bool { verticalBar }

    /// Compacte detailpagina als de breedte nog onbekend is (eerste frame): volg de size class, niet het toesteltype.
    /// `regularWidth` nil (geen size class bekend) telt als compact, net als de iPhone eerder.
    static func compactBeforeMeasured(regularWidth: Bool?) -> Bool { regularWidth != true }

    /// Breedte van het live voorbeeld in de brede tv-gids (iPad, Mac, binnenscherm van de iPhone Duo): 440 pt zoals
    /// altijd, tenzij naast het beeld minder dan `guideTextMin` voor de tekst overblijft (smalle vensters, binnenscherm
    /// in portret); dan smaller, nooit onder 240 pt. `available` = breedte van de gids min de marges (2 × 32).
    static let guideHeroFull: Double = 440
    static let guideHeroMin: Double = 240
    static let guideTextMin: Double = 192
    static let guideHeroGap: Double = 48   // 24 tussen beeld en tekst, 24 rechts van de tekst

    static func guideHeroWidth(available: Double) -> Double {
        guard available.isFinite, available > 0 else { return guideHeroFull }
        return min(guideHeroFull, max(guideHeroMin, available - guideHeroGap - guideTextMin))
    }
}
