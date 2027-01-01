import Foundation

/// Build 235: pure logica (alleen Foundation en CatalogNorm uit CatalogMeta.swift; getest in tools/selftest/main.swift, zonder UI):
///  a. herinnering vóór het einde van een IPTV-abonnement (`Expiry`)
///  b. EPG-tijdverschuiving per zender en per groep, ook `tvg-shift` uit M3U (`Shift`)
///  c. Favorieten bovenaan in de zenderlijst en d. dubbele zenders invouwen (`Arrange`)
enum Build235 {

    // MARK: - a. Einde van het abonnement

    enum Expiry {
        /// Hoeveel dagen vóór het einde er een melding komt
        static let daysBefore = [7, 1]
        /// Tijdstip (lokale tijd) van de melding
        static let hour = 10
        static let idPrefix = "bingr.expiry."

        /// `exp_date` van Xtream (Unix-tijd, als tekst of getal). nil = onbeperkt (0, leeg, "null") of onbekend.
        static func parse(_ raw: String?) -> Date? {
            guard let raw else { return nil }
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let v = Double(t), v.isFinite, v > 946_684_800 else { return nil }   // na 1-1-2000
            return Date(timeIntervalSince1970: v)
        }

        struct Reminder: Equatable {
            let daysBefore: Int
            let fire: Date
            let identifier: String
        }

        static func identifier(source: String, daysBefore: Int) -> String {
            idPrefix + source + "." + String(daysBefore)
        }

        /// Sleutel van een server: adres (kleine letters, zonder slash aan het eind, met http als er geen schema is) en
        /// gebruikersnaam. Dezelfde sleutel aan beide kanten (XtreamClient en de lijst met bronnen).
        static func storeKey(server: String, username: String) -> String {
            var s = server.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            while s.hasSuffix("/") { s.removeLast() }
            if !s.hasPrefix("http") { s = "http://" + s }
            return s + "|" + username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }

        /// Welke meldingen horen bij dit einde: alleen die nog in de toekomst liggen en vóór het einde. Een einde dat al
        /// voorbij is, of meer dan 10 jaar weg ("onbeperkt" als einddatum), geeft niets.
        static func plan(expiry: Date, now: Date, source: String, calendar: Calendar = Calendar.current) -> [Reminder] {
            guard expiry > now, expiry.timeIntervalSince(now) < 10 * 365 * 86_400 else { return [] }
            var out: [Reminder] = []
            for d in daysBefore {
                guard let day = calendar.date(byAdding: .day, value: -d, to: expiry) else { continue }
                var c = calendar.dateComponents([.year, .month, .day], from: day)
                c.hour = hour
                c.minute = 0
                c.second = 0
                guard let fire = calendar.date(from: c), fire > now.addingTimeInterval(60), fire < expiry else { continue }
                out.append(Reminder(daysBefore: d, fire: fire, identifier: identifier(source: source, daysBefore: d)))
            }
            return out
        }
    }

    // MARK: - b. EPG-tijdverschuiving

    enum Shift {
        /// Hoogstens 12 uur naar voren of achteren
        static let maxMinutes = 720
        /// Achtervoegsel van een verschoven gids-sleutel ("npo1.nl#shift+60"): de verschoven kopie van de programmalijst
        static let marker = "#shift"

        static func clamp(_ minutes: Int) -> Int { min(max(minutes, -maxMinutes), maxMinutes) }

        /// `tvg-shift` uit een M3U ("+1", "-2", "1.5", " 2 ") in uren; nil als het geen bruikbaar getal is
        static func parseTVG(_ raw: String?) -> Double? {
            guard let raw else { return nil }
            var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.hasPrefix("+") { t.removeFirst() }
            guard let v = Double(t), v.isFinite, abs(v) <= 12 else { return nil }
            return v
        }

        static func tvgMinutes(_ hours: Double?) -> Int {
            guard let h = hours, h.isFinite else { return 0 }
            return clamp(Int((h * 60).rounded()))
        }

        /// De eigen regels van een bron (per profiel bewaard): minuten per zender-id en per groep (weergavenaam).
        /// Een eigen waarde voor de zender gaat voor die van de groep, die gaat voor `tvg-shift`; 0 = geen eigen waarde.
        struct Rules: Codable, Equatable {
            var channels: [String: Int] = [:]
            var groups: [String: Int] = [:]

            var isEmpty: Bool { channels.isEmpty && groups.isEmpty }

