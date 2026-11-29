import Foundation

/// Build 201 (versie 1.1.3): toegangscontrole werkt ook als de verbinding met de server wegvalt (audit-gat 8,
/// "clients falen open"). Pure logica, alleen Foundation (de zelftest compileert dit bestand los van de app).
///
/// Wie de Bingr-server blokkeert (hosts-bestand, proxy) hield voorheen alle functies: een bewaarde stand gold voor
/// altijd, "nog geen antwoord" betekende alles toegestaan en een fout bij `stream_start` speelde onbeperkt door.
/// Nu geldt:
/// - Een bewaard toegangsrecht (`entitlements`) is alleen geldig zolang het jonger is dan een vaste TTL
///   (gratis of proef 7 dagen, betaald plan 30 dagen; Android en web gebruiken dezelfde waarden) en nooit voorbij
///   een bekende einddatum (`existing_from` voor gratis, `expires_at` voor een abonnement).
/// - Zonder geldig recht (nooit antwoord, geen cache of verlopen) en met een ingelogd account: "Verbinding vereist".
/// - `stream_start` zonder bruikbaar antwoord speelt alleen door met een geldig recht, en bij een serverfout
///   (5xx, 401 e.d.) hooguit een dag na het laatste contact met de server.
enum Build201 {
    /// Gratis of proef: 7 dagen
    static let freeTTL: TimeInterval = 7 * 24 * 3600
    /// Betaald plan (Lifetime of abonnement): 30 dagen
    static let paidTTL: TimeInterval = 30 * 24 * 3600
    /// Een verlengend abonnement dat net voorbij `expires_at` is (verlenging nog onderweg): zo lang nog geldig
    static let renewGrace: TimeInterval = 3 * 24 * 3600
    /// `stream_start` met een serverfout (geen netwerkfout): zo lang na het laatste contact nog doorspelen
    static let streamErrorGrace: TimeInterval = 24 * 3600
    /// De klok mag iets achterlopen op het moment van het antwoord
    static let clockSkew: TimeInterval = 5 * 60

    enum Tier: Equatable { case free, paid }

    /// Betaald = Lifetime (plan of Premium-bron) of een lopend abonnement buiten de proef; al de rest (gratis,
    /// proef, onbekend) is `free`.
    static func tier(lifetimePlan: Bool, premium: Premium181?, now: Date) -> Tier {
        if let p = premium, p.active {
            if p.isLifetime { return .paid }
            if p.isSubscription {
                if let t = p.trialUntil, now < t { return .free }
                return .paid
            }
        }
        return lifetimePlan ? .paid : .free
    }

    /// Bekende einddatum van het recht: bij een abonnement `expires_at` (of het einde van de proef; bij een
    /// verlengend abonnement met een paar dagen marge), anders voor gratis `existing_from` (nil = onbekend).
    static func endDate(premium: Premium181?, freeEnd: Date?) -> Date? {
        if let p = premium, p.active, p.isSubscription, !p.isLifetime {
            guard let e = p.expiresAt ?? p.trialUntil else { return nil }
            return p.willRenew ? e.addingTimeInterval(renewGrace) : e
        }
        if let p = premium, p.active, p.isLifetime { return nil }
        return freeEnd
    }

    /// Tot wanneer een antwoord van `answeredAt` geldt: TTL, nooit voorbij `end`.
    static func validUntil(answeredAt: Date, tier: Tier, end: Date?) -> Date {
        let t = answeredAt.addingTimeInterval(tier == .paid ? paidTTL : freeTTL)
        if let end { return min(t, end) }
        return t
    }

    /// Is een bewaard of eerder ontvangen recht nog bruikbaar? nil = nooit een antwoord (dan niet).
    /// Een klok die ver vóór het antwoord staat telt als ongeldig (tot de server weer antwoordt).
    static func isValid(answeredAt: Date?, now: Date, tier: Tier, end: Date?) -> Bool {
        guard let a = answeredAt else { return false }
        if now < a.addingTimeInterval(-clockSkew) { return false }
        return now < validUntil(answeredAt: a, tier: tier, end: end)
    }

