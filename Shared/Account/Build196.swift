import Foundation

/// Build 196 (versie 1.1.3): "Nieuwe aflevering" in Verder kijken voor de hele Mijn lijst over alle servers, elke 2 uur
/// ververst, op de achtergrond met beperkte gelijktijdigheid. Pure logica, alleen Foundation (de zelftest compileert dit
/// bestand los van de app).
enum Build196 {

    /// Afleveringen van een serie hooguit eens per 2 uur opnieuw ophalen
    static let refreshAge: TimeInterval = 2 * 3600
    /// Een mislukte poging mag al na 10 minuten opnieuw (niet pas na 2 uur), zonder de server te bestoken
    static let retryAfterFailure: TimeInterval = 10 * 60
    /// Hooguit zoveel series tegelijk ophalen
    static let concurrency = 3

    /// Is het tijd om te verversen?
    static func dueForRefresh(last: Date?, now: Date, minAge: TimeInterval = refreshAge) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= minAge
    }

    /// Tijdstip om na een mislukte poging te bewaren, zodat `dueForRefresh` na `retryAfterFailure` weer waar is
    static func stampAfterFailure(now: Date, minAge: TimeInterval = refreshAge) -> Date {
        now.addingTimeInterval(-(minAge - retryAfterFailure))
    }

    /// Voert `work` uit voor elk item, hooguit `limit` tegelijk, en geeft de uitkomsten terug in de volgorde van `items`
    /// (nil = niet gestart doordat de taak geannuleerd werd). `work` gooit niet: één mislukt item stopt de rest niet.
    static func mapLimited<T: Sendable, R: Sendable>(_ items: [T], limit: Int,
                                                     work: @escaping @Sendable (T) async -> R) async -> [R?] {
        var out = [R?](repeating: nil, count: items.count)
        guard !items.isEmpty else { return out }
        var iterator = items.enumerated().makeIterator()
        await withTaskGroup(of: (Int, R).self) { group in
            var started = 0
            while started < max(1, limit), let (i, item) = iterator.next() {
                group.addTask { (i, await work(item)) }
                started += 1
            }
            while let (i, result) = await group.next() {
                out[i] = result
                if Task.isCancelled { continue }
                if let (j, item) = iterator.next() { group.addTask { (j, await work(item)) } }
            }
        }
        return out
    }

    /// Een serie met voortgang (half gekeken aflevering) in Verder kijken: genormaliseerde titel, server en (als bekend) jaar
    struct ProgressRef {
        let title: String
        let server: String?
        let year: Int?
        init(title: String, server: String?, year: Int?) { self.title = title; self.server = server; self.year = year }
    }

    /// Blokkeert een lopende aflevering de tegel "Nieuwe aflevering" van deze serie? Zelfde (genormaliseerde) titel en:
    /// dezelfde server, of op een andere server een jaar dat niet duidelijk verschilt (een remake met een ander jaar is een
    /// andere serie). Is een jaar onbekend, dan gaan we uit van dezelfde serie.
    static func blocksNewTile(title: String, server: String?, year: Int?, progress: [ProgressRef]) -> Bool {
        let t = title.lowercased()
        guard !t.isEmpty else { return false }
        for p in progress where p.title.lowercased() == t {
            if let a = server?.lowercased(), let b = p.server?.lowercased(), a == b { return true }
            if let y = year, let py = p.year, abs(y - py) > 1 { continue }
            return true
        }
        return false
    }

    /// Sleutel van een serie voor de tellingen van de banner: "<server>|<serie-id>" (server hoofdletterongevoelig)
    static func countKey(server: String?, series: String) -> String { (server ?? "").lowercased() + "|" + series }

    /// Tekst van de banner: één nieuwe aflevering of meerdere (nil = geen banner)
    enum BannerKind: Equatable { case one, many }
    static func bannerKind(count: Int) -> BannerKind? { count <= 0 ? nil : (count == 1 ? .one : .many) }

    /// Volgorde van Verder kijken: eerst de items met voortgang (laatst bekeken eerst), daarna de tegels "Nieuwe aflevering"
    /// (ook laatst eerst). Een nieuwe tegel komt nooit vóór een item met voortgang, wat zijn datum ook is. De volgorde
    /// binnen een groep is stabiel bij gelijke datum.
    static func continueOrder<T>(_ items: [T], isNew: (T) -> Bool, updated: (T) -> Date) -> [T] {
        let indexed = Array(items.enumerated())
        let sorted = indexed.sorted { a, b in
            let na = isNew(a.element), nb = isNew(b.element)
            if na != nb { return !na }
            let ua = updated(a.element), ub = updated(b.element)
            if ua != ub { return ua > ub }
            return a.offset < b.offset
        }
        return sorted.map { $0.element }
    }
}