            func minutes(channel: String, group: String, tvgHours: Double?) -> Int {
                if let c = channels[channel] { return c }
                if let g = groups[group] { return g }
                return Shift.tvgMinutes(tvgHours)
            }

            mutating func setChannel(_ id: String, minutes: Int) {
                let m = Shift.clamp(minutes)
                if m == 0 { channels[id] = nil } else { channels[id] = m }
            }

            mutating func setGroup(_ name: String, minutes: Int) {
                let m = Shift.clamp(minutes)
                if m == 0 { groups[name] = nil } else { groups[name] = m }
            }
        }

        /// Sleutel van de verschoven kopie van een programmalijst; 0 minuten = de gewone sleutel
        static func key(base: String, minutes: Int) -> String {
            minutes == 0 ? base : base + marker + (minutes > 0 ? "+" : "") + String(minutes)
        }

        /// De gewone gids-sleutel (zonder achtervoegsel van een verschuiving)
        static func baseKey(_ key: String) -> String {
            guard let r = key.range(of: marker, options: .backwards) else { return key }
            return String(key[..<r.lowerBound])
        }

        /// Programma's met begin en einde `seconds` verschoven (generiek: EPGProgram zit niet in de zelftest)
        static func shifted<P>(_ list: [P], seconds: TimeInterval, start: WritableKeyPath<P, Date>,
                               end: WritableKeyPath<P, Date>) -> [P] {
            list.map { p in
                var x = p
                x[keyPath: start] = p[keyPath: start].addingTimeInterval(seconds)
                x[keyPath: end] = p[keyPath: end].addingTimeInterval(seconds)
                return x
            }
        }
    }

    // MARK: - c en d. Zenderlijst: favorieten bovenaan, dubbele zenders invouwen

    enum Arrange {
        /// Favorieten vooraan, verder de volgorde van de lijst. Zonder favorieten (of alleen favorieten) blijft de lijst zoals hij is.
        static func favoritesFirst<T>(_ items: [T], isFavorite: (T) -> Bool) -> [T] {
            var fav: [T] = []
            var rest: [T] = []
            for x in items {
                if isFavorite(x) { fav.append(x) } else { rest.append(x) }
            }
            return fav.isEmpty || rest.isEmpty ? items : fav + rest
        }

        /// Kwaliteit uit de naam: 0 = geen label of SD, 1 = HD, 2 = FHD/1080, 3 = UHD/4K, 4 = 8K
        static func quality(of name: String) -> Int {
            let words = name.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map { String($0) }
            var q = 0
            for w in words {
                switch w {
                case "8k": q = max(q, 4)
                case "4k", "uhd", "2160", "2160p": q = max(q, 3)
                case "fhd", "1080", "1080p", "1080i": q = max(q, 2)
                case "hd", "hdtv", "720", "720p": q = max(q, 1)
                default: break
                }
            }
            return q
        }

        struct FoldInput {
            let id: String
            let name: String
            let epg: String?
        }

        /// Sleutel waaronder zenders als dubbel gelden: zelfde gids-id en zelfde kwaliteit, anders dezelfde genormaliseerde
        /// naam (landcode en kwaliteitslabels weg, zoals CatalogNorm; minstens 3 tekens) en dezelfde kwaliteit. nil = niet invouwen.
        static func foldKey(_ c: FoldInput) -> String? {
            let q = quality(of: c.name)
            if let e = c.epg?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !e.isEmpty {
                let base = Shift.baseKey(e)
                if !base.isEmpty { return "e:" + base + "|" + String(q) }
            }
            let n = CatalogNorm.channel(c.name)
            return n.count >= 3 ? "n:" + n + "|" + String(q) : nil
        }

        /// Dubbele zenders invouwen: de eerste van elke groep blijft, de rest komt als alternatieven bij de eerste
        /// (op id van de eerste). Volgorde van de lijst blijft; zenders zonder sleutel blijven altijd staan.
        static func fold<T>(_ items: [T], input: (T) -> FoldInput) -> (kept: [T], alternatives: [String: [T]]) {
            var firstIndex: [String: Int] = [:]
            var kept: [T] = []
            var alts: [String: [T]] = [:]
            for x in items {
                guard let k = foldKey(input(x)) else { kept.append(x); continue }
                if let at = firstIndex[k] {
                    alts[input(kept[at]).id, default: []].append(x)
                } else {
                    firstIndex[k] = kept.count
                    kept.append(x)
                }
            }
            return (kept, alts)
        }
    }
}
