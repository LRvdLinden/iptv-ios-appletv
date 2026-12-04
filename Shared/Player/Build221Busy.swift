import Foundation

/// Build 221 (versie 1.1.7): betere regels voor "Alle streams bezet" (pure logica, alleen Foundation; de zelftest
/// compileert dit bestand los). De netwerkkant staat in `Build221BusyNet.swift`.
///
/// - Een eigen stream die net is gestopt of vervangen telt ± 60 s niet mee, per PROVIDER (server + gebruikersnaam), niet
///   per server-id: twee servers op dezelfde provider delen één verbindingslimiet.
/// - Pauze of laden is gewoon een eigen verbinding (dezelfde regel als spelen).
/// - Pas als een tweede, verse controle (na ± 3 s) ook "vol" zegt, is de server bezet.
/// - De melding toont per server "bezet 1/1" en wie er al kijkt (`list_streams`).
enum Busy221 {
    static let releaseWindow: TimeInterval = 60
    static let recheckDelay: TimeInterval = 3
    static let watcherMaxAge: TimeInterval = 90

    /// Sleutel van een provider: adres (zonder schema en slash) en gebruikersnaam, kleine letters.
    static func providerKey(server: String, username: String) -> String {
        var s = server.trimmingCharacters(in: .whitespaces).lowercased()
        for p in ["https://", "http://"] where s.hasPrefix(p) { s.removeFirst(p.count) }
        while s.hasSuffix("/") { s.removeLast() }
        return s + "|" + username.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// Wanneer een eigen verbinding naar een provider het laatst nog vast of net losgelaten is. Wordt bewaard
    /// (een app die wordt afgesloten of gedood sluit zijn stream nooit netjes), met een hartslag tijdens het kijken.
    struct Tracker: Equatable, Codable {
        var stamps: [String: TimeInterval] = [:]

        mutating func note(_ key: String, at now: Date) {
            stamps[key] = now.timeIntervalSince1970
            let cut = now.timeIntervalSince1970 - 600
            stamps = stamps.filter { $0.value > cut }
        }

        /// Aantal eigen verbindingen naar deze provider dat niet meetelt: de stream die nu wordt vervangen, of een
        /// die minder dan `releaseWindow` geleden is losgelaten.
        func releasing(_ key: String, replacingNow: Bool, now: Date) -> Int {
            if replacingNow { return 1 }
            guard let t = stamps[key] else { return 0 }
            let age = now.timeIntervalSince1970 - t
            return age >= 0 && age < releaseWindow ? 1 : 0
        }

        func encoded() -> Data? { try? JSONEncoder().encode(self) }
        static func decode(_ d: Data?) -> Tracker {
            guard let d, let t = try? JSONDecoder().decode(Tracker.self, from: d) else { return Tracker() }
            return t
        }
    }

    /// Uitkomst van één controle van één server.
    struct ServerCheck: Equatable {
        var name: String
        var active: Int
        var limit: Int
        var own: Int
        /// Verbindingen van anderen (of van buiten Bingr): wat de provider meldt min onze eigen vrijgekomen stream
        var effective: Int { Swift.max(0, active - Swift.max(0, own)) }
        var busy: Bool { Busy208.isBusy(limit: limit, active: active, ownReleasing: own) }
        /// "1/1"
        var countText: String { "\(effective)/\(limit)" }
    }

    /// Bezet pas als de eerste én de verse tweede controle dat zeggen. Geen antwoord op de tweede (nil) = niet blokkeren.
    static func confirmedBusy(first: ServerCheck?, second: ServerCheck?) -> Bool {
        guard let f = first, f.busy, let s = second else { return false }
        return s.busy
    }

    /// Regel voor het log: geen adressen of namen van gebruikers, alleen tellingen.
    static func logLine(_ c: ServerCheck, stage: String) -> String {
        "busy221 \(stage) \(c.name): \(c.active)/\(c.limit) actief, eigen \(c.own) → \(c.effective)/\(c.limit) \(c.busy ? "bezet" : "vrij")"
    }

    // MARK: Wie kijkt er al (list_streams)

    struct Watcher: Equatable {
        var deviceID: String
        var profile: String
        var device: String
        var title: String
        var lastPing: Date?
    }

    enum WatchLine: Equatable {
        case other(profile: String, device: String, title: String)
        case here(profile: String, title: String)
    }

    /// Streams van het account voor de melding. Een stream zonder ping in `watcherMaxAge` seconden telt niet (hij
    /// loopt niet meer); het eigen apparaat komt als `here`. Volgorde van de server blijft staan.
    static func lines(_ ws: [Watcher], ownDeviceID: String, now: Date) -> [WatchLine] {
        ws.compactMap { w in
            if let p = w.lastPing, now.timeIntervalSince(p) > watcherMaxAge { return nil }
            return w.deviceID == ownDeviceID
                ? .here(profile: w.profile, title: w.title)
                : .other(profile: w.profile, device: w.device, title: w.title)
        }
    }

    /// Vult `%@` in een (vertaalde) zin van links naar rechts.
    static func fill(_ template: String, _ args: [String]) -> String {
        var out = ""
        var rest = Substring(template)
        var i = 0
        while let r = rest.range(of: "%@") {
            out += rest[rest.startIndex..<r.lowerBound]
            out += i < args.count ? args[i] : ""
            i += 1
            rest = rest[r.upperBound...]
        }
        return out + rest
    }

    /// "<profiel> op <apparaat> kijkt <titel>"; het eigen apparaat als "dit apparaat" (`thisDevice`).
    static func text(_ line: WatchLine, template: String, thisDevice: String) -> String {
        switch line {
        case .other(let p, let d, let t): return fill(template, [p, d, t])
        case .here(let p, let t): return fill(template, [p, thisDevice, t])
        }
    }

    /// Aantal getoonde regels; de rest wordt "en nog N".
    static func shown(_ n: Int, max: Int = 4) -> (shown: Int, more: Int) { (Swift.min(n, max), Swift.max(0, n - max)) }
}
