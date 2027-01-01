// Zelftest van de pure logica van build 128 (Shared/Account/CatalogMeta.swift), los van de app gebouwd in CI:
//   swiftc -O Shared/Account/CatalogMeta.swift Shared/Account/Build140.swift tools/selftest/main.swift -o selftest && ./selftest
import Foundation
setvbuf(stdout, nil, _IONBF, 0)   // build 229: uitvoer meteen wegschrijven (ook bij een crash)

var failures = 0
var checks = 0
func check(_ ok: Bool, _ what: String, file: String = #file, line: Int = #line) {
    checks += 1
    if !ok { failures += 1; print("FOUT (regel \(line)): \(what)") }
}
func eq<T: Equatable>(_ a: T, _ b: T, _ what: String, line: Int = #line) {
    check(a == b, "\(what): verwacht \(b), kreeg \(a)", line: line)
}

// MARK: normaliseren

eq(CatalogNorm.title("NL | The Batman (2022) [4K]").norm, "thebatman", "titel met label, jaar en 4K")
eq(CatalogNorm.title("NL | The Batman (2022) [4K]").year, 2022, "jaar uit de titel")
eq(CatalogNorm.title("The Batman 2022").norm, "thebatman", "jaar achteraan zonder haken")
eq(CatalogNorm.title("|EN| Amélie").norm, "amelie", "accenten en |EN|")
eq(CatalogNorm.title("[NL] Breaking Bad S01E02").norm, "breakingbad", "afleveringsmarkering weg")
eq(CatalogNorm.title("1917").norm, "1917", "titel die een jaartal is")
eq(CatalogNorm.title("Blade Runner 2049 (2017)").year, 2017, "laatste jaar telt")
eq(CatalogNorm.title("Blade Runner 2049 (2017)").norm, "bladerunner2049", "jaartal in de titel blijft")
eq(CatalogNorm.title("Dune: Part Two - NL").norm, "duneparttwo", "taal achteraan")
eq(CatalogNorm.title("Animal (IT)").norm, "animal", "taal tussen haken")
eq(CatalogNorm.channel("NL: NPO 1 FHD"), "npo1", "zender NL: … FHD")
eq(CatalogNorm.channel("|NL| NPO1 HD"), "npo1", "zender |NL|")
eq(CatalogNorm.channel("NPO 1 (4K)"), "npo1", "zender (4K)")
eq(CatalogNorm.channel("NL | RTL 4 HEVC 50fps"), "rtl4", "zender HEVC 50fps")
eq(CatalogNorm.channel("[BE] Eén HD"), "een", "zender [BE] met accent")
eq(CatalogNorm.channel("Discovery NL"), "discovery", "landcode achteraan")
eq(CatalogNorm.channel("NL - Ziggo Sport 2 UHD"), "ziggosport2", "zender NL - …")
eq(CatalogNorm.epg(" NPO1.nl "), "npo1.nl", "epg-id")
check(CatalogNorm.seasonEpisode("S1:E2 · Pilot")! == (1, 2), "s/e uit S1:E2")
check(CatalogNorm.seasonEpisode("S01E10")! == (1, 10), "s/e uit S01E10")
check(CatalogNorm.seasonEpisode("S2:A5 · Titel")! == (2, 5), "s/e uit Nederlandse ondertitel S2:A5")

// MARK: sleutels

eq(CatalogKey.normalize("ABCD-EF|xv123"), "abcd-ef|xv123", "sleutel: server-id klein, item exact")
eq(CatalogKey.normalize("ABCD|Item-X"), "abcd|Item-X", "item-id blijft exact")
eq(CatalogKey.remapKey("ABCD|Item-X"), "abcd|item-x", "remap-sleutel helemaal klein")
let u = UUID()
eq(CatalogRemap.appForm(u.uuidString.lowercased() + "|x1"), u.uuidString + "|x1", "app-vorm: UUID in hoofdletters")

// MARK: remap-ketens

var m = CatalogMeta()
check(m.addRemap(from: "A|1", to: "B|1", at: 10), "regel a→b")
check(m.addRemap(from: "b|1", to: "C|1", at: 11), "regel b→c")
eq(m.resolve("a|1"), "C|1", "keten a→b→c (hoofdletterongevoelig)")
eq(m.resolve("A|1"), "C|1", "keten vanaf hoofdletters")
eq(m.resolve("C|1"), nil as String?, "eindpunt heeft geen remap")
check(!m.addRemap(from: "c|1", to: "A|1", at: 12), "lus c→a geweigerd")
eq(m.resolve("a|1"), "C|1", "keten na geweigerde lus")
check(!m.addRemap(from: "x|1", to: "X|1", at: 1), "naar zichzelf geweigerd")
// lus van buitenaf (twee apparaten) → de oudste regel valt weg
var other = CatalogMeta()
other.remap["c|1"] = .init(to: "a|1", at: 5)
let merged = CatalogMeta.merge(m, other)
check(merged.resolve("a|1") != nil || merged.resolve("c|1") != nil, "na samenvoegen geen lus meer")
var loopFree = true
for k in merged.remap.keys where merged.resolve(k) == nil { loopFree = false }
check(loopFree, "elke regel in de samengevoegde meta leidt ergens heen")
eq(merged.remap["c|1"], nil as CatalogMeta.Remap?, "oudste regel van de lus weg")

// MARK: remap op lijsten

var rm = CatalogMeta()
let s1 = UUID(), s2 = UUID()
rm.addRemap(from: "\(s1.uuidString)|m1", to: "\(s2.uuidString.lowercased())|m9", at: 100)
let (newSet, ch) = CatalogRemap.set(["\(s1.uuidString)|m1", "\(s1.uuidString)|m2"], rm)
eq(newSet, ["\(s2.uuidString)|m9", "\(s1.uuidString)|m2"], "set remap")
eq(ch.count, 1, "één wijziging")
let (again, ch2) = CatalogRemap.set(newSet, rm)
eq(again, newSet, "idempotent")
eq(ch2.count, 0, "geen wijziging bij opnieuw toepassen")
let (lst, _) = CatalogRemap.list(["\(s1.uuidString.lowercased())|m1", "\(s2.uuidString)|m9", "x|y"], rm)
eq(lst, ["\(s2.uuidString)|m9", "x|y"], "lijst: zelfde plek, geen dubbele")

// MARK: catalogmeta JSON, samenvoegen, begrenzen

let now = Date().timeIntervalSince1970
var a = CatalogMeta()
a.set("S1|m1", .init(title: "Dune", year: 2021, kind: .movie, tmdb: 438631, image: nil, sid: "S1", serverName: "Een",
                     ep: nil, ch: nil, at: now - 10))
a.set("s1|c1", .init(title: "NPO 1", year: nil, kind: .channel, tmdb: nil, image: "https://x/logo.png", sid: "s1",
                     serverName: nil, ep: nil, ch: .init(name: "NPO 1 HD", epg: "npo1.nl"), at: now - 5))
a.set("s1|e1", .init(title: "Breaking Bad", year: 2008, kind: .episode, tmdb: nil, image: nil, sid: "s1", serverName: nil,
                     ep: .init(series: "s1|se1", seriesTitle: "Breaking Bad", season: 1, episode: 2), ch: nil, at: now))
a.extras["future"] = "[{\"x\":1}]"
let j = a.json()
check(JSONSerialization.isValidJSONObject(j), "geldige JSON")
let back = CatalogMeta(json: try! JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: j)))
eq(back.items.count, 3, "drie items terug")
eq(back.items["s1|m1"]?.tmdb, 438631, "tmdb terug")
eq(back.items["s1|e1"]?.ep?.episode, 2, "aflevering terug")
eq(back.items["s1|c1"]?.ch?.epg, "npo1.nl", "epg terug")
check(back.extras["future"] != nil, "onbekend veld blijft")
check(back.item(forKey: "S1|m1") != nil, "opzoeken hoofdletterongevoelig")
// tmdb als tekst (een andere app)
let txt = CatalogMeta(json: ["items": ["s9|z": ["t": "X", "k": "movie", "tmdb": "12", "sid": "s9", "at": "2026-01-01T00:00:00Z"]]])
eq(txt.items["s9|z"]?.tmdb, 12, "tmdb als tekst")

var b = CatalogMeta()
b.set("s1|m1", .init(title: "Dune (nieuw)", year: 2021, kind: .movie, tmdb: 438631, image: nil, sid: "s1", serverName: "Een",
                     ep: nil, ch: nil, at: now))
b.set("s1|m1x", .init(title: "Oud", year: nil, kind: .movie, tmdb: nil, image: nil, sid: "s1", serverName: nil,
                      ep: nil, ch: nil, at: now - 100 * 86400))
let mm = CatalogMeta.merge(a, b)
eq(mm.items["s1|m1"]?.title, "Dune (nieuw)", "nieuwste at wint")
eq(mm.items.count, 4, "alles samengevoegd")
var pr = mm
pr.prune(referenced: ["S1|m1"], now: now)
eq(pr.items["s1|m1x"], nil as CatalogMeta.Item?, "oud en niet verwezen: weg")
check(pr.items["s1|m1"] != nil, "verwezen blijft")
var oldRef = mm
oldRef.prune(referenced: ["s1|m1x"], now: now)
check(oldRef.items["s1|m1x"] != nil, "oud maar verwezen blijft")
var rr = CatalogMeta()
rr.remap["a|1"] = .init(to: "b|1", at: now - 200 * 86400)
rr.remap["c|1"] = .init(to: "d|1", at: now - 10)
rr.prune(referenced: [], now: now)
eq(rr.remap.count, 1, "remap ouder dan 180 dagen weg")

// grootte: 7000 items → max 6000 en onder de byte-grens
var big = CatalogMeta()
for i in 0..<7000 {
    big.items["s1|item\(i)"] = .init(title: "Een vrij lange titel nummer \(i) met wat extra tekst erbij", year: 2000 + i % 25,
                                     kind: .movie, tmdb: i, image: "https://image.tmdb.org/t/p/w342/abcdefghijklmnop\(i).jpg",
                                     sid: "s1", serverName: "Server", ep: nil, ch: nil, at: now - Double(i))
}
big.prune(referenced: ["s1|item6999"], now: now, maxBytes: 900_000)
check(big.items.count <= CatalogMeta.maxItems, "max 6000 items (\(big.items.count))")
check((big.encodedSize() ?? .max) <= 900_000, "onder 900 KB (\(big.encodedSize() ?? -1))")
check(big.items["s1|item6999"] != nil, "verwezen item blijft bij begrenzen")

// MARK: koppelen

let idx = CatalogIndex(titles: [
    CatalogIndex.entry(id: "xv1", kind: .movie, title: "NL | Dune (2021)", year: nil, tmdb: nil),
    CatalogIndex.entry(id: "xv2", kind: .movie, title: "Dune", year: 1984, tmdb: nil),
    CatalogIndex.entry(id: "xv3", kind: .movie, title: "Oppenheimer [4K]", year: 2023, tmdb: 872585),
    CatalogIndex.entry(id: "xs1", kind: .series, title: "Breaking Bad", year: 2008, tmdb: nil),
], channels: [
    CatalogIndex.channelEntry(id: "c1", name: "NL: NPO 1 FHD", epg: "NPO1.nl"),
    CatalogIndex.channelEntry(id: "c2", name: "RTL 4 HD", epg: nil),
])
eq(idx.title(kind: .movie, title: "Dune", year: 2021, tmdb: nil), "xv1", "titel + jaar")
eq(idx.title(kind: .movie, title: "Dune", year: 2022, tmdb: nil), "xv1", "jaar ±1")
eq(idx.title(kind: .movie, title: "Dune", year: 1985, tmdb: nil), "xv2", "ander jaar = andere film")
eq(idx.title(kind: .movie, title: "Dune", year: 2010, tmdb: nil), nil as String?, "jaar te ver weg")
eq(idx.title(kind: .movie, title: "Iets anders", year: nil, tmdb: 872585), "xv3", "tmdb gaat voor")
eq(idx.title(kind: .series, title: "Dune", year: 2021, tmdb: nil), nil as String?, "film is geen serie")
eq(idx.channel(name: "NPO 1 HD", epg: nil), "c1", "zender op naam")
eq(idx.channel(name: "Iets", epg: "npo1.NL"), "c1", "zender op epg-id")
eq(idx.channel(name: "|NL| RTL4", epg: nil), "c2", "zender RTL4")
let epItem = CatalogMeta.Item(title: "Breaking Bad", year: 2008, kind: .episode, tmdb: nil, image: nil, sid: "s1",
                              serverName: nil, ep: .init(series: "s1|x", seriesTitle: "Breaking Bad", season: 1, episode: 1),
                              ch: nil, at: 0)
eq(idx.match(epItem), "xs1", "aflevering → serie")
eq(CatalogIdentity.title(kind: .movie, title: "NL | Dune (2021)", year: nil, tmdb: nil),
   CatalogIdentity.title(kind: .movie, title: "Dune [4K]", year: 2021, tmdb: nil), "zelfde werk = zelfde identiteit")


// MARK: build 140: kindercategorieën

check(KidsCategory.isKids("NL | Kinderfilms"), "NL | Kinderfilms")
check(KidsCategory.isKids("|EN| Kids"), "|EN| Kids")
check(KidsCategory.isKids("EN - Cartoon Network"), "EN - Cartoon Network")
check(KidsCategory.isKids("[NL] Disney+"), "[NL] Disney+")
check(KidsCategory.isKids("Familiefilms"), "Familiefilms")
check(KidsCategory.isKids("NL: Nick Jr."), "Nick Jr.")
check(KidsCategory.isKids("BE | Ketnet"), "Ketnet")
check(KidsCategory.isKids("Z@pp"), "Z@pp")
check(KidsCategory.isKids("Kid - Fun"), "Kid als eerste woord, geen landcode")
check(KidsCategory.isKids("Jeugdseries"), "Jeugdseries")
check(KidsCategory.isKids("Animatie"), "Animatie")
check(KidsCategory.isKids("Baby TV"), "Baby TV")
check(!KidsCategory.isKids("Anime"), "anime is geen kindercategorie")
check(!KidsCategory.isKids("NL | Kidnap thrillers"), "kidnap telt niet")
check(!KidsCategory.isKids("Babylon"), "babylon telt niet")
check(!KidsCategory.isKids("Adult Swim cartoons"), "adult wint altijd")
check(!KidsCategory.isKids("XXX Kids"), "xxx wint altijd")
check(!KidsCategory.isKids("Kinder 18+"), "18+ wint altijd")
check(!KidsCategory.isKids("NL | Films"), "gewone categorie")
check(!KidsCategory.isKids(""), "lege naam")
eq(KidsCategory.normalize("NL | |EN| Kids"), "kids", "landprefix herhaald weg")

// MARK: build 140: categorieën per account

eq(AccountCategories.key(sid: "ABCD-EF", group: "NL | Films"), "abcd-ef|NL | Films", "sleutel: server-id klein, naam exact")
eq(AccountCategories.normalize("ABCD|Sport|HD"), "abcd|Sport|HD", "normaliseren: alleen het eerste deel")
eq(AccountCategories.migrate([["AB|x", "cd|y"], ["ab|x", "EF|z"]]), Set(["ab|x", "cd|y", "ef|z"]), "migratie: unie, kleine letters")
eq(AccountCategories.groups(["ab|x", "AB|y", "cd|z"], sid: "Ab"), Set(["x", "y"]), "groepen per server, hoofdletterongevoelig")

// MARK: build 140: Mijn lijst — eigen toevoeging na een verwijdering met een latere tijd

eq(ListStamp.addedAt(now: 100, knownRemoval: nil), 100, "geen verwijdering bekend")
eq(ListStamp.addedAt(now: 100, knownRemoval: 50), 100, "oudere verwijdering")
check(ListStamp.addedAt(now: 100, knownRemoval: 150) > 150, "verwijdering met voorlopende klok: toevoeging komt erna")
check(ListStamp.addedAt(now: 100, knownRemoval: 100) > 100, "gelijke tijd: toevoeging wint")
eq(ListStamp.addedAt(now: 0, knownRemoval: 150), 0, "eerste afstemming (tijd 0) blijft oud")

// MARK: build 140: Mijn lijst — toevoegen, meteen syncen, tweede apparaat

do {
    // apparaat A: al afgestemd (Mijn lijst: x), voegt y toe en synct meteen; de server heeft y nog niet
    let knownA: ListMerge.Stamps = (["s|x": 10], [:])
    let afterAdd = ListMerge.diff(knownA, current: ["s|x", "s|y"], now: 100)
    let serverStale: ListMerge.Stamps = (["s|x": 10], [:])
    let mergedA = ListMerge.merge(local: afterAdd, server: serverStale)
    check(mergedA.present["s|y"] != nil, "toevoegen → meteen sync → nog aanwezig")
    // apparaat B (ander apparaat, ook afgestemd) leest de upload van A
    let knownB: ListMerge.Stamps = (["s|x": 10], [:])
    let localB = ListMerge.diff(knownB, current: ["s|x"], now: 105)
    let mergedB = ListMerge.merge(local: localB, server: mergedA)
    check(mergedB.present["s|y"] != nil, "tweede apparaat ziet het toegevoegde item")
    check(mergedB.present["s|x"] != nil, "bestaand item blijft")
    // eerder op een apparaat met een voorlopende klok verwijderd (t=150), nu hier (t=100) opnieuw toegevoegd
    let knownC: ListMerge.Stamps = ([:], ["s|z": 150])
    let localC = ListMerge.diff(knownC, current: ["s|z"], now: 100)
    let mergedC = ListMerge.merge(local: localC, server: ([:], ["s|z": 150]))
    check(mergedC.present["s|z"] != nil, "opnieuw toegevoegd na verwijdering met latere tijd: blijft in Mijn lijst")
    // echte latere verwijdering op een ander apparaat wint wel
    let mergedD = ListMerge.merge(local: afterAdd, server: (["s|x": 10], ["s|y": 200]))
    check(mergedD.present["s|y"] == nil && mergedD.removed["s|y"] != nil, "latere verwijdering elders wint")
}

// MARK: build 140: ouderpoort

struct FixedGen: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state }
}
var gen = FixedGen(state: 42)
for _ in 0..<500 {
    let s = ParentGateSum.random(using: &gen)
    if s.multiply { check((6...12).contains(s.a) && (3...9).contains(s.b), "vermenigvuldiging binnen bereik") }
    else { check((11...49).contains(s.a) && (11...49).contains(s.b), "optelling tweecijferig") }
    check(s.answer < 1000, "antwoord past in 3 cijfers")
}
eq(ParentGateSum(a: 7, b: 8, multiply: true).text, "7 × 8 = ?", "tekst vermenigvuldiging")
eq(ParentGateSum(a: 23, b: 46, multiply: false).answer, 69, "optelling")
var gate = ParentGateState(sum: ParentGateSum(a: 7, b: 8, multiply: true))
eq(ParentGateState.sanitize("5a6x7 9"), "567", "alleen cijfers, max 3")
check(!gate.readyToCheck("5"), "nog niet vanzelf controleren")
check(gate.readyToCheck("56"), "vanzelf controleren bij 2 cijfers")
eq(gate.submit("55"), .wrong, "fout 1")
eq(gate.submit("54"), .wrong, "fout 2")
let otherSum = ParentGateSum(a: 9, b: 9, multiply: true)
eq(gate.submit("1", next: { otherSum }), .newSum, "fout 3 = nieuwe som")
eq(gate.sum, otherSum, "nieuwe som gezet")
eq(gate.attempts, 0, "pogingen opnieuw")
eq(gate.submit("81"), .correct, "goed antwoord")

// MARK: build 140: uitgelicht

eq(HeroRotation.pick(forYou: ["a", "b", "c"], new: ["x", "b", "y"]), ["a", "x", "b", "c", "y"], "om en om, zonder dubbele")
eq(HeroRotation.pick(forYou: (1...20).map(String.init), new: []).count, 8, "maximaal 8")
eq(HeroRotation.rotated(["a", "b", "c"], day: 4), ["b", "c", "a"], "start schuift per dag")
eq(HeroRotation.rotated(["a", "b", "c"], day: 4), HeroRotation.rotated(["a", "b", "c"], day: 4), "deterministisch")
eq(HeroRotation.start(day: -1, count: 3), 2, "negatieve dag")
let utc = { () -> Calendar in var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
eq(HeroRotation.day(Date(timeIntervalSince1970: 86_400 * 3 + 100), calendar: utc), 3, "dagnummer")

// MARK: build 140: Nieuw op Bingr

var seenMap: [String: Double] = [:]
check(FirstSeen.update(&seenMap, ids: ["a", "b"], now: 500, seeded: false), "eerste keer: vastgelegd")
eq(seenMap["a"], 0 as Double?, "eerste keer telt niet als nieuw")
FirstSeen.update(&seenMap, ids: ["a", "b", "c"], now: 600, seeded: true)
eq(seenMap["c"], 600 as Double?, "nieuw id krijgt nu")
check(!FirstSeen.update(&seenMap, ids: ["a", "c"], now: 700, seeded: true), "niets nieuws")
eq(FirstSeen.newest([("a", nil), ("b", 300), ("c", nil), ("d", 900)], firstSeen: seenMap, limit: 10), ["d", "c", "b"],
   "provider-datum, anders eerste keer gezien; zonder tijd niet")
eq(FirstSeen.newest([("x", 5), ("y", 5)], firstSeen: [:], limit: 1), ["x"], "gelijke tijd op id, limiet")

// MARK: build 145: servers laden bij openen (Vragen / Altijd / Nooit)

eq(StartLoad.mode(nil), .ask, "standaard Vragen")
eq(StartLoad.mode("garbage"), .ask, "onbekend = Vragen")
eq(StartLoad.mode("never"), .never, "Nooit")
for old in ["manual", "launch", "sixHours", "daily", "weekly", nil] as [String?] {
    eq(StartLoad.migrated(legacy: old, current: nil), .ask, "oude termijn \(old ?? "-") wordt Vragen")
}
eq(StartLoad.migrated(legacy: "daily", current: "always"), .always, "al gekozen instelling blijft")
eq(StartLoad.migrated(legacy: nil, current: "x"), .ask, "ongeldige nieuwe waarde = Vragen")
// Vragen
eq(StartLoad.decide(mode: .ask, hasCache: true, kids: false, decided: false), .ask, "Vragen met bewaarde lijst: vraag")
eq(StartLoad.decide(mode: .ask, hasCache: false, kids: false, decided: false), .none, "geen cache: al geladen, geen vraag")
eq(StartLoad.decide(mode: .ask, hasCache: true, kids: true, decided: false), .none, "kinderprofiel: Later")
eq(StartLoad.decide(mode: .ask, hasCache: true, kids: false, decided: true), .none, "één keer per sessie")
// Altijd
eq(StartLoad.decide(mode: .always, hasCache: true, kids: false, decided: false), .update, "Altijd: meteen bijwerken")
eq(StartLoad.decide(mode: .always, hasCache: true, kids: true, decided: false), .update, "Altijd ook bij een kinderprofiel")
eq(StartLoad.decide(mode: .always, hasCache: false, kids: false, decided: false), .update, "Altijd zonder cache: de rest bijwerken")
eq(StartLoad.decide(mode: .always, hasCache: true, kids: false, decided: true), .none, "Altijd: één keer per sessie")
// Nooit
eq(StartLoad.decide(mode: .never, hasCache: true, kids: false, decided: false), .none, "Nooit: niets")
eq(StartLoad.decide(mode: .never, hasCache: false, kids: false, decided: false), .none, "Nooit zonder cache: alleen het laden zelf")
// sessie
check(StartLoad.consumes(mode: .ask, kids: false, decided: false), "vraag gesteld: sessie beslist")
check(!StartLoad.consumes(mode: .ask, kids: true, decided: false), "kinderprofiel: vraag later bij een gewoon profiel")
check(StartLoad.consumes(mode: .always, kids: true, decided: false), "Altijd bij kinderprofiel: beslist")
check(!StartLoad.consumes(mode: .never, kids: true, decided: false), "Nooit bij kinderprofiel: niet beslist")
check(StartLoad.consumes(mode: .never, kids: true, decided: true), "eenmaal beslist blijft beslist")
// reeks: kinderprofiel, dan hoofdprofiel, dan terug uit de achtergrond / ander profiel
do {
    var decided = false
    var asked = 0
    for kids in [true, false, false, true, false] {
        if StartLoad.decide(mode: .ask, hasCache: true, kids: kids, decided: decided) == .ask { asked += 1 }
        decided = StartLoad.consumes(mode: .ask, kids: kids, decided: decided)
    }
    eq(asked, 1, "Vragen: precies één keer per keer openen")
}
check(StartLoad.skipJustLoaded(age: 30, justLoaded: true), "net geladen: niet nog eens")
check(!StartLoad.skipJustLoaded(age: 30, justLoaded: false), "bewaarde lijst: wel bijwerken")
check(!StartLoad.skipJustLoaded(age: 3600, justLoaded: true), "oud: wel bijwerken")

// MARK: build 140: Voor jou

eq(ForYouSeeds.rank([.init(key: "s1", at: 10), .init(key: "m1", at: 50), .init(key: "s1", at: 20), .init(key: "m2", at: 40)], limit: 2),
   ["s1", "m1"], "meest bekeken, dan laatst bekeken")
eq(ForYouSeeds.score(genres: [16, 35], group: "Kids", seedGenres: [16: 3], seedGroups: ["Kids": 1]), 5, "score")

// MARK: build 141: Mijn lijst na zoeken (zoekresultaat, andere server, TMDB) — meteen zichtbaar, na sync, tweede apparaat

eq(MyListID.forTitle(id: "m-123", tmdb: 603, isShow: false), "m-123" as String?, "titel uit een bibliotheek houdt zijn id")
eq(MyListID.forTitle(id: "rec-tt0133093", tmdb: 603, isShow: false), "tmdb-movie-603" as String?, "aanbeveling → TMDB-id")
eq(MyListID.forTitle(id: "rec-Dark", tmdb: 70523, isShow: true), "tmdb-tv-70523" as String?, "aanbeveling serie → TMDB-id")
eq(MyListID.forTitle(id: "rec-x", tmdb: nil, isShow: false), nil as String?, "zonder TMDB-id geen Mijn lijst")
let S1 = "AAAAAAAA-0000-0000-0000-000000000001", S2 = "BBBBBBBB-0000-0000-0000-000000000002"
eq(MyListID.origin(of: "\(S1)|m7", activeSID: S1), .active, "open server")
eq(MyListID.origin(of: "\(S1.lowercased())|m7", activeSID: S1), .active, "open server, kleine letters (web/Android)")
eq(MyListID.origin(of: "\(S2)|m42", activeSID: S1), .otherServer, "andere server")
eq(MyListID.origin(of: "\(S1)|tmdb-movie-603", activeSID: S1), .external, "TMDB-titel")
eq(MyListID.origin(of: "\(S2)|tmdb-tv-1", activeSID: S1), .external, "TMDB-titel onder een andere server-id")
eq(MyListID.origin(of: "kapot", activeSID: S1), nil as MyListID.Origin?, "geen geldige sleutel")
do {
    // apparaat A (open server S1) zoekt en zet drie treffers in Mijn lijst: van S1, van S2 en een TMDB-aanbeveling
    let added = ["\(S1)|m7", "\(S2)|m42", "\(S1)|tmdb-movie-603"]
    let knownA: ListMerge.Stamps = (["\(S1)|old": 10], [:])
    let localA = ListMerge.diff(knownA, current: Set(added + ["\(S1)|old"]), now: 1_000)
    // meteen zichtbaar: S1 uit de bibliotheek, S2 via CrossServer.noteListed (genormaliseerde sleutel), TMDB via DiscoverKnown
    let shownA = MyListID.visible(keys: localA.present.map { ($0.key, $0.value) }, activeSID: S1,
                                  active: ["m7": "Film 7", "old": "Oud"], other: ["\(S2.lowercased())|m42": "Film 42"],
                                  external: ["tmdb-movie-603": "The Matrix"])
    eq(Set(shownA), Set(["Film 7", "Film 42", "The Matrix", "Oud"]), "meteen zichtbaar in Mijn lijst (alle drie)")
    eq(shownA.last, "Oud" as String?, "laatst toegevoegd eerst")
    // sync: de server had alleen het oude item
    let server0: ListMerge.Stamps = (["\(S1)|old": 10], [:])
    let afterSync = ListMerge.merge(local: localA, server: server0)
    for k in added { check(afterSync.present[k] != nil, "na sync nog aanwezig: \(k)") }
    // tweede sync-ronde (de server geeft terug wat A uploadde): niets verdwijnt
    let again = ListMerge.merge(local: ListMerge.diff(afterSync, current: Set(afterSync.present.keys), now: 1_010), server: afterSync)
    eq(Set(again.present.keys), Set(afterSync.present.keys), "volgende ronde: lijst blijft gelijk")
    // apparaat B (zelfde profiel, open server S2, al afgestemd op de oude stand) leest de upload
    let knownB: ListMerge.Stamps = (["\(S1)|old": 10], [:])
    let localB = ListMerge.diff(knownB, current: ["\(S1)|old"], now: 1_020)
    let mergedB = ListMerge.merge(local: localB, server: afterSync)
    for k in added { check(mergedB.present[k] != nil, "tweede apparaat heeft \(k)") }
    let shownB = MyListID.visible(keys: mergedB.present.map { ($0.key, $0.value) }, activeSID: S2,
                                  active: ["m42": "Film 42"], other: ["\(S1.lowercased())|m7": "Film 7", "\(S1.lowercased())|old": "Oud"],
                                  external: ["tmdb-movie-603": "The Matrix"])
    eq(Set(shownB), Set(["Film 7", "Film 42", "The Matrix", "Oud"]), "zichtbaar op het tweede apparaat")
    // nieuw apparaat zonder eerdere afstemming (tijd 0) neemt alles over
    let fresh = ListMerge.merge(local: ListMerge.diff(([:], [:]), current: [], now: 0), server: afterSync)
    for k in added { check(fresh.present[k] != nil, "nieuw apparaat heeft \(k)") }
}

// MARK: build 141: Home — Nieuw op Bingr op de plek van Nieuw toegevoegd

typealias HR = (key: String, visible: Bool)
func rows(_ r: [HR]) -> [HR] { HomeRowOrder.newOnBingrAtRecent(r, key: { $0.key }, visible: { $0.visible }, make: { ($0, $1) }) }
eq(rows([("continue", true), ("mylist", true), ("recent", true), ("upcoming", true), ("streaming", true), ("foryou", true)]).map(\.key),
   ["continue", "mylist", "streaming", "upcoming", "foryou"], "Nieuw op Bingr verhuist naar de plek van Nieuw toegevoegd")
eq(rows([("recent", true), ("streaming", false)]).map(\.visible), [false], "eigen aan/uit van Nieuw op Bingr blijft")
eq(rows([("foryou", true), ("recent", false)]).map(\.key), ["foryou", "streaming"], "zonder streaming: op de plek van recent")
eq(rows([("recent", false)]).map(\.visible), [false], "dan het aan/uit van recent")
eq(rows([("streaming", true), ("foryou", true)]).map(\.key), ["streaming", "foryou"], "zonder recent: ongewijzigd")
eq(rows([("recent", true), ("streaming", true)]).filter { $0.key == "streaming" }.count, 1, "maar één rij Nieuw op Bingr")

// MARK: build 143: startdiagnose

do {
    var r = StartDiag.Record(build: "1.0.1 (143)", os: "tvOS 27.2", started: 1000)
    r.marks = [.init(name: "gestart", t: 0, mb: 80), .init(name: "opslag", t: 0.4, mb: 120), .init(name: "catalogus", t: 6.2, mb: 610)]
    r.peakMB = 640
    let nf = StartDiag.analyze(r)
    eq(nf?.kind, .notFinished as StartDiag.Problem.Kind?, "niet bij klaar: rapport")
    eq(nf?.lastMark, "catalogus" as String?, "laatste mijlpaal")
    check(StartDiag.text(nf!).contains("hoogste 640 MB"), "geheugen in het rapport")
    check(StartDiag.text(nf!).contains("catalogus 6.2s 610MB"), "mijlpaal met tijd en geheugen")
    var ok = r; ok.marks.append(.init(name: "klaar", t: 20)); ok.finished = true
    eq(StartDiag.analyze(ok), nil as StartDiag.Problem?, "klaar zonder crash of hang: geen rapport")
    var hung = ok; hung.hang = 12.5; hung.hangAt = "profiel gekozen"
    eq(StartDiag.analyze(hung)?.kind, .hang as StartDiag.Problem.Kind?, "hoofdthread > 10 s vast: watchdog-vermoeden")
    eq(StartDiag.analyze(hung)?.lastMark, "profiel gekozen" as String?, "mijlpaal van de hang")
    let crashed = StartDiag.analyze(r, crashLog: "signal 05\n0 Bingr 0x1 main + 4\n1 libswiftCore 0x2 x")
    eq(crashed?.kind, .crash as StartDiag.Problem.Kind?, "signaalbestand: crash")
    eq(crashed?.crash, "signal 05" as String?, "type van de crash")
    eq(crashed?.stack.count, 3, "stackregels")
    var ex = r; ex.crash = "NSInvalidArgumentException: mail jan@example.com https://srv.example/get.php?username=a"
    let exText = StartDiag.text(StartDiag.analyze(ex)!)
    check(!exText.contains("jan@example.com") && !exText.contains("username"), "geen e-mail of URL in het rapport")
    check(StartDiag.scrub("/Users/leon/Library/x").hasPrefix("/~"), "geen gebruikersnaam in paden")
    let rt = try! JSONDecoder().decode(StartDiag.Record.self, from: try! JSONEncoder().encode(r))
    eq(rt, r, "record via JSON")
}

// MARK: build 146: pincode als hash (testvectoren uit docs/ACCOUNT.md)

do {
    func b64(_ s: String) -> Data { Data(base64Encoded: s)! }
    let salt1 = b64("AAECAwQFBgcICQoLDA0ODw==")
    eq(salt1, Data((0..<16).map { UInt8($0) }), "salt 1 = 00…0f")
    eq(PinHash.derive(pin: "1234", salt: salt1, iterations: 100_000)?.base64EncodedString(),
       "hp5sg1DFvrCsw5n7qsO2DSIEM4lrJqZHc00NjxWG4fo=" as String?, "vector 1234")
    let salt2 = b64("QmluZ3ItcGluLXRlc3QtMQ==")
    eq(String(data: salt2, encoding: .utf8), "Bingr-pin-test-1" as String?, "salt 2 = ASCII")
    eq(PinHash.derive(pin: "0000", salt: salt2, iterations: 100_000)?.base64EncodedString(),
       "+fGTeA7fJpt28Rrq3DjQxUFemZFqDW4eAb85/ZRYHg8=" as String?, "vector 0000")
    let salt3 = b64("//79/Pv6+fj39vX08/Lx8A==")
    eq(salt3, Data((0..<16).map { UInt8(0xff - $0) }), "salt 3 = ff…f0")
    eq(PinHash.derive(pin: "98765432", salt: salt3, iterations: 100_000)?.base64EncodedString(),
       "ZPbmm6a1FOjvmJWC0XNDHIDHyxK4739iaGZkx4Oid7c=" as String?, "vector 98765432")
    eq(PinHash.derive(pin: "1234", salt: salt1, iterations: 1)?.base64EncodedString(),
       "i/F57D1qcIBBiv5AzlKB8LqqXqCNwubIJuZH8P6K1uI=" as String?, "1 iteratie")
    eq(PinHash.derive(pin: "1234", salt: salt1, iterations: 2)?.base64EncodedString(),
       "oNCs4eO5peWpZXM8MGUdRebd/Uv8TI0RC7CQ7Ngh0N4=" as String?, "2 iteraties")
    let v1 = PinHash(json: ["alg": "pbkdf2-sha256", "iter": 100000, "salt": "AAECAwQFBgcICQoLDA0ODw==",
                            "hash": "hp5sg1DFvrCsw5n7qsO2DSIEM4lrJqZHc00NjxWG4fo="])
    check(v1 != nil, "geldig pinHash-object")
    check(v1?.verify("1234") == true, "1234 klopt")
    check(v1?.verify("1235") == false, "1235 fout")
    check(v1?.verify("01234") == false, "01234 fout (voorloopnul telt)")
    check(v1?.verify("123") == false, "te kort")
    eq(PinHash.make(pin: "1234", salt: salt1), v1, "make met vaste salt = vector")
    let made = PinHash.make(pin: "4321")!
    eq(made.iter, 100_000, "schrijven: 100.000 iteraties")
    eq(made.salt.count, 16, "salt 16 bytes")
    eq(made.hash.count, 32, "hash 32 bytes")
    check(made.verify("4321") && !made.verify("4322"), "nieuwe hash controleren")
    check(PinHash.make(pin: "4321")!.salt != made.salt, "nieuwe salt per pincode")
    eq(PinHash(string: made.string), made, "lokale tekst terug naar de hash")
    eq(PinHash(json: made.json), made, "json terug naar de hash")
    check(PinHash.make(pin: "12a4") == nil && PinHash.make(pin: "123456789") == nil, "ongeldige pincode")
    check(PinHash(json: ["alg": "sha1", "iter": 100000, "salt": made.json["salt"]!, "hash": made.json["hash"]!]) == nil, "onbekend alg")
    check(PinHash(json: ["alg": "pbkdf2-sha256", "iter": 1000, "salt": made.json["salt"]!, "hash": made.json["hash"]!]) == nil, "te weinig iteraties")
    check(PinHash(json: ["alg": "pbkdf2-sha256", "iter": 100000, "salt": made.json["salt"]!, "hash": "AAAA"]) == nil, "hash te kort")
    check(PinHash.matches(stored: made.string, pin: "4321"), "lokaal: hash")
    check(PinHash.matches(stored: "4321", pin: "4321") && !PinHash.matches(stored: "4321", pin: "1234"), "lokaal: oude pincode")
    check(!PinHash.matches(stored: nil, pin: "4321"), "lokaal: geen pincode")
    check(PinHash.isLegacyPlain("0123") && !PinHash.isLegacyPlain(made.string), "oude pincode herkennen")
    check(PinHash.constantTimeEqual(Data([1, 2]), Data([1, 2])) && !PinHash.constantTimeEqual(Data([1, 2]), Data([1, 2, 3])), "vaste-tijdvergelijking")

    // regels voor het lezen van profile.<id>
    func t(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
    eq(PinState.read(["pinHash": v1!.json, "pin": "9999", "pinUpdatedAt": 50], sectionAt: 99, time: t), .hash(v1!, at: 50), "hash wint van pin")
    eq(PinState.read(["pin": "1234", "pinUpdatedAt": 40], sectionAt: 99, time: t), .legacy("1234", at: 40), "oude pin: migreren met dezelfde tijd")
    eq(PinState.read(["pin": "1234", "pinHash": NSNull(), "pinUpdatedAt": 40], sectionAt: 99, time: t), .legacy("1234", at: 40), "pinHash null + pin")
    eq(PinState.read(["pin": NSNull(), "pinHash": NSNull(), "pinUpdatedAt": 70], sectionAt: 99, time: t), .removed(at: 70), "verwijderd")
    eq(PinState.read(["pin": NSNull()], sectionAt: 99, time: t), .removed(at: 0), "pin null zonder tijd = heel oud")
    eq(PinState.read(["prefs": [:]], sectionAt: 99, time: t), .absent, "niets over de pincode")
    eq(PinState.read(["pinHash": ["alg": "argon2", "x": 1]], sectionAt: 99, time: t), .absent, "onbekend formaat wist niets")
}

// MARK: build 146: support, apparaat, diagnose, tv-gids

do {
    eq(SupportLogic.group(status: "new", group: nil), .open, "new = Open")
    eq(SupportLogic.group(status: "pending", group: nil), .inProgress, "pending = In behandeling")
    eq(SupportLogic.group(status: "open", group: nil), .inProgress, "open = In behandeling")
    eq(SupportLogic.group(status: "resolved", group: nil), .closed, "resolved = Gesloten")
    eq(SupportLogic.group(status: "x", group: "closed"), .closed, "group van de server wint")
    eq(SupportLogic.validate(subject: "Hi", message: "lang genoeg bericht", reply: false), "subject_missing" as String?, "onderwerp te kort")
    eq(SupportLogic.validate(subject: "Hallo", message: "kort", reply: false), "message_too_short" as String?, "bericht te kort")
    eq(SupportLogic.validate(subject: nil, message: "ok", reply: true), nil as String?, "reactie mag kort")
    eq(SupportLogic.validate(subject: nil, message: String(repeating: "https://a.nl ", count: 7), reply: true), "too_many_links" as String?, "te veel links")
    let d1 = SupportLogic.deeplink(URL(string: "bingr://support/ticket?n=1042")!)
    check(d1.isSupport && d1.number == 1042, "deeplink ticket")
    let d2 = SupportLogic.deeplink(URL(string: "bingr://support")!)
    check(d2.isSupport && d2.number == nil, "deeplink lijst")
    let d3 = SupportLogic.deeplink(URL(string: "bingr:support/ticket?n=7")!)
    check(d3.isSupport && d3.number == 7, "deeplink zonder //")
    check(!SupportLogic.deeplink(URL(string: "bingr://live?channel=1")!).isSupport, "andere deeplink")
    check(SupportLogic.deeplink(URL(string: "bingr://support/ticket?n=abc")!).number == nil, "ongeldig nummer = lijst")

    eq(DeviceModelName.name("AppleTV14,1"), "Apple TV 4K (3rd generation)", "Apple TV 4K 3e generatie")
    eq(DeviceModelName.name("iPhone17,1"), "iPhone 16 Pro", "iPhone 16 Pro")
    eq(DeviceModelName.name("iPad16,5"), "iPad Pro 13-inch (M4)", "iPad Pro M4")
    eq(DeviceModelName.name("MacBookPro18,3"), "MacBook Pro", "Mac-familie")
    eq(DeviceModelName.name("iPhone99,9"), "iPhone99,9", "onbekend = identifier")

    eq(SupportDiagnostics.milestoneName("profiel gekozen"), "profiel_gekozen" as String?, "mijlpaal met spatie")
    eq(SupportDiagnostics.milestoneName("1abc"), "abc" as String?, "mijlpaal begint met letter")
    eq(SupportDiagnostics.buildNumber("1.0.1 (146)"), 146 as Int?, "build uit de versie")
    var diag = SupportDiagnostics(kind: .app, platform: "tvos", version: "1.0.1", build: 146, engine: "vlc", deviceType: "tv",
                                  model: "Apple TV 4K (3rd generation)", os: "tvOS", osVersion: "26.1", language: "nl-NL")
    diag.milestones = [("gestart", 0, nil), ("profiel gekozen", 1.31, nil), ("gestart", 2, nil), ("servers_loaded", 5.2, true)]
    let j = diag.json
    eq(j["schema"] as? Int, 3 as Int?, "schema 3 (build 148)")
    eq((j["app"] as? [String: Any])?["platform"] as? String, "tvos" as String?, "platform")
    let ms = j["milestones"] as? [[String: Any]] ?? []
    eq(ms.map { $0["code"] as? String ?? "" }, ["started", "profile_picked", "servers_loaded"], "mijlpalen als code, uniek en geldig")
    eq(ms[1]["ms"] as? Int, 1310 as Int?, "ms")
    check(JSONSerialization.isValidJSONObject(j), "geldige JSON")
    let p = StartDiag.Problem(kind: .crash, build: "1.0.1 (145)", os: "tvOS 26.1", at: 0, lastMark: "x", seconds: 1, marks: [],
                              crash: "NSRangeException: index 3 beyond bounds jan@example.com", stack: ["0 Bingr x + 1"])
    let c = SupportDiagnostics.crash(from: p)
    eq(c?["type"] as? String, "NSRangeException" as String?, "crash-type")
    check(!(c?["reason"] as? String ?? "").contains("@"), "geen e-mail in de crash")
    eq(c?["build"] as? Int, 145 as Int?, "crash-build")

    let now = Date(timeIntervalSince1970: 1_000_000)
    check(GuideExpiry.isExpired(latestEnd: now.addingTimeInterval(600), now: now), "gids loopt over 10 min leeg: verlopen")
    check(!GuideExpiry.isExpired(latestEnd: now.addingTimeInterval(6 * 3600), now: now), "gids voor 6 uur: niet verlopen")
    check(!GuideExpiry.isExpired(latestEnd: nil, now: now), "geen gids: geen melding")
}

// MARK: build 147: starttijden, vorige start, ophalen, opslag en de hoofdthread (10k titels onder een tijdsgrens)

do {
    func ms(_ t0: Date) -> Double { Date().timeIntervalSince(t0) * 1000 }
    // eerlijke starttijden: wachten op de gebruiker (profielkeuze → profiel gekozen, pincodescherm → pincode goed)
    let marks: [StartDiag.Mark] = [.init(name: "gestart", t: 0), .init(name: "account", t: 0.2), .init(name: "profielkeuze", t: 4.1),
                                   .init(name: "profiel gekozen", t: 6.8), .init(name: "pincodescherm", t: 6.9),
                                   .init(name: "pincode goed", t: 10.9), .init(name: "klaar", t: 14.4)]
    let sp = StartTiming.split(marks, end: 14.4)
    eq(sp.userWaitMs, 6700, "wachten op de gebruiker: 2,7 s profielkeuze + 4,0 s pincode")
    eq(sp.appMs, 7700, "app-tijd = totaal min wachten")
    eq(StartTiming.split(Array(marks.prefix(5)), end: 8).userWaitMs, 3800, "pincodescherm zonder einde loopt tot het eind")
    eq(StartTiming.summary(appMs: 3000, hang: 0, crashed: false), .good, "goed")
    eq(StartTiming.summary(appMs: 7700, hang: nil, crashed: false), .slow, "app-tijd boven 5 s = traag")
    eq(StartTiming.summary(appMs: 1000, hang: 2.5, crashed: false), .slow, "hang boven 2 s = traag")
    eq(StartTiming.summary(appMs: 1000, hang: 80.1, crashed: false), .hung, "hang boven 10 s = vastgelopen")
    eq(StartTiming.summary(appMs: 1000, hang: nil, crashed: true), .hung, "crash = vastgelopen")
    // vorige start
    check(StartPrevious.waitingOnUser(Array(marks.prefix(5))), "op het pincodescherm: wachten op de gebruiker")
    check(!StartPrevious.waitingOnUser(marks), "pincode goed: niet meer wachten")
    eq(StartPrevious.problem(crashed: false, hang: nil, finished: false, waitingOnUser: true), .none, "niet klaar maar wachtend: geen probleem")
    eq(StartPrevious.problem(crashed: false, hang: nil, finished: false, waitingOnUser: false), .notFinished, "niet klaar")
    eq(StartPrevious.problem(crashed: false, hang: 80.1, finished: true, waitingOnUser: false), .hang, "hang")
    eq(StartPrevious.problem(crashed: true, hang: 80.1, finished: true, waitingOnUser: false), .crash, "crash gaat voor")
    var rec = StartDiag.Record(build: "1.0.1 (147)", os: "iOS 27.2", started: 0)
    rec.marks = Array(marks.prefix(5))
    check(StartDiag.analyze(rec) == nil, "op het pincodescherm gestopt: geen rapport (wachten op de gebruiker)")
    rec.hang = 12; rec.hangTask = "sync toepassen"; rec.hangFg = true; rec.hangStack = ["0 Bingr +0x10", "1 Bingr /Users/jan/x.swift"]
    let hp = StartDiag.analyze(rec)
    eq(hp?.kind, StartDiag.Problem.Kind.hang as StartDiag.Problem.Kind?, "hang boven 10 s: rapport")
    eq(hp?.task, "sync toepassen" as String?, "taak in het rapport")
    check(!(hp?.stack.joined() ?? "").contains("/Users/jan"), "geen gebruikersmap in de stack")
    check(StartDiag.text(hp!).contains("Taak: sync toepassen"), "taak in de tekst")
    // oude records (build 146) blijven leesbaar
    let old = #"{"build":"1.0.1 (146)","os":"iOS 27.2","started":1,"marks":[],"finished":true,"stack":[]}"#
    check((try? JSONDecoder().decode(StartDiag.Record.self, from: Data(old.utf8))) != nil, "record van build 146 leesbaar")

    // taak/fase op de hoofdthread
    let a = MainTasks.shared.begin("catalogus filteren")
    let b = MainTasks.shared.begin("sync toepassen")
    eq(MainTasks.shared.current, "sync toepassen, catalogus filteren" as String?, "laatste taak eerst")
    MainTasks.shared.end(b); MainTasks.shared.end(a)
    eq(MainTasks.shared.current, nil as String?, "geen taak meer")
    eq(MainTasks.shared.run("x") { 7 }, 7, "run geeft de uitkomst")

    // ophalen per soort
    eq(FetchStatus.status(delivered: 10259, visible: 10259), .ok, "geleverd")
    eq(FetchStatus.status(delivered: 0, visible: 0), .empty, "provider leverde niets")
    eq(FetchStatus.status(delivered: nil, visible: nil), .failed, "mislukt")
    eq(FetchStatus.status(delivered: 120, visible: 0), .hidden, "alles verborgen")
    eq(FetchStatus.code(URLError(.timedOut)), "timeout", "foutcode time-out")
    let rows = FetchStatus.rows(servers: [[.init(kind: .live, delivered: 1056, error: nil, at: 0),
                                           .init(kind: .movie, delivered: 10259, error: nil, at: 0),
                                           .init(kind: .series, delivered: nil, error: "timeout", at: 0)]],
                                visible: [[.live: 1056, .movie: 0, .series: 0]])
    eq(rows.count, 3, "drie soorten")
    eq(rows[0]["server"] as? String, "s1" as String?, "server geanonimiseerd")
    eq(rows[1]["status"] as? String, "hidden" as String?, "films verborgen")
    eq(rows[2]["status"] as? String, "failed" as String?, "series mislukt")
    eq(rows[2]["error"] as? String, "timeout" as String?, "foutcode mee")
    check(JSONSerialization.isValidJSONObject(rows), "fetch is geldige JSON")

    // opslag telt op tot het totaal
    let st = StorageBreakdown.make(appBytes: 156 << 20, catalogBytes: 40 << 20, downloadBytes: 10 << 20, freeBytes: 2000 << 20)
    eq(st.cacheMB + st.catalogMB + st.downloadsMB, st.totalMB, "cache + catalogus + downloads = totaal")
    eq(st.totalMB, 156, "totaal")
    eq(st.freeMB, 2000 as Int?, "vrij")
    let st2 = StorageBreakdown.make(appBytes: 1 << 20, catalogBytes: 5 << 20, downloadBytes: 0, freeBytes: nil)
    eq(st2.totalMB, 5, "totaal nooit kleiner dan de delen")

    eq(StackFormat.line(3, image: "/private/var/containers/Bundle/Application/X/Bingr.app/Bingr", symbol: nil, offset: 0, imageOffset: 0x1a2b),
       "3 Bingr +0x1a2b", "stackregel zonder symbool: alleen de naam van het bestand")
    eq(StackFormat.line(0, image: "SwiftUI", symbol: "body.getter", offset: 12, imageOffset: 0), "0 SwiftUI body.getter + 12", "stackregel met symbool")

    // 10k films / 1k zenders: wat er nu nog op de hoofdthread draait, ruim onder 250 ms
    let pid = UUID().uuidString
    let movieIDs = (0..<10_000).map { "xv\($0)" }
    var myList = Set<String>()
    for i in stride(from: 0, to: 10_000, by: 20) { myList.insert(pid + "|xv\(i)") }        // 500 in Mijn lijst
    for i in 0..<200 { myList.insert(pid.lowercased() + "|xs\(i)") }                      // web: kleine letters
    var t0 = Date()
    var hits = 0
    for id in movieIDs where ListKeys.contains(myList, playlist: pid, item: id) { hits += 1 }
    for i in 0..<1_000 where ListKeys.contains(myList, playlist: pid, item: "x\(i)") { hits += 1 }
    let tKeys = ms(t0)
    eq(hits, 500, "Mijn lijst: 500 treffers")
    check(ListKeys.contains(myList, playlist: pid, item: "xs5"), "sleutel met kleine letters")
    check(tKeys < 250, "10k films + 1k zenders langs Mijn lijst: \(Int(tKeys)) ms (max. 250)")

    t0 = Date()
    var known: [String: Double] = [:]
    FirstSeen.update(&known, ids: movieIDs.map { "m|" + $0 }, now: 1, seeded: false)
    let more = (0..<10_100).map { "m|xv\($0)" }
    check(FirstSeen.update(&known, ids: more, now: 2, seeded: true), "100 nieuwe titels")
    let items = more.map { (id: $0, provider: Double?.none) }
    let newest = FirstSeen.newest(items, firstSeen: known, limit: 120)
    let tSeen = ms(t0)
    eq(newest.count, 100, "nieuw op Bingr: alleen de nieuwe")
    check(tSeen < 250, "eerste keer gezien + nieuwste met 10k titels: \(Int(tSeen)) ms (max. 250)")

    t0 = Date()
    var origins = 0
    for k in myList where MyListID.origin(of: k, activeSID: pid) == .active { origins += 1 }
    let tOrigin = ms(t0)
    eq(origins, 700, "herkomst: open server")
    check(tOrigin < 250, "herkomst van Mijn lijst: \(Int(tOrigin)) ms (max. 250)")
}

// MARK: build 148: codes, schema 3, bijwerken per server, geleverd/zichtbaar, haperingen, grote catalogus in stukken

func footprintMB148() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
}

/// Hoogste geheugengebruik tijdens `work` (elke 2 ms gemeten op een eigen thread), boven het beginniveau
final class Peak148: @unchecked Sendable {
    let lock = NSLock()
    var peak: Double
    var running = true
    init(_ p: Double) { peak = p }
}

func peakDuring148(_ work: () -> Void) -> Double {
    let base = footprintMB148()
    let box = Peak148(base)
    let t = Thread {
        while true {
            let v = footprintMB148()
            box.lock.lock(); box.peak = max(box.peak, v); let go = box.running; box.lock.unlock()
            if !go { break }
            usleep(2000)
        }
    }
    t.start()
    work()
    box.lock.lock(); box.running = false; box.lock.unlock()
    usleep(10_000)
    box.lock.lock(); defer { box.lock.unlock() }
    return max(0, max(box.peak, footprintMB148()) - base)
}

do {
    // codes
    eq(DiagCode.code("profiel gekozen"), "profile_picked" as String?, "oude naam → code")
    eq(DiagCode.code("klaar"), "ready" as String?, "klaar → ready")
    eq(DiagCode.code("ready"), "ready" as String?, "code blijft")
    eq(DiagCode.code("gefilterde catalogus tonen"), "apply" as String?, "taak → apply")
    eq(DiagCode.code("servers_loaded"), "servers_loaded" as String?, "oude snake-naam blijft")
    eq(DiagCode.code("1 x"), nil as String?, "ongeldig")
    eq(DiagCode.task("catalog_filter, sync_apply"), "catalog_filter" as String?, "laatste taak eerst")
    check(DiagCode.fixed.allSatisfy(DiagCode.isValid) && DiagCode.isValid(DiagCode.playbackStall), "alle codes geldig")
    eq(DiagCode.fixed.count, 26, "vaste lijst")
    eq(AppLang.code("nl"), "nl", "taal nl"); eq(AppLang.code("zh-Hans"), "zh-Hans", "taal zh-Hans"); eq(AppLang.code("NL!"), "en", "ongeldige taal")
    let old: [StartDiag.Mark] = [.init(name: "gestart", t: 0), .init(name: "profielkeuze", t: 1), .init(name: "profile_picked", t: 3), .init(name: "ready", t: 5)]
    eq(StartTiming.split(old, end: 5).userWaitMs, 2000, "wachten: oude naam en code door elkaar")
    eq(StartDiag.finalMark, "ready", "klaar = ready")

    // JSON in stukken
    let j1 = Data(#" [ {"a":"x,]}","b":[1,2,{"c":"\"]"}]} , 5, "s" , null ] "#.utf8)
    eq(JSONChunks.elementRanges(j1)?.count, 4 as Int?, "lijst met lastige strings")
    let j2 = Data(#"{"2":{"n":2},"0":{"n":0},"1":{"n":1}}"#.utf8)
    struct N: Decodable { let n: Int }
    var got: [Int] = []
    JSONChunks.decode(N.self, from: j2, chunk: 2) { got += $0.map(\.n) }
    eq(got, [0, 1, 2], "genummerd object op volgorde")
    eq(JSONChunks.elementRanges(Data("false".utf8)), nil as [Range<Int>]?, "false = geen lijst")
    eq(JSONChunks.elementRanges(Data("[]".utf8))?.count, 0 as Int?, "lege lijst")
    var lossy: [Int] = []
    let st = JSONChunks.decode(N.self, from: Data(#"[{"n":1},{"x":1},{"n":3}]"#.utf8), chunk: 2) { lossy += $0.map(\.n) }
    eq(lossy, [1, 3], "kapot item overgeslagen"); eq(st?.elements, 3 as Int?, "elementen geteld")

    // bijwerken per server
    var u = UpdatePhases.Update(server: "A", at: 0)
    UpdatePhases.add(&u, code: "parse", ms: 20, memMB: 300)
    UpdatePhases.add(&u, code: "fetch", ms: 10, memMB: 200)
    UpdatePhases.add(&u, code: "fetch", ms: 5, memMB: 250)
    UpdatePhases.add(&u, code: "onbekend", ms: 5, memMB: 999)
    eq(u.phases.map(\.code), ["fetch", "parse"], "fasen op volgorde"); eq(u.phases[0].ms, 15, "fase opgeteld"); eq(u.peakMB, 300 as Int?, "piek")
    var list: [UpdatePhases.Update] = []
    for i in 0..<7 { var x = u; x.server = i % 2 == 0 ? "A" : "Z"; x.at = Double(i); UpdatePhases.push(&list, x) }
    eq(list.count, 5, "max. 5 bewaard"); eq(list.first?.at, 6 as Double?, "nieuwste eerst")
    let rows = UpdatePhases.rows(list, servers: ["B", "A"], iso: { "\($0.timeIntervalSince1970)" })
    eq(rows.count, 3, "onbekende server valt weg"); eq(rows.first?["server"] as? String, "s2" as String?, "server geanonimiseerd")
    check(JSONSerialization.isValidJSONObject(rows), "updates geldige JSON")

    // geleverd en zichtbaar
    eq(HiddenCounts.make(delivered: 36593, visible: 10286, categories: 26307, kids: 0, duplicates: 0),
       HiddenCounts.Counts(categories: 26307, kids: 0, duplicates: 0, other: 0), "films: verborgen door categorieën")
    eq(HiddenCounts.make(delivered: 100, visible: 40, categories: 30, kids: 50, duplicates: 5),
       HiddenCounts.Counts(categories: 30, kids: 30, duplicates: 0, other: 0), "nooit meer dan het verschil")
    eq(HiddenCounts.make(delivered: 100, visible: 40, categories: 10, kids: 0, duplicates: 5).other, 45, "rest = overig")

    // haperingen
    var tr = StallTracker()
    eq(tr.tick(.buffering, now: 0), nil as StallTracker.Stall?, "opstarten telt niet")
    _ = tr.tick(.playing, now: 1)
    _ = tr.tick(.playing, now: 5.5)
    _ = tr.tick(.buffering, now: 6)
    eq(tr.tick(.playing, now: 7.2), StallTracker.Stall(at: 5, ms: 1200), "hapering na 5 s, 1,2 s lang")
    eq(tr.tick(.playing, now: 8), nil as StallTracker.Stall?, "geen tweede melding")

    let lh = LongestHang.json(seconds: 5.5, task: "gefilterde catalogus tonen", milestone: "klaar", foreground: true, stack: ["0 Bingr x"])
    eq(lh["ms"] as? Int, 5500 as Int?, "hang ms"); eq(lh["task"] as? String, "apply" as String?, "hang taak als code")
    eq(lh["milestone"] as? String, "ready" as String?, "hang mijlpaal als code")

    // grote catalogus (37k films, 12k zenders, 9k series) in stukken inlezen: tijd per stap en geheugen
    struct Vod148: Decodable {
        let stream_id: Int; let name: String?; let stream_icon: String?; let category_id: String?; let added: String?
        let container_extension: String?; let rating: Double?
    }
    struct Light148 { let id: String; let title: String; let group: String; let poster: URL? }
    func makeJSON(_ n: Int, kind: String) -> Data {
        var out = Data("[".utf8)
        out.reserveCapacity(n * 420)
        for i in 0..<n {
            if i > 0 { out.append(0x2C) }
            out.append(contentsOf: Array(#"{"num":\#(i),"name":"NL | \#(kind) titel nummer \#(i) (20\#(10 + i % 15))","stream_type":"\#(kind)","stream_id":\#(i),"stream_icon":"https://img.example.org/p/\#(i % 9000).jpg","rating":"\#(i % 10).5","rating_5based":3.2,"added":"17\#(i % 100)00000","is_adult":"0","category_id":"\#(i % 600)","container_extension":"mkv","custom_sid":"","direct_source":"","plot":"Een korte beschrijving van titel \#(i), met \"aanhalingstekens\" en een [haak]."}"#.utf8))
        }
        out.append(0x5D)
        return out
    }
    struct Flexy148: Decodable {
        let stream_id: Int; let name: String?; let stream_icon: String?; let category_id: String?
        enum K: String, CodingKey { case stream_id, name, stream_icon, category_id }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: K.self)
            stream_id = try c.decode(Int.self, forKey: .stream_id)
            name = try? c.decode(String.self, forKey: .name); stream_icon = try? c.decode(String.self, forKey: .stream_icon)
            category_id = try? c.decode(String.self, forKey: .category_id)
        }
    }
    _ = Vod148.self
    let sets: [(String, Int)] = [("movie", 37_000), ("live", 12_000), ("series", 9_000)]
    var datas: [Data] = sets.map { makeJSON($0.1, kind: $0.0) }
    print("build 148: testlijsten \(datas.map { $0.count / 1_048_576 }) MB")
    var groups: [String: String] = [:]
    for g in 0..<600 { groups["\(g)"] = "Categorie \(g)" }
    var chunkedTotal = 0.0, worst = 0.0
    var counts: [Int] = []
    let chunkedPeak = peakDuring148 {
        for (k, d) in datas.enumerated() {
            let t0 = Date()
            var light: [Light148] = []
            light.reserveCapacity(sets[k].1)
            let st = JSONChunks.decode(Flexy148.self, from: d, chunk: 1500) { items in
                for v in items {
                    light.append(Light148(id: "xv\(v.stream_id)", title: v.name ?? "", group: groups[v.category_id ?? ""] ?? "Overig",
                                          poster: v.stream_icon.flatMap(URL.init(string:))))
                }
            }
            let ms = Date().timeIntervalSince(t0) * 1000
            chunkedTotal += ms
            worst = max(worst, st?.maxChunkMs ?? 0)
            counts.append(light.count)
            print("build 148: \(sets[k].0) \(sets[k].1): \(Int(ms)) ms in \(st?.chunks ?? 0) stappen, langste stap \(Int(st?.maxChunkMs ?? 0)) ms")
        }
    }
    eq(counts, [37_000, 12_000, 9_000], "37k films, 12k zenders, 9k series in stukken ingelezen")
    if worst > 250 { print("WAARSCHUWING build 148: langste stap \(Int(worst)) ms (doel max. 250 ms; gedeelde CI-runner)") }
    var wholeCounts: [Int] = []
    let wholePeak = peakDuring148 {
        for d in datas {
            let all = (try? JSONDecoder().decode([Flexy148].self, from: d)) ?? []
            wholeCounts.append(all.map { Light148(id: "xv\($0.stream_id)", title: $0.name ?? "", group: groups[$0.category_id ?? ""] ?? "Overig",
                                                    poster: $0.stream_icon.flatMap(URL.init(string:))) }.count)
        }
    }
    eq(wholeCounts, counts, "zelfde uitkomst als in één keer")
    print("build 148: geheugen tijdens inlezen: in één keer +\(Int(wholePeak)) MB, in stukken +\(Int(chunkedPeak)) MB; totaal in stukken \(Int(chunkedTotal)) ms")
    datas = []
}

// MARK: build 149: snelle ISO-8601-parser en -opmaker (geen DateFormatter per item)

do {
    let ref = ISO8601DateFormatter(); ref.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let refPlain = ISO8601DateFormatter(); refPlain.formatOptions = [.withInternetDateTime]
    func near(_ a: Double?, _ b: Double?, _ what: String, line: Int = #line) {
        guard let a, let b else { check(a == nil && b == nil, "\(what): verwacht \(String(describing: b)), kreeg \(String(describing: a))", line: line); return }
        check(abs(a - b) < 0.0005, "\(what): verwacht \(b), kreeg \(a)", line: line)
    }
    let cases = ["2026-10-25T09:09:14.123Z", "2026-10-25T09:09:14Z", "2026-10-25T11:09:14+02:00", "1999-12-31T23:59:59.999Z",
                 "2024-02-29T00:00:00.000-05:30", "1970-01-01T00:00:00Z", "2038-01-19T03:14:08.5Z", "1969-07-20T20:17:40Z"]
    for c in cases {
        near(FastISO.seconds(c), (ref.date(from: c) ?? refPlain.date(from: c))?.timeIntervalSince1970, "iso \(c)")
    }
    // Postgres-vormen
    near(FastISO.seconds("2026-10-12T10:15:30.123456+00:00"), 1_791_800_130.123456, "postgres met microseconden")
    near(FastISO.seconds("2026-10-12 10:15:30+00"), 1_791_800_130, "postgres met spatie en +00")
    near(FastISO.seconds("2026-10-12T10:15:30.1234567Z"), 1_791_800_130.1234567, "jellyfin 7 decimalen")
    near(FastISO.seconds("2026-10-12T10:15:30", defaultUTC: true), 1_791_800_130, "zonder zone als UTC")
    near(FastISO.seconds("2026-10-12T12:15:30+0200"), 1_791_800_130, "zone zonder dubbele punt")
    near(FastISO.seconds("2026-10-12T10:15Z"), 1_791_800_100, "zonder seconden")
    // ongeldig
    for bad in ["", "2026-10-12", "2026-10-12T10:15:30", "2026-13-01T00:00:00Z", "2026-02-30T00:00:00Z", "2025-02-29T00:00:00Z",
                "2026-10-12T24:00:00Z", "2026-10-12T10:15:30.Z", "2026-10-12T10:15:30Zx", "abcd-10-12T10:15:30Z", "1791022530"] {
        check(FastISO.seconds(bad) == nil, "ongeldig geweigerd: '\(bad)'")
    }
    // schrijven = ISO8601DateFormatter met fracties, en heen en terug stabiel
    var rng = SystemRandomNumberGenerator()
    var mismatch = 0, unstable = 0
    for _ in 0..<5000 {
        let t = Double(Int.random(in: -2_000_000_000...4_000_000_000, using: &rng)) + Double(Int.random(in: 0...999, using: &rng)) / 1000
        let s = FastISO.string(t)
        let r = ref.string(from: Date(timeIntervalSince1970: t))
        // zelfde seconde; de milliseconden mogen 1 verschillen (afronden of afkappen bij ISO8601DateFormatter)
        if s.prefix(19) != r.prefix(19) || s.count != r.count || abs((FastISO.seconds(s) ?? 0) - (FastISO.seconds(r) ?? 99)) > 0.0011 {
            mismatch += 1; if mismatch <= 3 { print("verschil: \(s) / \(r)") }
        }
        if let back = FastISO.seconds(s), FastISO.string(back) == s, abs(back - t) < 0.0005 {} else { unstable += 1 }
    }
    eq(mismatch, 0, "opmaak gelijk aan ISO8601DateFormatter (5000 willekeurige tijden)")
    eq(unstable, 0, "heen en terug stabiel")
    eq(FastISO.string(0), "1970-01-01T00:00:00.000Z", "nulpunt")
    eq(FastISO.string(1_791_800_130.5, fraction: false), "2026-10-12T10:15:30Z", "zonder fractie")
    eq(CatalogTime.parse("2026-10-12T10:15:30.000Z"), 1_791_800_130, "CatalogTime via de snelle parser")
    eq(CatalogTime.iso(1_791_800_130), "2026-10-12T10:15:30.000Z", "CatalogTime.iso via de snelle opmaker")
    // alleen datum, in de eigen tijdzone (zoals DateFormatter "yyyy-MM-dd")
    let dayRef = DateFormatter(); dayRef.locale = Locale(identifier: "en_US_POSIX"); dayRef.dateFormat = "yyyy-MM-dd"
    for tz in ["Europe/Amsterdam", "America/New_York", "Asia/Tokyo", "UTC"] {
        let zone = TimeZone(identifier: tz)!
        dayRef.timeZone = zone
        for d in ["2026-10-25", "2026-03-29", "2024-02-29", "2000-01-01"] {
            eq(FastISO.day(d + "T12:00:00Z", timeZone: zone), dayRef.date(from: d), "dag \(d) in \(tz)")
        }
    }
    check(FastISO.day("2026-02-30") == nil && FastISO.day("2026-10") == nil, "ongeldige dag geweigerd")
    // XMLTV
    let x = DateFormatter(); x.locale = Locale(identifier: "en_US_POSIX"); x.dateFormat = "yyyyMMddHHmmss Z"
    for c in ["20261025120000 +0100", "20261025120000 -0530", "20260101000000 +0000"] {
        eq(FastISO.xmltv(c), x.date(from: c), "xmltv \(c)")
    }
    eq(FastISO.xmltv("20261025120000")?.timeIntervalSince1970, 1_792_929_600, "xmltv zonder zone = UTC")
    eq(FastISO.xmltv(" 20261025120000 +0100 ")?.timeIntervalSince1970, 1_792_926_000, "xmltv met spaties")
    check(FastISO.xmltv("2026102512") == nil && FastISO.xmltv("x") == nil, "xmltv te kort geweigerd")
    eq(SharedFormatters.posix("yyyy-MM-dd") === SharedFormatters.posix("yyyy-MM-dd"), true, "gedeelde opmaker per formaat")

    // snelheid: 100.000 tijdstempels (sync van een groot account)
    let stamps = (0..<100_000).map { FastISO.string(1_700_000_000 + Double($0) * 37.123) }
    var t0 = Date()
    var sum = 0.0
    for s in stamps { sum += FastISO.seconds(s) ?? 0 }
    let fastMs = Date().timeIntervalSince(t0) * 1000
    t0 = Date()
    for s in stamps.prefix(5_000) {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        sum += f.date(from: s)?.timeIntervalSince1970 ?? 0
    }
    let oldMs = Date().timeIntervalSince(t0) * 1000 * 20
    t0 = Date()
    for i in 0..<100_000 { sum += Double(FastISO.string(Double(i) * 11.5).utf8.count) }
    let writeMs = Date().timeIntervalSince(t0) * 1000
    check(sum > 0, "som")
    print("build 149: 100k tijdstempels lezen \(Int(fastMs)) ms (oud, opmaker per item, geschat \(Int(oldMs)) ms); 100k schrijven \(Int(writeMs)) ms")
    check(fastMs < 1000, "100k tijdstempels lezen binnen 1 s (was \(Int(fastMs)) ms)")
}

// MARK: build 149: Ontdek categorieën (naam opschonen, streamingdienst herkennen)

eq(CategoryName.clean("NL | Netflix"), "Netflix", "NL | weg")
eq(CategoryName.clean("|EN| Disney+"), "Disney+", "|EN| weg")
eq(CategoryName.clean("[NL] HBO Max"), "HBO Max", "[NL] weg")
eq(CategoryName.clean("4K - Prime Video"), "Prime Video", "4K - weg")
eq(CategoryName.clean("NL | 4K - Netflix"), "Netflix", "twee voorvoegsels")
eq(CategoryName.clean("VOD: SkyShowtime"), "SkyShowtime", "VOD: weg")
eq(CategoryName.clean("Videoland 4K"), "Videoland", "4K achteraan weg")
eq(CategoryName.clean("NL: Sci-Fi"), "Sci-Fi", "streepje in de naam blijft")
eq(CategoryName.clean("Actie & Avontuur"), "Actie & Avontuur", "gewone naam blijft")
eq(CategoryName.clean("NL"), "NL", "alleen een label blijft staan")
let providers = ["Netflix": "/n.jpg", "Disney Plus": "/d.jpg", "HBO Max": "/h.jpg", "Amazon Prime Video": "/p.jpg",
                 "SkyShowtime": "/s.jpg", "Viaplay": "/v.jpg", "Videoland": "/vl.jpg", "Apple TV+": "/a.jpg"]
eq(ProviderMatch.match("NL | Netflix", providers: providers), "Netflix" as String?, "Netflix")
eq(ProviderMatch.match("Disney+", providers: providers), "Disney Plus" as String?, "Disney+ via de alias")
eq(ProviderMatch.match("NL | HBO", providers: providers), "HBO Max" as String?, "HBO via de alias")
eq(ProviderMatch.match("4K - Prime Video", providers: providers), "Amazon Prime Video" as String?, "Prime Video")
eq(ProviderMatch.match("Sky Showtime", providers: providers), "SkyShowtime" as String?, "Sky Showtime met spatie")
eq(ProviderMatch.match("Viaplay Series", providers: providers), "Viaplay" as String?, "begint met de dienst")
eq(ProviderMatch.match("VOD | Videoland", providers: providers), "Videoland" as String?, "Videoland")
eq(ProviderMatch.match("Apple TV+", providers: providers), "Apple TV+" as String?, "Apple TV+")
eq(ProviderMatch.match("Actie", providers: providers), nil as String?, "geen dienst")
eq(ProviderMatch.match("Netflix", providers: [:]), nil as String?, "zonder lijst (geen netwerk) geen logo")
check(ProviderMatch.paletteIndex("Netflix", count: 8) == ProviderMatch.paletteIndex("Netflix", count: 8), "vaste kleur op naam")

// MARK: build 149: bewaren in stukken (zelfde JSON, zonder volledige kopie in het geheugen)

struct Item149: Codable, Equatable { let id: String; let title: String; let group: String; let poster: URL?; let rating: Double?; let added: Date? }
struct Lib149: Codable, Equatable { var channels: [Item149] = []; var movies: [Item149] = []; var series: [Item149] = []; var epg: [String: [Item149]] = [:] }
func makeItems149(_ n: Int, _ p: String) -> [Item149] {
    var out: [Item149] = []
    out.reserveCapacity(n)
    for i in 0..<n {
        let poster: URL? = i % 3 == 0 ? nil : URL(string: "http://example.com/p/" + String(i) + ".jpg")
        let rating: Double? = i % 5 == 0 ? nil : Double(i % 100) / 10
        let added = Date(timeIntervalSince1970: 1_700_000_000 + Double(i))
        out.append(Item149(id: p + String(i), title: "Titel \"" + String(i) + "\" é ✓", group: "Groep " + String(i % 300),
                           poster: poster, rating: rating, added: added))
    }
    return out
}
do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("selftest149-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    // klein: zelfde uitkomst, ook lege lijsten en een bestaand bestand overschrijven
    var small = Lib149(channels: makeItems149(5, "c"), movies: [], series: makeItems149(4501, "s"))
    small.epg = ["a": makeItems149(3, "e"), "b": [], "c\"x": makeItems149(1, "q")]
    let f = dir.appendingPathComponent("lib.json")
    try? Data("oud".utf8).write(to: f)
    func write(_ l: Lib149, _ url: URL, chunk: Int = 2000) throws {
        let w = try ChunkedJSONWriter(url: url, chunk: chunk)
        try w.array("channels", l.channels); try w.array("movies", l.movies); try w.array("series", l.series)
        try w.dictionary("epg", l.epg); try w.finish()
    }
    do {
        try write(small, f, chunk: 1000)
        let back = try JSONDecoder().decode(Lib149.self, from: Data(contentsOf: f))
        eq(back, small, "in stukken geschreven = origineel na inlezen")
        let viaWhole = try JSONDecoder().decode(Lib149.self, from: JSONEncoder().encode(small))
        eq(back, viaWhole, "zelfde als JSONEncoder in één keer")
        let left = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        eq(left, ["lib.json"], "geen tijdelijke bestanden over")
    } catch { check(false, "schrijven in stukken: \(error)") }

    // groot: 123k films, 30k series, 12k zenders (zoals server 2): geheugen bij bewaren, vóór en na
    var big = Lib149(channels: makeItems149(12_000, "c"), movies: makeItems149(123_000, "m"), series: makeItems149(30_000, "s"))
    let f2 = dir.appendingPathComponent("big.json")
    var t0 = Date()
    let wholePeak = peakDuring148 { if let d = try? JSONEncoder().encode(big) { try? d.write(to: f2, options: .atomic) } }
    let wholeMs = Date().timeIntervalSince(t0) * 1000
    let wholeSize = (try? FileManager.default.attributesOfItem(atPath: f2.path)[.size] as? Int) ?? 0
    t0 = Date()
    let chunkPeak = peakDuring148 { try? write(big, f2) }
    let chunkMs = Date().timeIntervalSince(t0) * 1000
    let chunkSize = (try? FileManager.default.attributesOfItem(atPath: f2.path)[.size] as? Int) ?? 0
    eq(chunkSize, wholeSize, "zelfde bestandsgrootte")
    let back = try? JSONDecoder().decode(Lib149.self, from: Data(contentsOf: f2))
    eq(back?.movies.count, 123_000, "grote lijst terug ingelezen")
    print("build 149: bewaren 123k/30k/12k (\(wholeSize / 1_048_576) MB): in één keer +\(Int(wholePeak)) MB in \(Int(wholeMs)) ms, in stukken +\(Int(chunkPeak)) MB in \(Int(chunkMs)) ms")
    check(chunkPeak <= wholePeak + 5, "in stukken niet meer geheugen dan in één keer")
    big = Lib149()
}

// MARK: build 149: native strings bij het normaliseren

do {
    var titles: [String] = []
    for i in 0..<120_000 { titles.append("NL | Amélie de " + String(i % 977) + " Película (20" + String(i % 25 + 10) + ") [4K]") }
    var t0 = Date()
    var n1 = 0
    for t in titles { n1 += t.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }.count }
    let bridgedMs = Date().timeIntervalSince(t0) * 1000
    t0 = Date()
    var n2 = 0
    for t in titles { n2 += t.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).nativeUTF8.filter { $0.isLetter || $0.isNumber }.count }
    let nativeMs = Date().timeIntervalSince(t0) * 1000
    eq(n2, n1, "zelfde uitkomst met native strings")
    t0 = Date()
    var n3 = 0
    for t in titles.prefix(30_000) { n3 += CatalogNorm.title(t).norm.count }
    let normMs = Date().timeIntervalSince(t0) * 1000 * 4
    check(n3 > 0, "titels genormaliseerd")
    print("build 149: 120k titels vouwen+filteren: overbrugd \(Int(bridgedMs)) ms, native \(Int(nativeMs)) ms; CatalogNorm.title 120k (geschat) \(Int(normMs)) ms")
}

// MARK: build 149: zoeken op woorden (accenten, volgorde, voorvoegsels, deelwoorden, typefout)

do {
    func sc(_ q: String, _ title: String, year: Int? = nil) -> Int? {
        let n = SearchMatch.normalize(title)
        return SearchMatch.score(SearchMatch.query(q), text: n.text, year: n.year ?? year)
    }
    eq(SearchMatch.normalize("NL | Amélie (2001)").text, "amelie", "voorvoegsel, accent en jaar weg")
    eq(SearchMatch.normalize("NL | Amélie (2001)").year, 2001, "jaar apart")
    eq(SearchMatch.normalize("Fast & Furious").text, "fast furious", "& telt niet mee")
    eq(SearchMatch.normalize("Fast and Furious").text, "fast furious", "and telt niet mee")
    eq(SearchMatch.normalize("Ex-Machina").text, "ex machina", "Ex- is geen label")
    eq(SearchMatch.normalize("(500) Days of Summer").text, "500 days of summer", "(500) blijft")
    eq(SearchMatch.normalize("[NL] Schindler's List 4K").text, "schindlers list", "[NL], apostrof en 4K")
    eq(sc("amelie", "NL | Amélie (2001)"), 1000, "zonder accent = exacte titel")
    eq(sc("AMÉLIE", "Amelie"), 1000, "hoofdletters en accent in de zoekterm")
    eq(sc("furious fast", "Fast & Furious"), 600, "woordvolgorde maakt niet uit")
    eq(sc("fast and furious", "Fast & Furious"), 1000, "and/& gelijk")
    eq(sc("batman", "[NL] The Batman"), 600, "woordbegin")
    eq(sc("the bat", "4K - The Batman"), 750, "begint met (deel van een woord)")
    eq(sc("the batman", "The Batman Returns"), 800, "begint met hele woorden")
    eq(sc("tman", "The Batman"), 400, "deel van een woord")
    eq(sc("dune two", "4K - Dune: Part Two"), 600, "woorden met voorvoegsel en leestekens")
    eq(sc("interstelar", "Interstellar"), 200, "één typefout bij 5+ letters")
    eq(sc("intrestellar", "Interstellar"), 200, "omgewisselde letters")
    eq(sc("btmn", "Batman"), nil as Int?, "geen typefout bij minder dan 5 letters")
    eq(sc("xyz", "Batman"), nil as Int?, "geen treffer")
    eq(sc("batman 2022", "The Batman (2022)"), 650, "jaartal in de zoekterm telt mee")
    eq(sc("ex machina", "Ex-Machina"), 1000, "Ex-Machina")
    eq(sc("500 days", "(500) Days of Summer"), 800, "(500) Days of Summer")
    eq(sc("npo 1", "NL: NPO 1 FHD"), 1000, "zender met voorvoegsel en kwaliteit")
    check(SearchMatch.boost(rating: 8, added: Date()) > SearchMatch.boost(rating: 5, added: nil), "recent en populair iets hoger")
    // snelheid: 123k titels met vooraf berekende sleutels
    var keys: [String] = []
    for i in 0..<123_000 { keys.append(SearchMatch.normalize("NL | Film nummer " + String(i) + " Deel " + String(i % 7) + " (2020)").text) }
    let q = SearchMatch.query("nummer deel 3")
    let t0 = Date()
    var hits = 0
    for k in keys where SearchMatch.score(q, text: k) != nil { hits += 1 }
    let ms = Date().timeIntervalSince(t0) * 1000
    check(hits > 0, "treffers in 123k titels")
    print("build 149: zoeken in 123k titels (vooraf berekende sleutels): \(Int(ms)) ms, \(hits) treffers")
}

// MARK: build 150: taal- en landvoorvoegsels overal weg, gelijke categorieën samen

do {
    func cn(_ s: String) -> String { CategoryName.clean(s) }
    // voorbeelden uit de opdracht
    eq(cn("| NL | NETFLIX"), "Netflix", "| NL | NETFLIX")
    eq(cn("| MULTI / LINGO | NETFLIX"), "Netflix", "| MULTI / LINGO | NETFLIX")
    eq(cn("NL: Bioscoop"), "Bioscoop", "NL: Bioscoop")
    eq(cn("[EN] Disney+ 4K"), "Disney+", "[EN] Disney+ 4K")
    eq(cn("BE ¦ VTM GO"), "VTM GO", "BE ¦ VTM GO")
    eq(cn("NETFLIX (NL)"), "Netflix", "NETFLIX (NL)")
    eq(cn("TR - DIZI"), "Dizi", "TR - DIZI")
    eq(cn("4K | UHD | SPORT"), "Sport", "4K | UHD | SPORT")
    eq(cn("| NL | BIOSCOOP"), "Bioscoop", "rijkop | NL | BIOSCOOP")
    eq(cn("| NL | VIDEOLAND"), "Videoland", "| NL | VIDEOLAND")
    // randgevallen
    eq(cn("NL"), "NL", "alleen NL blijft")
    eq(cn("4K"), "4K", "4K als echte categorie blijft")
    eq(cn("| NL |"), "NL", "alleen een label met pipes")
    eq(cn("Kids NL"), "Kids", "Kids NL")
    eq(cn("NL Kids"), "Kids", "NL Kids")
    eq(cn("│ NL │ Netflix"), "Netflix", "box-pipe")
    eq(cn("｜EN｜ Netflix"), "Netflix", "brede pipe")
    eq(cn("NL • Netflix"), "Netflix", "punt")
    eq(cn("» NL « Netflix"), "Netflix", "» «")
    eq(cn("★ NL ★ Netflix"), "Netflix", "sterren")
    eq(cn("{NL} Netflix"), "Netflix", "accolades")
    eq(cn("NL — Netflix"), "Netflix", "lang streepje")
    eq(cn("MULTI-LINGO: Netflix"), "Netflix", "MULTI-LINGO")
    eq(cn("MULTI LANG | Netflix"), "Netflix", "MULTI LANG")
    eq(cn("MULTISUB | Netflix"), "Netflix", "MULTISUB")
    eq(cn("VOSTFR - Netflix"), "Netflix", "VOSTFR")
    eq(cn("SERIES | NETFLIX"), "Netflix", "SERIES als voorvoegsel")
    eq(cn("FILMS: Actie"), "Actie", "FILMS als voorvoegsel")
    eq(cn("Series"), "Series", "SERIES alleen blijft")
    eq(cn("Nederlands | Kids"), "Kids", "taal voluit")
    eq(cn("Dutch: Kids"), "Kids", "Dutch voluit")
    eq(cn("Kids - Vlaams"), "Kids", "taal voluit achteraan")
    eq(cn("Netflix - NL"), "Netflix", "- NL achteraan")
    eq(cn("Netflix [MULTI]"), "Netflix", "[MULTI] achteraan")
    eq(cn("NL | HEVC | H265 | HDR | Films 2024"), "Films 2024", "kwaliteit in de rij")
    eq(cn("NLD | Netflix"), "Netflix", "drieletterig")
    eq(cn("SCI-FI"), "Sci-Fi", "SCI-FI blijft heel")
    eq(cn("NL: Sci-Fi"), "Sci-Fi", "Sci-Fi blijft heel")
    eq(cn("AC/DC Live"), "AC/DC Live", "AC/DC blijft")
    eq(cn("Actie & Avontuur"), "Actie & Avontuur", "gewone naam")
    eq(cn("Disney+"), "Disney+", "Disney+")
    eq(cn("NPO 1 FHD"), "NPO 1", "NPO 1 FHD")
    eq(cn("Serie A"), "Serie A", "Serie A")
    // hoofdletters
    eq(cn("NL | HBO MAX"), "HBO Max", "HBO Max")
    eq(cn("BBC"), "BBC", "BBC")
    eq(cn("UK | BBC ONE"), "BBC One", "BBC One")
    eq(cn("NL | NPO START"), "NPO Start", "NPO Start")
    eq(cn("NL | RTL 4"), "RTL 4", "RTL 4")
    eq(cn("NL | SBS6"), "SBS6", "SBS6")
    eq(cn("US | ESPN"), "ESPN", "ESPN")
    eq(cn("F1 TV"), "F1 TV", "F1 TV")
    eq(cn("SKYSHOWTIME"), "SkyShowtime", "SkyShowtime")
    eq(cn("NL | ZIGGO SPORT"), "Ziggo Sport", "Ziggo Sport")
    eq(cn("TOP 10"), "Top 10", "woord met cijfer blijft, TOP wordt Top")
    eq(cn("NL | DE BESTE FILMS"), "De Beste Films", "DE als lidwoord")
    eq(cn("Netflix"), "Netflix", "gemengd blijft")
    // labels (chips) en snelknoppen
    eq(CategoryName.parse("| MULTI / LINGO | NETFLIX").labels, ["Multi"], "label Multi")
    eq(CategoryName.parse("| NL | NETFLIX").labels, ["NL"], "label NL")
    eq(CategoryName.prefixLabel("BE ¦ VTM GO"), "BE" as String?, "snelknop BE")
    eq(CategoryName.prefixLabel("Netflix"), nil as String?, "geen voorvoegsel")
    eq(CategoryName.prefixLabel("NLD | Netflix"), "NL" as String?, "NLD = NL")
    // samenvoegen (hoofdletterongevoelig, over talen en kwaliteit heen)
    let a = CategoryName.mergeKey(cn("| NL | NETFLIX")), b = CategoryName.mergeKey(cn("| MULTI / LINGO | NETFLIX"))
    eq(a, b, "Netflix 2x = 1 categorie")
    eq(CategoryName.mergeKey(cn("4K | Netflix")), a, "Netflix 4K = Netflix")
    check(CategoryName.mergeKey(cn("NL | Videoland")) != a, "Videoland apart")
    // ontdubbelen
    struct T150 { let id: String; let title: String; let year: Int?; let tmdb: Int? }
    let items = [T150(id: "1", title: "The Batman", year: 2022, tmdb: 414906), T150(id: "2", title: "The Batman", year: 2022, tmdb: 414906),
                 T150(id: "3", title: "Dune", year: 2021, tmdb: nil), T150(id: "4", title: "DUNE", year: 2021, tmdb: nil),
                 T150(id: "5", title: "Halloween", year: nil, tmdb: nil), T150(id: "6", title: "Halloween", year: nil, tmdb: nil)]
    let u = CategoryMerge.unique(items) { CategoryMerge.titleKey(id: $0.id, title: $0.title, year: $0.year, tmdb: $0.tmdb, imdb: nil) }
    eq(u.map(\.id), ["1", "3", "5", "6"], "zelfde TMDB-id of titel + jaar één keer; zonder jaar niet samen")
    let pref = CategoryMerge.unique(items.prefix(2).map { $0 }, key: { _ in "x" }, better: { n, _ in n.id == "2" })
    eq(pref.map(\.id), ["2"], "voorkeursbron")
    // logo's: de opgeschoonde naam matcht
    let prov150 = ["Netflix": "/n", "Videoland": "/v", "Disney Plus": "/d", "HBO Max": "/h", "Amazon Prime Video": "/p",
                   "SkyShowtime": "/s", "Viaplay": "/vp", "Apple TV+": "/a", "NPO Start": "/npo"]
    eq(ProviderMatch.match("| NL | NETFLIX", providers: prov150), "Netflix" as String?, "logo Netflix")
    eq(ProviderMatch.match("| MULTI / LINGO | NETFLIX", providers: prov150), "Netflix" as String?, "logo Netflix (multi)")
    eq(ProviderMatch.match("| NL | VIDEOLAND", providers: prov150), "Videoland" as String?, "logo Videoland")
    eq(ProviderMatch.match("[EN] Disney+ 4K", providers: prov150), "Disney Plus" as String?, "logo Disney+")
    eq(ProviderMatch.match("NL | HBO MAX", providers: prov150), "HBO Max" as String?, "logo HBO Max")
    eq(ProviderMatch.match("NL | HBO MAX", providers: ["Max": "/m"]), "Max" as String?, "logo HBO Max als Max")
    eq(ProviderMatch.match("NL ¦ PRIME VIDEO", providers: prov150), "Amazon Prime Video" as String?, "logo Prime Video")
    eq(ProviderMatch.match("NL | SKYSHOWTIME", providers: prov150), "SkyShowtime" as String?, "logo SkyShowtime")
    eq(ProviderMatch.match("NL | VIAPLAY", providers: prov150), "Viaplay" as String?, "logo Viaplay")
    eq(ProviderMatch.match("EN | APPLE TV+", providers: prov150), "Apple TV+" as String?, "logo Apple TV+")
    eq(ProviderMatch.match("EN | APPLE TV+", providers: ["Apple TV": "/a"]), "Apple TV" as String?, "logo Apple TV (nieuwe naam)")
    eq(ProviderMatch.match("NL | NPO START", providers: prov150), "NPO Start" as String?, "logo NPO Start")
    eq(ProviderMatch.match("NL | NPO", providers: ["NPO Plus": "/np"]), "NPO Plus" as String?, "logo NPO Plus")
    // zoeken: dezelfde pipes
    eq(SearchMatch.normalize("│NL│ Amélie (2001)").text, "amelie", "zoeken met box-pipe")
    // snelheid: 2000 categorieën
    let t0 = Date()
    for i in 0..<2000 { _ = CategoryName.parse("| NL | CATEGORIE \(i) 4K") }
    let ms = Date().timeIntervalSince(t0) * 1000
    print("build 150: 2000 categorienamen opschonen \(Int(ms)) ms")
    check(ms < 2000, "2000 categorienamen binnen 2 s")
}

// MARK: build 151: verborgen categorieën niet inlezen (tellen + compacte zoekindex), bronvoorkeur bij samenvoegen

struct Dto151: Decodable { let stream_id: Int; let name: String?; let stream_icon: String?; let category_id: String?
                           let container_extension: String?; let rating: String?; let added: String?; let year: String? }
/// Zoals `Movie` in de app (twee URL's, datum, getallen)
struct Full151 { var id: String; var title: String; var year: Int?; var poster: URL?; var group: String; var streamURL: URL?
                 var rating: Double?; var addedAt: Date?; var vodID: Int?; var plot: String? }
func json151(_ n: Int, prefix: String, cats: Int) -> Data {
    var out = "["
    out.reserveCapacity(n * 230)
    for i in 0..<n {
        if i > 0 { out += "," }
        out += "{\"num\":\(i),\"name\":\"NL | \(prefix) titel \(i) (20\(10 + i % 15))\",\"stream_type\":\"movie\",\"stream_id\":\(i),"
        out += "\"stream_icon\":\"http://img.example.com/posters/\(prefix)/\(i).jpg\",\"rating\":\"\(i % 10).5\",\"rating_5based\":3.2,"
        out += "\"added\":\"\(1_700_000_000 + i)\",\"category_id\":\"\(i % cats)\",\"container_extension\":\"mkv\",\"custom_sid\":\"\",\"direct_source\":\"\"}"
    }
    return Data((out + "]").utf8)
}
do {
    // klein: tellen per categorie, rijen, geleverd, opnieuw ophalen
    let skip = SkipFilter { $0.hasPrefix("FR") }
    let b = SkippedCatalog.Builder()
    var asked = 0
    let memo = SkipFilter { g in asked += 1; return g == "X" }
    for _ in 0..<5 { _ = memo.skip("X"); _ = memo.skip("Y") }
    eq(asked, 2, "per categorie één keer gevraagd")
    check(skip.skip("FR | Films") && !skip.skip("NL | Films"), "verborgen categorie")
    b.count(.live, "FR | Info"); b.count(.live, "FR | Info"); b.count(.live, "FR | Sport")
    b.add(.movie, id: "xv1", title: "FR | Amélie (2001)", group: "FR | Films", year: 2001, poster: "http://x/1.jpg", ext: "mkv", tmdb: 194)
    b.add(.movie, id: "xv2", title: "FR | Léon", group: "FR | Films", ext: "mp4")
    b.add(.series, id: "xs9", title: "FR | Lupin", group: "FR | Séries")
    let sk = b.finish()!
    eq(sk.count(.live), 3, "zenders geteld")
    eq(sk.count(.movie), 2, "films geteld")
    eq(sk.counts(.live)["FR | Info"], 2 as Int?, "per categorie")
    eq(sk.groupNames(.live), ["FR | Info", "FR | Sport"], "volgorde categorieën")
    eq(sk.rows.count, 3, "alleen films en series als rij")
    eq(sk.group(of: sk.rows[2]), "FR | Séries", "categorie van een rij")
    eq(sk.rows[1].x, nil as String?, "mp4 niet bewaard")
    eq(sk.rows[0].x, "mkv" as String?, "andere extensie wel")
    eq(SkippedCatalog.delivered(loaded: 10, sk, .live), 13, "geleverd = ingelezen + overgeslagen")
    let gc = SkippedCatalog.groupCounts(loaded: ["NL | Info", "NL | Info", "FR | Info"], sk, .live)
    eq(gc.map(\.group), ["NL | Info", "FR | Info", "FR | Sport"], "categorieën met de overgeslagen erbij")
    eq(gc.map(\.count), [2, 3, 1], "aantallen opgeteld")
    check(!sk.needsRefetch(stillHidden: { $0.hasPrefix("FR") }), "alles nog verborgen: niet opnieuw ophalen")
    check(sk.needsRefetch(stillHidden: { $0 != "FR | Sport" }), "categorie aangezet: opnieuw ophalen")
    check(SkippedCatalog.Builder().finish() == nil, "niets overgeslagen = geen index")
    let back = try? JSONDecoder().decode(SkippedCatalog.self, from: JSONEncoder().encode(sk))
    eq(back, sk, "index bewaren en terug inlezen")

    // bronvoorkeur
    let want = SourcePreference.want(audio: ["nl"], app: "en")
    eq(want, ["NL", "BE", "EN", "UK", "US"], "gewenste labels: audio eerst, dan app-taal")
    check(SourcePreference.rank(group: "| NL | NETFLIX", want: want) < SourcePreference.rank(group: "| MULTI | NETFLIX", want: want), "NL voor Multi")
    check(SourcePreference.rank(group: "| MULTI | NETFLIX", want: want) < SourcePreference.rank(group: "| DE | NETFLIX", want: want), "Multi voor DE")
    check(SourcePreference.rank(group: "EN | Netflix", want: want) < SourcePreference.rank(group: "Netflix", want: want), "EN voor zonder label")
    check(!SourcePreference.better("DE | Netflix", than: "FR | Netflix", want: want), "gelijke rang: de eerste blijft")
    struct T151 { let id: String; let key: String; let group: String }
    let items = [T151(id: "a", key: "k1", group: "DE | Netflix"), T151(id: "b", key: "k1", group: "NL | Netflix"),
                 T151(id: "c", key: "k2", group: "MULTI | Netflix"), T151(id: "d", key: "k2", group: "DE | Netflix")]
    let u = CategoryMerge.unique(items, key: { $0.key }, better: { SourcePreference.better($0.group, than: $1.group, want: want) })
    eq(u.map(\.id), ["b", "c"], "dubbel: NL wint van DE, Multi van DE")

    // groot: 123k films, 30k series, 12k zenders, 80% in verborgen categorieën (100 categorieën per soort, 0–79 uit)
    let sizes = [("m", 123_000), ("s", 30_000), ("c", 12_000)]
    func run(skipping: Bool) -> (peak: Double, kept: Double, full: Int, rows: Int, ms: Double, cacheMB: Double) {
        var full: [Full151] = []
        var catalog: SkippedCatalog?
        var keptMB = 0.0, cacheMB = 0.0
        let t0 = Date()
        let peak = peakDuring148 {
            let base = footprintMB148()
            let builder = SkippedCatalog.Builder()
            let filter = SkipFilter { g in (Int(g.dropFirst(4)) ?? 0) < 80 }
            for (p, n) in sizes {
                var data: Data? = json151(n, prefix: p, cats: 100)
                let kind: SkippedCatalog.Kind = p == "m" ? .movie : (p == "s" ? .series : .live)
                _ = JSONChunks.decode(Dto151.self, from: data!, chunk: 1500) { chunk in
                    for v in chunk {
                        let g = "Cat " + (v.category_id ?? "0")
                        if skipping, filter.skip(g) {
                            if kind == .live { builder.count(.live, g) }
                            else { builder.add(kind, id: "x" + p + String(v.stream_id), title: v.name ?? "", group: g,
                                               year: v.year.flatMap { Int($0) }, poster: v.stream_icon, ext: v.container_extension) }
                            continue
                        }
                        full.append(Full151(id: "x" + p + String(v.stream_id), title: v.name ?? "", year: v.year.flatMap { Int($0) },
                                            poster: v.stream_icon.flatMap { URL(string: $0) }, group: g,
                                            streamURL: URL(string: "http://server.example.com:8080/movie/user/pass/\(v.stream_id).mkv"),
                                            rating: v.rating.flatMap { Double($0) }, addedAt: v.added.flatMap { Double($0) }.map { Date(timeIntervalSince1970: $0) },
                                            vodID: v.stream_id, plot: nil))
                    }
                }
                data = nil
            }
            catalog = builder.finish()
            keptMB = footprintMB148() - base
            // bewaarde lijst (cache): grootte van de index
            if let c = catalog, let d = try? JSONEncoder().encode(c) { cacheMB = Double(d.count) / 1_048_576 }
        }
        let ms = Date().timeIntervalSince(t0) * 1000
        let out = (peak, keptMB, full.count, catalog?.rows.count ?? 0, ms, cacheMB)
        full = []; catalog = nil
        return out
    }
    let before = run(skipping: false)
    let after = run(skipping: true)
    eq(before.full, 165_000, "zonder overslaan alles ingelezen")
    eq(after.full, 33_000, "met overslaan 20% ingelezen")
    eq(after.rows, 122_400, "films en series uit verborgen categorieën in de zoekindex")
    print("build 151: 123k/30k/12k, 80% verborgen: vóór piek +\(Int(before.peak)) MB, vast +\(Int(before.kept)) MB (\(Int(before.ms)) ms); "
          + "na piek +\(Int(after.peak)) MB, vast +\(Int(after.kept)) MB (\(Int(after.ms)) ms), index \(String(format: "%.1f", after.cacheMB)) MB als JSON")
    check(after.kept < before.kept * 0.7, "vast geheugen met overslaan duidelijk lager (\(Int(after.kept)) vs \(Int(before.kept)) MB)")
}

// MARK: build 151: rij Zenders op Home
do {
    let groups: [(group: String, ids: [String])] = [("Klein", ["k1"]), ("Groot", ["g1", "g2", "g3", "g4"]), ("Midden", ["m1", "m2", "m3"])]
    let logo: (String) -> Bool = { $0 != "g2" }
    eq(ChannelLogoRow.pick(first: ["m2", "x9", "m2"], groups: groups, hasLogo: logo, max: 6), ["m2", "x9", "g1", "m1", "k1", "g3"],
       "recent/favorieten eerst, dan om de beurt uit de grootste categorieën, met logo eerst")
    eq(ChannelLogoRow.pick(first: [], groups: groups, hasLogo: logo, max: 20).count, 8, "alle zenders hooguit één keer")
    eq(ChannelLogoRow.pick(first: [], groups: groups, hasLogo: logo, max: 20).last, "g2", "zonder logo als laatste")
    eq(ChannelLogoRow.pick(first: (0..<30).map { "r\($0)" }, groups: groups, hasLogo: logo).count, 15, "hooguit 15")
}

// MARK: build 151: geen dubbele titels op Home bij twee servers
do {
    struct H151 { let id: String; let server: String; let title: String; let year: Int?; let tmdb: Int?; let audio: String?; let at: Double }
    // server A (actief) en B met overlappende titels
    let a = [H151(id: "a1", server: "A", title: "The Batman", year: 2022, tmdb: 414906, audio: "en", at: 5),
             H151(id: "a2", server: "A", title: "Dune", year: 2021, tmdb: nil, audio: nil, at: 4),
             H151(id: "a3", server: "A", title: "Oppenheimer", year: 2023, tmdb: 872585, audio: nil, at: 1)]
    let b = [H151(id: "b1", server: "B", title: "The Batman", year: 2022, tmdb: nil, audio: "nl", at: 9),
             H151(id: "b2", server: "B", title: "Dune", year: 2021, tmdb: 438631, audio: nil, at: 8),
             H151(id: "b3", server: "B", title: "Barbie", year: 2023, tmdb: 346698, audio: nil, at: 2),
             H151(id: "b4", server: "B", title: "Oppenheimer", year: 2023, tmdb: 872585, audio: nil, at: 7)]
    func keys(_ x: H151) -> [String] { HomeDedupe.titleKeys(series: false, title: x.title, year: x.year, tmdb: x.tmdb, imdb: nil) }
    func rank(_ x: H151) -> Int { HomeDedupe.rank(audio: x.audio, multi: false, preferredAudio: "nl", appLanguage: "nl", active: x.server == "A") }
    let row = HomeDedupe.unique(a + b, keys: keys, rank: rank)
    eq(row.map(\.id), ["b1", "a2", "a3", "b3"], "één per titel: NL-bron wint, anders de actieve server")
    let byTitle = Dictionary(grouping: row, by: { $0.title })
    check(byTitle.values.allSatisfy { $0.count == 1 }, "geen dubbelen in de rij")
    // Verder kijken: op tijd (nieuwste eerst), dezelfde titel één tegel met de meest recente voortgang
    let cont = HomeDedupe.unique((a + b).sorted { $0.at > $1.at }, keys: keys)
    eq(cont.map(\.id), ["b1", "b2", "b4", "b3"], "Verder kijken: meest recente voortgang blijft")
    // zenders op de opgeschoonde naam
    eq(HomeDedupe.channelKey("NL | NPO 1"), HomeDedupe.channelKey("NPO 1"), "zender: zelfde opgeschoonde naam")
    let ch = HomeDedupe.unique(["NL | NPO 1", "RTL 4", "NPO 1", "NL: RTL 4"], keys: { [HomeDedupe.channelKey($0)] })
    eq(ch, ["NL | NPO 1", "RTL 4"], "zenders ontdubbeld")
    eq(HomeDedupe.rank(audio: nil, multi: true, preferredAudio: "nl", appLanguage: "en", active: false), 5, "meertalig, andere server")
}

// MARK: build 152: verborgen categorieën goed verwerken (samengevoegd, sync, overslaan, weer aanzetten)
do {
    let sidA = "6F1C2D3E-0000-4000-8000-00000000000A", sidB = "6F1C2D3E-0000-4000-8000-00000000000B"
    // zoals Instellingen → Categorieën: per samenvoegsleutel één regel met per server de exacte namen
    let raws: [(sid: String, name: String)] = [(sidA, "| NL | NETFLIX"), (sidA, "| MULTI / LINGO | NETFLIX"), (sidB, "NL: Netflix HD"),
                                               (sidA, "| NL | VIDEOLAND"), (sidB, "FR | Films")]
    var map: [String: [(sid: String, name: String)]] = [:]
    var shownOf: [String: String] = [:]
    for r in raws {
        let name = CategoryName.parse(r.name).name, k = CategoryName.mergeKey(name)
        let shown = shownOf[k] ?? name
        shownOf[k] = shown
        map[shown, default: []].append(r)
    }
    eq(map.keys.sorted(), ["Films", "Netflix", "Videoland"], "samengevoegd: één regel Netflix")
    let netflix = CategoryHide.sources(of: "Netflix", in: map)
    eq(netflix.map { $0.name }, ["| NL | NETFLIX", "| MULTI / LINGO | NETFLIX", "NL: Netflix HD"], "Netflix: alle bronnen, exacte namen")
    // andere spelling na opnieuw opbouwen: via de samenvoegsleutel, nooit de weergavenaam als bron
    eq(CategoryHide.sources(of: "NETFLIX", in: map).count, 3, "andere spelling vindt dezelfde bronnen")
    eq(CategoryHide.sources(of: "Bestaat niet", in: map).count, 0, "onbekend: geen bron (geen opgeschoonde sleutel)")

    // verbergen: sleutels met de exacte ruwe naam, server-id klein
    let keys = CategoryHide.keys(netflix)
    eq(keys, [sidA.lowercased() + "|| NL | NETFLIX", sidA.lowercased() + "|| MULTI / LINGO | NETFLIX", sidB.lowercased() + "|NL: Netflix HD"],
       "sleutels: server-id klein + exacte naam")
    check(!keys.contains { $0.hasSuffix("|Netflix") }, "geen opgeschoonde naam in een sleutel")
    var set = Set(keys)
    let gA = AccountCategories.groups(set, sid: sidA), gB = AccountCategories.groups(set, sid: sidB)
    check(CategoryHide.hidden("| NL | NETFLIX", merged: [:], groups: gA) && CategoryHide.hidden("| MULTI / LINGO | NETFLIX", merged: [:], groups: gA),
          "beide bronnen op server A uit")
    check(CategoryHide.hidden("NL: Netflix HD", merged: [:], groups: gB), "bron op server B uit")
    check(!CategoryHide.hidden("| NL | VIDEOLAND", merged: [:], groups: gA), "andere categorie blijft aan")
    // een (fout) opgeschoonde sleutel verbergt niets: daarom mag die er nooit in
    check(!CategoryHide.hidden("| NL | NETFLIX", merged: [:], groups: AccountCategories.groups([sidA.lowercased() + "|Netflix"], sid: sidA)),
          "opgeschoonde sleutel verbergt de ruwe naam niet")
    // samengevoegd in Beheren (Videoland → Netflix): volgt het doel, zoals Android
    check(CategoryHide.hidden("| NL | VIDEOLAND", merged: ["| NL | VIDEOLAND": "| NL | NETFLIX"], groups: gA), "samengevoegd in Beheren: doel uit = uit")
    check(!CategoryHide.hidden("x", merged: ["x": "x"], groups: []), "lege set: niets uit")

    // sync: apparaat 1 (Apple) zet uit, apparaat 2 (Android/web) voegt samen: dezelfde sleutels, dezelfde betekenis
    let local = ListMerge.diff((present: [:], removed: [:]), current: set, now: 1000)
    let other = ListMerge.merge(local: (present: [:], removed: [:]), server: local)
    eq(Set(other.present.keys), set, "sync: zelfde sleutels op het andere apparaat")
    // oude sleutel (build 128, server-id in hoofdletters) betekent hetzelfde
    eq(AccountCategories.normalize(sidA + "|| NL | NETFLIX"), keys[0], "oude sleutel met hoofdletters = nieuwe sleutel")
    eq(AccountCategories.groups([sidA + "|| NL | NETFLIX"], sid: sidA), Set(["| NL | NETFLIX"]), "oude sleutel leest als dezelfde categorie")

    // weer tonen: alle bronnen tegelijk aan, als verwijdering gesynct
    for k in keys { set.remove(k) }
    let back = ListMerge.diff(local, current: set, now: 2000)
    check(keys.allSatisfy { back.removed[$0] == 2000 && back.present[$0] == nil }, "weer aan: verwijdering per bron")
    let other2 = ListMerge.merge(local: other, server: back)
    check(other2.present.isEmpty, "weer aan op het andere apparaat")

    // overslaan bij het inlezen en terugkomen na weer aanzetten (ook na herstart: de samenvatting is bewaard)
    let hiddenA = AccountCategories.groups(Set(keys), sid: sidA)
    let skip = SkipFilter { CategoryHide.hidden($0, merged: [:], groups: hiddenA) }
    let b = SkippedCatalog.Builder()
    var loaded: [String] = []
    for (i, g) in ["| NL | NETFLIX", "| NL | VIDEOLAND", "| MULTI / LINGO | NETFLIX", "| NL | NETFLIX"].enumerated() {
        if skip.skip(g) { b.add(.movie, id: "xv\(i)", title: "T\(i)", group: g) } else { loaded.append(g) }
    }
    let sk = b.finish()!
    eq(loaded, ["| NL | VIDEOLAND"], "verborgen bronnen niet ingelezen")
    eq(sk.count(.movie), 3, "overgeslagen geteld")
    let sum = sk.summary
    eq(sum.rows.count, 0, "samenvatting zonder zoekindex")
    eq(sum.count(.movie), 3, "samenvatting houdt de aantallen")
    let restored = try? JSONDecoder().decode(SkippedCatalog.self, from: JSONEncoder().encode(sum))
    eq(restored, sum, "samenvatting bewaren en terug inlezen (herstart)")
    check(!sum.needsRefetch(stillHidden: { CategoryHide.hidden($0, merged: [:], groups: hiddenA) }), "nog uit: niet opnieuw ophalen")
    check(sum.needsRefetch(stillHidden: { CategoryHide.hidden($0, merged: [:], groups: []) }), "weer aan: opnieuw ophalen (ook andere server)")
    // kinderprofiel: account-verbergen telt niet, alleen kindercategorieën; een overgeslagen kindercategorie komt terug
    let kidsSum = { () -> SkippedCatalog in let k = SkippedCatalog.Builder(); k.count(.movie, "NL | Kids"); k.count(.movie, "NL | Horror"); return k.finish()! }()
    check(kidsSum.needsRefetch(stillHidden: { !KidsCategory.isKids($0) }), "kinderprofiel: verborgen kindercategorie opnieuw ophalen")
    check(!SkippedCatalog(cats: [.init(k: .movie, g: "NL | Horror", n: 4)]).needsRefetch(stillHidden: { !KidsCategory.isKids($0) }),
          "kinderprofiel: geen kindercategorie = niet ophalen")

    // opnieuw ophalen: nu, later (er loopt al iets) of niet
    eq(CategoryHide.refetch(needed: true, busy: false), .now, "weer aan, niets bezig: nu ophalen")
    eq(CategoryHide.refetch(needed: true, busy: true), .later, "weer aan tijdens bijwerken: daarna alsnog")
    eq(CategoryHide.refetch(needed: false, busy: true), .none, "niets weer aan: niets doen")
}

// MARK: build 152: rij Nu in de bioscoop
do {
    let rows = [NowPlaying.Row(id: 1, popularity: 10, adult: false), NowPlaying.Row(id: 2, popularity: 50, adult: false),
                NowPlaying.Row(id: 3, popularity: 99, adult: true), NowPlaying.Row(id: 2, popularity: 50, adult: false),
                NowPlaying.Row(id: 4, popularity: 10, adult: false), NowPlaying.Row(id: 0, popularity: 80, adult: false)]
    eq(NowPlaying.pick(rows), [2, 1, 4], "populairste eerst, zonder volwassenen/dubbele, gelijk = TMDB-volgorde")
    eq(NowPlaying.pick((1...40).map { NowPlaying.Row(id: $0, popularity: Double($0), adult: false) }).count, 20, "hooguit 20")
    eq(NowPlaying.pick([]), [], "leeg: geen rij")
    eq(NowPlaying.region, "NL", "regio NL")
}

// MARK: build 153: landaanduidingen tussen pipes overal weg (┃NL┃, ｜DE｜, | MULTI / LINGO |), ook bij zendernamen
do {
    func cn(_ s: String) -> String { CategoryName.clean(s) }
    func ch(_ s: String) -> String { CategoryName.channel(s) }
    // dezelfde gevallen voor categorieën en zendernamen (gelijk aan Android en web)
    let cases153: [(String, String)] = [
        ("┃NL┃ NPO 1", "NPO 1"), ("┃NL┃NPO 1", "NPO 1"), ("|NL| Netflix", "Netflix"),
        ("| MULTI / LINGO | NETFLIX", "Netflix"), ("┃NL┃ ┃HD┃ RTL 4", "RTL 4"), ("NL┃ Videoland", "Videoland"),
        ("RTL 4 ┃NL┃", "RTL 4"), ("｜DE｜ Sky Cinema", "Sky Cinema"), ("Kids | NL", "Kids"), ("Film | 2024", "Film | 2024"),
        ("NL ┃ NPO 1", "NPO 1"), ("NL┃NPO 1", "NPO 1"), ("|NL||HD|NPO 2", "NPO 2"), ("┇NL┇ NPO 3", "NPO 3"),
        ("❘NL❘ NPO 1", "NPO 1"), ("︳NL︳ NPO 1", "NPO 1"), ("ǀNLǀ NPO 1", "NPO 1"), ("⏐NL⏐ NPO 1", "NPO 1"),
        ("|4K| Netflix", "Netflix"), ("|NL| |HD| Videoland", "Videoland"), ("|Iets Willekeurigs| Netflix", "Netflix"),
    ]
    for (raw, want) in cases153 {
        eq(cn(raw), want, "categorie \(raw)")
        eq(ch(raw), want, "zender \(raw)")
    }
    // alleen een stuk tussen pipes: nooit leeg
    check(!cn("|ABC 123|").isEmpty && cn("|ABC 123|").contains("ABC"), "categorie |ABC 123| niet leeg")
    check(!ch("|ABC 123|").isEmpty && ch("|ABC 123|").contains("ABC"), "zender |ABC 123| niet leeg")
    eq(cn("|NL|"), "NL", "categorie alleen |NL|")
    eq(ch("|NL|"), "NL", "zender alleen |NL|")
    check(cn("Film | 2024").contains("Film"), "Film blijft")
    // labels (chips) blijven werken
    eq(CategoryName.parse("┃NL┃ NETFLIX").labels, ["NL"], "label NL uit ┃NL┃")
    eq(CategoryName.parse("┃NL┃ NETFLIX").prefixLabels, ["NL"], "snelknop NL uit ┃NL┃")
    eq(CategoryName.parse("RTL 4 ┃NL┃").prefixLabels, [], "achteraan is geen snelknop")
    // een lang stuk tussen pipes (> 25 tekens) blijft
    let long = "|Dit is een hele lange categorienaam| Netflix"
    check(cn(long).contains("lange"), "lang stuk tussen pipes blijft")
    // zenders zonder pipe blijven zoals ze zijn (kwaliteit zonder pipe blijft: HD en SD zijn verschillende zenders)
    eq(ch("NPO 1 HD"), "NPO 1 HD", "zender NPO 1 HD blijft")
    eq(ch("NPO 1 SD"), "NPO 1 SD", "zender NPO 1 SD blijft")
    eq(ch("Ziggo Sport 2"), "Ziggo Sport 2", "gewone zender blijft")
    eq(ch("NL | NPO 1 HD"), "NPO 1 HD", "zender: alleen NL weg")
    eq(ch("NL: NPO 1"), "NL: NPO 1", "zender zonder pipe ongewijzigd")
    // titels en zoeken
    eq(SearchMatch.normalize("┃NL┃The Batman (2022)").text, "the batman", "zoeken ┃NL┃ zonder spatie")
    eq(SearchMatch.normalize("| MULTI / LINGO | The Witcher").text, "the witcher", "zoeken MULTI / LINGO")
    eq(SearchMatch.normalize("｜DE｜ Dune").text, "dune", "zoeken ｜DE｜")
    eq(CategoryName.clean("┃NL┃ ┃4K┃ Dune", title: true), "Dune", "titel met twee pipe-stukken")
    eq(CategoryName.clean("Dune", title: true), "Dune", "gewone titel blijft")
    // pipeBlocks zelf
    check(CategoryName.pipeBlocks("Netflix") == nil, "zonder pipes: niets")
    check(CategoryName.pipeBlocks("|NL|") == nil, "alleen een stuk: niets (oude opschoning)")
    eq(CategoryName.pipeBlocks("|NL| |HD| RTL 4 |EN|")?.blocks ?? [], ["NL", "HD", "EN"], "stukken voor- en achteraan")
    eq(CategoryName.pipeBlocks("|NL| |HD| RTL 4 |EN|")?.leading ?? -1, 2, "twee vooraan")
    // snelheid: 20.000 zendernamen
    let t0 = Date()
    for i in 0..<20_000 { _ = CategoryName.channel("┃NL┃ ┃HD┃ ZENDER \(i)") }
    let ms = Date().timeIntervalSince(t0) * 1000
    print("build 153: 20000 zendernamen opschonen \(Int(ms)) ms")
    check(ms < 4000, "20000 zendernamen binnen 4 s")
}

// MARK: build 154: gezien over alle servers (inhoudssleutels) en betrouwbare Trakt-sync
// De gedeelde gevallen komen uit docs/watched_keys_cases.json (bron: iptv-ios-appletv, niet hier wijzigen).
do {
    let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let paths = [here.appendingPathComponent("docs/watched_keys_cases.json"),
                 URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .deletingLastPathComponent().appendingPathComponent("docs/watched_keys_cases.json")]
    let caseData = paths.lazy.compactMap { try? Data(contentsOf: $0) }.first
    check(caseData != nil, "build 154: docs/watched_keys_cases.json gevonden")
    let cases = caseData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    func str(_ v: Any?) -> String? { v as? String }
    func int(_ v: Any?) -> Int? { (v as? NSNumber)?.intValue }
    func strs(_ v: Any?) -> [String] { (v as? [Any])?.compactMap { $0 as? String } ?? [] }

    // norm
    let norms = (cases["norm"] as? [[Any]]) ?? []
    check(norms.count >= 10, "build 154: norm-gevallen geladen")
    for c in norms { if let a = str(c[0]), let b = str(c[1]) { eq(WatchKeys.norm(a), b, "norm \(a)") } }
    // titelopschoning
    let cleans = (cases["clean"] as? [[Any]]) ?? []
    check(cleans.count >= 13, "build 154: clean-gevallen geladen")
    for c in cleans {
        guard let a = str(c[0]), let b = str(c[1]) else { continue }
        let r = TitleRules154.clean(a)
        eq(r.title, b, "clean titel \(a)")
        eq(r.year, int(c[2]), "clean jaar \(a)")
    }
    // filmsleutels
    let mk = (cases["movieKeys"] as? [[String: Any]]) ?? []
    check(mk.count >= 4, "build 154: movieKeys geladen")
    for c in mk {
        let t = str(c["title"]) ?? ""
        eq(WatchKeys.movie(title: t, year: int(c["year"]), tmdb: str(c["tmdb"]), imdb: str(c["imdb"])), strs(c["keys"]), "filmsleutels \(t)")
    }
    // afleveringssleutels
    let ek = (cases["episodeKeys"] as? [[String: Any]]) ?? []
    check(ek.count >= 3, "build 154: episodeKeys geladen")
    for c in ek {
        let t = str(c["show"]) ?? ""
        eq(WatchKeys.episode(show: t, year: int(c["year"]), tmdb: str(c["tmdb"]), imdb: str(c["imdb"]),
                             season: int(c["season"]), episode: int(c["episode"])), strs(c["keys"]), "afleveringssleutels \(t)")
    }
    // seriesleutels
    let sk = (cases["showKeys"] as? [[String: Any]]) ?? []
    check(sk.count >= 1, "build 154: showKeys geladen")
    for c in sk {
        let t = str(c["show"]) ?? ""
        eq(WatchKeys.show(title: t, year: int(c["year"]), tmdb: str(c["tmdb"]), imdb: str(c["imdb"])), strs(c["keys"]), "seriesleutels \(t)")
    }
    // opzoeken (jaar ±1, jaar 0 alleen 0, tmdb/imdb)
    let lk = (cases["lookup"] as? [[String: Any]]) ?? []
    check(lk.count >= 6, "build 154: lookup-gevallen geladen")
    for (i, c) in lk.enumerated() {
        let keys = WatchKeys.movie(title: str(c["title"]) ?? "", year: int(c["year"]), tmdb: str(c["tmdb"]), imdb: str(c["imdb"]))
        eq(WatchKeys.matches(Set(strs(c["stored"])), keys: keys), (c["watched"] as? Bool) ?? false, "lookup geval \(i + 1)")
    }

    // nieuwste gebeurtenis over alle kandidaatsleutels wint (contract-aanvulling f93f008)
    let lt = (cases["latest"] as? [[String: Any]]) ?? []
    check(lt.count >= 3, "build 154: latest-gevallen geladen")
    func stamps(_ v: Any?) -> [String: Double] {
        var out: [String: Double] = [:]
        for (k, x) in (v as? [String: Any]) ?? [:] { if let n = x as? NSNumber { out[k] = n.doubleValue } }
        return out
    }
    for (i, c) in lt.enumerated() {
        let keys = WatchKeys.movie(title: str(c["title"]) ?? "", year: int(c["year"]), tmdb: str(c["tmdb"]), imdb: str(c["imdb"]))
        eq(WatchKeys.latestWins(present: stamps(c["watched"]), removed: stamps(c["removed"]), ownIDs: [], keys: keys),
           (c["result"] as? Bool) ?? false, "latest geval \(i + 1)")
    }
    // lokaal net toegevoegd (nog zonder at) wint van een oudere verwijdering
    check(WatchKeys.latestWins(present: [:], removed: ["w:m:tmdb:1": 500], ownIDs: [], keys: ["w:m:tmdb:1"], inSet: ["w:m:tmdb:1"]),
          "latest: lokaal toegevoegd wint")
    check(!WatchKeys.latestWins(present: ["w:m:tmdb:1": 100], removed: ["w:m:t:x|2020": 200], ownIDs: [],
                                keys: ["w:m:tmdb:1", "w:m:t:x|2021"], inSet: ["w:m:tmdb:1"]),
          "latest: verwijdering van de titelsleutel (jaar ±1) wint van een oudere tmdb-sleutel")
    check(WatchKeys.norm("がっこう") == "かっこう", "norm: dakuten weg")

    // uitvinken haalt alle sleutels weg (ook de oude id-sleutel en een titelsleutel met jaar ±1)
    let dune = WatchKeys.movie(title: "Dune", year: 2022, tmdb: "438631", imdb: "tt1160419")
    let stored: Set<String> = ["xv123", "w:m:tmdb:438631", "w:m:imdb:tt1160419", "w:m:t:dune|2021", "w:m:t:anders|2021"]
    let gone = WatchKeys.removal(stored, ownIDs: ["xv123"], keys: dune)
    let left = stored.subtracting(gone)
    eq(left, ["w:m:t:anders|2021"], "uitvinken: alle sleutels van het item weg")
    check(!WatchKeys.matches(left, keys: dune), "uitvinken: daarna niet meer gezien")

    // migratie van oude id-sleutels: alleen wat bij een bekend item hoort, met de oude sleutel als bron van `at`
    let old: Set<String> = ["xv1", "ep:s9|1-2", "onbekend", "w:m:tmdb:5"]
    let plan = WatchKeys.migration(old) { k in
        switch k {
        case "xv1": return WatchKeys.movie(title: "The Matrix", year: 1999, tmdb: "603", imdb: nil)
        case "ep:s9|1-2": return WatchKeys.episode(show: "Game of Thrones", year: 2011, tmdb: "1399", imdb: nil, season: 1, episode: 2)
        default: return nil
        }
    }
    eq(plan["w:m:tmdb:603"], "xv1", "migratie: film tmdb")
    eq(plan["w:m:t:thematrix|1999"], "xv1", "migratie: film titel")
    eq(plan["w:e:tmdb:1399|1-2"], "ep:s9|1-2", "migratie: aflevering")
    eq(plan.count, 4, "migratie: niets geraden voor onbekende sleutels")
    // de `at` gaat mee: ListMerge.diff ziet een sleutel die al een `at` heeft niet als nieuw
    var known: ListMerge.Stamps = (["xv1": 100], [:])
    for (n, o) in plan { if let at = known.present[o] { known.present[n] = at } }
    let after = ListMerge.diff(known, current: old.union(plan.keys), now: 500)
    eq(after.present["w:m:tmdb:603"], 100, "migratie: zelfde at als de oude sleutel")
    // uitvinken → alle sleutels in removed met dezelfde tijd
    let un = ListMerge.diff(after, current: old.union(plan.keys).subtracting(["xv1", "w:m:tmdb:603", "w:m:t:thematrix|1999"]), now: 900)
    eq(un.removed["xv1"], 900, "uitvinken: oude id in removed")
    eq(un.removed["w:m:tmdb:603"], 900, "uitvinken: tmdb in removed")
    eq(un.removed["w:m:t:thematrix|1999"], 900, "uitvinken: titel in removed")

    // serie gezien
    check(WatchKeys.seriesComplete(watched: 10, aired: 10, onServer: 8), "serie: alle uitgezonden gezien")
    check(!WatchKeys.seriesComplete(watched: 8, aired: 10, onServer: 8), "serie: Trakt-aantal gaat voor")
    check(WatchKeys.seriesComplete(watched: 8, aired: nil, onServer: 8), "serie: zonder Trakt het aantal op de server")
    check(!WatchKeys.seriesComplete(watched: 0, aired: nil, onServer: 0), "serie: zonder afleveringen nooit gezien")

    // token: niet verversen bij > 1 uur geldig, wel bij < 1 uur (401: zie TraktClient, altijd één keer verversen)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    check(!TraktTokenPolicy.needsRefresh(expiresAt: now.addingTimeInterval(3 * 3600), now: now), "token: 3 uur geldig, niet verversen")
    check(!TraktTokenPolicy.needsRefresh(expiresAt: now.addingTimeInterval(23 * 3600), now: now), "token: 23 uur geldig, niet verversen")
    check(TraktTokenPolicy.needsRefresh(expiresAt: now.addingTimeInterval(1800), now: now), "token: 30 min geldig, verversen")
    check(TraktTokenPolicy.needsRefresh(expiresAt: now.addingTimeInterval(-60), now: now), "token: verlopen, verversen")
    // mislukte verversing zet nooit null: alleen houden of een nieuwer token uit het account overnemen
    let loc = (access: "a", expiresAt: now)
    eq(TraktTokenPolicy.afterFailedRefresh(local: loc, account: nil), .keep, "mislukt zonder account-token: houden")
    eq(TraktTokenPolicy.afterFailedRefresh(local: loc, account: (access: "a", expiresAt: now)), .keep, "mislukt, zelfde token: houden")
    eq(TraktTokenPolicy.afterFailedRefresh(local: loc, account: (access: "b", expiresAt: now.addingTimeInterval(86400))), .adopt,
       "mislukt, nieuwer token in het account: overnemen")
    eq(TraktTokenPolicy.afterFailedRefresh(local: loc, account: (access: "b", expiresAt: now.addingTimeInterval(-86400))), .keep,
       "mislukt, ouder token in het account: houden")

    // wachtrij overleeft een herstart, nieuwere wijziging vervangt de oudere, backoff en Retry-After
    let qURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("selftest-trakt-queue-\(getpid()).json")
    var q = TraktQueue()
    q.enqueue(TraktQueueEntry(op: .add, kind: .movie, tmdb: 603, imdb: nil, title: "The Matrix", year: 1999, season: nil, episode: nil, watchedAt: 1000))
    q.enqueue(TraktQueueEntry(op: .add, kind: .episode, tmdb: 1399, imdb: "tt0944947", title: "Game of Thrones", year: 2011, season: 1, episode: 2, watchedAt: 1001))
    q.enqueue(TraktQueueEntry(op: .remove, kind: .movie, tmdb: 603, imdb: nil, title: "The Matrix", year: 1999, season: nil, episode: nil, watchedAt: 1002))
    eq(q.entries.count, 2, "wachtrij: nieuwere wijziging vervangt de oudere")
    q.save(qURL)
    let q2 = TraktQueue.load(qURL)
    eq(q2, q, "wachtrij: overleeft een herstart")
    try? FileManager.default.removeItem(at: qURL)
    var q3 = q2
    let batch = q3.due(now: 2000)
    eq(batch.count, 2, "wachtrij: alles klaar om te sturen")
    q3.failed(batch, now: 2000)
    eq(q3.due(now: 2010).count, 0, "wachtrij: backoff na een mislukking")
    eq(q3.due(now: 2031).count, 2, "wachtrij: na 30 s opnieuw")
    q3.failed(batch, now: 3000, retryAfter: 120)
    eq(q3.due(now: 3100).count, 0, "wachtrij: Retry-After wordt gevolgd")
    eq(TraktBackoff.retryAfter("120"), 120, "Retry-After in seconden")
    check(TraktBackoff.delay(attempts: 30) <= 1800, "backoff hooguit 30 min")
    let body = TraktQueue.body(batch.filter { $0.op == .add })
    let eps = ((body["shows"] as? [[String: Any]])?.first?["seasons"] as? [[String: Any]])?.first?["episodes"] as? [[String: Any]]
    check(eps?.first?["watched_at"] != nil, "history: watched_at meegestuurd")
    let ids = (body["shows"] as? [[String: Any]])?.first?["ids"] as? [String: Any]
    eq(ids?["tmdb"] as? Int, 1399, "history: ids.tmdb")
    eq(ids?["imdb"] as? String, "tt0944947", "history: ids.imdb")
    let nf = TraktQueue.notFound(in: ["not_found": ["movies": [["ids": ["tmdb": 603]]]]], batch: batch)
    eq(nf.count, 1, "not_found herkend (niet als gelukt)")
    // zonder id niet sturen (eerst zoeken)
    var q4 = TraktQueue()
    q4.enqueue(TraktQueueEntry(op: .add, kind: .movie, tmdb: nil, imdb: nil, title: "X", year: nil, season: nil, episode: nil, watchedAt: 1))
    eq(q4.due(now: 10).count, 0, "wachtrij: zonder id niet sturen")

    // zoektreffer alleen met de juiste titel en het juiste jaar
    check(TraktMatch.accept(title: "NL | Dune (2021)", year: 2021, hitTitle: "Dune", hitYear: 2021), "zoeken: zelfde titel en jaar")
    check(TraktMatch.accept(title: "Dune", year: 2022, hitTitle: "Dune", hitYear: 2021), "zoeken: jaar ±1")
    check(!TraktMatch.accept(title: "Dune", year: 2021, hitTitle: "Dune", hitYear: 1984), "zoeken: ander jaar geweigerd")
    check(!TraktMatch.accept(title: "Dune", year: 2021, hitTitle: "Dune: Part Two", hitYear: 2021), "zoeken: andere titel geweigerd")
    let picked = TraktMatch.pick([("Dune", 1984), ("Dune", 2021)], title: "Dune", year: nil, hitTitle: { $0.0 }, hitYear: { $0.1 })
    check(picked == nil, "zoeken zonder jaar: twee treffers, geen keus")

    // gezien-grens
    check(WatchedThreshold.reached(position: 0.86, duration: 6000, currentTime: 5160), "grens 85%")
    check(WatchedThreshold.reached(position: 0.75, duration: 700, currentTime: 525), "grens 70% en < 3 min over")
    check(!WatchedThreshold.reached(position: 0.8, duration: 6000, currentTime: 4800), "80% met 20 min over: niet gezien")
}

// MARK: Trakt-audit (Shared/Trakt/TraktRules.swift): gezien in Bingr komt in de Trakt-geschiedenis
do {
    let now = 1_000_000.0
    // zoeken zonder id: gevonden = versturen; netwerkfout verbruikt geen poging; pas na drie echte missers opgeven
    eq(TraktRules.unresolved(found: true, networkFailed: false, attempts: 0, watchedAt: now, now: now), .send, "wachtrij: gevonden")
    eq(TraktRules.unresolved(found: false, networkFailed: true, attempts: 5, watchedAt: now, now: now), .retryLater, "wachtrij: netwerkfout, later opnieuw")
    eq(TraktRules.unresolved(found: false, networkFailed: false, attempts: 0, watchedAt: now, now: now), .retryMiss, "wachtrij: 1e keer niet gevonden")
    eq(TraktRules.unresolved(found: false, networkFailed: false, attempts: 1, watchedAt: now, now: now), .retryMiss, "wachtrij: 2e keer niet gevonden")
    eq(TraktRules.unresolved(found: false, networkFailed: false, attempts: 2, watchedAt: now, now: now), .drop, "wachtrij: 3e keer niet gevonden, opgeven")
    eq(TraktRules.unresolved(found: false, networkFailed: true, attempts: 0, watchedAt: now - 15 * 86_400, now: now), .drop, "wachtrij: te oud")
    // stop-scrobble: gezien = minstens 85 (anders ziet Trakt een pauze); niet gezien = hooguit 79
    eq(TraktRules.scrobbleProgress(fraction: 0.72, isStop: true, watched: true), 85, "stop gezien bij 72%: 85")
    eq(TraktRules.scrobbleProgress(fraction: 0.97, isStop: true, watched: true), 97, "stop gezien bij 97%: blijft")
    eq(TraktRules.scrobbleProgress(fraction: 0.9, isStop: true, watched: false), 79, "stop niet gezien: 79")
    eq(TraktRules.scrobbleProgress(fraction: 0.5, isStop: false, watched: true), 50, "start/pauze: ongewijzigd")
    eq(TraktRules.scrobbleProgress(fraction: 1.5, isStop: false, watched: false), 100, "voortgang hooguit 100")
    // doorgeven vanuit de speler: niet elke 15 seconden, wel opnieuw kijken
    check(TraktRules.markAllowed(last: nil, now: now), "eerste keer mag")
    check(!TraktRules.markAllowed(last: now - 15, now: now), "binnen het venster niet nog eens")
    check(TraktRules.markAllowed(last: now - 5 * 3600, now: now), "na het venster weer")
    // antwoord van Trakt: added 0 telt niet als gelukt
    let b1 = TraktQueueEntry(op: .add, kind: .episode, tmdb: 1, imdb: nil, title: "Black Doves", year: 2024, season: 2, episode: 5, watchedAt: 1)
    let b2 = TraktQueueEntry(op: .add, kind: .episode, tmdb: 1, imdb: nil, title: "Black Doves", year: 2024, season: 2, episode: 6, watchedAt: 2)
    eq(TraktRules.unconfirmed(response: ["added": ["movies": 0, "episodes": 0]], batch: [b1, b2], alreadyNotFound: []).count, 2, "added 0: beide niet bevestigd")
    eq(TraktRules.unconfirmed(response: ["added": ["movies": 0, "episodes": 2]], batch: [b1, b2], alreadyNotFound: []).count, 0, "added 2: gelukt")
    eq(TraktRules.unconfirmed(response: [:], batch: [b1], alreadyNotFound: []).count, 0, "onbekend antwoord: niets beweren")
    eq(TraktRules.unconfirmed(response: ["added": ["episodes": 0]], batch: [b1, b2], alreadyNotFound: [b1]).count, 1, "al als not_found herkend: niet dubbel")
    // A5 en A6 kort na elkaar: twee aparte wachtrij-items, in één verzoek met beide afleveringen
    var q = TraktQueue()
    q.enqueue(b1); q.enqueue(b2)
    eq(q.entries.count, 2, "A5 en A6 blijven beide in de wachtrij")
    let eps = ((TraktQueue.body(q.due(now: 10))["shows"] as? [[String: Any]])?.first?["seasons"] as? [[String: Any]])?.first?["episodes"] as? [[String: Any]]
    eq(eps?.count, 2, "history-body bevat A5 en A6")
    // waarom er niets naar Trakt gaat
    eq(TraktRules.skip(everLinked: true, loggedIn: true, profileAllowed: true, scrobbleOn: true, entitled: true), .proceed, "skip: gewoon doorgaan")
    eq(TraktRules.skip(everLinked: false, loggedIn: false, profileAllowed: true, scrobbleOn: true, entitled: true), .silent, "skip: nooit gekoppeld, stil")
    eq(TraktRules.skip(everLinked: true, loggedIn: false, profileAllowed: true, scrobbleOn: true, entitled: true), .notLinked, "skip: eerder gekoppeld, nu niet ingelogd")
    eq(TraktRules.skip(everLinked: true, loggedIn: true, profileAllowed: true, scrobbleOn: false, entitled: true), .off, "skip: sync uit")
    eq(TraktRules.skip(everLinked: true, loggedIn: true, profileAllowed: true, scrobbleOn: true, entitled: false), .paused, "skip: geen Lifetime")
    eq(TraktRules.skip(everLinked: true, loggedIn: true, profileAllowed: false, scrobbleOn: true, entitled: true), .silent, "skip: ander profiel, stil")
    // serie met het jaar van het seizoen: precies één treffer op titel
    let hits = [("Black Doves", 2024), ("Black Dove", 1999)]
    check(TraktMatch.pickIgnoringYear(hits, title: "Black Doves", hitTitle: { $0.0 })?.1 == 2024, "serie zonder passend jaar: unieke titel")
    check(TraktMatch.pickIgnoringYear([("The Office", 2001), ("The Office", 2005)], title: "The Office", hitTitle: { $0.0 }) == nil, "twee treffers: geen keus")
    // gezien in de aftiteling (autoplay vóór 85%)
    check(WatchedThreshold.reached(position: 0.8, duration: 2700, currentTime: 2160, inCredits: true), "aftiteling telt als gezien")
    check(!WatchedThreshold.reached(position: 0.8, duration: 2700, currentTime: 2160, inCredits: false), "zonder aftiteling nog niet")
}

// MARK: build 157: Gratis en Lifetime aangepast (2 apparaten; Verder kijken, kinderprofielen, OpenSubtitles Lifetime)
do {
    // Gratis van de nieuwe server: alle nieuwe vlaggen uit
    let freeNew: [String: Any] = ["plan": "free",
        "limits": ["streams": 1, "devices": 2, "servers": 1],
        "features": ["stats": false, "now_watching": false, "trakt": false, "multi_server": false, "themes": false,
                     "continue_watching": false, "kids_profiles": false, "opensubtitles": false],
        "plans": ["free": ["streams": 1, "devices": 2, "servers": 1], "lifetime": ["streams": 3, "devices": 15, "servers": NSNull()] as [String: Any]] as [String: Any]]
    let f1 = FeatureFlags157.parse(freeNew)
    check(f1 != nil, "157: Gratis gelezen")
    eq(f1, FeatureFlags157(all: false), "157: Gratis = alles uit")
    // Lifetime van de nieuwe server: alles aan
    let lifeNew: [String: Any] = ["entitlements": ["plan": "lifetime",
        "features": ["stats": true, "now_watching": true, "trakt": true, "multi_server": true, "themes": true,
                     "continue_watching": true, "kids_profiles": true, "opensubtitles": true]] as [String: Any]]
    eq(FeatureFlags157.parse(lifeNew), FeatureFlags157(all: true), "157: Lifetime (genest onder entitlements) = alles aan")
    // oude server zonder de nieuwe vlaggen: Gratis = op slot, Lifetime = open
    let freeOld: [String: Any] = ["plan": "free", "features": ["stats": false, "now_watching": false, "trakt": false,
                                                              "multi_server": false, "themes": false]]
    let f2 = FeatureFlags157.parse(freeOld)
    eq(f2?.continueWatching, false, "157: oude server, Gratis: Verder kijken op slot")
    eq(f2?.kidsProfiles, false, "157: oude server, Gratis: kinderprofielen op slot")
    eq(f2?.openSubtitles, false, "157: oude server, Gratis: OpenSubtitles op slot")
    let lifeOld: [String: Any] = ["plan": "lifetime", "features": ["stats": true]]
    eq(FeatureFlags157.parse(lifeOld), FeatureFlags157(all: true), "157: oude server, Lifetime: alles open")
    // vlag die afwijkt van het abonnement (bijv. eigen instelling op de server) wint
    let mixed: [String: Any] = ["plan": "free", "features": ["opensubtitles": true]]
    eq(FeatureFlags157.parse(mixed)?.openSubtitles, true, "157: expliciete vlag wint")
    eq(FeatureFlags157.parse(mixed)?.continueWatching, false, "157: ontbrekende vlag volgt Gratis")
    // NSNumber als vlag
    eq(FeatureFlags157(json: ["kids_profiles": NSNumber(value: 1)], lifetime: false).kidsProfiles, true, "157: NSNumber 1 = aan")
    // geen abonnement in het antwoord: niets
    check(FeatureFlags157.parse(["features": [String: Any]()]) == nil, "157: zonder plan geen vlaggen")
    // onbekend abonnement telt als Lifetime (zoals voorheen: nooit iets op slot door een onbekende waarde)
    eq(FeatureFlags157.isLifetime(["plan": "pro"]), true, "157: onbekend abonnement = Lifetime")
    // 403 feature_locked zet alleen die vlag uit
    var f3 = FeatureFlags157(all: true)
    f3.lock("continue_watching"); f3.lock("kids_profiles"); f3.lock("opensubtitles"); f3.lock("onbekend")
    check(!f3.continueWatching && !f3.kidsProfiles && !f3.openSubtitles && f3.stats && f3.trakt && f3.themes,
          "157: feature_locked zet alleen die vlaggen uit")

    // standaardlimieten: Gratis 1/2/1, Lifetime 3/15/onbeperkt
    eq(PlanDefaults157.free, PlanDefaults157.Limits(streams: 1, devices: 2, servers: 1), "157: Gratis 1 scherm, 2 apparaten, 1 server")
    eq(PlanDefaults157.lifetime, PlanDefaults157.Limits(streams: 3, devices: 15, servers: nil), "157: Lifetime 3/15/onbeperkt")
    let pl = PlanDefaults157.plans(freeNew["plans"])
    eq(pl["free"]?.devices, 2, "157: plans Gratis 2 apparaten")
    check(pl["lifetime"]?.servers == nil && pl["lifetime"]?.devices == 15, "157: plans Lifetime null = onbeperkt")
    eq(PlanDefaults157.plans(nil)["free"]?.devices, 2, "157: zonder plans: Gratis 2 apparaten")
    eq(PlanDefaults157.plans(["lifetime": ["streams": 3]] as [String: Any])["free"]?.devices, 2, "157: plans zonder free: standaard 2")
    eq(PlanDefaults157.plans(["free": ["devices": "4"]] as [String: Any])["free"]?.devices, 4, "157: getal als tekst")

    // Verder kijken
    eq(ContinueWatching157.row(allowed: false, hasItems: true), .locked, "157: Gratis met voortgang: rij met slotje")
    eq(ContinueWatching157.row(allowed: false, hasItems: false), .hidden, "157: Gratis zonder voortgang: geen rij")
    eq(ContinueWatching157.row(allowed: true, hasItems: true), .items, "157: Lifetime: gewone rij")
    eq(ContinueWatching157.row(allowed: true, hasItems: false), .hidden, "157: Lifetime zonder voortgang: geen rij")
    check(ContinueWatching157.saveProgress(allowed: false), "157: Gratis: voortgang wel bewaard en gesynct")
    check(ContinueWatching157.resume(allowed: false), "157: Gratis: hervatten blijft werken")

    // Kinderprofielen
    eq(KidsProfiles157.edit(allowed: false, isKids: false), .lockedToCreate, "157: Gratis: nieuw kinderprofiel = slotje")
    eq(KidsProfiles157.edit(allowed: false, isKids: true), .readOnly, "157: Gratis: bestaand kinderprofiel alleen te lezen")
    eq(KidsProfiles157.edit(allowed: true, isKids: true), .editable, "157: Lifetime: kinderprofiel aan te passen")
    eq(KidsProfiles157.edit(allowed: true, isKids: false), .editable, "157: Lifetime: kinderprofiel te maken")
    check(!KidsProfiles157.savedKids(requested: true, allowed: false, wasKids: false), "157: Gratis: geen nieuw kinderprofiel bewaard")
    check(KidsProfiles157.savedKids(requested: false, allowed: false, wasKids: true), "157: Gratis: bestaand kinderprofiel blijft kinderprofiel")
    check(KidsProfiles157.savedKids(requested: true, allowed: true, wasKids: false), "157: Lifetime: kinderprofiel maken")
    check(!KidsProfiles157.savedKids(requested: false, allowed: true, wasKids: true), "157: Lifetime: kinderprofiel uitzetten")
    eq(KidsProfiles157.savedAgeLimit(requested: 16, allowed: false, wasKids: true, previous: 9), 9, "157: Gratis: leeftijd kinderprofiel ongewijzigd")
    eq(KidsProfiles157.savedAgeLimit(requested: 16, allowed: false, wasKids: false, previous: nil), 16, "157: Gratis: leeftijd gewoon profiel aan te passen")
    eq(KidsProfiles157.savedAgeLimit(requested: 6, allowed: true, wasKids: true, previous: 9), 6, "157: Lifetime: leeftijd kinderprofiel aan te passen")
    check(KidsProfiles157.filtered(isKids: true, allowed: false), "157: bestaand kinderprofiel blijft gefilterd bij Gratis")
    check(KidsProfiles157.filtered(isKids: true, allowed: true), "157: kinderprofiel gefilterd bij Lifetime")
    check(!KidsProfiles157.filtered(isKids: false, allowed: false), "157: gewoon profiel niet als kinderprofiel gefilterd")
    check(KidsProfiles157.canDelete(allowed: false), "157: kinderprofiel verwijderen mag altijd")
    // een bestaand kinderprofiel blijft na het lezen van een Gratis-antwoord gefilterd (de vlag raakt het profiel niet)
    let flagsFree = FeatureFlags157.parse(freeNew)!
    let kidsAfter = KidsProfiles157.savedKids(requested: false, allowed: flagsFree.kidsProfiles, wasKids: true)
    check(KidsProfiles157.filtered(isKids: kidsAfter, allowed: flagsFree.kidsProfiles), "157: kinderprofiel na Gratis-antwoord nog gefilterd")

    // OpenSubtitles
    check(!OpenSubtitles157.usable(allowed: false, signedIn: true), "157: Gratis: OpenSubtitles niet gebruikt")
    check(OpenSubtitles157.usable(allowed: true, signedIn: true), "157: Lifetime: OpenSubtitles met koppeling")
    check(!OpenSubtitles157.usable(allowed: true, signedIn: false), "157: Lifetime zonder koppeling: niet")
    check(OpenSubtitles157.keepConnection(allowed: false), "157: Gratis: koppeling blijft bewaard")
    check(OpenSubtitles157.streamSubtitles(allowed: false), "157: Gratis: ondertitels uit de stream blijven")
}

// MARK: build 158: start op Apple TV robuust bij onverwachte gegevens (geen crash, wel een terugval)
do {
    // sleutels uit de account-sync kunnen alles bevatten: een "jaar" dat bij ±1 zou overlopen gaf een crash
    let huge = "w:m:t:dune|\(Int.max)"
    let c1 = WatchKeys.candidates([huge, "w:s:t:x|\(Int.min)", "w:e:t:x|-5|1-2", "w:m:t:|", "w:m:t:", "w:e:t:a|b|c|d"])
    check(c1.contains(huge) && c1.count == 6, "158: kandidaten met een onmogelijk jaar: alleen de sleutel zelf")
    eq(WatchKeys.candidates(["w:m:t:dune|2021"]), ["w:m:t:dune|2021", "w:m:t:dune|2020", "w:m:t:dune|2022"], "158: gewoon jaar ±1 blijft")
    check(WatchKeys.matches(["w:m:t:dune|\(Int.max)"], keys: ["w:m:t:dune|\(Int.max)"]), "158: onmogelijk jaar: gewoon zoeken")
    check(WatchKeys.latestWins(present: [huge: 1], removed: [:], ownIDs: [], keys: [huge]), "158: latestWins met onmogelijk jaar")

    // titels van echte servers: lege, alleen tekens, haakjes zonder inhoud, alleen een jaartal
    let odd = ["", " ", "(", ")", "()", "[]", "[", "]", "(2021)", "[2021]", "|", "||", "|||NL|||", "- 2021", ":", "NL:", "NL: ",
               "┃NL┃", "x)", "(x", "((2021))", "Dune (", "Dune (20211)", "Dune (2021", "\u{1F3AC}", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} (2020)", "\u{0301}", "  -  ",
               "NL - ", "[4K] ", "| 2021", "Movie | ", "A|B|C|D|E|F|G|H", String(repeating: "|", count: 40)]
    for t in odd {
        let c = TitleRules154.clean(t)
        _ = WatchKeys.norm(t); _ = WatchKeys.norm(c.title)
        let keys = WatchKeys.movie(title: t, year: nil, tmdb: nil, imdb: nil)
        _ = WatchKeys.candidates(keys)
        _ = WatchKeys.showForms(title: t, year: Int.max, tmdb: "", imdb: "tt")
        _ = TitleRules154.extractYear(t)
        _ = TitleRules154.stripPrefixes(t)
    }
    check(true, "158: vreemde titels geven geen crash")
    eq(WatchKeys.yearPart(Int.max), 0, "158: onmogelijk jaar telt als 0")

    // abonnement: onverwachte waarden volgen het abonnement, geen crash
    let weird: [String: Any] = ["plan": "free", "limits": ["streams": "x", "devices": NSNull(), "servers": [1]],
                                "features": ["stats": "true", "trakt": NSNull(), "themes": [true], "opensubtitles": 1],
                                "plans": ["free": "x", "lifetime": ["devices": "15", "servers": NSNull()], "": [:]]]
    let fw = FeatureFlags157.parse(weird)
    check(fw != nil && fw?.stats == false && fw?.trakt == false && fw?.openSubtitles == true, "158: vreemde vlaggen volgen Gratis")
    let pw = PlanDefaults157.plans(weird["plans"])
    eq(pw["free"], PlanDefaults157.free, "158: onleesbaar plan Gratis = standaard")
    eq(pw["lifetime"]?.devices, 15, "158: apparaten als tekst gelezen")
    check(pw["lifetime"]?.servers == nil, "158: servers null = onbeperkt")
    check(FeatureFlags157.parse([:]) == nil && FeatureFlags157.parse(["plan": 3]) == nil, "158: geen abonnement in het antwoord")
    check(PlanDefaults157.plans(nil)["free"] == PlanDefaults157.free && PlanDefaults157.plans("x").count == 2, "158: plans ontbreekt")

    // Trakt-wachtrij: leeg, half geschreven of oud bestand → lege wachtrij en het bestand weg
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bingr-selftest-158-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for (i, raw) in ["", "{", "null", "[]", "{\"entries\":5}", "{\"entries\":[{\"op\":\"x\"}]}"].enumerated() {
        let u = dir.appendingPathComponent("q\(i).json")
        try? Data(raw.utf8).write(to: u)
        let q = TraktQueue.load(u)
        check(q.entries.isEmpty, "158: wachtrij uit onleesbaar bestand \(i) is leeg")
        check(!FileManager.default.fileExists(atPath: u.path), "158: onleesbaar wachtrijbestand \(i) weggehaald")
    }
    check(TraktQueue.load(dir.appendingPathComponent("bestaat-niet.json")).entries.isEmpty, "158: geen wachtrijbestand")
    var good = TraktQueue()
    good.enqueue(TraktQueueEntry(op: .add, kind: .movie, tmdb: 1, imdb: nil, title: "A", year: 2020, season: nil, episode: nil, watchedAt: 1))
    let gu = dir.appendingPathComponent("goed.json")
    good.save(gu)
    eq(TraktQueue.load(gu), good, "158: geldige wachtrij blijft")
    // aflevering zonder seizoen/nummer of zonder id's: niet in de body, geen crash
    let bad = [TraktQueueEntry(op: .add, kind: .episode, tmdb: 5, imdb: nil, title: nil, year: nil, season: nil, episode: 1, watchedAt: 0),
               TraktQueueEntry(op: .remove, kind: .episode, tmdb: nil, imdb: nil, title: "x", year: nil, season: 1, episode: 1, watchedAt: 0)]
    check(TraktQueue.body(bad).isEmpty, "158: onvolledige afleveringen niet naar Trakt")
    try? FileManager.default.removeItem(at: dir)
}

// MARK: build 158: UserDefaults klein (tvOS: hooguit 1 MB samen, anders stopt de app bij het openen), grote gegevens in bestanden
do {
    for k in ["account.stateMeta.v1", "photos.v1", "categories.account.v140", "watched.v1.6F1C2B9E-0000-4000-8000-000000000001",
              "discover.known", "discover.upcoming.nl.NL", "account.sourceExtras.v1", "custom.v1",
              "categories.v1.6F1C2B9E-0000-4000-8000-000000000001", "history.v1.6F1C2B9E-0000-4000-8000-000000000001", "progress.v1"] {
        check(DefaultsPolicy158.isFileKey(k), "158: \(k) in een bestand")
    }
    for k in ["lastPlaylistID", "categories.migrated.v140", "watched", "photos", "discoverX", "entitlements.themes", "player.engine"] {
        check(!DefaultsPolicy158.isFileKey(k), "158: \(k) blijft in UserDefaults")
    }
    check(DefaultsPolicy158.fitsInDefaults(size: 100 * 1024, others: 0), "158: 100 KB per sleutel mag")
    check(!DefaultsPolicy158.fitsInDefaults(size: 100 * 1024 + 1, others: 0), "158: meer dan 100 KB per sleutel niet")
    check(!DefaultsPolicy158.fitsInDefaults(size: 10, others: 900 * 1024), "158: samen niet boven 900 KB")
    check(DefaultsPolicy158.maxTotal < 1_048_576, "158: grens onder de 1 MB van tvOS")
    for k in ["a/b", "../x", ".", "", "watched.v1.ÄÖ|x", "discover.upcoming.nl.NL"] {
        eq(DefaultsPolicy158.key(fromFileName: DefaultsPolicy158.fileName(k)), k, "158: bestandsnaam heen en terug (\(k))")
        check(!DefaultsPolicy158.fileName(k).contains("/"), "158: geen / in de bestandsnaam (\(k))")
    }

    // de stand uit de log van Léon (tvOS 27): samen boven 1 MB
    let suite = "nl.lrvdlinden.bingr.selftest158.\(getpid())"
    let ud = UserDefaults(suiteName: suite)!
    ud.removePersistentDomain(forName: suite)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bingr-selftest-defaults-\(getpid())")
    try? FileManager.default.removeItem(at: dir)
    func blob(_ n: Int, _ seed: UInt8) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: $0) &+ seed }) }
    let log: [(String, Int)] = [("account.stateMeta.v1", 667_861), ("photos.v1", 234_785), ("categories.account.v140", 82_170),
                                ("watched.v1.6F1C2B9E-0000-4000-8000-000000000001", 69_142), ("discover.known", 21_542),
                                ("discover.upcoming.nl.NL", 19_607), ("account.sourceExtras.v1", 12_842), ("custom.v1", 12_155),
                                ("andere.grote.data", 150_000)]
    for (i, x) in log.enumerated() { ud.set(blob(x.1, UInt8(i)), forKey: x.0) }
    ud.set("ABC", forKey: "lastPlaylistID")
    ud.set(true, forKey: "entitlements.themes")
    let big = BigDefaults(defaults: ud, dir: dir, domain: suite)
    let moved = big.migrate()
    check(moved.contains("account.stateMeta.v1") && moved.contains("photos.v1") && moved.contains("andere.grote.data"), "158: grote sleutels verplaatst")
    check(big.defaultsBytes() <= DefaultsPolicy158.maxTotal, "158: na de migratie onder 900 KB (\(big.defaultsBytes()))")
    let dom = ud.persistentDomain(forName: suite) ?? [:]
    check(dom.allSatisfy { DefaultsPolicy158.size(of: $0.value) <= DefaultsPolicy158.maxPerKey }, "158: geen sleutel boven 100 KB in UserDefaults")
    check(dom.keys.allSatisfy { !DefaultsPolicy158.isFileKey($0) }, "158: bestandssleutels uit UserDefaults")
    for (i, x) in log.enumerated() { eq(big.data(forKey: x.0), blob(x.1, UInt8(i)), "158: \(x.0) na de migratie gelijk") }
    eq(ud.string(forKey: "lastPlaylistID"), "ABC", "158: kleine instelling blijft in UserDefaults")
    check(big.bool(forKey: "entitlements.themes") && ud.bool(forKey: "entitlements.themes"), "158: bool blijft leesbaar")
    eq(big.migrate(), [], "158: migratie één keer per start")

    // schrijven: een bestandssleutel nooit in UserDefaults, en elke andere grote waarde ook niet (de grens)
    big.set(blob(700_000, 9), forKey: "account.stateMeta.v1")
    check(ud.object(forKey: "account.stateMeta.v1") == nil, "158: stateMeta nooit in UserDefaults")
    big.set(blob(2_000_000, 7), forKey: "nog.groter")
    check(ud.object(forKey: "nog.groter") == nil && big.data(forKey: "nog.groter") == blob(2_000_000, 7), "158: 2 MB naar een bestand")
    for i in 0..<12 { big.set(blob(95_000, UInt8(i)), forKey: "veel.\(i)") }
    check(big.defaultsBytes() <= DefaultsPolicy158.maxTotal, "158: veel kleine sleutels samen onder 900 KB")
    for i in 0..<12 { eq(big.data(forKey: "veel.\(i)"), blob(95_000, UInt8(i)), "158: veel.\(i) leesbaar") }
    big.set("klein", forKey: "nog.groter")
    eq(big.string(forKey: "nog.groter"), "klein", "158: klein overschrijft het bestand")
    check(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(DefaultsPolicy158.fileName("nog.groter")).path), "158: oud bestand weg")
    // een sleutel die (nog) in UserDefaults staat, gaat bij het lezen naar een bestand
    ud.set(blob(500, 1), forKey: "history.v1.x")
    eq(big.data(forKey: "history.v1.x"), blob(500, 1), "158: history uit UserDefaults gelezen")
    check(ud.object(forKey: "history.v1.x") == nil, "158: history daarna uit UserDefaults")
    big.removeObject(forKey: "photos.v1")
    check(big.data(forKey: "photos.v1") == nil, "158: verwijderen")
    // na een herstart (nieuwe instantie) staat alles er nog; een gewist cachemap = gewoon leeg (opnieuw uit het account)
    let again = BigDefaults(defaults: ud, dir: dir, domain: suite)
    eq(again.data(forKey: "account.stateMeta.v1"), blob(700_000, 9), "158: na herstart uit het bestand")
    try? FileManager.default.removeItem(at: dir)
    let wiped = BigDefaults(defaults: ud, dir: dir, domain: suite)
    check(wiped.data(forKey: "account.stateMeta.v1") == nil, "158: cache gewist: leeg, geen crash")
    wiped.set(blob(10, 1), forKey: "account.stateMeta.v1")
    eq(wiped.data(forKey: "account.stateMeta.v1"), blob(10, 1), "158: na wissen weer te schrijven")
    ud.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: dir)
}

// MARK: build 160: beoordelingsprompt (eerste keer na 4 uur, daarna hooguit eens per week, alleen op een rustig moment)
do {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let hour: TimeInterval = 3600, day: TimeInterval = 24 * 3600
    var calm = ReviewConditions160()
    calm.serverCount = 1
    check(calm.blockers.isEmpty, "160: rustig moment met één server: geen blokkade (\(calm.blockers))")
    func ask(_ now: Date, _ first: Date?, _ last: Date?, _ c: ReviewConditions160 = calm) -> Bool {
        ReviewPolicy160.shouldAsk(now: now, firstUse: first, lastAsked: last, conditions: c)
    }
    // eerste keer: pas na 4 uur
    check(!ask(t0, t0, nil), "160: meteen na het eerste gebruik nee")
    check(!ask(t0 + 4 * hour - 1, t0, nil), "160: net onder 4 uur nee")
    check(!ask(t0 + 3 * hour, t0, nil), "160: na 3 uur nee")
    check(ask(t0 + 4 * hour, t0, nil), "160: precies 4 uur ja")
    check(ask(t0 + 30 * day, t0, nil), "160: lang na het eerste gebruik ja")
    check(!ask(t0 + 30 * day, nil, nil), "160: eerste gebruik onbekend nee")
    // daarna hooguit eens per 7 dagen
    let asked = t0 + 5 * hour
    check(!ask(asked + 1, t0, asked), "160: vlak na de vorige keer nee")
    check(!ask(asked + 6 * day, t0, asked), "160: na 6 dagen nee")
    check(!ask(asked + 7 * day - 1, t0, asked), "160: net onder 7 dagen nee")
    check(ask(asked + 7 * day, t0, asked), "160: na 7 dagen ja")
    check(ask(asked + 40 * day, t0, asked), "160: na 40 dagen ja")
    // elke blokkerende toestand: nee (ook als de tijd wel goed is)
    let later = t0 + 10 * day
    let blocking: [(String, (inout ReviewConditions160) -> Void)] = [
        ("SmokeMode/ScreenshotMode", { $0.specialMode = true }),
        ("app op de achtergrond", { $0.appActive = false }),
        ("intro, inloggen of Wie kijkt er?", { $0.inMain = false }),
        ("ander tabblad dan Home", { $0.onHome = false }),
        ("vergrendeld (pincode)", { $0.locked = true }),
        ("speler open", { $0.playing = true }),
        ("beeld-in-beeld", { $0.pip = true }),
        ("kinderprofiel", { $0.kidsProfile = true }),
        ("blad of foutmelding open", { $0.presenting = true }),
        ("nul servers", { $0.serverCount = 0 }),
    ]
    for (name, apply) in blocking {
        var c = calm
        apply(&c)
        check(!c.blockers.isEmpty, "160: \(name) blokkeert")
        check(!ask(later, t0, nil, c), "160: \(name) nee")
        check(!ask(later, t0, t0 + 1 * day, c), "160: \(name) nee (ook na 7 dagen)")
    }
    var none = calm; none.serverCount = 0
    eq(none.blockers, ["noServer"], "160: nul servers is de enige blokkade")
    var many = calm; many.serverCount = 3
    check(ask(later, t0, nil, many), "160: meerdere servers ja")
    var all = ReviewConditions160(specialMode: true, appActive: false, inMain: false, onHome: false, locked: true,
                                  playing: true, pip: true, kidsProfile: true, serverCount: 0, presenting: true)
    eq(all.blockers.count, 10, "160: alle tien blokkades")
    all = calm
    check(ask(later, t0, nil, all), "160: na terugzetten weer rustig")
    // klok teruggezet: tijdstippen in de toekomst gelden als nu (niet voor altijd weg)
    let n = ReviewPolicy160.normalize(now: t0, firstUse: t0 + 2 * day, lastAsked: t0 + 300 * day)
    check(n.changed && n.firstUse == t0 && n.lastAsked == t0, "160: toekomst wordt nu")
    let same = ReviewPolicy160.normalize(now: t0, firstUse: t0 - day, lastAsked: nil)
    check(!same.changed && same.firstUse == t0 - day && same.lastAsked == nil, "160: verleden blijft")
    // opslag: per apparaat in UserDefaults, eerste gebruik één keer
    let suite = "selftest.review160.\(UUID().uuidString)"
    let ud = UserDefaults(suiteName: suite)!
    let rs = ReviewStore160(defaults: ud)
    check(rs.firstUse == nil && rs.lastAsked == nil, "160: leeg begin")
    check(!rs.shouldAsk(now: later, conditions: calm), "160: zonder eerste gebruik nee")
    eq(rs.recordFirstUseIfNeeded(now: t0), t0, "160: eerste gebruik bewaard")
    eq(rs.recordFirstUseIfNeeded(now: later), t0, "160: eerste gebruik niet overschreven")
    check(!rs.shouldAsk(now: t0 + 2 * hour, conditions: calm), "160: opslag: na 2 uur nee")
    check(rs.shouldAsk(now: t0 + 4 * hour, conditions: calm), "160: opslag: na 4 uur ja")
    rs.markAsked(now: t0 + 4 * hour)
    check(!rs.shouldAsk(now: t0 + 4 * hour + 3 * day, conditions: calm), "160: opslag: binnen een week nee")
    check(rs.shouldAsk(now: t0 + 4 * hour + 7 * day, conditions: calm), "160: opslag: na een week ja")
    rs.markAsked(now: t0 + 900 * day)
    rs.normalize(now: t0 + 10 * day)
    eq(rs.lastAsked, t0 + 10 * day, "160: opslag: toekomst teruggezet")
    let dom = ud.persistentDomain(forName: suite) ?? [:]
    check(dom.allSatisfy { DefaultsPolicy158.size(of: $0.value) <= 16 }, "160: alleen kleine waarden")
    eq(Set(dom.keys), [ReviewStore160.firstUseKey, ReviewStore160.lastAskedKey], "160: alleen de twee sleutels")
    ud.removePersistentDomain(forName: suite)
}

// MARK: build 164: tv-gids (dagbalk, NU, instelling live voorbeeld, stilstaande beelden)
do {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
    let today = cal.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 12, minute: 41))!
    let start = cal.startOfDay(for: today)
    // dagbalk
    eq(GuideDays164.daysBack(catchupDays: []), 1, "164: zonder terugkijken alleen gisteren")
    eq(GuideDays164.daysBack(catchupDays: [0, 0]), 1, "164: terugkijken 0 = gisteren")
    eq(GuideDays164.daysBack(catchupDays: [3, 7, 0]), 7, "164: grootste aantal terugkijkdagen")
    eq(GuideDays164.daysBack(catchupDays: [400]), GuideDays164.maxBack, "164: begrensd")
    let d1 = GuideDays164.days(today: today, catchupDays: [], calendar: cal)
    eq(d1.count, 9, "164: gisteren t/m 7 dagen vooruit = 9 pillen")
    eq(d1[1], start, "164: vandaag op index 1")
    eq(d1.first, cal.date(byAdding: .day, value: -1, to: start), "164: eerste = gisteren")
    eq(d1.last, cal.date(byAdding: .day, value: 7, to: start), "164: laatste = +7")
    let d3 = GuideDays164.days(today: today, catchupDays: [3], calendar: cal)
    eq(d3.count, 11, "164: met 3 terugkijkdagen 11 pillen")
    eq(d3[3], start, "164: vandaag op index 3")
    eq(GuideDays164.label(d1[0], today: today, calendar: cal), .yesterday, "164: label gisteren")
    eq(GuideDays164.label(d1[1].addingTimeInterval(3600 * 23), today: today, calendar: cal), .today, "164: label vandaag")
    eq(GuideDays164.label(d1[2], today: today, calendar: cal), .tomorrow, "164: label morgen")
    eq(GuideDays164.label(d1[5], today: today, calendar: cal), .other, "164: label andere dag")
    // zomertijd: de dag van de wintertijd (25-10-2026) is 25 uur, toch één pil per dag
    let dst = cal.date(from: DateComponents(year: 2026, month: 10, day: 26, hour: 9))!
    let dd = GuideDays164.days(today: dst, catchupDays: [], calendar: cal)
    eq(cal.component(.day, from: dd[0]), 25, "164: zomertijd: gisteren = 25")
    check(dd.allSatisfy { cal.component(.hour, from: $0) == 0 }, "164: zomertijd: elke dag om 0:00")
    let w = GuideDays164.window(dd[0], calendar: cal)
    eq(w.to.timeIntervalSince(w.from), 25 * 3600, "164: dag van de wintertijd is 25 uur")

    // programmastatus
    let n = today
    eq(GuideState164.of(start: n.addingTimeInterval(-600), end: n.addingTimeInterval(600), now: n, catchupDays: 0), .now, "164: nu")
    eq(GuideState164.of(start: n.addingTimeInterval(-600), end: n, now: n, catchupDays: 0), .past(replay: false), "164: net afgelopen, geen terugkijken")
    eq(GuideState164.of(start: n.addingTimeInterval(-3600), end: n.addingTimeInterval(-60), now: n, catchupDays: 2), .past(replay: true), "164: voorbij met terugkijken")
    eq(GuideState164.of(start: n.addingTimeInterval(-3 * 86400), end: n.addingTimeInterval(-3 * 86400 + 60), now: n, catchupDays: 2), .past(replay: false), "164: te lang geleden")
    eq(GuideState164.of(start: n, end: n.addingTimeInterval(60), now: n, catchupDays: 0), .now, "164: begint precies nu")
    eq(GuideState164.of(start: n.addingTimeInterval(60), end: n.addingTimeInterval(600), now: n, catchupDays: 5), .future, "164: later")

    // NU-index (binair zoeken), ook met gaten en overlap
    let s0 = (0..<10).map { n.addingTimeInterval(Double($0 - 5) * 1800) }
    let e0 = s0.map { $0.addingTimeInterval(1800) }
    eq(GuideNow164.index(starts: s0, ends: e0, now: n), 5, "164: NU-index")
    eq(GuideNow164.index(starts: s0, ends: e0, now: n.addingTimeInterval(1799)), 5, "164: NU-index vlak voor het einde")
    eq(GuideNow164.index(starts: s0, ends: e0, now: n.addingTimeInterval(1800)), 6, "164: NU-index volgende")
    eq(GuideNow164.index(starts: [], ends: [], now: n), nil, "164: lege gids")
    eq(GuideNow164.index(starts: s0, ends: e0, now: n.addingTimeInterval(86400)), nil, "164: na het einde van de gids")
    var gapE = e0; gapE[5] = s0[5].addingTimeInterval(60)
    eq(GuideNow164.index(starts: s0, ends: gapE, now: n.addingTimeInterval(120)), nil, "164: gat in de gids: geen NU")
    eq(GuideNow164.scrollTarget(starts: s0, ends: gapE, now: n.addingTimeInterval(120)), 6, "164: gat: scrollen naar het volgende")
    eq(GuideNow164.scrollTarget(starts: s0, ends: e0, now: n.addingTimeInterval(86400)), 9, "164: na het einde: het laatste")
    eq(GuideNow164.scrollTarget(starts: s0, ends: e0, now: n), 5, "164: scrollen naar NU")
    var ovE = e0; ovE[4] = s0[4].addingTimeInterval(3 * 1800)   // lang programma dat over NU heen loopt
    eq(GuideNow164.index(starts: s0, ends: ovE, now: n), 4, "164: overlap: het eerste dat nu loopt")
    eq(GuideNow164.index(starts: [n], ends: [n], now: n), nil, "164: programma zonder duur")
    eq(GuideNow164.index(starts: [n], ends: [], now: n), nil, "164: ongelijke lijsten")

    // kolom op de Apple TV: 2 eerder, NU, 4 later
    let sl = GuideNow164.columnSlice(count: 10, nowIndex: 5, firstFuture: 6)
    eq(sl.before, 3..<5, "164: kolom: 2 eerder"); eq(sl.now, 5, "164: kolom: NU"); eq(sl.after, 6..<10, "164: kolom: 4 later")
    let sl0 = GuideNow164.columnSlice(count: 3, nowIndex: 0, firstFuture: 1)
    eq(sl0.before, 0..<0, "164: kolom: NU als eerste"); eq(sl0.after, 1..<3, "164: kolom: minder dan 4 later")
    let slN = GuideNow164.columnSlice(count: 8, nowIndex: nil, firstFuture: 3)
    eq(slN.now, nil, "164: kolom zonder NU"); eq(slN.before, 1..<3, "164: kolom zonder NU: eerder"); eq(slN.after, 3..<7, "164: kolom zonder NU: later")
    let slE = GuideNow164.columnSlice(count: 0, nowIndex: nil, firstFuture: nil)
    check(slE.before.isEmpty && slE.after.isEmpty && slE.now == nil, "164: lege kolom")
    let slP = GuideNow164.columnSlice(count: 4, nowIndex: nil, firstFuture: nil)
    eq(slP.before, 2..<4, "164: kolom: alles voorbij"); check(slP.after.isEmpty, "164: kolom: alles voorbij, niets later")

    eq(GuideNow164.progress(start: n.addingTimeInterval(-600), end: n.addingTimeInterval(600), now: n), 0.5, "164: voortgang")
    eq(GuideNow164.progress(start: n, end: n, now: n), 0, "164: voortgang zonder duur")
    eq(GuideNow164.progress(start: n.addingTimeInterval(-60), end: n.addingTimeInterval(-30), now: n), 1, "164: voortgang voorbij")
    eq(GuideNow164.minutesLeft(end: n.addingTimeInterval(14 * 60 - 10), now: n), 14, "164: nog 14 min")
    eq(GuideNow164.minutesLeft(end: n.addingTimeInterval(5), now: n), 1, "164: nog 1 min")
    eq(GuideNow164.minutesLeft(end: n.addingTimeInterval(-5), now: n), 0, "164: afgelopen")

    // instelling
    eq(GuidePreviewMode164.resolve(stored: nil, legacyPreview: nil), .wifi, "164: standaard alleen wifi")
    eq(GuidePreviewMode164.resolve(stored: nil, legacyPreview: true), .wifi, "164: oude schakelaar aan = alleen wifi")
    eq(GuidePreviewMode164.resolve(stored: nil, legacyPreview: false), .never, "164: oude schakelaar uit = nooit")
    eq(GuidePreviewMode164.resolve(stored: "always", legacyPreview: false), .always, "164: eigen keuze wint")
    eq(GuidePreviewMode164.resolve(stored: "onzin", legacyPreview: nil), .wifi, "164: onbekende waarde = standaard")
    check(GuidePreviewMode164.wifi.autoStart(isTV: false, cellular: false), "164: wifi: op wifi vanzelf")
    check(!GuidePreviewMode164.wifi.autoStart(isTV: false, cellular: true), "164: wifi: op mobiel niet vanzelf")
    check(GuidePreviewMode164.wifi.autoStart(isTV: true, cellular: true), "164: wifi: tv altijd aan")
    check(GuidePreviewMode164.always.autoStart(isTV: false, cellular: true), "164: altijd: ook op mobiel")
    check(!GuidePreviewMode164.never.autoStart(isTV: true, cellular: false), "164: nooit: ook niet op tv")
    check(GuidePreviewMode164.wifi.allowsTap && !GuidePreviewMode164.never.allowsTap, "164: tik op mobiel mag, behalve bij nooit")

    // stilstaande beelden
    check(GuideStillPolicy164.isFresh(savedAt: n.addingTimeInterval(-29 * 60), now: n), "164: beeld van 29 min vers")
    check(GuideStillPolicy164.isFresh(savedAt: n.addingTimeInterval(-30 * 60), now: n), "164: precies 30 min vers")
    check(!GuideStillPolicy164.isFresh(savedAt: n.addingTimeInterval(-31 * 60), now: n), "164: 31 min te oud")
    check(!GuideStillPolicy164.isFresh(savedAt: n.addingTimeInterval(3600), now: n), "164: ver in de toekomst telt niet")
    eq(GuideStillPolicy164.pick(isLive: true, stillSavedAt: nil, now: n), .live, "164: live wint")
    eq(GuideStillPolicy164.pick(isLive: false, stillSavedAt: n.addingTimeInterval(-60), now: n), .still, "164: vers beeld")
    eq(GuideStillPolicy164.pick(isLive: false, stillSavedAt: n.addingTimeInterval(-3600), now: n), .logo, "164: oud beeld = logo")
    eq(GuideStillPolicy164.pick(isLive: false, stillSavedAt: nil, now: n), .logo, "164: geen beeld = logo")
    check(GuideStillPolicy164.shouldSave(lastSavedAt: nil, now: n), "164: eerste beeld bewaren")
    check(!GuideStillPolicy164.shouldSave(lastSavedAt: n.addingTimeInterval(-10), now: n), "164: niet elke paar seconden")
    check(GuideStillPolicy164.shouldSave(lastSavedAt: n.addingTimeInterval(-61), now: n), "164: na een minuut weer")
    let many = (0..<205).map { (key: "k\($0)", savedAt: n.addingTimeInterval(Double($0))) }
    let gone = GuideStillPolicy164.evict(many.shuffled())
    eq(gone.count, 5, "164: 205 beelden: 5 weg")
    eq(Set(gone), Set((0..<5).map { "k\($0)" }), "164: de oudste eerst weg")
    eq(GuideStillPolicy164.evict(Array(many.prefix(200))).count, 0, "164: 200 beelden blijven")
    let f1 = GuideStillPolicy164.fileName(for: "ABC|npo1")
    eq(f1, GuideStillPolicy164.fileName(for: "abc|NPO1"), "164: bestandsnaam hoofdletterongevoelig")
    check(f1 != GuideStillPolicy164.fileName(for: "abc|npo2"), "164: andere zender, andere naam")
    check(f1.count == 20 && f1.hasSuffix(".jpg"), "164: korte vaste naam (\(f1))")
    check(!GuideStillPolicy164.fileName(for: "../../x|/etc").contains("/"), "164: geen pad in de naam")
    // audiosessie van het voorbeeld
    eq(GuideAudio164.category(preview: true, soundOn: false, fullscreen: false), .ambient, "164: gedempt voorbeeld = ambient")
    eq(GuideAudio164.category(preview: true, soundOn: true, fullscreen: false), .playback, "164: geluid aan = playback")
    eq(GuideAudio164.category(preview: true, soundOn: false, fullscreen: true), .playback, "164: volledig scherm = playback")
    eq(GuideAudio164.category(preview: false, soundOn: false, fullscreen: false), .playback, "164: gewoon afspelen = playback")
}

// MARK: build 166: dagbalk alleen met dagen waarvoor er gids-info is
do {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
    let today = cal.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 12, minute: 41))!
    let start = cal.startOfDay(for: today)
    func day(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: start)! }
    func at(_ n: Int, _ h: Int) -> Date { day(n).addingTimeInterval(Double(h) * 3600) }
    /// programma's van een uur op de gegeven (dag, uur)-paren
    func sample(_ slots: [(Int, Int)], catchup: Int = 0) -> GuideSample166 {
        let s = slots.map { at($0.0, $0.1) }.sorted()
        return GuideSample166(starts: s, ends: s.map { $0.addingTimeInterval(3600) }, catchupDays: catchup)
    }
    let cands = GuideDays164.days(today: today, catchupDays: [7], calendar: cal)   // -7 … +7

    // hasProgram
    let a = sample([(0, 10), (0, 11), (1, 9)])
    check(a.hasProgram(from: day(0), to: day(1)), "166: programma vandaag")
    check(a.hasProgram(from: day(1), to: day(2)), "166: programma morgen")
    check(!a.hasProgram(from: day(2), to: day(3)), "166: overmorgen niets")
    check(!a.hasProgram(from: day(-1), to: day(0)), "166: gisteren niets")
    let long = GuideSample166(starts: [at(-1, 20)], ends: [at(0, 6)], catchupDays: 0)
    check(long.hasProgram(from: day(0), to: day(1)), "166: nachtprogramma loopt door in vandaag")
    check(!GuideSample166(starts: [], ends: [], catchupDays: 0).hasProgram(from: day(0), to: day(1)), "166: lege gids")
    check(!GuideSample166(starts: [at(0, 1)], ends: [], catchupDays: 0).hasProgram(from: day(0), to: day(1)), "166: ongelijke lijsten")
    let edge = sample([(1, 0)])
    check(!edge.hasProgram(from: day(0), to: day(1)), "166: begint precies om middernacht = volgende dag")
    let dense = sample((0..<24).map { (0, $0) } + [(1, 0)])
    check(dense.hasProgram(from: day(0), to: day(1)), "166: volle dag")

    // dagen
    eq(GuideAvailableDays166.days(candidates: cands, today: today, samples: [], calendar: cal), [start],
       "166: zonder gids alleen vandaag")
    eq(GuideAvailableDays166.days(candidates: cands, today: today, samples: [a], calendar: cal), [start, day(1)],
       "166: vandaag en morgen")
    eq(GuideAvailableDays166.days(candidates: cands, today: today, samples: [sample([(3, 10)])], calendar: cal), [start, day(3)],
       "166: vandaag staat er altijd, ook zonder programma")
    // verleden zonder terugkijken weg, met terugkijken erbij
    let past = sample([(-1, 10), (-3, 10), (0, 10)])
    eq(GuideAvailableDays166.days(candidates: cands, today: today, samples: [past], calendar: cal), [start],
       "166: gisteren zonder terugkijken weg")
    var pastCU = past; pastCU.catchupDays = 2
    eq(GuideAvailableDays166.days(candidates: cands, today: today, samples: [pastCU], calendar: cal), [day(-1), start],
       "166: gisteren met terugkijken, 3 dagen terug buiten het terugkijken")
    pastCU.catchupDays = 7
    eq(GuideAvailableDays166.days(candidates: cands, today: today, samples: [pastCU], calendar: cal), [day(-3), day(-1), start],
       "166: verder terug met genoeg terugkijkdagen")
    // terugkijken van de ene zender, gids van de andere: telt niet
    eq(GuideAvailableDays166.days(candidates: cands, today: today,
                                  samples: [sample([(-1, 10)]), sample([(0, 9)], catchup: 7)], calendar: cal), [start],
       "166: gids en terugkijken bij dezelfde zender")
    // steekproef: alleen de eerste 50
    let many = Array(repeating: sample([(0, 9)]), count: GuideAvailableDays166.sampleSize) + [sample([(2, 9)])]
    eq(GuideAvailableDays166.days(candidates: cands, today: today, samples: many, calendar: cal), [start],
       "166: zender 51 telt niet mee")
    // vandaag niet in de kandidaten: toch op zijn plek
    eq(GuideAvailableDays166.days(candidates: [day(1)], today: today, samples: [a], calendar: cal), [start, day(1)],
       "166: vandaag toegevoegd")
    // volgorde blijft oud → nieuw
    let all = GuideAvailableDays166.days(candidates: cands, today: today, samples: [sample((-7...7).map { ($0, 12) }, catchup: 7)], calendar: cal)
    eq(all, cands, "166: alle dagen met gids blijven, op volgorde")
    // gekozen dag houden
    eq(GuideAvailableDays166.keep(day(1), in: [start, day(1)], today: today, calendar: cal), day(1), "166: dag blijft")
    eq(GuideAvailableDays166.keep(day(4), in: [start, day(1)], today: today, calendar: cal), start, "166: dag weg = vandaag")
    eq(GuideAvailableDays166.keep(at(1, 15), in: [start, day(1)], today: today, calendar: cal), day(1), "166: tijd binnen de dag")
}

// MARK: build 167: alleen Lifetime (access, aankondiging, knoppen, stream_start, apple_verify)
do {
    let cut = ISODate167.parse("2026-12-07T00:00:00+01:00")!
    eq(cut.timeIntervalSince1970, 1796598000, "167: ISO-tijd met offset")
    eq(ISODate167.parse("2026-12-06T23:00:00Z"), cut, "167: ISO-tijd in UTC")
    eq(ISODate167.parse("2026-12-06T23:00:00.000Z"), cut, "167: ISO-tijd met fracties")
    eq(ISODate167.parse("2026-12-07 00:00:00+01"), cut, "167: Postgres-tijd")
    eq(ISODate167.parse(nil), nil as Date?, "167: geen tijd")
    eq(ISODate167.parse(""), nil as Date?, "167: lege tijd")
    eq(ISODate167.parse("morgen"), nil as Date?, "167: onzin")

    eq(Access167.parse("activate"), .activate, "167: access activate")
    eq(Access167.parse("ACTIVATE"), .activate, "167: hoofdletters")
    eq(Access167.parse("full"), .full, "167: access full")
    eq(Access167.parse(nil), .full, "167: oudere server = full")
    eq(Access167.parse("iets"), .full, "167: onbekend = full")

    let loRaw: [String: Any] = ["enabled": true, "announced": true, "cutover_at": "2026-12-07T00:00:00+01:00",
                                    "code": "BINGR-7K2Q-9FXM", "code_valid_until": "2026-12-07T00:00:00+01:00",
                                    "discount_pct": 30, "trial_until": NSNull()]
    let lo = LifetimeOnly167.parse(loRaw)
    check(lo != nil, "167: lifetime_only gelezen")
    eq(lo?.cutoverAt, cut, "167: cutover_at")
    eq(lo?.trialUntil, nil as Date?, "167: geen proefperiode")
    eq(lo?.announced, true, "167: announced")
    check(LifetimeOnly167.parse(["enabled": false]) == nil, "167: uit = geen blok")
    check(LifetimeOnly167.parse(nil) == nil, "167: zonder blok")
    // de code wordt nooit bewaard: ook niet in de opgeslagen stand
    let enc = String(data: try! JSONEncoder().encode(lo!), encoding: .utf8)!
    check(!enc.contains("BINGR-") && !enc.lowercased().contains("code") && !enc.contains("discount"), "167: geen code of korting in de cache (\(enc))")
    eq(try! JSONDecoder().decode(LifetimeOnly167.self, from: enc.data(using: .utf8)!), lo!, "167: cache heen en terug")

    let iapOn: [String: Any] = ["apple": true, "product_id": "nl.lrvdlinden.bingr.lifetime"]
    let iapOther: [String: Any] = ["apple": true, "product_id": "iets.anders"]
    eq(IAP167.parse(iapOn).apple, true, "167: iap aan")
    eq(IAP167.parse(["apple": true]).apple, true, "167: iap aan zonder product-id")
    eq(IAP167.parse(iapOther).apple, false, "167: ander product = uit")
    eq(IAP167.parse(["apple": false]).apple, false, "167: iap uit")
    eq(IAP167.parse(nil).apple, false, "167: oudere server = uit")

    check(EUStorefront167.contains("NLD") && EUStorefront167.contains("deu") && EUStorefront167.contains("FR"), "167: EU-storefronts")
    check(!EUStorefront167.contains("USA") && !EUStorefront167.contains("GBR") && !EUStorefront167.contains("CHE")
          && !EUStorefront167.contains("NOR") && !EUStorefront167.contains(nil) && !EUStorefront167.contains(""), "167: buiten de EU")
    eq(EUStorefront167.alpha3.count, 27, "167: 27 EU-landen (alpha-3)")
    eq(EUStorefront167.alpha2.count, 27, "167: 27 EU-landen (alpha-2)")
    check(EUStorefront167.linkAvailable(serverFlag: true, canOpen: true, storefront: "NLD"), "167: EU-link: alles in orde")
    check(!EUStorefront167.linkAvailable(serverFlag: false, canOpen: true, storefront: "NLD"), "167: EU-link: flag uit")
    check(!EUStorefront167.linkAvailable(serverFlag: true, canOpen: false, storefront: "NLD"), "167: EU-link: geen entitlement")
    check(!EUStorefront167.linkAvailable(serverFlag: true, canOpen: true, storefront: "USA"), "167: EU-link: buiten de EU")

    let before = cut.addingTimeInterval(-86400), after = cut.addingTimeInterval(3600)
    let free = LifetimeState167(isLifetime: false, access: .full, lifetimeOnly: lo, iap: IAP167(apple: true))
    eq(LifetimeUI167.announcement(free, now: before), .cutover(cut), "167: kaart vóór de overgang")
    eq(LifetimeUI167.announcement(free, now: after), nil, "167: geen kaart na de overgang")
    var notYet = free; notYet.lifetimeOnly?.announced = false
    eq(LifetimeUI167.announcement(notYet, now: before), nil, "167: nog niet aangekondigd")
    var life = free; life.isLifetime = true
    eq(LifetimeUI167.announcement(life, now: before), nil, "167: Lifetime ziet geen kaart")
    var off = free; off.lifetimeOnly = nil
    eq(LifetimeUI167.announcement(off, now: before), nil, "167: overgang uit = geen kaart")
    var trial = free; trial.lifetimeOnly?.trialUntil = cut.addingTimeInterval(7 * 86400)
    eq(LifetimeUI167.announcement(trial, now: after), .trial(cut.addingTimeInterval(7 * 86400)), "167: proefperiode na de overgang")
    eq(LifetimeUI167.announcement(trial, now: cut.addingTimeInterval(8 * 86400)), nil, "167: proefperiode voorbij")
    var act = free; act.access = .activate
    eq(LifetimeUI167.announcement(act, now: after), nil, "167: geen kaart op het activatiescherm")

    check(LifetimeUI167.showActivate(act), "167: activate = scherm")
    check(!LifetimeUI167.showActivate(free), "167: full = geen scherm")
    var actLife = act; actLife.isLifetime = true
    check(!LifetimeUI167.showActivate(actLife), "167: Lifetime nooit op het activatiescherm")
    check(!LifetimeUI167.showActivate(LifetimeState167(isLifetime: true)), "167: onbekend = geen scherm")

    eq(LifetimeUI167.activateButtons(act, productLoaded: true, euLinkAvailable: false),
       .init(buy: true, restore: true, euLink: false, notActivatedOnly: false), "167: koopknop met iap en product")
    eq(LifetimeUI167.activateButtons(act, productLoaded: false, euLinkAvailable: false),
       .init(buy: false, restore: true, euLink: false, notActivatedOnly: true), "167: product niet geladen")
    var noIAP = act; noIAP.iap = IAP167(apple: false)
    eq(LifetimeUI167.activateButtons(noIAP, productLoaded: true, euLinkAvailable: true),
       .init(buy: false, restore: true, euLink: false, notActivatedOnly: true), "167: zonder iap en flag: alleen niet geactiveerd")
    var eu = noIAP; eu.linkEUApple = true
    eq(LifetimeUI167.activateButtons(eu, productLoaded: false, euLinkAvailable: true),
       .init(buy: false, restore: true, euLink: true, notActivatedOnly: false), "167: alleen de EU-link")
    eq(LifetimeUI167.activateButtons(eu, productLoaded: false, euLinkAvailable: false),
       .init(buy: false, restore: true, euLink: false, notActivatedOnly: true), "167: flag aan maar canOpen niet")

    check(LifetimeUI167.showBuy(free, productLoaded: true), "167: Instellingen: koopknop")
    check(!LifetimeUI167.showBuy(free, productLoaded: false), "167: Instellingen: zonder product geen koopknop")
    check(!LifetimeUI167.showBuy(life, productLoaded: true), "167: Lifetime: geen koopknop")
    check(!LifetimeUI167.showBuy(noIAP, productLoaded: true), "167: zonder iap geen koopknop")
    check(LifetimeUI167.showRestore(free) && !LifetimeUI167.showRestore(noIAP) && !LifetimeUI167.showRestore(life), "167: Herstel alleen met iap op gratis")
    eq(LifetimeUI167.freeUntil(free), cut, "167: Gratis tot <datum>")
    eq(LifetimeUI167.freeUntil(off), nil as Date?, "167: overgang uit = gewoon Gratis")

    eq(StreamStart167.outcome(status: 403, error: "activation_required"), .activation, "167: 403 activation_required")
    eq(StreamStart167.outcome(status: 403, error: "stream_limit"), .limit, "167: 403 stream_limit")
    eq(StreamStart167.outcome(status: 403, error: nil), .limit, "167: 403 zonder fout = limiet (zoals voorheen)")
    eq(StreamStart167.outcome(status: 200, error: nil), .ok, "167: 200")
    eq(StreamStart167.outcome(status: 500, error: nil), .offline, "167: 500 = doorspelen")
    eq(StreamStart167.outcome(status: nil, error: nil), .offline, "167: geen antwoord")

    eq(AppleVerify167.outcome(status: 200, error: nil, plan: "lifetime"), .lifetime, "167: apple_verify gelukt")
    eq(AppleVerify167.outcome(status: 409, error: "owned_by_other_account", plan: nil), .otherAccount, "167: ander account")
    eq(AppleVerify167.outcome(status: 400, error: "unknown_action", plan: nil), .unavailable, "167: oudere server")
    eq(AppleVerify167.outcome(status: 400, error: "invalid_transaction", plan: nil), .failed, "167: ongeldig")
    eq(AppleVerify167.outcome(status: 200, error: nil, plan: "free"), .failed, "167: 200 zonder Lifetime")
    eq(AppleVerify167.outcome(status: nil, error: nil, plan: nil), .failed, "167: netwerk")
    check(AppleVerify167.shouldFinish(.lifetime) && AppleVerify167.shouldFinish(.otherAccount), "167: afronden na verwerking")
    check(!AppleVerify167.shouldFinish(.failed) && !AppleVerify167.shouldFinish(.unavailable), "167: niet afronden bij een fout")
    let uid = "3f1c2a9e-8b7d-4e6f-9a10-5b4c3d2e1f00"
    eq(AppleVerify167.appAccountToken(uid), UUID(uuidString: uid), "167: appAccountToken = account-id")
    eq(AppleVerify167.appAccountToken("geen-uuid"), nil as UUID?, "167: geen uuid = niet kopen")
    eq(AppleVerify167.appAccountToken(nil), nil as UUID?, "167: niet ingelogd")
    check(AppleVerify167.relevant(productID: "nl.lrvdlinden.bingr.lifetime", revoked: false), "167: ons product")
    check(!AppleVerify167.relevant(productID: "nl.lrvdlinden.bingr.lifetime", revoked: true), "167: ingetrokken")
    check(!AppleVerify167.relevant(productID: "iets.anders", revoked: false), "167: ander product")
}

// MARK: build 167, aanvulling 1: eerst betalen, dan het account
do {
    let cut = ISODate167.parse("2026-12-07T00:00:00+01:00")!
    let loPub: [String: Any] = ["enabled": true, "cutover_at": "2026-12-07T00:00:00+01:00", "after_cutover": false, "trial_days": 0]
    let iapPub: [String: Any] = ["apple": true, "product_id": "nl.lrvdlinden.bingr.lifetime"]
    let raw: [String: Any] = ["price": "€ 4,99", "lifetime_only": loPub, "iap": iapPub]
    let c = PublicConfig167.parse(raw)
    eq(c, PublicConfig167(enabled: true, cutoverAt: cut, afterCutover: false, trialDays: 0, iapApple: true), "167+: publieke config")
    eq(PublicConfig167.parse(["price": "x"]), nil as PublicConfig167?, "167+: oudere server zonder lifetime_only")
    let off = PublicConfig167.parse(["lifetime_only": ["enabled": false]])
    eq(off?.enabled, false, "167+: uit")
    eq(off?.iapApple, false, "167+: zonder iap")
    let d = try! JSONEncoder().encode(c!)
    eq(try! JSONDecoder().decode(PublicConfig167.self, from: d), c!, "167+: cache heen en terug")

    check(!Welcome167.buyFirst(c, now: cut.addingTimeInterval(-60)), "167+: vóór de overgang het gewone welkomstscherm")
    check(Welcome167.buyFirst(c, now: cut), "167+: vanaf de overgang eerst kopen")
    var after = c!; after.afterCutover = true
    check(Welcome167.buyFirst(after, now: cut.addingTimeInterval(-3600)), "167+: server zegt after_cutover (klok)")
    check(!Welcome167.buyFirst(off, now: cut.addingTimeInterval(86400)), "167+: uit = gewoon welkom")
    check(!Welcome167.buyFirst(nil, now: cut.addingTimeInterval(86400)), "167+: geen config (offline) = gewoon welkom")
    check(Welcome167.showBuy(c, productLoaded: true), "167+: koopknop op het welkomstscherm")
    check(!Welcome167.showBuy(c, productLoaded: false), "167+: zonder product geen koopknop")
    check(!Welcome167.showBuy(off, productLoaded: true), "167+: zonder iap geen koopknop")

    // build 209: hoofdknop "Kies een plan"
    eq(Welcome167.primaryAction(signedIn: false, premiumEnabled: false), .lifetimePurchase, "209: zonder Premium en account = Lifetime via StoreKit")
    eq(Welcome167.primaryAction(signedIn: false, premiumEnabled: true), .createAccountFirst, "209: Premium aan, geen account = eerst account")
    eq(Welcome167.primaryAction(signedIn: true, premiumEnabled: true), .lifetimePurchase, "209: ingelogd = StoreKit-aankoop")

    let uid = "3f1c2a9e-8b7d-4e6f-9a10-5b4c3d2e1f00"
    let fresh = UUID()
    let a1 = Welcome167.purchaseToken(userID: uid, pending: nil, make: { fresh })
    check(a1?.token == UUID(uuidString: uid) && a1?.store == false, "167+: ingelogd = account-id")
    check(Welcome167.purchaseToken(userID: "", pending: nil, make: { fresh }) == nil, "167+: ingelogd zonder geldige id = niet kopen")
    let a2 = Welcome167.purchaseToken(userID: nil, pending: nil, make: { fresh })
    check(a2?.token == fresh && a2?.store == true, "167+: zonder account een nieuwe token, bewaren")
    let kept = UUID()
    let a3 = Welcome167.purchaseToken(userID: nil, pending: kept.uuidString, make: { fresh })
    check(a3?.token == kept && a3?.store == false, "167+: bewaarde token opnieuw gebruiken")
    let a4 = Welcome167.purchaseToken(userID: nil, pending: "kapot", make: { fresh })
    check(a4?.token == fresh && a4?.store == true, "167+: onleesbare token vervangen")

    eq(Welcome167.restoreSignedOut(found: true, unfinished: true), .createAccount, "167+: herstel: nog van niemand = account maken")
    eq(Welcome167.restoreSignedOut(found: true, unfinished: false), .signIn, "167+: herstel: al gekoppeld = inloggen")
    eq(Welcome167.restoreSignedOut(found: false, unfinished: false), .nothing, "167+: herstel: niets")
}

// MARK: build 169: doorspoelen via de tijdbalk (pan → seconden, versnelling, begrenzen, verschil)
do {
    eq(Scrub169.fullWidthSeconds(duration: 7200), 600, "169: lange film = 10 minuten per breedte")
    eq(Scrub169.fullWidthSeconds(duration: 1200), 240, "169: korte aflevering = 20% van de duur")
    eq(Scrub169.fullWidthSeconds(duration: 0), 600, "169: duur onbekend = 10 minuten")
    eq(Scrub169.fullWidthSeconds(duration: .nan), 600, "169: duur NaN = 10 minuten")
    eq(Scrub169.gain(velocity: 0.2), 1, "169: rustig swipen = geen versnelling")
    eq(Scrub169.gain(velocity: -0.5), 1, "169: teken telt niet")
    eq(Scrub169.gain(velocity: 1.5), 2.5, "169: snel swipen versnelt")
    eq(Scrub169.gain(velocity: 50), 5, "169: versnelling begrensd")
    eq(Scrub169.panSeconds(fraction: 1, velocity: 0.3, duration: 7200), 600, "169: hele breedte rustig = 10 min")
    eq(Scrub169.panSeconds(fraction: -0.5, velocity: 0.3, duration: 7200), -300, "169: halve breedte terug")
    eq(Scrub169.panSeconds(fraction: 0.1, velocity: 1.5, duration: 7200), 150, "169: snel = verder")
    eq(Scrub169.panSeconds(fraction: 0.5, velocity: 0, duration: 1000), 100, "169: korte titel = 20%")
    eq(Scrub169.panSeconds(fraction: .nan, velocity: 0, duration: 1000), 0, "169: onzin = 0")
    check(Scrub169.panSeconds(fraction: 0.1, velocity: 3, duration: 7200) > Scrub169.panSeconds(fraction: 0.1, velocity: 1, duration: 7200), "169: sneller = verder")

    eq(Scrub169.nextRepeat(previous: 0, sameDirection: true, interval: 0.2), 1, "169: snel herhalen telt op")
    eq(Scrub169.nextRepeat(previous: 4, sameDirection: true, interval: 0.59), 5, "169: binnen het venster")
    eq(Scrub169.nextRepeat(previous: 4, sameDirection: true, interval: 0.8), 0, "169: te langzaam = opnieuw")
    eq(Scrub169.nextRepeat(previous: 4, sameDirection: false, interval: 0.1), 0, "169: andere richting = opnieuw")
    eq(Scrub169.nextRepeat(previous: 4, sameDirection: true, interval: -1), 0, "169: klok terug = opnieuw")
    eq(Scrub169.clickStep(repeatCount: 0), 10, "169: klik = 10 s")
    eq(Scrub169.clickStep(repeatCount: 2), 10, "169: nog 10 s")
    eq(Scrub169.clickStep(repeatCount: 3), 30, "169: daarna 30 s")
    eq(Scrub169.clickStep(repeatCount: 5), 30, "169: nog 30 s")
    eq(Scrub169.clickStep(repeatCount: 6), 60, "169: daarna 60 s")
    eq(Scrub169.clickStep(repeatCount: 40), 60, "169: hoogstens 60 s")
    var r = 0, total = 0.0
    for _ in 0..<8 { total += Scrub169.clickStep(repeatCount: r); r = Scrub169.nextRepeat(previous: r, sameDirection: true, interval: 0.1) }
    eq(total, 240.0, "169: ingedrukt houden versnelt (3 × 10 + 3 × 30 + 2 × 60)")

    eq(Scrub169.clamp(-20, duration: 3600), 0, "169: niet voor het begin")
    eq(Scrub169.clamp(4000, duration: 3600), 3600, "169: niet na het eind")
    eq(Scrub169.clamp(1800, duration: 3600), 1800, "169: binnen de duur")
    eq(Scrub169.clamp(-5, duration: 0), 0, "169: duur onbekend: niet negatief")
    eq(Scrub169.clamp(.infinity, duration: 3600), 0, "169: onzin = 0")

    eq(Scrub169.deltaText(270), "+4:30", "169: verschil vooruit")
    eq(Scrub169.deltaText(-70), "\u{2212}1:10", "169: verschil terug (minteken)")
    eq(Scrub169.deltaText(0.3), "0:00", "169: geen verschil")
    eq(Scrub169.deltaText(3725), "+1:02:05", "169: verschil met uren")
    eq(Scrub169.deltaText(-9.6), "\u{2212}0:10", "169: afronden")
    eq(Scrub169.deltaText(.nan), "0:00", "169: onzin")
    eq(Scrub169.time(754), "12:34", "169: tijd")
    eq(Scrub169.time(-1), "0:00", "169: negatieve tijd")
    eq(Scrub169.label(preview: 1020, current: 750), "17:00  +4:30", "169: tekst boven de kop")
    eq(Scrub169.previewTimeout, 5, "169: voorbeeldpositie vervalt na 5 s")
}

// MARK: build 170: doorspoelen soepeler (dode zone, curve, uitrollen, klikritme, afknijpen, vasthouden, focus)
do {
    func near(_ a: Double, _ b: Double, _ eps: Double = 1e-9) -> Bool { abs(a - b) <= eps }

    eq(Scrub170.afterDeadZone(moved: 0, delta: 0.005), 0, "170: tik in de dode zone verschuift niets")
    check(near(Scrub170.afterDeadZone(moved: 0.01, delta: 0.005), 0.003), "170: alleen het stuk voorbij de dode zone telt")
    check(near(Scrub170.afterDeadZone(moved: 0.005, delta: -0.01), -0.003), "170: dode zone ook terug, teken blijft")
    eq(Scrub170.afterDeadZone(moved: 0.02, delta: -0.01), -0.01, "170: na de dode zone telt alles")
    eq(Scrub170.afterDeadZone(moved: 0, delta: .nan), 0, "170: onzin = 0")

    eq(Scrub170.gain(velocity: 0.1), 0.5, "170: heel rustig = fijn (0,5×)")
    eq(Scrub170.gain(velocity: -0.25), 0.5, "170: teken telt niet")
    eq(Scrub170.gain(velocity: 0.6), 1, "170: gewoon swipen = 1×")
    eq(Scrub170.gain(velocity: 1.6), 4, "170: snel = niet-lineair verder")
    eq(Scrub170.gain(velocity: 50), 6, "170: versnelling begrensd")
    eq(Scrub170.gain(velocity: .nan), 0.5, "170: onzin = fijn")
    var mono = true, prevGain = 0.0
    for i in 0...400 { let g = Scrub170.gain(velocity: Double(i) * 0.01); if g < prevGain - 1e-12 { mono = false }; prevGain = g }
    check(mono, "170: curve loopt nooit terug")
    let onePoint = Scrub170.panSeconds(fraction: 1.0 / 1920, velocity: 0.6, duration: 7200)
    check(onePoint > 0.2 && onePoint < 0.5, "170: rustig ±1 s per paar punten")
    check(near(Scrub170.panSeconds(fraction: 0.01, velocity: 0.1, duration: 7200), 3, 1e-6), "170: fijn: 1% = 3 s")
    check(Scrub170.panSeconds(fraction: 0.05, velocity: 2, duration: 7200) > 5 * Scrub170.panSeconds(fraction: 0.05, velocity: 0.3, duration: 7200),
          "170: snelle veeg gaat veel verder dan een rustige")
    eq(Scrub170.panSeconds(fraction: .infinity, velocity: 1, duration: 7200), 0, "170: onzin = 0")

    eq(Scrub170.maxCoast(duration: 7200), 300, "170: uitrollen hoogstens 5 minuten")
    check(near(Scrub170.maxCoast(duration: 600), 48), "170: uitrollen 8% van de duur")
    eq(Scrub170.maxCoast(duration: 100), 30, "170: uitrollen minstens 30 s")
    eq(Scrub170.maxCoast(duration: 0), 120, "170: duur onbekend")
    eq(Scrub170.coastVelocity(release: 0.5, duration: 7200), 0, "170: rustig loslaten = niet uitrollen")
    eq(Scrub170.coastVelocity(release: .nan, duration: 7200), 0, "170: onzin = niet uitrollen")
    let v0 = Scrub170.coastVelocity(release: 2, duration: 7200)
    check(v0 > 0 && near(v0, 300 / Scrub170.coastTau, 1e-6), "170: snelle veeg rolt uit, begrensd")
    check(Scrub170.coastVelocity(release: -2, duration: 7200) < 0, "170: terug rolt terug uit")
    var cv = v0, dist = 0.0, frames = 0
    while cv != 0 && frames < 10_000 { let st = Scrub170.coastStep(velocity: cv, dt: 1.0 / 60); dist += st.delta; cv = st.velocity; frames += 1 }
    check(dist > 250 && dist <= 300, "170: uitrollen komt niet voorbij het maximum (\(dist))")
    check(frames > 30 && frames < 240, "170: uitrollen duurt kort (\(frames) frames)")
    let slow = Scrub170.coastStep(velocity: 3, dt: 1.0 / 60)
    check(slow.delta == 0 && slow.velocity == 0, "170: onder de stopsnelheid = klaar")
    let one = Scrub170.coastStep(velocity: 100, dt: 1.0 / 60)
    check(one.delta > 0 && one.delta < 100.0 / 60 && one.velocity < 100 && one.velocity > 90, "170: afremmen per frame")
    let gap = Scrub170.coastStep(velocity: 100, dt: 5)
    check(gap.delta <= 10, "170: gemist frame = geen grote sprong")

    eq(Scrub170.holdStep(tick: 0), 10, "170: ingedrukt: eerst 10 s")
    eq(Scrub170.holdStep(tick: 3), 10, "170: nog 10 s")
    eq(Scrub170.holdStep(tick: 4), 30, "170: dan 30 s")
    eq(Scrub170.holdStep(tick: 9), 30, "170: nog 30 s")
    eq(Scrub170.holdStep(tick: 10), 60, "170: dan 60 s")
    eq(Scrub170.holdStep(tick: 500), 60, "170: hoogstens 60 s")
    var held = 0.0
    for t in 0..<12 { held += Scrub170.holdStep(tick: t) }
    eq(held, 340.0, "170: 3 s ingedrukt (4 × 10 + 6 × 30 + 2 × 60)")
    check(Scrub170.holdInterval >= 0.2 && Scrub170.holdInterval <= 0.3, "170: vast ritme")

    check(Scrub170.shouldSeek(now: 1, lastSeekAt: nil, inFlight: false, lastTarget: nil, target: 10), "170: eerste seek mag")
    check(!Scrub170.shouldSeek(now: 1, lastSeekAt: nil, inFlight: true, lastTarget: nil, target: 10), "170: hooguit één tegelijk")
    check(!Scrub170.shouldSeek(now: 1, lastSeekAt: 0.9, inFlight: false, lastTarget: 0, target: 10), "170: niet te vaak")
    check(Scrub170.shouldSeek(now: 1, lastSeekAt: 0.75, inFlight: false, lastTarget: 0, target: 10), "170: na 200 ms weer")
    check(!Scrub170.shouldSeek(now: 5, lastSeekAt: 0, inFlight: false, lastTarget: 10.2, target: 10), "170: zelfde plek = geen seek")
    check(!Scrub170.shouldSeek(now: 5, lastSeekAt: nil, inFlight: false, lastTarget: nil, target: .nan), "170: onzin = geen seek")
    check(near(Scrub170.seekWait(now: 1, lastSeekAt: 0.9), 0.1, 1e-9), "170: wachten tot de volgende seek")
    eq(Scrub170.seekWait(now: 1, lastSeekAt: 0.5), 0, "170: meteen")
    eq(Scrub170.seekWait(now: 1, lastSeekAt: nil), 0, "170: nog geen seek")

    check(!Scrub170.releaseHold(elapsed: 0.2, target: 100, reported: 50), "170: na bevestigen: kop blijft staan")
    check(Scrub170.releaseHold(elapsed: 0.2, target: 100, reported: 99), "170: speler meldt de nieuwe tijd")
    check(Scrub170.releaseHold(elapsed: 1.6, target: 100, reported: 50), "170: hoogstens 1,5 s vasthouden")
    check(Scrub170.releaseHold(elapsed: .nan, target: 100, reported: 50), "170: onzin = loslaten")

    check(Scrub170.guardsFocus(panning: true, coasting: false, sinceLastPan: 10), "170: focus vast tijdens swipen")
    check(Scrub170.guardsFocus(panning: false, coasting: true, sinceLastPan: 10), "170: focus vast tijdens uitrollen")
    check(Scrub170.guardsFocus(panning: false, coasting: false, sinceLastPan: 0.2), "170: focus vast vlak na een swipe")
    check(!Scrub170.guardsFocus(panning: false, coasting: false, sinceLastPan: 0.6), "170: daarna focus vrij")
    check(!Scrub170.guardsFocus(panning: false, coasting: false, sinceLastPan: .infinity), "170: nooit geswiped")

    eq(Scrub170.fraction(1800, duration: 3600), 0.5, "170: plek van de kop")
    check(Scrub170.fraction(1800.4, duration: 3600) > Scrub170.fraction(1800, duration: 3600), "170: kop niet afgerond op seconden")
    eq(Scrub170.fraction(-1, duration: 3600), 0, "170: niet voor het begin")
    eq(Scrub170.fraction(5000, duration: 3600), 1, "170: niet na het eind")
    eq(Scrub170.fraction(5, duration: 0), 0, "170: duur onbekend")
}


// MARK: build 171

do {
    // 1. Kijk je nog?
    var w = StillWatching171(now: 0)
    check(!w.shouldAsk(now: 100, hours: 3, enabled: true), "171: niet meteen vragen")
    w.autoEpisodeStarted(now: 10); w.interaction(now: 11)
    eq(w.autoEpisodes, 1, "171: bediening in het stille venster telt niet")
    w.autoEpisodeStarted(now: 2000); w.autoEpisodeStarted(now: 4000)
    check(w.shouldAsk(now: 4001, hours: 3, enabled: true), "171: na 3 automatische afleveringen vragen")
    check(!w.shouldAsk(now: 4001, hours: 3, enabled: false), "171: instelling uit = nooit vragen")
    w.interaction(now: 4100)
    eq(w.autoEpisodes, 0, "171: bediening zet de teller op 0")
    check(!w.shouldAsk(now: 4100 + 3 * 3600 - 1, hours: 3, enabled: true), "171: net geen 3 uur")
    check(w.shouldAsk(now: 4100 + 3 * 3600, hours: 3, enabled: true), "171: 3 uur zonder bediening")
    check(w.shouldAsk(now: 4100 + 2 * 3600, hours: 2, enabled: true), "171: keuze 2 uur")
    eq(StillWatching171.hours(7), 3, "171: onbekende keuze = 3 uur")
    w.answered(now: 20000)
    check(!w.shouldAsk(now: 20001, hours: 2, enabled: true), "171: na Verder kijken opnieuw tellen")
    eq(StillWatching171.secondsLeft(askedAt: 0, now: 0.5), 30, "171: 30 s")
    eq(StillWatching171.secondsLeft(askedAt: 0, now: 45), 0, "171: niet negatief")
    check(!StillWatching171.timedOut(askedAt: 0, now: 29.9), "171: nog niet verlopen")
    check(StillWatching171.timedOut(askedAt: 0, now: 30), "171: na 30 s verlopen")

    // 15/20. verbergen en blokkeren
    eq(ProfileHide171.channelKey(server: "ABCD-EF", item: "x12"), "abcd-ef|x12", "171: zendersleutel")
    eq(ProfileHide171.titleKey(server: "ABCD", kind: .movie, item: "xv5"), "abcd|movie:xv5", "171: filmsleutel")
    eq(ProfileHide171.titleKey(server: "abcd", kind: .series, item: "xs7"), "abcd|series:xs7", "171: seriesleutel")
    let keys: Set<String> = ["abcd|x12", "ABCD|x13", "abcd|movie:xv5", "abcd|series:xs7", "other|x1", "kapot", "abcd|"]
    eq(ProfileHide171.channelIDs(keys, server: "ABCD"), ["x12", "x13"], "171: verborgen zenders van één server")
    eq(ProfileHide171.titleIDs(keys, server: "abcd"), ["xv5", "xs7"], "171: geblokkeerde titels")
    check(ProfileHide171.contains(keys, server: "ABCD", kind: nil, item: "x13"), "171: hoofdletters gevonden")
    check(!ProfileHide171.contains(keys, server: "abcd", kind: .movie, item: "xs7"), "171: soort telt")
    eq(ProfileHide171.variants(["abcd|x1", "ABCD|x1", "abcd|x2"], server: "Abcd", kind: nil, item: "x1").count, 2, "171: alle schrijfwijzen")
    eq(ProfileHide171.filter(["a", "b", "c"], hidden: ["b"], id: { $0 }), ["a", "c"], "171: filteren")
    check(ProfileHide171.parse("abcd|movie:") == nil, "171: lege id ongeldig")

    // 17. regio's
    eq(CategoryRegion171.region(["Multi", "NL"]), "NL", "171: Multi is geen regio")
    eq(CategoryRegion171.region(["exyu"]), "EXYU", "171: EXYU")
    check(CategoryRegion171.region(["4K"]) == nil, "171: geen letters = geen regio")
    eq(CategoryRegion171.chips(["NL", "BE", "NL", nil, "UK", "NL", "BE"]), ["NL", "BE", "UK"], "171: chips op aantal")
    eq(CategoryRegion171.chips(["NL", "NL"]), [], "171: één regio = geen chips")
    eq(CategoryRegion171.ordered([1, 2, 3, 4], pinned: { $0 == 3 }), [3, 1, 2, 4], "171: vastgepind bovenaan")

    // 30. radio
    check(Radio171.isRadio(streamType: "radio_streams"), "171: Xtream radio_streams")
    check(!Radio171.isRadio(streamType: "live"), "171: Xtream live")
    check(Radio171.isRadio(m3uAttributes: ["radio": "true"]), "171: M3U radio=true")
    check(Radio171.isRadio(m3uAttributes: ["group-title": "NL | Radio"]), "171: M3U-groep radio")
    check(!Radio171.isRadio(m3uAttributes: ["group-title": "NL | Sport"]), "171: M3U-groep sport")
    check(Radio171.isRadioGroup("RADIOZENDERS NL"), "171: radiozenders")
    check(Radio171.isRadioGroup("Rádio PT"), "171: accent")
    check(!Radio171.isRadioGroup("Nadiolo"), "171: niet midden in een woord")
    check(Radio171.isRadio(flag: true, group: "NL"), "171: vlag van de bron")
    eq(Radio171.ordered(["a", "b", "c"], favorite: { $0 == "c" }), ["c", "a", "b"], "171: favorieten bovenaan")

    // 31. apparaten
    let devs = [DeviceList171.Entry(id: "me", lastUsed: 50, current: true),
                DeviceList171.Entry(id: "new", lastUsed: 100_000, current: false),
                DeviceList171.Entry(id: "old", lastUsed: 10, current: false),
                DeviceList171.Entry(id: "never", lastUsed: nil, current: false)]
    eq(DeviceList171.sorted(devs).map(\.id), ["never", "old", "new", "me"], "171: langst niet gebruikt bovenaan, dit apparaat onderaan")
    eq(DeviceList171.suggestion(devs, now: 200_000), "never", "171: voorstel onbekend gebruik")
    eq(DeviceList171.suggestion(Array(devs[1...2]), now: 100_100), "old", "171: voorstel oud apparaat")
    check(DeviceList171.suggestion([devs[1]], now: 100_100) == nil, "171: net gebruikt = geen voorstel")

    // 37. crashrapporten
    let dirty = "Fout bij http://user:pass@iptv.example.com:8080/live/u/p/1.ts?token=abc en jan@example.nl via 192.168.1.20:8080 en provider.tv/get.php?username=a&password=b"
    let clean = Crash171.scrub(dirty)
    check(!clean.contains("pass") && !clean.contains("example") && !clean.contains("192.168") && !clean.contains("username"), "171: niets gevoeligs over: \(clean)")
    check(clean.contains("<url>") && clean.contains("<email>") && clean.contains("<ip>"), "171: vervangen door markeringen")
    let tok = String(repeating: "aB3", count: 15)
    eq(Crash171.scrub("key " + tok), "key <token>", "171: lang token")
    eq(Crash171.scrub("3 Bingr PlayerController.stop() + 120"), "3 Bingr PlayerController.stop() + 120", "171: stackregel blijft")
    eq(Crash171.message(String(repeating: "ab ", count: 300)).count, 500, "171: message hooguit 500")
    check(Crash171.stack(String(repeating: "é ", count: 20_000)).utf8.count <= 16 * 1024, "171: stack hooguit 16 KB")
    eq(Crash171.frameKey("3 Bingr 0x1a2b PlayerController.stop() + 120"), "Bingr PlayerController.stop()", "171: regel zonder adres")
    let s1 = Crash171.signature(kind: "crash", name: "SIGSEGV", frames: ["0 Bingr 0x1 A.b() + 4", "1 Bingr 0x2 C.d() + 8"])
    let s2 = Crash171.signature(kind: "crash", name: "SIGSEGV", frames: ["0 Bingr 0x9 A.b() + 40", "1 Bingr 0x7 C.d() + 80"])
    eq(s1, s2, "171: handtekening los van adressen")
    eq(s1.count, 16, "171: 16 tekens")
    check(s1 != Crash171.signature(kind: "hang", name: "SIGSEGV", frames: []), "171: soort telt mee")
    let r = Crash171.Report(kind: "crash", signature: "a", message: "", stack: "", at: 100, count: 1, appVersion: "1.0.7",
                            build: "171", osVersion: "iOS 18", deviceModel: "iPhone")
    var q = Crash171.enqueue([], r, now: 100)
    q = Crash171.enqueue(q, r, now: 200)
    eq(q.count, 1, "171: zelfde crash één regel")
    eq(q.first?.count, 2, "171: count opgeteld")
    eq(Crash171.prune(q, now: 100 + 8 * 24 * 3600).count, 0, "171: na 7 dagen weg")
    check(Crash171.maysend(sent: Array(repeating: 0, count: 19), now: 10), "171: 19 in het uur mag")
    check(!Crash171.maysend(sent: Array(repeating: 0, count: 20), now: 10), "171: 20 in het uur is genoeg")
    check(Crash171.maysend(sent: Array(repeating: 0, count: 20), now: 3700), "171: na een uur weer")
}

// MARK: build 172: categorieën opschonen (gedeelde gevallen uit docs/merge_cases.json)
do {
    typealias CC = CategoryCleanup172
    let url = URL(fileURLWithPath: "docs/merge_cases.json")
    guard let data = try? Data(contentsOf: url), let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
        check(false, "172: docs/merge_cases.json niet gelezen"); fatalError()
    }
    func strs(_ v: Any?) -> [String] { v as? [String] ?? [] }
    func dict(_ v: Any?) -> [String: String] { v as? [String: String] ?? [:] }
    func custom(_ v: Any?) -> CC.Custom {
        let d = v as? [String: Any] ?? [:]
        return CC.Custom(merged: dict(d["merged"]), renamed: dict(d["renamed"]), groupOrder: strs(d["groupOrder"]))
    }
    func input(_ c: [String: Any]) -> [CC.Suggestion] {
        let gs = (c["groups"] as? [[String: Any]] ?? []).map { CC.Group(name: $0["name"] as? String ?? "", count: $0["count"] as? Int ?? 0) }
        return CC.suggest(groups: gs, merged: dict(c["merged"]), renamed: dict(c["renamed"]), hidden: Set(strs(c["hidden"])),
                          ignored: Set(strs(c["ignored"])))
    }
    for c in root["norm"] as? [[String: Any]] ?? [] {
        let n = c["name"] as! String, r = CC.norm(n)
        eq(r.tokens, strs(c["tokens"]), "172 norm woorden \(n)")
        eq(r.country, c["country"] as? String ?? "", "172 norm land \(n)")
    }
    for c in root["brand"] as? [[String: Any]] ?? [] {
        let n = c["name"] as! String
        eq(CC.brandOf(n), c["brand"] as? String, "172 merk \(n)")
    }
    var all: [String: [CC.Suggestion]] = [:]
    for c in root["suggest"] as? [[String: Any]] ?? [] {
        let name = c["name"] as! String
        let got = input(c)
        all[name] = got
        let want = c["expect"] as? [[String: Any]] ?? []
        eq(got.count, want.count, "172 aantal voorstellen: \(name)")
        for (g, w) in zip(got, want) {
            eq(g.id, w["id"] as? String ?? "", "172 id: \(name)")
            eq(g.kind.rawValue, w["kind"] as? String ?? "", "172 soort: \(name) \(g.id)")
            eq(g.target, w["target"] as? String ?? "", "172 doelnaam: \(name) \(g.id)")
            eq(g.targetGroup, w["targetGroup"] as? String ?? "", "172 doelgroep: \(name) \(g.id)")
            eq(g.groups, strs(w["groups"]), "172 groepen: \(name) \(g.id)")
            eq(g.total, w["total"] as? Int ?? -1, "172 totaal: \(name) \(g.id)")
            eq(g.on, w["on"] as? Bool ?? false, "172 aan: \(name) \(g.id)")
            eq(g.renamed, strs(w["renamed"]), "172 eigen naam: \(name) \(g.id)")
        }
    }
    for c in root["apply"] as? [[String: Any]] ?? [] {
        let got = CC.apply(custom(c["custom"]), groups: strs(c["groups"]), targetGroup: c["targetGroup"] as! String,
                           name: c["targetName"] as! String, cleanName: c["cleanName"] as! String)
        eq(got, custom(c["expect"]), "172 apply: \(c["name"] as! String)")
    }
    for c in root["detach"] as? [[String: Any]] ?? [] {
        let got = CC.detach(custom(c["custom"]), target: c["target"] as! String, sources: c["sources"] as? [String],
                            madeName: c["madeName"] as? String)
        eq(got, custom(c["expect"]), "172 detach: \(c["name"] as! String)")
    }
    for c in root["summary"] as? [[String: Any]] ?? [] {
        let s = CC.summary(all[c["case"] as! String] ?? [])
        let w = c["expect"] as? [String: Int] ?? [:]
        eq(s.from, w["from"] ?? -1, "172 samenvatting van: \(c["name"] as! String)")
        eq(s.to, w["to"] ?? -1, "172 samenvatting naar: \(c["name"] as! String)")
    }
    // prestaties: 5.000 groepen binnen een seconde
    var big: [CC.Group] = []
    for i in 0..<5000 { big.append(CC.Group(name: i % 5 != 0 ? "NL | Categorie \(i) Films" : (i % 2 == 1 ? "Netflix \(i)" : "Disney+ \(i)"), count: i)) }
    let t0 = Date()
    _ = CC.suggest(groups: big)
    let ms = Date().timeIntervalSince(t0) * 1000
    check(ms < 1000, "172: 5.000 groepen in \(Int(ms)) ms")
    print("172: 5.000 groepen in \(Int(ms)) ms")
}

// MARK: build 172: Sport (Shared/Sport/Build173.swift)
// De gedeelde gevallen komen uit docs/sport_cases.json (zelfde als web/js/sportlogic.js en Build173Logic.kt).
do {
    let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let paths = [here.appendingPathComponent("docs/sport_cases.json"),
                 URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .deletingLastPathComponent().appendingPathComponent("docs/sport_cases.json")]
    let caseData = paths.lazy.compactMap { try? Data(contentsOf: $0) }.first
    check(caseData != nil, "sport: docs/sport_cases.json gevonden")
    let C = caseData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    let iso = ISO8601DateFormatter()
    func date(_ v: Any?) -> Date { iso.date(from: v as? String ?? "") ?? Date(timeIntervalSince1970: 0) }
    func pairs(_ k: String) -> [[Any]] { (C[k] as? [[Any]]) ?? [] }
    func objs(_ v: Any?) -> [[String: Any]] { (v as? [[String: Any]]) ?? [] }
    func strs(_ v: Any?) -> [String] { (v as? [Any])?.compactMap { $0 as? String } ?? [] }
    func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? -1 }
    func bool(_ v: Any?) -> Bool { (v as? NSNumber)?.boolValue ?? false }

    check(pairs("categories").count >= 10, "sport: gevallen geladen")
    for c in pairs("categories") { eq(Sport173.isSportCategory(c[0] as! String), bool(c[1]), "sport categorie \(c[0])") }
    for c in pairs("channels") {
        eq(Sport173.isSportChannel(c[0] as! String, category: c[1] as! String, favorite: bool(c[2])), bool(c[3]), "sport zender \(c[0]) / \(c[1])")
    }
    for c in pairs("quality") { eq(Sport173.quality(c[0] as! String), int(c[1]), "sport kwaliteit \(c[0])") }
    for c in pairs("excluded") { eq(Sport173.isExcluded(c[0] as! String), bool(c[1]), "sport herhaling \(c[0])") }
    for c in pairs("clean") { eq(Sport173.cleanTeam(c[0] as! String), c[1] as! String, "sport opschonen \(c[0])") }
    for c in pairs("short") { eq(Sport173.short(c[0] as! String), c[1] as! String, "sport initialen \(c[0])") }
    for c in pairs("teamKey") { eq(Sport173.teamKey(c[0] as! String), c[1] as! String, "sport teamsleutel \(c[0])") }
    for c in pairs("color") { eq(Sport173.colorIndex(c[0] as! String), int(c[1]), "sport kleur \(c[0])") }

    let start = date("2026-11-21T19:30:00Z")
    for c in objs(C["classify"]) {
        let t = c["title"] as! String
        let got = Sport173.classify(title: t, description: c["description"] as? String, channel: c["channel"] as? String ?? "",
                                    category: c["category"] as? String ?? "", start: start,
                                    end: start.addingTimeInterval(Double(int(c["minutes"])) * 60))
        if let e = c["expect"] as? [String: Any] {
            let want = SportMatch173(kind: e["kind"] as! String, title: e["title"] as! String, home: e["home"] as! String,
                                     away: e["away"] as! String, sport: e["sport"] as! String,
                                     competition: e["competition"] as! String, competitionID: e["competitionId"] as? String ?? "")
            check(got == want, "sport wedstrijd \(t): kreeg \(String(describing: got))")
        } else {
            check(got == nil, "sport geen wedstrijd \(t): kreeg \(String(describing: got))")
        }
    }
    for c in objs(C["matchKey"]) {
        let s = date(c["start"])
        let m = Sport173.classify(title: c["title"] as! String, channel: c["channel"] as? String ?? "Sport", category: "Sport",
                                  start: s, end: s.addingTimeInterval(7200))
        eq(m.map { Sport173.matchKey($0, start: s) } ?? "-", c["key"] as! String, "sport sleutel \(c["title"]!)")
    }
    func listings(_ v: Any?) -> [SportListing173] {
        objs(v).compactMap { l in
            let s = date(l["start"]), e = s.addingTimeInterval(Double(int(l["minutes"])) * 60)
            guard let m = Sport173.classify(title: l["title"] as! String, channel: l["channel"] as! String, category: "Sport",
                                            start: s, end: e) else { return nil }
            return SportListing173(id: l["id"] as! String, channel: l["channel"] as! String, favorite: bool(l["favorite"]),
                                   start: s, end: e, match: m)
        }
    }
    for (i, c) in objs(C["dedupe"]).enumerated() {
        let got = Sport173.dedupe(listings(c["listings"])).map { $0.listings.map(\.id) }
        let want = ((c["expect"] as? [[String]]) ?? [])
        eq(got, want, "sport ontdubbelen \(i)")
    }
    for (i, c) in objs(C["auto"]).enumerated() {
        let groups = Sport173.dedupe(listings(c["listings"]))
        eq(Sport173.autoReminders(groups, now: date(c["now"]), teams: strs(c["teams"]), competitions: strs(c["competitions"]),
                                  muted: Set(strs(c["muted"])), existing: Set(strs(c["existing"]))),
           strs(c["expect"]), "sport automatisch \(i)")
    }
    for (i, c) in objs(C["pruneMuted"]).enumerated() {
        eq(Sport173.pruneMuted(strs(c["keys"]), now: date(c["now"])), strs(c["expect"]), "sport dempen opruimen \(i)")
    }
    eq(Sport173.lead(15), 15, "sport lead 15"); eq(Sport173.lead(7), 5, "sport lead 7"); eq(Sport173.lead(nil), 5, "sport lead nil")
    eq(Sport173.hash(""), 0x811c9dc5, "fnv leeg"); eq(Sport173.hash("a"), 0xe40c292c, "fnv a")
    eq(Sport173.fold("Atlético Ølstykke Straße"), "atletico olstykke strasse", "sport fold")
    // prestaties: 50.000 programma's herkennen
    let t0 = Date()
    var found = 0
    for i in 0..<50000 {
        let t = i % 3 == 0 ? "Ajax - PSV \(i % 7)" : (i % 3 == 1 ? "Journaal" : "GP Las Vegas: kwalificatie")
        if Sport173.classify(title: t, channel: "ESPN 1", category: "Sport", start: start, end: start.addingTimeInterval(5400)) != nil { found += 1 }
    }
    let ms = Date().timeIntervalSince(t0) * 1000
    print("sport: 50.000 programma's in \(Int(ms)) ms (\(found) wedstrijden)")
    check(ms < 20000, "sport: 50.000 programma's binnen 20 s")
}

// MARK: build 173: Trakt synchroniseert betrouwbaar, OpenSubtitles blijft ingelogd (Shared/Account/Build173Sync.swift)
do {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    eq(TraktHealth173.classify(status: nil), .transient, "trakt: netwerkfout tijdelijk")
    eq(TraktHealth173.classify(status: 429), .transient, "trakt: 429 tijdelijk")
    eq(TraktHealth173.classify(status: 502), .transient, "trakt: 502 tijdelijk")
    eq(TraktHealth173.classify(status: 401), .reauth, "trakt: 401 opnieuw inloggen")
    eq(TraktHealth173.classify(status: 403), .reauth, "trakt: 403 opnieuw inloggen")
    eq(TraktHealth173.classify(status: 423), .locked, "trakt: 423 vergrendeld")
    eq(TraktHealth173.refreshFailure(statuses: [400, 401]), .reauth, "verversen: invalid_grant = opnieuw inloggen")
    eq(TraktHealth173.refreshFailure(statuses: [401, nil]), .transient, "verversen: netwerkfout = later opnieuw")
    eq(TraktHealth173.refreshFailure(statuses: [503, 401]), .transient, "verversen: 503 = later opnieuw")
    eq(TraktHealth173.refreshFailure(statuses: []), .transient, "verversen: geen poging = later opnieuw")
    check(!TraktHealth173.showWarning(nil, failingSince: nil, now: now), "geen fout: geen waarschuwing")
    check(TraktHealth173.showWarning(.reauth, failingSince: now, now: now), "opnieuw inloggen: meteen waarschuwen")
    check(TraktHealth173.showWarning(.locked, failingSince: now, now: now), "vergrendeld: meteen waarschuwen")
    check(!TraktHealth173.showWarning(.transient, failingSince: now.addingTimeInterval(-3600), now: now), "1 uur tijdelijk: geen waarschuwing")
    check(TraktHealth173.showWarning(.transient, failingSince: now.addingTimeInterval(-25 * 3600), now: now), "25 uur tijdelijk: waarschuwen")
    check(!TraktHealth173.showWarning(.transient, failingSince: nil, now: now), "tijdelijk zonder begin: geen waarschuwing")
    let newer = (access: "b", expiresAt: now.addingTimeInterval(86400)), older = (access: "a", expiresAt: now.addingTimeInterval(3600))
    check(!TraktHealth173.adoptRemote(local: newer, remote: older), "ouder token uit het account niet overnemen")
    check(TraktHealth173.adoptRemote(local: older, remote: newer), "nieuwer token uit het account overnemen")
    check(TraktHealth173.adoptRemote(local: nil, remote: older), "geen lokaal token: overnemen")
    check(TraktHealth173.adoptRemote(local: older, remote: older), "zelfde token: overnemen")
    let t = now.timeIntervalSince1970
    check(!OSSession173.shouldRenew(loggedInAt: t - 3600, now: t, hasPassword: true), "os: 1 uur oud, niet vernieuwen")
    check(OSSession173.shouldRenew(loggedInAt: t - 23.5 * 3600, now: t, hasPassword: true), "os: 23,5 uur oud, vernieuwen")
    check(OSSession173.shouldRenew(loggedInAt: nil, now: t, hasPassword: true), "os: leeftijd onbekend, vernieuwen")
    check(!OSSession173.shouldRenew(loggedInAt: nil, now: t, hasPassword: false), "os: zonder wachtwoord niet vernieuwen")
    check(OSSession173.shouldRenew(loggedInAt: t + 3600, now: t, hasPassword: true), "os: klok teruggezet, vernieuwen")
    eq(OSSession173.onResponse(status: 401, authenticated: true, hasPassword: true), .relogin, "os: 401 met wachtwoord, stil inloggen")
    eq(OSSession173.onResponse(status: 401, authenticated: true, hasPassword: false), .expired, "os: 401 zonder wachtwoord, niet uitloggen")
    eq(OSSession173.onResponse(status: 401, authenticated: false, hasPassword: true), .keep, "os: 401 bij zoeken, niets doen")
    eq(OSSession173.onResponse(status: 503, authenticated: true, hasPassword: true), .keep, "os: 503, niets doen")
    eq(OSSession173.onResponse(status: 429, authenticated: true, hasPassword: true), .keep, "os: 429, niets doen")
    eq(OSSession173.onResponse(status: nil, authenticated: true, hasPassword: true), .keep, "os: netwerkfout, niets doen")
    eq(OSSession173.loginResult(status: 200), .ok, "os login 200")
    eq(OSSession173.loginResult(status: 401), .badCredentials, "os login 401 = foute gegevens")
    eq(OSSession173.loginResult(status: 400), .badCredentials, "os login 400 = foute gegevens")
    eq(OSSession173.loginResult(status: 403), .transient, "os login 403 tijdelijk")
    eq(OSSession173.loginResult(status: 429), .transient, "os login 429 tijdelijk")
    eq(OSSession173.loginResult(status: nil), .transient, "os login netwerk tijdelijk")
}

// MARK: build 173: bediening in de speler (Shared/Player/Build173Player.swift)
do {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    eq(Player173.primary(inIntro: true, nextEpisode: true, isLive: false, canStartOver: false, behindLive: 0), .skipIntro, "primair: intro eerst")
    eq(Player173.primary(inIntro: false, nextEpisode: true, isLive: false, canStartOver: false, behindLive: 0), .nextEpisode, "primair: volgende aflevering")
    eq(Player173.primary(inIntro: false, nextEpisode: false, isLive: true, canStartOver: true, behindLive: 120), .goLive, "primair: achter = terug naar live")
    eq(Player173.primary(inIntro: false, nextEpisode: false, isLive: true, canStartOver: true, behindLive: 0), .startOver, "primair: live = vanaf het begin")
    eq(Player173.primary(inIntro: false, nextEpisode: false, isLive: true, canStartOver: false, behindLive: 0), nil, "primair: live zonder terugkijken")
    eq(Player173.primary(inIntro: false, nextEpisode: false, isLive: false, canStartOver: true, behindLive: 0), nil, "primair: film zonder knop")
    check(Player173.canStartOver(hasCatchup: true, programStart: now.addingTimeInterval(-600), now: now, behindLive: 0), "vanaf begin: 10 min bezig")
    check(!Player173.canStartOver(hasCatchup: false, programStart: now.addingTimeInterval(-600), now: now, behindLive: 0), "vanaf begin: zonder terugkijken niet")
    check(!Player173.canStartOver(hasCatchup: true, programStart: now.addingTimeInterval(-30), now: now, behindLive: 0), "vanaf begin: net begonnen niet")
    check(!Player173.canStartOver(hasCatchup: true, programStart: now.addingTimeInterval(-600), now: now, behindLive: 590), "vanaf begin: al aan het begin")
    check(Player173.askStartOver(hasCatchup: true, programStart: now.addingTimeInterval(-600), programEnd: now.addingTimeInterval(600), now: now), "vraag: programma bezig")
    check(!Player173.askStartOver(hasCatchup: false, programStart: now.addingTimeInterval(-600), programEnd: now.addingTimeInterval(600), now: now), "vraag: zonder terugkijken niet")
    check(!Player173.askStartOver(hasCatchup: true, programStart: now.addingTimeInterval(-60), programEnd: now.addingTimeInterval(600), now: now), "vraag: net begonnen niet")
    check(!Player173.askStartOver(hasCatchup: true, programStart: now.addingTimeInterval(-600), programEnd: now.addingTimeInterval(30), now: now), "vraag: bijna afgelopen niet")
    check(!Player173.askStartOver(hasCatchup: true, programStart: nil, programEnd: nil, now: now), "vraag: zonder gids niet")
    eq(Player173.zapOrder(groups: ["A", "B", "A", "C", "B"], favorite: [false, false, false, true, false], currentGroup: "B"), [3, 1, 4, 0, 2], "zapvolgorde")
    eq(Player173.zapOrder(groups: ["A", "B"], favorite: [], currentGroup: nil), [0, 1], "zapvolgorde zonder favorieten")
    var pc = Player173.PreviousChannel()
    pc.tuned("1"); eq(pc.previous, nil, "vorige: eerste zender")
    pc.tuned("2"); eq(pc.previous, "1", "vorige: na wisselen")
    pc.tuned("2"); eq(pc.previous, "1", "vorige: zelfde zender telt niet")
    pc.tuned("1"); eq(pc.previous, "2", "vorige: weer terug")
    var dt = Player173.DoubleTap()
    eq(dt.tap(forward: true, at: 0).total, 10, "dubbeltik: 10 s")
    eq(dt.tap(forward: true, at: 0.5).total, 20, "dubbeltik: 20 s")
    eq(dt.tap(forward: true, at: 1.0).total, 30, "dubbeltik: 30 s")
    eq(dt.tap(forward: true, at: 3.0).total, 10, "dubbeltik: na een pauze opnieuw")
    eq(dt.tap(forward: false, at: 3.2).total, -10, "dubbeltik: andere kant opnieuw")
    check(dt.active(at: 3.5), "dubbeltik: reeks loopt")
    check(!dt.active(at: 5), "dubbeltik: reeks voorbij")
    eq(Player173.endsAt(now: now, remaining: 3600, rate: 1), now.addingTimeInterval(3600), "eindtijd normaal")
    eq(Player173.endsAt(now: now, remaining: 3600, rate: 2), now.addingTimeInterval(1800), "eindtijd 2x")
    eq(Player173.endsAt(now: now, remaining: 0, rate: 1), nil, "eindtijd onbekend")
    check(Player173.rewindSubtitles(jump: -10, subtitlesOn: false, hasTrack: true, enabled: true), "terugspoelen 10 s: ondertitels aan")
    check(Player173.rewindSubtitles(jump: -30, subtitlesOn: false, hasTrack: true, enabled: true), "terugspoelen 30 s: ondertitels aan")
    check(!Player173.rewindSubtitles(jump: -60, subtitlesOn: false, hasTrack: true, enabled: true), "terugspoelen 60 s: niet")
    check(!Player173.rewindSubtitles(jump: 10, subtitlesOn: false, hasTrack: true, enabled: true), "vooruit: niet")
    check(!Player173.rewindSubtitles(jump: -10, subtitlesOn: true, hasTrack: true, enabled: true), "al aan: niet")
    check(!Player173.rewindSubtitles(jump: -10, subtitlesOn: false, hasTrack: false, enabled: true), "geen spoor: niet")
    check(!Player173.rewindSubtitles(jump: -10, subtitlesOn: false, hasTrack: true, enabled: false), "instelling uit: niet")
    check(Player173.rewindSubtitlesDone(position: 100, until: 100, startedAt: 90), "voorbij het punt: uit")
    check(!Player173.rewindSubtitlesDone(position: 95, until: 100, startedAt: 90), "nog niet voorbij: aan")
    check(Player173.rewindSubtitlesDone(position: 40, until: 100, startedAt: 90), "ver teruggesprongen: uit")
    eq(Player173.subtitleTrack(["English", "Nederlands"], wanted: ["nl"]), 1, "ondertitelspoor op naam")
    eq(Player173.subtitleTrack(["en", "nl-NL"], wanted: ["nl"]), 1, "ondertitelspoor op code")
    eq(Player173.subtitleTrack(["English"], wanted: ["nl"]), nil, "geen passend spoor")
    eq(Player173.subtitleTrack(["Deutsch", "English"], wanted: ["nl", "en"]), 1, "tweede voorkeur")
    eq(Player173.sleepDeadline(.minutes(30), now: now), now.addingTimeInterval(1800), "slaaptimer 30 min")
    eq(Player173.sleepDeadline(.endOfEpisode, now: now), nil, "slaaptimer aflevering zonder tijd")
    check(Player173.sleepDue(.minutes(30), deadline: now, now: now, titleEnded: false), "slaaptimer af")
    check(!Player173.sleepDue(.minutes(30), deadline: now.addingTimeInterval(1), now: now, titleEnded: false), "slaaptimer nog niet")
    check(Player173.sleepDue(.endOfEpisode, deadline: nil, now: now, titleEnded: true), "slaaptimer na aflevering")
    check(!Player173.sleepDue(.endOfEpisode, deadline: nil, now: now, titleEnded: false), "slaaptimer aflevering loopt")
    check(!Player173.sleepDue(.off, deadline: now, now: now, titleEnded: true), "slaaptimer uit")
    eq(Player173.countdown(65), "1:05", "aftellen m:ss"); eq(Player173.countdown(3725), "1:02:05", "aftellen u:mm:ss")
    eq(Player173.Sleep.minutes(60).code, "m60", "slaaptimer code")
}

// MARK: build 174: detailpagina, trailers en Bingr Radio (Shared/Player/Build174.swift)
do {
    eq(Detail174.compactActions(hasListID: true, hasTrailer: true, otherSources: 2, languageVersions: 0, isMovie: true),
       [.myList, .trailer, .sources, .watched, .more], "vijf knoppen")
    eq(Detail174.compactActions(hasListID: true, hasTrailer: false, otherSources: 0, languageVersions: 0, isMovie: true),
       [.myList, .watched, .more], "geen trailer en één bron: weg")
    eq(Detail174.compactActions(hasListID: false, hasTrailer: true, otherSources: 0, languageVersions: 1, isMovie: false),
       [.trailer, .sources, .more], "serie: geen Gezien; taalversie = Bronnen")
    check(Detail174.isCompact(width: 390), "iPhone smal"); check(!Detail174.isCompact(width: 820), "iPad breed")
    eq(Detail174.sourcesTarget(otherSources: 1, languageVersions: 1), .choose, "bronnen: kiezen")
    eq(Detail174.sourcesTarget(otherSources: 0, languageVersions: 2), .languages, "bronnen: taal")
    eq(Detail174.sourcesTarget(otherSources: 0, languageVersions: 0), .none, "bronnen: geen")
    check(Detail174.languageOnOwnLine(parts: [60, 40, 50, 50], language: 190, spacing: 14, available: 358), "taal eigen regel")
    check(!Detail174.languageOnOwnLine(parts: [60, 40], language: 100, spacing: 14, available: 358), "taal past")

    typealias C = Trailer174.Candidate
    let cands = [C(key: "aaaaaaaaaaa", source: .server),
                 C(key: "bbbbbbbbbbb", source: .tmdb, type: "Teaser", language: "nl"),
                 C(key: "ccccccccccc", source: .tmdb, type: "Trailer", language: "en", official: true),
                 C(key: "ddddddddddd", source: .tmdb, type: "Trailer", language: "nl", official: true),
                 C(key: "eeeeeeeeeee", source: .tmdb, type: "Featurette", language: "nl")]
    eq(Trailer174.best(cands, appLanguage: "nl-NL"), "ddddddddddd", "trailer in app-taal")
    eq(Trailer174.best(cands, appLanguage: "de"), "ccccccccccc", "trailer Engels als er geen Duitse is")
    eq(Trailer174.best([cands[0], cands[1]], appLanguage: "nl"), "aaaaaaaaaaa", "server gaat voor teaser")
    eq(Trailer174.best([cands[1], cands[4]], appLanguage: "nl"), "bbbbbbbbbbb", "teaser als er niets beters is")
    eq(Trailer174.best([cands[4]], appLanguage: "nl"), nil, "featurette telt niet")
    eq(Trailer174.best([C(key: "bad<id>", source: .server)], appLanguage: "nl"), nil, "ongeldige id")
    eq(Trailer174.best([C(key: "fffffffffff", source: .tmdb, type: "Trailer", language: "en", official: false),
                        C(key: "ggggggggggg", source: .tmdb, type: "Trailer", language: "en", official: true)], appLanguage: "en"),
       "ggggggggggg", "officieel eerst")
    eq(Trailer174.best([C(key: "hhhhhhhhhhh", source: .trakt), C(key: "iiiiiiiiiii", source: .server)], appLanguage: "nl"),
       "iiiiiiiiiii", "server voor Trakt")
    eq(Trailer174.opening(canEmbed: false, hasYouTubeApp: false, hasBrowser: false), .notInstalled, "tv zonder YouTube")
    eq(Trailer174.opening(canEmbed: false, hasYouTubeApp: true, hasBrowser: false), .youtubeApp, "tv met YouTube")
    eq(Trailer174.opening(canEmbed: true, hasYouTubeApp: true, hasBrowser: true), .inApp, "in de app")

    let st = [Radio174.Station(id: "1", name: "Radio 1", group: "NL"), Radio174.Station(id: "2", name: "538", favorite: true, group: "NL"),
              Radio174.Station(id: "3", name: "BBC", group: "UK")]
    eq(Radio174.widgetStations(st, max: 2).map(\.id), ["2", "1"], "widget: favorieten eerst")
    eq(Radio174.featured(Radio174.Snapshot(stations: st)).map(\.id), "2", "widget: eerste favoriet")
    eq(Radio174.featured(Radio174.Snapshot(stations: st, currentID: "3")).map(\.id), "3", "widget: speelt nu")
    let snap = Radio174.Snapshot(stations: st, currentID: "1", isPlaying: true, nowPlaying: "X", updated: Date(timeIntervalSince1970: 100))
    eq(Radio174.Snapshot.decode(snap.encoded()), snap, "snapshot heen en terug")
    eq(Radio174.step(["1", "2", "3"], current: "3", by: 1), "1", "volgende rondgaand")
    eq(Radio174.step(["1", "2", "3"], current: "1", by: -1), "3", "vorige rondgaand")
    eq(Radio174.step(["1", "2"], current: nil, by: -1), "2", "vorige zonder zender")
    eq(Radio174.step([], current: nil, by: 1), nil, "lege lijst")
    eq(Radio174.cleanStreamTitle("StreamTitle='Queen - Bohemian Rhapsody';StreamUrl='';"), "Queen - Bohemian Rhapsody", "ICY")
    eq(Radio174.cleanStreamTitle("StreamTitle='';"), nil, "lege ICY")
    eq(Radio174.cleanStreamTitle(" - "), nil, "alleen streepje")
    eq(Radio174.cleanStreamTitle("Radio 538", station: "radio 538"), nil, "zendernaam telt niet")
    eq(Radio174.cleanStreamTitle("ADBREAK_120"), nil, "reclame telt niet")
    eq(Radio174.nowPlaying(icy: nil, epg: "Ochtendshow", station: "538"), "Ochtendshow", "EPG als er geen ICY is")
    eq(Radio174.nowPlaying(icy: "A - B", epg: "Ochtendshow", station: "538"), "A - B", "ICY voor EPG")
    eq(Radio174.activityStep(enabled: true, allowed: true, playingStation: "1", running: false, changed: true), .start, "LA starten")
    eq(Radio174.activityStep(enabled: true, allowed: true, playingStation: "1", running: true, changed: true), .update, "LA bijwerken")
    eq(Radio174.activityStep(enabled: true, allowed: true, playingStation: "1", running: true, changed: false), .none, "LA niets")
    eq(Radio174.activityStep(enabled: true, allowed: true, playingStation: nil, running: true, changed: true), .end, "LA stoppen")
    eq(Radio174.activityStep(enabled: false, allowed: true, playingStation: "1", running: true, changed: false), .end, "LA uitgezet")
    eq(Radio174.activityStep(enabled: false, allowed: true, playingStation: "1", running: false, changed: true), .none, "LA uit")
    eq(Radio174.logoFileName("https://x/a.png"), Radio174.logoFileName("https://x/a.png"), "logonaam stabiel")
    check(Radio174.logoFileName("https://x/a.png") != Radio174.logoFileName("https://x/b.png"), "logonaam uniek")
    check(Radio174.logoFileName("https://x/a.png").hasSuffix(".png") && Radio174.logoFileName("a").count == 25, "logonaam vorm")
    eq(Radio174.carPlayGroups(st, maxGroups: 5).map { $0.name }, ["NL", "UK"], "CarPlay-categorieën")
    eq(Radio174.carPlayGroups([st[0], st[1]], maxGroups: 5).count, 0, "één categorie: geen tabblad")
}

// MARK: build 175: downloaden vanuit Meer, ook bij series (Shared/Player/Build175.swift)
do {
    typealias E = Download175.Episode
    eq(Download175.movieMenu(canDownload: true, state: .none), .download, "film: downloaden")
    eq(Download175.movieMenu(canDownload: false, state: .none), .unavailable, "film: uitgegrijsd met reden")
    eq(Download175.movieMenu(canDownload: false, state: .completed), .downloaded, "film: gedownload gaat voor")
    eq(Download175.movieMenu(canDownload: true, state: .downloading), .active, "film: bezig")
    eq(Download175.movieMenu(canDownload: true, state: .failed), .resume, "film: mislukt = hervatten")
    eq(Download175.movieMenu(canDownload: true, state: .paused), .resume, "film: gepauzeerd = hervatten")
    let eps = [E(id: "s2e1", season: 2, number: 1), E(id: "s1e2", season: 1, number: 2, state: .completed),
               E(id: "s1e1", season: 1, number: 1, state: .completed), E(id: "s1e3", season: 1, number: 3),
               E(id: "s1e4", season: 1, number: 4, state: .downloading), E(id: "s1e5", season: 1, number: 5, state: .failed),
               E(id: "s2e2", season: 2, number: 2, downloadable: false), E(id: "s2e3", season: 2, number: 3)]
    eq(Download175.ordered(eps).map(\.id), ["s1e1", "s1e2", "s1e3", "s1e4", "s1e5", "s2e1", "s2e2", "s2e3"], "volgorde")
    eq(Download175.episodes(for: .season, in: eps, season: 1, nextUp: nil), ["s1e3", "s1e5"], "seizoen: zonder binnen/onderweg")
    eq(Download175.episodes(for: .season, in: eps, season: 2, nextUp: nil), ["s2e1", "s2e3"], "seizoen: zonder stream valt af")
    eq(Download175.episodes(for: .nextThree, in: eps, season: 1, nextUp: "s1e2"), ["s1e3", "s1e5", "s2e1"], "volgende 3 over seizoenen")
    eq(Download175.episodes(for: .nextThree, in: eps, season: 1, nextUp: nil), ["s1e3", "s1e5", "s2e1"], "volgende 3 zonder volgende")
    eq(Download175.episodes(for: .nextThree, in: eps, season: 1, nextUp: "s2e3"), ["s2e3"], "volgende 3 aan het eind")
    eq(Download175.episodes(for: .nextThree, in: eps, season: 1, nextUp: "onbekend"), ["s1e3", "s1e5", "s2e1"], "onbekende volgende")
    eq(Download175.episodes(for: .all, in: eps, season: 1, nextUp: nil), ["s1e3", "s1e5", "s2e1", "s2e3"], "hele serie")
    check(Download175.needsConfirmation(.all, count: 4), "hele serie: bevestigen")
    check(!Download175.needsConfirmation(.season, count: 4) && !Download175.needsConfirmation(.all, count: 0), "anders niet")
    let m = Download175.seriesMenu(eps, season: 1, nextUp: "s1e2")
    eq(m, Download175.SeriesMenu(available: true, season: 2, nextThree: 3, all: 4, downloaded: 4, complete: false), "seriemenu")
    let done = [E(id: "a", season: 1, number: 1, state: .completed), E(id: "b", season: 1, number: 2, downloadable: false)]
    let dm = Download175.seriesMenu(done, season: 1, nextUp: nil)
    check(dm.complete && dm.all == 0 && dm.downloaded == 1, "serie: alles gedownload")
    let none = Download175.seriesMenu([E(id: "x", season: 1, number: 1, downloadable: false)], season: 1, nextUp: nil)
    check(!none.available && !none.complete, "serie zonder downloadbare stream: uitgegrijsd")
    check(!Download175.seriesMenu([], season: 1, nextUp: nil).available, "serie zonder afleveringen")
}


// MARK: build 176 (Shared/Account/Build176.swift)
// De gedeelde gevallen komen uit docs/build176_cases.json (zelfde als web/js/build176.js en Build176Logic.kt).
do {
    let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let paths = [here.appendingPathComponent("docs/build176_cases.json"),
                 URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .deletingLastPathComponent().appendingPathComponent("docs/build176_cases.json")]
    let caseData = paths.lazy.compactMap { try? Data(contentsOf: $0) }.first
    check(caseData != nil, "176: docs/build176_cases.json gevonden")
    let C = caseData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    func cases(_ k: String) -> [Any] { ((C[k] as? [String: Any])?["cases"] as? [Any]) ?? [] }
    func optBool(_ v: Any?) -> Bool? { v is NSNull || v == nil ? nil : (v as? NSNumber)?.boolValue }
    func optNum(_ v: Any?) -> Double? { v is NSNull || v == nil ? nil : (v as? NSNumber)?.doubleValue }
    func b(_ v: Any?) -> Bool { (v as? NSNumber)?.boolValue ?? false }
    let iso = ISO8601DateFormatter()
    func t(_ v: Any?) -> Double { iso.date(from: v as? String ?? "")?.timeIntervalSince1970 ?? 0 }

    check(cases("autoplay").count >= 5 && cases("epgSearch").count >= 10, "176: gevallen geladen")
    for case let c as [Any] in cases("autoplay") {
        eq(Build176.autoplay(value: optBool(c[0]), kids: b(c[1]), stillWatchingDue: b(c[2])), b(c[3]), "autoplay \(c)")
    }
    for case let c as [Any] in cases("lock") {
        eq(Build176.lockAsks(locked: b(c[0]), hasMainPin: b(c[1]), unlockedAt: optNum(c[2]), now: optNum(c[3]) ?? 0), b(c[4]), "lock \(c)")
    }
    for case let c as [Any] in cases("dataMode") {
        eq(Build176.saver(mode: c[0] as? String ?? "", net: Build176.Net(rawValue: c[1] as? String ?? "") ?? .unknown,
                          constrained: b(c[2])), b(c[3]), "dataMode \(c)")
    }
    for case let c as [String: Any] in cases("variant") {
        let vs = (c["variants"] as? [[String: Any]] ?? []).map {
            Build176.Variant(bandwidth: ($0["bandwidth"] as? NSNumber)?.intValue ?? 0, height: ($0["height"] as? NSNumber)?.intValue)
        }
        let exp = optNum(c["expect"]).map { Int($0) }
        eq(Build176.variant(saver: b(c["saver"]), vs), exp, "variant \(c)")
    }
    for case let c as [String: Any] in cases("epgSearch") {
        let m = Build176.epgMatch(c["q"] as? String ?? "", title: c["title"] as? String ?? "", desc: c["desc"] as? String)
        if let e = c["expect"] as? [String: Any] {
            eq(m?.field.rawValue, e["field"] as? String, "epg veld \(c["q"] ?? "")")
            eq(m?.highlight, e["highlight"] as? String, "epg markering \(c["q"] ?? "")")
        } else {
            check(m == nil, "epg geen treffer \(c["q"] ?? "")")
        }
    }
    for case let c as [Any] in cases("releaseReminder") {
        let season = optNum(c[2]).map { Int($0) }
        eq(Build176.releaseID(mediaType: c[0] as? String ?? "", tmdb: Int(optNum(c[1]) ?? 0), season: season, profile: c[3] as? String),
           c[6] as? String ?? "", "release-id")
        let d = Build176.releaseStart(day: c[4] as? String ?? "", timeZone: TimeZone(identifier: c[5] as? String ?? "") ?? .current)
        eq(d.map { iso.string(from: $0) }, c[7] as? String, "release-start \(c[4])")
    }
    let master = "#EXTM3U\n#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=900000,BANDWIDTH=1000000,RESOLUTION=1280x720\nhd.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=600000,RESOLUTION=640x360\nsd.m3u8\n"
    let pm = Build176.parseMaster(master)
    eq(pm.map(\.uri), ["hd.m3u8", "sd.m3u8"], "master: uri's")
    eq(pm.map(\.variant), [Build176.Variant(bandwidth: 1000000, height: 720), Build176.Variant(bandwidth: 600000, height: 360)], "master: varianten")
    eq(Build176.snippet(String(repeating: "a", count: 200), around: 100..<104, width: 50).count, 52, "snippet met …")
    let poster = URL(string: "https://image.tmdb.org/t/p/w780/abc.jpg")!
    eq(Build176.tmdbSized(poster, maxPixel: 720).absoluteString, "https://image.tmdb.org/t/p/w500/abc.jpg", "tmdb 720 → w500")
    eq(Build176.tmdbSized(poster, maxPixel: 300).absoluteString, "https://image.tmdb.org/t/p/w342/abc.jpg", "tmdb 300 → w342")
    eq(Build176.tmdbSized(poster, maxPixel: 1200).absoluteString, poster.absoluteString, "tmdb groot blijft w780")
    eq(Build176.tmdbSized(URL(string: "https://image.tmdb.org/t/p/w342/abc.jpg")!, maxPixel: 720).absoluteString,
       "https://image.tmdb.org/t/p/w342/abc.jpg", "tmdb nooit groter")
    eq(Build176.tmdbSized(URL(string: "https://image.tmdb.org/t/p/w1280/b.jpg")!, maxPixel: 1000).absoluteString,
       "https://image.tmdb.org/t/p/w1280/b.jpg", "achtergrond 1000 → blijft w1280")
    eq(Build176.tmdbSized(URL(string: "https://image.tmdb.org/t/p/w1280/b.jpg")!, maxPixel: 300).absoluteString,
       "https://image.tmdb.org/t/p/w1280/b.jpg", "achtergrond blijft")
    eq(Build176.tmdbSized(URL(string: "https://example.com/t/p/w780/a.jpg")!, maxPixel: 100).absoluteString,
       "https://example.com/t/p/w780/a.jpg", "andere host blijft")
}

// MARK: build 176: voorvertoning, helderheid met vegen, direct spoelen op de tv (Shared/Player/Build176Player.swift)
do {
    eq(Preview176.style(device: .tv, surface: .card, hasTrailer: false), .motion, "tv-kaart: beweging")
    eq(Preview176.style(device: .tv, surface: .hero, hasTrailer: true), .none, "tv-hero: niets")
    eq(Preview176.style(device: .phone, surface: .card, hasTrailer: true), .none, "telefoon-kaart: niets")
    eq(Preview176.style(device: .phone, surface: .hero, hasTrailer: true), .trailer, "telefoon-hero: trailer")
    eq(Preview176.style(device: .pad, surface: .card, hasTrailer: true), .trailer, "iPad-kaart: trailer")
    eq(Preview176.style(device: .mac, surface: .card, hasTrailer: false), .none, "Mac zonder trailer")
    check(Preview176.allowed(enabled: true, saver: false, locked: false, kidsBlocked: false, reduceMotion: false, playing: false), "voorvertoning mag")
    check(!Preview176.allowed(enabled: false, saver: false, locked: false, kidsBlocked: false, reduceMotion: false, playing: false), "schakelaar uit")
    check(!Preview176.allowed(enabled: true, saver: true, locked: false, kidsBlocked: false, reduceMotion: false, playing: false), "data besparen")
    check(!Preview176.allowed(enabled: true, saver: false, locked: true, kidsBlocked: false, reduceMotion: false, playing: false), "vergrendeld")
    check(!Preview176.allowed(enabled: true, saver: false, locked: false, kidsBlocked: true, reduceMotion: false, playing: false), "kinderprofiel")
    check(!Preview176.allowed(enabled: true, saver: false, locked: false, kidsBlocked: false, reduceMotion: false, playing: true), "er speelt iets")
    var h = Preview176.Hover()
    h.enter("a", at: 10)
    check(!h.shouldStart("a", at: 11.5), "hover: nog niet na 1,5 s")
    h.enter("a", at: 11.8)
    check(h.shouldStart("a", at: 12), "hover: na 2 s (opnieuw binnen telt niet opnieuw)")
    check(!h.shouldStart("b", at: 12), "hover: andere kaart")
    h.enter("b", at: 12); check(!h.shouldStart("b", at: 13), "hover: nieuwe kaart begint opnieuw")
    h.leave("a"); check(h.id == "b", "hover: weg van een oude kaart verandert niets")
    h.leave("b"); check(!h.shouldStart("b", at: 20), "hover: weg = niet starten")

    check(Brightness176.inZone(x: 100, width: 400) && !Brightness176.inZone(x: 250, width: 400), "zone links")
    check(!Brightness176.inZone(x: 10, width: 0), "zone zonder breedte")
    eq(Brightness176.classify(startX: 50, width: 400, dx: 2, dy: 5), nil, "te weinig beweging")
    eq(Brightness176.classify(startX: 50, width: 400, dx: 3, dy: -40), .brightness, "links verticaal = helderheid")
    eq(Brightness176.classify(startX: 300, width: 400, dx: 3, dy: -40), .other, "rechts verticaal = anders (zappen)")
    eq(Brightness176.classify(startX: 50, width: 400, dx: 40, dy: 10), .other, "horizontaal = anders")
    eq(Brightness176.value(start: 0.5, dy: -100, height: 500), 0.75, "omhoog = lichter")
    eq(Brightness176.value(start: 0.5, dy: 1000, height: 500), 0, "niet onder 0")
    eq(Brightness176.value(start: 0.9, dy: -400, height: 500), 1, "niet boven 1")
    check(Brightness176.enabled(locked: false, casting: false, external: false), "helderheid aan")
    check(!Brightness176.enabled(locked: true, casting: false, external: false), "niet als vergrendeld")
    check(!Brightness176.enabled(locked: false, casting: true, external: false), "niet tijdens casten")
    eq(Brightness176.percent(0.456), 46, "procent")
    var bs = Brightness176.Session()
    eq(bs.end(), nil, "niets aangepast: niets terugzetten")
    eq(bs.begin(current: 0.4), 0.4, "start")
    _ = bs.begin(current: 0.8)
    eq(bs.end(), 0.4, "terug naar het origineel")
    eq(bs.end(), nil, "daarna vergeten")

    eq(Skip176.click(scrubbing: false), .direct, "klik zonder voorbeeld = direct")
    eq(Skip176.click(scrubbing: true), .scrubStep, "klik met voorbeeld = voorbeeld verschuiven")
    check(Skip176.canSkip(isLive: true, canTimeshift: true, duration: 0), "live met terugkijken")
    check(!Skip176.canSkip(isLive: true, canTimeshift: false, duration: 0), "live zonder terugkijken")
    check(Skip176.canSkip(isLive: false, canTimeshift: false, duration: 100) && !Skip176.canSkip(isLive: false, canTimeshift: false, duration: 0), "film")
    var ch = Skip176.Chain()
    var r = ch.jump(forward: true, now: 0, current: 100, duration: 1000)
    check(r.target == 110 && r.total == 10, "eerste sprong")
    r = ch.jump(forward: true, now: 0.5, current: 101, duration: 1000)
    check(r.target == 120 && r.total == 20, "snel erachter telt op")
    r = ch.jump(forward: false, now: 1.0, current: 102, duration: 1000)
    check(r.target == 110 && r.total == 10, "terug in de reeks")
    r = ch.jump(forward: false, now: 5, current: 112, duration: 1000)
    check(r.target == 102 && r.total == -10, "na een pauze opnieuw vanaf de echte tijd")
    r = ch.jump(forward: false, now: 20, current: 4, duration: 1000)
    check(r.target == 0 && r.total == -4, "niet voor het begin")
    r = ch.jump(forward: true, now: 40, current: 995, duration: 1000)
    eq(r.target, 999, "niet voorbij het eind")
    eq(Skip176.label(-20), "−20 s", "label terug")
    eq(Skip176.label(10), "+10 s", "label vooruit")
}


// MARK: build 177 (Shared/Account/Build177.swift)
// De gedeelde gevallen komen uit docs/build177_cases.json (zelfde als web/js/build177.js en Build177Logic.kt).
do {
    let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let paths = [here.appendingPathComponent("docs/build177_cases.json"),
                 URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .deletingLastPathComponent().appendingPathComponent("docs/build177_cases.json")]
    let caseData = paths.lazy.compactMap { try? Data(contentsOf: $0) }.first
    check(caseData != nil, "177: docs/build177_cases.json gevonden")
    let C = caseData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    func cases(_ k: String) -> [Any] { ((C[k] as? [String: Any])?["cases"] as? [Any]) ?? [] }
    func optInt(_ v: Any?) -> Int? { v is NSNull || v == nil ? nil : (v as? NSNumber)?.intValue }
    func optStr(_ v: Any?) -> String? { v as? String }
    func b(_ v: Any?) -> Bool { (v as? NSNumber)?.boolValue ?? false }
    let iso = ISO8601DateFormatter()
    func t(_ v: Any?) -> Double { iso.date(from: v as? String ?? "")?.timeIntervalSince1970 ?? -1 }

    check(cases("clean").count >= 8 && cases("column").count >= 8, "177: gevallen geladen")
    for case let c as [Any] in cases("clean") {
        let input = (c[0] as? [[Any]]) ?? [], want = (c[1] as? [[Any]]) ?? []
        let got = Build177.clean(titles: input.map { $0[0] as? String ?? "" }, starts: input.map { t($0[1]) }, ends: input.map { t($0[2]) })
        let exp = want.map { Build177.Cleaned(index: optInt($0[0]) ?? -1, start: t($0[1]), end: t($0[2])) }
        eq(got, exp, "clean \(input.map { $0[0] as? String ?? "" })")
    }
    for case let c as [Any] in cases("column") {
        let a = (c[0] as? [Any]) ?? [], w = (c[1] as? [Any]) ?? []
        let col = Build177.column(count: optInt(a[0]) ?? 0, nowIndex: optInt(a[1]), firstFuture: optInt(a[2]),
                                  today: b(a[3]), nowCard: b(a[4]))
        let rows = col.rows.map { r -> String in
            switch r {
            case .program(let i): return "p\(i)"
            case .now(let i): return "n" + (i.map(String.init) ?? "")
            }
        }
        eq(rows, (w[0] as? [String]) ?? [], "column regels \(a)")
        eq(col.focus, optInt(w[1]), "column focus \(a)")
        eq(col.anchor, optInt(w[2]), "column anker \(a)")
    }
    for case let c as [Any] in cases("releaseStops") {
        eq(Build177.releaseStops(releasing: optStr(c[0]) ?? "", pending: optStr(c[1]), playing: optStr(c[2])), b(c[3]), "releaseStops \(c)")
    }
    for case let c as [Any] in cases("secondsToNextMinute") {
        eq(Build177.secondsToNextMinute((c[0] as? NSNumber)?.doubleValue ?? 0), (c[1] as? NSNumber)?.doubleValue ?? 0, "minuut \(c)")
    }
    check(Build177.vlcOffMain(silent: true, preview: false, wasOffMain: false), "stil voorbeeld: VLC buiten de hoofdthread")
    check(Build177.vlcOffMain(silent: false, preview: true, wasOffMain: false), "gidsvoorbeeld: VLC buiten de hoofdthread")
    check(Build177.vlcOffMain(silent: false, preview: false, wasOffMain: true), "na volledig scherm blijft het zo")
    check(!Build177.vlcOffMain(silent: false, preview: false, wasOffMain: false), "gewone speler: hoofdthread")
    eq(Build177.titleKey("  De   Frogers "), "de frogers", "titelsleutel")
}

// MARK: build 178: sport-logo's (Shared/Sport/SportLogos178.swift)
// De gedeelde gevallen komen uit docs/sportlogos_cases.json (zelfde als web/js/sportlogos.js en SportLogos178Logic.kt).
do {
    let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let paths = [here.appendingPathComponent("docs/sportlogos_cases.json"),
                 URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .deletingLastPathComponent().appendingPathComponent("docs/sportlogos_cases.json")]
    let caseData = paths.lazy.compactMap { try? Data(contentsOf: $0) }.first
    check(caseData != nil, "logo's: docs/sportlogos_cases.json gevonden")
    let C = caseData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    func rows(_ k: String) -> [[Any]] { (C[k] as? [[Any]]) ?? [] }
    func s(_ v: Any?) -> String? { v as? String }
    func strs(_ v: Any?) -> [String] { (v as? [String]) ?? [] }
    func b(_ v: Any?) -> Bool { (v as? NSNumber)?.boolValue ?? false }
    func d(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }
    typealias G = SportLogos178

    check(rows("keys").count >= 10 && rows("teamArt").count >= 8, "logo's: gevallen geladen")
    for c in rows("keys") { eq(G.keys(s(c[0]) ?? ""), strs(c[1]), "sleutels \(c[0])") }
    let index = (C["matchIndex"] as? [String: String]) ?? [:]
    for c in rows("match") { eq(G.match(G.keys(s(c[0]) ?? ""), in: index), s(c[1]), "zoeken \(c[0])") }
    if let bi = C["buildIndex"] as? [String: Any] {
        let teams = ((bi["teams"] as? [[String: Any]]) ?? []).map { (names: strs($0["names"]), logo: s($0["logo"]) ?? "") }
        eq(G.buildIndex(teams), (bi["expect"] as? [String: String]) ?? ["?": "?"], "index uit een teamlijst")
    } else { check(false, "buildIndex ontbreekt") }
    for c in rows("sportsDBThumb") { eq(G.sportsDBThumb(s(c[0]) ?? ""), s(c[1]), "TheSportsDB-badge \(c[0])") }
    for c in rows("sportsDBSport") { eq(G.sportsDBSport(s(c[0]) ?? ""), s(c[1]) ?? "", "TheSportsDB-sport \(c[0])") }
    for c in rows("leagueSlug") { eq(G.leagueSlug(s(c[0]) ?? ""), s(c[1]), "slug \(c[0])") }
    for c in rows("site") { eq(G.site(s(c[0]) ?? ""), s(c[1]), "site \(c[0])") }
    for c in rows("competitionURLs") { eq(G.competitionURLs(s(c[0]) ?? "", small: b(c[1])), strs(c[2]), "competitie-adressen \(c[0]) \(c[1])") }
    for c in rows("espnLeagues") { eq(G.espnLeagues(sport: s(c[0]) ?? "", competitionID: s(c[1]) ?? ""), strs(c[2]), "ESPN \(c[0]) \(c[1])") }
    for c in rows("countryCode") { eq(G.countryCode(s(c[0]) ?? ""), s(c[1]), "land \(c[0])") }
    for c in rows("teamArt") { eq(G.teamArt(s(c[0]) ?? "", sport: s(c[1]) ?? "", competitionID: s(c[2]) ?? ""), s(c[3]) ?? "", "team \(c[0]) \(c[1])") }
    let urls = (C["urls"] as? [String: [[Any]]]) ?? [:]
    for c in urls["league"] ?? [] { eq(G.leagueURL(s(c[0]) ?? ""), s(c[1]) ?? "", "url competitie \(c[0])") }
    for c in urls["flag"] ?? [] { eq(G.flagURL(s(c[0]) ?? ""), s(c[1]) ?? "", "url vlag \(c[0])") }
    for c in urls["favicon"] ?? [] { eq(G.faviconURL(s(c[0]) ?? "", size: Int(d(c[1]))), s(c[2]) ?? "", "url favicon \(c[0])") }
    for c in urls["espnTeams"] ?? [] { eq(G.espnTeamsURL(s(c[0]) ?? ""), s(c[1]) ?? "", "url ESPN \(c[0])") }
    for c in urls["sportsDBSearch"] ?? [] { eq(G.sportsDBSearchURL(s(c[0]) ?? ""), s(c[1]) ?? "", "url TheSportsDB \(c[0])") }
    check((urls["sportsDBSearch"] ?? []).count >= 3, "logo's: adressen geladen")
    for c in rows("usable") { eq(G.usable(kind: s(c[0]) ?? "", age: d(c[1]), saver: b(c[2])), b(c[3]), "cache \(c)") }
    for c in rows("cacheName") { eq(G.cacheName(s(c[0]) ?? "", s(c[1]) ?? "", ext: s(c[2]) ?? ""), s(c[3]) ?? "", "cachenaam \(c[1])") }
}

// MARK: build 178 (Shared/Account/Build178.swift)
// De gedeelde gevallen komen uit docs/build178_cases.json (zelfde als web/js/build178.js en Build178Logic.kt).
do {
    let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let paths = [here.appendingPathComponent("docs/build178_cases.json"),
                 URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .deletingLastPathComponent().appendingPathComponent("docs/build178_cases.json")]
    let caseData = paths.lazy.compactMap { try? Data(contentsOf: $0) }.first
    check(caseData != nil, "178: docs/build178_cases.json gevonden")
    let C = caseData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    func cases(_ k: String) -> [Any] { ((C[k] as? [String: Any])?["cases"] as? [Any]) ?? [] }
    func str(_ v: Any?) -> String? {
        switch v {
        case let s as String: return s
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "1" : "0" }
            return n.stringValue
        default: return nil
        }
    }
    func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }
    func optBool(_ v: Any?) -> Bool? { v is NSNull || v == nil ? nil : (v as? NSNumber)?.boolValue }
    let iso = ISO8601DateFormatter()
    func t(_ v: Any?) -> Double { iso.date(from: v as? String ?? "")?.timeIntervalSince1970 ?? -1 }
    func strMap(_ v: Any?) -> [String: String] { (v as? [String: Any] ?? [:]).compactMapValues { str($0) } }

    check(cases("durationDays").count >= 15 && cases("m3uURL").count >= 15 && cases("simpleTable").count >= 3, "178: gevallen geladen")
    for case let c as [Any] in cases("durationDays") {
        eq(Build178.days(fromDuration: str(c[0])), int(c[1]), "duur \(c[0])")
    }
    for case let c as [Any] in cases("xtreamDays") {
        eq(Build178.xtreamDays(archive: str(c[0]), duration: str(c[1])), int(c[2]), "xtream \(c[0]) \(c[1])")
    }
    for case let c as [Any] in cases("stalkerDays") {
        eq(Build178.stalkerDays(archive: str(c[0]), duration: str(c[1])), int(c[2]), "stalker \(c[0]) \(c[1])")
    }
    for case let c as [Any] in cases("m3u") {
        let w = (c[2] as? [Any]) ?? []
        let got = Build178.m3u(attrs: strMap(c[0]), header: strMap(c[1]))
        eq(got, Build178.M3UCatchup(days: int(w[0]), type: str(w[1]), source: str(w[2])), "m3u \(c[0]) \(c[1])")
    }
    for case let c as [Any] in cases("xtreamURL") {
        let got = Build178.xtreamURL(server: str(c[0]) ?? "", user: str(c[1]) ?? "", pass: str(c[2]) ?? "", streamID: str(c[3]) ?? "",
                                     start: t(c[4]), end: t(c[5]), timeZone: TimeZone(identifier: str(c[6]) ?? "UTC")!)
        eq(got, str(c[7]) ?? "", "xtream-url \(c[6])")
    }
    for case let c as [Any] in cases("m3uURL") {
        let got = Build178.m3uURL(stream: str(c[0]) ?? "", type: str(c[1]), source: str(c[2]), start: t(c[3]), end: t(c[4]),
                                  now: t(c[5]), timeZone: TimeZone(identifier: str(c[6]) ?? "UTC")!)
        eq(got, str(c[7]), "m3u-url \(c[0])")
    }
    for case let c as [Any] in cases("replay") {
        eq(Build178.replayable(start: t(c[0]), end: t(c[1]), now: t(c[2]), catchupDays: int(c[3]), archive: optBool(c[4])),
           optBool(c[5]) ?? false, "replay \(c)")
    }
    for case let c as [Any] in cases("dayOffsets") {
        eq(Build178.dayOffsets(maxCatchupDays: int(c[0]), futureWithGuide: ((c[1] as? [Any]) ?? []).map(int)),
           ((c[2] as? [Any]) ?? []).map(int), "dagen \(c)")
    }
    for case let c as [Any] in cases("keep") {
        eq(Build178.keep(start: t(c[0]), end: t(c[1]), now: t(c[2]), back: int(c[3]), ahead: int(c[4])), optBool(c[5]) ?? false, "venster \(c)")
    }
    for case let c as [Any] in cases("simpleTable") {
        let got = Build178.simpleTable(Data((str(c[0]) ?? "").utf8))
        let want = ((c[1] as? [Any]) ?? []).compactMap { $0 as? [Any] }
        eq(got.count, want.count, "tabel aantal")
        for (g, w) in zip(got, want) {
            eq(g.title, str(w[0]) ?? "", "tabel titel")
            eq(g.start, t(w[1]), "tabel begin \(g.title)")
            eq(g.end, t(w[2]), "tabel einde \(g.title)")
            eq(g.archive, optBool(w[3]), "tabel archief \(g.title)")
        }
    }
    for case let c as [Any] in cases("merge") {
        let guide = ((c[0] as? [Any]) ?? []).compactMap { $0 as? [Any] }.map { (title: str($0[0]) ?? "", start: t($0[1]), end: t($0[2])) }
        let arch = ((c[1] as? [Any]) ?? []).compactMap { $0 as? [Any] }
            .map { (title: str($0[0]) ?? "", start: t($0[1]), end: t($0[2]), archive: optBool($0[3])) }
        let got = Build178.merge(guide: guide, archive: arch).map { "\($0.title)|\(Int($0.start))|\(Int($0.end))|\($0.archive.map(String.init) ?? "nil")" }
        let want = ((c[2] as? [Any]) ?? []).compactMap { $0 as? [Any] }
            .map { "\(str($0[0]) ?? "")|\(Int(t($0[1])))|\(Int(t($0[2])))|\(optBool($0[3]).map(String.init) ?? "nil")" }
        eq(got, want, "samenvoegen")
    }
    for case let c as [Any] in cases("summary") {
        let sum = Build178.summary(((c[0] as? [Any]) ?? []).map { int($0) })
        let w: [Int] = ((c[1] as? [Any]) ?? []).map { int($0) }
        eq(sum.channels, w.first ?? -1, "samenvatting zenders \(c[0])")
        eq(sum.days, w.last ?? -1, "samenvatting dagen \(c[0])")
    }
    eq(Build178.text("Tk9TIEpvdXJuYWFs"), "NOS Journaal", "base64-titel")
    eq(Build178.text("Test"), "Test", "korte gewone titel blijft")
}

// MARK: build 179 (Shared/Account/Build179.swift, Apple-agent A: punten 1, 3, 5, 12, 13)
// De gedeelde gevallen komen uit docs/build179_cases.json (zelfde als web/js/build179.js en Build179Logic.kt).
do {
    let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let paths = [here.appendingPathComponent("docs/build179_cases.json"),
                 URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .deletingLastPathComponent().appendingPathComponent("docs/build179_cases.json")]
    let caseData = paths.lazy.compactMap { try? Data(contentsOf: $0) }.first
    check(caseData != nil, "179: docs/build179_cases.json gevonden")
    let C = caseData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    func cases(_ k: String) -> [Any] { ((C[k] as? [String: Any])?["cases"] as? [Any]) ?? [] }
    func str(_ v: Any?) -> String? { v as? String }
    func dbl(_ v: Any?) -> Double? { v is NSNull ? nil : (v as? NSNumber)?.doubleValue }
    func bool(_ v: Any?) -> Bool { (v as? NSNumber)?.boolValue ?? false }
    func strs(_ v: Any?) -> [String] { (v as? [Any] ?? []).compactMap { $0 as? String } }
    func ints(_ v: Any?) -> [Int] { (v as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue } }

    check(cases("refresh").count >= 15 && cases("sort").count >= 5 && cases("zapSearch").count >= 10, "179: gevallen geladen")
    for case let c as [Any] in cases("refresh") {
        let got = Build179.refreshPlan(catalog: str(c[0]), epg: str(c[1]), lastFull: dbl(c[2]), lastEpg: dbl(c[3]),
                                       now: dbl(c[4]) ?? 0, saver: bool(c[5]), allowCellular: bool(c[6]))
        eq(got.rawValue, str(c[7]) ?? "", "179 verversen \(c)")
    }
    for case let c as [Any] in cases("engineFirst") {
        eq(Build179.firstEngine(order: strs(c[0]), remembered: str(c[1])), str(c[2]) ?? "", "179 eerste engine \(c)")
    }
    for case let c as [Any] in cases("engineSwitch") {
        eq(Build179.shouldSwitch(error: bool(c[0]), firstFrame: bool(c[1]), sinceStart: dbl(c[2]) ?? 0, stalled: dbl(c[3]) ?? 0,
                                 played: dbl(c[4]) ?? 0, switched: bool(c[5])), bool(c[6]), "179 wisselen \(c)")
    }
    for case let c as [Any] in cases("engineNext") {
        eq(Build179.nextEngine(order: strs(c[0]), current: str(c[1]) ?? "", switched: bool(c[2])), str(c[3]), "179 volgende \(c)")
    }
    for case let c as [Any] in cases("engineMemo") {
        eq(Build179.memoAfter(remembered: str(c[0]), started: str(c[1]) ?? "", switchedTo: str(c[2]), ok: bool(c[3])), str(c[4]),
           "179 onthouden \(c)")
    }
    for case let c as [String: Any] in cases("zapSearch") {
        let ch = (c["channels"] as? [[String: Any]]) ?? []
        let got = Build179.zapSearch(str(c["q"]) ?? "", names: ch.map { str($0["name"]) ?? "" },
                                     numbers: ch.map { ($0["number"] as? NSNumber)?.intValue })
        eq(got, ints(c["expect"]), "179 zappen zoeken '\(str(c["q"]) ?? "")'")
    }
    for case let c as [Any] in cases("zapCategories") {
        let favRaw: [Any] = (c[1] as? [Any]) ?? []
        let favs: [Bool] = favRaw.map { bool($0) }
        eq(Build179.zapCategories(groups: strs(c[0]), favorites: favs), strs(c[2]), "179 zap-tabs \(c)")
    }
    for case let c as [String: Any] in cases("sort") {
        let items = ((c["items"] as? [[String: Any]]) ?? []).map {
            Build179.SortItem(name: str($0["name"]) ?? "", year: ($0["year"] as? NSNumber)?.intValue,
                              added: dbl($0["added"]), rating: dbl($0["rating"]))
        }
        eq(Build179.sortOrder(items, mode: .from(str(c["mode"]))), ints(c["expect"]), "179 sorteren \(str(c["mode"]) ?? "")")
    }
    for case let c as [Any] in cases("sortKey") {
        eq(Build179.sortKey(server: str(c[0]) ?? "", kind: str(c[1]) ?? "", category: str(c[2]) ?? ""), str(c[3]) ?? "", "179 sorteersleutel")
    }
    for case let c as [String: Any] in cases("sortMerge") {
        func m(_ v: Any?) -> [String: Build179.SortEntry] {
            ((v as? [String: Any]) ?? [:]).compactMapValues { e in
                guard let d = e as? [String: Any] else { return nil }
                return Build179.SortEntry(value: str(d["value"]) ?? "", at: str(d["at"]) ?? "")
            }
        }
        eq(Build179.sortMerge(m(c["a"]), m(c["b"])), m(c["expect"]), "179 sorteren samenvoegen")
    }
    for case let c as [Any] in cases("cleanupAllowed") {
        eq(Build179.cleanupAllowed(old: Int(dbl(c[0]) ?? 0), new: Int(dbl(c[1]) ?? 0), complete: bool(c[2])), bool(c[3]), "179 opruimen mag \(c)")
    }
    for case let c as [Any] in cases("cleanupAction") {
        eq(Build179.cleanupAction(present: bool(c[0]), elsewhere: bool(c[1])).rawValue, str(c[2]) ?? "", "179 opruimen \(c)")
    }
    let day100: Double = 8_640_000
    let memoIn: [String: Build179.EngineMemo] = ["a": Build179.EngineMemo(e: "vlc", at: 0), "b": Build179.EngineMemo(e: "apple", at: day100)]
    let memo = Build179.pruneMemo(memoIn, now: day100)
    eq(Array(memo.keys), ["b"], "179 onthouden ouder dan 60 dagen weg")
    eq(Build179.memoKey(server: "ABC", live: true, kind: "live", id: "12"), "abc|12", "179 sleutel live")
    eq(Build179.memoKey(server: "ABC", live: false, kind: "movie", id: "7"), "abc|movie:7", "179 sleutel film")
}

// MARK: build 179 (X2): stream stopt na ±27 s of ±1 minuut

do {
    // herverbinden: live met beeld vijf pogingen met oplopende wachttijd, zonder beeld twee, films één
    eq(Stream179.retryDelay(attempt: 0, live: true, hadPicture: true), 0.5, "live eerste poging snel")
    eq(Stream179.retryDelay(attempt: 4, live: true, hadPicture: true), 8, "live vijfde poging")
    eq(Stream179.retryDelay(attempt: 5, live: true, hadPicture: true), nil, "live na vijf pogingen opgeven")
    eq(Stream179.retryDelay(attempt: 1, live: true, hadPicture: false), 3, "live zonder beeld tweede poging")
    eq(Stream179.retryDelay(attempt: 2, live: true, hadPicture: false), nil, "live zonder beeld na twee opgeven")
    eq(Stream179.retryDelay(attempt: 0, live: false, hadPicture: true), 1.5, "film één poging")
    eq(Stream179.retryDelay(attempt: 1, live: false, hadPicture: true), nil, "film na één opgeven")
    eq(Stream179.retryDelay(attempt: -1, live: true, hadPicture: true), nil, "negatieve poging")
    check(zip(Stream179.liveDelays, Stream179.liveDelays.dropFirst()).allSatisfy { $0 < $1 }, "wachttijden lopen op")
    eq(Stream179.retryDelay(attempt: 1, live: true, hadPicture: true, outage: 10), 1.5, "storing 10 s: door")
    eq(Stream179.retryDelay(attempt: 1, live: true, hadPicture: true, outage: 46), nil, "storing langer dan 45 s: opgeven")
    // respijt na laden: oude status telt niet, een echte fout daarna wel
    check(Stream179.terminalIsStale(sinceLoad: 0.5, leftTerminal: false), "oude status vlak na laden")
    check(!Stream179.terminalIsStale(sinceLoad: 0.5, leftTerminal: true), "na openen is afgelopen echt")
    check(!Stream179.terminalIsStale(sinceLoad: 4.5, leftTerminal: false), "na het respijt is afgelopen echt")
    // één verbinding tegelijk
    check(Stream179.mayOpen(closing: 0, waited: 0), "niets aan het sluiten: meteen openen")
    check(!Stream179.mayOpen(closing: 1, waited: 0.2), "voorbeeld sluit nog: wachten")
    check(!Stream179.mayOpen(closing: 2, waited: 2.4), "twee voorbeelden sluiten nog: wachten")
    check(Stream179.mayOpen(closing: 1, waited: 2.5), "niet langer dan 2,5 s wachten")
    // voorbeeld: kale MPEG-TS meteen met VLC
    check(!Stream179.previewApple(scheme: "http", pathExtension: "ts"), ".ts met VLC")
    check(!Stream179.previewApple(scheme: "https", pathExtension: "MKV"), ".mkv met VLC")
    check(Stream179.previewApple(scheme: "http", pathExtension: "m3u8"), "HLS met Apple")
    check(Stream179.previewApple(scheme: "HTTPS", pathExtension: ""), "zonder extensie eerst Apple")
    check(!Stream179.previewApple(scheme: "rtsp", pathExtension: ""), "rtsp met VLC")
    check(!Stream179.previewApple(scheme: nil, pathExtension: "m3u8"), "zonder schema met VLC")
    // reden van de stop
    eq(Stream179.reason(error: true, ended: true, live: true, stalledFor: 0), .error, "fout gaat voor")
    eq(Stream179.reason(error: false, ended: true, live: true, stalledFor: 0), .serverClosed, "live afgelopen = server sloot")
    eq(Stream179.reason(error: false, ended: true, live: false, stalledFor: 0), nil, "film afgelopen is geen storing")
    eq(Stream179.reason(error: false, ended: false, live: true, stalledFor: 15.5), .timeout, "15 s geen beeld")
    eq(Stream179.reason(error: false, ended: false, live: true, stalledFor: 14), nil, "14 s is nog geen time-out")
    eq(Stream179.reason(error: false, ended: false, live: false, stalledFor: 60), nil, "film bufferen is geen time-out")
    var stops: [Stream179.Stop] = []
    for i in 0..<12 {
        Stream179.push(&stops, Stream179.Stop(when: Double(i), reason: .serverClosed, after: 27, engine: "vlc", format: "ts", live: true))
    }
    eq(stops.count, 10, "hoogstens tien stops")
    eq(stops.first?.when, 11, "nieuwste eerst")
}

// MARK: build 179, punten 7 en 8: ESPN-scores en teamkleuren (Shared/Sport/Build179Sport.swift)
// De gedeelde gevallen komen uit docs/build179_cases.json (zelfde als web/js/build179.js en Build179Logic.kt).
do {
    let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let paths = [here.appendingPathComponent("docs/build179_cases.json"),
                 URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .deletingLastPathComponent().appendingPathComponent("docs/build179_cases.json")]
    let caseData = paths.lazy.compactMap { try? Data(contentsOf: $0) }.first
    check(caseData != nil, "179 sport: docs/build179_cases.json gevonden")
    let C = caseData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    func cases(_ k: String) -> [Any] { ((C[k] as? [String: Any])?["cases"] as? [Any]) ?? [] }
    func optInt(_ v: Any?) -> Int? { v is NSNull ? nil : (v as? NSNumber)?.intValue }
    check(cases("teamEq").count >= 10 && cases("espnLink").count >= 10 && cases("teamColor").count >= 10,
          "179 sport: gevallen geladen")
    for case let c as [Any] in cases("teamEq") {
        eq(Sport179.teamEq(c[0] as? String ?? "", c[1] as? String ?? ""), (c[2] as? Bool) ?? false, "teamEq \(c[0]) ~ \(c[1])")
    }
    for case let c as [String: Any] in cases("espnLink") {
        let g = c["guide"] as? [String: Any] ?? [:]
        let events: [EspnEvent179] = ((c["events"] as? [[String: Any]]) ?? []).map { e in
            func team(_ v: Any?) -> EspnTeam179 {
                let names = (v as? [String]) ?? []
                return EspnTeam179(id: "", names: names, abbreviation: "", score: nil, color: nil, alternateColor: nil, logo: nil)
            }
            return EspnEvent179(id: e["id"] as? String ?? "", league: "soccer/ned.1",
                                start: Date(timeIntervalSince1970: (e["start"] as? NSNumber)?.doubleValue ?? 0),
                                state: "pre", detail: "", clock: "", home: team(e["home"]), away: team(e["away"]))
        }
        let got = Sport179.match(home: g["home"] as? String ?? "", away: g["away"] as? String ?? "",
                                 start: Date(timeIntervalSince1970: (g["start"] as? NSNumber)?.doubleValue ?? 0), in: events)
        eq(got?.id, c["expect"] as? String, "espnLink \(g["home"] ?? "") - \(g["away"] ?? "")")
    }
    for case let c as [Any] in cases("scoreText") {
        eq(Sport179.scoreText(state: c[0] as? String ?? "", home: optInt(c[1]), away: optInt(c[2]), clock: c[3] as? String),
           c[4] as? String, "scoreText \(c)")
    }
    for case let c as [Any] in cases("teamColor") {
        let cands = ((c[0] as? [Any]) ?? []).compactMap { Sport179.hex($0 as? String) }
        let got = Sport179.teamColor(cands, fallback: Sport179.hex(c[1] as? String) ?? 0)
        eq(Sport179.hexString(got), c[2] as? String ?? "", "teamColor \(c[0])")
    }
    for case let c as [Any] in cases("contrast") {
        let v = Sport179.contrastWithWhite(Sport179.hex(c[0] as? String) ?? 0)
        eq((v * 100).rounded() / 100, (c[1] as? NSNumber)?.doubleValue ?? -1, "contrast \(c[0])")
    }
    // ESPN-antwoorden lezen
    let board = """
    {"events":[{"id":"9","date":"2026-11-15T13:30Z","competitions":[{"date":"2026-11-15T13:30Z",
     "status":{"displayClock":"67'","type":{"state":"in","shortDetail":"67'"}},
     "competitors":[{"homeAway":"away","score":"1","team":{"id":"2","displayName":"AFC Ajax","abbreviation":"AJA","color":"d2122e"}},
                    {"homeAway":"home","score":"2","team":{"id":"1","displayName":"PSV Eindhoven","shortDisplayName":"PSV","abbreviation":"PSV","color":"ED1C24","alternateColor":"zzz"}}]}]}]}
    """
    let ev = Sport179.parseScoreboard(Data(board.utf8), league: "soccer/ned.1")
    eq(ev.count, 1, "scoreboard: één wedstrijd")
    eq(ev.first?.home.displayName, "PSV Eindhoven", "scoreboard: thuisploeg")
    eq(ev.first?.home.alternateColor, nil, "scoreboard: ongeldige kleur overgeslagen")
    eq(ev.first.flatMap(Sport179.status), "2\u{2013}1 \u{00B7} 67'", "scoreboard: stand")
    eq(ev.first?.start.timeIntervalSince1970, 1794749400, "scoreboard: datum zonder seconden")
    let table = """
    {"children":[{"name":"Eredivisie","standings":{"entries":[
     {"team":{"displayName":"Ajax","abbreviation":"AJA"},"stats":[{"name":"rank","value":2},{"name":"points","value":30},{"name":"gamesPlayed","value":12}]},
     {"team":{"displayName":"PSV","abbreviation":"PSV"},"stats":[{"name":"rank","value":1},{"name":"points","value":33},{"name":"gamesPlayed","value":12}]}]}}]}
    """
    let tables = Sport179.parseStandings(Data(table.utf8))
    eq(tables.first?.rows.map(\.displayName) ?? [], ["PSV", "Ajax"], "stand op plaats")
    eq(Sport179.rank("AFC Ajax", in: tables), 2, "plaats van Ajax")
    eq(Sport179.espnLeague(competitionID: "eredivisie", sport: "football"), "soccer/ned.1", "eredivisie → ned.1")
    eq(Sport179.espnLeague(competitionID: "", sport: "darts"), nil, "darts: geen scores")
}

// MARK: build 179, punten 9, 10, 11 en 16 (Shared/Account/Build179Media.swift)
do {
    let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let paths = [here.appendingPathComponent("docs/build179_cases.json"),
                 URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .deletingLastPathComponent().appendingPathComponent("docs/build179_cases.json")]
    let caseData = paths.lazy.compactMap { try? Data(contentsOf: $0) }.first
    let C = caseData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    func cases(_ k: String) -> [Any] { ((C[k] as? [String: Any])?["cases"] as? [Any]) ?? [] }
    check(cases("ratingText").count >= 8 && cases("forYou").count >= 4 && cases("webdavParse").count >= 12, "179 media: gevallen geladen")
    for case let c as [Any] in cases("ratingText") {
        eq(Build179.ratingText(c[0] as? String ?? "", (c[1] as? NSNumber)?.doubleValue), c[2] as? String, "ratingText \(c)")
    }
    for case let c as [String: Any] in cases("forYou") {
        let titles: [Build179.Candidate] = ((c["titles"] as? [[String: Any]]) ?? []).map {
            Build179.Candidate(key: $0["key"] as? String ?? "", title: $0["title"] as? String ?? "",
                               genres: $0["genres"] as? [String] ?? [], cast: $0["cast"] as? [String] ?? [],
                               rating: ($0["rating"] as? NSNumber)?.doubleValue ?? 0)
        }
        func set(_ k: String) -> Set<String> { Set((c[k] as? [String]) ?? []) }
        func counts(_ k: String) -> [String: Int] { ((c[k] as? [String: Any]) ?? [:]).compactMapValues { ($0 as? NSNumber)?.intValue } }
        let got = Build179.forYou(titles, liked: set("liked"), disliked: set("disliked"), watched: set("watched"),
                                  blocked: set("blocked"), recLiked: counts("recLiked"), recWatched: counts("recWatched"))
        eq(got, (c["expect"] as? [String]) ?? [], "forYou \(c["liked"] ?? "") \(c["watched"] ?? "")")
    }
    for case let c as [String: Any] in cases("webdavParse") {
        let path = c["path"] as? String ?? ""
        let w = c["expect"] as? [String: Any] ?? [:]
        let got = Build179.webdavParse(path)
        eq(got.kind, w["kind"] as? String ?? "", "webdav soort \(path)")
        if got.kind != "other" {
            eq(got.title, w["title"] as? String ?? "", "webdav titel \(path)")
            eq(got.year, (w["year"] as? NSNumber)?.intValue, "webdav jaar \(path)")
            eq(got.season, (w["season"] as? NSNumber)?.intValue, "webdav seizoen \(path)")
            eq(got.episode, (w["episode"] as? NSNumber)?.intValue, "webdav aflevering \(path)")
        }
    }
    // duimen samenvoegen: nieuwste at wint, gelijk = a, oude tombstones weg
    let now = 1_800_000_000.0
    let a = [Build179.Thumb(key: "tmdb:movie:1", value: 1, at: now - 10), Build179.Thumb(key: "tmdb:tv:2", value: 0, at: now - 100 * 86400)]
    let b = [Build179.Thumb(key: "tmdb:movie:1", value: -1, at: now - 10), Build179.Thumb(key: "tmdb:movie:3", value: -1, at: now)]
    eq(Build179.mergeThumbs(a, b, now: now), [Build179.Thumb(key: "tmdb:movie:1", value: 1, at: now - 10),
                                              Build179.Thumb(key: "tmdb:movie:3", value: -1, at: now)], "duimen samenvoegen")
    eq(Build179.thumbs(fromJSON: Build179.thumbsJSON(b)), b, "duimen JSON heen en terug")
    eq(Build179.thumbKey(tmdb: 550, isShow: false, server: "X", id: "9"), "tmdb:movie:550", "duimsleutel tmdb")
    eq(Build179.thumbKey(tmdb: nil, isShow: true, server: "ABC", id: "9"), "abc|series:9", "duimsleutel server")
    // IntroDB-antwoord en overslaan
    let seg = Build179.parseIntro(["ok": true, "intro": ["start": 60, "end": 120], "recap": ["start": 0, "end": 45],
                                   "credits": ["start": 2500]])
    eq(seg, Build179.Segments(introStart: 60, introEnd: 120, recapStart: 0, recapEnd: 45, creditsStart: 2500), "introdb lezen")
    eq(Build179.parseIntro(["ok": false, "error": "not_found"]), nil, "introdb niet gevonden")
    check(Build179.skip(at: 10, seg, userIntroStart: nil, userIntroEnd: 30)! == (45, true), "samenvatting overslaan")
    check(Build179.skip(at: 70, seg, userIntroStart: nil, userIntroEnd: 30)! == (120, false), "intro overslaan (IntroDB)")
    check(Build179.skip(at: 10, nil, userIntroStart: nil, userIntroEnd: 30)! == (30, false), "terugval eigen markering")
    check(Build179.skip(at: 200, seg, userIntroStart: nil, userIntroEnd: 30) == nil, "niets overslaan")
    let r = Build179.parseRatings(["ok": true, "ratings": [["source": "tmdb", "value": 8.4], ["source": "imdb", "value": 8.8],
                                                            ["source": "x", "value": 1]]])
    eq(r?.map { $0.source } ?? [], ["imdb", "tmdb"], "beoordelingen lezen en ordenen")
}

// MARK: build 179 (X3): iPhone Duo (Shared/UI/Build179Duo.swift)
do {
    // schermen in punten (@3x): binnen 626×890 (regulier), buiten 466×678 (compact)
    eq(Duo179.points(Duo179.innerPixels.w), 626, "binnenscherm breedte")
    eq(Duo179.points(Duo179.innerPixels.h), 890, "binnenscherm hoogte")
    eq(Duo179.points(Duo179.outerPixels.w), 466, "buitenscherm breedte")
    eq(Duo179.points(Duo179.outerPixels.h), 678, "buitenscherm hoogte")
    // tabbladen: compact = iPhone (max. 5), regulier = iPad; zelfde volgorde
    let compact = Duo179.tabs(compact: true, live: true, movies: true, series: true, sport: true, downloads: true, tv: false)
    eq(compact, [0, 1, 2, 3, 8], "compact met Sport: 5 tabbladen")
    check(compact.count <= 5, "compact nooit meer dan 5")
    eq(Duo179.tabs(compact: true, live: true, movies: true, series: true, sport: false, downloads: true, tv: false),
       [0, 1, 2, 3, 7], "compact zonder Sport: Categorieën")
    let wide = Duo179.tabs(compact: false, live: true, movies: true, series: true, sport: true, downloads: true, tv: false)
    eq(wide, [0, 1, 2, 3, 8, 7, 4, 6], "regulier: alles")
    check(Array(wide.prefix(compact.count)) == compact, "zelfde volgorde op beide schermen")
    eq(Duo179.tabs(compact: false, live: true, movies: true, series: true, sport: true, downloads: false, tv: true),
       [0, 1, 2, 3, 8, 7, 4, 5], "Apple TV")
    eq(Duo179.keepTab(2, available: compact), 2, "Films blijft bij dichtklappen")
    eq(Duo179.keepTab(4, available: compact), 0, "Zoeken → Home bij dichtklappen")
    // rasters: regulier altijd even, compact zoveel als past
    for w in stride(from: 300.0, through: 1400, by: 7) {
        let n = Duo179.columns(width: w, minItem: 150, spacing: 14, regular: true)
        check(n % 2 == 0 && n >= 2, "even kolommen bij \(w)")
    }
    eq(Duo179.columns(width: 626 - 32, minItem: 150, spacing: 14, regular: true), 2, "binnenscherm portret: 3 past, 2 even")
    eq(Duo179.columns(width: 890 - 32, minItem: 150, spacing: 14, regular: true), 4, "binnenscherm landschap: 5 past, 4 even")
    eq(Duo179.columns(width: 466 - 32, minItem: 150, spacing: 14, regular: false), 2, "buitenscherm portret")
    eq(Duo179.columns(width: 678 - 32, minItem: 150, spacing: 14, regular: false), 4, "buitenscherm landschap")
    eq(Duo179.columns(width: 0, minItem: 150, spacing: 14, regular: false), 2, "nog geen breedte")
    // tafelstand: horizontale vouw in het midden van het binnenscherm (landschap 890×626)
    let fold = Duo179.Rect(x: 0, y: 303, w: 890, h: 20)
    eq(Duo179.tabletop(container: 890, 626, fold: fold), Duo179.Tabletop(videoBottom: 323, controlsTop: 323), "tafelstand")
    eq(Duo179.tabletop(container: 890, 626, fold: nil), nil, "plat: schermvullend")
    eq(Duo179.tabletop(container: 626, 890, fold: Duo179.Rect(x: 303, y: 0, w: 20, h: 890)), nil, "boekstand: verticale vouw")
    eq(Duo179.tabletop(container: 890, 626, fold: Duo179.Rect(x: 0, y: 500, w: 890, h: 10)), nil, "onderste helft te klein")
    eq(Duo179.tabletop(container: 890, 626, fold: Duo179.Rect(x: 0, y: 313, w: 890, h: 0)), Duo179.Tabletop(videoBottom: 313, controlsTop: 313), "vouw zonder breedte")
    // AirPlay-video: VLC → Apple, één keer per route
    check(Duo179.switchForAirPlay(usingApple: false, airPlay: true, alreadyForThisRoute: false, preview: false, appleCanOpen: true), "VLC + AirPlay: wisselen")
    check(!Duo179.switchForAirPlay(usingApple: true, airPlay: true, alreadyForThisRoute: false, preview: false, appleCanOpen: true), "al Apple")
    check(!Duo179.switchForAirPlay(usingApple: false, airPlay: false, alreadyForThisRoute: false, preview: false, appleCanOpen: true), "geen AirPlay (ook CarPlay-audio)")
    check(!Duo179.switchForAirPlay(usingApple: false, airPlay: true, alreadyForThisRoute: true, preview: false, appleCanOpen: true), "niet heen en weer")
    check(!Duo179.switchForAirPlay(usingApple: false, airPlay: true, alreadyForThisRoute: false, preview: true, appleCanOpen: true), "geen voorbeeld")
    check(!Duo179.switchForAirPlay(usingApple: false, airPlay: true, alreadyForThisRoute: false, preview: false, appleCanOpen: false), "rtsp blijft VLC")
    check(Duo179.appleCanOpen(scheme: "HTTP", isFile: false), "http")
    check(!Duo179.appleCanOpen(scheme: "rtmp", isFile: false), "rtmp")
    check(Duo179.appleCanOpen(scheme: nil, isFile: true), "bestand")
}


// MARK: build 181: Bingr Premium (Shared/Account/Build181.swift; gedeelde gevallen uit docs/build181_cases.json)
do {
    let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let paths = [here.appendingPathComponent("docs/build181_cases.json"),
                 URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .deletingLastPathComponent().appendingPathComponent("docs/build181_cases.json")]
    let caseData = paths.lazy.compactMap { try? Data(contentsOf: $0) }.first
    check(caseData != nil, "build 181: docs/build181_cases.json gevonden")
    let cases = caseData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    // producten: zelfde id's als het contract
    let products = cases["products"] as? [String: Any] ?? [:]
    for plan in PremiumPlan181.allCases {
        eq(plan.productID, products[plan.rawValue] as? String ?? "", "product-id \(plan.rawValue)")
        eq(PremiumPlan181.from(productID: plan.productID), plan, "product-id → plan \(plan.rawValue)")
    }
    eq(PremiumPlan181.from(productID: products["lifetime_legacy"] as? String ?? ""), .lifetime, "oude Lifetime blijft Lifetime")
    eq(PremiumPlan181.from(productID: "nl.lrvdlinden.bingr.premium.week"), nil, "onbekend product")
    check(!PremiumVerify181.relevant(productID: "nl.lrvdlinden.bingr.lifetime", revoked: false), "oude Lifetime via LifetimeStore")
    check(PremiumVerify181.relevant(productID: "bingr.lifetime4999", revoked: false), "Lifetime 49,99 via PremiumStore")
    check(!PremiumVerify181.relevant(productID: "bingr.premium.yearly", revoked: true), "ingetrokken niet")
    // apple-gevallen: het plan uit het product-id
    for c in cases["apple"] as? [[String: Any]] ?? [] {
        let tx = c["tx"] as? [String: Any] ?? [:], ex = c["expect"] as? [String: Any] ?? [:]
        let plan = PremiumPlan181.from(productID: tx["productId"] as? String ?? "")
        switch ex["kind"] as? String {
        case "subscription": eq(plan?.rawValue, ex["plan"] as? String, "apple: \(c["name"] ?? "")")
        case "lifetime": eq(plan, .lifetime, "apple: \(c["name"] ?? "")")
        default: eq(plan, nil, "apple: \(c["name"] ?? "")")
        }
    }
    // client: premiumScreen
    let client = cases["client"] as? [[String: Any]] ?? []
    check(client.count >= 8, "build 181: client-gevallen")
    for c in client {
        let name = c["name"] as? String ?? "?"
        let e = c["entitlements"] as? [String: Any] ?? [:], ex = c["expect"] as? [String: Any] ?? [:]
        let now = ISODate167.parse(c["now"]) ?? Date()
        let s = PremiumUI181.screen(access: Access167.parse(e["access"]), premium: Premium181.parse(e["premium"]),
                                    now: now, offline: (c["offline"] as? Bool) ?? false)
        eq(s.blocked, (ex["blocked"] as? Bool) ?? false, "\(name): blocked")
        eq(s.paywall?.rawValue, ex["paywall"] as? String, "\(name): paywall")
        eq(s.trialBadge, (ex["trial_badge"] as? Bool) ?? false, "\(name): badge")
        eq(s.manage, ex["manage"] as? String, "\(name): manage")
    }
    // Apple: badge alleen als StoreKit ook eligible is
    let newAcc = Premium181(enabled: true, required: true, trialEligible: true)
    check(PremiumUI181.screen(access: .activate, premium: newAcc, now: Date(), offline: false, storeEligible: true).trialBadge, "badge met StoreKit")
    check(!PremiumUI181.screen(access: .activate, premium: newAcc, now: Date(), offline: false, storeEligible: false).trialBadge, "geen badge zonder StoreKit")
    check(PremiumUI181.showTrial(plan: .year, serverEligible: true, storeEligible: true), "proef op jaar")
    check(!PremiumUI181.showTrial(plan: .lifetime, serverEligible: true, storeEligible: true), "Lifetime nooit proef")
    check(!PremiumUI181.showTrial(plan: .month, serverEligible: false, storeEligible: true), "bestaand account geen proef")
    // voordeel t.o.v. maandelijks (contract: 33 % en 50 %)
    eq(PremiumUI181.savings(monthPrice: Decimal(string: "4.99"), price: Decimal(string: "19.99"), months: 6), 33, "halfjaar 33%")
    eq(PremiumUI181.savings(monthPrice: Decimal(string: "4.99"), price: Decimal(string: "29.99"), months: 12), 50, "jaar 50%")
    eq(PremiumUI181.savings(monthPrice: Decimal(string: "4.99"), price: Decimal(string: "4.99"), months: 1), nil, "maand geen voordeel")
    eq(PremiumUI181.savings(monthPrice: nil, price: Decimal(string: "29.99"), months: 12), nil, "zonder maandprijs")
    // status in Instellingen
    let t0 = ISODate167.parse("2026-12-05T10:00:00Z")!
    let exp = ISODate167.parse("2027-01-01T00:00:00Z")!
    eq(PremiumUI181.status(Premium181(active: true, source: "apple", plan: .year, expiresAt: exp, willRenew: true), now: t0),
       .renews(.year, on: exp), "verlengt")
    eq(PremiumUI181.status(Premium181(active: true, source: "stripe", plan: .month, expiresAt: exp, willRenew: false), now: t0),
       .ends(.month, on: exp), "opgezegd")
    eq(PremiumUI181.status(Premium181(active: true, source: "apple", plan: .half, expiresAt: exp, trialUntil: exp, willRenew: true), now: t0),
       .trial(.half, until: exp, renews: true), "proef")
    eq(PremiumUI181.status(Premium181(active: true, source: "legacy", plan: .lifetime), now: t0), .lifetime, "Lifetime")
    eq(PremiumUI181.status(Premium181(active: false, source: "apple", plan: .month, expiresAt: t0), now: t0), .none, "verlopen")
    check(!PremiumUI181.showStatus(Premium181(enabled: false)), "uit: geen statusregels")
    check(PremiumUI181.showStatus(Premium181(enabled: false, active: true, source: "apple", plan: .month)), "abonnement altijd zichtbaar")
    // apple_verify
    eq(PremiumVerify181.outcome(status: 200, error: nil, plan: "half"), .premium(.half), "verify half")
    eq(PremiumVerify181.outcome(status: 200, error: nil, plan: "lifetime"), .premium(.lifetime), "verify lifetime")
    eq(PremiumVerify181.outcome(status: 409, error: "owned_by_other_account", plan: nil), .otherAccount, "verify ander account")
    eq(PremiumVerify181.outcome(status: 400, error: "bad_transaction", plan: nil), .unavailable, "verify oude functie")
    eq(PremiumVerify181.outcome(status: nil, error: nil, plan: nil), .failed, "verify offline")
    check(!PremiumVerify181.shouldFinish(.failed) && PremiumVerify181.shouldFinish(.premium(.month)), "finish na verwerken")
    // publieke config
    eq(PremiumPublic181.parse(["premium": ["enabled": true, "apple": true, "trial_days": 3]]), PremiumPublic181(enabled: true, trialDays: 3), "config aan")
    eq(PremiumPublic181.parse(["premium": ["enabled": false, "apple": false, "trial_days": 0]]), PremiumPublic181(enabled: false, trialDays: 0), "config uit")
    eq(PremiumPublic181.parse([:]), nil, "oudere server")
}


// MARK: build 188: downloadwachtrij (Shared/Account/Build188.swift)

do {
    let t0 = Date(timeIntervalSince1970: 1_000)
    func w(_ id: String, _ s: Double) -> DownloadQueue188.Waiting { .init(id: id, since: t0.addingTimeInterval(s)) }
    eq(DownloadQueue188.maxConcurrent, 1, "build 188: standaard één download tegelijk")
    eq(DownloadQueue188.nextToStart(running: 0, waiting: [w("a", 1), w("b", 2)]), ["a"], "build 188: één start, de eerste in de rij")
    eq(DownloadQueue188.nextToStart(running: 1, waiting: [w("a", 1), w("b", 2)]), [], "build 188: plek bezet, niets starten")
    eq(DownloadQueue188.nextToStart(running: 3, waiting: [w("a", 1)]), [], "build 188: meer lopend dan de limiet (oude downloads), niets starten")
    eq(DownloadQueue188.nextToStart(running: 0, waiting: []), [], "build 188: lege rij")
    eq(DownloadQueue188.nextToStart(running: 0, waiting: [w("b", 5), w("a", 1), w("c", 3)]), ["a"], "build 188: volgorde op binnenkomst, niet op lijstplek")
    eq(DownloadQueue188.nextToStart(running: 0, waiting: [w("a", 1), w("b", 1)]), ["a"], "build 188: gelijk moment, lijstvolgorde")
    // nieuwe poging na een fout gaat achteraan: a faalt op t=10, b en c wachten sinds 2 en 3
    eq(DownloadQueue188.nextToStart(running: 0, waiting: [w("a", 10), w("b", 2), w("c", 3)]), ["b"], "build 188: nieuwe poging gaat achteraan")
    eq(DownloadQueue188.nextToStart(running: 1, waiting: [w("b", 2), w("c", 3)], limit: 2), ["b"], "build 188: limiet 2, één plek vrij")
    eq(DownloadQueue188.nextToStart(running: 0, waiting: [w("b", 2), w("c", 3)], limit: 0), ["b"], "build 188: limiet minimaal 1")
}


// MARK: build 189: sporennamen en pincodevakjes (Shared/Account/Build189.swift)

do {
    eq(TrackTitles189.unique(["Polish", "Dutch", "Polish", "Polish"]), ["Polish", "Dutch", "Polish (2)", "Polish (3)"], "build 189: gelijke sporen genummerd")
    eq(TrackTitles189.unique(["A", "B"]), ["A", "B"], "build 189: unieke namen blijven")
    eq(TrackTitles189.unique([]), [], "build 189: lege lijst")
    eq(TrackTitles189.unique(["x", "x"]).count, 2, "build 189: geen spoor verloren")
    eq(PINBoxes189.shown(pin: "", revealLast: true), ["", "", "", ""], "build 189: lege vakjes")
    eq(PINBoxes189.shown(pin: "48", revealLast: true), ["\u{2022}", "8", "", ""], "build 189: laatste cijfer even zichtbaar")
    eq(PINBoxes189.shown(pin: "48", revealLast: false), ["\u{2022}", "\u{2022}", "", ""], "build 189: daarna alles gemaskeerd")
    eq(PINBoxes189.shown(pin: "4812", revealLast: true), ["\u{2022}", "\u{2022}", "\u{2022}", "2"], "build 189: vol")
}


// MARK: build 191: pincode vergeten en tabbladen (Shared/Account/Build191.swift)

do {
    eq(PINReset191.target(profile: 5 as Int?, main: 1), 5, "build 191: reset raakt het profiel van het scherm")
    eq(PINReset191.target(profile: nil as Int?, main: 1), 1, "build 191: zonder profiel het hoofdprofiel")
    check(PINReset191.available(signedIn: true, email: "a@b.nl"), "build 191: reset met account")
    check(!PINReset191.available(signedIn: false, email: "a@b.nl"), "build 191: niet ingelogd = uitleg met support")
    check(!PINReset191.available(signedIn: true, email: " "), "build 191: zonder e-mailadres geen reset")
    check(!PINReset191.canSubmit(password: "", busy: false), "build 191: leeg wachtwoord")
    check(!PINReset191.canSubmit(password: "x", busy: true), "build 191: bezig")
    check(PINReset191.canSubmit(password: " x ", busy: false), "build 191: wachtwoord met spaties telt")
    check(PINReset191.turnsOffParentalLock(isMain: true) && !PINReset191.turnsOffParentalLock(isMain: false), "build 191: kinderslot alleen bij hoofdprofiel uit")
    eq(DetailTabs191.tabs(isSeries: true, hasEpisodes: true, hasSimilar: true, hasTrailers: true), [.episodes, .similar, .trailers], "build 191: serie alle tabs")
    eq(DetailTabs191.tabs(isSeries: false, hasEpisodes: true, hasSimilar: true, hasTrailers: false), [.similar], "build 191: film zonder afleveringen")
    eq(DetailTabs191.tabs(isSeries: false, hasEpisodes: false, hasSimilar: false, hasTrailers: false), [], "build 191: geen inhoud, geen tabs")
    eq(DetailTabs191.selected(.trailers, in: [.similar]), .similar, "build 191: verdwenen tab = eerste")
    eq(DetailTabs191.selected(.similar, in: [.similar, .trailers]), .similar, "build 191: gekozen tab blijft")
}


// MARK: build 193: betaaltrechter (Shared/Account/Build193.swift)

do {
    eq(Funnel193.Step.allCases.map(\.rawValue), ["paywall_shown", "purchase_started", "purchase_ok", "purchase_failed", "purchase_cancelled", "restore_started", "restore_ok", "restore_failed"], "build 193: stappen volgens het contract")
    eq(Funnel193.clean("Server 413!"), "server_413", "build 193: foutcode opgeschoond")
    eq(Funnel193.clean("  __A--b  "), "a_b", "build 193: geen _ aan begin of eind")
    eq(Funnel193.clean("€€"), nil as String?, "build 193: niets bruikbaars = geen code")
    eq(Funnel193.clean(nil), nil as String?, "build 193: geen fout")
    eq(Funnel193.clean(String(repeating: "x", count: 90))?.count, 40, "build 193: hooguit 40 tekens")
    check((Funnel193.clean("jan@voorbeeld.nl 2000001272420027") ?? "").range(of: "@") == nil, "build 193: nooit een @ in de code")
    let b = Funnel193.body(step: .purchaseFailed, platform: "ios", build: 193, product: "year", error: "Server 413")
    eq(b?["action"] as? String, "funnel", "build 193: actie")
    eq(b?["step"] as? String, "purchase_failed", "build 193: stap")
    eq(b?["platform"] as? String, "ios", "build 193: platform")
    eq(b?["build"] as? Int, 193, "build 193: build")
    eq(b?["product"] as? String, "year", "build 193: product")
    eq(b?["error"] as? String, "server_413", "build 193: fout")
    eq(b?.count, 6, "build 193: geen andere velden")
    let shown = Funnel193.body(step: .paywallShown, platform: "tvos", build: 193, product: "weekly", error: "x")
    eq(shown?.count, 4, "build 193: onbekend product en fout bij een gewone stap vervallen")
    eq(Funnel193.body(step: .purchaseFailed, platform: "macos", build: 193)?["error"] as? String, "unknown", "build 193: fout zonder code = unknown")
    check(Funnel193.body(step: .paywallShown, platform: "android", build: 193) == nil, "build 193: alleen Apple-platforms")
    check(Funnel193.body(step: .paywallShown, platform: "ios", build: nil) == nil, "build 193: zonder build niets")
    eq(Funnel193.verifyError(status: nil, error: nil), "network", "build 193: geen antwoord")
    eq(Funnel193.verifyError(status: 413, error: nil), "server_413", "build 193: 413")
    eq(Funnel193.verifyError(status: 409, error: "owned_by_other_account"), "other_account", "build 193: ander account")
    eq(Funnel193.verifyError(status: 400, error: "bad_transaction"), "server_bad_transaction", "build 193: 400 met code")
    eq(Funnel193.verifyError(status: 400, error: nil), "server_400", "build 193: 400 zonder code")
    eq(Funnel193.verifyError(status: 500, error: "server_error"), "server_error", "build 193: 500")
    eq(Funnel193.verifyError(status: 503, error: nil), "server_503", "build 193: 503")
    eq(Funnel193.verifyError(status: 200, error: nil), "not_entitled", "build 193: 200 zonder plan")
    eq(Funnel193.code(.unverified), "storekit_unverified", "build 193: niet geverifieerd")
    eq(Funnel193.code(.pending), "pending", "build 193: wacht op goedkeuring")
    for f in [Funnel193.StoreFailure.unverified, .pending, .notSignedIn, .noProduct, .unavailable, .network, .notAllowed, .notAvailableInStorefront, .invalidOffer, .system, .unknown] {
        eq(Funnel193.clean(Funnel193.code(f)), Funnel193.code(f), "build 193: code \(f) is al schoon")
    }
    eq(Funnel193.restore(.restored).step, .restoreOK, "build 193: hersteld")
    eq(Funnel193.restore(.nothing).error, "nothing_found", "build 193: niets gevonden")
    eq(Funnel193.restore(.signInFirst).error, "not_signed_in", "build 193: eerst inloggen")
    eq(Funnel193.restore(.createAccount).error, "needs_account", "build 193: eerst een account")
    eq(Funnel193.restore(.failed("Server 413")).error, "server_413", "build 193: herstel met serverfout")
    eq(Funnel193.restore(.otherAccount).step, .restoreFailed, "build 193: ander account is een fout")
    var d = Funnel193.Dedupe()
    check(d.shouldSend("premium", now: 100), "build 193: eerste keer")
    check(!d.shouldSend("premium", now: 105), "build 193: zelfde scherm kort erna niet opnieuw")
    check(d.shouldSend("activate", now: 105), "build 193: ander scherm wel")
    check(d.shouldSend("premium", now: 125), "build 193: later weer wel")
    check(d.shouldSend("premium", now: 50), "build 193: klok terug = gewoon sturen")
}


// MARK: Build 194: categorie Terugkijken in Live TV
do {
    struct Ch { let id: String; let name: String; let days: Int }
    func sel(_ a: [Ch], _ o: [Ch] = []) -> [String] {
        Build194.select(active: a, others: o, days: { $0.days }, id: { $0.id }, identity: { $0.name.lowercased() }).map(\.id)
    }
    eq(sel([Ch(id: "1", name: "NPO 1", days: 3), Ch(id: "2", name: "RTL 4 UHD", days: 0), Ch(id: "3", name: "RTL 4", days: 5)]), ["1", "3"], "build 194: alleen zenders met terugkijken")
    eq(sel([Ch(id: "1", name: "NPO 1", days: 0)]), [], "build 194: geen terugkijken = lege lijst")
    eq(sel([Ch(id: "1", name: "NPO 1", days: 3), Ch(id: "1", name: "NPO 1 kopie", days: 3)]), ["1"], "build 194: dubbele id één keer")
    eq(sel([Ch(id: "a", name: "NPO 1", days: 3)], [Ch(id: "b", name: "NPO 1", days: 5), Ch(id: "c", name: "NPO 2", days: 5)]), ["a", "c"], "build 194: dezelfde zender op twee servers één keer, de open server eerst")
    eq(sel([Ch(id: "a", name: "NPO 1", days: 0)], [Ch(id: "b", name: "NPO 1", days: 5)]), ["b"], "build 194: open server heeft geen terugkijken, de andere wel")
    eq(sel([Ch(id: "z", name: "Z", days: 1), Ch(id: "a", name: "A", days: 1)]), ["z", "a"], "build 194: volgorde van de lijst blijft")
    eq(sel([]), [], "build 194: lege bibliotheek")
    check(Build194.showsCategory(activeHasCatchup: true, otherCount: 0), "build 194: categorie bij terugkijken op de open server")
    check(Build194.showsCategory(activeHasCatchup: false, otherCount: 2), "build 194: categorie bij terugkijken op een andere server")
    check(!Build194.showsCategory(activeHasCatchup: false, otherCount: 0), "build 194: geen categorie zonder terugkijken")
    eq(Build194.validSelection("\u{2301}catchup", catchupKey: "\u{2301}catchup", shows: false, allKey: "*"), "*", "build 194: weg = terug naar Alle zenders")
    eq(Build194.validSelection("\u{2301}catchup", catchupKey: "\u{2301}catchup", shows: true, allKey: "*"), "\u{2301}catchup", "build 194: blijft gekozen")
    eq(Build194.validSelection("Sport", catchupKey: "\u{2301}catchup", shows: false, allKey: "*"), "Sport", "build 194: andere groep blijft")
}


// MARK: Build 194: spoelen bij terugkijken uit de gids
do {
    let st = 1_000_000.0, en = st + 3600   // programma van een uur
    let past = en + 600, running = st + 1200
    eq(Replay194.duration(start: st, end: en), 3600, "build 194 spoelen: duur uit het programma")
    eq(Replay194.duration(start: en, end: st), 0, "build 194 spoelen: negatieve duur = 0")
    eq(Replay194.limit(start: st, end: en, now: past), 3600, "build 194 spoelen: afgelopen programma tot het einde")
    eq(Replay194.limit(start: st, end: en, now: running), 1197, "build 194 spoelen: lopend programma niet in de toekomst")
    eq(Replay194.limit(start: st, end: en, now: st - 100), 0, "build 194 spoelen: nog niet begonnen = 0")
    eq(Replay194.target(current: 100, delta: 10, limit: 3600), 110, "build 194 spoelen: +10 s")
    eq(Replay194.target(current: 5, delta: -10, limit: 3600), 0, "build 194 spoelen: niet voor het begin")
    eq(Replay194.target(current: 3595, delta: 30, limit: 3600), 3600, "build 194 spoelen: niet voorbij de grens")
    eq(Replay194.target(current: 1190, delta: 60, limit: 1197), 1197, "build 194 spoelen: lopend programma begrensd")
    eq(Replay194.target(fraction: 0.5, duration: 3600, limit: 3600), 1800, "build 194 spoelen: balk op de helft")
    eq(Replay194.target(fraction: 1.5, duration: 3600, limit: 3600), 3600, "build 194 spoelen: balk voorbij 1 wordt 1")
    eq(Replay194.target(fraction: -1, duration: 3600, limit: 3600), 0, "build 194 spoelen: balk onder 0 wordt 0")
    eq(Replay194.target(fraction: 0.9, duration: 3600, limit: 1197), 1197, "build 194 spoelen: balk begrensd bij een lopend programma")
    check(Replay194.finishes(raw: 3598, start: st, end: en, now: past), "build 194 spoelen: voorbij het einde = afronden")
    check(!Replay194.finishes(raw: 3000, start: st, end: en, now: past), "build 194 spoelen: midden in = niet afronden")
    check(!Replay194.finishes(raw: 3598, start: st, end: en, now: running), "build 194 spoelen: lopend programma rondt niet af")
    check(!Replay194.finishes(raw: 100, start: en, end: st, now: past), "build 194 spoelen: lege duur rondt niet af")
    eq(Replay194.streamStart(programStart: st, offset: 600), st + 600, "build 194 spoelen: stream begint bij start + offset")
    eq(Replay194.streamStart(programStart: st, offset: -5), st, "build 194 spoelen: negatieve offset = begin")
    let d1 = Replay194.display(base: 600, engineTime: 30, duration: 3600)
    eq(d1.time, 630, "build 194 spoelen: tijd = begin stream + tijd in de stream")
    eq(d1.fraction, 630.0 / 3600.0, "build 194 spoelen: positie als deel van het programma")
    eq(Replay194.display(base: 3590, engineTime: 100, duration: 3600).fraction, 1, "build 194 spoelen: positie nooit boven 1")
    eq(Replay194.display(base: 0, engineTime: -3, duration: 3600).time, 0, "build 194 spoelen: tijd nooit onder 0")
    eq(Replay194.display(base: 0, engineTime: 10, duration: 0).fraction, 0, "build 194 spoelen: zonder duur positie 0")
}


// MARK: Build 194: tweeling-koppeling (terugkijken via een gelijke zender op dezelfde server)
do {
    typealias T = Build194.TwinInput
    func tw(_ x: [T]) -> [String: String] { Dictionary(Build194.twins(x).map { ($0.id, $0.twin) }, uniquingKeysWith: { a, _ in a }) }
    // naam normaliseren
    eq(Build194.normalizedName("RTL 4 UHD"), "rtl4", "build 194: UHD weg")
    eq(Build194.normalizedName("NL: RTL 4 HD [Catch-up]"), "nlrtl4", "build 194: tag catch-up weg, prefix blijft")
    eq(Build194.normalizedName("RTL 4 (Terugkijken) FHD"), "rtl4", "build 194: haakjes met terugkijken weg")
    eq(Build194.normalizedName("RTL 4 | Replay"), "rtl4", "build 194: deel na | met replay weg")
    eq(Build194.normalizedName("Één HD"), "een", "build 194: accenten weg")
    eq(Build194.normalizedName("Discovery [Sport]"), "discoverysport", "build 194: andere tag blijft")
    eq(Build194.normalizedName("NPO 1 4K HEVC"), "npo1", "build 194: 4k en hevc weg")
    // gids-id
    eq(tw([T(id: "a", name: "RTL 4 UHD", epg: "RTL4.nl", days: 0, server: "s"), T(id: "b", name: "RTL 4", epg: " rtl4.NL ", days: 3, server: "s")]), ["a": "b"], "build 194: match op gids-id (hoofdletters/spaties)")
    eq(tw([T(id: "a", name: "RTL 4 UHD", epg: "RTL4.nl", days: 0, server: "s"), T(id: "b", name: "RTL 4", epg: "RTL4.nl", days: 3, server: "s"), T(id: "c", name: "RTL 4 Extra", epg: "RTL4.nl", days: 3, server: "s")]), [:], "build 194: twee kandidaten met hetzelfde gids-id = geen match")
    eq(tw([T(id: "a", name: "RTL 4", epg: "x", days: 0, server: "s"), T(id: "b", name: "RTL 4", epg: "y", days: 3, server: "s"), T(id: "c", name: "RTL 4 [Catch-up]", epg: "x", days: 3, server: "s"), T(id: "d", name: "RTL 4 HD", epg: "x", days: 2, server: "s")]), [:], "build 194: gids-id met twee kandidaten valt niet door naar de naam")
    // naam
    eq(tw([T(id: "a", name: "RTL 4 UHD", epg: nil, days: 0, server: "s"), T(id: "b", name: "RTL 4 [Catch-up]", epg: nil, days: 3, server: "s")]), ["a": "b"], "build 194: match op naam")
    eq(tw([T(id: "a", name: "RTL 4 UHD", epg: "geen", days: 0, server: "s"), T(id: "b", name: "RTL 4 HD", epg: "ander", days: 3, server: "s")]), ["a": "b"], "build 194: ander gids-id zonder kandidaat = op naam")
    eq(tw([T(id: "a", name: "RTL 4 UHD", epg: nil, days: 0, server: "s"), T(id: "b", name: "RTL 4 HD", epg: nil, days: 3, server: "s"), T(id: "c", name: "RTL 4 FHD", epg: nil, days: 5, server: "s")]), [:], "build 194: twee kandidaten met dezelfde naam = geen match")
    eq(tw([T(id: "a", name: "HD", epg: nil, days: 0, server: "s"), T(id: "b", name: "SD", epg: nil, days: 3, server: "s")]), [:], "build 194: lege naam = geen match")
    eq(tw([T(id: "a", name: "A1", epg: nil, days: 0, server: "s"), T(id: "b", name: "A1 HD", epg: nil, days: 3, server: "s")]), [:], "build 194: naam korter dan 3 tekens = geen match")
    eq(tw([T(id: "a", name: "RTL 4", epg: nil, days: 0, server: "s1"), T(id: "b", name: "RTL 4", epg: nil, days: 3, server: "s2")]), [:], "build 194: andere server = geen match")
    eq(tw([T(id: "a", name: "RTL 4", epg: "x", days: 0, server: "s1"), T(id: "b", name: "RTL 4", epg: "x", days: 3, server: "s2")]), [:], "build 194: andere server met zelfde gids-id = geen match")
    eq(tw([T(id: "a", name: "RTL 4", epg: nil, days: 2, server: "s"), T(id: "b", name: "RTL 4 HD", epg: nil, days: 3, server: "s")]), [:], "build 194: zender met eigen terugkijken gebruikt zichzelf")
    eq(tw([T(id: "a", name: "RTL 4 UHD", epg: nil, days: 0, server: "s"), T(id: "b", name: "RTL 4 FHD", epg: nil, days: 0, server: "s"), T(id: "t", name: "RTL 4", epg: nil, days: 3, server: "s")]), ["a": "t", "b": "t"], "build 194: twee zenders delen één tweeling")
    eq(tw([T(id: "a", name: "RTL 4", epg: nil, days: 0, server: "s"), T(id: "a", name: "RTL 4", epg: nil, days: 3, server: "s")]), [:], "build 194: dubbel id telt één keer")
    eq(tw([]), [:], "build 194: leeg")
    eq(tw([T(id: "a", name: "RTL 4", epg: nil, days: 0, server: "s")]), [:], "build 194: geen kandidaten")
    eq(tw([T(id: "a", name: "RTL 5", epg: nil, days: 0, server: "s"), T(id: "b", name: "RTL 4", epg: nil, days: 3, server: "s")]), [:], "build 194: andere zender (RTL 5 vs RTL 4)")
}


// MARK: Build 195: Verder kijken met nieuwe aflevering (alleen series in Mijn lijst)
do {
    typealias E = Build195.Ep
    func ep(_ s: Int, _ n: Int, _ w: Bool) -> E { E(id: "e\(s)x\(n)", season: s, number: n, watched: w) }
    func next(_ eps: [E], inList: Bool = true, progress: Bool = false, dismissed: String? = nil) -> String? {
        Build195.nextNew(episodes: eps, inList: inList, hasProgress: progress, dismissed: dismissed)?.id
    }
    // bij zijn
    eq(next([ep(1, 1, true), ep(1, 2, true), ep(1, 3, false)]), "e1x3", "build 195: bij + nieuwe aflevering = tegel")
    eq(next([ep(1, 1, true), ep(1, 2, true)]), nil, "build 195: bij zonder nieuwe aflevering = geen tegel")
    eq(next([ep(1, 1, false), ep(1, 2, false)]), nil, "build 195: niets gekeken = geen tegel")
    // niet bij: vanaf build 196 geen voorwaarde meer (overgeslagen afleveringen ervoor doen er niet toe)
    eq(next([ep(1, 1, true), ep(1, 2, false), ep(1, 3, true), ep(1, 4, false)]), "e1x4", "build 195/196: gat ervoor = wel tegel")
    eq(next([ep(1, 1, false), ep(1, 2, true), ep(1, 3, false)]), "e1x3", "build 195/196: eerste aflevering niet gezien = wel tegel")
    // meerdere seizoenen
    eq(next([ep(1, 1, true), ep(1, 2, true), ep(2, 1, true), ep(2, 2, true), ep(2, 3, false)]), "e2x3", "build 195: seizoen 2 nieuwe aflevering")
    eq(next([ep(1, 1, true), ep(1, 2, true), ep(2, 1, false)]), "e2x1", "build 195: nieuw seizoen na afgerond seizoen")
    eq(next([ep(1, 1, true), ep(1, 2, false), ep(2, 1, true), ep(2, 2, false)]), "e2x2", "build 195/196: seizoen 1 niet af = wel tegel")
    eq(next([ep(2, 2, false), ep(1, 2, true), ep(2, 1, true), ep(1, 1, true)]), "e2x2", "build 195: volgorde op seizoen en nummer, niet op invoer")
    eq(next([ep(1, 1, true), ep(1, 2, true), ep(1, 3, false), ep(1, 4, false)]), "e1x3", "build 195: de eerstvolgende, niet de laatste")
    eq(next([ep(1, 9, true), ep(1, 10, false)]), "e1x10", "build 195: alleen wat in de bibliotheek staat telt voor bij zijn")
    // lijst
    eq(next([ep(1, 1, true), ep(1, 2, false)], inList: false), nil, "build 195: niet in Mijn lijst = nooit een tegel")
    eq(next([ep(1, 1, true), ep(1, 2, false)], inList: true), "e1x2", "build 195: in Mijn lijst = tegel")
    // dubbel
    eq(next([ep(1, 1, true), ep(1, 2, false)], progress: true), nil, "build 195: al een voortgangstegel = geen dubbele")
    eq(next([ep(1, 1, true), ep(1, 2, true), ep(1, 2, false), ep(1, 3, false)]), "e1x3", "build 195: dubbele aflevering telt één keer, gekeken wint")
    // specials
    eq(next([ep(0, 1, true), ep(1, 1, false)]), nil, "build 195: alleen een special gekeken = geen tegel")
    eq(next([ep(0, 1, false), ep(1, 1, true), ep(1, 2, false)]), "e1x2", "build 195: ongeziene special blokkeert niet")
    eq(next([ep(1, 1, true), ep(1, 2, true), ep(0, 1, false)]), nil, "build 195: special is nooit de nieuwe aflevering")
    eq(next([ep(0, 1, true), ep(1, 1, true), ep(1, 2, false)]), "e1x2", "build 195: gekeken special + gewone aflevering")
    // weggehaald
    eq(next([ep(1, 1, true), ep(1, 2, false)], dismissed: "1-2"), nil, "build 195: weggehaald = weg")
    eq(next([ep(1, 1, true), ep(1, 2, false), ep(1, 3, false)], dismissed: "1-2"), nil, "build 195: weggehaald, zelfde eerstvolgende")
    eq(next([ep(1, 1, true), ep(1, 2, true), ep(1, 3, false)], dismissed: "1-2"), "e1x3", "build 195: weggehaald, nieuwere aflevering = terug")
    eq(next([ep(1, 1, true), ep(1, 2, true), ep(2, 1, false)], dismissed: "1-9"), "e2x1", "build 195: weggehaald in vorig seizoen, nieuw seizoen = terug")
    eq(next([ep(1, 1, true), ep(1, 2, false)], dismissed: "kapot"), "e1x2", "build 195: onleesbare sleutel telt niet")
    eq(next([]), nil, "build 195: leeg")
    // lopende aflevering (voortgangsregel aanwezig): nooit een tweede of andere tegel, ook niet voor een andere aflevering
    let running = [ep(1, 1, true), ep(1, 2, true), ep(1, 3, false), ep(1, 4, false)]
    eq(next(running, progress: true), nil, "build 195: lopende aflevering aanwezig = geen Nieuwe-aflevering-tegel")
    eq(next([ep(1, 1, true), ep(1, 2, false)], progress: true, dismissed: "0-0"), nil, "build 195: lopende aflevering wint ook zonder weggehaald")
    eq(next(running, progress: false), "e1x3", "build 195: zonder lopende aflevering wel een tegel")
    let before = running
    _ = next(running, progress: true); _ = next(running)
    check(before == running, "build 195: de logica wijzigt de afleveringen en voortgang niet (alleen lezen)")
    // meerdere profielen: elk profiel eigen gekeken-staat en eigen voortgang
    eq(next([ep(1, 1, true), ep(1, 2, false)], progress: false), "e1x2", "build 195: profiel A bij = tegel")
    eq(next([ep(1, 1, false), ep(1, 2, false)], progress: false), nil, "build 195: profiel B niets gekeken = geen tegel")
    eq(next([ep(1, 1, true), ep(1, 2, false)], progress: true), nil, "build 195: profiel C met lopende aflevering = geen tegel")
    check(Build195.isDismissed(season: 1, number: 2, dismissed: "1-2"), "build 195: weggehaald is weggehaald")
    check(Build195.isDismissed(season: 1, number: 1, dismissed: "1-2"), "build 195: oudere dan weggehaald blijft weg")
    check(!Build195.isDismissed(season: 1, number: 3, dismissed: "1-2"), "build 195: nieuwere komt terug")
    check(!Build195.isDismissed(season: 1, number: 3, dismissed: nil), "build 195: niets weggehaald")
    eq(Build195.code(season: 2, number: 7), "S2E7", "build 195: label")
    check(Build195.parse("3-12")! == (3, 12), "build 195: sleutel lezen")
    check(Build195.parse("x") == nil, "build 195: kapotte sleutel")
    // build 196: "bij zijn" vervalt; alleen wat na de laatst gekeken aflevering komt telt
    eq(next([ep(1, 1, true), ep(1, 2, false), ep(1, 3, true), ep(1, 4, false)]), "e1x4", "build 196: overgeslagen aflevering ervoor = wel tegel")
    eq(next([ep(1, 1, false), ep(1, 2, false), ep(1, 3, true), ep(1, 4, false)]), "e1x4", "build 196: eerste afleveringen nooit afgevinkt = wel tegel")
    eq(next([ep(1, 1, true), ep(1, 2, false), ep(1, 3, true)]), nil, "build 196: niets na de laatst gekeken aflevering = geen tegel")
    eq(next([ep(1, 1, true), ep(1, 2, true), ep(2, 1, false), ep(2, 2, true), ep(2, 3, false)]), "e2x3", "build 196: overgeslagen in vorig seizoen telt niet")
    eq(next([ep(1, 5, true), ep(2, 1, false), ep(1, 1, false)]), "e2x1", "build 196: volgorde op seizoen en nummer, niet op lijst")
    eq(next([ep(0, 1, true), ep(1, 1, false)]), nil, "build 196: alleen een special gekeken = geen tegel")
    eq(next([ep(1, 3, true), ep(0, 9, false), ep(1, 4, false)]), "e1x4", "build 196: special nooit als tegel")
    eq(next([ep(1, 1, true), ep(1, 2, false), ep(1, 3, false)], dismissed: "1-2"), nil, "build 196: weggehaald blijft ook zonder bij-zijn-regel weg")
}


// MARK: Build 196: Nieuwe aflevering voor alle servers, hele lijst, elke 2 uur
do {
    // beperkte gelijktijdigheid: nooit meer dan 3 tegelijk, alles verwerkt, volgorde van de uitkomst behouden
    final class Gauge: @unchecked Sendable {
        private let lock = NSLock()
        private var now = 0, peak = 0
        func enter() { lock.lock(); now += 1; peak = max(peak, now); lock.unlock() }
        func leave() { lock.lock(); now -= 1; lock.unlock() }
        var maxSeen: Int { lock.lock(); defer { lock.unlock() }; return peak }
    }
    final class Box: @unchecked Sendable { var got: [Int?] = []; var n = -1 }
    let gauge = Gauge(), box = Box()
    let done = DispatchSemaphore(value: 0)
    Task {
        box.got = await Build196.mapLimited(Array(0..<20), limit: 3, work: { (n: Int) async -> Int in
            gauge.enter()
            try? await Task.sleep(nanoseconds: UInt64(2_000_000 + (n % 4) * 1_000_000))
            gauge.leave()
            return n * 2
        })
        done.signal()
    }
    done.wait()
    eq(box.got.count, 20, "build 196: alle 20 series verwerkt (geen limiet van 12)")
    check(box.got.enumerated().allSatisfy { $0.element == $0.offset * 2 }, "build 196: uitkomst hoort bij de juiste serie")
    check(gauge.maxSeen <= 3, "build 196: hooguit 3 tegelijk (zag \(gauge.maxSeen))")
    check(gauge.maxSeen >= 2, "build 196: wel parallel (zag \(gauge.maxSeen))")
    // lege lijst en limiet 0 (wordt 1)
    let box2 = Box(); let done2 = DispatchSemaphore(value: 0)
    Task {
        let e = await Build196.mapLimited([Int](), limit: 3, work: { (n: Int) async -> Int in n })
        box2.n = e.count
        box2.got = await Build196.mapLimited([5, 6], limit: 0, work: { (n: Int) async -> Int in n })
        done2.signal()
    }
    done2.wait()
    eq(box2.n, 0, "build 196: lege lijst gaat goed")
    eq(box2.got, [5, 6], "build 196: limiet 0 telt als 1, volgorde behouden")

    // lopende aflevering van een andere serie met dezelfde titel mag niet blokkeren
    typealias P = Build196.ProgressRef
    let sA = "aaaa", sB = "bbbb"
    check(Build196.blocksNewTile(title: "dracula", server: sA, year: 2020, progress: [P(title: "dracula", server: sA, year: nil)]),
          "build 196: zelfde titel, zelfde server = blokkeert")
    check(Build196.blocksNewTile(title: "dracula", server: sA, year: 2020, progress: [P(title: "dracula", server: sB, year: 2020)]),
          "build 196: zelfde serie op andere server (zelfde jaar) = blokkeert")
    check(Build196.blocksNewTile(title: "dracula", server: sA, year: 2020, progress: [P(title: "dracula", server: sB, year: nil)]),
          "build 196: andere server, jaar onbekend = blokkeert (waarschijnlijk dezelfde serie)")
    check(!Build196.blocksNewTile(title: "dracula", server: sA, year: 2020, progress: [P(title: "dracula", server: sB, year: 1979)]),
          "build 196: andere server, ander jaar (remake) = blokkeert niet")
    check(!Build196.blocksNewTile(title: "dracula", server: sA, year: 2020, progress: [P(title: "the office", server: sA, year: 2020)]),
          "build 196: andere titel = blokkeert niet")
    check(Build196.blocksNewTile(title: "dracula", server: sA, year: 2020, progress: [P(title: "Dracula", server: sB, year: 2021)]),
          "build 196: jaar 1 verschil = zelfde serie (hoofdletters en jaarverschil bij servers)")
    check(!Build196.blocksNewTile(title: "dracula", server: sA, year: 2020, progress: []), "build 196: geen voortgang = blokkeert niet")
    check(!Build196.blocksNewTile(title: "", server: sA, year: nil, progress: [P(title: "", server: sA, year: nil)]), "build 196: lege titel blokkeert niet")

    // telling voor de banner: ongeziene gewone afleveringen na de laatst gekeken aflevering
    func cnt(_ eps: [Build195.Ep]) -> Int { Build195.newCount(episodes: eps) }
    func ee(_ s: Int, _ n: Int, _ w: Bool) -> Build195.Ep { Build195.Ep(id: "e\(s)x\(n)", season: s, number: n, watched: w) }
    eq(cnt([ee(1, 1, true), ee(1, 2, false)]), 1, "build 196: 1 nieuwe aflevering")
    eq(cnt([ee(1, 1, true), ee(1, 2, false), ee(1, 3, false), ee(2, 1, false)]), 3, "build 196: 3 nieuwe afleveringen over seizoenen")
    eq(cnt([ee(1, 1, true), ee(1, 2, true)]), 0, "build 196: niets nieuws = 0")
    eq(cnt([ee(1, 1, false), ee(1, 2, false)]), 0, "build 196: niets gekeken = 0")
    eq(cnt([ee(1, 1, true), ee(1, 2, false), ee(1, 3, true), ee(1, 4, false)]), 1, "build 196: overgeslagen ervoor telt niet mee")
    eq(cnt([ee(1, 3, true), ee(0, 1, false), ee(0, 2, false), ee(1, 4, false)]), 1, "build 196: specials tellen niet")
    eq(cnt([ee(0, 1, true), ee(1, 1, false)]), 0, "build 196: alleen special gekeken = 0")
    eq(cnt([ee(1, 2, false), ee(1, 1, true), ee(1, 3, false)]), 2, "build 196: onbekende volgorde")
    eq(cnt([ee(1, 1, true), ee(1, 2, false), ee(1, 2, true)]), 0, "build 196: dubbele aflevering, gekeken versie wint")
    eq(cnt([]), 0, "build 196: leeg = 0")
    check(Build196.bannerKind(count: 0) == nil && Build196.bannerKind(count: 1) == .one && Build196.bannerKind(count: 4) == .many,
          "build 196: banner enkelvoud/meervoud/geen")
    // tegel en telling zijn consistent: tegel bestaat precies als de telling > 0
    let mix = [ee(1, 1, true), ee(1, 2, false), ee(1, 3, true), ee(1, 4, false), ee(1, 5, false)]
    check((Build195.nextNew(episodes: mix, inList: true, hasProgress: false, dismissed: nil) != nil) == (cnt(mix) > 0), "build 196: tegel en telling consistent")
    eq(Build196.countKey(server: "ABC", series: "7"), Build196.countKey(server: "abc", series: "7"), "build 196: sleutel hoofdletterongevoelig")

    // volgorde Verder kijken: voortgang eerst, nieuwe afleveringen daarna
    struct CI { let id: String; let new: Bool; let at: Double }
    func ord(_ x: [CI]) -> [String] { Build196.continueOrder(x, isNew: { $0.new }, updated: { Date(timeIntervalSince1970: $0.at) }).map(\.id) }
    eq(ord([CI(id: "n1", new: true, at: 900), CI(id: "p1", new: false, at: 100), CI(id: "p2", new: false, at: 500)]), ["p2", "p1", "n1"],
       "build 196: voortgang eerst, ook als de nieuwe tegel een nieuwere datum heeft")
    eq(ord([CI(id: "n1", new: true, at: 100), CI(id: "n2", new: true, at: 300), CI(id: "p1", new: false, at: 50)]), ["p1", "n2", "n1"],
       "build 196: nieuwe tegels onderling laatst eerst, na de voortgang")
    eq(ord([CI(id: "a", new: true, at: 5), CI(id: "b", new: true, at: 5)]), ["a", "b"], "build 196: gelijke datum blijft stabiel")
    eq(ord([]), [], "build 196: lege volgorde")
    eq(ord([CI(id: "n", new: true, at: 1)]), ["n"], "build 196: alleen nieuwe tegels")

    // verversen: na 2 uur, een mislukte poging al na 10 minuten opnieuw
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    check(Build196.dueForRefresh(last: nil, now: t0), "build 196: nooit ververst = nu")
    check(!Build196.dueForRefresh(last: t0, now: t0.addingTimeInterval(7199)), "build 196: binnen 2 uur niet")
    check(Build196.dueForRefresh(last: t0, now: t0.addingTimeInterval(7200)), "build 196: na 2 uur wel")
    eq(Build196.refreshAge, 7200, "build 196: 2 uur")
    let failedStamp = Build196.stampAfterFailure(now: t0)
    check(!Build196.dueForRefresh(last: failedStamp, now: t0.addingTimeInterval(599)), "build 196: mislukt: binnen 10 minuten niet opnieuw")
    check(Build196.dueForRefresh(last: failedStamp, now: t0.addingTimeInterval(600)), "build 196: mislukt: na 10 minuten opnieuw")
}


// MARK: Build 197: geen emoji en de recensie-link (Shared/Account/Build197.swift)
do {
    eq(Build197.writeReviewURLString, "https://apps.apple.com/nl/app/id6821401598?action=write-review", "build 197: recensie-URL")
    let u = Build197.writeReviewURL
    eq(u.host, "apps.apple.com", "build 197: host")
    eq(u.scheme, "https", "build 197: https")
    eq(u.path, "/nl/app/id6821401598", "build 197: pad met app-id")
    eq(URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first?.name, "action", "build 197: query action")
    eq(URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "write-review", "build 197: write-review")
    check(Build197.containsEmoji("\u{1F3AC}"), "build 197: filmklapper is een emoji")
    check(Build197.containsEmoji("\u{1F1F3}\u{1F1F1}"), "build 197: vlag is een emoji")
    check(Build197.containsEmoji("\u{23EA}"), "build 197: snel terug is een emoji")
    check(Build197.containsEmoji("\u{26A1}"), "build 197: bliksem is een emoji")
    check(Build197.containsEmoji("a\u{2764}\u{FE0F}"), "build 197: hartje met variatiekeuze is een emoji")
    check(!Build197.containsEmoji("Nederlands \u{2605} \u{2713} \u{25CF} \u{2192} \u{2194} \u{25B6} \u{25F7}"), "build 197: typografische tekens zijn geen emoji")
    check(!Build197.containsEmoji("Terugkijken"), "build 197: gewone tekst")

    // avatar-iconen: nieuwe keuzes `sym:<naam>`, oude emoji blijven leesbaar als symbool
    eq(Build197.symbolID("star"), "sym:star", "build 197: icoon-id")
    eq(Build197.avatarSymbol("sym:film"), "film", "build 197: sym: wordt de symboolnaam")
    eq(Build197.avatarSymbol("popcorn"), "popcorn", "build 197: kale symboolnaam blijft")
    eq(Build197.avatarSymbol("waveform.path.ecg"), "waveform.path.ecg", "build 197: symbool met punten blijft")
    eq(Build197.avatarSymbol("kid03"), "kid03", "build 197: figuur kidNN blijft")
    eq(Build197.avatarSymbol("\u{1F3AC}"), "film", "build 197: oude emoji filmklapper wordt film")
    eq(Build197.avatarSymbol("\u{2764}\u{FE0F}"), "heart", "build 197: hartje met variatiekeuze wordt heart")
    eq(Build197.avatarSymbol("\u{1F9FF}"), "person", "build 197: onbekende emoji wordt person")
    eq(Build197.avatarSymbol(""), "person", "build 197: leeg wordt person")
    eq(Build197.avatarSymbol(nil), "person", "build 197: nil wordt person")
    eq(Build197.avatarSymbol("sym:"), "person", "build 197: lege sym: wordt person")
    eq(Build197.symbolForEmoji("abc"), nil, "build 197: gewone tekst is geen emoji")

    // programma-afbeelding
    eq(Build197.programImageURL("https://img.example.com/a.jpg")?.host, "img.example.com", "build 197: https-afbeelding")
    check(Build197.programImageURL("http://img.example.com/a.jpg") != nil, "build 197: http-afbeelding")
    check(Build197.programImageURL("  https://img.example.com/a.jpg \n") != nil, "build 197: spaties eromheen")
    check(Build197.programImageURL("file:///etc/passwd") == nil, "build 197: geen file-link")
    check(Build197.programImageURL("javascript:alert(1)") == nil, "build 197: geen javascript-link")
    check(Build197.programImageURL("") == nil, "build 197: lege link")
    check(Build197.programImageURL(nil) == nil, "build 197: geen link")
    check(Build197.programImageURL("https://") == nil, "build 197: link zonder host")
    check(Build197.programImageURL("https://a.example/" + String(repeating: "x", count: 700)) == nil, "build 197: te lange link")
    let t0 = 1_800_000_000.0
    check(Build197.keepsImage(start: t0, end: t0 + 3600, now: t0 + 600), "build 197: lopend programma houdt afbeelding")
    check(Build197.keepsImage(start: t0 - 80000, end: t0 - 76400, now: t0), "build 197: gisteren houdt afbeelding")
    check(!Build197.keepsImage(start: t0 - 5 * 86400, end: t0 - 5 * 86400 + 3600, now: t0), "build 197: 5 dagen terug geen afbeelding")
    check(!Build197.keepsImage(start: t0 + 3 * 86400, end: t0 + 3 * 86400 + 3600, now: t0), "build 197: 3 dagen vooruit geen afbeelding")

    // tint van de terugvaltegel: vast per naam, tussen 0 en 1, niet voor alle zenders gelijk
    let hues = ["NPO 1", "RTL 4", "Veronica", "SBS6", "Net5", "Discovery", "Eurosport 1", "Kade 24"].map { Build197.tintHue($0) }
    check(hues.allSatisfy { $0 >= 0 && $0 < 1 }, "build 197: tint tussen 0 en 1")
    check(Set(hues).count >= 6, "build 197: verschillende tinten per zender")
    eq(Build197.tintHue("NPO 1"), Build197.tintHue("npo 1"), "build 197: tint hoofdletterongevoelig")
    eq(Build197.tintHue("RTL 4"), Build197.tintHue("RTL 4"), "build 197: tint vast")

    // build 198: intro overslaan zonder TMDB-id (terugval via de server-functie introdb)
    let ir1 = Build198.introRequest(tmdb: 225385, imdb: "tt1234567", title: "Black Doves", year: 2024, season: 1, episode: 2)!
    eq(ir1.key, "225385:1:2", "build 198: sleutel met tmdb gelijk aan de bestaande cache")
    check(ir1.body["title"] == nil && (ir1.body["tmdb"] as? Int) == 225385 && (ir1.body["imdb"] as? String) == "tt1234567", "build 198: met tmdb geen titel")
    let ir2 = Build198.introRequest(tmdb: nil, imdb: nil, title: "  NL | Black Doves (2024) ", year: 2024, season: 1, episode: 3)!
    eq(ir2.key, "t:nl | black doves (2024):2024:1:3", "build 198: sleutel met titel")
    check((ir2.body["title"] as? String) == "NL | Black Doves (2024)" && (ir2.body["year"] as? Int) == 2024 && ir2.body["tmdb"] == nil, "build 198: zonder tmdb titel en jaar (de server schoont op)")
    let ir3 = Build198.introRequest(tmdb: 0, imdb: "tt0944947", title: nil, year: nil, season: 1, episode: 1)!
    check(ir3.body["tmdb"] == nil && ir3.key == "tt0944947:1:1", "build 198: tmdb 0 wordt nooit gestuurd, imdb als sleutel")
    eq(Build198.introRequest(tmdb: nil, imdb: "geen", title: "   ", year: nil, season: 1, episode: 1), nil, "build 198: niets om te vragen")
    eq(Build198.introRequest(tmdb: 5, imdb: nil, title: nil, year: nil, season: nil, episode: 1), nil, "build 198: zonder seizoen geen verzoek")
    eq(Build198.introRequest(tmdb: 5, imdb: nil, title: nil, year: nil, season: 1, episode: -1), nil, "build 198: negatieve aflevering")
    check(Build198.introRequest(tmdb: nil, imdb: nil, title: "Show", year: 1800, season: 1, episode: 1)!.year == nil, "build 198: onzinnig jaar vervalt")
    check(Build198.introRequest(tmdb: nil, imdb: nil, title: "A\u{0007}B", year: nil, season: 1, episode: 1)!.title == "A B", "build 198: stuurtekens weg")
    check(Build198.introRequest(tmdb: nil, imdb: nil, title: String(repeating: "x", count: 500), year: nil, season: 1, episode: 1)!.title!.count == 200, "build 198: titel op 200 tekens")

    // build 198: programma-afbeelding via TMDB
    eq(Build198.programQuery("Black Doves")?.title, "Black Doves", "build 198: gewone titel")
    eq(Build198.programQuery("Black Doves S01E02")?.title, "Black Doves", "build 198: afleveringsmarkering weg")
    eq(Build198.programQuery("Black Doves - afl. 4")?.title, "Black Doves", "build 198: afl. weg")
    eq(Build198.programQuery("Oppenheimer (2023)")?.year, 2023, "build 198: jaartal uit haakjes")
    eq(Build198.programQuery("Oppenheimer (2023)")?.title, "Oppenheimer", "build 198: haakjes weg")
    for t in ["NOS Journaal", "RTL Nieuws", "Het Weer", "Eredivisie Live: Ajax - PSV", "Formule 1: Grand Prix", "Studio Sport", "Teleshopping",
              "Tekst TV", "Geen informatie", "Wedstrijd", "Tour de France", "Sportnieuws", "AB", "12345", ""] {
        eq(Build198.programQuery(t), nil, "build 198: geen afbeelding voor \(t)")
    }
    check(Build198.programQuery("Goede Tijden, Slechte Tijden") != nil, "build 198: soap krijgt wel een afbeelding")
    check(Build198.programQuery("Matchpoint") != nil, "build 198: hele woorden (match in Matchpoint)")
    eq(Build198.programQuery("De Wereld Draait Door")?.key, Build198.programQuery("de wereld draait door")?.key, "build 198: sleutel hoofdletterongevoelig")
    eq(Build198.normalize("The Crown"), "crown", "build 198: lidwoord weg")
    eq(Build198.normalize("Amélie"), "amelie", "build 198: accenten weg")
    let bd = Build198.ProgramQuery(title: "Black Doves", year: nil, key: "black doves|0")
    func cand(_ type: String, _ titles: [String], _ b: String?, _ g: [Int] = [], _ p: Double = 10, _ y: Int? = nil) -> Build198.Candidate {
        Build198.Candidate(mediaType: type, titles: titles, backdrop: b, genres: g, popularity: p, year: y)
    }
    eq(Build198.pickBackdrop(bd, [cand("tv", ["Black Doves"], "/a.jpg")]), "/a.jpg", "build 198: exacte titel")
    eq(Build198.pickBackdrop(bd, [cand("tv", ["Black Doves 2"], "/a.jpg")]), nil, "build 198: bijna-gelijke titel is geen match")
    eq(Build198.pickBackdrop(bd, [cand("person", ["Black Doves"], "/a.jpg")]), nil, "build 198: geen personen")
    eq(Build198.pickBackdrop(bd, [cand("tv", ["Black Doves"], nil)]), nil, "build 198: zonder achtergrond niets")
    eq(Build198.pickBackdrop(bd, [cand("tv", ["Black Doves"], "/n.jpg", [10763])]), nil, "build 198: nooit genre Nieuws")
    eq(Build198.pickBackdrop(bd, [cand("tv", ["Black Doves"], "/l.jpg", [], 1), cand("movie", ["Black Doves"], "/h.jpg", [], 50)]), "/h.jpg", "build 198: populairste match")
    eq(Build198.pickBackdrop(bd, [cand("tv", ["Zwarte Duiven", "Black Doves"], "/o.jpg")]), "/o.jpg", "build 198: originele titel telt mee")
    let bd24 = Build198.ProgramQuery(title: "Black Doves", year: 2024, key: "black doves|2024")
    eq(Build198.pickBackdrop(bd24, [cand("tv", ["Black Doves"], "/a.jpg", [], 10, 2010)]), nil, "build 198: jaar te ver ernaast")
    eq(Build198.pickBackdrop(bd24, [cand("tv", ["Black Doves"], "/a.jpg", [], 10, 2025)]), "/a.jpg", "build 198: jaar 1 ernaast mag")
    let now0 = 1_800_000_000.0
    check(Build198.cacheFresh(at: now0 - 86400, found: true, now: now0), "build 198: gevonden na 1 dag vers")
    check(!Build198.cacheFresh(at: now0 - 31 * 86400, found: true, now: now0), "build 198: gevonden na 31 dagen oud")
    check(Build198.cacheFresh(at: now0 - 2 * 86400, found: false, now: now0), "build 198: niet gevonden na 2 dagen vers")
    check(!Build198.cacheFresh(at: now0 - 4 * 86400, found: false, now: now0), "build 198: niet gevonden na 4 dagen oud")
    var qq: [String] = []
    for i in 0..<20 { qq = Build198.enqueue(qq, "k\(i)") }
    eq(qq.count, Build198.maxQueue, "build 198: wachtrij begrensd")
    eq(qq.last, "k19", "build 198: nieuwste achteraan (komt eerst aan de beurt)")
    eq(qq.first, "k8", "build 198: oudste vallen af")
    eq(Build198.enqueue(["a", "b"], "a"), ["a", "b"], "build 198: dubbele titel blijft staan")
}


// MARK: build 199: nieuwe-aflevering-tegel speelt altijd de juiste aflevering

do {
    func e9(_ id: String, _ s: Int, _ n: Int) -> Build199.Ep { Build199.Ep(id: id, season: s, number: n) }
    let eps = [e9("a", 1, 1), e9("b", 1, 2), e9("c", 1, 3), e9("d", 2, 1)]
    eq(Build199.pick(eps, tileID: "c", key: "1-3"), 2, "build 199: id van de tegel wint")
    eq(Build199.pick(eps, tileID: "zzz", key: "2-1"), 3, "build 199: id weg (ververst): seizoen en nummer uit de sleutel")
    eq(Build199.pick(eps, tileID: "zzz", key: "3-1"), nil, "build 199: niet te vinden = nil")
    eq(Build199.pick(eps, tileID: "zzz", key: nil), nil, "build 199: geen sleutel, geen id = nil")
    eq(Build199.pick(eps, tileID: "zzz", key: "kapot"), nil, "build 199: kapotte sleutel = nil")
    eq(Build199.decide(seriesFound: true, episodes: eps, tileID: "b", key: "1-2"), .play(index: 1), "build 199: aflevering gevonden = afspelen")
    eq(Build199.decide(seriesFound: true, episodes: [], tileID: "b", key: "1-2"), .openSeries, "build 199: server geeft niets = serie openen")
    eq(Build199.decide(seriesFound: true, episodes: eps, tileID: "x", key: "9-9"), .openSeries, "build 199: aflevering mist = serie openen")
    eq(Build199.decide(seriesFound: false, episodes: eps, tileID: "b", key: "1-2"), .search, "build 199: serie niet gevonden = zoeken, nooit niets")
    let sx = UUID(), sy = UUID()
    eq(Build199.server(ofSeries: sx, active: sy), sx, "build 199: server van de serie wint")
    eq(Build199.server(ofSeries: nil, active: sy), sy, "build 199: geen bron = open server")
    eq(Build199.server(ofSeries: nil, active: nil), nil, "build 199: niets bekend")
    check(Build199.isOtherServer(ofSeries: sx, active: sy), "build 199: andere server")
    check(!Build199.isOtherServer(ofSeries: sy, active: sy), "build 199: dezelfde server")
    check(!Build199.isOtherServer(ofSeries: nil, active: sy), "build 199: geen bron = open server")
}


// MARK: build 200: vinkje "bekeken" en bekeken over servers heen

do {
    check(Build200.seriesShownWatched(flag: true, newCount: 0), "build 200: vlag aan, niets nieuws = bekeken")
    check(!Build200.seriesShownWatched(flag: true, newCount: 1), "build 200: vlag aan, 1 nieuwe aflevering = niet bekeken")
    check(!Build200.seriesShownWatched(flag: true, newCount: 3), "build 200: vlag aan, 3 nieuwe afleveringen = niet bekeken")
    check(!Build200.seriesShownWatched(flag: false, newCount: 0), "build 200: vlag uit = niet bekeken")
    check(Build200.flagIsStale(regularWatched: [true, true, false]), "build 200: onbekeken aflevering = vlag verouderd")
    check(!Build200.flagIsStale(regularWatched: [true, true]), "build 200: alles bekeken = vlag klopt")
    check(!Build200.flagIsStale(regularWatched: []), "build 200: geen afleveringen bekend = vlag blijft")

    let p = Build200.splitTitleKey("w:e:t:dexter|2025|1-2")
    eq(p?.head, "w:e:t:dexter", "build 200: kop van afleveringssleutel")
    eq(p?.year, 2025, "build 200: jaar van afleveringssleutel")
    eq(p?.tail, "|1-2", "build 200: staart van afleveringssleutel")
    check(Build200.splitTitleKey("w:m:tmdb:12") == nil, "build 200: tmdb-sleutel is geen titelsleutel")
    // film: server A heeft jaar, server B niet
    let setA: Set<String> = ["w:m:t:dune|2021"]
    eq(Build200.extraKeys(["w:m:t:dune|0"], in: setA), ["w:m:t:dune|2021"], "build 200: zonder jaar vindt de film mét jaar")
    let setB: Set<String> = ["w:m:t:dune|0"]
    eq(Build200.extraKeys(["w:m:t:dune|2021"], in: setB), ["w:m:t:dune|0"], "build 200: met jaar vindt de film zonder jaar")
    eq(Build200.extraKeys(["w:m:t:dunes|0"], in: setA), [], "build 200: andere titel (dunes) matcht niet")
    eq(Build200.extraKeys(["w:m:t:dune|2021"], in: ["w:m:t:dune|2021"]), [], "build 200: zelfde sleutel geeft niets extra")
    eq(Build200.extraKeys(["w:m:t:dune|0"], in: []), [], "build 200: lege set")
    // aflevering: alleen dezelfde aflevering
    let eset: Set<String> = ["w:e:t:dexter|2025|1-2", "w:e:t:dexter|2025|1-3"]
    eq(Build200.extraKeys(["w:e:t:dexter|0|1-2"], in: eset), ["w:e:t:dexter|2025|1-2"], "build 200: aflevering zonder jaar vindt dezelfde aflevering")
    eq(Build200.extraKeys(["w:e:t:dexter|0|2-1"], in: eset), [], "build 200: andere aflevering matcht niet")
    // serievorm
    eq(Build200.extraKeys(["w:s:t:dexter|0"], in: ["w:s:t:dexter|2025"]), ["w:s:t:dexter|2025"], "build 200: serievlag zonder jaar")

    // tellen van bekeken afleveringen over servers
    let known = ["t:dexter|2025", "t:other|0"]
    eq(Build200.expandForms(["t:dexter|0"], known: known), ["t:dexter|0", "t:dexter|2025"], "build 200: vorm zonder jaar vindt vorm met jaar")
    eq(Set(Build200.expandForms(["t:dexter|2025"], known: known)), ["t:dexter|2025", "t:dexter|0", "t:dexter|2024", "t:dexter|2026"], "build 200: vorm met jaar: 0 en ±1")
    eq(Build200.expandForms(["tmdb:5"], known: known), ["tmdb:5"], "build 200: tmdb-vorm blijft zoals hij is")
    // bestaand gedrag blijft: candidates ongewijzigd
    eq(WatchKeys.candidates(["w:m:t:dune|2021"]), ["w:m:t:dune|2021", "w:m:t:dune|2020", "w:m:t:dune|2022"], "build 200: candidates ongewijzigd")
}


// build 200: serie-detailpagina, status per seizoen en voortgang
do {
    eq(Build200.seasonStatus(watched: 6, total: 6), .complete, "build 200: alles bekeken")
    eq(Build200.seasonStatus(watched: 4, total: 6), .partial(watched: 4, total: 6), "build 200: 4 van 6 bekeken")
    eq(Build200.seasonStatus(watched: 0, total: 6), .notStarted, "build 200: nog niet gekeken")
    eq(Build200.seasonStatus(watched: 0, total: 0), .notStarted, "build 200: leeg seizoen = nog niet gekeken")
    eq(Build200.seasonStatus(watched: 7, total: 6), .complete, "build 200: meer bekeken dan afleveringen = alles bekeken")
    check(abs(Build200.seasonFraction(watched: 4, total: 6) - 4.0 / 6.0) < 0.0001, "build 200: balk 4 van 6")
    eq(Build200.seasonFraction(watched: 0, total: 0), 0, "build 200: balk zonder afleveringen")
    eq(Build200.seasonFraction(watched: 9, total: 6), 1, "build 200: balk nooit boven 1")
}

// build 201: toegangsrecht met geldigheid (TTL), stream_start-coulance, update-popup
do {
    let t0 = ISODate167.parse("2026-12-01T12:00:00Z")!
    func after(_ days: Double) -> Date { t0.addingTimeInterval(days * 86_400) }
    let sub = Premium181(active: true, source: "apple", plan: .year, expiresAt: after(100), willRenew: true)
    let subEnding = Premium181(active: true, source: "stripe", plan: .month, expiresAt: after(10), willRenew: false)
    let trial = Premium181(active: true, source: "apple", plan: .year, expiresAt: after(3), trialUntil: after(3), willRenew: true)
    let life = Premium181(active: true, source: "lifetime", plan: .lifetime)

    eq(Build201.tier(lifetimePlan: false, premium: nil, now: t0), .free, "201: geen premium = gratis")
    eq(Build201.tier(lifetimePlan: true, premium: nil, now: t0), .paid, "201: Lifetime-plan = betaald")
    eq(Build201.tier(lifetimePlan: false, premium: sub, now: t0), .paid, "201: abonnement = betaald")
    eq(Build201.tier(lifetimePlan: false, premium: trial, now: t0), .free, "201: proef = gratis-TTL")
    eq(Build201.tier(lifetimePlan: false, premium: life, now: t0), .paid, "201: Premium-Lifetime = betaald")

    // gratis: 7 dagen
    check(Build201.isValid(answeredAt: t0, now: after(6.9), lifetimePlan: false, premium: nil, freeEnd: nil), "201: gratis na 6,9 dagen geldig")
    check(!Build201.isValid(answeredAt: t0, now: after(7.1), lifetimePlan: false, premium: nil, freeEnd: nil), "201: gratis na 7,1 dagen verlopen")
    // betaald: 30 dagen
    check(Build201.isValid(answeredAt: t0, now: after(29), lifetimePlan: true, premium: nil, freeEnd: nil), "201: Lifetime na 29 dagen geldig")
    check(!Build201.isValid(answeredAt: t0, now: after(31), lifetimePlan: true, premium: nil, freeEnd: nil), "201: Lifetime na 31 dagen verlopen")
    // nooit antwoord
    check(!Build201.isValid(answeredAt: nil, now: t0, lifetimePlan: true, premium: nil, freeEnd: nil), "201: nooit antwoord = ongeldig")
    // einddatum gratis (existing_from) breekt de TTL af
    check(!Build201.isValid(answeredAt: t0, now: after(3), lifetimePlan: false, premium: nil, freeEnd: after(2)), "201: voorbij existing_from ongeldig")
    check(Build201.isValid(answeredAt: t0, now: after(1), lifetimePlan: false, premium: nil, freeEnd: after(2)), "201: voor existing_from nog geldig")
    // abonnement: einddatum
    check(!Build201.isValid(answeredAt: t0, now: after(11), lifetimePlan: false, premium: subEnding, freeEnd: nil), "201: opgezegd abonnement voorbij expires_at ongeldig")
    check(Build201.isValid(answeredAt: t0, now: after(9), lifetimePlan: false, premium: subEnding, freeEnd: nil), "201: opgezegd abonnement voor expires_at geldig")
    check(Build201.isValid(answeredAt: t0, now: after(29), lifetimePlan: false, premium: sub, freeEnd: nil), "201: verlengend abonnement 29 dagen geldig")
    check(!Build201.isValid(answeredAt: t0, now: after(31), lifetimePlan: false, premium: sub, freeEnd: nil), "201: verlengend abonnement 31 dagen verlopen")
    check(Build201.isValid(answeredAt: t0, now: after(5), lifetimePlan: false, premium: trial, freeEnd: nil), "201: proef na 5 dagen: einde + marge, nog geldig")
    eq(Build201.endDate(premium: sub, freeEnd: after(1)), after(103), "201: einde abonnement = expires_at + marge")
    eq(Build201.endDate(premium: life, freeEnd: after(1)), nil as Date?, "201: Lifetime heeft geen einde")
    eq(Build201.endDate(premium: nil, freeEnd: after(1)), after(1), "201: gratis einde = existing_from")
    eq(Build201.validUntil(answeredAt: t0, tier: .free, end: after(2)), after(2), "201: einddatum eerder dan TTL")
    eq(Build201.validUntil(answeredAt: t0, tier: .paid, end: nil), after(30), "201: betaald TTL 30 dagen")
    // klok ver terug gezet
    check(!Build201.isValid(answeredAt: t0, now: after(-2), lifetimePlan: true, premium: nil, freeEnd: nil), "201: klok terug = ongeldig")
    check(Build201.isValid(answeredAt: t0, now: t0.addingTimeInterval(-60), lifetimePlan: true, premium: nil, freeEnd: nil), "201: kleine klokafwijking mag")

    // stream_start zonder bruikbaar antwoord
    check(Build201.streamStartMayPlay(status: nil, accessValid: true, lastContact: nil, now: t0), "201: netwerkfout met geldig recht = spelen")
    check(!Build201.streamStartMayPlay(status: nil, accessValid: false, lastContact: t0, now: t0), "201: netwerkfout zonder geldig recht = niet")
    check(Build201.streamStartMayPlay(status: 503, accessValid: true, lastContact: after(-0.5), now: t0), "201: 5xx kort na contact = spelen")
    check(!Build201.streamStartMayPlay(status: 503, accessValid: true, lastContact: after(-2), now: t0), "201: 5xx lang na contact = niet")
    check(!Build201.streamStartMayPlay(status: 401, accessValid: true, lastContact: nil, now: t0), "201: 401 zonder bekend contact = niet")
    check(!Build201.streamStartMayPlay(status: 500, accessValid: false, lastContact: t0, now: t0), "201: 5xx zonder geldig recht = niet")

    // scherm "Verbinding vereist"
    check(!Build201.needsConnection(accountsConfigured: false, signedIn: true, hasEntitlements: false, valid: false, forced: true), "201: zonder sleutels nooit")
    check(!Build201.needsConnection(accountsConfigured: true, signedIn: false, hasEntitlements: false, valid: false, forced: false), "201: uitgelogd nooit")
    check(Build201.needsConnection(accountsConfigured: true, signedIn: true, hasEntitlements: false, valid: false, forced: false), "201: ingelogd zonder antwoord = vereist")
    check(Build201.needsConnection(accountsConfigured: true, signedIn: true, hasEntitlements: true, valid: false, forced: false), "201: verlopen = vereist")
    check(Build201.needsConnection(accountsConfigured: true, signedIn: true, hasEntitlements: true, valid: true, forced: true), "201: geforceerd = vereist")
    check(!Build201.needsConnection(accountsConfigured: true, signedIn: true, hasEntitlements: true, valid: true, forced: false), "201: geldig = gewoon kijken")

    // publieke config: existing_from
    let pp = PremiumPublic181.parse(["premium": ["enabled": true, "apple": true, "trial_days": 3, "existing_from": "2026-12-01T00:01:00+01:00"]])
    eq(pp?.existingFrom, ISODate167.parse("2026-12-01T00:01:00+01:00"), "201: existing_from uit de publieke config")
    eq(PremiumPublic181.parse(["premium": ["enabled": false, "apple": false, "existing_from": "2026-12-01T00:01:00+01:00"]])?.existingFrom, nil as Date?, "201: groep uit = geen existing_from")

    // update-popup
    func js(_ o: [String: Any]) -> Data? { try? JSONSerialization.data(withJSONObject: o) }
    let need = Build201.parseUpdate(status: 200, data: js(["ok": true, "required": true, "min_build": 205, "url": "https://apps.apple.com/nl/app/bingr/id1"]))
    eq(need, Build201.UpdateCheck(required: true, minBuild: 205, url: "https://apps.apple.com/nl/app/bingr/id1"), "201: update verplicht")
    check(Build201.updateRequired(need, build: 201), "201: build lager dan min_build = verplicht")
    check(!Build201.updateRequired(need, build: 205), "201: build gelijk aan min_build = niet verplicht")
    check(!Build201.updateRequired(Build201.parseUpdate(status: 200, data: js(["ok": true, "required": false, "min_build": 100])), build: 90), "201: required false = geen popup")
    check(Build201.parseUpdate(status: 500, data: js(["ok": true, "required": true])) == nil, "201: 5xx = geen popup")
    check(Build201.parseUpdate(status: nil, data: nil) == nil, "201: netwerkfout = geen popup")
    check(Build201.parseUpdate(status: 200, data: Data("geen json".utf8)) == nil, "201: ongeldige JSON = geen popup")
    check(Build201.parseUpdate(status: 200, data: js(["ok": false, "required": true])) == nil, "201: ok false = geen popup")
    check(Build201.parseUpdate(status: 200, data: js(["ok": true])) == nil, "201: zonder required = geen popup")
    check(!Build201.updateRequired(nil, build: 1), "201: nil = geen popup")
    check(Build201.updateCheckDue(last: nil, now: t0), "201: eerste keer controleren")
    check(!Build201.updateCheckDue(last: t0, now: t0.addingTimeInterval(1800)), "201: binnen een uur niet opnieuw")
    check(Build201.updateCheckDue(last: t0, now: t0.addingTimeInterval(3601)), "201: na een uur opnieuw")
    eq(Build201.updateLink("https://apps.apple.com/nl/app/x/id9").absoluteString, "https://apps.apple.com/nl/app/x/id9", "201: link van de server")
    eq(Build201.updateLink(nil).absoluteString, Build201.appStoreURL, "201: zonder url de vaste link")
    eq(Build201.updateLink("https://evil.example/x").absoluteString, Build201.appStoreURL, "201: vreemde host = vaste link")
    eq(Build201.updateLink("http://apps.apple.com/x").absoluteString, Build201.appStoreURL, "201: http = vaste link")
    eq(Build201.updatePlatform(tvOS: true, macOS: false, pad: false), "tvos", "201: platform tvos")
    eq(Build201.updatePlatform(tvOS: false, macOS: true, pad: false), "macos", "201: platform macos")
    eq(Build201.updatePlatform(tvOS: false, macOS: false, pad: true), "ipados", "201: platform ipados")
    eq(Build201.updatePlatform(tvOS: false, macOS: false, pad: false), "ios", "201: platform ios")
}

// build 202: video in CarPlay en lege staten
do {
    typealias C = Build202CarPlay
    let ok = C.Access(needsLogin: false, hasServer: true, profileReady: true, needsConnection: false, needsActivation: false, needsPremium: false)
    func with(_ f: (inout C.Access) -> Void) -> C.Access { var a = ok; f(&a); return a }
    // toegang: volgorde en fail-closed
    eq(C.denial(ok), nil as C.Denied?, "202: toegang in orde")
    eq(C.denial(with { $0.needsLogin = true }), .notSignedIn, "202: niet ingelogd")
    eq(C.denial(with { $0.profileReady = false }), .noProfile, "202: geen profiel")
    eq(C.denial(with { $0.hasServer = false }), .noServer, "202: geen server")
    eq(C.denial(with { $0.needsConnection = true }), .connection, "202: verbinding vereist")
    eq(C.denial(with { $0.needsActivation = true }), .activation, "202: activatie vereist")
    eq(C.denial(with { $0.needsPremium = true }), .premium, "202: plan kiezen")
    eq(C.denial(with { $0.needsLogin = true; $0.needsConnection = true; $0.needsPremium = true }), .notSignedIn, "202: inloggen gaat voor")
    eq(C.denial(with { $0.needsConnection = true; $0.needsPremium = true }), .connection, "202: verbinding gaat voor plan")
    // hoofdscherm
    eq(C.rootState(ok, kidsProfile: false, libraryEmpty: false, loading: false), nil as C.Denied?, "202: gewone tabbladen")
    eq(C.rootState(ok, kidsProfile: false, libraryEmpty: true, loading: false), nil as C.Denied?, "202: lege bibliotheek, geen kind: gewone lege weergave")
    eq(C.rootState(ok, kidsProfile: true, libraryEmpty: true, loading: false), .kidsEmpty, "202: kinderprofiel zonder inhoud")
    eq(C.rootState(ok, kidsProfile: true, libraryEmpty: true, loading: true), nil as C.Denied?, "202: nog laden: nog niet melden")
    eq(C.rootState(ok, kidsProfile: true, libraryEmpty: false, loading: false), nil as C.Denied?, "202: kinderprofiel met inhoud")
    eq(C.rootState(with { $0.needsLogin = true }, kidsProfile: false, libraryEmpty: false, loading: false), .notSignedIn, "202: info bij niet ingelogd")
    // videoondersteuning van de auto
    check(C.parseSupport(true), "202: supportsVideoPlayback true")
    check(!C.parseSupport(false), "202: supportsVideoPlayback false")
    check(!C.parseSupport(nil), "202: eigenschap ontbreekt = geen video")
    check(C.parseSupport(NSNumber(value: 1)), "202: NSNumber 1")
    check(!C.parseSupport("yes"), "202: tekst = geen video")
    // secties
    eq(C.sections(supportsVideo: true, access: ok, hasLive: true, hasMovies: true, hasSeries: true), [.live, .movies, .series], "202: alle secties")
    eq(C.sections(supportsVideo: true, access: ok, hasLive: false, hasMovies: true, hasSeries: false), [.movies], "202: alleen films")
    eq(C.sections(supportsVideo: false, access: ok, hasLive: true, hasMovies: true, hasSeries: true), [], "202: auto zonder video: geen tabblad")
    eq(C.sections(supportsVideo: true, access: with { $0.needsPremium = true }, hasLive: true, hasMovies: true, hasSeries: true), [], "202: zonder plan geen video")
    eq(C.sections(supportsVideo: true, access: with { $0.needsConnection = true }, hasLive: true, hasMovies: true, hasSeries: true), [], "202: fail-closed geen video")
    // beslissing bij kiezen
    eq(C.decide(access: ok, supportsVideo: true, urlScheme: "https", isFile: false, allowedForProfile: true), .play, "202: afspelen")
    eq(C.decide(access: ok, supportsVideo: false, urlScheme: "https", isFile: false, allowedForProfile: true), .denied(.videoUnavailable), "202: auto rijdt: geen video")
    eq(C.decide(access: ok, supportsVideo: true, urlScheme: "rtsp", isFile: false, allowedForProfile: true), .denied(.cannotOpen), "202: rtsp kan de Apple-speler niet")
    eq(C.decide(access: ok, supportsVideo: true, urlScheme: "HTTP", isFile: false, allowedForProfile: true), .play, "202: schema hoofdletters")
    eq(C.decide(access: ok, supportsVideo: true, urlScheme: nil, isFile: true, allowedForProfile: true), .play, "202: bestand")
    eq(C.decide(access: ok, supportsVideo: true, urlScheme: "https", isFile: false, allowedForProfile: false), .denied(.notAllowed), "202: niet toegestaan voor profiel")
    eq(C.decide(access: with { $0.needsConnection = true }, supportsVideo: true, urlScheme: "https", isFile: false, allowedForProfile: true), .denied(.connection), "202: verbinding vereist blokkeert")
    eq(C.decide(access: with { $0.needsLogin = true }, supportsVideo: false, urlScheme: "https", isFile: false, allowedForProfile: false), .denied(.notSignedIn), "202: toegang gaat voor de rest")
    // kinderprofiel, slot en leeftijd
    check(C.allowedInCar(kidsProfile: false, groupIsKids: false, groupLocked: false, ageAllowed: true), "202: gewoon profiel")
    check(!C.allowedInCar(kidsProfile: true, groupIsKids: false, groupLocked: false, ageAllowed: true), "202: kind: geen gewone categorie")
    check(C.allowedInCar(kidsProfile: true, groupIsKids: true, groupLocked: false, ageAllowed: true), "202: kind: kindercategorie")
    check(!C.allowedInCar(kidsProfile: true, groupIsKids: true, groupLocked: false, ageAllowed: false), "202: kind: te oud")
    check(!C.allowedInCar(kidsProfile: false, groupIsKids: false, groupLocked: true, ageAllowed: true), "202: categorie op slot")
    check(!C.allowedInCar(kidsProfile: false, groupIsKids: false, groupLocked: false, ageAllowed: false), "202: leeftijdsfilter")
    // lijsten
    eq(C.clip([1, 2, 3, 4], max: 2), [1, 2], "202: lijst begrensd")
    eq(C.clip([1, 2], max: 0), [1], "202: minimaal één")
    let d0 = Date(timeIntervalSince1970: 0)
    let dates: [String: Date?] = ["a": d0, "b": nil, "c": d0.addingTimeInterval(10), "d": nil]
    eq(C.newestFirst(["a", "b", "c", "d"], date: { (dates[$0] ?? nil) }), ["c", "a", "b", "d"], "202: nieuwste eerst, zonder datum achteraan")
    eq(C.newestFirst(["x", "y"], date: { _ in d0 }), ["x", "y"], "202: gelijke datum: volgorde blijft")
    // meldingen: elke reden heeft een eigen tekst
    let all: [C.Denied] = [.notSignedIn, .noProfile, .noServer, .kidsEmpty, .connection, .activation, .premium, .videoUnavailable, .cannotOpen, .noStream, .notAllowed, .limit]
    check(all.allSatisfy { !C.messageKey($0).isEmpty }, "202: elke reden heeft een melding")
    check(C.messageKey(.notSignedIn).contains("iPhone"), "202: inloggen gaat op de iPhone")
    check(C.messageKey(.premium).contains("iPhone"), "202: plan kiezen gaat op de iPhone")
}

// build 202: iPhone Duo (aanvulling op build 179): bovenrand van zwevende knoppen, symbolen voor verticale balken
do {
    eq(Duo202.overlayTop(base: 58, safeTop: 0), 58, "202: onbekend veilig gebied = vaste waarde")
    eq(Duo202.overlayTop(base: 58, safeTop: 20), 58, "202: iPhone SE / iPad = vaste waarde")
    eq(Duo202.overlayTop(base: 58, safeTop: 59), 58, "202: Dynamic Island (59) = vaste waarde")
    eq(Duo202.overlayTop(base: 58, safeTop: 62), 58, "202: iPhone 16 Pro (62) = vaste waarde")
    eq(Duo202.overlayTop(base: 58, safeTop: 74), 58, "202: precies base + marge = vaste waarde")
    eq(Duo202.overlayTop(base: 58, safeTop: 90), 90, "202: duidelijk groter veilig gebied = volgt het veilige gebied")
    eq(Duo202.overlayTop(base: 50, safeTop: 62), 50, "202: titelbalk (50): 62 is niet groter dan 50 + 16 = blijft")
    eq(Duo202.overlayTop(base: 50, safeTop: 80), 80, "202: titelbalk (50): 80 volgt het veilige gebied")
    eq(Duo202.overlayTop(base: 50, safeTop: 59), 50, "202: titelbalk (50): 59 blijft")
    eq(Duo202.overlayTop(base: 58, safeTop: -5), 58, "202: negatief = vaste waarde")
    eq(Duo202.overlayTop(base: 58, safeTop: .nan), 58, "202: NaN = vaste waarde")
    eq(Duo202.symbol(.cancel), "xmark", "202: Annuleer = xmark")
    eq(Duo202.symbol(.close), "xmark", "202: Sluit = xmark")
    eq(Duo202.symbol(.done), "checkmark", "202: Klaar = checkmark")
    eq(Duo202.symbol(.save), "checkmark", "202: Bewaar = checkmark")
    check(Duo202.needsSymbol(verticalBar: true), "202: verticale balk = symbool erbij")
    check(!Duo202.needsSymbol(verticalBar: false), "202: horizontale balk = alleen titel")
    check(Duo202.compactBeforeMeasured(regularWidth: nil), "202: size class onbekend = compact")
    check(Duo202.compactBeforeMeasured(regularWidth: false), "202: compacte breedte = compact")
    check(!Duo202.compactBeforeMeasured(regularWidth: true), "202: reguliere breedte (binnenscherm, iPad) = breed")
    eq(Duo202.guideHeroWidth(available: 1000), 440, "202: brede gids = 440 pt")
    eq(Duo202.guideHeroWidth(available: 680), 440, "202: iPad mini portret (744 - 64) = 440 pt")
    eq(Duo202.guideHeroWidth(available: 562), 322, "202: binnenscherm portret (626 - 64) = 322 pt")
    eq(Duo202.guideHeroWidth(available: 300), 240, "202: nooit smaller dan 240 pt")
    eq(Duo202.guideHeroWidth(available: 0), 440, "202: onbekende breedte = 440 pt")
    eq(Duo202.guideHeroWidth(available: .nan), 440, "202: NaN = 440 pt")
}

// MARK: build 206: Trakt-OAuth op auth.trakt.tv, invalid_grant, 422 bij stop, User-Agent, dubbele wachtrij-items
do {
    eq(TraktOAuth.primary, "https://auth.trakt.tv", "206: OAuth-host is auth.trakt.tv")
    eq(TraktOAuth.fallback, "https://api.trakt.tv", "206: terugval is api.trakt.tv")
    eq(TraktOAuth.hosts, ["https://auth.trakt.tv", "https://api.trakt.tv"], "206: eerst auth, dan api")
    eq(TraktOAuth.allowed("https://auth.trakt.tv/"), "https://auth.trakt.tv", "206: allowlist met slash")
    eq(TraktOAuth.allowed("HTTPS://API.trakt.tv"), "https://api.trakt.tv", "206: allowlist hoofdletters")
    check(TraktOAuth.allowed("https://evil.example") == nil, "206: vreemde host niet toegestaan")
    eq(TraktOAuth.effective(stored: "https://api.trakt.tv"), "https://auth.trakt.tv", "206: bewaarde api-host wint niet meer")
    eq(TraktOAuth.effective(stored: nil), "https://auth.trakt.tv", "206: zonder bewaarde host auth")
    check(TraktOAuth.shouldFallback(status: nil), "206: netwerkfout = terugval")
    check(TraktOAuth.shouldFallback(status: 500), "206: 500 = terugval")
    check(TraktOAuth.shouldFallback(status: 503), "206: 503 = terugval")
    check(!TraktOAuth.shouldFallback(status: 200), "206: 200 geen terugval")
    check(!TraktOAuth.shouldFallback(status: 400), "206: 400 (invalid_grant) geen terugval")
    check(!TraktOAuth.shouldFallback(status: 401), "206: 401 geen terugval")
    check(!TraktOAuth.shouldFallback(status: 429), "206: 429 geen terugval")

    let gone = Data(#"{"error":"invalid_grant","error_description":"Session not found."}"#.utf8)
    let bad = Data(#"{"error":"invalid_grant","error_description":"The provided authorization grant is invalid, expired, revoked."}"#.utf8)
    check(TraktOAuth.isInvalidGrant(status: 400, body: gone), "206: 400 invalid_grant herkend")
    check(TraktOAuth.isInvalidGrant(status: 400, body: bad), "206: 400 invalid_grant (andere tekst) herkend")
    check(!TraktOAuth.isInvalidGrant(status: 401, body: gone), "206: 401 is geen invalid_grant")
    check(!TraktOAuth.isInvalidGrant(status: 400, body: Data("<html>".utf8)), "206: geen json = geen invalid_grant")
    check(!TraktOAuth.isInvalidGrant(status: 400, body: nil), "206: zonder body = geen invalid_grant")
    check(TraktOAuth.isSessionGone(status: 400, body: gone), "206: session not found = direct opnieuw koppelen")
    check(!TraktOAuth.isSessionGone(status: 400, body: bad), "206: andere invalid_grant niet meteen")
    check(!TraktOAuth.isSessionGone(status: 503, body: gone), "206: 503 nooit opnieuw koppelen")
    eq(TraktHealth173.refreshFailure(statuses: [400, 400]), .reauth, "206: 400 + 400 = opnieuw koppelen")
    eq(TraktHealth173.refreshFailure(statuses: [nil, 503]), .transient, "206: netwerk/5xx = later opnieuw")

    eq(TraktOAuth.userAgent(version: "1.1.4"), "Bingr/1.1.4", "206: User-Agent Bingr/<versie>")
    eq(TraktOAuth.userAgent(version: nil), "Bingr/1.1.4", "206: User-Agent zonder versie")
    eq(TraktOAuth.userAgent(version: " "), "Bingr/1.1.4", "206: User-Agent met lege versie")

    eq(TraktRules.scrobbleFailure(status: 422, isStop: true, progress: 0.4), .skipped, "206: stop onder 1% (422) bewust overgeslagen")
    eq(TraktRules.scrobbleFailure(status: 422, isStop: true, progress: 0), .skipped, "206: stop op 0% (422) overgeslagen")
    eq(TraktRules.scrobbleFailure(status: 422, isStop: true, progress: 40), .failed, "206: 422 bij 40% blijft een fout")
    eq(TraktRules.scrobbleFailure(status: 422, isStop: false, progress: 0.5), .failed, "206: 422 bij start blijft een fout")
    eq(TraktRules.scrobbleFailure(status: 404, isStop: true, progress: 90), .notFound, "206: 404 = niet gevonden")
    eq(TraktRules.scrobbleFailure(status: 500, isStop: true, progress: 0.5), .failed, "206: 500 = mislukt")

    // wachtrij: hetzelfde item twee keer vervangt de oude; dezelfde kijkbeurt (item + watched_at) gaat maar één keer mee
    var q = TraktQueue()
    let a = TraktQueueEntry(op: .add, kind: .movie, tmdb: 603, imdb: nil, title: "The Matrix", year: 1999, season: nil, episode: nil, watchedAt: 5000)
    q.enqueue(a); q.enqueue(a)
    eq(q.entries.count, 1, "206: zelfde item twee keer in de wachtrij = één")
    let dup = TraktQueue.body([a, a])
    eq(((dup["movies"] as? [[String: Any]]) ?? []).count, 1, "206: dubbele kijkbeurt in één batch = één play")
    var later = a; later.watchedAt = 9000
    eq(((TraktQueue.body([a, later])["movies"] as? [[String: Any]]) ?? []).count, 2, "206: opnieuw kijken op een ander tijdstip telt wel")
}

// build 206: Trakt is alleen een extra laag; lokaal gezien/hervatten blijft zonder Trakt werken
do {
    // lokale kijkstatus (zoals CloudStore.localWatched) met sleutels van WatchKeys, zonder Trakt-token en zonder Trakt-cache
    let local = Set(WatchKeys.movie(title: "The Matrix", year: 1999, tmdb: "603", imdb: "tt0133093"))
    let keys = Array(WatchKeys.movie(title: "The Matrix", year: 1999, tmdb: "603", imdb: "tt0133093"))
    let hit = WatchKeys.candidates(keys).contains { local.contains($0) }
    check(hit, "206: lokaal gezien gevonden zonder Trakt")
    var traktAsked = 0
    check(TraktRules.combinedWatched(local: hit, trakt: { traktAsked += 1; return false }()), "206: lokaal gezien telt zonder Trakt-token")
    eq(traktAsked, 0, "206: Trakt wordt niet eens gevraagd als lokaal al gezien is")
    check(!TraktRules.combinedWatched(local: false, trakt: false), "206: niet gezien blijft niet gezien")
    check(TraktRules.combinedWatched(local: false, trakt: true), "206: Trakt vult lokaal aan")
    // na invalid_grant (opnieuw koppelen): token weg, Trakt-cache leeg; de lokale set verandert niet
    let after = local
    check(after == local && TraktRules.combinedWatched(local: true, trakt: false), "206: na invalid_grant niets lokaal gewist")
    eq(TraktHealth173.refreshFailure(statuses: [400]), .reauth, "206: invalid_grant = opnieuw koppelen, geen wissen")
    // mislukte verversing wist nooit het token en neemt alleen een nieuwer token over
    let nowD = Date()
    eq(TraktTokenPolicy.afterFailedRefresh(local: (access: "a", expiresAt: nowD), account: nil), .keep, "206: verversing mislukt: token blijft")

    // last_activities per onderdeel
    let f1 = TraktRules.activityFingerprint(moviesWatched: "m1", moviesPaused: "p1", episodesWatched: "e1", episodesPaused: "p2", watchlist: "w1")
    let f2 = TraktRules.activityFingerprint(moviesWatched: "m1", moviesPaused: "p1", episodesWatched: "e1", episodesPaused: "p2", watchlist: "w1")
    check(f1 != nil && f1 == f2, "206: zelfde onderdelen = zelfde vingerafdruk (een rating verandert alleen `all`)")
    check(f1 != TraktRules.activityFingerprint(moviesWatched: "m2", moviesPaused: "p1", episodesWatched: "e1", episodesPaused: "p2", watchlist: "w1"), "206: nieuwe film gezien = herladen")
    check(f1 != TraktRules.activityFingerprint(moviesWatched: "m1", moviesPaused: "p1", episodesWatched: "e9", episodesPaused: "p2", watchlist: "w1"), "206: nieuwe aflevering gezien = herladen")
    check(f1 != TraktRules.activityFingerprint(moviesWatched: "m1", moviesPaused: "p9", episodesWatched: "e1", episodesPaused: "p2", watchlist: "w1"), "206: nieuw hervatpunt = herladen")
    check(f1 != TraktRules.activityFingerprint(moviesWatched: "m1", moviesPaused: "p1", episodesWatched: "e1", episodesPaused: "p2", watchlist: "w2"), "206: watchlist veranderd = herladen")
    check(TraktRules.activityFingerprint(moviesWatched: nil, moviesPaused: nil, episodesWatched: nil, episodesPaused: nil, watchlist: nil) == nil, "206: onbekend formaat = terugval op `all`")
}

// build 206: beoordelingen van Trakt (publiek, zonder Trakt-account)
do {
    eq(TraktRatings206.path(kind: .movie, id: "tt0133093"), "/movies/tt0133093/ratings", "206: pad film")
    eq(TraktRatings206.path(kind: .show, id: "tt0944947"), "/shows/tt0944947/ratings", "206: pad serie")
    eq(TraktRatings206.path(kind: .season(2), id: "tt0944947"), "/shows/tt0944947/seasons/2/ratings", "206: pad seizoen")
    eq(TraktRatings206.path(kind: .episode(2, 5), id: "tt0944947"), "/shows/tt0944947/seasons/2/episodes/5/ratings", "206: pad aflevering")
    eq(TraktRatings206.cacheKey(kind: .show, id: "TT1"), "/shows/tt1/ratings", "206: cachesleutel in kleine letters")

    let full = Data(#"{"rating":8.21,"votes":12345,"distribution":{"1":10,"2":5,"3":0,"4":2,"5":8,"6":20,"7":60,"8":120,"9":80,"10":40},"imdb":{"rating":8.4,"votes":100},"tmdb":{"rating":8.1},"metascore":null,"rotten_tomatoes":93,"myanimelist":null}"#.utf8)
    let r = TraktRatings206.parse(full)
    check(r != nil, "206: antwoord met externe waarden leesbaar")
    eq(r?.score ?? 0, 8.21, "206: Trakt-score")
    eq(r?.votes ?? 0, 12345, "206: stemmen")
    eq(r?.distribution.count ?? 0, 10, "206: verdeling 1...10")
    eq(r?.distribution[9] ?? 0, 40, "206: verdeling cijfer 10")
    eq(r?.external.map(\.source) ?? [], ["IMDb", "TMDB", "Rotten Tomatoes"], "206: null-waarden (Metascore, MyAnimeList) verborgen")
    eq(r?.external.first { $0.source == "Rotten Tomatoes" }?.value ?? 0, 93, "206: getal als externe waarde")

    // echte Trakt-respons (GET /shows/nocturne/ratings?extended=all): alle bronnen bovenaan, Trakt-score onder "trakt"
    let real = TraktRatings206.parse(Data(#"{"trakt":{"rating":8.48202,"votes":751,"distribution":{"1":1,"2":0,"3":1,"4":2,"5":5,"6":20,"7":60,"8":150,"9":210,"10":302}},"tmdb":{"rating":7.644,"votes":73,"link":"https://www.themoviedb.org/tv/292741"},"imdb":{"rating":7.4,"votes":5958,"link":"https://www.imdb.com/title/tt0000000"},"metascore":{"link":"https://example.org/m","rating":70},"rotten_tomatoes":{"link":"https://example.org/r","rating":84,"state":"fresh","user_rating":60,"user_state":"upright"},"mal":{"rating":null,"votes":0,"link":null}}"#.utf8))
    check(real != nil, "206: echte Trakt-respons leesbaar")
    eq(real?.score ?? 0, 8.48202, "206: echte respons: Trakt-score onder trakt")
    eq(real?.votes ?? 0, 751, "206: echte respons: stemmen")
    eq(real?.distribution.count ?? 0, 10, "206: echte respons: verdeling")
    eq(real?.distribution[9] ?? 0, 302, "206: echte respons: verdeling cijfer 10")
    eq(real?.external.map(\.source) ?? [], ["IMDb", "TMDB", "Metascore", "Rotten Tomatoes"], "206: echte respons: mal null verborgen")
    eq(real?.external.first { $0.source == "IMDb" }?.value ?? 0, 7.4, "206: IMDb 0-10")
    eq(real?.external.first { $0.source == "IMDb" }?.votes ?? 0, 5958, "206: IMDb stemmen")
    eq(real?.external.first { $0.source == "Metascore" }?.value ?? 0, 70, "206: Metascore 0-100")
    eq(real?.external.first { $0.source == "Rotten Tomatoes" }?.value ?? 0, 84, "206: Rotten Tomatoes criticus-%")
    eq(real?.external.first { $0.source == "Rotten Tomatoes" }?.audience ?? 0, 60, "206: Rotten Tomatoes publiek-%")
    check(real?.external.first { $0.source == "IMDb" }?.audience == nil, "206: alleen Rotten Tomatoes heeft een publiek-%")
    let mal = TraktRatings206.parse(Data(#"{"trakt":{"rating":7,"votes":2,"distribution":{}},"mal":{"rating":8.1,"votes":900,"link":"https://myanimelist.net/anime/1"}}"#.utf8))
    eq(mal?.external.map(\.source) ?? [], ["MyAnimeList"], "206: mal met waarde wordt MyAnimeList")
    let rtOnlyAudience = TraktRatings206.parse(Data(#"{"trakt":{"rating":7,"votes":2,"distribution":{}},"rotten_tomatoes":{"rating":null,"user_rating":55}}"#.utf8))
    eq(rtOnlyAudience?.external.first?.value ?? 0, 55, "206: Rotten Tomatoes met alleen publiek-% blijft zichtbaar")
    let noTrakt = TraktRatings206.parse(Data(#"{"imdb":{"rating":6.1,"votes":3}}"#.utf8))
    eq(noTrakt?.score ?? -1, 0, "206: zonder Trakt-score toch de externe bron")
    eq(noTrakt?.external.map(\.source) ?? [], ["IMDb"], "206: alleen externe bron")

    let nested = TraktRatings206.parse(Data(#"{"rating":7.5,"votes":10,"distribution":{},"ratings":{"metacritic":{"rating":71},"myanimelist":{"value":8.6,"votes":5}}}"#.utf8))
    eq(nested?.external.map(\.source) ?? [], ["Metascore", "MyAnimeList"], "206: externe waarden onder `ratings`, MyAnimeList alleen als aanwezig")
    eq(nested?.distribution ?? [1], [], "206: lege verdeling = geen staafdiagram")

    let basic = TraktRatings206.parse(Data(#"{"rating":9,"votes":3,"distribution":{"1":0,"2":0,"3":0,"4":0,"5":0,"6":0,"7":0,"8":0,"9":0,"10":0}}"#.utf8))
    eq(basic?.external.count ?? -1, 0, "206: zonder externe waarden geen extra bronnen")
    eq(basic?.distribution ?? [1], [], "206: alleen nullen = geen verdeling")
    check(TraktRatings206.parse(Data("{}".utf8)) == nil, "206: leeg antwoord = geen blok")
    check(TraktRatings206.parse(Data(#"{"rating":0,"votes":0,"distribution":null}"#.utf8)) == nil, "206: 0 stemmen = geen blok")
    check(TraktRatings206.parse(Data("<html>".utf8)) == nil, "206: geen json = geen blok, geen fout")
    check(TraktRatings206.parse(Data(#"{"rating":null,"votes":null,"imdb":null}"#.utf8)) == nil, "206: alleen null = geen blok")
    check(TraktRatings206.parse(Data(#"{"rating":"x","imdb":true}"#.utf8)) == nil, "206: onzin = geen blok")

    eq(TraktRatings206.scoreText(8.21), "8.2", "206: score met één decimaal")
    eq(TraktRatings206.scoreText(10), "10.0", "206: score 10")
    eq(TraktRatings206.externalText(source: "Metascore", value: 71), "71", "206: Metascore geheel")
    eq(TraktRatings206.externalText(source: "Rotten Tomatoes", value: 93), "93%", "206: Rotten Tomatoes procent")
    eq(TraktRatings206.externalText(source: "IMDb", value: 8.4), "8.4", "206: IMDb 0-10")
    eq(TraktRatings206.votesText(950), "950", "206: stemmen klein")
    eq(TraktRatings206.votesText(12345), "12K", "206: stemmen K")
    eq(TraktRatings206.votesText(2_500_000), "2.5M", "206: stemmen M")
    eq(TraktRatings206.barHeights([1, 2, 4]), [0.25, 0.5, 1.0], "206: staafhoogtes relatief")
    eq(TraktRatings206.barHeights([]), [], "206: geen staven zonder verdeling")
    eq(TraktRatings206.barHeights([0, 0]), [], "206: nullen = geen staven")

    // cache: 12 uur gevonden, 1 uur als er niets is; klok die terugloopt telt niet
    check(TraktRatings206.cacheValid(fetchedAt: 1000, found: true, now: 1000 + 11 * 3600), "206: cache 11 uur geldig")
    check(!TraktRatings206.cacheValid(fetchedAt: 1000, found: true, now: 1000 + 13 * 3600), "206: cache 13 uur verlopen")
    check(TraktRatings206.cacheValid(fetchedAt: 1000, found: false, now: 1000 + 1800), "206: niets gevonden, 30 min geldig")
    check(!TraktRatings206.cacheValid(fetchedAt: 1000, found: false, now: 1000 + 7200), "206: niets gevonden, 2 uur verlopen")
    check(!TraktRatings206.cacheValid(fetchedAt: 5000, found: true, now: 1000), "206: klok teruggezet = opnieuw ophalen")

    // limiet: hooguit 450 per 5 minuten
    let burst = [Double](repeating: 100, count: 449)
    check(TraktRatings206.allowRequest(history: burst, now: 150), "206: 449 aanvragen, nog ruimte")
    check(!TraktRatings206.allowRequest(history: burst + [100], now: 150), "206: 450 aanvragen in 5 minuten = wachten")
    check(TraktRatings206.allowRequest(history: burst + [100], now: 400), "206: na 5 minuten weer ruimte")
    eq(TraktRatings206.prune([0, 100, 400], now: 450), [400], "206: oude aanvragen vervallen")

    // zonder Trakt-token en bij een mislukte ratings-call: het detailscherm blijft gewoon (geen blok, lokaal gezien blijft)
    let failed: TraktRatingInfo? = TraktRatings206.parse(Data("oeps".utf8))
    let local = Set(WatchKeys.movie(title: "Heat", year: 1995, tmdb: "949", imdb: "tt0113277"))
    check(failed == nil && WatchKeys.candidates(Array(local)).contains { local.contains($0) }, "206: ratings-fout laat de lokale kijkstatus ongemoeid")
}

// MARK: build 208: bezette server (provider-verbindingslimiet) en automatisch een andere server

do {
    // bezet herkennen: active_cons >= max_connections, alleen met een bekende limiet (max > 0)
    check(!Busy208.isBusy(limit: 2, active: 1), "208: 1 van 2 verbindingen = vrij")
    check(Busy208.isBusy(limit: 2, active: 2), "208: 2 van 2 verbindingen = bezet")
    check(Busy208.isBusy(limit: 1, active: 3), "208: meer actief dan toegestaan = bezet")
    check(!Busy208.isBusy(limit: 0, active: 5), "208: limiet 0 = onbekend of onbeperkt, nooit bezet")
    check(!Busy208.isBusy(limit: -1, active: 5), "208: negatieve limiet telt als onbekend")
    check(!Busy208.isBusy(limit: 1, active: 0), "208: niets actief = vrij")
    // eigen stream op dezelfde server: een stream die wordt vervangen (zappen) telt niet mee, een die blijft wel
    check(!Busy208.isBusy(limit: 1, active: 1, ownReleasing: 1), "208: zappen op dezelfde server met limiet 1 = vrij")
    check(Busy208.isBusy(limit: 1, active: 1, ownReleasing: 0), "208: eigen stream blijft doorlopen (multiview) = bezet")
    check(Busy208.isBusy(limit: 2, active: 3, ownReleasing: 0), "208: 3 actief bij limiet 2 zonder eigen vrijgave = bezet")
    check(!Busy208.isBusy(limit: 2, active: 2, ownReleasing: 1), "208: 2 van 2, waarvan 1 eigen en vervangen = vrij")
    check(Busy208.isBusy(limit: 2, active: 3, ownReleasing: 1), "208: 3 van 2, 1 vervangen = nog steeds bezet")
    check(Busy208.isBusy(limit: 1, active: 1, ownReleasing: -4), "208: negatieve vrijgave telt als 0")

    // volgende server kiezen
    let a = UUID(), b = UUID(), c = UUID(), d = UUID()
    let list = [
        Busy208.Candidate(key: "a1", serverID: a, serverName: "Server A"),
        Busy208.Candidate(key: "b1", serverID: b, serverName: "Server B"),
        Busy208.Candidate(key: "b2", serverID: b, serverName: "Server B"),
        Busy208.Candidate(key: "c1", serverID: c, serverName: "Server C")
    ]
    eq(Busy208.nextCandidate(list, busyServers: [], triedKeys: [])?.key, "a1", "208: zonder bezette servers de eerste treffer")
    eq(Busy208.nextCandidate(list, busyServers: [a], triedKeys: [])?.key, "b1", "208: bezette server overslaan, volgorde behouden")
    eq(Busy208.nextCandidate(list, busyServers: [a, b], triedKeys: [])?.key, "c1", "208: twee bezette servers overslaan")
    eq(Busy208.nextCandidate(list, busyServers: [a], triedKeys: ["b1"])?.key, "b2", "208: al geprobeerde treffer overslaan")
    eq(Busy208.nextCandidate(list, busyServers: [a, b, c], triedKeys: [])?.key, nil as String?, "208: alles bezet = niets")
    eq(Busy208.nextCandidate(list, busyServers: [], triedKeys: ["a1", "b1", "b2", "c1"])?.key, nil as String?, "208: alles geprobeerd = niets")
    eq(Busy208.nextCandidate([], busyServers: [], triedKeys: [])?.key, nil as String?, "208: geen treffers = niets")
    eq(Busy208.nextCandidate(list, busyServers: [d], triedKeys: [])?.key, "a1", "208: onbekende bezette server heeft geen invloed")

    // de melding: elke server van het account, bezet als de titel erop staat, anders niet beschikbaar
    let servers: [(id: UUID, name: String)] = [(a, "Server A"), (b, "Server B"), (c, "Server C")]
    let r = Busy208.report(title: "Heat", servers: servers, hasTitle: [a, b], somethingPlaying: true)
    eq(r.title, "Heat", "208: titel in de melding")
    eq(r.rows.map(\.serverName), ["Server A", "Server B", "Server C"], "208: servers in de volgorde van het account")
    eq(r.rows.map(\.status), [.busy, .busy, .unavailable], "208: bezet of niet beschikbaar per server")
    eq(Busy208.closing(for: r), .keepsPlaying, "208: er speelt iets = 'speelt gewoon door'")
    let r2 = Busy208.report(title: "Heat", servers: servers, hasTitle: [a], somethingPlaying: false)
    eq(Busy208.closing(for: r2), .tryLater, "208: niets speelt = 'probeer het later opnieuw'")
    eq(Busy208.report(title: "X", servers: [], hasTitle: [], somethingPlaying: false).rows.count, 0, "208: geen servers = lege lijst")

    // banner: servernamen en titel zijn data en blijven ongewijzigd
    let bn = Busy208.banner(from: "Server A", title: "Heat", to: "Server B")
    eq(bn, Busy208.Banner(from: "Server A", title: "Heat", to: "Server B"), "208: banner met servernamen en titel")
    eq(Busy208.displayTitle(title: "Heat", subtitle: nil), "Heat", "208: film zonder ondertitel")
    eq(Busy208.displayTitle(title: "Severance", subtitle: "S1:E2 · Half Loop"), "Severance · S1:E2 · Half Loop", "208: aflevering met nummer")
    eq(Busy208.displayTitle(title: "Heat", subtitle: "  "), "Heat", "208: lege ondertitel telt niet")
}

// MARK: build 217: genrefilter in lijsten (Shared/Metadata/GenreFilter217.swift)

do {
    // titels als (naam, genre-indexen): 0 = actie, 1 = komedie, 2 = drama
    let items: [(String, [Int])] = [("A", [0, 1]), ("B", [1]), ("C", [0, 1, 2]), ("D", [2]), ("E", [])]
    func names(_ l: [(String, [Int])]) -> [String] { l.map { $0.0 } }
    let g: ((String, [Int])) -> [Int] = { $0.1 }

    eq(GenreFilter217.matches([0, 1], selected: []), true, "217: zonder keuze komt alles door")
    eq(GenreFilter217.matches([], selected: []), true, "217: zonder keuze ook een titel zonder genre")
    eq(GenreFilter217.matches([0, 1], selected: [1]), true, "217: één genre")
    eq(GenreFilter217.matches([0, 1], selected: [0, 1]), true, "217: alle gekozen genres aanwezig")
    eq(GenreFilter217.matches([1], selected: [0, 1]), false, "217: EN, niet OF")
    eq(GenreFilter217.matches([], selected: [0]), false, "217: titel zonder genre valt buiten het filter")

    eq(names(GenreFilter217.filter(items, selected: [], genres: g)), ["A", "B", "C", "D", "E"], "217: geen filter = alles, zelfde volgorde")
    eq(names(GenreFilter217.filter(items, selected: [1], genres: g)), ["A", "B", "C"], "217: komedie")
    eq(names(GenreFilter217.filter(items, selected: [0, 1], genres: g)), ["A", "C"], "217: actie + komedie")
    eq(names(GenreFilter217.filter(items, selected: [0, 1, 2], genres: g)), ["C"], "217: drie genres")
    eq(names(GenreFilter217.filter(items, selected: [5], genres: g)), [], "217: onbekend genre = leeg")

    let c0 = GenreFilter217.counts(items, selected: [], genres: g)
    eq(c0, [0: 2, 1: 3, 2: 2], "217: aantallen zonder keuze")
    let c1 = GenreFilter217.counts(items, selected: [1], genres: g)
    eq(c1, [0: 2, 1: 3, 2: 1], "217: met komedie gekozen: actie 2, drama 1, komedie zelf 3")
    let c2 = GenreFilter217.counts(items, selected: [0, 1], genres: g)
    eq(c2, [0: 2, 1: 2, 2: 1], "217: actie + komedie: drama 1")
    eq(GenreFilter217.counts([(String, [Int])](), selected: [], genres: g), [:], "217: lege lijst")
    eq(GenreFilter217.counts([("X", [1, 1, 1])], selected: [], genres: g), [1: 1], "217: dubbel genre telt één keer")

    let m = GenreFilter217.menu(counts: c0, selected: [])
    eq(m.map(\.genre), [1, 0, 2], "217: menu op aantal, dan op volgorde")
    eq(m.map(\.count), [3, 2, 2], "217: menu-aantallen")
    eq(GenreFilter217.menu(counts: c0, selected: [], hidden: [1]).map(\.genre), [0, 2], "217: genre van de categorie zelf niet in het menu")
    eq(GenreFilter217.menu(counts: [0: 0, 1: 4], selected: []).map(\.genre), [1], "217: genre zonder titels niet in het menu")
    eq(GenreFilter217.menu(counts: [0: 0, 1: 4], selected: [0]).map(\.genre), [1, 0], "217: gekozen genre blijft in het menu")
    eq(GenreFilter217.menu(counts: [3: 1], selected: [], hidden: [3]).map(\.genre), [], "217: verborgen genre niet in het menu")

    // build 218: genres die er al zijn staan direct in het menu; "Bezig met aanvullen…" is alleen een regel
    eq(GenreFilter217.showsMenu(genres: 3, busy: false), true, "218: bekende genres: knop, geen regel nodig")
    eq(GenreFilter217.showsMenu(genres: 3, busy: true), true, "218: bekende genres tijdens aanvullen: knop met de genres")
    eq(GenreFilter217.showsMenu(genres: 0, busy: true), true, "218: nog niets bekend maar er wordt aangevuld: knop met alleen de regel")
    eq(GenreFilter217.showsMenu(genres: 0, busy: false), false, "218: niets bekend en niets te doen: geen knop")
    eq(GenreFilter217.showsBusyLine(busy: true), true, "218: regel zolang er wordt aangevuld")
    eq(GenreFilter217.showsBusyLine(busy: false), false, "218: geen regel als het aanvullen klaar is")
    eq(GenreFilter217.menu(counts: c0, selected: []).count, 3, "218: alle al bekende genres staan er meteen in")
    eq(GenreFilter217.toggled([], 1), [1], "217: aanzetten")
    eq(GenreFilter217.toggled([1], 1), [], "217: uitzetten")
    eq(GenreFilter217.toggled([1], 0), [0, 1], "217: tweede genre erbij")
    eq(GenreFilter217.pruned([0, 1, 7], available: [0, 1, 2]), [0, 1], "217: genre dat niet meer bestaat valt weg")
    eq(GenreFilter217.pruned([], available: [0]), [], "217: lege keuze blijft leeg")
}

// build 220: terugvinden op een andere server (labels, ander type, begin van de titel), nooit een verkeerde titel
do {
    eq(CatalogNorm.title("NF - UNABOMBER").norm, "unabomber", "220: 'NF - ' weg")
    eq(CatalogNorm.title("NF – UNABOMBER").norm, "unabomber", "220: 'NF – ' (korte streep) weg")
    eq(CatalogNorm.title("24 - Hour").norm, "24hour", "220: '24 - Hour' blijft heel")
    eq(CatalogNorm.title("X-Men").norm, "xmen", "220: X-Men blijft heel")
    let ix = CatalogIndex(titles: [
        CatalogIndex.entry(id: "s1", kind: .series, title: "Unabomber", year: 2025, tmdb: nil),
        CatalogIndex.entry(id: "s2", kind: .series, title: "Unabomber: In His Own Words", year: 2025, tmdb: nil),
        CatalogIndex.entry(id: "m1", kind: .movie, title: "Hold Tight Movie", year: nil, tmdb: nil),
        CatalogIndex.entry(id: "s3", kind: .series, title: "Hold Tight Series", year: nil, tmdb: nil),
        CatalogIndex.entry(id: "m2", kind: .movie, title: "Batman", year: nil, tmdb: nil),
        CatalogIndex.entry(id: "m3", kind: .movie, title: "Batman Begins Plus", year: nil, tmdb: nil),
        CatalogIndex.entry(id: "s4", kind: .series, title: "Dune Prophecy Show", year: 2024, tmdb: nil),
    ], channels: [])
    eq(ix.title(kind: .movie, title: "NF - UNABOMBER", year: nil, tmdb: nil), nil as String?, "220: film is geen serie (ook na de terugval, zonder onbekend type)")
    eq(ix.matchOtherKind(.init(title: "NF - UNABOMBER", year: nil, kind: .movie, tmdb: nil, image: nil, sid: "", serverName: nil, ep: nil, ch: nil, at: 0))?.id, "s1", "220: type onbekend (telde als film): exacte titel als serie gevonden")
    eq(ix.matchOtherKind(.init(title: "NF - UNABOMBER", year: nil, kind: .movie, tmdb: nil, image: nil, sid: "", serverName: nil, ep: nil, ch: nil, at: 0))?.kind, .series, "220: echte type teruggegeven")
    let only = CatalogIndex(titles: [
        CatalogIndex.entry(id: "s2", kind: .series, title: "Unabomber Show", year: 2025, tmdb: nil),
    ], channels: [])
    eq(only.matchOtherKind(.init(title: "NF - UNABOMBER", year: nil, kind: .movie, tmdb: nil, image: nil, sid: "", serverName: nil, ep: nil, ch: nil, at: 0))?.id, "s2", "220: een paar tekens meer in de titel, ander type (uniek)")
    eq(only.matchOtherKind(.init(title: "NF - UNABOMBER", year: 1999, kind: .movie, tmdb: nil, image: nil, sid: "", serverName: nil, ep: nil, ch: nil, at: 0))?.id, nil as String?, "220: jaar botst: geen koppeling")
    eq(only.title(kind: .movie, title: "Unabomber: In His Own Words Extra Long", year: nil, tmdb: nil), nil as String?, "220: meer dan 6 tekens verschil: niets")
    eq(ix.matchOtherKind(.init(title: "Hold Tight", year: nil, kind: .movie, tmdb: nil, image: nil, sid: "", serverName: nil, ep: nil, ch: nil, at: 0))?.id, nil as String?, "220: bevat een film én een serie: dubbelzinnig, niets")
    eq(ix.title(kind: .movie, title: "Hold Tight Movie Extra", year: nil, tmdb: nil), "m1", "220: titel bevat een bestaande titel: uniek")
    eq(ix.title(kind: .series, title: "Dune Prophecy", year: 1984, tmdb: nil), nil as String?, "220: kandidaat met een ander jaar telt niet")
    eq(ix.title(kind: .series, title: "Dune Prophecy", year: 2024, tmdb: nil), "s4", "220: kandidaat met passend jaar")
    let amb = CatalogIndex(titles: [
        CatalogIndex.entry(id: "a1", kind: .movie, title: "Planet Earth One", year: nil, tmdb: nil),
        CatalogIndex.entry(id: "a2", kind: .series, title: "Planet Earth Two", year: nil, tmdb: nil),
    ], channels: [])
    eq(amb.matchOtherKind(.init(title: "Planet Earth", year: nil, kind: .movie, tmdb: nil, image: nil, sid: "", serverName: nil, ep: nil, ch: nil, at: 0))?.id, nil as String?, "220: dubbelzinnig (film en serie): geen koppeling")
    eq(amb.title(kind: .movie, title: "Planet Earth One", year: nil, tmdb: nil), "a1", "220: exacte titel blijft voorrang houden")
}


// MARK: build 221: Mijn lijst ↔ Trakt-kijklijst, knop over server-id's heen, Populair
do {
    typealias E = ListEntry221
    let m1 = E(tmdb: 1, isShow: false), m2 = E(tmdb: 2, isShow: false), s3 = E(tmdb: 3, isShow: true), m4 = E(tmdb: 4, isShow: false)
    // eerste keer: samenvoegen, niets verwijderen
    var p = ListSync221.plan(trakt: [m1, m2], list: [m2, s3], synced: nil)
    eq(p.addToList, [m1], "221: eerste keer: wat alleen op Trakt staat komt in Mijn lijst")
    eq(p.addToTrakt, [s3], "221: eerste keer: wat alleen in Mijn lijst staat gaat naar Trakt")
    check(p.removeFromList.isEmpty && p.removeFromTrakt.isEmpty, "221: eerste keer: niets verwijderen")
    // nieuw op Trakt/Track
    p = ListSync221.plan(trakt: [m1, m2, m4], list: [m1, m2], synced: [m1, m2])
    eq(p.addToList, [m4], "221: nieuw op Trakt of Track komt in Mijn lijst")
    // in Bingr toegevoegd
    p = ListSync221.plan(trakt: [m1], list: [m1, s3], synced: [m1])
    eq(p.addToTrakt, [s3], "221: nieuw in Bingr gaat naar Trakt")
    // op Trakt/Track verwijderd
    p = ListSync221.plan(trakt: [m1], list: [m1, m2], synced: [m1, m2])
    eq(p.removeFromList, [m2], "221: op Trakt of Track verwijderd haalt hem uit Mijn lijst")
    check(p.addToTrakt.isEmpty, "221: verwijderd op Trakt komt niet terug via Mijn lijst")
    // in Bingr verwijderd
    p = ListSync221.plan(trakt: [m1, m2], list: [m1], synced: [m1, m2])
    eq(p.removeFromTrakt, [m2], "221: in Bingr verwijderd haalt hem van Trakt")
    check(p.addToList.isEmpty, "221: in Bingr verwijderd komt niet terug via Trakt")
    // conflict: aan één kant toegevoegd, aan de andere kant een andere titel verwijderd: beide gebeurt
    p = ListSync221.plan(trakt: [m1], list: [m1, m2, s3], synced: [m1, m2])
    eq(p.addToTrakt, [s3], "221: conflict: toevoegen in Bingr"); eq(p.removeFromList, [m2], "221: conflict: m2 op Trakt verwijderd: ook uit Mijn lijst")
    p = ListSync221.plan(trakt: [m1, m4], list: [m1], synced: [m1, m2])
    eq(p.addToList, [m4], "221: verwijderd in Bingr en nieuw op Trakt: beide"); eq(p.removeFromTrakt, [], "221: m2 stond al niet meer op Trakt")
    // opnieuw toegevoegd na verwijderen aan de andere kant: toevoegen wint (staat aan beide kanten)
    p = ListSync221.plan(trakt: [m1, m2], list: [m1, m2], synced: [m1, m2])
    check(p.isEmpty, "221: gelijk: niets te doen")
    // nieuwe stand
    p = ListSync221.plan(trakt: [m1, m2], list: [m1, s3], synced: [m1, m2])
    eq(ListSync221.nextSynced(trakt: [m1, m2], plan: p), [m1, s3], "221: nieuwe stand na toepassen")
    eq(ListSync221.nextSynced(trakt: [m1, m2], plan: p, failedAdd: [s3], failedRemove: [m2]), [m1, m2], "221: mislukte Trakt-aanroep: opnieuw proberen")
    // sleutels
    eq(ListSync221.tmdbEntry(ofItem: "tmdb-movie-603"), E(tmdb: 603, isShow: false), "221: tmdb-sleutel film")
    eq(ListSync221.tmdbEntry(ofItem: "tmdb-tv-1399"), E(tmdb: 1399, isShow: true), "221: tmdb-sleutel serie")
    eq(ListSync221.tmdbEntry(ofItem: "12345"), nil as E?, "221: bibliotheek-id is geen tmdb-sleutel")
    eq(ListSync221.key(server: "S1", E(tmdb: 5, isShow: true)), "S1|tmdb-tv-5", "221: sleutel schrijven")
    eq(ListSync221.serverForNewKeys(existing: ["A|12", "B|tmdb-movie-1"], open: "O"), "B", "221: server-id van een bestaande tmdb-sleutel")
    eq(ListSync221.serverForNewKeys(existing: ["A|12"], open: "O"), "A", "221: anders een server-id uit de lijst")
    eq(ListSync221.serverForNewKeys(existing: [], open: "O"), "O", "221: anders de open server")
    eq(ListSync221.serverForNewKeys(existing: [], open: nil), ListSync221.fallbackServerID, "221: anders de vaste UUID")
    eq(ListSync221.decode(ListSync221.encode([m1, s3])), [m1, s3], "221: stand bewaren en lezen")
    // knop: titel onder een andere server-id, als tmdb-sleutel, of via een bibliotheeksleutel met hetzelfde TMDB-id
    let meta: [String: E] = ["B|77": E(tmdb: 603, isShow: false), "C|88": E(tmdb: 603, isShow: true)]
    let my: Set<String> = ["A|tmdb-movie-603", "B|77", "C|88", "A|99"]
    eq(ListSync221.keys(in: my, of: E(tmdb: 603, isShow: false), lookup: { meta[$0] }), ["A|tmdb-movie-603", "B|77"], "221: alle sleutels van de film, onder elke server-id (serie met zelfde id niet)")
    eq(ListSync221.keys(in: my, of: E(tmdb: 603, isShow: true), lookup: { meta[$0] }), ["C|88"], "221: serie met hetzelfde TMDB-id is een andere titel")
    // Populair: afwisselend, zonder dubbelen, begrensd
    eq(TraktRows221.interleave(["m1", "m2", "m3"], ["s1"], limit: 20), ["m1", "s1", "m2", "m3"], "221: films en series afwisselend")
    eq(TraktRows221.interleave(["m1", "m1", "m2"], ["m1", "s1"], limit: 3), ["m1", "s1", "m2"], "221: zonder dubbelen, hooguit het maximum")
}

// Build 221: "Alle streams bezet" (provider-sleutel, vrijgavevenster, tweede controle, tellingen, wie kijkt er)
do {
    let k1 = Busy221.providerKey(server: "http://Prov.example.com:8080/", username: " Leon ")
    let k2 = Busy221.providerKey(server: "https://prov.example.com:8080", username: "leon")
    eq(k1, k2, "221: dezelfde provider onder twee servers heeft één sleutel")
    check(k1 != Busy221.providerKey(server: "prov.example.com:8080", username: "ander"), "221: andere gebruiker = andere provider")
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    var tr = Busy221.Tracker()
    eq(tr.releasing(k1, replacingNow: false, now: t0), 0, "221: niets losgelaten = 0")
    tr.note(k1, at: t0)
    eq(tr.releasing(k1, replacingNow: false, now: t0.addingTimeInterval(30)), 1, "221: 30 s na loslaten telt hij niet mee")
    eq(tr.releasing(k1, replacingNow: false, now: t0.addingTimeInterval(59)), 1, "221: 59 s nog niet mee")
    eq(tr.releasing(k1, replacingNow: false, now: t0.addingTimeInterval(61)), 0, "221: na 60 s telt hij weer")
    eq(tr.releasing("ander", replacingNow: false, now: t0.addingTimeInterval(5)), 0, "221: andere provider onaangetast")
    eq(tr.releasing("ander", replacingNow: true, now: t0), 1, "221: stream die nu wordt vervangen telt niet mee")
    eq(Busy221.Tracker.decode(tr.encoded()), tr, "221: bewaren en terugzetten")
    eq(Busy221.Tracker.decode(Data("x".utf8)), Busy221.Tracker(), "221: kapotte opslag = leeg")
    // tellingen
    let busy1 = Busy221.ServerCheck(name: "A", active: 1, limit: 1, own: 0)
    let free1 = Busy221.ServerCheck(name: "A", active: 1, limit: 1, own: 1)
    check(busy1.busy, "221: 1/1 en niets van mij = bezet")
    check(!free1.busy, "221: 1/1 maar die ene is mijn losgelaten stream = vrij")
    eq(busy1.countText, "1/1", "221: telling 1/1")
    eq(free1.countText, "0/1", "221: telling na aftrek eigen stream 0/1")
    check(!Busy221.ServerCheck(name: "A", active: 5, limit: 0, own: 0).busy, "221: limiet onbekend = nooit bezet")
    check(Busy221.confirmedBusy(first: busy1, second: busy1), "221: twee keer vol = bezet")
    check(!Busy221.confirmedBusy(first: busy1, second: free1), "221: tweede controle vrij = niet bezet")
    check(!Busy221.confirmedBusy(first: busy1, second: nil), "221: geen antwoord op de tweede = niet blokkeren")
    check(!Busy221.confirmedBusy(first: free1, second: busy1), "221: eerste vrij = niet bezet")
    check(Busy221.logLine(busy1, stage: "2").contains("1/1"), "221: logregel met tellingen")
    // wie kijkt er
    let now = Date(timeIntervalSince1970: 2_000_000)
    let ws = [
        Busy221.Watcher(deviceID: "me", profile: "Leon", device: "Apple TV", title: "Film", lastPing: now.addingTimeInterval(-10)),
        Busy221.Watcher(deviceID: "x", profile: "Kids", device: "iPad", title: "Serie · S1E2", lastPing: now.addingTimeInterval(-60)),
        Busy221.Watcher(deviceID: "old", profile: "Oud", device: "Telefoon", title: "Oud", lastPing: now.addingTimeInterval(-91)),
        Busy221.Watcher(deviceID: "nil", profile: "Z", device: "Web", title: "T", lastPing: nil),
    ]
    let ls = Busy221.lines(ws, ownDeviceID: "me", now: now)
    eq(ls.count, 3, "221: stream ouder dan 90 s valt weg")
    eq(ls[0], .here(profile: "Leon", title: "Film"), "221: eigen apparaat als 'here'")
    eq(Busy221.text(ls[0], template: "%@ op %@ kijkt %@", thisDevice: "dit apparaat"), "Leon op dit apparaat kijkt Film", "221: tekst eigen apparaat")
    eq(Busy221.text(ls[1], template: "%@ op %@ kijkt %@", thisDevice: "dit apparaat"), "Kids op iPad kijkt Serie · S1E2", "221: tekst ander apparaat")
    eq(Busy221.text(ls[1], template: "%3$@ / %@", thisDevice: "x"), "%3$@ / Kids", "221: onbekende opmaak blijft heel")
    eq(Busy221.lines([], ownDeviceID: "me", now: now), [], "221: niemand kijkt = lege lijst")
    eq(Busy221.shown(6).more, 2, "221: en nog 2")
    let rep = Busy208.report(title: "T", servers: [(id: UUID(), name: "S")], hasTitle: [], somethingPlaying: false)
    check(rep.watchers == nil && rep.rows.first?.count == nil, "221: melding zonder extra's blijft zoals voorheen")
}

// MARK: Build 222: foutcode en coulance voor een nieuw gratis account
do {
    eq(Build222.code(.network), "net · entitlements", "222: netwerkfout")
    eq(Build222.code(.status(503)), "503 · entitlements", "222: 5xx")
    eq(Build222.code(.status(401)), "401 · entitlements", "222: 401")
    eq(Build222.code(.noPlan), "noplan · entitlements", "222: geen plan")
    eq(Build222.code(.banned, source: "x"), "ban · x", "222: ban en eigen bron")
    check(!Build222.serverReached(.network), "222: netwerkfout = geen verbinding")
    check(Build222.serverReached(.status(500)) && Build222.serverReached(.noPlan) && Build222.serverReached(.status(401)),
          "222: serverantwoord = server bereikt")
    check(Build222.grantsGrace(.status(500)) && Build222.grantsGrace(.status(503)) && Build222.grantsGrace(.status(599)),
          "222: 5xx geeft coulance")
    check(Build222.grantsGrace(.status(429)) && Build222.grantsGrace(.noPlan), "222: 429 en geen plan geven coulance")
    check(!Build222.grantsGrace(.network), "222: offline geeft geen coulance")
    check(!Build222.grantsGrace(.status(401)) && !Build222.grantsGrace(.status(403)) && !Build222.grantsGrace(.status(404))
          && !Build222.grantsGrace(.banned), "222: duidelijke weigering geeft geen coulance")
    check(!Build222.grantsGrace(.status(600)) && !Build222.grantsGrace(.status(200)), "222: buiten 5xx geen coulance")
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    check(Build222.newAccountGrace >= 15 * 60 && Build222.newAccountGrace <= 30 * 60, "222: coulance 15 tot 30 minuten")
    check(Build222.graceActive(start: t0, now: t0.addingTimeInterval(60), hasEntitlements: false, failure: .status(503)),
          "222: coulance loopt na een 5xx")
    check(!Build222.graceActive(start: t0, now: t0.addingTimeInterval(Build222.newAccountGrace + 1), hasEntitlements: false,
                                failure: .status(503)), "222: coulance verloopt")
    check(!Build222.graceActive(start: t0, now: t0.addingTimeInterval(60), hasEntitlements: true, failure: .status(503)),
          "222: met bestaand recht geen coulance")
    check(!Build222.graceActive(start: nil, now: t0, hasEntitlements: false, failure: .status(503)), "222: zonder start geen coulance")
    check(!Build222.graceActive(start: t0, now: t0.addingTimeInterval(60), hasEntitlements: false, failure: .status(401)),
          "222: 401 stopt de coulance meteen")
    check(!Build222.graceActive(start: t0, now: t0.addingTimeInterval(60), hasEntitlements: false, failure: .network),
          "222: offline stopt de coulance")
    check(!Build222.graceActive(start: t0, now: t0.addingTimeInterval(60), hasEntitlements: false, failure: nil),
          "222: zonder fout geen coulance")
    check(!Build222.graceActive(start: t0.addingTimeInterval(100), now: t0, hasEntitlements: false, failure: .noPlan),
          "222: klok die terugloopt telt niet")
    eq(Build222.retryDelay(attempt: 0), 15, "222: eerste herhaling na 15 s")
    eq(Build222.retryDelay(attempt: 2), 60, "222: derde herhaling na 60 s")
    eq(Build222.retryDelay(attempt: 99), 240, "222: backoff stopt op 4 min")
    eq(Build222.retryDelay(attempt: -1), 15, "222: negatieve poging = eerste")
    // Build 201 blijft ongewijzigd: zonder recht en zonder coulance blokkeert het scherm nog steeds
    check(Build201.needsConnection(accountsConfigured: true, signedIn: true, hasEntitlements: false, valid: false, forced: false),
          "222: zonder recht blijft het scherm (build 201)")
}

// MARK: build 224: serverlijst in het profielmenu en lichte modus (Apple TV HD)

do {
    check(!Build224.showsServerList(serverCount: 0, kids: false), "224: geen servers geen lijst")
    check(!Build224.showsServerList(serverCount: 1, kids: false), "224: één server geen lijst")
    check(Build224.showsServerList(serverCount: 2, kids: false), "224: twee servers wel een lijst")
    check(!Build224.showsServerList(serverCount: 3, kids: true), "224: kinderprofiel geen lijst")
    let a = UUID(), b = UUID()
    check(Build224.shouldSwitch(tapped: b, active: a), "224: andere server wisselt")
    check(!Build224.shouldSwitch(tapped: a, active: a), "224: actieve server wisselt niet")
    check(Build224.shouldSwitch(tapped: a, active: nil), "224: zonder actieve server wisselt het wel")

    check(Build224.isLightModel("AppleTV5,3"), "224: Apple TV HD is licht")
    check(Build224.isLightModel(" AppleTV5,3\n"), "224: spaties tellen niet")
    check(Build224.isLightModel("AppleTV6,2"), "225: Apple TV 4K 1e generatie (A1842) is ook licht")
    check(!Build224.isLightModel("AppleTV11,1") && !Build224.isLightModel("AppleTV14,1"),
          "224: Apple TV 4K 2e en 3e generatie zijn niet licht")
    check(!Build224.isLightModel("iPhone15,2") && !Build224.isLightModel("") && !Build224.isLightModel("Mac14,2"),
          "224: andere apparaten niet licht")
    eq(Build224.previewDelay(base: 1.0, light: true), 2.5, "224: voorbeeld op HD na 2,5 s (van 1,0)")
    eq(Build224.previewDelay(base: 1.2, light: true), 2.5, "224: voorbeeld op HD na 2,5 s (van 1,2)")
    eq(Build224.previewDelay(base: 4.0, light: true), 4.0, "224: een langere wachttijd blijft")
    eq(Build224.previewDelay(base: 0, light: true), 0, "224: direct (na een tik) blijft direct")
    eq(Build224.previewDelay(base: 1.0, light: false), 1.0, "224: andere modellen ongewijzigd")
    eq(Build224.guideImagePixel(light: false), 480, "224: gidsplaatjes normaal 480")
    check(Build224.guideImagePixel(light: true) < 480, "224: gidsplaatjes op HD kleiner")

    // standaard: zonder eigen keuze Nooit op HD, anders Alleen wifi; een bewaarde keuze blijft gelden
    check(GuidePreviewMode164.resolve(stored: nil, legacyPreview: nil, light: true) == .never, "224: HD standaard Nooit")
    check(GuidePreviewMode164.resolve(stored: nil, legacyPreview: true, light: true) == .never, "224: HD standaard Nooit (oude schakelaar aan)")
    check(GuidePreviewMode164.resolve(stored: "wifi", legacyPreview: nil, light: true) == .wifi, "224: HD met gekozen Alleen wifi")
    check(GuidePreviewMode164.resolve(stored: "always", legacyPreview: false, light: true) == .always, "224: HD met gekozen Altijd")
    check(GuidePreviewMode164.resolve(stored: nil, legacyPreview: nil, light: false) == .wifi, "224: andere modellen standaard Alleen wifi")
    check(GuidePreviewMode164.resolve(stored: nil, legacyPreview: nil) == .wifi, "224: zonder light-argument ongewijzigd")
    check(GuidePreviewMode164.resolve(stored: nil, legacyPreview: false, light: false) == .never, "224: oude schakelaar uit blijft Nooit")

    // sync
    check(!Build224.sendsModeToAccount(light: true, hasOwnChoice: false), "224: HD zonder keuze stuurt niets")
    check(Build224.sendsModeToAccount(light: true, hasOwnChoice: true), "224: HD met keuze stuurt wel")
    check(Build224.sendsModeToAccount(light: false, hasOwnChoice: false), "224: andere modellen sturen altijd")
    check(!Build224.acceptsSyncedMode(light: true, hasOwnChoice: false, incoming: .wifi), "224: HD neemt standaard van anderen niet over")
    check(Build224.acceptsSyncedMode(light: true, hasOwnChoice: false, incoming: .always), "224: HD neemt een gekozen Altijd over")
    check(Build224.acceptsSyncedMode(light: true, hasOwnChoice: true, incoming: .wifi), "224: HD met eigen keuze volgt de sync")
    check(Build224.acceptsSyncedMode(light: false, hasOwnChoice: false, incoming: .wifi), "224: andere modellen volgen de sync")

    // vak naast de lijst
    check(Build224.showsPreviewPane(mode: .never, light: true, hasOwnChoice: false), "224: HD standaard Nooit houdt het vak")
    check(!Build224.showsPreviewPane(mode: .never, light: true, hasOwnChoice: true), "224: HD bewust Nooit zonder vak (zoals voorheen)")
    check(!Build224.showsPreviewPane(mode: .never, light: false, hasOwnChoice: false), "224: andere modellen Nooit zonder vak")
    check(Build224.showsPreviewPane(mode: .wifi, light: false, hasOwnChoice: true), "224: Alleen wifi toont het vak")
    check(Build224.showsStillInPane(light: true, hasOwnChoice: false) && !Build224.showsStillInPane(light: true, hasOwnChoice: true)
          && !Build224.showsStillInPane(light: false, hasOwnChoice: false), "224: logo in het vak alleen op HD zonder keuze")
}

// MARK: build 225: ongewijzigde catalogus overslaan, publiceren uitstellen, lichte modus 4K 1e generatie

do {
    func hashes(_ v: String = "a") -> [String: String] {
        Dictionary(uniqueKeysWithValues: Build225.hashKeys.map { ($0, v + $0) })
    }
    let sig = Build225.signature(build: "224", other: "Other", skip: "none")
    let rec = Build225.HashRecord(schema: Build225.schema, signature: sig, hashes: hashes(), at: 1)

    // vingerafdrukken vergelijken
    check(Build225.isComplete(hashes()), "225: zes vingerafdrukken is volledig")
    var five = hashes(); five.removeValue(forKey: "ss")
    check(!Build225.isComplete(five), "225: vijf vingerafdrukken is niet volledig")
    var empty = hashes(); empty["lc"] = ""
    check(!Build225.isComplete(empty), "225: een lege vingerafdruk telt niet")
    check(Build225.canSkip(stored: rec, current: hashes(), signature: sig, hasStoredLibrary: true, forced: false),
          "225: alles gelijk = overslaan")
    check(!Build225.canSkip(stored: rec, current: hashes("b"), signature: sig, hasStoredLibrary: true, forced: false),
          "225: andere vingerafdrukken = verwerken")
    var oneOff = hashes(); oneOff["vs"] = "x"
    check(!Build225.canSkip(stored: rec, current: oneOff, signature: sig, hasStoredLibrary: true, forced: false),
          "225: één andere download = verwerken")
    check(!Build225.canSkip(stored: rec, current: five, signature: sig, hasStoredLibrary: true, forced: false),
          "225: een mislukte download = verwerken")
    check(!Build225.canSkip(stored: nil, current: hashes(), signature: sig, hasStoredLibrary: true, forced: false),
          "225: geen bewaarde vingerafdruk = verwerken")
    check(!Build225.canSkip(stored: rec, current: hashes(), signature: sig, hasStoredLibrary: false, forced: false),
          "225: geen bewaarde lijst = verwerken")
    check(!Build225.canSkip(stored: rec, current: hashes(), signature: sig, hasStoredLibrary: true, forced: true),
          "225: handmatig vernieuwen negeert de controle")
    check(!Build225.canSkip(stored: rec, current: hashes(), signature: Build225.signature(build: "225", other: "Other", skip: "none"),
                            hasStoredLibrary: true, forced: false), "225: andere app-build = eenmalig opnieuw")
    var oldSchema = rec; oldSchema.schema = Build225.schema + 1
    check(!Build225.canSkip(stored: oldSchema, current: hashes(), signature: sig, hasStoredLibrary: true, forced: false),
          "225: ander schema = verwerken")
    check(Build225.couldSkip(stored: rec, signature: sig, hasStoredLibrary: true, forced: false), "225: kan overslaan")
    check(!Build225.couldSkip(stored: rec, signature: sig, hasStoredLibrary: true, forced: true), "225: handmatig kan niet overslaan")
    check(!Build225.couldSkip(stored: nil, signature: sig, hasStoredLibrary: true, forced: false), "225: zonder record kan niet")
    check(Build225.shouldStore(hashes: hashes(), complete: true, libraryEmpty: false, cacheSaved: true), "225: geslaagd = bewaren")
    check(!Build225.shouldStore(hashes: hashes(), complete: true, libraryEmpty: false, cacheSaved: false), "225: writeCache mislukt = niet bewaren")
    check(!Build225.shouldStore(hashes: hashes(), complete: false, libraryEmpty: false, cacheSaved: true), "225: onvolledig geleverd = niet bewaren")
    check(!Build225.shouldStore(hashes: hashes(), complete: true, libraryEmpty: true, cacheSaved: true), "225: lege lijst = niet bewaren")
    check(!Build225.shouldStore(hashes: five, complete: true, libraryEmpty: false, cacheSaved: true), "225: onvolledige hashes = niet bewaren")

    // CatalogCheck225 (zelfde regels, met de vingerafdrukken die libraryWithStatus erin zet)
    let c = CatalogCheck225(stored: rec, signature: sig, hasStoredLibrary: true, forced: false)
    c.record(hashes())
    check(c.hashes == hashes() && c.unchanged(c.hashes) && c.couldSkip, "225: CatalogCheck225 gelijk")
    c.record(hashes("z"))
    check(!c.unchanged(c.hashes), "225: CatalogCheck225 anders")

    // handtekening en skipfilter
    eq(Build225.fnv1a("abc"), Build225.fnv1a("abc"), "225: fnv1a is stabiel")
    check(Build225.fnv1a("abc") != Build225.fnv1a("abd"), "225: fnv1a verschilt")
    eq(Build225.skipSignature(active: false, hiddenGroups: ["x"], hiddenKeys: [], merged: [:]), "none", "225: zonder skipfilter none")
    eq(Build225.skipSignature(active: true, hiddenGroups: ["b", "a"], hiddenKeys: ["group:z", "group:y"], merged: ["m": "n", "o": "p"]),
       Build225.skipSignature(active: true, hiddenGroups: ["a", "b"], hiddenKeys: ["group:y", "group:z"], merged: ["o": "p", "m": "n"]),
       "225: skipsignatuur hangt niet af van de volgorde")
    check(Build225.skipSignature(active: true, hiddenGroups: ["a"], hiddenKeys: [], merged: [:])
          != Build225.skipSignature(active: true, hiddenGroups: ["a", "b"], hiddenKeys: [], merged: [:]), "225: andere verborgen categorie = andere signatuur")
    check(Build225.skipSignature(active: true, hiddenGroups: ["a"], hiddenKeys: [], merged: [:])
          != Build225.skipSignature(active: true, hiddenGroups: ["a"], hiddenKeys: [], merged: ["a": "b"]), "225: samenvoegen telt mee")
    check(Build225.skipSignature(active: true, hiddenGroups: [], hiddenKeys: [], merged: [:]) != "none", "225: actief filter is nooit none")
    check(Build225.signature(build: "224", other: "Other", skip: "none") != Build225.signature(build: "224", other: "Overig", skip: "none"),
          "225: andere taal = andere signatuur")
    check(Build225.signature(build: "224", other: "Other", skip: "none") != Build225.signature(build: "224", other: "Other", skip: "abc"),
          "225: ander skipfilter = andere signatuur")

    // bewaren en lezen (klein bestand)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("bingr-selftest-225-\(UUID().uuidString).json")
    Build225.save(rec, to: url)
    check(Build225.load(url) == rec, "225: bewaard record komt terug")
    Build225.remove(url)
    check(Build225.load(url) == nil, "225: verwijderd record is weg")
    try? Data("kapot".utf8).write(to: url)
    check(Build225.load(url) == nil, "225: kapot bestand = geen record (dan volledig verwerken)")
    Build225.remove(url)

    // publiceren: wat verandert er
    check(Build225.publishChange(sameCatalog: true, sameGuide: true) == .unchanged, "225: niets anders = niet publiceren")
    check(Build225.publishChange(sameCatalog: true, sameGuide: false) == .guideOnly, "225: alleen gids = epgVersion")
    check(Build225.publishChange(sameCatalog: false, sameGuide: true) == .full, "225: andere catalogus = publiceren")
    check(Build225.publishChange(sameCatalog: false, sameGuide: false) == .full, "225: alles anders = publiceren")

    // publiceren: uitstellen
    func defers(current: Bool = true, playing: Bool = false, live: Bool = false, bg: Bool = false, waited: TimeInterval = 0) -> Bool {
        Build225.shouldDefer(hasCurrent: current, playing: playing, liveScreen: live, backgrounded: bg, waited: waited)
    }
    check(!defers(), "225: ergens anders in de app = meteen publiceren")
    check(defers(live: true), "225: in Live TV = wachten")
    check(defers(live: true, waited: 599), "225: net voor de 10 minuten = nog wachten")
    check(!defers(live: true, waited: 600), "225: na 10 minuten in Live TV toch toepassen")
    check(defers(playing: true), "225: tijdens afspelen wachten")
    check(defers(playing: true, live: true, waited: 5000), "225: tijdens afspelen nooit, ook niet na 10 minuten")
    check(!defers(live: true, bg: true), "225: naar de achtergrond = toepassen")
    check(defers(playing: true, bg: true), "225: achtergrond maar er speelt iets = wachten")
    check(!defers(current: false, playing: true, live: true), "225: nog niets op het scherm (eerste keer laden) = meteen")
    eq(Build225.maxPublishWait, 600, "225: maximaal 10 minuten wachten")

    // diagnoseregels
    var notes: [String] = []
    notes = Build225.appendNote(notes, "catalogus ongewijzigd: overgeslagen (hash)", stamp: "2026-12-09T10:00:00Z")
    eq(notes, ["2026-12-09T10:00:00Z catalogus ongewijzigd: overgeslagen (hash)"], "225: eerste regel")
    notes = Build225.appendNote(notes, "catalogus ongewijzigd: overgeslagen (hash)", stamp: "2026-12-09T11:00:00Z")
    eq(notes.count, 1, "225: dezelfde regel direct achter elkaar wordt samengevoegd")
    check(notes[0].hasPrefix("2026-12-09T11:00:00Z"), "225: samengevoegde regel heeft het nieuwste tijdstip")
    for i in 0..<20 { notes = Build225.appendNote(notes, "regel \(i)", stamp: "t") }
    eq(notes.count, 12, "225: maximaal 12 regels")
    check(notes.last == "t regel 19" && notes.first == "t regel 8", "225: oudste vallen af, nieuwste onderaan")
    check(Build225.appendNote([], String(repeating: "x", count: 200), stamp: "2026-12-09T10:00:00Z")[0].count <= 80, "225: regel max. 80 tekens")

    // lichte modus: één modelcontrole
    check(Build224.isLightModel("AppleTV5,3"), "225: Apple TV HD blijft licht")
    check(Build224.isLightModel("AppleTV6,2"), "225: Apple TV 4K 1e generatie (A1842) is licht")
    check(Build224.isLightModel(" AppleTV6,2\n"), "225: spaties rond het model tellen niet")
    check(!Build224.isLightModel("AppleTV11,1") && !Build224.isLightModel("AppleTV14,1"), "225: 4K 2e en 3e generatie niet licht")
    check(!Build224.isLightModel("AppleTV6,1") && !Build224.isLightModel("AppleTV6,20"), "225: alleen exact AppleTV6,2")
    check(!Build224.isLightModel("iPhone15,2") && !Build224.isLightModel("iPad14,1") && !Build224.isLightModel("Mac14,2") && !Build224.isLightModel(""),
          "225: andere apparaten niet licht")
    eq(Build224.previewDelay(base: 1.0, light: Build224.isLightModel("AppleTV6,2")), 2.5, "225: 4K 1e generatie: voorbeeld na 2,5 s")
    eq(Build224.guideImagePixel(light: Build224.isLightModel("AppleTV6,2")), 320, "225: 4K 1e generatie: gidsplaatjes 320 px")
    eq(Build224.guideImagePixel(light: Build224.isLightModel("AppleTV11,1")), 480, "225: 4K 2e generatie: gidsplaatjes 480 px")
}

// MARK: build 226: BingrTV

do {
    let json = """
    {"ok":true,"ttl":21600,"items":[
     {"id":"AAA-1","title":" Noorse Kerst Lodge ","description":"Rust","cover":"https://bingrtv.bingr.online/play.php?f=c.jpg&e=1&s=ab","video":"https://bingrtv.bingr.online/play.php?f=v4k.mp4&e=1&s=cd","videoHd":"https://bingrtv.bingr.online/play.php?f=v1080.mp4&e=1&s=ef","sort":10},
     {"id":"bbb-2","title":"Haardvuur","description":null,"cover":"https://bingrtv.bingr.online/play.php?f=c2.jpg","video":"https://bingrtv.bingr.online/play.php?f=v2.mp4","videoHd":null,"sort":20},
     {"id":"aaa-1","title":"dubbel","cover":"https://bingrtv.bingr.online/x","video":"https://bingrtv.bingr.online/y"},
     {"id":"ccc-3","title":"andere host","cover":"https://evil.example.com/c.jpg","video":"https://bingrtv.bingr.online/y"},
     {"id":"ddd-4","title":"http","cover":"http://bingrtv.bingr.online/c.jpg","video":"https://bingrtv.bingr.online/y"},
     {"id":"","title":"zonder id","cover":"https://bingrtv.bingr.online/c","video":"https://bingrtv.bingr.online/y"},
     {"id":"eee-5","title":"","cover":"https://bingrtv.bingr.online/c","video":"https://bingrtv.bingr.online/y"}
    ]}
    """.data(using: .utf8)!
    let l = Build226.parseList(json)
    eq(l?.items.count, 2, "226: alleen geldige items, dubbele en vreemde hosts vallen weg")
    eq(l?.items.first?.id, "aaa-1", "226: id in kleine letters")
    eq(l?.items.first?.title, "Noorse Kerst Lodge", "226: titel getrimd")
    eq(l?.items.last?.title, "Haardvuur", "226: volgorde van de server blijft")
    eq(l?.items.last?.description, "", "226: geen beschrijving = leeg")
    eq(l?.ttl, 21600, "226: ttl uit het antwoord")
    check(l?.items.last?.videoHd == nil, "226: videoHd null = geen")
    check(l?.items.first?.poster == nil, "226: zonder poster-veld geen poster")
    eq(l?.items.first?.seriesPoster, l?.items.first?.cover, "226: Series valt terug op de cover")
    let pj = """
    {"ok":true,"items":[
     {"id":"p1","title":"Met poster","cover":"https://bingrtv.bingr.online/c1.jpg","video":"https://bingrtv.bingr.online/v1.mp4","poster":"https://bingrtv.bingr.online/p1.jpg"},
     {"id":"p2","title":"Poster null","cover":"https://bingrtv.bingr.online/c2.jpg","video":"https://bingrtv.bingr.online/v2.mp4","poster":null},
     {"id":"p3","title":"Poster vreemde host","cover":"https://bingrtv.bingr.online/c3.jpg","video":"https://bingrtv.bingr.online/v3.mp4","poster":"https://evil.example.com/p.jpg"}
    ]}
    """.data(using: .utf8)!
    let pl = Build226.parseList(pj)
    eq(pl?.items.count, 3, "226: een foute poster laat het item niet vallen")
    eq(pl?.items[0].seriesPoster.absoluteString, "https://bingrtv.bingr.online/p1.jpg", "226: Series gebruikt de poster")
    eq(pl?.items[0].cover.absoluteString, "https://bingrtv.bingr.online/c1.jpg", "226: Live TV houdt de cover")
    check(pl?.items[1].poster == nil && pl?.items[1].seriesPoster.absoluteString.hasSuffix("c2.jpg") == true, "226: poster null = cover")
    check(pl?.items[2].poster == nil && pl?.items[2].seriesPoster.absoluteString.hasSuffix("c3.jpg") == true, "226: poster van een andere host = cover")
    check(Build226.parseList(Data("{\"ok\":false}".utf8)) == nil, "226: ok:false is geen lijst")
    check(Build226.parseList(Data("kapot".utf8)) == nil, "226: kapotte JSON is geen lijst")
    eq(Build226.parseList(Data("{\"ok\":true,\"items\":[],\"ttl\":5}".utf8))?.ttl, 300, "226: ttl minimaal 5 minuten")
    eq(Build226.parseList(Data("{\"ok\":true,\"items\":[]}".utf8))?.ttl, 21600, "226: zonder ttl 6 uur")
    if let a = l?.items.first, let b = l?.items.last {
        eq(Build226.pickVideo(a, light: false).absoluteString.contains("v4k"), true, "226: normaal de 4K-mp4")
        eq(Build226.pickVideo(a, light: true).absoluteString.contains("v1080"), true, "226: licht apparaat de 1080p-variant")
        eq(Build226.pickVideo(b, light: true).absoluteString.contains("v2.mp4"), true, "226: licht zonder 1080p blijft de gewone mp4")
        eq(Build226.pickVideo(a, light: Build224.isLightModel("AppleTV6,2")).absoluteString.contains("v1080"), true, "226: Apple TV 4K 1e generatie = videoHd")
        eq(Build226.pickVideo(a, light: Build224.isLightModel("AppleTV5,3")).absoluteString.contains("v1080"), true, "226: Apple TV HD = videoHd")
        eq(Build226.pickVideo(a, light: Build224.isLightModel("AppleTV11,1")).absoluteString.contains("v4k"), true, "226: Apple TV 4K 2e generatie = 4K")
    }
}

// ids
eq(Build226.itemID("ABC-1"), "bingrtv:abc-1", "226: id van een item")
eq(Build226.uuid(fromID: "bingrtv:abc-1"), "abc-1", "226: uuid uit een kanaal-id")
eq(Build226.uuid(fromID: "bingrtv:abc-1:1"), "abc-1", "226: uuid uit een aflevering-id")
eq(Build226.uuid(fromID: "xtream123"), nil as String?, "226: geen BingrTV-id")
check(Build226.isOwnID("bingrtv:x") && !Build226.isOwnID("x-bingrtv:"), "226: isOwnID")
check(!Build226.idPrefix.contains("|"), "226: id zonder scheidingsteken van sleutels")

// zichtbaarheid
check(Build226.isVisible(enabled: true, serverCount: 1, restrictedProfile: false, itemCount: 3), "226: aan, één server = zichtbaar")
check(!Build226.isVisible(enabled: true, serverCount: 0, restrictedProfile: false, itemCount: 3), "226: zonder server niet")
check(!Build226.isVisible(enabled: false, serverCount: 2, restrictedProfile: false, itemCount: 3), "226: uitgezet niet")
check(!Build226.isVisible(enabled: true, serverCount: 2, restrictedProfile: true, itemCount: 3), "226: nooit in een kinderprofiel")
check(!Build226.isVisible(enabled: true, serverCount: 2, restrictedProfile: false, itemCount: 0), "226: lege lijst niet")

// verversen
do {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    check(Build226.isStale(fetchedAt: nil, ttl: 21600, now: t0), "226: nog nooit opgehaald = verversen")
    check(!Build226.isStale(fetchedAt: t0, ttl: 21600, now: t0.addingTimeInterval(3600)), "226: na een uur nog vers")
    check(Build226.isStale(fetchedAt: t0, ttl: 21600, now: t0.addingTimeInterval(21600 - 599)), "226: 10 minuten voor het verlopen verversen")
    check(Build226.isStale(fetchedAt: t0, ttl: 21600, now: t0.addingTimeInterval(30000)), "226: verlopen = verversen")
    check(Build226.isStale(fetchedAt: t0.addingTimeInterval(100), ttl: 21600, now: t0), "226: klok teruggesprongen = verversen")
    check(!Build226.isStale(fetchedAt: t0, ttl: 300, now: t0.addingTimeInterval(30)), "226: korte ttl niet meteen verlopen")
    eq(Build226.maxLinkRetries, 1, "226: één nieuwe poging na een verlopen link")
}

// sessieberichten
eq(Build226.sanitizeDevice("iPhone15,2"), "iPhone15,2", "226: modelnaam blijft")
eq(Build226.sanitizeDevice("AppleTV6,2"), "AppleTV6,2", "226: Apple TV-model blijft")
eq(Build226.sanitizeDevice("Léon's <iPad>; DROP"), "Lons iPad DROP", "226: vreemde tekens eruit")
eq(Build226.sanitizeDevice(""), "unknown", "226: leeg = unknown")
eq(Build226.sanitizeDevice(String(repeating: "a", count: 90)).count, 40, "226: device hooguit 40 tekens")
if let b = Build226.eventBody(session: "s1", item: "i1", surface: "live", platform: "tvos", device: "AppleTV14,1", seconds: 60) {
    eq(b["action"] as? String, "event", "226: action event")
    eq(b["seconds"] as? Int, 60, "226: seconds")
    eq(b["platform"] as? String, "tvos", "226: platform")
    eq(Set(b.keys), ["action", "session", "item", "surface", "platform", "device", "seconds"], "226: alleen deze velden, niets persoonlijks")
} else { check(false, "226: eventBody ontbreekt") }
check(Build226.eventBody(session: "s", item: "i", surface: "tv", platform: "ios", device: "x", seconds: 0) == nil, "226: onbekende surface geweigerd")
check(Build226.eventBody(session: "s", item: "i", surface: "series", platform: "android", device: "x", seconds: 0) == nil, "226: Apple stuurt geen andere platforms")
eq(Build226.eventBody(session: "s", item: "i", surface: "series", platform: "macos", device: "Mac14,2", seconds: -5)?["seconds"] as? Int, 0, "226: seconds nooit negatief")

do {
    var c = Build226.WatchClock()
    check(c.needsStop, "226: start nog niet verstuurd")
    c.sent()   // start, 0 s
    check(!c.needsStop, "226: na de start niets te melden")
    var sends = 0
    for _ in 0..<59 { if c.tick(playing: true) { sends += 1 } }
    eq(sends, 0, "226: binnen 60 s geen bericht")
    check(c.tick(playing: true), "226: na 60 s kijktijd een bericht")
    c.sent()
    for _ in 0..<30 { _ = c.tick(playing: false) }
    eq(c.seconds, 60, "226: pauze telt niet mee")
    check(!c.needsStop, "226: niets nieuws sinds het laatste bericht")
    for _ in 0..<10 { _ = c.tick(playing: true) }
    check(c.needsStop, "226: bij stoppen nog een bericht met de restkijktijd")
    eq(c.seconds, 70, "226: kijktijd 70 s")
    var d = Build226.WatchClock()
    var n = 0
    for _ in 0..<185 { if d.tick(playing: true) { n += 1; d.sent() } }
    eq(n, 3, "226: 185 s = berichten op 60, 120 en 180 s")
}

// watermerk
do {
    let r = Build226.videoRect(in: CGSize(width: 1920, height: 1080))
    check(abs(Double(r.width) - (1920)) < 1e-6, "226: 16:9 op 16:9: hele breedte")
    let f = Build226.watermarkFrame(in: CGSize(width: 1920, height: 1080))
    check(abs(Double(f.width) - (288)) < 1e-6, "226: watermerk 15% van de breedte")
    check(abs(Double(f.minY) - (57.6)) < 1e-6, "226: 3% van de breedte vanaf boven")
    check(abs(Double(f.maxX) - (1920 - 57.6)) < 1e-6, "226: 3% van de breedte vanaf rechts")
    check(abs(f.width / f.height - Build226.logoRatio) < 0.0001, "226: verhouding van het logo blijft")
    // iPhone liggend (breder dan 16:9): het videovlak is smaller dan het scherm
    let w = Build226.watermarkFrame(in: CGSize(width: 2400, height: 1080))
    check(abs(Double(w.width) - (288)) < 1e-6, "226: videovlak 1920 breed in een scherm van 2400")
    check(abs(Double(w.maxX) - (2400 / 2 + 960 - 57.6)) < 1e-6, "226: rechtsboven in het videovlak, niet in het scherm")
    // iPhone staand: het videovlak is 16:9 in het midden
    let p = Build226.watermarkFrame(in: CGSize(width: 390, height: 844))
    check(abs(Double(p.width) - (390 * 0.15)) < 1e-6, "226: staand 15% van de schermbreedte")
    let videoTop: Double = 844.0 / 2.0 - 390.0 * 9.0 / 16.0 / 2.0
    check(Double(p.minY) > videoTop, "226: staand binnen het videovlak")
    check(Build226.watermarkFrame(in: .zero) == .zero, "226: zonder ruimte geen watermerk")
    check(abs(Double(Build226.watermarkOpacity) - (0.58)) < 1e-6, "226: dekking 0,58")
}

// BingrTV lokaal: voortgang, gezien, Verder kijken, Mijn lijst en opruimen
do {
    let t0 = Date(timeIntervalSince1970: 2_000_000)
    var st = Build226.Local()
    eq(Build226.localKey, "bingrtv.local.v1", "226: lokale sleutel")
    st = Build226.record(st, item: "a", fraction: 0.4, position: 400, duration: 1000, surface: "live", now: t0)
    eq(Build226.resume(st, item: "a")?.position, 400, "226: hervatten op 400 s")
    eq(Build226.resume(st, item: "a")?.surface, "live", "226: schermsoort bewaard")
    check(Build226.resume(st, item: "b") == nil, "226: geen voortgang = vanaf het begin")
    let same = Build226.record(st, item: "a", fraction: 0.01, position: 10, duration: 1000, surface: "live", now: t0)
    eq(same, st, "226: onder 2% verandert er niets")
    let short = Build226.record(st, item: "x", fraction: 0.5, position: 10, duration: 30, surface: "live", now: t0)
    eq(short, st, "226: te korte video niets bewaren")
    check(Build226.record(st, item: "a", fraction: .nan, position: 1, duration: 1000, surface: "live", now: t0) == st, "226: NaN genegeerd")
    st = Build226.record(st, item: "b", fraction: 0.2, position: 200, duration: 1000, surface: "series", now: t0.addingTimeInterval(100))
    let valid: Set<String> = ["a", "b", "c"]
    eq(Build226.continueList(st, valid: valid).map { $0.item }, ["b", "a"], "226: Verder kijken: laatst bekeken eerst")
    eq(Build226.continueList(st, valid: ["a"]).map { $0.item }, ["a"], "226: alleen items die nog in de lijst staan")
    eq(Build226.continueList(st, valid: valid, limit: 1).count, 1, "226: limiet")
    // bijna klaar = gezien
    st = Build226.record(st, item: "a", fraction: 0.95, position: 950, duration: 1000, surface: "live", now: t0.addingTimeInterval(200))
    check(Build226.resume(st, item: "a") == nil, "226: 95% = gezien, niet hervatten")
    eq(Build226.continueList(st, valid: valid).map { $0.item }, ["b"], "226: gezien staat niet meer in Verder kijken")
    eq(st.watched, ["a"], "226: gezien bewaard")
    st = Build226.record(st, item: "a", fraction: 0.3, position: 300, duration: 1000, surface: "live", now: t0.addingTimeInterval(300))
    check(st.watched.isEmpty && Build226.resume(st, item: "a") != nil, "226: opnieuw kijken haalt het gezien-label weg")
    check(Build226.record(st, item: "a", fraction: 0.949, position: 949, duration: 1000, surface: "live", now: t0).progress["a"] != nil,
          "226: net onder 95% is nog niet gezien")
    // Mijn lijst
    var m = Build226.Local()
    m = Build226.toggleList(m, item: "a")
    m = Build226.toggleList(m, item: "b")
    eq(m.myList, ["b", "a"], "226: laatst toegevoegd eerst")
    eq(Build226.myListItems(m, valid: ["a"]), ["a"], "226: Mijn lijst alleen met items uit de lijst")
    m = Build226.toggleList(m, item: "b")
    eq(m.myList, ["a"], "226: nog een keer = weghalen")
    check(Build226.toggleList(m, item: "").myList == ["a"], "226: leeg id negeren")
    // opruimen
    st.myList = ["a", "z"]; st.watched = ["z"]
    st.progress["z"] = Build226.Progress(fraction: 0.5, position: 1, surface: "live", updated: 1)
    let pr = Build226.prune(st, valid: ["a", "b"])
    check(pr.progress["z"] == nil && pr.myList == ["a"] && pr.watched.isEmpty && pr.progress["b"] != nil, "226: opruimen wat niet meer bestaat")
    eq(Build226.prune(st, valid: []), st, "226: een lege lijst wist niets")
    // JSON rond
    let enc = try? JSONEncoder().encode(st)
    check(enc.flatMap { try? JSONDecoder().decode(Build226.Local.self, from: $0) } == st, "226: lokale staat blijft gelijk na opslaan en laden")
    check(Build226.showsLocalRows(visible: true, allowedContinue: true) && !Build226.showsLocalRows(visible: false, allowedContinue: true)
          && !Build226.showsLocalRows(visible: true, allowedContinue: false), "226: rijen alleen als BingrTV zichtbaar is")
    eq(Build226.progressInterval, 10, "226: voortgang elke 10 s")
}

// build 227: BingrTV in Verder kijken (gemengd), rij op Home, vastgepinde zender
do {
    struct MixItem { let id: String; let new: Bool; let at: Double }
    let t0: Double = 3_000_000
    var loc = Build226.Local()
    loc = Build226.record(loc, item: "tv1", fraction: 0.3, position: 300, duration: 1000, surface: "live", now: Date(timeIntervalSince1970: t0 + 50))
    loc = Build226.record(loc, item: "tv2", fraction: 0.5, position: 500, duration: 1000, surface: "series", now: Date(timeIntervalSince1970: t0 + 10))
    var mixed: [MixItem] = [MixItem(id: "film", new: false, at: t0 + 30), MixItem(id: "nieuw", new: true, at: t0 + 99)]
    for e in Build226.continueList(loc, valid: ["tv1", "tv2"]) { mixed.append(MixItem(id: "bingrtv:" + e.item, new: false, at: e.progress.updated)) }
    let order: [String] = Build196.continueOrder(mixed, isNew: { $0.new }, updated: { Date(timeIntervalSince1970: $0.at) }).map { $0.id }
    eq(order, ["bingrtv:tv1", "film", "bingrtv:tv2", "nieuw"], "227: BingrTV gemengd op laatst-bekeken, nieuwe aflevering als laatste")
    let removed = Build226.removeProgress(loc, item: "tv1")
    check(removed.progress["tv1"] == nil && removed.progress["tv2"] != nil && removed.watched.isEmpty, "227: uit Verder kijken halen")
    eq(Build226.homeRowIndex(streaming: 4, mylist: 1, continueIndex: 0), 4, "227: rij BingrTV direct boven Nieuw op Bingr")
    eq(Build226.homeRowIndex(streaming: nil, mylist: 1, continueIndex: 0), 2, "227: zonder Nieuw op Bingr na Mijn lijst")
    eq(Build226.homeRowIndex(streaming: nil, mylist: nil, continueIndex: 2), 3, "227: anders na Verder kijken")
    eq(Build226.homeRowIndex(streaming: nil, mylist: nil, continueIndex: nil), 0, "227: anders bovenaan")
    check(Build226.pinsFirstChannel(visible: true, inBingrTVCategory: false, searching: false), "227: zender vastgepind in gewone categorie")
    check(!Build226.pinsFirstChannel(visible: true, inBingrTVCategory: true, searching: false), "227: niet in de BingrTV-categorie zelf")
    check(!Build226.pinsFirstChannel(visible: true, inBingrTVCategory: false, searching: true), "227: niet dubbel bij zoeken")
    check(!Build226.pinsFirstChannel(visible: false, inBingrTVCategory: false, searching: false), "227: niet zichtbaar = niet vastgepind")
    do {   // build 230: alle Live TV-video's in de gids, oud naar nieuw
        func it(_ id: String, _ sort: Int) -> Build226.Item {
            Build226.Item(id: id, title: id, description: "", cover: URL(string: "https://bingrtv.bingr.online/\(id).jpg")!, video: URL(string: "https://bingrtv.bingr.online/\(id).mp4")!, sort: sort)
        }
        // de server geeft de nieuwste eerst: n3, n2, n1
        eq(Build226.guideOrder([it("n3", 100), it("n2", 100), it("n1", 100)]).map { $0.id }, ["n1", "n2", "n3"], "230: gelijke sort: oud naar nieuw (omgekeerde serverlijst)")
        eq(Build226.guideOrder([it("n3", 100), it("n2", 5), it("n1", 100)]).map { $0.id }, ["n2", "n1", "n3"], "230: eigen sort gaat voor")
        eq(Build226.guideOrder([]).count, 0, "230: leeg blijft leeg")
        // één zender met een nagebootst dagschema
        let d0 = Date(timeIntervalSince1970: 1_800_000_000), d1 = d0.addingTimeInterval(86_400)
        let sl3 = Build226.schedule(count: 3, dayStart: d0, nextDayStart: d1)
        eq(sl3.count, 3, "230: drie blokken voor drie video's")
        eq(sl3[0].start, d0, "230: eerste blok begint bij het begin van de dag")
        eq(sl3[1].start, d0.addingTimeInterval(8 * 3600), "230: blokken even lang (24 u / 3)")
        eq(sl3[2].end, d1, "230: laatste blok loopt door tot het einde van de dag")
        let sl7 = Build226.schedule(count: 7, dayStart: d0, nextDayStart: d1)
        eq(sl7.last?.end, d1, "230: ook bij 7 video's sluit het schema op het einde van de dag")
        eq(zip(sl7, sl7.dropFirst()).allSatisfy { $0.0.end == $0.1.start }, true, "230: blokken sluiten op elkaar aan")
        eq(Build226.schedule(count: 0, dayStart: d0, nextDayStart: d1).count, 0, "230: geen video's = geen schema")
        eq(Build226.schedule(count: 1, dayStart: d0, nextDayStart: d1).first?.end, d1, "230: één video = de hele dag")
        eq(Build226.nowSlot(sl3, now: d0.addingTimeInterval(9 * 3600))?.index, 1, "230: om 9 uur loopt de tweede video")
        eq(Build226.nowSlot(sl3, now: d1.addingTimeInterval(1)) == nil, true, "230: buiten het schema geen blok")
    }
}

// build 227: delen en links van BingrTV
do {
    let id = "0b9a6c52-3f1e-4a7d-9c21-5d8e7f6a1b34"
    check(Build226.isValidUUID(id), "227: geldige uuid")
    check(!Build226.isValidUUID("xyz") && !Build226.isValidUUID(id + "0") && !Build226.isValidUUID(id.replacingOccurrences(of: "0", with: "g")), "227: ongeldige uuid")
    eq(Build226.shareURL(uuid: id.uppercased())?.absoluteString, "https://bingr.online/titel/?btv=" + id, "227: deellink in kleine letters")
    eq(Build226.deepLinkURL(uuid: id)?.absoluteString, "bingr://bingrtv?id=" + id, "227: deeplink")
    check(Build226.shareURL(uuid: "nope") == nil, "227: geen deellink voor een ongeldig id")
    eq(Build226.parseLink(URL(string: "bingr://bingrtv?id=" + id)!), id, "227: bingr://bingrtv")
    eq(Build226.parseLink(URL(string: "https://bingr.online/titel/?btv=" + id.uppercased())!), id, "227: universele link")
    eq(Build226.parseLink(URL(string: "https://www.bingr.online/titel?btv=" + id)!), id, "227: www en zonder slash")
    check(Build226.parseLink(URL(string: "https://evil.example.com/titel/?btv=" + id)!) == nil, "227: andere host geweigerd")
    check(Build226.parseLink(URL(string: "https://bingr.online/titel/?btv=niet-een-uuid")!) == nil, "227: ongeldige uuid geweigerd")
    check(Build226.parseLink(URL(string: "bingr://title?type=tv&id=5&q=x")!) == nil, "227: gewone titel-link is geen BingrTV")
    check(Build226.parseLink(URL(string: "https://bingr.online/titel/?type=tv&id=5")!) == nil, "227: universele titel-link zonder btv")
    if let u = Build226.shareURL(uuid: id) { eq(Build226.parseLink(u), id, "227: deellink leest zichzelf terug") }
}

// build 228: BingrTV-series met afleveringen, plaatsing Live TV / Series
do {
    let S1 = "11111111-1111-1111-1111-111111111111"
    let V1 = "aaaaaaaa-0000-0000-0000-000000000001"
    let V2 = "aaaaaaaa-0000-0000-0000-000000000002"
    let V3 = "aaaaaaaa-0000-0000-0000-000000000003"
    let V4 = "aaaaaaaa-0000-0000-0000-000000000004"
    let H = "https://bingrtv.bingr.online/play.php?f="
    let json = """
    {"ok":true,"ttl":21600,
     "items":[
      {"id":"\(V2)","title":"Aflevering twee","description":"b","cover":"\(H)c2.jpg","video":"\(H)v2.mp4","sort":10,"live":false,"inSeries":true,"seriesId":"\(S1)","season":1,"episode":2},
      {"id":"\(V1)","title":"Aflevering een","description":"a","cover":"\(H)c1.jpg","video":"\(H)v1.mp4","sort":10,"live":true,"inSeries":true,"seriesId":"\(S1)","season":1,"episode":1},
      {"id":"\(V3)","title":"Alleen zender","description":"","cover":"\(H)c3.jpg","video":"\(H)v3.mp4","sort":20,"live":true,"inSeries":false,"seriesId":null,"season":1,"episode":1},
      {"id":"\(V4)","title":"Losse video","description":"","cover":"\(H)c4.jpg","video":"\(H)v4.mp4","sort":30,"live":true,"inSeries":true,"seriesId":null,"season":1,"episode":1},
      {"id":"aaaaaaaa-0000-0000-0000-000000000005","title":"Nergens","cover":"\(H)c5.jpg","video":"\(H)v5.mp4","live":false,"inSeries":false}
     ],
     "series":[{"id":"\(S1)","title":"Kerstserie","description":"Over kerst","cover":"\(H)sc.jpg","poster":"\(H)sp.jpg","sort":5}]}
    """.data(using: .utf8)!
    let l = Build226.parseList(json)
    eq(l?.items.count, 4, "228: video zonder plek (niet live, niet in series) valt weg")
    eq(l?.series?.count, 1, "228: een serie uit het v2-antwoord")
    eq(l?.items.first?.season, 1, "228: seizoen gelezen")
    eq(l?.items.first?.episode, 2, "228: aflevering gelezen")
    eq(l?.items.first?.seriesID, S1, "228: serie-uuid gelezen")
    let items = l?.items ?? []
    let shows = Build228.shows(items: items, series: l?.series)
    eq(shows.count, 2, "228: een serie en een losse video in Series")
    eq(shows.first?.id, S1, "228: serie eerst (sort 5)")
    eq(shows.first?.episodes.map { $0.id }, [V1, V2], "228: afleveringen op seizoen en aflevering")
    eq(shows.first?.seriesPoster.absoluteString, H + "sp.jpg", "228: poster van de serie")
    eq(shows.last?.id, V4, "228: losse video blijft een serie met één aflevering")
    eq(shows.last?.loose, true, "228: losse video herkend")
    eq(Build228.channels(items).map { $0.id }, [V1, V3, V4], "228: zenders = video's met live")
    // oud antwoord zonder series
    let old = Build226.parseList(Data("{\"ok\":true,\"items\":[{\"id\":\"x1\",\"title\":\"Oud\",\"cover\":\"\(H)c\",\"video\":\"\(H)v\"}]}".utf8))
    check(old?.series == nil, "228: oud antwoord heeft geen series")
    let oldShows = Build228.shows(items: old?.items ?? [], series: old?.series)
    eq(oldShows.count, 1, "228: oud antwoord: elke video is een losse serie")
    eq(Build228.channels(old?.items ?? []).count, 1, "228: oud antwoord: en een zender")
    // serie niet in het antwoord: aflevering valt weg uit Series
    eq(Build228.shows(items: items, series: []).count, 1, "228: video van een onbekende serie niet in Series")
    // zichtbaarheid per plek
    check(Build228.isVisible(spot: .live, enabled: true, serverCount: 1, restrictedProfile: false, channelCount: 1, showCount: 0), "228: Live TV met een zender")
    check(!Build228.isVisible(spot: .live, enabled: true, serverCount: 1, restrictedProfile: false, channelCount: 0, showCount: 3), "228: Live TV zonder zender verborgen")
    check(Build228.isVisible(spot: .series, enabled: true, serverCount: 1, restrictedProfile: false, channelCount: 0, showCount: 1), "228: Series met een serie")
    check(!Build228.isVisible(spot: .series, enabled: true, serverCount: 1, restrictedProfile: false, channelCount: 4, showCount: 0), "228: Series zonder serie verborgen")
    check(!Build228.isVisible(spot: .series, enabled: true, serverCount: 0, restrictedProfile: false, channelCount: 4, showCount: 4), "228: zonder server niets")
    check(!Build228.isVisible(spot: .any, enabled: true, serverCount: 1, restrictedProfile: true, channelCount: 4, showCount: 4), "228: kinderprofiel niets")
    // id's en links
    let eid = Build228.episodeID(show: S1.uppercased(), video: V2)
    eq(eid, "bingrtv:" + S1 + ":" + V2, "228: id van een aflevering")
    eq(Build228.videoUUID(fromEpisodeID: eid), V2, "228: video-uuid uit het afleveringsid")
    eq(Build226.uuid(fromID: eid), S1, "228: serie-uuid uit het afleveringsid")
    check(Build228.videoUUID(fromEpisodeID: "bingrtv:" + V1 + ":1") == nil, "228: oud afleveringsid heeft geen video-uuid")
    check(Build228.videoUUID(fromEpisodeID: "bingrtv:" + V1) == nil, "228: serie-id is geen afleveringsid")
    eq(Build228.showID(forUUID: S1, items: items, shows: shows), S1, "228: link met serie-uuid")
    eq(Build228.showID(forUUID: V2.uppercased(), items: items, shows: shows), S1, "228: link met video-uuid opent de serie")
    eq(Build228.showID(forUUID: V4, items: items, shows: shows), V4, "228: link met uuid van een losse video")
    check(Build228.showID(forUUID: V3, items: items, shows: shows) == nil, "228: alleen-zender is geen serie")
    check(Build228.showID(forUUID: "nietbekend", items: items, shows: shows) == nil, "228: onbekend uuid")
    // volgende aflevering
    if let sh = shows.first {
        eq(Build228.nextEpisode(after: V1, in: sh)?.id, V2, "228: volgende aflevering")
        check(Build228.nextEpisode(after: V2, in: sh) == nil, "228: laatste aflevering heeft geen volgende")
    }
    // Verder kijken: één tegel per serie, met de laatst bekeken aflevering
    let t0 = Date(timeIntervalSince1970: 3_000_000)
    var loc = Build226.Local()
    loc = Build226.record(loc, item: V1, fraction: 0.5, position: 500, duration: 1000, surface: "series", now: t0)
    loc = Build226.record(loc, item: V2, fraction: 0.25, position: 250, duration: 1000, surface: "series", now: t0.addingTimeInterval(50))
    loc = Build226.record(loc, item: V3, fraction: 0.1, position: 100, duration: 1000, surface: "live", now: t0.addingTimeInterval(10))
    let ce = Build228.continueEntries(loc, items: items, shows: shows)
    eq(ce.count, 2, "228: Verder kijken: serie en zender, elk één tegel")
    eq(ce.first?.item.id, V2, "228: laatst bekeken aflevering hervat")
    eq(ce.first?.title, "Kerstserie", "228: titel van de serie")
    eq(ce.first?.artwork.absoluteString, H + "sp.jpg", "228: serieposter")
    eq(ce.first?.showsEpisode, true, "228: S1 E2 bij een echte serie")
    eq(ce.last?.title, "Alleen zender", "228: zender houdt eigen titel")
    eq(ce.last?.surface, "live", "228: zender hervat in Live TV")
    eq(Build228.minutesLeft(Build226.Progress(fraction: 0.25, position: 250, surface: "series", updated: 0)), 12, "228: minuten over")
    eq(Build228.progressIDsToRemove(ce[0]).sorted(), [V1, V2], "228: serie uit Verder kijken haalt alle afleveringen weg")
    // Mijn lijst per serie (ook de lijst van 227 met een video-uuid)
    var ml = Build226.toggleList(Build226.Local(), item: V4)
    ml = Build226.toggleList(ml, item: S1)
    eq(Build228.myListShows(ml, shows: shows).map { $0.id }, [S1, V4], "228: Mijn lijst per serie")
    ml = Build226.toggleList(ml, item: "weg")
    eq(Build228.myListShows(ml, shows: shows).count, 2, "228: onbekend uuid uit Mijn lijst valt weg")
    check(Build228.validKeys(items: items, shows: shows).contains(S1), "228: serie-uuid blijft bewaard bij opruimen")
    check(Build228.validKeys(items: items, shows: shows).contains(V2), "228: video-uuid blijft bewaard bij opruimen")
    // delen
    eq(Build226.parseLink(URL(string: "https://bingr.online/titel/?btv=" + S1)!), S1, "228: deellink met serie-uuid")
}

// build 229: BingrTV in het gewone profiel (Mijn lijst, voortgang, gezien)
do {
    let S1 = "11111111-1111-1111-1111-111111111111"
    let V1 = "aaaaaaaa-0000-0000-0000-000000000001"
    let V2 = "aaaaaaaa-0000-0000-0000-000000000002"
    let V4 = "aaaaaaaa-0000-0000-0000-000000000004"
    let H = "https://bingrtv.bingr.online/play.php?f="
    let json = """
    {"ok":true,"ttl":21600,
     "items":[
      {"id":"\(V2)","title":"Aflevering twee","description":"b","cover":"\(H)c2.jpg","video":"\(H)v2.mp4","sort":10,"live":false,"inSeries":true,"seriesId":"\(S1)","season":1,"episode":2},
      {"id":"\(V1)","title":"Aflevering een","description":"a","cover":"\(H)c1.jpg","video":"\(H)v1.mp4","sort":10,"live":true,"inSeries":true,"seriesId":"\(S1)","season":1,"episode":1},
      {"id":"\(V4)","title":"Losse video","description":"","cover":"\(H)c4.jpg","video":"\(H)v4.mp4","sort":30,"live":true,"inSeries":true,"seriesId":null,"season":1,"episode":1}
     ],
     "series":[{"id":"\(S1)","title":"Kerstserie","description":"x","cover":"\(H)sc.jpg","poster":"\(H)sp.jpg","sort":5}]}
    """.data(using: .utf8)!
    let l = Build226.parseList(json)
    let items = l?.items ?? []
    let shows = Build228.shows(items: items, series: l?.series)
    // sleutels
    eq(Build229.myListKey(show: S1.uppercased()), "bingrtv|bingrtv:" + S1, "229: sleutel Mijn lijst, kleine letters")
    eq(Build229.watchedKey(video: V1), "bingrtv|bingrtv:" + V1, "229: sleutel gezien")
    eq(Build229.progressKey(video: V1), "bingrtv:" + V1, "229: sleutel voortgang")
    eq(Build229.uuid(fromListKey: "BingrTV|bingrtv:" + S1), S1, "229: server-id hoofdletterongevoelig")
    check(Build229.uuid(fromListKey: "x|bingrtv:" + S1) == nil, "229: andere server is geen BingrTV")
    check(Build229.uuid(fromListKey: "bingrtv|bingrtv:geen-uuid") == nil, "229: ongeldig uuid geweigerd")
    eq(Build229.uuid(fromProgressKey: "bingrtv:" + V2), V2, "229: video-uuid uit voortgangssleutel")
    check(Build229.isBingrTVKey("bingrtv|bingrtv:" + S1) && Build229.isBingrTVKey("bingrtv:" + V1), "229: BingrTV-sleutels herkend")
    check(!Build229.isBingrTVKey("00000000-0000-0000-0000-000000000001|123"), "229: gewone sleutel is geen BingrTV")
    check(Build229.isServerID("BINGRTV") && !Build229.isServerID("abc"), "229: bingrtv is geen echte server")
    check(MyListID.origin(of: "bingrtv|bingrtv:" + S1, activeSID: "X") == nil, "229: BingrTV nooit als server behandeld")
    // Mijn lijst: nieuwste eerst, onbekend blijft verborgen
    let keys = [Build229.myListKey(show: V4), Build229.myListKey(show: S1), "bingrtv|bingrtv:aaaaaaaa-0000-0000-0000-0000000000ff"]
    let at: [String: Double] = [keys[0]: 200, keys[1]: 100, keys[2]: 300]
    let ml = Build229.orderedMyList(keys: keys, at: { at[$0] ?? 0 }, items: items, shows: shows)
    eq(ml.map { $0.show.id }, [V4, S1], "229: Mijn lijst op tijd, onbekende serie niet getoond")
    let viaEpisode = Build229.orderedMyList(keys: [Build229.myListKey(show: V2)], at: { _ in 5 }, items: items, shows: shows)
    eq(viaEpisode.map { $0.show.id }, [S1], "229: sleutel met aflevering-uuid wijst naar de serie")
    check(Build229.inMyList(Set(keys), show: S1) && !Build229.inMyList(Set(keys), show: V1), "229: inMyList")
    // voortgang en gezien uit het profiel
    let rows = [Build229.ProgressRow(video: V2, fraction: 0.25, position: 250, updated: 50, surface: nil),
                Build229.ProgressRow(video: V1, fraction: 0.97, position: 970, updated: 60, surface: "series"),
                Build229.ProgressRow(video: V4, fraction: 0.5, position: 500, updated: 10, surface: "live")]
    let st = Build229.localState(progress: rows, watched: [Build229.watchedKey(video: V1), "bingrtv|tmdb-1", "x|y"])
    eq(st.progress.keys.sorted(), [V2, V4], "229: afgekeken voortgang telt niet mee")
    eq(st.progress[V2]?.surface, "series", "229: zonder bekend scherm: Series")
    eq(st.progress[V4]?.surface, "live", "229: scherm uit het extra veld")
    eq(st.watched, [V1], "229: gezien uit het profiel")
    let ce = Build228.continueEntries(st, items: items, shows: shows)
    eq(ce.first?.title, "Kerstserie", "229: Verder kijken uit het profiel")
    // meten
    eq(Build229.record(fraction: 0.5, position: 500, duration: 1000), .progress(fraction: 0.5, position: 500), "229: voortgang")
    eq(Build229.record(fraction: 0.96, position: 960, duration: 1000), .watched, "229: gezien vanaf 95%")
    eq(Build229.record(fraction: 0.01, position: 10, duration: 1000), .ignore, "229: onder 2% niets")
    eq(Build229.record(fraction: 0.5, position: 20, duration: 40), .ignore, "229: te korte video")
    // extra velden
    let meta = Build229.progressMeta(video: V2, surface: "series", items: items, shows: shows)
    eq(meta?.title, "Kerstserie S1 E2", "229: titel serie S1 E2")
    eq(meta?.extra.show, S1, "229: show = serie-uuid")
    let loose = Build229.progressMeta(video: V4, surface: "series", items: items, shows: shows)
    eq(loose?.title, "Losse video", "229: losse video: eigen titel")
    eq(loose?.extra.show, V4, "229: losse video: show = video-uuid")
    let live = Build229.progressMeta(video: V1, surface: "live", items: items, shows: shows)
    eq(live?.extra.surface, "live", "229: Live TV onthouden")
    check(Build229.progressMeta(video: "onbekend", surface: "series", items: items, shows: shows) == nil, "229: onbekende video")
    if let m = meta {
        let j = Build229.extraJSON(m.extra)
        eq(j["playlistID"] as? String, "bingrtv", "229: playlistID bingrtv")
        eq(Build229.extra(fromJSON: j), m.extra, "229: extra velden lezen zichzelf terug")
    }
    check(Build229.extra(fromJSON: ["playlistID": "00000000-0000-0000-0000-000000000001"]) == nil, "229: gewone voortgang zonder extra")
    eq(Build229.extra(fromJSON: ["playlistID": "bingrtv", "show": S1])?.season, 1, "229: seizoen standaard 1")
    // eenmalige overzetting
    var local = Build226.Local()
    local = Build226.toggleList(local, item: S1)
    local = Build226.toggleList(local, item: V4)
    local = Build226.toggleList(local, item: "weg")
    local.watched = [V1]
    local.progress[V2] = Build226.Progress(fraction: 0.4, position: 400, surface: "series", updated: 100)
    local.progress[V4] = Build226.Progress(fraction: 0.4, position: 400, surface: "live", updated: 100)
    local.progress["weg"] = Build226.Progress(fraction: 0.4, position: 400, surface: "live", updated: 100)
    let mg = Build229.migration(local: local, items: items, shows: shows, existingProgress: [Build229.progressKey(video: V4): 200],
                                existingWatched: [], existingMyList: [Build229.myListKey(show: V4)])
    eq(mg.myList, [Build229.myListKey(show: S1)], "229: migratie: bestaande en onbekende lijst-sleutels overgeslagen")
    eq(mg.watched, [Build229.watchedKey(video: V1)], "229: migratie: gezien")
    eq(mg.progress.map { $0.video }, [V2], "229: migratie: nieuwste voortgang wint, onbekende video valt weg")
    check(!mg.isEmpty, "229: migratie niet leeg")
    check(Build229.migration(local: Build226.Local(), items: items, shows: shows, existingProgress: [:], existingWatched: [], existingMyList: []).isEmpty, "229: lege opslag = niets over te zetten")
    let mg2 = Build229.migration(local: local, items: items, shows: shows, existingProgress: [:],
                                 existingWatched: [Build229.watchedKey(video: V2)], existingMyList: [])
    check(!mg2.progress.contains { $0.video == V2 }, "229: voortgang van een al gezien item niet overgenomen")
    // remap laat BingrTV staan
    let remapped = CatalogRemap.set(Set(keys), CatalogMeta())
    eq(remapped.0, Set(keys), "229: remap raakt BingrTV-sleutels niet")
}

// BingrTV staat los van de aanbiedercatalogus: eigen id's komen nooit in de vingerafdruk-sleutels
check(!Build225.hashKeys.contains { Build226.isOwnID($0) }, "226: BingrTV telt niet mee in de catalogus-hash")

// build 233: dubbele downloads
eq(Build233.keepIndices(ids: ["a", "b", "a", "c", "b"], scores: [1, 1, 4, 2, 1]), [1, 2, 3], "233: per id de hoogste score blijft, volgorde behouden")
eq(Build233.keepIndices(ids: ["a", "a"], scores: [2, 2]), [0], "233: gelijke score: de eerste")
eq(Build233.keepIndices(ids: [], scores: []), [], "233: leeg")
eq(Build233.keepIndices(ids: ["x", "y"], scores: [0, 0]), [0, 1], "233: unieke id's ongemoeid")

// build 235: stream_stop met nieuwe pogingen, markering en herpogingen bij de limiet van de aanbieder
eq(Stop235.maxAttempts, 3, "235: drie pogingen")
eq([1, 2, 3].map { Stop235.delay(beforeAttempt: $0) }, [0, 2, 5], "235: wachttijden 0, 2 en 5 s")
eq(Stop235.delay(beforeAttempt: 0), 0, "235: poging 0 = geen wachttijd")
eq(Stop235.delay(beforeAttempt: 9), 0, "235: buiten het bereik = geen wachttijd")
eq(Stop235.outcome(status: 200), .done, "235: 200 = klaar")
eq(Stop235.outcome(status: 204), .done, "235: 204 = klaar")
eq(Stop235.outcome(status: nil), .retry, "235: geen antwoord = opnieuw")
eq(Stop235.outcome(status: 500), .retry, "235: 500 = opnieuw")
eq(Stop235.outcome(status: 503), .retry, "235: 503 = opnieuw")
eq(Stop235.outcome(status: 429), .retry, "235: 429 = opnieuw")
eq(Stop235.outcome(status: 408), .retry, "235: 408 = opnieuw")
eq(Stop235.outcome(status: 401), .done, "235: 401 (sessie ongeldig) = niets meer te doen")
eq(Stop235.outcome(status: 403), .done, "235: 403 (geblokkeerd) = niets meer te doen")
eq(Stop235.outcome(status: 404), .done, "235: 404 = niets meer te doen")
do {
    let m = Stop235.Marker(since: 1_000)
    eq(Stop235.Marker.decode(m.encoded()), m, "235: markering heen en terug")
    check(Stop235.Marker.decode(nil) == nil, "235: geen data = geen markering")
    check(Stop235.Marker.decode(Data("kapot".utf8)) == nil, "235: kapotte data = geen markering")
    let now = Date(timeIntervalSince1970: 1_100)
    eq(Stop235.flush(marker: nil, now: now, signedIn: true, hasLiveSession: false), .none, "235: zonder markering niets doen")
    eq(Stop235.flush(marker: m, now: now, signedIn: true, hasLiveSession: false), .send, "235: markering en niets speelt: stop sturen")
    eq(Stop235.flush(marker: m, now: now, signedIn: true, hasLiveSession: true), .none, "235: er speelt nu echt iets: niet stoppen")
    eq(Stop235.flush(marker: m, now: now, signedIn: false, hasLiveSession: false), .drop, "235: niet ingelogd: markering weg")
    let old = Date(timeIntervalSince1970: 1_000 + Stop235.markerMaxAge + 1)
    eq(Stop235.flush(marker: m, now: old, signedIn: true, hasLiveSession: false), .drop, "235: te oude markering weg")
    let edge = Date(timeIntervalSince1970: 1_000 + Stop235.markerMaxAge)
    eq(Stop235.flush(marker: m, now: edge, signedIn: true, hasLiveSession: false), .send, "235: precies op de grens telt nog")
}
check(Stop235.queueWait < 20, "235: wachten op een eerdere aanvraag is korter dan de netwerk-timeout")
eq(ProviderRetry235.delays, [5, 10, 15], "235: herpogingen na 5, 10 en 15 s")
eq(ProviderRetry235.nextDelay(retriesDone: 0), 5, "235: eerste herpoging")
eq(ProviderRetry235.nextDelay(retriesDone: 1), 10, "235: tweede herpoging")
eq(ProviderRetry235.nextDelay(retriesDone: 2), 15, "235: derde herpoging")
check(ProviderRetry235.nextDelay(retriesDone: 3) == nil, "235: daarna de foutmelding")
check(ProviderRetry235.nextDelay(retriesDone: -1) == nil, "235: negatief aantal = niets")
for st in [401, 403, 458, 509] {
    check(ProviderRetry235.isProviderLimit(status: st, atLimit: true), "235: status \(st) met volle aanbieder = limiet")
    check(!ProviderRetry235.isProviderLimit(status: st, atLimit: false), "235: status \(st) zonder volle aanbieder = geen limiet")
}
check(ProviderRetry235.isProviderLimit(status: nil, atLimit: true), "235: stream start niet en aanbieder vol = limiet")
check(!ProviderRetry235.isProviderLimit(status: nil, atLimit: false), "235: stream start niet, aanbieder niet vol = geen limiet")
check(!ProviderRetry235.isProviderLimit(status: 404, atLimit: true), "235: 404 is een ontbrekende stream, geen limiet")
check(ProviderRetry235.isProviderLimit(status: 503, atLimit: true), "235: 5xx met volle aanbieder = limiet")

// build 235: gzip-kop van een grote EPG
do {
    let plain: [UInt8] = [0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3, 0xAA, 0xBB]
    eq(Gzip235.payloadStart(plain), 10, "235: gzip zonder extra's: data vanaf byte 10")
    let named: [UInt8] = [0x1f, 0x8b, 8, 0x08, 0, 0, 0, 0, 0, 3, 0x61, 0x2e, 0x78, 0, 0xAA]
    eq(Gzip235.payloadStart(named), 14, "235: gzip met bestandsnaam: na de nul")
    let extra: [UInt8] = [0x1f, 0x8b, 8, 0x04, 0, 0, 0, 0, 0, 3, 3, 0, 1, 2, 3, 0xAA]
    eq(Gzip235.payloadStart(extra), 15, "235: gzip met extra veld (lengte 3)")
    let all: [UInt8] = [0x1f, 0x8b, 8, 0x1e, 0, 0, 0, 0, 0, 3, 1, 0, 9, 0x6e, 0, 0x63, 0, 0x11, 0x22, 0xAA]
    eq(Gzip235.payloadStart(all), 19, "235: gzip met extra, naam, commentaar en header-crc")
    check(Gzip235.payloadStart([0x50, 0x4b, 3, 4, 0, 0, 0, 0, 0, 0, 0]) == nil, "235: zip is geen gzip")
    check(Gzip235.payloadStart([0x1f, 0x8b, 8]) == nil, "235: te korte kop")
    check(Gzip235.payloadStart([0x1f, 0x8b, 7, 0, 0, 0, 0, 0, 0, 3, 0]) == nil, "235: andere methode dan deflate")
    let cut: [UInt8] = [0x1f, 0x8b, 8, 0x08, 0, 0, 0, 0, 0, 3, 0x61, 0x62]
    check(Gzip235.payloadStart(cut) == nil, "235: naam die niet in de kop past = nil")
    check(Gzip235.isGzip(plain) && !Gzip235.isGzip(Array("<?xml version=".utf8)), "235: gzip herkennen aan de magic")
}

// build 235: begrensde cache (LRU)
do {
    var c = LRU235<String, Int>(capacity: 3)
    c.set("a", 1); c.set("b", 2); c.set("c", 3)
    eq(c.count, 3, "235: LRU vol")
    c.set("d", 4)
    eq(c.count, 3, "235: LRU blijft op de capaciteit")
    check(c.peek("a") == nil, "235: LRU: oudste eruit")
    eq(c.keys, ["b", "c", "d"], "235: LRU volgorde oudste eerst")
    eq(c.get("b"), 2, "235: LRU get geeft de waarde")
    eq(c.keys, ["c", "d", "b"], "235: LRU get maakt recent")
    c.set("e", 5)
    check(c.peek("c") == nil && c.peek("b") == 2, "235: na get van b valt c eruit, niet b")
    c.set("d", 40)
    eq(c.peek("d"), 40, "235: LRU overschrijven")
    eq(c.keys.last, "d", "235: LRU overschrijven maakt recent")
    eq(c.count, 3, "235: LRU overschrijven verandert het aantal niet")
    let before = c.keys
    _ = c.peek("b")
    eq(c.keys, before, "235: LRU peek wijzigt de volgorde niet")
    c.remove("b")
    check(!c.contains("b"), "235: LRU remove")
    c.remove("bestaat-niet")
    eq(c.count, 2, "235: LRU remove van onbekende sleutel doet niets")
    c.removeAll()
    eq(c.count, 0, "235: LRU leeg")
    check(c.keys.isEmpty, "235: LRU leeg: geen sleutels")
    var one = LRU235<Int, Int>(capacity: 0)
    one.set(1, 1); one.set(2, 2)
    eq(one.count, 1, "235: capaciteit 0 wordt 1")
    check(one.peek(1) == nil && one.peek(2) == 2, "235: capaciteit 1 houdt de nieuwste")
    var big = LRU235<Int, Int>(capacity: 200)
    for i in 0..<10_000 { big.set(i, i) }
    eq(big.count, 200, "235: 10.000 inserts blijven op 200")
    check(big.peek(9_999) == 9_999 && big.peek(9_799) == nil && big.peek(9_800) == 9_800, "235: de laatste 200 blijven staan")
}
do {
    let t = Date(timeIntervalSince1970: 1_000)
    check(Cache235.isFresh(at: t, now: Date(timeIntervalSince1970: 1_899), ttl: 900), "235: net binnen de ttl")
    check(!Cache235.isFresh(at: t, now: Date(timeIntervalSince1970: 1_900), ttl: 900), "235: op de ttl is verlopen")
    check(!Cache235.isFresh(at: Date.distantPast, now: t, ttl: 900), "235: nooit gevuld = niet vers")
    check(!Cache235.isFresh(at: Date(timeIntervalSince1970: 2_000), now: t, ttl: 900), "235: tijd in de toekomst = niet vers")
}

// build 235: lettergrootte meeschalen met Dynamic Type
eq(Scale235.factor(index: 3), 1, "235: standaardtekstgrootte = factor 1")
check(Scale235.factor(index: 0) < 1, "235: extra klein is kleiner")
check(Scale235.factor(index: 5) > Scale235.factor(index: 4), "235: groter wordt groter")
eq(Scale235.factor(index: 6), 23.0 / 17.0, "235: xxxLarge")
eq(Scale235.factor(index: 9), Scale235.factor(index: 6), "235: boven de begrenzing (xxxLarge) niet groter")
eq(Scale235.factor(index: 11, cap: 11), 53.0 / 17.0, "235: met hogere cap meeschalen tot accessibility 5")
eq(Scale235.factor(index: 99, cap: 99), 53.0 / 17.0, "235: index en cap buiten het bereik worden bijgesteld")
eq(Scale235.factor(index: -4), 14.0 / 17.0, "235: negatieve index = kleinste")
eq(Scale235.size(14, index: 3), 14, "235: 14 pt blijft 14 pt op standaard")
eq(Scale235.size(14, index: 6), 19, "235: 14 pt op xxxLarge, afgerond op halve punten")
eq(Scale235.size(10, index: 4), 11, "235: 10 pt op xLarge")
check((0..<12).allSatisfy { Scale235.factor(index: $0, cap: 11) >= Scale235.factor(index: max(0, $0 - 1), cap: 11) }, "235: factor is nooit dalend")

// build 235: einde abonnement, EPG-verschuiving, favorieten bovenaan, dubbele zenders invouwen
do {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    func utc(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }
    check(Build235.Expiry.parse("0") == nil, "235: exp_date 0 = onbeperkt")
    check(Build235.Expiry.parse(nil) == nil, "235: exp_date ontbreekt")
    check(Build235.Expiry.parse("null") == nil, "235: exp_date null")
    eq(Build235.Expiry.parse("1800000000")?.timeIntervalSince1970 ?? 0, 1_800_000_000, "235: exp_date als Unix-tijd")
    let now = utc(2027, 1, 1, 12)
    let exp = utc(2027, 2, 1, 0)
    let plan = Build235.Expiry.plan(expiry: exp, now: now, source: "S", calendar: cal)
    eq(plan.map { $0.daysBefore }, [7, 1], "235: 7 en 1 dag ervoor")
    eq(plan[0].fire, utc(2027, 1, 25, 10), "235: melding 7 dagen ervoor om 10:00")
    eq(plan[1].fire, utc(2027, 1, 31, 10), "235: melding 1 dag ervoor om 10:00")
    eq(plan[0].identifier, "bingr.expiry.S.7", "235: identifier")
    eq(Build235.Expiry.plan(expiry: utc(2027, 1, 5, 0), now: now, source: "S", calendar: cal).map { $0.daysBefore }, [1], "235: over 4 dagen alleen de melding van 1 dag")
    eq(Build235.Expiry.plan(expiry: utc(2027, 1, 2, 0), now: now, source: "S", calendar: cal).count, 0, "235: over 12 uur geen meldingen")
    eq(Build235.Expiry.plan(expiry: utc(2026, 12, 1, 0), now: now, source: "S", calendar: cal).count, 0, "235: verlopen geen meldingen")
    eq(Build235.Expiry.plan(expiry: utc(2099, 1, 1, 0), now: now, source: "S", calendar: cal).count, 0, "235: ver weg = onbeperkt")
    eq(Build235.Expiry.storeKey(server: "HTTP://Host.tv:80/", username: "Abc"), "http://host.tv:80|abc", "235: sleutel server")
    eq(Build235.Expiry.storeKey(server: "host.tv", username: "abc"), "http://host.tv|abc", "235: sleutel zonder schema")

    // tvg-shift en regels
    check(Build235.Shift.parseTVG("+1") == 1.0, "235: tvg-shift +1")
    check(Build235.Shift.parseTVG("-2") == -2.0, "235: tvg-shift -2")
    check(Build235.Shift.parseTVG("1.5") == 1.5, "235: tvg-shift 1.5")
    check(Build235.Shift.parseTVG("abc") == nil, "235: tvg-shift onzin")
    check(Build235.Shift.parseTVG("99") == nil, "235: tvg-shift te groot")
    eq(Build235.Shift.tvgMinutes(1.5), 90, "235: 1,5 uur = 90 minuten")
    eq(Build235.Shift.tvgMinutes(nil), 0, "235: geen tvg-shift")
    var rules = Build235.Shift.Rules()
    eq(rules.minutes(channel: "c1", group: "G", tvgHours: nil), 0, "235: geen regels")
    eq(rules.minutes(channel: "c1", group: "G", tvgHours: 1), 60, "235: tvg-shift als terugval")
    rules.setGroup("G", minutes: 30)
    eq(rules.minutes(channel: "c1", group: "G", tvgHours: 1), 30, "235: groep gaat voor tvg-shift")
    rules.setChannel("c1", minutes: -45)
    eq(rules.minutes(channel: "c1", group: "G", tvgHours: 1), -45, "235: zender gaat voor groep")
    eq(rules.minutes(channel: "c2", group: "G", tvgHours: nil), 30, "235: andere zender volgt de groep")
    rules.setChannel("c1", minutes: 5000)
    eq(rules.channels["c1"] ?? 0, 720, "235: begrensd op 12 uur")
    rules.setChannel("c1", minutes: 0)
    check(rules.channels["c1"] == nil, "235: 0 haalt de eigen waarde weg")
    eq(Build235.Shift.key(base: "npo1.nl", minutes: 60), "npo1.nl#shift+60", "235: sleutel +60")
    eq(Build235.Shift.key(base: "npo1.nl", minutes: -30), "npo1.nl#shift-30", "235: sleutel -30")
    eq(Build235.Shift.key(base: "npo1.nl", minutes: 0), "npo1.nl", "235: sleutel 0")
    eq(Build235.Shift.baseKey("npo1.nl#shift+60"), "npo1.nl", "235: basissleutel")
    eq(Build235.Shift.baseKey("npo1.nl"), "npo1.nl", "235: basissleutel zonder verschuiving")
    eq(CatalogNorm.epg("NPO1.nl#shift+60") ?? "", "npo1.nl", "235: gids-id zonder verschuiving vergelijken")
    struct Prog { var start: Date; var end: Date; var title: String }
    let shifted = Build235.Shift.shifted([Prog(start: utc(2027, 1, 1, 20), end: utc(2027, 1, 1, 21), title: "x")],
                                         seconds: 3600, start: \.start, end: \.end)
    eq(shifted[0].start, utc(2027, 1, 1, 21), "235: begin verschoven")
    eq(shifted[0].end, utc(2027, 1, 1, 22), "235: einde verschoven")
    eq(shifted[0].title, "x", "235: titel blijft")

    // favorieten bovenaan
    eq(Build235.Arrange.favoritesFirst([1, 2, 3, 4, 5], isFavorite: { $0 % 2 == 0 }), [2, 4, 1, 3, 5], "235: favorieten vooraan, volgorde blijft")
    eq(Build235.Arrange.favoritesFirst([1, 3], isFavorite: { $0 % 2 == 0 }), [1, 3], "235: geen favorieten")
    eq(Build235.Arrange.favoritesFirst([2, 4], isFavorite: { $0 % 2 == 0 }), [2, 4], "235: alleen favorieten")

    // dubbele zenders invouwen
    eq(Build235.Arrange.quality(of: "NL: NPO 1 FHD"), 2, "235: kwaliteit FHD")
    eq(Build235.Arrange.quality(of: "NPO 1 HD"), 1, "235: kwaliteit HD")
    eq(Build235.Arrange.quality(of: "NPO 1 4K"), 3, "235: kwaliteit 4K")
    eq(Build235.Arrange.quality(of: "NPO 1"), 0, "235: kwaliteit zonder label")
    typealias F = Build235.Arrange.FoldInput
    let chans = [F(id: "1", name: "NL: NPO 1 HD", epg: "npo1.nl"), F(id: "2", name: "NPO 1 HD", epg: "NPO1.nl"),
                 F(id: "3", name: "NPO 1 4K", epg: "npo1.nl"), F(id: "4", name: "RTL 4 HD", epg: nil),
                 F(id: "5", name: "|NL| RTL 4 HD", epg: nil), F(id: "6", name: "RTL 4", epg: nil),
                 F(id: "7", name: "AB", epg: nil), F(id: "8", name: "AB", epg: nil)]
    let folded = Build235.Arrange.fold(chans, input: { $0 })
    eq(folded.kept.map { $0.id }, ["1", "3", "4", "6", "7", "8"], "235: dubbele zenders (zelfde gids-id of naam en kwaliteit) ingevouwen")
    eq(folded.alternatives["1"]?.map { $0.id } ?? [], ["2"], "235: alternatief bij de eerste (gids-id)")
    eq(folded.alternatives["4"]?.map { $0.id } ?? [], ["5"], "235: alternatief bij de eerste (naam)")
    check(folded.alternatives["3"] == nil, "235: andere kwaliteit blijft apart")
    check(folded.alternatives["7"] == nil, "235: te korte naam wordt niet ingevouwen")
    eq(Build235.Arrange.foldKey(F(id: "a", name: "X HD", epg: "e#shift+30")) ?? "", "e:e|1", "235: verschoven gids-id telt als hetzelfde")
}

print("\(checks) controles, \(failures) fout")
exit(failures == 0 ? 0 : 1)
