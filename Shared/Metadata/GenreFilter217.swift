import Foundation

// MARK: - Genrefilter in lijsten (build 217)

/// Pure logica van het genrefilter op de categoriepagina: een titel hoort bij een lijst met genre-indexen
/// (indexen in `BrowseGenre.all`, dus al genormaliseerd: Comedy, Komedie en Comedia zijn hetzelfde genre).
/// Alleen Foundation, zodat de zelftest (tools/selftest) hem los van de app kan draaien.
enum GenreFilter217 {
    /// Alle gekozen genres moeten voorkomen (EN, niet OF). Zonder keuze komt elke titel door.
    static func matches(_ genres: [Int], selected: Set<Int>) -> Bool {
        selected.isEmpty || selected.isSubset(of: genres)
    }

    /// De titels die bij alle gekozen genres horen, in dezelfde volgorde.
    static func filter<T>(_ items: [T], selected: Set<Int>, genres: (T) -> [Int]) -> [T] {
        guard !selected.isEmpty else { return items }
        return items.filter { selected.isSubset(of: genres($0)) }
    }

    /// Aantallen voor het menu, binnen de titels die nu al bij de keuze passen:
    /// een ongekozen genre telt hoeveel titels er overblijven als je het erbij kiest (alleen genres met minstens één titel),
    /// een gekozen genre telt de titels die nu zichtbaar zijn.
    static func counts<T>(_ items: [T], selected: Set<Int>, genres: (T) -> [Int]) -> [Int: Int] {
        var out: [Int: Int] = [:]
        var matched = 0
        for item in items {
            let g = genres(item)
            guard selected.isSubset(of: g) else { continue }
            matched += 1
            for x in Set(g) where !selected.contains(x) { out[x, default: 0] += 1 }
        }
        for s in selected { out[s] = matched }
        return out
    }

    struct MenuItem: Equatable, Sendable { let genre: Int; let count: Int }

    /// Genres voor het menu: alleen die met een aantal, op aantal (meeste eerst) en dan op volgorde van de genrelijst;
    /// `hidden` zijn genres die niets toevoegen (het genre van de categorie zelf).
    static func menu(counts: [Int: Int], selected: Set<Int>, hidden: Set<Int> = []) -> [MenuItem] {
        counts.filter { ($0.value > 0 && !hidden.contains($0.key)) || selected.contains($0.key) }
            .map { MenuItem(genre: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.genre < $1.genre }
    }

    /// Genre aan- of uitzetten in de keuze.
    static func toggled(_ selected: Set<Int>, _ genre: Int) -> Set<Int> {
        var s = selected
        if s.contains(genre) { s.remove(genre) } else { s.insert(genre) }
        return s
    }

    /// Een gekozen genre dat niet meer bestaat (bijvoorbeeld na het bijwerken van de bibliotheek) valt weg.
    static func pruned(_ selected: Set<Int>, available: Set<Int>) -> Set<Int> {
        selected.intersection(available)
    }

    /// build 218: de knop staat er zodra er genres bekend zijn (die staan direct in het menu), of als er nog genres
    /// worden aangevuld (dan staat alleen de regel "Bezig met aanvullen…" in het menu). Niets bekend en niets te doen: geen knop.
    static func showsMenu(genres: Int, busy: Bool) -> Bool { genres > 0 || busy }

    /// De kleine regel "Bezig met aanvullen…" onderaan het menu: alleen zolang er nog wordt aangevuld.
    static func showsBusyLine(busy: Bool) -> Bool { busy }
}
