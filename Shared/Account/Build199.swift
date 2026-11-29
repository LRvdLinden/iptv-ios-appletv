import Foundation

/// Build 199 (versie 1.1.3): een tegel "Nieuwe aflevering" in Verder kijken speelt altijd de aflevering af waarvoor de tegel
/// gemaakt is, vanaf het begin, via de server waar de serie vandaan komt (zonder de open server te wisselen). Lukt dat niet,
/// dan een eerlijke terugval (de serie openen of zoeken), nooit stil niets. Pure logica, alleen Foundation (de zelftest
/// compileert dit bestand los van de app).
enum Build199 {

    struct Ep: Equatable {
        let id: String
        let season: Int
        let number: Int
        init(id: String, season: Int, number: Int) { self.id = id; self.season = season; self.number = number }
    }

    /// Wat er bij een tik gebeurt
    enum Decision: Equatable {
        /// de aflevering afspelen (index in de lijst met afleveringen)
        case play(index: Int)
        /// de serie staat er wel, maar de aflevering niet (of de server gaf geen afleveringen): detailpagina van de serie
        case openSeries
        /// de serie is niet gevonden op die server: zoeken (en anders de melding)
        case search
    }

    /// Welke aflevering hoort bij de tegel: eerst het id van de aflevering waarvoor de tegel is gemaakt, anders dezelfde
    /// (seizoen, nummer) uit `newEpisodeKey` ("1-5"). nil = niet gevonden.
    static func pick(_ eps: [Ep], tileID: String, key: String?) -> Int? {
        if let i = eps.firstIndex(where: { $0.id == tileID }) { return i }
        guard let k = key.flatMap(Build195.parse) else { return nil }
        return eps.firstIndex { $0.season == k.season && $0.number == k.number }
    }

    static func decide(seriesFound: Bool, episodes: [Ep], tileID: String, key: String?) -> Decision {
        guard seriesFound else { return .search }
        guard let i = pick(episodes, tileID: tileID, key: key) else { return .openSeries }
        return .play(index: i)
    }

    /// De server van de tegel: de server van de serie, anders de open server (nil = geen van beide bekend).
    static func server(ofSeries sourceID: UUID?, active: UUID?) -> UUID? { sourceID ?? active }

    /// Is dit een andere server dan de open server? (dan afspelen via die server, zonder te wisselen)
    static func isOtherServer(ofSeries sourceID: UUID?, active: UUID?) -> Bool {
        guard let sourceID else { return false }
        return sourceID != active
    }
}
