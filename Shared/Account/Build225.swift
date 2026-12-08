import Foundation

/// Build 225 (1.1.8): zuivere logica (alleen Foundation; getest in de zelftest) voor
/// 1) het overslaan van het verwerken van een ongewijzigde Xtream-catalogus (vingerafdruk per download).
///    Op een Apple TV 4K (1e generatie) hing de app 25 s na elke verversing van ≈54.000 titels, ook als de
///    provider niets had veranderd. Er wordt alleen een SHA-256 per download bewaard, nooit inhoud of servergegevens.
/// 2) niet publiceren als de uitkomst gelijk is, en een echte wijziging uitstellen tijdens Live TV of afspelen.
/// 3) de lichte modus voor Apple TV 4K 1e generatie staat in `Build224.lightModels` (één modelcontrole).
/// 5) korte anonieme diagnoseregels (`appendNote`, bewaard door `Build225Log`).
enum Build225 {
    // MARK: 1. vingerafdruk van de downloads

    /// Verandert als de manier van inlezen verandert (dan eenmalig alles opnieuw verwerken). Verhogen bij elke
    /// wijziging in het inlezen van Xtream-lijsten (`XtreamClient.libraryWithStatus`, `mapLive`, `mapVod`, `mapSeries`).
    static let schema = 1

    /// De zes Xtream-downloads: zender-, film- en seriecategorieën en -lijsten
    static let hashKeys = ["lc", "ls", "vc", "vs", "sc", "ss"]

    /// Wat er per server bewaard wordt na een geslaagde volledige import (klein bestand in Caches).
    struct HashRecord: Codable, Equatable {
        var schema: Int
        /// Handtekening van alles buiten de downloads dat de uitkomst bepaalt (schema, app-build, taal, skipfilter)
        var signature: String
        var hashes: [String: String]
        var at: Double
    }

    /// Alle zes vingerafdrukken aanwezig (een mislukte download telt niet mee)
    static func isComplete(_ hashes: [String: String]) -> Bool {
        hashKeys.allSatisfy { !(hashes[$0] ?? "").isEmpty }
    }

    /// Mag het verwerken overgeslagen worden? Alleen als er een bewaarde import is met hetzelfde schema, dezelfde
    /// handtekening en zes gelijke vingerafdrukken, de bewaarde lijst er nog is en het geen handmatige verversing is.
    static func canSkip(stored: HashRecord?, current: [String: String], signature: String,
                        hasStoredLibrary: Bool, forced: Bool) -> Bool {
        guard !forced, hasStoredLibrary, let stored, stored.schema == schema, stored.signature == signature,
              isComplete(current), isComplete(stored.hashes) else { return false }
        return hashKeys.allSatisfy { stored.hashes[$0] == current[$0] }
    }

    /// Kan het overslaan in principe (zonder de downloads te kennen)? Dan hoeft de oude lijst van een andere server
    /// pas ná de vergelijking gelezen te worden (geheugen).
    static func couldSkip(stored: HashRecord?, signature: String, hasStoredLibrary: Bool, forced: Bool) -> Bool {
        guard !forced, hasStoredLibrary, let stored, stored.schema == schema, stored.signature == signature,
              isComplete(stored.hashes) else { return false }
        return true
    }

    /// Mogen de vingerafdrukken bewaard worden? Alleen na een volledig geslaagde import: alle zes aanwezig, alles
    /// geleverd zonder fout, een niet-lege lijst en een geslaagde `writeCache`. Anders valt de oude vingerafdruk weg.
    static func shouldStore(hashes: [String: String], complete: Bool, libraryEmpty: Bool, cacheSaved: Bool) -> Bool {
        cacheSaved && complete && !libraryEmpty && isComplete(hashes)
    }

