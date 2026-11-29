import Foundation

/// Build 197 (versie 1.1.3): geen emoji meer in de Apple-apps en een knop "Schrijf een recensie" bovenaan in Instellingen
/// (iPhone, iPad en Mac). Pure logica, alleen Foundation (de zelftest compileert dit bestand los van de app).
enum Build197 {

    /// App Store-id van Bingr
    static let appStoreID = "6821401598"
    /// Opent de App Store op het recensiescherm van Bingr (iOS, iPadOS en macOS)
    static let writeReviewURLString = "https://apps.apple.com/nl/app/id\(appStoreID)?action=write-review"
    static var writeReviewURL: URL { URL(string: writeReviewURLString)! }

    /// Bevat de tekst een emoji? Zelfde regels als tools/check_no_emoji.py: standaard-emoji (Emoji_Presentation),
    /// vlaggen, variatiekeuze U+FE0F, keycaps en ZWJ-reeksen. Typografische tekens als ✓ ★ ● → blijven toegestaan.
    static func containsEmoji(_ s: String) -> Bool {
        for u in s.unicodeScalars {
            let v = u.value
            if (0x1F000...0x1FAFF).contains(v) { return true }
            if v == 0xFE0F || v == 0x20E3 || v == 0x200D { return true }
            if u.properties.isEmojiPresentation { return true }
        }
        return false
    }
}
