import Foundation
import CoreGraphics

/// Build 226 (1.1.9): zuivere logica (alleen Foundation; getest in de zelftest) voor BingrTV, de eigen content van Bingr
/// (mp4 + cover op bingrtv.bingr.online, lijst via de Supabase-functie `bingrtv`).
/// 1) de lijst van de server inlezen (alleen https-links van bingr.online) en de juiste mp4 kiezen (lichte modus: 1080p),
/// 2) wanneer BingrTV zichtbaar is (aan, minstens één server, geen kinderprofiel) en wanneer de lijst ververst moet worden,
/// 3) de anonieme afspeelsessie (start, elke 60 s kijktijd, stop) en het watermerk rechtsboven in de speler.
/// BingrTV hoort bij geen enkele aanbiedercatalogus: niets hiervan komt in de vingerafdrukken van `Build225`.
enum Build226 {
    // MARK: ids

    /// Begin van elk id van een BingrTV-item (`bingrtv:<uuid>`); bewust zonder `|`, dat is het scheidingsteken van sleutels.
    static let idPrefix = "bingrtv:"
    /// Naam van de categorie in Live TV en Series
    static let categoryName = "BingrTV"

    static func itemID(_ uuid: String) -> String { idPrefix + uuid.lowercased() }
    static func isOwnID(_ id: String) -> Bool { id.hasPrefix(idPrefix) }

    /// Het item-uuid uit een id van een kanaal (`bingrtv:<uuid>`) of aflevering (`bingrtv:<uuid>:1`); nil = geen BingrTV-id.
    static func uuid(fromID id: String) -> String? {
        guard isOwnID(id) else { return nil }
        let rest = id.dropFirst(idPrefix.count)
        let u = rest.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return u.isEmpty ? nil : u
    }

    /// Welk item en welk scherm bij een afspeelsessie hoort (hangt aan het afspeelbare item, voor het watermerk en de sessie).
    struct Tag: Hashable {
        var item: String      // uuid van het BingrTV-item (kleine letters)
        var surface: String   // "live" of "series"
    }

    // MARK: lijst van de server

    struct Item: Equatable {
        var id: String
        var title: String
        var description: String
        var cover: URL
        var video: URL
        var videoHd: URL?
        /// Optionele 2:3-poster voor Series; zonder poster geldt de 16:9-cover
        var poster: URL? = nil
        var sort: Int
        /// Build 228: de video is een zender in Live TV
        var live: Bool = true
        /// Build 228: de video staat in Series (als aflevering van `seriesID`, of als losse serie zonder `seriesID`)
        var inSeries: Bool = true
        var seriesID: String? = nil
        var season: Int = 1
        var episode: Int = 1

        /// Series (rij, detail, Mijn lijst) toont de poster, anders de cover; Live TV gebruikt altijd `cover`
        var seriesPoster: URL { poster ?? cover }
    }

    struct Listing: Equatable {
        var items: [Item]
        /// Geldigheid van de links in seconden
        var ttl: TimeInterval
        /// Build 228: de series uit een v2-antwoord; nil = oud antwoord zonder `series` (elke video is dan een losse serie)
        var series: [Build228.SeriesInfo]? = nil
    }

    static let defaultTTL: TimeInterval = 21_600
    static let minTTL: TimeInterval = 300

