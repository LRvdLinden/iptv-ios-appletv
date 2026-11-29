import Foundation

/// Build 200 (versie 1.1.3): "bekeken" klopt met nieuwe afleveringen en geldt over alle servers.
/// Pure logica, alleen Foundation (de zelftest compileert dit bestand los van de app).
///
/// - Een serie telt alleen als bekeken (vinkje) zolang er geen nieuwe, onbekeken aflevering is: de vlag `w:s:` is op het
///   moment van kijken gezet en wist niets van afleveringen die later bijkwamen (afleveringen laden lui).
/// - Dezelfde titel op een andere server heeft soms geen jaar (of een ander jaar) in zijn titel. De sleutel
///   `w:m:t:<titel>|<jaar>` moet dan toch matchen: jaar 0 (onbekend) hoort bij elk jaar van dezelfde genormaliseerde titel.
enum Build200 {

    /// Vinkje "bekeken" van een serie: de vlag telt alleen zolang er geen nieuwe, onbekeken aflevering is
    /// (`newCount` = aantal ongeziene gewone afleveringen na de laatst gekeken aflevering, Build195.newCount).
    static func seriesShownWatched(flag: Bool, newCount: Int) -> Bool { flag && newCount <= 0 }

    /// Wis de vlag als er een gewone aflevering is die niet bekeken is (de vlag is dan verouderd)
    static func flagIsStale(regularWatched: [Bool]) -> Bool { regularWatched.contains(false) }

    /// "w:m:t:norm|2020" / "w:s:t:norm|2020" / "w:e:t:norm|2020|1-2" → (kop tot en met de titel, jaar, rest)
    static func splitTitleKey(_ k: String) -> (head: String, year: Int, tail: String)? {
        guard k.hasPrefix("w:m:t:") || k.hasPrefix("w:s:t:") || k.hasPrefix("w:e:t:") else { return nil }
        let parts = k.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, !parts[0].isEmpty, let y = Int(parts[1]), y >= 0, y < 10_000 else { return nil }
        let tail = parts.dropFirst(2).map { "|" + $0 }.joined()
        return (parts[0], y, tail)
    }

    /// Extra sleutels die al in `set` staan en bij dezelfde titel op een andere server horen: een sleutel zonder jaar
    /// (`|0`) bij een zoekvraag mét jaar, en bij een zoekvraag zonder jaar elke sleutel van dezelfde titel met een jaar.
    /// Alleen sleutels die echt in de set staan worden teruggegeven (veilig om aan lezen én uitvinken toe te voegen).
    static func extraKeys(_ keys: [String], in set: Set<String>) -> [String] {
        guard !set.isEmpty else { return [] }
        var out: [String] = []
        var scanned: [(head: String, tail: String)] = []
        for k in keys {
            guard let p = splitTitleKey(k) else { continue }
            if p.year > 0 {
                let z = p.head + "|0" + p.tail
                if set.contains(z) { out.append(z) }
            } else { scanned.append((p.head + "|", p.tail)) }
        }
        guard !scanned.isEmpty else { return out }
        for s in set {
            for q in scanned where s.hasPrefix(q.head) {
                if let p = splitTitleKey(s), p.tail == q.tail, p.year > 0 { out.append(s) }
            }
        }
        return out
    }

    /// Show-vormen (`t:<norm>|<jaar>`) die bij dezelfde serie op een andere server horen, voor het tellen van bekeken
    /// afleveringen: jaar ±1 en zonder jaar; bij een vorm zonder jaar elke vorm van `known` met dezelfde titel.
    static func expandForms<C: Collection>(_ forms: [String], known: C) -> [String] where C.Element == String {
        var out: [String] = []
        for f in forms {
            out.append(f)
            guard f.hasPrefix("t:") else { continue }
            let parts = f.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, let y = Int(parts[1]), y >= 0, y < 10_000 else { continue }
            if y > 0 {
                out.append(parts[0] + "|0")
                out.append(parts[0] + "|" + String(y - 1))
                out.append(parts[0] + "|" + String(y + 1))
            } else {
                for k in known where k.hasPrefix(parts[0] + "|") && k != f { out.append(k) }
            }
        }
        return out
    }

    // MARK: serie-detailpagina: seizoenstatus en voortgang

    /// Status van een seizoen in de seizoenkeuze
    enum SeasonStatus: Equatable {
        case notStarted
        case partial(watched: Int, total: Int)
        case complete
    }

    /// Status uit het aantal bekeken en het aantal afleveringen van een seizoen (zonder afleveringen: nog niet gekeken)
    static func seasonStatus(watched: Int, total: Int) -> SeasonStatus {
        guard total > 0, watched > 0 else { return .notStarted }
        return watched >= total ? .complete : .partial(watched: watched, total: total)
    }

    /// Vulling van de ene voortgangsbalk (0...1)
    static func seasonFraction(watched: Int, total: Int) -> Double {
        guard total > 0 else { return 0 }
        return min(max(Double(watched) / Double(total), 0), 1)
    }
}
