import Foundation

/// Build 229 (1.1.9): zuivere logica (alleen Foundation; getest in de zelftest) voor BingrTV in het gewone profiel.
/// BingrTV heeft GEEN eigen Mijn lijst, voortgang of gezien meer: alles staat in het profiel van het account (en synchroniseert
/// dus mee, ook naar BingrTrack):
///  - Mijn lijst:  `profile.<id>.myList`  krijgt `bingrtv|bingrtv:<serie-uuid>` (video-uuid bij een losse video),
///  - voortgang:   `profile.<id>.progress["bingrtv:<video-uuid>"]` met `playlistID: "bingrtv"`, `show`, `season`, `episode`,
///  - gezien:      `profile.<id>.watched` krijgt `bingrtv|bingrtv:<video-uuid>` (de voortgang van die video valt dan weg).
/// De server-id `bingrtv` is geen echte server: nergens als server openen, tellen of tonen, en een sleutel wordt nooit
/// weggegooid omdat hij niet in de bibliotheek van een server staat.
enum Build229 {
    /// Vaste server-id (kleine letters) in sleutels van Mijn lijst en gezien, en `playlistID` in de voortgang
    static let serverID = "bingrtv"
    /// Vlag: de lokale opslag van build 226-228 is al naar het profiel overgezet
    static let migratedKey = "bingrtv.migrated229"
    /// Waar eerdere builds lokaal bewaarden (Apple / Android / web); na de overzetting leeg
    static let legacyKeys = ["bingrtv.local.v1", "bingrtv_local_v1", "bingr.web.bingrtv.local.v1"]

    // MARK: sleutels

    /// Sleutel in Mijn lijst: `bingrtv|bingrtv:<serie-uuid>`
    static func myListKey(show: String) -> String { serverID + "|" + Build226.itemID(show) }
    /// Sleutel in gezien: `bingrtv|bingrtv:<video-uuid>`
    static func watchedKey(video: String) -> String { serverID + "|" + Build226.itemID(video) }
    /// Sleutel in de voortgang: `bingrtv:<video-uuid>`
    static func progressKey(video: String) -> String { Build226.itemID(video) }

    /// Is dit een sleutel van BingrTV (lijst/gezien `bingrtv|…` of voortgang/item `bingrtv:…`)? Server-id hoofdletterongevoelig.
    static func isBingrTVKey(_ key: String) -> Bool {
        let k = key.lowercased()
        return k.hasPrefix(serverID + "|") || k.hasPrefix(Build226.idPrefix)
    }

    /// Is dit de server-id van BingrTV (geen echte server)?
    static func isServerID(_ sid: String) -> Bool { sid.lowercased() == serverID }

    /// Het uuid uit een sleutel van Mijn lijst of gezien (`bingrtv|bingrtv:<uuid>`); nil = geen BingrTV-sleutel.
    static func uuid(fromListKey key: String) -> String? {
        guard let bar = key.firstIndex(of: "|"), isServerID(String(key[..<bar])) else { return nil }
        let item = String(key[key.index(after: bar)...]).lowercased()
        guard item.hasPrefix(Build226.idPrefix) else { return nil }
        let u = String(item.dropFirst(Build226.idPrefix.count))
        return Build226.isValidUUID(u) ? u : nil
    }

    /// Het video-uuid uit een sleutel van de voortgang (`bingrtv:<uuid>`); nil = geen BingrTV-voortgang.
    static func uuid(fromProgressKey key: String) -> String? {
        let k = key.lowercased()
        guard k.hasPrefix(Build226.idPrefix) else { return nil }
        let u = String(k.dropFirst(Build226.idPrefix.count))
        return Build226.isValidUUID(u) ? u : nil
    }

    // MARK: Mijn lijst

