import Foundation

/// Build 221 (1.1.7): Mijn lijst ↔ Trakt-kijklijst ("Beginnen met kijken") ↔ BingrTrack, en de knop Mijn lijst over
/// server-id's heen. Zuivere logica (geen UI, geen netwerk); het contract staat in docs/SYNC221.md en is gelijk op
/// Apple, Android en de webspeler.

// MARK: - Titel-identiteit

/// Eén titel op TMDB-id en soort.
struct ListEntry221: Hashable, Codable, Sendable {
    var tmdb: Int
    var isShow: Bool

    /// Voor het bewaren van de laatst gesynchroniseerde stand: "m123" / "s123"
    var code: String { (isShow ? "s" : "m") + String(tmdb) }
    init(tmdb: Int, isShow: Bool) { self.tmdb = tmdb; self.isShow = isShow }
    init?(code: String) {
        guard let f = code.first, f == "m" || f == "s", let n = Int(code.dropFirst()), n > 0 else { return nil }
        self.init(tmdb: n, isShow: f == "s")
    }
}

enum ListSync221 {
    // MARK: sleutels

    static let movieMark = "tmdb-movie-"
    static let showMark = "tmdb-tv-"
    /// Vaste server-id als er geen enkele server bekend is (elke app toont een tmdb-sleutel via TMDB, ongeacht de server-id)
    static let fallbackServerID = "00000000-0000-0000-0000-000000000000"

    /// Item-id van een Mijn lijst-sleutel (`<server-id>|<item>`)
    static func item(of key: String) -> String? {
        guard let bar = key.firstIndex(of: "|") else { return nil }
        return String(key[key.index(after: bar)...])
    }

    /// `tmdb-movie-123` / `tmdb-tv-123` (met of zonder server-id) → entry
    static func tmdbEntry(ofItem item: String) -> ListEntry221? {
        if item.hasPrefix(movieMark), let n = Int(item.dropFirst(movieMark.count)), n > 0 { return ListEntry221(tmdb: n, isShow: false) }
        if item.hasPrefix(showMark), let n = Int(item.dropFirst(showMark.count)), n > 0 { return ListEntry221(tmdb: n, isShow: true) }
        return nil
    }

    static func itemID(_ e: ListEntry221) -> String { (e.isShow ? showMark : movieMark) + String(e.tmdb) }
    static func key(server: String, _ e: ListEntry221) -> String { server + "|" + itemID(e) }

    /// Server-id voor een nieuwe tmdb-sleutel: eerst een die al in Mijn lijst voorkomt (bij voorkeur van een tmdb-sleutel),
    /// anders de open/hoofdserver, anders de vaste UUID.
    static func serverForNewKeys(existing keys: Set<String>, open: String?) -> String {
        var fromAny: String?
        for k in keys.sorted() where !Build229.isBingrTVKey(k) {   // build 229
            guard let bar = k.firstIndex(of: "|") else { continue }
            let sid = String(k[..<bar])
            if let it = item(of: k), tmdbEntry(ofItem: it) != nil { return sid }
            if fromAny == nil { fromAny = sid }
        }
        return fromAny ?? open ?? fallbackServerID
    }

    // MARK: Mijn lijst → entries

    /// De entry van een sleutel: tmdb-sleutel, anders het TMDB-id uit de catalogmeta of de bibliotheek (`lookup`
    /// geeft voor een sleutel het TMDB-id en of het een serie is). Zonder bekend TMDB-id: nil (doet niet mee).
    static func entry(forKey key: String, lookup: (String) -> ListEntry221?) -> ListEntry221? {
        guard let it = item(of: key) else { return nil }
        return tmdbEntry(ofItem: it) ?? lookup(key)
    }

    /// Alle sleutels van deze titel in Mijn lijst, onder welke server-id dan ook (voor de knop en voor verwijderen).
    static func keys(in myList: Set<String>, of e: ListEntry221, lookup: (String) -> ListEntry221?) -> Set<String> {
        var out = Set<String>()
        for k in myList where entry(forKey: k, lookup: lookup) == e { out.insert(k) }
        return out
    }

    // MARK: het plan

    struct Plan: Equatable {
        var addToList: Set<ListEntry221> = []
        var removeFromList: Set<ListEntry221> = []
        var addToTrakt: Set<ListEntry221> = []
        var removeFromTrakt: Set<ListEntry221> = []
        var isEmpty: Bool { addToList.isEmpty && removeFromList.isEmpty && addToTrakt.isEmpty && removeFromTrakt.isEmpty }
    }

    /// `trakt` = kijklijst, `list` = Mijn lijst, `synced` = stand na de vorige geslaagde sync (nil = eerste keer: samenvoegen).
    static func plan(trakt t: Set<ListEntry221>, list l: Set<ListEntry221>, synced s: Set<ListEntry221>?) -> Plan {
        guard let s else { return Plan(addToList: t.subtracting(l), addToTrakt: l.subtracting(t)) }
        return Plan(addToList: t.subtracting(s).subtracting(l),
                    removeFromList: s.subtracting(t).intersection(l),
                    addToTrakt: l.subtracting(s).subtracting(t),
                    removeFromTrakt: s.subtracting(l).intersection(t))
    }

    /// Nieuwe `synced` na het toepassen. Wat Trakt niet aannam (`failedAdd`) staat er niet in (volgende ronde opnieuw);
    /// een mislukte verwijdering (`failedRemove`) blijft staan, zodat hij opnieuw geprobeerd wordt.
    static func nextSynced(trakt t: Set<ListEntry221>, plan p: Plan, failedAdd: Set<ListEntry221> = [],
                           failedRemove: Set<ListEntry221> = []) -> Set<ListEntry221> {
        var n = t.union(p.addToTrakt.subtracting(failedAdd)).union(p.addToList)
        n.subtract(p.removeFromList)
        n.subtract(p.removeFromTrakt.subtracting(failedRemove))
        return n
    }

    // MARK: bewaren van `synced`

    static func encode(_ s: Set<ListEntry221>) -> [String] { s.map(\.code).sorted() }
    static func decode(_ codes: [String]) -> Set<ListEntry221> { Set(codes.compactMap { ListEntry221(code: $0) }) }
}

// MARK: - Voor jou en Populair met Trakt

enum TraktRows221 {
    /// Rij Populair: minder dan dit aantal titels = rij weglaten
    static let minPopular = 4
    static let maxPopular = 20

    /// Films en series afwisselend (eerst een film), zonder dubbelen, hooguit `limit`.
    static func interleave<T: Hashable>(_ movies: [T], _ shows: [T], limit: Int) -> [T] {
        var out: [T] = [], seen = Set<T>()
        var i = 0
        while out.count < limit && (i < movies.count || i < shows.count) {
            if i < movies.count, seen.insert(movies[i]).inserted { out.append(movies[i]) }
            if out.count < limit, i < shows.count, seen.insert(shows[i]).inserted { out.append(shows[i]) }
            i += 1
        }
        return out
    }
}
