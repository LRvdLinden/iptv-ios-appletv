import Foundation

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
        var sort: Int
    }

    struct Listing: Equatable {
        var items: [Item]
        /// Geldigheid van de links in seconden
        var ttl: TimeInterval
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
            out.append(Item(id: id, title: title, description: desc, cover: cover, video: video,
                            videoHd: safeURL(j["videoHd"]), sort: sort))
        }
        let ttl = (o["ttl"] as? Double) ?? defaultTTL
        return Listing(items: out, ttl: min(max(ttl, minTTL), 86_400))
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
