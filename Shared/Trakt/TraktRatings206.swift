import Foundation

/// Build 206: beoordelingen zoals Trakt ze toont (pure logica, alleen Foundation; de zelftest compileert dit bestand los).
/// Publieke endpoints (GET /movies|shows/{id}/ratings, /shows/{id}/seasons/{n}/ratings,
/// /shows/{id}/seasons/{n}/episodes/{e}/ratings met `extended=all`): alleen `trakt-api-key`, geen token, dus ook zonder
/// Trakt-account. Trakt-score (0-10), aantal stemmen, verdeling en (als aanwezig) IMDb, TMDB, Metascore, Rotten Tomatoes en
/// MyAnimeList. Niets van Trakt-afbeeldingen (nooit hotlinken).
struct TraktRatingInfo: Codable, Equatable {
    struct External: Codable, Equatable {
        var source: String; var value: Double; var votes: Int?
        /// Rotten Tomatoes: `rating` is het criticus-%, dit het publiek-% (`user_rating`)
        var audience: Double? = nil
    }
    var score: Double
    var votes: Int
    /// Aantal stemmen per cijfer 1...10 (index 0 = cijfer 1); leeg als Trakt het niet geeft
    var distribution: [Int]
    var external: [External]
}

enum TraktRatings206 {
    enum Kind: Equatable { case movie, show, season(Int), episode(Int, Int) }

    /// Pad voor een titel. `id` = IMDb-id (tt…) of Trakt-slug; anders nil.
    static func path(kind: Kind, id: String) -> String {
        switch kind {
        case .movie: return "/movies/\(id)/ratings"
        case .show: return "/shows/\(id)/ratings"
        case .season(let s): return "/shows/\(id)/seasons/\(s)/ratings"
        case .episode(let s, let e): return "/shows/\(id)/seasons/\(s)/episodes/\(e)/ratings"
        }
    }

    /// Sleutel voor de cache
    static func cacheKey(kind: Kind, id: String) -> String { path(kind: kind, id: id.lowercased()) }

    /// Bronnen die Trakt in `extended=all` kan meegeven, met de naam zoals Bingr ze toont
    static let externalSources: [(key: String, name: String)] = [
        ("imdb", "IMDb"), ("tmdb", "TMDB"), ("metascore", "Metascore"), ("metacritic", "Metascore"),
        ("rotten_tomatoes", "Rotten Tomatoes"), ("rottentomatoes", "Rotten Tomatoes"), ("tomatometer", "Rotten Tomatoes"),
        ("myanimelist", "MyAnimeList"), ("mal", "MyAnimeList")]

    private static func number(_ v: Any?) -> Double? {
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.doubleValue }
        if let s = v as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    /// Eén externe waarde: een getal, of een object met `rating`/`value`/`score` (en `votes`; Rotten Tomatoes ook `user_rating`).
    /// null, 0 of onleesbaar = nil. Echte Trakt-respons: {"imdb":{"rating":7.4,"votes":5958,"link":…},"metascore":{"rating":70},
    /// "rotten_tomatoes":{"rating":84,"state":"fresh","user_rating":60},"mal":{"rating":null,"votes":0,"link":null}}.
    private static func external(_ v: Any?) -> (value: Double, votes: Int?, audience: Double?)? {
        if let n = number(v) { return n > 0 ? (n, nil, nil) : nil }
        guard let o = v as? [String: Any] else { return nil }
        let aud = number(o["user_rating"]).flatMap { $0 > 0 ? $0 : nil }
        for k in ["rating", "value", "score"] {
            if let n = number(o[k]), n > 0 { return (n, number(o["votes"]).map { Int($0) }, aud) }
        }
        if let a = aud { return (a, nil, nil) }   // alleen een publiek-% (geen criticus-%)
        return nil
    }

    /// Antwoord van een ratings-endpoint. Zonder `rating` (of 0 stemmen en 0 score): nil. Externe waarden mogen ontbreken of null zijn.
    static func parse(_ data: Data) -> TraktRatingInfo? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        // echte respons: de Trakt-score staat onder "trakt"; oudere/eenvoudige vorm: bovenaan
        let t = (o["trakt"] as? [String: Any]) ?? o
        let score = number(t["rating"]) ?? 0
        let votes = Int(number(t["votes"]) ?? 0)
        var dist: [Int] = []
        if let d = t["distribution"] as? [String: Any] {
            dist = (1...10).map { Int(number(d[String($0)]) ?? 0) }
            if dist.reduce(0, +) == 0 { dist = [] }
        }
        // extern: bovenaan, of onder `ratings` / `external` / `external_ratings`
        var containers: [[String: Any]] = [o]
        for k in ["ratings", "external", "external_ratings"] { if let c = o[k] as? [String: Any] { containers.append(c) } }
        var ext: [TraktRatingInfo.External] = []
        var seen = Set<String>()
        for c in containers {
            for (key, name) in externalSources where !seen.contains(name) {
                if let x = external(c[key]) {
                    ext.append(.init(source: name, value: x.value, votes: x.votes, audience: name == "Rotten Tomatoes" ? x.audience : nil))
                    seen.insert(name)
                }
            }
        }
        guard score > 0 || votes > 0 || !ext.isEmpty else { return nil }
        return TraktRatingInfo(score: score, votes: votes, distribution: dist, external: ext)
    }

    // MARK: tekst

    /// "8.2" (altijd met punt, onafhankelijk van de taal)
    static func scoreText(_ s: Double) -> String { String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), s) }

    /// Metascore is 0-100 (geheel), Rotten Tomatoes een percentage, de rest 0-10
    static func externalText(source: String, value: Double) -> String {
        switch source {
        case "Metascore": return String(Int(value.rounded()))
        case "Rotten Tomatoes": return "\(Int(value.rounded()))%"
        default: return scoreText(value)
        }
    }

    /// "1.234" / "12,3K" kort: tot 9999 volledig, daarna K en M
    static func votesText(_ v: Int) -> String {
        if v >= 1_000_000 { return String(format: "%.1fM", locale: Locale(identifier: "en_US_POSIX"), Double(v) / 1_000_000) }
        if v >= 10_000 { return "\(Int((Double(v) / 1000).rounded()))K" }
        return String(v)
    }

    /// Hoogte van elk staafje (0...1) relatief aan de hoogste, voor het kleine staafdiagram
    static func barHeights(_ dist: [Int]) -> [Double] {
        guard let m = dist.max(), m > 0 else { return [] }
        return dist.map { Double(max($0, 0)) / Double(m) }
    }

    // MARK: cache en limiet

    static let ttl: Double = 12 * 3600
    /// Geen gegevens (404 of nog geen stemmen): korter, zodat het niet bij elk openen opnieuw gevraagd wordt
    static let missTTL: Double = 3600

    static func cacheValid(fetchedAt: Double, found: Bool, now: Double) -> Bool {
        let age = now - fetchedAt
        return age >= 0 && age < (found ? ttl : missTTL)
    }

    /// Trakt: 1000 GET per 5 minuten per gebruiker/IP; Bingr blijft ruim eronder (450 per 5 minuten)
    static let windowSeconds: Double = 300
    static let maxPerWindow = 450
    static func allowRequest(history: [Double], now: Double) -> Bool {
        history.filter { now - $0 < windowSeconds && now >= $0 }.count < maxPerWindow
    }
    static func prune(_ history: [Double], now: Double) -> [Double] { history.filter { now - $0 < windowSeconds && now >= $0 } }
}
