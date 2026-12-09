import Foundation

/// Build 228 (1.1.9): zuivere logica (alleen Foundation; getest in de zelftest) voor BingrTV met series en afleveringen.
/// Het beheer maakt een SERIE (titel, beschrijving, cover, poster) met video's als afleveringen (seizoen + aflevering);
/// elke video staat in Live TV (zender), in Series (aflevering) of in beide. Een video zonder serie blijft in Series een
/// losse "serie met één aflevering" (zoals in build 227, met het uuid van de video).
/// 1) de series uit het antwoord van `{"action":"list","v":2}` en het samenstellen van de kaarten in Series/Home,
/// 2) zichtbaarheid per plek (Live TV: minstens één zender; Series/Home: minstens één serie),
/// 3) id's van afleveringen, links naar een serie of video, Verder kijken per serie.
enum Build228 {
    // MARK: lijst van de server (v2)

    /// Een serie uit het antwoord van de server
    struct SeriesInfo: Equatable {
        var id: String
        var title: String
        var description: String
        var cover: URL
        var poster: URL? = nil
        var sort: Int
    }

    /// Een kaart in Series en op Home: een echte serie, of een losse video (serie met één aflevering).
    struct Show: Equatable {
        var id: String            // serie-uuid, of video-uuid bij een losse video
        var title: String
        var description: String
        var cover: URL
        var poster: URL?
        var sort: Int
        /// Afleveringen gesorteerd op seizoen, aflevering, volgorde
        var episodes: [Build226.Item]
        /// Losse video (geen serie in het beheer)
        var loose: Bool

        /// Series (rij, detail, Mijn lijst) toont de poster, anders de cover
        var seriesPoster: URL { poster ?? cover }
    }

    /// Zenders voor Live TV: alle video's met `live`.
    static func channels(_ items: [Build226.Item]) -> [Build226.Item] { items.filter { $0.live } }

    /// De kaarten voor Series en Home. `series` nil = oud antwoord (zonder `series`): elke video is een losse serie.
    /// Een video in een serie die niet (meer) in het antwoord staat valt weg (de serie is verborgen of leeg).
    /// Series en losse video's staan door elkaar op `sort` (gelijk: series eerst, anders de volgorde van de server).
    static func shows(items: [Build226.Item], series: [SeriesInfo]?) -> [Show] {
        let known = Set((series ?? []).map { $0.id })
        var byseries: [String: [(Int, Build226.Item)]] = [:]
        var loose: [Build226.Item] = []
        for (n, i) in items.enumerated() where i.inSeries {
            if let sid = i.seriesID {
                if known.contains(sid) { byseries[sid, default: []].append((n, i)) }
            } else {
                loose.append(i)
            }
        }
        var out: [Show] = []
        for s in series ?? [] {
            guard let list = byseries[s.id], !list.isEmpty else { continue }
            let eps = list.sorted { a, b in
                if a.1.season != b.1.season { return a.1.season < b.1.season }
                if a.1.episode != b.1.episode { return a.1.episode < b.1.episode }
                if a.1.sort != b.1.sort { return a.1.sort < b.1.sort }
                return a.0 < b.0
            }.map { $0.1 }
            out.append(Show(id: s.id, title: s.title, description: s.description, cover: s.cover, poster: s.poster,
                            sort: s.sort, episodes: eps, loose: false))
        }
        for i in loose {
            out.append(Show(id: i.id, title: i.title, description: i.description, cover: i.cover, poster: i.poster,
                            sort: i.sort, episodes: [i], loose: true))
        }
        // stabiel op sort: de volgorde in `out` (series eerst, dan losse video's, elk in de volgorde van de server) beslist bij gelijk
        return out.enumerated().sorted { a, b in
            a.element.sort != b.element.sort ? a.element.sort < b.element.sort : a.offset < b.offset
        }.map { $0.element }
    }

    // MARK: zichtbaarheid per plek

    enum Spot { case live, series, any }

    /// Zoals `Build226.isVisible` (schakelaar aan, minstens één server, geen kinderprofiel) en daarbovenop per plek:
    /// Live TV heeft minstens één zender nodig, Series en Home minstens één serie; `any` = een van beide.
    static func isVisible(spot: Spot, enabled: Bool, serverCount: Int, restrictedProfile: Bool,
                          channelCount: Int, showCount: Int) -> Bool {
        let n: Int
        switch spot {
        case .live: n = channelCount
        case .series: n = showCount
        case .any: n = channelCount + showCount
        }
        return Build226.isVisible(enabled: enabled, serverCount: serverCount, restrictedProfile: restrictedProfile, itemCount: n)
    }

    // MARK: id's

    /// Id van een aflevering: `bingrtv:<serie of video-uuid>:<video-uuid>`.
    static func episodeID(show: String, video: String) -> String {
        Build226.idPrefix + show.lowercased() + ":" + video.lowercased()
    }

    /// Het video-uuid uit het id van een aflevering; nil bij een ander id (ook het oude `bingrtv:<uuid>:1`).
    static func videoUUID(fromEpisodeID id: String) -> String? {
        guard Build226.isOwnID(id) else { return nil }
        let parts = id.dropFirst(Build226.idPrefix.count).split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, isValidUUID(parts[1]) else { return nil }
        return parts[1]
    }

