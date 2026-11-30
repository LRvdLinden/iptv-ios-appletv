import Foundation

/// Regels van de Trakt-synchronisatie (pure logica, alleen Foundation; de zelftest compileert dit bestand los van de app,
/// zie tools/selftest/main.swift). Ontstaan uit de audit van het Apple-pad "gezien in Bingr → Trakt-geschiedenis":
/// - een wachtrij-item zonder id mocht stilletjes verdwijnen na twee keer niet vinden, ook bij een netwerkfout;
/// - de stop-scrobble stuurde bij "gezien" soms minder dan 80%, waarna Trakt het als pauze zag (geen geschiedenis);
/// - één keer doorgegeven vanuit de speler blokkeerde elke volgende keer (zelfde aflevering) voor de rest van de sessie;
/// - een antwoord van Trakt met `added: 0` telde als gelukt;
/// - overslaan (niet gekoppeld, sync uit, Lifetime) was onzichtbaar.
enum TraktRules {
    // MARK: wachtrij-items zonder id (eerst zoeken bij Trakt)

    enum Unresolved: Equatable {
        /// Trakt kent de titel: met de gevonden id's versturen
        case send
        /// Trakt kent de titel (nog) niet: telt als poging, daarna met wachttijd opnieuw
        case retryMiss
        /// Geen antwoord van Trakt (netwerk, 429, 5xx): geen poging verbruikt, later opnieuw
        case retryLater
        /// Opgeven: drie keer echt niet gevonden, of te oud
        case drop
    }

    /// Hoe lang een item ongezien blijft wachten op een antwoord van Trakt voordat we opgeven (14 dagen)
    static let maxAge: Double = 14 * 86_400
    /// Wachttijd na een netwerkfout bij het zoeken (5 minuten)
    static let networkRetry: Double = 300
    /// Aantal keren dat Trakt de titel echt niet mocht kennen voordat we opgeven (de derde keer is de laatste)
    static let maxMisses = 3

    static func unresolved(found: Bool, networkFailed: Bool, attempts: Int, watchedAt: Double, now: Double) -> Unresolved {
        if found { return .send }
        let tooOld = now - watchedAt > maxAge
        if networkFailed { return tooOld ? .drop : .retryLater }
        return (attempts + 1 >= maxMisses || tooOld) ? .drop : .retryMiss
    }

    // MARK: stop-scrobble

    /// Voortgang (0...100) voor `/scrobble/…`. Bij een stop telt `watched` (Bingr vond het gezien): dan minstens 85,
    /// anders ziet Trakt een pauze (onder 80% = "verder kijken", geen geschiedenis). Zonder `watched` hooguit 79, zodat
    /// Trakt niet eerder "gezien" zet dan Bingr.
    static func scrobbleProgress(fraction: Double, isStop: Bool, watched: Bool) -> Double {
        var p = min(max(fraction * 100, 0), 100)
        if isStop { p = watched ? max(p, 85) : min(p, 79) }
        return p
    }

    // MARK: doorgeven vanuit de speler

    /// Zelfde item binnen dit venster niet nog eens doorgeven (de speler bewaart elke 15 seconden); daarna wel weer,
    /// zodat opnieuw kijken (of na "niet gezien" zetten) meetelt.
    static let markWindow: Double = 4 * 3600
    static func markAllowed(last: Double?, now: Double) -> Bool {
        guard let l = last else { return true }
        return now - l >= markWindow || now < l
    }

    // MARK: wat Trakt terugmeldt

    /// Items uit een `/sync/history`-batch die Trakt niet bevestigde: `added` is 0 terwijl er items verwacht werden en ze
    /// niet al als `not_found` (op id) herkend zijn. Onbekend antwoordformaat: niets beweren.
    static func unconfirmed(response: [String: Any], batch: [TraktQueueEntry], alreadyNotFound: [TraktQueueEntry]) -> [TraktQueueEntry] {
        guard let added = response["added"] as? [String: Any] else { return [] }
        let n = ((added["movies"] as? Int) ?? 0) + ((added["episodes"] as? Int) ?? 0)
        guard n == 0 else { return [] }
        let known = Set(alreadyNotFound.map { $0.itemKey })
        return batch.filter { !known.contains($0.itemKey) }
    }

    // MARK: waarom er niets naar Trakt gaat

    enum Skip: Equatable {
        /// Gewoon doorgaan
        case proceed
        /// Bewust of niet van toepassing (andere profielen, Gratis zonder koppeling, nooit gekoppeld, live): geen melding
        case silent
        /// Eerder gekoppeld maar nu niet ingelogd
        case notLinked
        /// Synchroniseren staat uit in Mijn Bingr → Trakt
        case off
        /// Gekoppeld, maar Trakt is een Lifetime-functie (of er is geen geldig recht)
        case paused
    }

    static func skip(everLinked: Bool, loggedIn: Bool, profileAllowed: Bool, scrobbleOn: Bool, entitled: Bool) -> Skip {
        guard profileAllowed else { return .silent }
        guard everLinked || loggedIn else { return .silent }
        guard entitled else { return .paused }
        guard loggedIn else { return .notLinked }
        guard scrobbleOn else { return .off }
        return .proceed
    }
}