    /// Mijn lijst van BingrTV zoals getoond: alleen series die (nog) in de lijst van `bingrtv` staan, laatst toegevoegd eerst
    /// (`at` uit de sync; gelijk: de volgorde van de serielijst). Een sleutel met het uuid van een afleveringsvideo wijst naar
    /// zijn serie; een onbekende of verborgen serie wordt niet getoond (de sleutel blijft in het profiel staan).
    static func orderedMyList(keys: [String], at: (String) -> Double, items: [Build226.Item],
                              shows: [Build228.Show]) -> [(show: Build228.Show, at: Double)] {
        var best: [String: Double] = [:]
        for k in keys {
            guard let u = uuid(fromListKey: k), let sid = Build228.showID(forUUID: u, items: items, shows: shows) else { continue }
            let t = at(k)
            best[sid] = max(best[sid] ?? -Double.infinity, t)
        }
        var out: [(show: Build228.Show, at: Double, index: Int)] = []
        for (i, s) in shows.enumerated() {
            if let t = best[s.id] { out.append((show: s, at: t, index: i)) }
        }
        out.sort { a, b in a.at != b.at ? a.at > b.at : a.index < b.index }
        return out.map { (show: $0.show, at: $0.at) }
    }

    /// Staat deze serie (uuid) in Mijn lijst?
    static func inMyList(_ keys: Set<String>, show: String) -> Bool {
        keys.contains(myListKey(show: show))
    }

    // MARK: voortgang en gezien (uit het profiel naar de vorm van Build226.Local)

    struct ProgressRow: Equatable {
        var video: String
        var fraction: Double
        var position: Double
        var updated: Double          // timeIntervalSince1970
        var surface: String?         // "live" of "series" als bekend (extra veld), anders nil
    }

    /// De voortgang en het gezien van BingrTV uit het profiel, in dezelfde vorm als de lokale opslag van build 226-228,
    /// zodat Verder kijken (`Build228.continueEntries`) en de detailpagina ongewijzigd werken. Zonder bekend scherm: Series.
    static func localState(progress: [ProgressRow], watched: [String]) -> Build226.Local {
        var l = Build226.Local()
        for r in progress {
            guard r.fraction.isFinite, r.fraction > Build226.minFraction, r.fraction < Build226.watchedFraction else { continue }
            l.progress[r.video] = Build226.Progress(fraction: r.fraction, position: max(r.position, 0),
                                                    surface: r.surface == "live" ? "live" : "series", updated: r.updated)
        }
        var seen = Set<String>()
        for w in watched.sorted() {
            if let v = uuid(fromListKey: w), seen.insert(v).inserted { l.watched.append(v) }
        }
        return l
    }

    /// Wat er met een voortgangsmeting moet gebeuren (zelfde grenzen als `Build226.record`).
    enum Record: Equatable {
        case ignore
        case progress(fraction: Double, position: Double)
        case watched
    }

    static func record(fraction: Double, position: Double, duration: Double) -> Record {
        guard duration >= Build226.minDuration, fraction.isFinite, position.isFinite else { return .ignore }
        if fraction >= Build226.watchedFraction { return .watched }
        if fraction > Build226.minFraction { return .progress(fraction: min(fraction, 0.9499), position: max(position, 0)) }
        return .ignore
    }

    // MARK: extra velden van de voortgang

    /// Extra velden bij een voortgangsregel van BingrTV (naast position/duration/fraction/updatedAt/title).
    struct ProgressExtra: Codable, Hashable {
        var show: String            // serie-uuid, of video-uuid bij een losse video
        var season: Int
        var episode: Int
        var surface: String?        // "live" of "series" (alleen Bingr-apps)
    }

    /// Velden voor de JSON van de voortgang (`playlistID` is de vaste tekst `bingrtv`).
    static func extraJSON(_ e: ProgressExtra) -> [String: Any] {
        var j: [String: Any] = ["playlistID": serverID, "show": e.show, "season": e.season, "episode": e.episode]
        if let s = e.surface { j["surface"] = s }
        return j
    }

