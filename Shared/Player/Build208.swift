import Foundation

/// Build 208 (versie 1.1.5): is een stream bezet omdat de IPTV-provider zijn maximale aantal verbindingen heeft
/// bereikt, dan zoekt Bingr dezelfde titel op een andere server van het account. Pure logica, alleen Foundation
/// (de zelftest compileert dit bestand los van de app). De netwerkcontrole en de schermen staan in `Build208Busy.swift`.
///
/// Dit staat los van de bestaande melding "Too many people are watching" (limiet van het Bingr-account, 403
/// `stream_limit`): die wordt hier nooit uit afgeleid en blijft zoals hij is.
///
/// Uitgangspunt: een poging om een nieuwe stream te starten stopt of pauzeert nooit een stream die al speelt.
/// Daarom wordt eerst gecontroleerd (`isBusy`) en pas daarna, als er plek is, de huidige speler aangeraakt.
enum Busy208 {
    /// Is de provider vol voor een extra verbinding? `limit` is `max_connections` (0 of lager = onbekend of onbeperkt)
    /// en `active` is `active_cons`. `ownReleasing` is het aantal eigen verbindingen naar deze server dat de nieuwe
    /// stream vervangt (zappen op dezelfde server: de oude stream gaat dicht, dus die telt niet mee). Eigen
    /// verbindingen die blijven doorlopen (multiview, een tweede speler) tellen wel mee: die zitten al in `active`.
    static func isBusy(limit: Int, active: Int, ownReleasing: Int = 0) -> Bool {
        guard limit > 0 else { return false }
        return active - Swift.max(0, ownReleasing) >= limit
    }

    /// Een treffer op een server, los van het afspeelmodel.
    struct Candidate: Equatable {
        /// Sleutel van de treffer (om niet twee keer dezelfde te proberen)
        let key: String
        let serverID: UUID
        /// De naam die de gebruiker aan de server gaf
        let serverName: String
    }

    /// De eerste treffer (in de gegeven volgorde) op een server die niet bezet is en nog niet geprobeerd.
    static func nextCandidate(_ list: [Candidate], busyServers: Set<UUID>, triedKeys: Set<String>) -> Candidate? {
        list.first { !busyServers.contains($0.serverID) && !triedKeys.contains($0.key) }
    }

    enum Status: Equatable {
        /// Er is een stream van deze titel, maar de provider zit vol
        case busy
        /// De titel staat niet op deze server
        case unavailable
    }

    struct Row: Equatable {
        let serverName: String
        let status: Status
        /// Build 221: "1/1" (verbindingen van anderen / limiet) als de provider het meldde
        var count: String? = nil
    }

    /// De melding "Alle streams bezet".
    struct Report: Equatable {
        let title: String
        /// Speelt er nog iets door (dan staat dat in de tekst)
        let somethingPlaying: Bool
        var rows: [Row]
        /// Build 221: wie er al kijkt (`list_streams`); nil = niet op te halen (niets tonen), [] = niemand
        var watchers: [Busy221.WatchLine]? = nil
    }

    /// Bouwt de melding: elke server van het account komt erin, in de volgorde van het account. Een server waar de
    /// titel staat (of waarop hij zou spelen) is `busy`, een server zonder de titel `unavailable`.
    static func report(title: String, servers: [(id: UUID, name: String)], hasTitle: Set<UUID>,
                       somethingPlaying: Bool) -> Report {
        Report(title: title, somethingPlaying: somethingPlaying,
               rows: servers.map { Row(serverName: $0.name, status: hasTitle.contains($0.id) ? .busy : .unavailable) })
    }

    /// Regel boven de lijst: "Wat je al kijkt, speelt gewoon door." of "Probeer het later opnieuw." (de zinnen zelf
    /// staan in de vertaaltabel; hier alleen de keuze).
    enum Closing: Equatable { case keepsPlaying, tryLater }
    static func closing(for r: Report) -> Closing { r.somethingPlaying ? .keepsPlaying : .tryLater }

    /// Korte banner na een geslaagde overschakeling: servernamen en titel zijn data.
    struct Banner: Equatable {
        let from: String
        let title: String
        let to: String
    }
    static func banner(from busyServer: String, title: String, to server: String) -> Banner {
        Banner(from: busyServer, title: title, to: server)
    }

    /// Titel voor de melding: aflevering met serie en nummer als er een ondertitel is, anders de titel zelf.
    static func displayTitle(title: String, subtitle: String?) -> String {
        guard let s = subtitle?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return title }
        return title + " · " + s
    }
}
