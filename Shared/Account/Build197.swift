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

    // MARK: Avatar-iconen (geen emoji opslaan, oude emoji-waarden wel blijven lezen)

    /// Nieuwe keuzes slaan een icoon-id op als `sym:<SF-symboolnaam>` (docs/ACCOUNT.md, "Build 197"). Oudere waarden
    /// (emoji, een kale SF-symboolnaam) blijven geldig en worden bij het lezen omgezet; ze worden nooit herschreven.
    static let symbolPrefix = "sym:"
    static func symbolID(_ name: String) -> String { symbolPrefix + name }

    /// Emoji (eerste teken) -> SF Symbol voor de gangbare profielemoji's van web en Android
    private static let emojiSymbols: [UInt32: String] = [
        0x1F600: "face.smiling", 0x1F601: "face.smiling", 0x1F602: "face.smiling", 0x1F603: "face.smiling", 0x1F604: "face.smiling",
        0x1F642: "face.smiling", 0x1F60A: "face.smiling", 0x1F60E: "face.smiling", 0x1F913: "face.smiling", 0x1F929: "face.smiling",
        0x1F431: "pawprint", 0x1F436: "pawprint", 0x1F43B: "pawprint", 0x1F98A: "pawprint", 0x1F981: "pawprint",
        0x1F43C: "pawprint", 0x1F428: "pawprint", 0x1F42F: "pawprint", 0x1F438: "pawprint", 0x1F427: "pawprint",
        0x1F430: "hare", 0x1F407: "hare",
        0x2B50: "star", 0x1F31F: "star", 0x2764: "heart", 0x1F499: "heart", 0x1F49A: "heart", 0x1F49C: "heart",
        0x1F525: "flame", 0x26A1: "bolt", 0x1F3AC: "film", 0x1F3A5: "film", 0x1F3AE: "gamecontroller", 0x1F579: "gamecontroller",
        0x1F37F: "popcorn", 0x1F451: "crown", 0x1F319: "moon.stars", 0x1F31B: "moon.stars", 0x2600: "sun.max", 0x1F308: "sun.max",
        0x1F680: "paperplane", 0x1F3B5: "music.note", 0x1F3B6: "music.note", 0x1F3A7: "headphones", 0x26BD: "soccerball",
        0x1F3C0: "sportscourt", 0x1F3C8: "sportscourt", 0x1F3BE: "sportscourt", 0x1F4FA: "tv", 0x1F30D: "globe", 0x1F30E: "globe",
        0x1F30F: "globe", 0x1F464: "person", 0x1F9D2: "person", 0x1F466: "person", 0x1F467: "person", 0x1F468: "person",
        0x1F469: "person", 0x1F3A8: "paintbrush", 0x1F4DA: "book.closed", 0x1F4D6: "book.closed", 0x2728: "sparkle",
        0x2602: "umbrella", 0x2614: "umbrella", 0x1F984: "sparkle", 0x1F47D: "sparkle", 0x1F916: "gamecontroller"
    ]

    /// SF Symbol voor een emoji (nil als het geen bekende emoji is)
    static func symbolForEmoji(_ s: String) -> String? {
        guard let u = s.unicodeScalars.first else { return nil }
        if let hit = emojiSymbols[u.value] { return hit }
        return containsEmoji(String(u)) ? "person" : nil
    }

    /// Het symbool van een avatar uit gesynchroniseerde gegevens: `sym:<naam>` -> naam, een kale SF-symboolnaam blijft,
    /// een emoji wordt een passend symbool, al het andere (leeg, vreemde tekens) `person`.
    static func avatarSymbol(_ raw: String?) -> String {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return "person" }
        if s.hasPrefix(symbolPrefix) { s = String(s.dropFirst(symbolPrefix.count)) }
        let ok = s.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ($0.value >= 48 && $0.value <= 57) || $0 == ".") }
        if ok, !s.isEmpty { return s }
        return symbolForEmoji(s) ?? "person"
    }

    // MARK: Programma-afbeelding in de gids

    /// De afbeelding van een programma (XMLTV `<icon src="...">`): alleen een geldige http(s)-link, niet te lang
    static func programImageURL(_ raw: String?) -> URL? {
        guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, t.count <= 600 else { return nil }
        let l = t.lowercased()
        guard l.hasPrefix("https://") || l.hasPrefix("http://") else { return nil }
        guard let u = URL(string: t), let h = u.host, !h.isEmpty else { return nil }
        return u
    }

    /// Alleen programma's rond nu krijgen hun afbeelding bewaard (geheugen en cache blijven klein): 1 dag terug, 2 vooruit
    static func keepsImage(start: Double, end: Double, now: Double) -> Bool {
        end > now - 86400 && start < now + 2 * 86400
    }

    /// Vaste tint (0..<1) per zendernaam voor de donkere terugvaltegel; niet overal dezelfde kleur (FNV-1a)
    static func tintHue(_ name: String) -> Double {
        var h: UInt32 = 2166136261
        for b in name.lowercased().utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return Double(h % 360) / 360.0
    }
}
