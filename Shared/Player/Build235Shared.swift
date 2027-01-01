import Foundation

// Build 235: gedeelde gegevens voor de widgets "Verder kijken" en "Favoriete zenders", de Top Shelf van de Apple TV en
// Siri (zenderlijst). De app schrijft een klein JSON-bestand en kleine afbeeldingen in de App Group; de extensies lezen.
//
// Let op: dit bestand gaat ook mee in de widget-extensies en de Top Shelf-extensie en mag daarom alleen Foundation gebruiken.

enum Build235Shared {
    static let appGroup = "group.nl.lrvdlinden.bingr"
    static let continueKind = "nl.lrvdlinden.bingr.continue235"
    static let favoritesKind = "nl.lrvdlinden.bingr.favorites235"
    static let snapshotFile = "shelf235.json"
    static let channelsFile = "channels235.json"
    static let maxItems = 12
    static let maxChannels = 4000

    struct Item: Codable, Equatable, Hashable {
        var id: String
        var title: String
        var subtitle: String? = nil
        /// 0...1 bij Verder kijken
        var progress: Double? = nil
        /// bestandsnaam van de afbeelding in de map van de App Group
        var image: String? = nil
        /// bingr://-link die de app opent
        var link: String
    }

    struct Snapshot: Codable, Equatable {
        var continueItems: [Item] = []
        var favorites: [Item] = []
        /// teksten in de taal van de app (de extensies hebben geen eigen vertalingen)
        var texts: [String: String] = [:]
        var updated: Date = Date()

        func text(_ key: String, _ fallback: String) -> String { texts[key] ?? fallback }
        var withoutDate: Snapshot { var c = self; c.updated = .distantPast; return c }
        func encoded() -> Data? { try? JSONEncoder().encode(self) }
        static func decode(_ data: Data?) -> Snapshot? {
            guard let data else { return nil }
            return try? JSONDecoder().decode(Snapshot.self, from: data)
        }
    }

    /// Zender voor Siri ("Zet NPO 1 aan")
    struct ChannelRef: Codable, Equatable, Hashable {
        var id: String
        var name: String
    }

    static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("shelf235", isDirectory: true)
    }

    static func readSnapshot() -> Snapshot? {
        guard let dir = directory else { return nil }
        return Snapshot.decode(try? Data(contentsOf: dir.appendingPathComponent(snapshotFile)))
    }

    static func readChannels() -> [ChannelRef] {
        guard let dir = directory, let data = try? Data(contentsOf: dir.appendingPathComponent(channelsFile)),
              let list = try? JSONDecoder().decode([ChannelRef].self, from: data) else { return [] }
        return list
    }

    /// Vaste bestandsnaam voor een afbeeldings-URL (FNV-1a)
    static func imageFileName(_ url: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in url.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(h, radix: 16) + ".png"
    }

    private static let unreserved: CharacterSet = {
        var c = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        c.insert(charactersIn: "-._~")
        return c
    }()

    private static func encode(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s }

    /// `bingr://live?channel=<id>` (bestaande link: opent de zender)
    static func channelLink(_ id: String) -> String { "bingr://live?channel=" + encode(id) }

    /// `bingr://continue` (laatst bekeken) of `bingr://continue?key=<voortgangssleutel>`
    static func continueLink(key: String?) -> String {
        guard let key, !key.isEmpty else { return "bingr://continue" }
        return "bingr://continue?key=" + encode(key)
    }

    /// Sleutel uit een `bingr://continue`-link: nil = geen sleutel; `isContinue` = is het zo'n link
    static func parseContinue(_ url: URL) -> (isContinue: Bool, key: String?) {
        guard url.scheme?.lowercased() == "bingr", let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return (false, nil) }
        let target = (c.host?.isEmpty == false ? c.host! : c.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
        guard target == "continue" else { return (false, nil) }
        let key = c.queryItems?.first { $0.name == "key" }?.value.flatMap { $0.isEmpty ? nil : $0 }
        return (true, key)
    }
}
