import Foundation

/// Build 235: een stream mag na het sluiten van de speler niet te lang bezet blijven (pure logica, alleen Foundation;
/// de zelftest compileert dit bestand los van de app). De netwerkkant staat in `StreamSession` en `AccountService`.
///
/// Drie dingen:
/// - `Stop235`: `stream_stop` met korte nieuwe pogingen, een bewaarde markering "stream staat nog open" die bij de
///   volgende start of bij netwerkherstel alsnog wordt afgemeld, en een begrensde wachttijd op eerdere aanvragen.
/// - `ProviderRetry235`: mislukt het afspelen door de limiet van de IPTV-aanbieder, dan een paar keer opnieuw met
///   korte tussenpozen voordat de definitieve foutmelding komt.
/// - `Once235`: hulpje om hooguit één keer door te gaan (wachten met tijdslimiet).
enum Stop235 {
    /// Aantal pogingen per stop (direct, dan met oplopende wachttijd).
    static let maxAttempts = 3
    /// Hoe lang een stop hooguit wacht op een eerdere aanvraag (start, ping) die nog hangt (de timeout is 20 s per aanvraag).
    static let queueWait: TimeInterval = 4
    /// Een markering ouder dan dit wordt weggegooid: de server heeft de stream dan al lang opgeruimd (TTL 90 s).
    static let markerMaxAge: TimeInterval = 24 * 3600

    /// Wachttijd vóór poging `n` (1-based): 0 s, 2 s, 5 s. Buiten het bereik: 0.
    static func delay(beforeAttempt n: Int) -> TimeInterval {
        switch n {
        case 2: return 2
        case 3: return 5
        default: return 0
        }
    }

    enum Outcome: Equatable { case done, retry }

    /// Wat een antwoord van de server betekent. `nil` = geen antwoord (netwerkfout of time-out).
    /// 2xx: afgemeld. 408/425/429/5xx en geen antwoord: opnieuw. Andere 4xx (sessie ongeldig, geblokkeerd, onbekend
    /// apparaat): niets meer aan te doen, dus klaar.
    static func outcome(status: Int?) -> Outcome {
        guard let s = status else { return .retry }
        if (200..<300).contains(s) { return .done }
        if s == 408 || s == 425 || s == 429 || (500...599).contains(s) { return .retry }
        return .done
    }

    /// De bewaarde markering "er staat nog een stream open bij de server" (UserDefaults, als `Data`).
    struct Marker: Codable, Equatable {
        /// Moment (seconden sinds 1970) waarop de stream is aangemeld.
        var since: TimeInterval

        func encoded() -> Data? { try? JSONEncoder().encode(self) }
        static func decode(_ d: Data?) -> Marker? {
            guard let d else { return nil }
            return try? JSONDecoder().decode(Marker.self, from: d)
        }
    }

    enum Flush: Equatable {
        /// Niets te doen
        case none
        /// Nu alsnog `stream_stop` sturen
        case send
        /// Markering weggooien (niet ingelogd of te oud)
        case drop
    }

    /// Beslist bij app-start, voorgrond en netwerkherstel of een bewaarde stop nog verstuurd moet worden.
    /// `hasLiveSession` = er is nu een stream aangemeld en niet afgemeld (speler open, of op de achtergrond afgemeld
    /// met de bedoeling terug te keren): die stop is dan niet van een vorige sessie en mag niet gestuurd worden.
    static func flush(marker: Marker?, now: Date, signedIn: Bool, hasLiveSession: Bool) -> Flush {
        guard let m = marker else { return .none }
        guard signedIn else { return .drop }
        if now.timeIntervalSince1970 - m.since > markerMaxAge { return .drop }
        return hasLiveSession ? .none : .send
    }
}

enum ProviderRetry235 {
    /// Tussenpozen in seconden vóór de 1e, 2e en 3e nieuwe poging.
    static let delays: [TimeInterval] = [5, 10, 15]

    /// HTTP-statussen waarmee een IPTV-aanbieder "te veel verbindingen" meldt (docs/ACCOUNT.md).
    static let limitStatuses: Set<Int> = [401, 403, 458, 509]

    /// Is dit (mogelijk) de limiet van de aanbieder? Een stream die niet start (`status` nil) telt ook, mits de
    /// aanbieder zegt vol te zitten (`atLimit`: `active_cons >= max_connections` met `max_connections > 0`).
    /// Zonder `atLimit` nooit: een verlopen link of een kapotte zender hoeft niet wachtend opnieuw geprobeerd.
    static func isProviderLimit(status: Int?, atLimit: Bool) -> Bool {
        guard atLimit else { return false }
        guard let s = status else { return true }
        return limitStatuses.contains(s) || s >= 500 || s == 0
    }

    /// Wachttijd voor de volgende poging, of nil als het genoeg is geweest (`retriesDone` = al gedane nieuwe pogingen).
    static func nextDelay(retriesDone: Int) -> TimeInterval? {
        guard retriesDone >= 0, retriesDone < delays.count else { return nil }
        return delays[retriesDone]
    }
}

/// Laat een wachtende hooguit één keer doorgaan, door wie het eerst komt (de vorige aanvraag is klaar, of de
/// tijdslimiet is om). Thread-veilig.
final class Once235: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<Void, Never>?
    private var fired = false

    func arm(_ c: CheckedContinuation<Void, Never>) {
        lock.lock()
        if fired { lock.unlock(); c.resume(); return }
        cont = c
        lock.unlock()
    }

    func fire() {
        lock.lock()
        fired = true
        let c = cont
        cont = nil
        lock.unlock()
        c?.resume()
    }
}