    /// Alles bij elkaar, vanuit de velden van `entitlements`.
    static func isValid(answeredAt: Date?, now: Date, lifetimePlan: Bool, premium: Premium181?, freeEnd: Date?) -> Bool {
        let t = tier(lifetimePlan: lifetimePlan, premium: premium, now: now)
        return isValid(answeredAt: answeredAt, now: now, tier: t, end: endDate(premium: premium, freeEnd: freeEnd))
    }

    /// Geldig tot (voor een timer die het scherm bijwerkt); nil = geen antwoord.
    static func validUntil(answeredAt: Date?, now: Date, lifetimePlan: Bool, premium: Premium181?, freeEnd: Date?) -> Date? {
        guard let a = answeredAt else { return nil }
        let t = tier(lifetimePlan: lifetimePlan, premium: premium, now: now)
        return validUntil(answeredAt: a, tier: t, end: endDate(premium: premium, freeEnd: freeEnd))
    }

    /// `stream_start` gaf geen bruikbaar antwoord (`status` nil = netwerk of time-out, anders 5xx/401/...): spelen?
    /// Alleen met een geldig recht. Bij een netwerkfout geldt de TTL van het recht; bij een serverfout bovendien
    /// hooguit `streamErrorGrace` na het laatste contact met de server (`lastContact`).
    static func streamStartMayPlay(status: Int?, accessValid: Bool, lastContact: Date?, now: Date) -> Bool {
        guard accessValid else { return false }
        if status == nil { return true }
        guard let l = lastContact else { return false }
        return now.timeIntervalSince(l) < streamErrorGrace
    }

    /// Is het scherm "Verbinding vereist" aan? Alleen voor een ingelogd account met sleutels: zonder Supabase-sleutels
    /// of zonder account blijft alles zoals het was. `forced` = `stream_start` weigerde door ontbrekend recht.
    static func needsConnection(accountsConfigured: Bool, signedIn: Bool, hasEntitlements: Bool, valid: Bool, forced: Bool) -> Bool {
        guard accountsConfigured, signedIn else { return false }
        return forced || !hasEntitlements || !valid
    }

    // MARK: Update-popup (`app-update`)

    /// Antwoord van `app-update`: `{ok, required, min_build, url}`.
    struct UpdateCheck: Equatable {
        var required: Bool
        var minBuild: Int
        var url: String?
    }

    /// Vaste App Store-link van Bingr (voor als de server geen `url` meestuurt)
    static let appStoreURL = "https://apps.apple.com/nl/app/bingr/id6821401598"
    /// Hooguit eens per uur opnieuw controleren
    static let updateInterval: TimeInterval = 3600

    /// Fail-open: alleen een geldig antwoord (200, `ok` true, `required` true) en een build die lager is dan `min_build`
    /// (als die bekend is) geeft true. Elke fout, ongeldige JSON of onverwacht antwoord = nil of niet verplicht.
    static func parseUpdate(status: Int?, data: Data?) -> UpdateCheck? {
        guard status == 200, let data,
              let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (j["ok"] as? Bool) == true, let req = j["required"] as? Bool else { return nil }
        let minB = (j["min_build"] as? NSNumber)?.intValue ?? 0
        let url = (j["url"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return UpdateCheck(required: req, minBuild: minB, url: url)
    }

    /// Is de update verplicht voor deze build?
    static func updateRequired(_ c: UpdateCheck?, build: Int) -> Bool {
        guard let c, c.required else { return false }
        return c.minBuild <= 0 || build < c.minBuild
    }

    /// Moet er nu gecontroleerd worden? Bij het starten (nog nooit) of na minstens een uur.
    static func updateCheckDue(last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= updateInterval || now < last
    }

    /// De link van de knop: de `url` van de server als het een https-link naar apple.com is, anders de vaste link.
    static func updateLink(_ url: String?) -> URL {
        if let u = url, let c = URLComponents(string: u), c.scheme == "https",
           let h = c.host?.lowercased(), h == "apple.com" || h.hasSuffix(".apple.com"), let r = c.url {
            return r
        }
        return URL(string: appStoreURL)!
    }

    /// Platformnaam voor de server.
    static func updatePlatform(tvOS: Bool, macOS: Bool, pad: Bool) -> String {
        tvOS ? "tvos" : macOS ? "macos" : pad ? "ipados" : "ios"
    }
}
