import Foundation

/// Build 195 (versie 1.1.3), regel aangepast in build 196: Verder kijken toont een nieuwe aflevering als volgende, voor een
/// serie in Mijn lijst waar je aan begonnen bent. Pure logica, alleen Foundation (de zelftest compileert dit bestand los van de app).
///
/// Regels (gelijk aan Android, `Build195Logic.kt`, en de webspeler):
/// - alleen series in Mijn lijst van het actieve profiel (`inList`); gaat de serie uit de lijst, dan verdwijnt de tegel;
/// - minstens één gewone aflevering (seizoen 1+) gekeken; specials (seizoen 0) tellen niet mee en komen nooit als tegel;
/// - "bij zijn" is vanaf build 196 geen voorwaarde meer: overgeslagen of nooit afgevinkte afleveringen vóór de laatst
///   gekeken aflevering doen er niet toe;
/// - de tegel is de eerste ongeziene gewone aflevering NA de laatst gekeken gewone aflevering, op seizoen en nummer
///   (staat er niets na de laatst gekeken aflevering, dan geen tegel);
/// - heeft de serie al een voortgangstegel (half gekeken aflevering), dan geen tweede tegel;
/// - handmatig weggehaald: pas weer een tegel bij een nieuwere aflevering dan de weggehaalde.
enum Build195 {

    struct Ep: Equatable {
        let id: String
        let season: Int
        let number: Int
        let watched: Bool
        init(id: String, season: Int, number: Int, watched: Bool) {
            self.id = id; self.season = season; self.number = number; self.watched = watched
        }
    }

    /// Sleutel van een aflevering ("1-5"), zoals bij het weghalen bewaard
    static func key(season: Int, number: Int) -> String { "\(season)-\(number)" }

    /// Label op de tegel, bijv. "S1E5"
    static func code(season: Int, number: Int) -> String { "S\(season)E\(number)" }

    /// (seizoen, nummer) uit een sleutel
    static func parse(_ key: String) -> (season: Int, number: Int)? {
        let p = key.split(separator: "-", omittingEmptySubsequences: false)
        guard p.count == 2, let s = Int(p[0]), let n = Int(p[1]) else { return nil }
        return (s, n)
    }

    /// De nieuwe aflevering om voor te stellen, of nil
    static func nextNew(episodes: [Ep], inList: Bool, hasProgress: Bool, dismissed: String?) -> Ep? {
        guard inList, !hasProgress else { return nil }
        // gewone afleveringen op volgorde; dubbele (seizoen, nummer) één keer, een gekeken versie wint
        var seen: [String: Ep] = [:]
        for e in episodes where e.season > 0 {
            let k = key(season: e.season, number: e.number)
            if let old = seen[k] { if !old.watched && e.watched { seen[k] = e } } else { seen[k] = e }
        }
        let regular = seen.values.sorted { ($0.season, $0.number) < ($1.season, $1.number) }
        guard let last = regular.lastIndex(where: { $0.watched }) else { return nil }
        // build 196: alleen wat NA de laatst gekeken aflevering komt telt; overgeslagen afleveringen ervoor niet
        guard last + 1 < regular.count else { return nil }
        let next = regular[last + 1]
        if isDismissed(season: next.season, number: next.number, dismissed: dismissed) { return nil }
        return next
    }

    /// Build 196: aantal ongeziene gewone afleveringen NA de laatst gekeken gewone aflevering (voor de rode banner
    /// "Nieuwe aflevering(en)" op de cover). Zelfde regel als `nextNew`, maar zonder lijst-, voortgang- en weghaal-regel;
    /// 0 als er geen gewone aflevering gekeken is of er niets nieuws is. Specials (seizoen 0) tellen niet mee.
    static func newCount(episodes: [Ep]) -> Int {
        var seen: [String: Ep] = [:]
        for e in episodes where e.season > 0 {
            let k = key(season: e.season, number: e.number)
            if let old = seen[k] { if !old.watched && e.watched { seen[k] = e } } else { seen[k] = e }
        }
        let regular = seen.values.sorted { ($0.season, $0.number) < ($1.season, $1.number) }
        guard let last = regular.lastIndex(where: { $0.watched }) else { return 0 }
        return regular[(last + 1)...].filter { !$0.watched }.count
    }

    /// Is deze aflevering (of een nieuwere dan de weggehaalde niet) weggehaald? Alleen een nieuwere aflevering brengt de tegel terug.
    static func isDismissed(season: Int, number: Int, dismissed: String?) -> Bool {
        guard let d = dismissed.flatMap(parse) else { return false }
        return (season, number) <= (d.season, d.number)
    }
}
