import Foundation

/// Build 220 (1.1.7): een titel van een verwijderde server automatisch terugvinden op je andere servers, ook als de
/// titel daar net anders heet of onder een ander type staat ("NF - UNABOMBER" = film, daar "Unabomber: In His Own
/// Words" = serie). Alleen een terugval nadat de exacte vergelijking niets gaf, en alleen bij een ondubbelzinnig
/// resultaat: nooit een verkeerde titel koppelen.
extension CatalogIndex {
    /// Kortste genormaliseerde titel (letters en cijfers) waarvoor een "bevat"-treffer telt
    static let fallbackMinLength = 5
    /// Hoeveel tekens de titels hooguit mogen verschillen bij "bevat" (zelfde als de webspeler: xs.js)
    static let fallbackMaxDiff = 6

    /// `norm`: de genormaliseerde titel (`CatalogNorm.title`), `year`: het jaar als het bekend is.
    func titleFallback(kind: CatalogMeta.Kind, norm: String, year: Int?) -> String? {
        guard kind == .movie || kind == .series, !norm.isEmpty else { return nil }
        let other: CatalogMeta.Kind = kind == .movie ? .series : .movie
        // 1. dezelfde titel onder het andere type
        if let id = Self.unique(byNorm["\(other.rawValue)|\(norm)"] ?? [], year: year) { return id }
        // 2. de ene titel bevat de andere ("bevat": een paar tekens meer of minder, zoals de webspeler); film en serie samen bekeken:
        //    zijn er meer kandidaten, dan koppelen we niets
        var hits: [Entry] = []
        for k in [kind, other] {
            let prefix = "\(k.rawValue)|"
            for (key, list) in byNorm where key.hasPrefix(prefix) {
                let cand = String(key.dropFirst(prefix.count))
                guard min(cand.count, norm.count) >= Self.fallbackMinLength, cand != norm,
                      abs(cand.count - norm.count) <= Self.fallbackMaxDiff else { continue }
                if cand.contains(norm) || norm.contains(cand) { hits.append(contentsOf: list) }
            }
        }
        if let id = Self.unique(hits, year: year) { return id }
        return nil
    }

    /// Eén ondubbelzinnige treffer: het jaar (±1, onbekend telt mee) mag niet botsen; blijven er meer over, dan alleen
    /// als precies één een jaar binnen ±1 heeft. Anders nil.
    static func unique(_ list: [Entry], year: Int?) -> String? {
        var seen = Set<String>()
        var cands = list.filter { e in
            guard seen.insert(e.id).inserted else { return false }
            guard let y = year, let ey = e.year else { return true }
            return abs(ey - y) <= 1
        }
        if cands.count > 1, let y = year {
            let near = cands.filter { $0.year.map { abs($0 - y) <= 1 } ?? false }
            if near.count == 1 { cands = near }
        }
        return cands.count == 1 ? cands[0].id : nil
    }
}
