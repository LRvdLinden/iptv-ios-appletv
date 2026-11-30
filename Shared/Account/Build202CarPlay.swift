import Foundation

/// Build 202 (versie 1.1.4): video in CarPlay, binnen de bestaande audio-entitlement (`com.apple.developer.carplay-audio`;
/// Apple heeft die uitgebreid voor apps met audio en video gemengd, de video-entitlement erbij is niet toegestaan).
/// Pure logica, alleen Foundation (de zelftest compileert dit bestand los van de app; docs/CARPLAY.md).
///
/// Regels:
/// - Video staat alleen in CarPlay als de auto het meldt (`CPSessionConfiguration.supportsVideoPlayback`; de auto meldt
///   dat alleen als hij stilstaat en video kan tonen). Anders: alleen de radio, zoals voor build 202.
/// - Toegang is fail-closed: geen profiel, "Verbinding vereist", activatie of plankeuze gaat voor; onbekend = niet.
/// - Een kinderprofiel ziet alleen inhoud uit kindercategorieën; categorieën op slot (pincode) zijn er niet, want in de
///   auto kan geen pincode worden ingevoerd.
enum Build202CarPlay {
    /// Soorten video in het tabblad "Video"
    enum Section: Equatable, CaseIterable { case live, movies, series }

    /// Waarom iets niet start
    enum Denied: Equatable {
        /// niet ingelogd (CarPlay heeft geen inlogscherm: dat gaat op de iPhone)
        case notSignedIn
        /// nog geen profiel gekozen (de app is niet gestart of het profiel is niet bekend)
        case noProfile
        /// nog geen server (bron) gekozen
        case noServer
        /// kinderprofiel zonder toegestane zenders of inhoud
        case kidsEmpty
        /// "Verbinding vereist" (geen geldig toegangsrecht, fail-closed)
        case connection
        /// Lifetime moet nog worden geactiveerd of er moet een plan gekozen worden
        case activation, premium
        /// de auto meldt geen video (rijdt, of kan het niet): alleen audio in CarPlay
        case videoUnavailable
        /// de Apple-speler kan dit adres niet openen (bijv. rtsp/udp), AirPlay-video heeft die speler nodig
        case cannotOpen
        /// geen afspeeladres gevonden
        case noStream
        /// een kinderprofiel of ouderlijk slot staat dit niet toe
        case notAllowed
        /// stream-limiet bereikt (te veel gelijktijdige streams)
        case limit
    }

    /// Wat er bij het kiezen van een item gebeurt
    enum Decision: Equatable { case play, denied(Denied) }

    /// Toegangsvlaggen uit de app (EntitlementsService, CloudStore), bij elk gebruik opnieuw gelezen
    struct Access: Equatable {
        /// accounts aan (Supabase-sleutels) en niet ingelogd
        var needsLogin: Bool = false
        var hasServer: Bool = true
        var profileReady: Bool
        var needsConnection: Bool
        var needsActivation: Bool
        var needsPremium: Bool
    }

    /// Eerste reden waarom er niet gekeken mag worden (nil = toegang in orde). Volgorde: profiel, verbinding, activatie, plan.
    static func denial(_ a: Access) -> Denied? {
        if a.needsLogin { return .notSignedIn }
        if !a.profileReady { return .noProfile }
        if a.needsConnection { return .connection }
        if a.needsActivation { return .activation }
        if a.needsPremium { return .premium }
        if !a.hasServer { return .noServer }
        return nil
    }

    /// Wat het CarPlay-hoofdscherm toont: de gewone tabbladen (nil) of een informatiescherm met een korte melding, zonder
    /// iets af te spelen. CarPlay heeft geen inlog-, koppel- of tekstinvoer; alles gebeurt op de iPhone.
    /// `libraryEmpty`: er zijn (nog) geen zenders of inhoud voor dit profiel; `loading`: de bibliotheek wordt nog geladen.
    static func rootState(_ a: Access, kidsProfile: Bool, libraryEmpty: Bool, loading: Bool) -> Denied? {
        if let d = denial(a) { return d }
        if libraryEmpty && !loading && kidsProfile { return .kidsEmpty }
        return nil
    }