    /// Alleen https-links naar bingr.online (de server ondertekent ze; een andere host nemen we nooit over).
    static func safeURL(_ s: Any?) -> URL? {
        guard let s = s as? String, let u = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)),
              u.scheme?.lowercased() == "https", let h = u.host?.lowercased(),
              h == "bingr.online" || h.hasSuffix(".bingr.online") else { return nil }
        return u
    }

    /// Antwoord van `{"action":"list"}`. Items zonder id, titel, cover of video vallen weg; dubbele id's één keer; de volgorde
    /// van de server blijft (sort, daarna nieuwste eerst). nil = geen geldig antwoord (dan blijft de oude lijst staan).
    static func parseList(_ data: Data) -> Listing? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], o["ok"] as? Bool == true,
              let raw = o["items"] as? [[String: Any]] else { return nil }
        var seen = Set<String>()
        var out: [Item] = []
        for j in raw {
            guard let id = (j["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !id.isEmpty,
                  seen.insert(id).inserted,
                  let title = (j["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                  let cover = safeURL(j["cover"]), let video = safeURL(j["video"]) else { continue }
            let desc = (j["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let sort = (j["sort"] as? Int) ?? Int((j["sort"] as? Double) ?? 100)
            let live = (j["live"] as? Bool) ?? true
            let inSeries = (j["inSeries"] as? Bool) ?? true
            guard live || inSeries else { continue }
            var sid = (j["seriesId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if sid?.isEmpty == true { sid = nil }
            let season = min(max(intValue(j["season"]) ?? 1, 1), 99)
            let episode = min(max(intValue(j["episode"]) ?? 1, 1), 9999)
            out.append(Item(id: id, title: title, description: desc, cover: cover, video: video,
                            videoHd: safeURL(j["videoHd"]), poster: safeURL(j["poster"]), sort: sort,
                            live: live, inSeries: inSeries, seriesID: sid, season: season, episode: episode))
        }
        var series: [Build228.SeriesInfo]? = nil
        if let rawSeries = o["series"] as? [[String: Any]] {
            var seenS = Set<String>()
            var list: [Build228.SeriesInfo] = []
            for j in rawSeries {
                guard let id = (j["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !id.isEmpty,
                      seenS.insert(id).inserted,
                      let title = (j["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                      let cover = safeURL(j["cover"]) else { continue }
                let desc = (j["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                list.append(Build228.SeriesInfo(id: id, title: title, description: desc, cover: cover,
                                                poster: safeURL(j["poster"]), sort: intValue(j["sort"]) ?? 100))
            }
            series = list
        }
        let ttl = (o["ttl"] as? Double) ?? defaultTTL
        return Listing(items: out, ttl: min(max(ttl, minTTL), 86_400), series: series)
    }

    /// Een getal uit JSON (Int of Double)
    static func intValue(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double, d.isFinite { return Int(d) }
        return nil
    }

    /// Welke mp4: op een licht apparaat (Apple TV HD, Apple TV 4K 1e generatie, lichte modus) de 1080p-variant als die er is.
    static func pickVideo(_ item: Item, light: Bool) -> URL {
        light ? (item.videoHd ?? item.video) : item.video
    }

    // MARK: zichtbaarheid en verversen

    /// BingrTV is alleen te zien als de schakelaar aan staat, er minstens één server is toegevoegd, het profiel geen
    /// kinderprofiel (of ander streng leeftijdsfilter) is en er iets te tonen is.
    static func isVisible(enabled: Bool, serverCount: Int, restrictedProfile: Bool, itemCount: Int) -> Bool {
        enabled && serverCount >= 1 && !restrictedProfile && itemCount > 0
    }

    /// De links verlopen na `ttl`; ruim daarvoor al opnieuw ophalen. Zonder eerdere keer of bij een klok die terugsprong: ja.
    static func isStale(fetchedAt: Date?, ttl: TimeInterval, now: Date, margin: TimeInterval = 600) -> Bool {
        guard let at = fetchedAt, at <= now else { return true }
        return now.timeIntervalSince(at) >= max(ttl - margin, 60)
    }

    /// Na een fout op een link hooguit zo vaak per sessie een nieuwe lijst ophalen en opnieuw starten (403 = link verlopen).
    static let maxLinkRetries = 1

    // MARK: afspeelsessie

    /// `device` voor de server: alleen letters, cijfers, spatie en `, . - _`, hooguit 40 tekens (de server kapt ook af).
    static func sanitizeDevice(_ s: String) -> String {
        let ok = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 ,.-_")
        let t = String(s.filter { ok.contains($0) }).trimmingCharacters(in: .whitespaces)
        let cut = String(t.prefix(40)).trimmingCharacters(in: .whitespaces)
        return cut.isEmpty ? "unknown" : cut
    }

    static let platforms: Set<String> = ["ios", "ipados", "tvos", "macos"]

    /// JSON voor `{"action":"event"}`: anoniem (geen account, e-mail of IP). nil bij een onbruikbaar platform of surface.
    static func eventBody(session: String, item: String, surface: String, platform: String, device: String,
                          seconds: Int) -> [String: Any]? {
        guard !session.isEmpty, !item.isEmpty, surface == "live" || surface == "series", platforms.contains(platform) else { return nil }
        return ["action": "event", "session": session, "item": item, "surface": surface, "platform": platform,
                "device": sanitizeDevice(device), "seconds": max(0, seconds)]
    }

    /// Kijktijd van één afspeelsessie: telt seconden dat er echt gespeeld wordt en zegt wanneer er een bericht verstuurd moet
    /// worden: bij de start (0 s), elke 60 s kijktijd en bij het stoppen (alleen als er sinds het laatste bericht iets bij kwam).
    struct WatchClock: Equatable {
        static let interval = 60
        private(set) var seconds = 0
        private(set) var lastSent = 0
        private(set) var startSent = false

        /// Een seconde voorbij. true = nu een bericht sturen (en daarna `sent()` aanroepen).
        mutating func tick(playing: Bool) -> Bool {
            guard playing else { return false }
            seconds += 1
            return seconds - lastSent >= Self.interval
        }
        mutating func sent() { lastSent = seconds; startSent = true }
        /// Moet bij stoppen nog een bericht? Ook als de start nog niet verstuurd was.
        var needsStop: Bool { !startSent || seconds > lastSent }
    }


    // MARK: Home en Live TV (build 227)

    /// Plek van de rij BingrTV op Home: direct boven Nieuw op Bingr; staat die rij er niet, dan na Mijn lijst, anders na
    /// Verder kijken, anders bovenaan.
    static func homeRowIndex(streaming: Int?, mylist: Int?, continueIndex: Int?) -> Int {
        if let s = streaming { return s }
        if let m = mylist { return m + 1 }
        return continueIndex.map { $0 + 1 } ?? 0
    }

    /// Staat de eerste BingrTV-zender vastgepind bovenaan een Live TV-categorie? Alleen als BingrTV zichtbaar is, niet in
    /// de BingrTV-categorie zelf en niet bij zoeken (daar telt hij niet dubbel).
    static func pinsFirstChannel(visible: Bool, inBingrTVCategory: Bool, searching: Bool) -> Bool {
        visible && !inBingrTVCategory && !searching
    }

    /// Build 230: de video's in de Live TV-gids, oud naar nieuw: eerst `sort` oplopend, bij gelijke `sort` de omgekeerde
    /// serverlijst (de server geeft de nieuwste eerst).
    static func guideOrder(_ items: [Item]) -> [Item] {
        items.enumerated().sorted { a, b in
            a.element.sort != b.element.sort ? a.element.sort < b.element.sort : a.offset > b.offset
        }.map { $0.element }
    }

    /// Build 230: BingrTV is één zender met een nagebootst dagschema (zoals een echte zender): de (al geordende) video's
    /// krijgen elk een even lang blok van de dag, in volgorde; het laatste blok loopt door tot het einde van de dag.
    struct Slot: Equatable {
        var index: Int
        var start: Date
        var end: Date
    }
    static func schedule(count n: Int, dayStart: Date, nextDayStart: Date) -> [Slot] {
        guard n > 0, nextDayStart > dayStart else { return [] }
        let minutes = max(1, 1440 / n)
        return (0..<n).map { k in
            let s = dayStart.addingTimeInterval(Double(k * minutes) * 60)
            let e = k == n - 1 ? nextDayStart : dayStart.addingTimeInterval(Double((k + 1) * minutes) * 60)
            return Slot(index: k, start: s, end: e)
        }
    }
    /// Welk blok loopt er op dit moment (binnen het schema van de dag van `now`)?
    static func nowSlot(_ slots: [Slot], now: Date) -> Slot? { slots.first { $0.start <= now && now < $0.end } }

    // MARK: delen en links (build 227)

    /// Een uuid in de vorm 8-4-4-4-12 hexadecimale tekens.
    static func isValidUUID(_ s: String) -> Bool {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        let lens = [8, 4, 4, 4, 12]
        guard parts.count == 5 else { return false }
        for (p, n) in zip(parts, lens) {
            guard p.count == n, p.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return false }
        }
        return true
    }

    /// Deellink van een BingrTV-serie: `https://bingr.online/titel/?btv=<uuid>`
    static func shareURL(uuid: String) -> URL? {
        let u = uuid.lowercased()
        return isValidUUID(u) ? URL(string: "https://bingr.online/titel/?btv=" + u) : nil
    }

    /// Deeplink naar de app: `bingr://bingrtv?id=<uuid>`
    static func deepLinkURL(uuid: String) -> URL? {
        let u = uuid.lowercased()
        return isValidUUID(u) ? URL(string: "bingr://bingrtv?id=" + u) : nil
    }

    /// Het uuid uit `bingr://bingrtv?id=<uuid>` of `https://bingr.online/titel/?btv=<uuid>`; nil = geen BingrTV-link.
    static func parseLink(_ url: URL) -> String? {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false), let scheme = c.scheme?.lowercased() else { return nil }
        func q(_ name: String) -> String? {
            c.queryItems?.first { $0.name.lowercased() == name }?.value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let raw: String?
        switch scheme {
        case "https", "http":
            let host = (c.host ?? "").lowercased()
            let path = c.path.lowercased()
            guard host == "bingr.online" || host == "www.bingr.online", path == "/titel" || path == "/titel/" else { return nil }
            raw = q("btv")
        case "bingr":
            let target = (c.host?.isEmpty == false ? (c.host ?? "") : c.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
            guard target == "bingrtv" else { return nil }
            raw = q("id") ?? q("btv")
        default:
            return nil
        }
        guard let r = raw, isValidUUID(r) else { return nil }
        return r
    }

    // MARK: lokale voortgang en Mijn lijst (alleen op dit apparaat)

    /// BingrTV-voortgang en Mijn lijst staan alleen lokaal (UserDefaults `bingrtv.local.v1`), nooit in de account of sync.
    static let localKey = "bingrtv.local.v1"
    /// Voortgang bewaren: elke zoveel seconden kijktijd en bij stoppen
    static let progressInterval = 10
    /// Vanaf dit deel telt een item als gezien (en verdwijnt het uit Verder kijken)
    static let watchedFraction = 0.95
    /// Onder dit deel is er niets om op te hervatten
    static let minFraction = 0.02
    /// Korter dan dit (seconden) wordt niets bewaard
    static let minDuration = 60.0
    static let maxContinue = 20
    static let maxWatched = 200

    struct Progress: Codable, Equatable {
        var fraction: Double
        var position: Double      // seconden
        var surface: String       // "live" of "series": waar het gestart is
        var updated: Double       // timeIntervalSince1970
    }

    struct Local: Codable, Equatable {
        var progress: [String: Progress] = [:]
        /// Gezien (>= 95%), laatst gezien eerst
        var watched: [String] = []
        /// Mijn lijst: laatst toegevoegd eerst
        var myList: [String] = []
    }

    /// Voortgang vastleggen. Onder 2% of bij een te korte video verandert er niets; vanaf 95% is het gezien (voortgang weg).
    static func record(_ s: Local, item: String, fraction: Double, position: Double, duration: Double,
                       surface: String, now: Date) -> Local {
        guard duration >= minDuration, fraction.isFinite, position.isFinite, !item.isEmpty else { return s }
        var o = s
        if fraction >= watchedFraction {
            o.progress[item] = nil
            o.watched.removeAll { $0 == item }
            o.watched.insert(item, at: 0)
            if o.watched.count > maxWatched { o.watched = Array(o.watched.prefix(maxWatched)) }
        } else if fraction > minFraction {
            o.progress[item] = Progress(fraction: min(fraction, 0.9499), position: max(position, 0), surface: surface,
                                        updated: now.timeIntervalSince1970)
            o.watched.removeAll { $0 == item }
        }
        return o
    }

    /// Waar hervatten? nil = vanaf het begin (geen voortgang, of al gezien).
    static func resume(_ s: Local, item: String) -> Progress? {
        guard let p = s.progress[item], p.fraction > minFraction, p.fraction < watchedFraction else { return nil }
        return p
    }

    /// Verder kijken: onafgemaakte items die nog in de lijst van de server staan, laatst bekeken eerst.
    static func continueList(_ s: Local, valid: Set<String>, limit: Int = maxContinue) -> [(item: String, progress: Progress)] {
        let list = s.progress.filter { valid.contains($0.key) && $0.value.fraction > minFraction && $0.value.fraction < watchedFraction }
            .sorted { $0.value.updated != $1.value.updated ? $0.value.updated > $1.value.updated : $0.key < $1.key }
        return list.prefix(max(limit, 0)).map { (item: $0.key, progress: $0.value) }
    }

    /// Een item uit Verder kijken halen (voortgang weg; niet als gezien gemarkeerd).
    static func removeProgress(_ s: Local, item: String) -> Local {
        var o = s
        o.progress[item] = nil
        return o
    }

    /// Toevoegen aan of weghalen uit Mijn lijst (lokaal).
    static func toggleList(_ s: Local, item: String) -> Local {
        var o = s
        if let i = o.myList.firstIndex(of: item) { o.myList.remove(at: i) } else if !item.isEmpty { o.myList.insert(item, at: 0) }
        return o
    }

    /// Mijn lijst zoals getoond: alleen items die nog in de lijst van de server staan.
    static func myListItems(_ s: Local, valid: Set<String>) -> [String] { s.myList.filter { valid.contains($0) } }

    /// Opruimen: alles van items die niet meer in de lijst van de server staan. Een lege lijst ruimt niets op
    /// (een fout of een tijdelijk lege lijst mag de voortgang van de kijker niet wissen).
    static func prune(_ s: Local, valid: Set<String>) -> Local {
        guard !valid.isEmpty else { return s }
        var o = s
        o.progress = o.progress.filter { valid.contains($0.key) }
        o.watched = o.watched.filter { valid.contains($0) }
        o.myList = o.myList.filter { valid.contains($0) }
        return o
    }

    /// Verder kijken en Mijn lijst van BingrTV volgen dezelfde regels als BingrTV zelf (zichtbaarheid).
    static func showsLocalRows(visible: Bool, allowedContinue: Bool) -> Bool { visible && allowedContinue }

    // MARK: watermerk

    /// Verhouding breedte/hoogte van het logo (viewBox 9895 x 2169)
    static let logoRatio = 9895.0 / 2169.0
    static let watermarkWidthFraction = 0.15
    static let watermarkOpacity = 0.58
    static let watermarkMarginFraction = 0.03

    /// Het videovlak: de verhouding (standaard 16:9) passend en gecentreerd in het afspeelgebied.
    static func videoRect(in size: CGSize, aspect: Double = 16.0 / 9.0) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return .zero }
        let w: Double, h: Double
        if Double(size.width) / Double(size.height) > aspect { h = Double(size.height); w = h * aspect }
        else { w = Double(size.width); h = w / aspect }
        return CGRect(x: (Double(size.width) - w) / 2, y: (Double(size.height) - h) / 2, width: w, height: h)
    }

    /// Het logo rechtsboven in het videovlak: 15% van de breedte van het videovlak, met 3% van die breedte vanaf boven en rechts.
    static func watermarkFrame(in size: CGSize, aspect: Double = 16.0 / 9.0) -> CGRect {
        let v = videoRect(in: size, aspect: aspect)
        guard v.width > 0 else { return .zero }
        let w = v.width * watermarkWidthFraction
        let h = w / logoRatio
        let m = v.width * watermarkMarginFraction
        return CGRect(x: v.maxX - m - w, y: v.minY + m, width: w, height: h)
    }
}
