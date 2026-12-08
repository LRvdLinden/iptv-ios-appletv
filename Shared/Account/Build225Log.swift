import Foundation

/// Build 225: korte, anonieme diagnoseregels over het bijwerken (bijv. "catalogus ongewijzigd: overgeslagen (hash)").
/// Alleen een tijdstip en een vaste tekst: geen servers, adressen, namen of aantallen van de gebruiker. De laatste 12
/// regels blijven op het apparaat bewaard en gaan mee in de diagnose (`notes`).
@MainActor
final class Build225Log {
    static let shared = Build225Log()
    private let key = "diag.notes.v225"
    private(set) var lines: [String] = []

    private init() {
        lines = UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    /// Voegt een regel toe (met tijdstip). Dezelfde tekst direct achter elkaar wordt samengevoegd tot één regel.
    func note(_ text: String, at date: Date = Date()) {
        lines = Build225.appendNote(lines, text, stamp: FastISO.string(date))
        UserDefaults.standard.set(lines, forKey: key)
    }
}
