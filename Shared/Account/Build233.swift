import Foundation

/// Build 233: dubbele downloads (zelfde id) opruimen. Twee bijna gelijktijdige downloads van dezelfde titel konden
/// allebei in de lijst komen; de tweede kreeg nooit een eigen einde en was niet te verwijderen.
enum Build233 {
    /// Welke posities blijven staan: per id de hoogste score (bij gelijke score de eerste), in de oorspronkelijke volgorde.
    static func keepIndices(ids: [String], scores: [Double]) -> [Int] {
        precondition(ids.count == scores.count)
        var best: [String: Int] = [:]
        for i in ids.indices {
            if let b = best[ids[i]] { if scores[i] > scores[b] { best[ids[i]] = i } } else { best[ids[i]] = i }
        }
        return ids.indices.filter { best[ids[$0]] == $0 }
    }
}