    /// Een uuid in de vorm 8-4-4-4-12 hexadecimale tekens (zoals `Build226.isValidUUID`).
    static func isValidUUID(_ s: String) -> Bool { Build226.isValidUUID(s) }

    /// Welke kaart hoort bij een uuid uit een link of Mijn lijst: een serie-uuid, het uuid van een losse video, of het
    /// uuid van een video die een aflevering van een serie is (dan de serie). nil = onbekend of niet te zien in Series.
    static func showID(forUUID uuid: String, items: [Build226.Item], shows: [Show]) -> String? {
        let u = uuid.lowercased()
        if shows.contains(where: { $0.id == u }) { return u }
        if let i = items.first(where: { $0.id == u }), let sid = i.seriesID, shows.contains(where: { $0.id == sid }) { return sid }
        return nil
    }

    /// Alle id's die lokaal bewaard mogen blijven: video's (voortgang, gezien) en kaarten (Mijn lijst).
    static func validKeys(items: [Build226.Item], shows: [Show]) -> Set<String> {
        Set(items.map { $0.id }).union(shows.map { $0.id })
    }

    // MARK: Verder kijken (per serie)

    struct ContinueEntry: Equatable {
        var item: Build226.Item          // de video (aflevering) die hervat wordt
        var show: Show?                  // de serie waar hij bij hoort (surface "series")
        var surface: String              // "live" of "series": waar hij nu hervat wordt
        var progress: Build226.Progress

        /// Titel: bij Series de serie, bij Live TV de video zelf
        var title: String { surface == "series" ? (show?.title ?? item.title) : item.title }
        /// Poster: bij Series de serie-poster, bij Live TV de 16:9-cover
        var artwork: URL { surface == "series" ? (show?.seriesPoster ?? item.cover) : item.cover }
        /// "S1 E2" alleen bij een echte serie
        var showsEpisode: Bool { surface == "series" && (show.map { !$0.loose } ?? false) }
        /// Id van de tegel
        var key: String { Build226.idPrefix + (surface == "series" ? (show?.id ?? item.id) : item.id) }
    }

    /// Minuten die nog over zijn van een video (afgeleid van positie en voortgang).
    static func minutesLeft(_ p: Build226.Progress) -> Int {
        let total = p.position / max(p.fraction, 0.01)
        return Int(max(0.0, total - p.position) / 60.0)
    }

    /// Verder kijken: één tegel per serie (de laatst bekeken aflevering) en per zender-video; laatst bekeken eerst.
    /// Een aflevering die niet meer in een serie staat, hervat als zender als hij nog live is; anders valt hij weg.
    static func continueEntries(_ s: Build226.Local, items: [Build226.Item], shows: [Show],
                                limit: Int = Build226.maxContinue) -> [ContinueEntry] {
        var byID: [String: Build226.Item] = [:]
        for i in items where byID[i.id] == nil { byID[i.id] = i }
        var showOf: [String: Show] = [:]
        for sh in shows { for e in sh.episodes where showOf[e.id] == nil { showOf[e.id] = sh } }
        var out: [ContinueEntry] = []
        var seen = Set<String>()
        for e in Build226.continueList(s, valid: Set(byID.keys), limit: Int.max) {
            guard let item = byID[e.item] else { continue }
            let sh = showOf[item.id]
            let surface: String
            if e.progress.surface == "series", sh != nil { surface = "series" }
            else if item.live { surface = "live" }
            else if sh != nil { surface = "series" }
            else { continue }
            let entry = ContinueEntry(item: item, show: surface == "series" ? sh : nil, surface: surface, progress: e.progress)
            guard seen.insert(entry.key).inserted else { continue }
            out.append(entry)
            if out.count >= max(limit, 0) { break }
        }
        return out
    }

    /// Mijn lijst: de kaarten die er nog zijn, laatst toegevoegd eerst (opgeslagen onder het serie-uuid, of het
    /// video-uuid van een losse video; zo ook de lijst van build 227).
    static func myListShows(_ s: Build226.Local, shows: [Show]) -> [Show] {
        s.myList.compactMap { id in shows.first { $0.id == id } }
    }

    /// Alle video-uuid's waarvan de voortgang weg moet als een tegel uit Verder kijken gehaald wordt:
    /// bij een serie alle afleveringen, anders alleen de video.
    static func progressIDsToRemove(_ e: ContinueEntry) -> [String] {
        e.surface == "series" ? (e.show?.episodes.map { $0.id } ?? [e.item.id]) : [e.item.id]
    }

    // MARK: de volgende aflevering

    /// De aflevering na deze in dezelfde serie (ook over seizoenen heen); nil = laatste of onbekend.
    static func nextEpisode(after video: String, in show: Show) -> Build226.Item? {
        guard let i = show.episodes.firstIndex(where: { $0.id == video.lowercased() }), i + 1 < show.episodes.count else { return nil }
        return show.episodes[i + 1]
    }
}
