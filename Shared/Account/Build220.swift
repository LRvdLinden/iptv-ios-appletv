import Foundation

/// Build 220 (1.1.7): een titel van een verwijderde server automatisch terugvinden op je andere servers, ook als de
/// titel daar een paar tekens anders heet ("bevat", zoals de webspeler) of onder een ander type staat. Het type van
/// een item uit Mijn lijst is soms onbekend en telt dan als film, terwijl hij op de andere server een serie is.
/// Alleen een terugval nadat de exacte vergelijking niets gaf, en alleen bij een ondubbelzinnig resultaat: nooit een
/// verkeerde titel koppelen.
extension CatalogIndex {
    /// Kortste genormaliseerde titel (letters en cijfers) waarvoor een "bevat"-treffer telt
    static let fallbackMinLength = 5
    /// Hoeveel tekens de titels hooguit mogen verschillen bij "bevat" (zelfde als de webspeler: xs.js)
    static let fallbackMaxDiff = 6

    /// Terugval binnen hetzelfde type ("bevat"); met `crossKind` ook de andere soort (film ↔ serie), alleen voor een
    /// item waarvan het type niet bekend was.
    func titleFallbackEntry(kind: CatalogMeta.Kind, norm: String, year: Int?, crossKind: Bool) -> Entry? {
        guard kind == .movie || kind == .series, !norm.isEmpty else { return nil }
        let other: CatalogMeta.Kind = kind == .movie ? .series : .movie
        // 1. dezelfde titel onder het andere type
        if crossKind, let e = Self.unique(byNorm["\(other.rawValue)|\(norm)"] ?? [], year: year) { return e }
        // 2. de ene titel bevat de andere ("bevat": een paar tekens meer of minder, zoals de webspeler);
        //    zijn er meer kandidaten (ook film én serie samen), dan koppelen we niets
        var hits: [Entry] = []
        for k in (crossKind ? [kind, other] : [kind]) {
            let prefix = "\(k.rawValue)|"
            for (key, list) in byNorm where key.hasPrefix(prefix) {
                let cand = String(key.dropFirst(prefix.count))
                guard min(cand.count, norm.count) >= Self.fallbackMinLength, cand != norm,
                      abs(cand.count - norm.count) <= Self.fallbackMaxDiff else { continue }
                if cand.contains(norm) || norm.contains(cand) { hits.append(contentsOf: list) }
            }
        }
        return Self.unique(hits, year: year)
    }

    func titleFallback(kind: CatalogMeta.Kind, norm: String, year: Int?) -> String? {
        titleFallbackEntry(kind: kind, norm: norm, year: year, crossKind: false)?.id
    }

    /// Een item waarvan het type niet bekend was: ook onder het andere type zoeken. Geeft id en het echte type.
    func matchOtherKind(_ i: CatalogMeta.Item) -> (id: String, kind: CatalogMeta.Kind)? {
        guard i.kind == .movie || i.kind == .series else { return nil }
        let p = CatalogNorm.title(i.title)
        guard let e = titleFallbackEntry(kind: i.kind, norm: p.norm, year: i.year ?? p.year, crossKind: true) else { return nil }
        return (e.id, e.kind)
    }

    /// Eén ondubbelzinnige treffer: het jaar (±1, onbekend telt mee) mag niet botsen; blijven er meer over, dan alleen
    /// als precies één een jaar binnen ±1 heeft. Anders nil.
    static func unique(_ list: [Entry], year: Int?) -> Entry? {
        var seen = Set<String>()
        var cands = list.filter { e in
            guard seen.insert(e.kind.rawValue + "|" + e.id).inserted else { return false }
            guard let y = year, let ey = e.year else { return true }
            return abs(ey - y) <= 1
        }
        if cands.count > 1, let y = year {
            let near = cands.filter { $0.year.map { abs($0 - y) <= 1 } ?? false }
            if near.count == 1 { cands = near }
        }
        return cands.count == 1 ? cands[0] : nil
    }
}