    /// Waarde van `supportsVideoPlayback` (via KVC, zodat het ook met een oudere SDK compileert): alleen een echte
    /// `true` telt; ontbreekt de eigenschap (iOS < 27) of is het iets anders, dan geen video.
    static func parseSupport(_ raw: Any?) -> Bool {
        if let b = raw as? Bool { return b }
        if let n = raw as? NSNumber { return n.boolValue }
        return false
    }

    /// Welke secties staan in het tabblad "Video"? Alleen met videoondersteuning van de auto én toegang, en alleen
    /// secties met inhoud. Leeg = het tabblad komt er niet.
    static func sections(supportsVideo: Bool, access: Access, hasLive: Bool, hasMovies: Bool, hasSeries: Bool) -> [Section] {
        guard supportsVideo, denial(access) == nil else { return [] }
        var s: [Section] = []
        if hasLive { s.append(.live) }
        if hasMovies { s.append(.movies) }
        if hasSeries { s.append(.series) }
        return s
    }

    /// Mag dit item nu starten? Controleert de toegang, of de auto nu video meldt (het kan sinds het tonen van de lijst
    /// veranderd zijn, bijv. de auto rijdt) en of de Apple-speler het adres kan openen (AirPlay-video: geen VLC).
    static func decide(access: Access, supportsVideo: Bool, urlScheme: String?, isFile: Bool, allowedForProfile: Bool) -> Decision {
        if let d = denial(access) { return .denied(d) }
        if !allowedForProfile { return .denied(.notAllowed) }
        if !supportsVideo { return .denied(.videoUnavailable) }
        if !appleCanOpen(scheme: urlScheme, isFile: isFile) { return .denied(.cannotOpen) }
        return .play
    }

    /// Kan de Apple-speler dit adres openen? (Zelfde regel als `Duo179.appleCanOpen`: http(s) of een bestand.)
    static func appleCanOpen(scheme: String?, isFile: Bool) -> Bool {
        if isFile { return true }
        return ["http", "https"].contains(scheme?.lowercased() ?? "")
    }

    /// Kinderprofiel: alleen een kindercategorie. Op slot: alleen als er geen slot op de categorie zit.
    /// (Het leeftijdsfilter zelf blijft `ParentalControl.allowed`; dit is de extra regel voor de auto.)
    static func allowedInCar(kidsProfile: Bool, groupIsKids: Bool, groupLocked: Bool, ageAllowed: Bool) -> Bool {
        guard ageAllowed, !groupLocked else { return false }
        return !kidsProfile || groupIsKids
    }

    /// Een lijst begrenzen op wat de auto toont (`CPListTemplate.maximumItemCount`, nooit minder dan 1)
    static func clip<T>(_ items: [T], max: Int) -> [T] {
        Array(items.prefix(Swift.max(1, max)))
    }

    /// Nieuwste eerst (voor films en series); items zonder datum komen achteraan, de bronvolgorde blijft bij gelijke datum.
    static func newestFirst<T>(_ items: [T], date: (T) -> Date?) -> [T] {
        items.enumerated().sorted { a, b in
            switch (date(a.element), date(b.element)) {
            case let (x?, y?): return x != y ? x > y : a.offset < b.offset
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.offset < b.offset
            }
        }.map(\.element)
    }

    /// Meldingstekst (sleutel in het L()-systeem) bij een weigering
    static func messageKey(_ d: Denied) -> String {
        switch d {
        case .notSignedIn: return "Open Bingr on your iPhone to sign in."
        case .noProfile: return "Open Bingr on your iPhone and choose a profile first."
        case .noServer: return "Open Bingr on your iPhone and choose a server."
        case .kidsEmpty: return "No channels are allowed for this kids profile."
        case .connection: return "Connection required. Open Bingr on your iPhone."
        case .activation, .premium: return "Open Bingr on your iPhone to choose a plan."
        case .videoUnavailable: return "Video is only available when the car is parked."
        case .cannotOpen, .noStream: return "This can't be played in the car."
        case .notAllowed: return "Not available for this profile."
        case .limit: return "Too many streams at once."
        }
    }
}
