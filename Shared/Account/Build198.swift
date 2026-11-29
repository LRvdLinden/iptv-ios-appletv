import Foundation

/// Build 198 (versie 1.1.3): intro overslaan ook zonder TMDB-sleutel in de app (terugval via de server-functie `introdb`,
/// zoals Android en web) en een afbeelding per programma in de Nu-weergave van de Live TV-gids (terugval via TMDB als de
/// EPG zelf geen afbeelding heeft). Pure logica, alleen Foundation (de zelftest compileert dit bestand los van de app).
enum Build198 {

    // MARK: Intro overslaan: verzoek aan `introdb`

    /// Wat aan de server-functie `introdb` gevraagd wordt (zelfde regels als Android, `Build179Logic.Intro.request`)
    struct IntroRequest: Equatable {
        var key: String
        var tmdb: Int?
        var imdb: String?
        var title: String?
        var year: Int?
        var season: Int
        var episode: Int

        /// Velden van het verzoek. Met TMDB-id alleen dat (plus imdb); zonder TMDB-id de titel en het jaar, zodat de server
        /// zelf het TMDB-id van de serie zoekt. Een TMDB-id van 0 wordt nooit gestuurd (de server wijst hem af).
        var body: [String: Any] {
            var b: [String: Any] = ["season": season, "episode": episode]
            if let tmdb { b["tmdb"] = tmdb }
            else {
                if let title { b["title"] = title }
                if let year { b["year"] = year }
            }
            if let imdb { b["imdb"] = imdb }
            return b
        }
    }

    /// nil = niets op te vragen (geen seizoen of aflevering, of geen enkel kenmerk van de serie).
    /// Cachesleutel: `<tmdb>:<s>:<a>` (gelijk aan de bestaande cache), anders `<imdb>:<s>:<a>`, anders `t:<titel>:<jaar>:<s>:<a>`.
    static func introRequest(tmdb: Int?, imdb: String?, title: String?, year: Int?, season: Int?, episode: Int?) -> IntroRequest? {
        guard let season, let episode, season >= 0, episode >= 0, season <= 500, episode <= 10_000 else { return nil }
        let id = (tmdb ?? 0) > 0 ? tmdb : nil
        var tt: String?
        if let raw = imdb?.trimmingCharacters(in: .whitespacesAndNewlines),
           raw.range(of: #"^tt\d{5,10}$"#, options: .regularExpression) != nil { tt = raw }
        var name: String?
        if let raw = title {
            let flat = String(String.UnicodeScalarView(raw.unicodeScalars.map { $0.value < 32 || $0.value == 127 ? " " : $0 }))
            let t = String(flat.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
            if !t.isEmpty { name = t }
        }
        let y = year.flatMap { (1900...2100).contains($0) ? $0 : nil }
        if let id {
            return IntroRequest(key: "\(id):\(season):\(episode)", tmdb: id, imdb: tt, title: nil, year: nil, season: season, episode: episode)
        }
        if let tt {
            return IntroRequest(key: "\(tt):\(season):\(episode)", tmdb: nil, imdb: tt, title: name, year: y, season: season, episode: episode)
        }
        if let name {
            let k = name.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            return IntroRequest(key: "t:\(k):\(y ?? 0):\(season):\(episode)", tmdb: nil, imdb: nil, title: name, year: y,
                                season: season, episode: episode)
        }
        return nil
    }

    // MARK: Programma-afbeelding via TMDB (terugval als de EPG geen afbeelding heeft)

    /// Zoekopdracht voor een programmatitel; `key` is de genormaliseerde titel met jaar (cache en geheugen).
    struct ProgramQuery: Equatable {
        var title: String
        var year: Int?
        var key: String
    }

    static let hitAge: Double = 30 * 86400
    static let missAge: Double = 3 * 86400
    /// Hoogstens zoveel zoekopdrachten wachten tegelijk (de nieuwste, dus zichtbare, eerst)
    static let maxQueue = 12
    /// Hoogstens zoveel zoekopdrachten per sessie bij TMDB
    static let maxLookupsPerSession = 250
    /// Minimale tijd tussen twee zoekopdrachten (traag aanvragen)
    static let spacing: Double = 1.5

    /// Titels waar nooit een afbeelding voor gezocht wordt: nieuws, weer en sport (en reclame en lege titels)
    private static let skipWords = [
        "nieuws", "journaal", "news", "weer", "weerbericht", "weather", "actualiteiten", "nos", "sport", "sportnieuws",
        "voetbal", "football", "soccer", "eredivisie", "keuken kampioen divisie", "champions league", "europa league", "conference league",
        "formule 1", "formula 1", "f1", "grand prix", "motogp", "motorsport", "tennis", "wielrennen", "tour de france",
        "schaatsen", "darts", "golf", "basketbal", "basketball", "nba", "nfl", "nhl", "handbal", "volleybal", "hockey", "rugby",
        "cricket", "boksen", "mma", "ufc", "wedstrijd", "match", "live", "studio", "olympische spelen", "marathon",
        "reclame", "teleshopping", "teletekst", "tekst tv", "gesloten", "geen informatie", "no information", "programma", "uitzending",
        "to be announced", "nader te bepalen", "tba", "tbc", "close", "off air", "zendpauze"
    ]
    private static let skipRegex: NSRegularExpression = {
        let alt = Build198.skipWords.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        return try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])(?:\(alt))(?![\\p{L}\\p{N}])", options: [.caseInsensitive])
    }()

