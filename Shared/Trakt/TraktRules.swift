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

extension TraktMatch {
    /// Serie waarvan het jaar van de server niet klopt (bijv. het jaar van het seizoen in plaats van de eerste uitzending):
    /// precies één treffer met dezelfde titel. Meer dan één (bijv. "The Office" US en UK) is geen keus.
    static func pickIgnoringYear<T>(_ hits: [T], title: String, hitTitle: (T) -> String?) -> T? {
        let ok = hits.filter { accept(title: title, year: nil, hitTitle: hitTitle($0), hitYear: nil) }
        return ok.count == 1 ? ok[0] : nil
    }
}