    /// Stabiele korte vingerafdruk van een tekst (FNV-1a, 64 bit, hex). Niet cryptografisch: alleen om een
    /// handtekening kort te houden.
    static func fnv1a(_ s: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x0000_0100_0000_01b3 }
        return String(h, radix: 16)
    }

    /// Handtekening van de verborgen categorieën (wat `skipFilter(for:)` overslaat): onafhankelijk van de volgorde.
    /// Geen skipfilter = "none".
    static func skipSignature(active: Bool, hiddenGroups: [String], hiddenKeys: [String], merged: [String: String]) -> String {
        guard active else { return "none" }
        let m = merged.keys.sorted().map { "\($0)>\(merged[$0] ?? "")" }
        let parts = [hiddenGroups.sorted().joined(separator: "\u{1F}"), hiddenKeys.sorted().joined(separator: "\u{1F}"),
                     m.joined(separator: "\u{1F}")]
        return fnv1a(parts.joined(separator: "\u{1E}"))
    }

    /// Handtekening van alles buiten de downloads dat de ingelezen lijst bepaalt: schema, app-build (andere code kan
    /// anders inlezen), de taal van "Overig" en het skipfilter.
    static func signature(build: String, other: String, skip: String) -> String {
        fnv1a("\(schema)|\(build)|\(other)|\(skip)")
    }

    // MARK: 2. publiceren overslaan of uitstellen

    /// Wat is er veranderd tussen de gepubliceerde lijst en de nieuwe uitkomst?
    enum PublishChange: Equatable {
        /// niets: niet publiceren (libraryVersion en epgVersion blijven staan)
        case unchanged
        /// alleen de gids: wel publiceren, maar alleen epgVersion ophogen
        case guideOnly
        /// zenders, films of series zijn anders
        case full
    }

    static func publishChange(sameCatalog: Bool, sameGuide: Bool) -> PublishChange {
        if !sameCatalog { return .full }
        return sameGuide ? .unchanged : .guideOnly
    }

    /// Zo lang (seconden) wacht een verversing op het verlaten van Live TV; daarna toch toepassen (behalve tijdens afspelen)
    static let maxPublishWait: TimeInterval = 600

    /// Moet het in gebruik nemen van een nieuwe lijst wachten?
    /// - `hasCurrent`: er staat al een lijst op het scherm (anders niets om te beschermen: meteen).
    /// - `playing`: er speelt iets (speler of multiview): altijd wachten.
    /// - `backgrounded`: de app gaat naar de achtergrond: nu toepassen (er wordt niets getekend).
    /// - `liveScreen`: de gebruiker zit in Live TV of de gids: wachten tot `maxWait`.
    static func shouldDefer(hasCurrent: Bool, playing: Bool, liveScreen: Bool, backgrounded: Bool,
                            waited: TimeInterval, maxWait: TimeInterval = maxPublishWait) -> Bool {
        guard hasCurrent else { return false }
        if playing { return true }
        if backgrounded || !liveScreen { return false }
        return waited < maxWait
    }

    // MARK: diagnoseregels

    /// Een anonieme diagnoseregel erbij: nieuwste onderaan, max. 12 regels van max. 80 tekens, dezelfde tekst direct
    /// achter elkaar vervangt de vorige (alleen het tijdstip verandert).
    static func appendNote(_ list: [String], _ text: String, stamp: String, limit: Int = 12) -> [String] {
        let t = String(text.prefix(50))
        var out = list
        if let last = out.last, last.hasSuffix(" " + t) { out.removeLast() }
        out.append(String("\(stamp) \(t)".prefix(80)))
        if out.count > limit { out.removeFirst(out.count - limit) }
        return out
    }

    // MARK: bewaren (klein bestand per server)

    static func load(_ url: URL) -> HashRecord? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(HashRecord.self, from: d)
    }

    static func save(_ r: HashRecord, to url: URL) {
        guard let d = try? JSONEncoder().encode(r) else { return }
        try? d.write(to: url, options: .atomic)
    }

    static func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }
}

/// De uitkomst "niets veranderd" van `XtreamClient.libraryWithStatus`: geen fout, de bewaarde lijst blijft staan.
struct CatalogUnchanged225: Error {}

/// Wat `XtreamClient.libraryWithStatus` nodig heeft om te vergelijken, en waar het de vingerafdrukken neerzet.
/// Eén keer geschreven (na het downloaden), daarna alleen gelezen.
final class CatalogCheck225: @unchecked Sendable {
    let stored: Build225.HashRecord?
    let signature: String
    let hasStoredLibrary: Bool
    let forced: Bool
    private let lock = NSLock()
    private var current: [String: String] = [:]

    init(stored: Build225.HashRecord?, signature: String, hasStoredLibrary: Bool, forced: Bool) {
        self.stored = stored
        self.signature = signature
        self.hasStoredLibrary = hasStoredLibrary
        self.forced = forced
    }

    var hashes: [String: String] { lock.lock(); defer { lock.unlock() }; return current }
    func record(_ h: [String: String]) { lock.lock(); current = h; lock.unlock() }

    /// Kan het overslaan gezien de bewaarde gegevens (nog zonder downloads)?
    var couldSkip: Bool {
        Build225.couldSkip(stored: stored, signature: signature, hasStoredLibrary: hasStoredLibrary, forced: forced)
    }

    func unchanged(_ h: [String: String]) -> Bool {
        Build225.canSkip(stored: stored, current: h, signature: signature, hasStoredLibrary: hasStoredLibrary, forced: forced)
    }
}