    /// De extra velden uit een voortgangsregel; nil als `playlistID` niet `bingrtv` is.
    static func extra(fromJSON j: [String: Any]) -> ProgressExtra? {
        guard let p = j["playlistID"] as? String, isServerID(p) else { return nil }
        let show = ((j["show"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let surface = j["surface"] as? String
        return ProgressExtra(show: show, season: max(Build226.intValue(j["season"]) ?? 1, 1),
                             episode: max(Build226.intValue(j["episode"]) ?? 1, 1),
                             surface: surface == "live" || surface == "series" ? surface : nil)
    }

    /// Titel en extra velden voor de voortgang van een video: bij Series "<serietitel> S1 E2" (een losse video: zijn
    /// titel), bij Live TV de titel van de video. nil = video staat niet (meer) in de lijst.
    static func progressMeta(video: String, surface: String, items: [Build226.Item],
                             shows: [Build228.Show]) -> (title: String, extra: ProgressExtra)? {
        let v = video.lowercased()
        guard let item = items.first(where: { $0.id == v }) else { return nil }
        let sh = shows.first { s in s.episodes.contains { $0.id == v } }
        if surface == "series", let sh {
            let title = sh.loose ? sh.title : sh.title + " S\(item.season) E\(item.episode)"
            return (title: title, extra: ProgressExtra(show: sh.id, season: item.season, episode: item.episode, surface: "series"))
        }
        return (title: item.title, extra: ProgressExtra(show: sh?.id ?? item.id, season: item.season, episode: item.episode,
                                                        surface: "live"))
    }

    // MARK: eenmalige overzetting van de lokale opslag

    struct MigratedProgress: Equatable {
        var video: String
        var progress: Build226.Progress
    }

    struct Migration: Equatable {
        /// Sleutels voor Mijn lijst (`bingrtv|bingrtv:<serie-uuid>`)
        var myList: [String] = []
        /// Sleutels voor gezien (`bingrtv|bingrtv:<video-uuid>`)
        var watched: [String] = []
        var progress: [MigratedProgress] = []
        var isEmpty: Bool { myList.isEmpty && watched.isEmpty && progress.isEmpty }
    }

    /// Wat er van de lokale opslag in het profiel moet komen (nieuwste wint, bestaande sleutels blijven zoals ze zijn):
    /// Mijn lijst alleen series die er nu zijn; gezien en voortgang alleen video's die er nu zijn. Voortgang van een video
    /// die het profiel al als gezien heeft, of waarvan het profiel een nieuwere voortgang heeft, wordt niet overgenomen.
    static func migration(local: Build226.Local, items: [Build226.Item], shows: [Build228.Show],
                          existingProgress: [String: Double], existingWatched: Set<String>,
                          existingMyList: Set<String>) -> Migration {
        var m = Migration()
        let known = Set(items.map { $0.id })
        var seenShow = Set<String>()
        for id in local.myList {
            guard let sid = Build228.showID(forUUID: id, items: items, shows: shows), seenShow.insert(sid).inserted else { continue }
            let k = myListKey(show: sid)
            if !existingMyList.contains(k) { m.myList.append(k) }
        }
        var seenVideo = Set<String>()
        for v in local.watched.map({ $0.lowercased() }).sorted() where known.contains(v) && seenVideo.insert(v).inserted {
            let k = watchedKey(video: v)
            if !existingWatched.contains(k) { m.watched.append(k) }
        }
        for v in local.progress.keys.sorted() {
            guard let p = local.progress[v], known.contains(v), p.fraction > Build226.minFraction,
                  p.fraction < Build226.watchedFraction, !existingWatched.contains(watchedKey(video: v)) else { continue }
            if let at = existingProgress[progressKey(video: v)], at >= p.updated { continue }
            m.progress.append(MigratedProgress(video: v, progress: p))
        }
        return m
    }
}
