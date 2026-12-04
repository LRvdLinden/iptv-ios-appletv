import Foundation

/// Build 222 (1.1.7): het scherm "Verbinding vereist" onderscheidt "geen verbinding" van "server weigert of faalt", met
/// een korte foutcode in kleine tekst, en een nieuw gratis account wordt bij een onbekende of 5xx-fout tijdelijk
/// doorgelaten (coulance). Zuivere logica (geen UI, geen netwerk, geen persoonsgegevens); getest in de selftest.
enum Build222 {
    /// Waarom het toegangsrecht niet kwam.
    enum Failure: Error, Equatable {
        /// geen antwoord van de server (offline, time-out, DNS, TLS)
        case network
        /// de server antwoordde met een andere status dan 200 (401, 403, 429, 5xx, ...)
        case status(Int)
        /// de server antwoordde 200, maar zonder bruikbaar toegangsrecht (ontbrekend of onbekend `plan`)
        case noPlan
        /// het account is geblokkeerd (ban)
        case banned
    }

    /// Korte foutcode voor in kleine tekst; geen tokens, adressen of persoonsgegevens.
    /// Voorbeelden: "net · entitlements", "503 · entitlements", "401 · entitlements", "noplan · entitlements".
    static func code(_ f: Failure, source: String = "entitlements") -> String {
        let head: String
        switch f {
        case .network: head = "net"
        case .status(let s): head = String(s)
        case .noPlan: head = "noplan"
        case .banned: head = "ban"
        }
        return "\(head) · \(source)"
    }

    /// Bereikte de app de server (de server antwoordde, maar weigerde of faalde)? Dan is "Connect to the internet"
    /// misleidend en toont het scherm een neutralere tekst.
    static func serverReached(_ f: Failure) -> Bool {
        if case .network = f { return false }
        return true
    }

    /// Mag een nieuw gratis account bij deze fout tijdelijk door? Alleen bij een onbekende serverkant: 5xx, 429 (te
    /// druk) en een 200 zonder bruikbaar recht. Niet bij een netwerkfout (offline blijft vereist, zoals build 201), en
    /// niet bij een duidelijke weigering: 401, 403, andere 4xx en een ban.
    static func grantsGrace(_ f: Failure) -> Bool {
        switch f {
        case .network, .banned: return false
        case .noPlan: return true
        case .status(let s): return s == 429 || (500...599).contains(s)
        }
    }

    /// Duur van de coulance voor een nieuw gratis account (20 minuten; binnen de afgesproken 15 tot 30).
    static let newAccountGrace: TimeInterval = 20 * 60

    /// Is de coulance nu actief? Alleen voor een account dat nog nooit een geldig antwoord had (`hasEntitlements`
    /// false), met een begintijd binnen de coulanceperiode en een laatste fout die coulance toestaat.
    static func graceActive(start: Date?, now: Date, hasEntitlements: Bool, failure: Failure?) -> Bool {
        guard !hasEntitlements, let start, let failure, grantsGrace(failure) else { return false }
        let age = now.timeIntervalSince(start)
        return age >= 0 && age < newAccountGrace
    }

    /// Wachttijd voor de achtergrond-herhaling (poging 0 = eerste herhaling): 15 s, 30 s, 60 s, 2 min, daarna 4 min.
    static func retryDelay(attempt: Int) -> TimeInterval {
        let steps: [TimeInterval] = [15, 30, 60, 120, 240]
        return steps[min(max(attempt, 0), steps.count - 1)]
    }
}