    /// Titel in vergelijkbare vorm: kleine letters, zonder accenten en leestekens, enkele spaties, zonder lidwoord vooraan
    static func normalize(_ s: String) -> String {
        var t = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
            .lowercased()
        t = String(t.map { $0.isLetter || $0.isNumber ? $0 : " " })
        var words = t.split(whereSeparator: { $0 == " " }).map(String.init)
        if words.count > 1, ["the", "de", "het", "een", "a", "an", "la", "le", "les", "el", "der", "die", "das"].contains(words[0]) {
            words.removeFirst()
        }
        return words.joined(separator: " ")
    }

    /// EPG-titel -> zoekopdracht, of nil als er geen afbeelding bij gezocht moet worden (nieuws, sport, weer, reclame,
    /// te korte of te lange titels, alleen cijfers). Afleveringsmarkering, jaartal en haakjes gaan eruit.
    static func programQuery(_ raw: String) -> ProgramQuery? {
        var s = raw.replacingOccurrences(of: "\u{00A0}", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 120 else { return nil }
        var year: Int?
        if let m = s.range(of: #"\((?:18|19|20)\d{2}\)"#, options: .regularExpression) {
            year = Int(s[m].dropFirst().dropLast()); s.removeSubrange(m)
        }
        s = s.replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]"#, with: " ", options: .regularExpression)
        // "Titel S02E05", "Titel - afl. 5", "Titel (5/10)" en alles erna weg
        s = s.replacingOccurrences(of: #"(?i)\s*[-:|]?\s*\b(?:s\d{1,2}\s*e\d{1,3}|afl(?:evering)?\.?\s*\d+|ep(?:isode)?\.?\s*\d+|seizoen\s*\d+|season\s*\d+)\b.*$"#,
                                   with: "", options: .regularExpression)
        s = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -:|.,"))
        guard s.count >= 3, s.count <= 60, s.contains(where: { $0.isLetter }) else { return nil }
        let range = NSRange(s.startIndex..., in: s)
        if skipRegex.firstMatch(in: s, range: range) != nil { return nil }
        let n = normalize(s)
        guard n.count >= 3 else { return nil }
        return ProgramQuery(title: s, year: year, key: "\(n)|\(year ?? 0)")
    }

    /// Een zoekresultaat van TMDB (search/multi), al gereduceerd tot wat nodig is
    struct Candidate: Equatable {
        var mediaType: String
        var titles: [String]
        var backdrop: String?
        var genres: [Int]
        var popularity: Double
        var year: Int?
    }

    /// TMDB-genre "News" (tv); programma's in dit genre krijgen nooit een afbeelding
    static let newsGenre = 10763

    /// Streng: de titel moet na normaliseren gelijk zijn aan de gezochte titel (of aan de originele titel). Alleen films en
    /// series met een achtergrond, nooit het genre Nieuws, en bij een bekend jaar niet meer dan 1 jaar ernaast.
    /// Meerdere treffers: de populairste. nil = geen afbeelding (bij twijfel liever geen dan een verkeerde).
    static func pickBackdrop(_ q: ProgramQuery, _ list: [Candidate]) -> String? {
        let want = normalize(q.title)
        let ok = list.filter { c in
            guard c.mediaType == "movie" || c.mediaType == "tv", let b = c.backdrop, !b.isEmpty,
                  !c.genres.contains(newsGenre) else { return false }
            if let y = q.year, let cy = c.year, abs(y - cy) > 1 { return false }
            return c.titles.contains { normalize($0) == want }
        }
        return ok.max(by: { $0.popularity < $1.popularity })?.backdrop
    }

    /// Cache bruikbaar? Gevonden 30 dagen, niet gevonden 3 dagen.
    static func cacheFresh(at: Double, found: Bool, now: Double) -> Bool {
        let age = now - at
        return age >= -3600 && age < (found ? hitAge : missAge)
    }

    /// De wachtrij: een nieuwe titel komt achteraan (de nieuwste eerst aan de beurt) en de oudste vallen af boven `maxQueue`.
    /// Een titel die al wacht, blijft waar hij staat.
    static func enqueue(_ queue: [String], _ key: String) -> [String] {
        if queue.contains(key) { return queue }
        var q = queue + [key]
        if q.count > maxQueue { q.removeFirst(q.count - maxQueue) }
        return q
    }
}