/// Build 206: regels van de Trakt-OAuth (host, terugval, invalid_grant), de User-Agent en het overslaan van een stop-scrobble.
/// Trakt (developer.trakt.tv) wil /oauth/* (authorize, device code/token, token + refresh, revoke) op auth.trakt.tv;
/// alle andere aanroepen blijven op api.trakt.tv.
enum TraktOAuth {
    static let primary = "https://auth.trakt.tv"
    /// Alleen een terugval als auth.trakt.tv niet bereikbaar is (netwerkfout of 5xx), nooit bij een 4xx zoals invalid_grant.
    static let fallback = "https://api.trakt.tv"
    static let hosts = [primary, fallback]

    /// Vaste lijst; een slash achteraan telt ook.
    static func allowed(_ v: String) -> String? {
        var h = v.trimmingCharacters(in: .whitespaces).lowercased()
        while h.hasSuffix("/") { h.removeLast() }
        return hosts.contains(h) ? h : nil
    }

    /// Een bewaarde of via de account binnengekomen host (ook het oude api.trakt.tv) wint nooit van auth.trakt.tv.
    static func effective(stored: String?) -> String { primary }

    /// Naar de terugval? Alleen bij een netwerkfout (nil) of een 5xx van de eerste host.
    static func shouldFallback(status: Int?) -> Bool {
        guard let s = status else { return true }
        return s >= 500
    }

    /// `error` en `error_description` uit het antwoord van een mislukte token-aanroep (voor de classificatie; nooit loggen).
    struct OAuthError: Equatable { var error: String; var description: String }
    static func parseError(_ body: Data?) -> OAuthError? {
        guard let body, let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let e = o["error"] as? String else { return nil }
        return OAuthError(error: e.lowercased(), description: ((o["error_description"] as? String) ?? "").lowercased())
    }

    /// 400 `invalid_grant`: Trakt weigert het refresh-token.
    static func isInvalidGrant(status: Int?, body: Data?) -> Bool {
        status == 400 && parseError(body)?.error == "invalid_grant"
    }

    /// 400 `invalid_grant` met "session not found": refresh-tokens van vóór de Trakt-authenticatiemigratie.
    /// Dan helpt een andere redirect-URI niet: meteen opnieuw koppelen.
    static func isSessionGone(status: Int?, body: Data?) -> Bool {
        guard isInvalidGrant(status: status, body: body), let e = parseError(body) else { return false }
        return e.description.contains("session not found")
    }

    /// User-Agent voor Trakt-aanroepen: Bingr/<versie>
    static func userAgent(version: String?) -> String {
        let v = (version ?? "").trimmingCharacters(in: .whitespaces)
        return "Bingr/" + (v.isEmpty ? "1.1.4" : v)
    }
}

extension TraktRules {
    /// Build 206: vingerafdruk van /sync/last_activities per onderdeel dat Bingr gebruikt (movies.watched_at, movies.paused_at,
    /// episodes.watched_at, episodes.paused_at, watchlist.updated_at), zodat een rating of comment (alleen `all` verandert)
    /// de gezien-lijsten niet opnieuw laadt. Zonder een van die velden (onbekend formaat): nil, dan telt `all`.
    static func activityFingerprint(moviesWatched: String?, moviesPaused: String?, episodesWatched: String?,
                                    episodesPaused: String?, watchlist: String?) -> String? {
        let parts = [moviesWatched, moviesPaused, episodesWatched, episodesPaused, watchlist]
        guard parts.contains(where: { $0 != nil }) else { return nil }
        return "v206|" + parts.map { $0 ?? "-" }.joined(separator: "|")
    }

    /// Wat Bingr laat zien als gezien: de lokale kijkstatus (Bingr rekent zelf, ook zonder Trakt-account en voor andere
    /// profielen dan het hoofdaccount) óf wat Trakt erbij weet. Trakt is alleen een extra laag: een Trakt-fout, geen token
    /// of opnieuw koppelen (invalid_grant) maakt nooit iets lokaal ongezien en de Trakt-kant wordt dan niet eens gevraagd.
    static func combinedWatched(local: Bool, trakt: @autoclosure () -> Bool) -> Bool { local || trakt() }

    enum ScrobbleStatus: Equatable { case ok, notFound, skipped, failed }

    /// Uitkomst van een mislukte scrobble-aanroep. Een stop met voortgang onder 1% geeft bij Trakt een 422: dat is bewust
    /// overgeslagen (er is niets te registreren), geen fout en geen ruis in de diagnose.
    static func scrobbleFailure(status: Int, isStop: Bool, progress: Double) -> ScrobbleStatus {
        if status == 404 { return .notFound }
        if status == 422, isStop, progress < 1 { return .skipped }
        return .failed
    }
}

extension TraktMatch {
    /// Serie waarvan het jaar van de server niet klopt (bijv. het jaar van het seizoen in plaats van de eerste uitzending):
    /// precies één treffer met dezelfde titel. Meer dan één (bijv. "The Office" US en UK) is geen keus.
    static func pickIgnoringYear<T>(_ hits: [T], title: String, hitTitle: (T) -> String?) -> T? {
        let ok = hits.filter { accept(title: title, year: nil, hitTitle: hitTitle($0), hitYear: nil) }
        return ok.count == 1 ? ok[0] : nil
    }
}
