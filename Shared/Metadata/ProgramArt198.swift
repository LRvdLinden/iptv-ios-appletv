import SwiftUI
import Combine

/// Build 198: afbeelding per programma in de Nu-weergave van de Live TV-gids als de EPG zelf geen afbeelding heeft
/// (veel XMLTV-bronnen en alle Xtream-korte-EPG hebben geen `<icon>` per programma). Zoekt de titel bij TMDB
/// (search/multi), neemt de achtergrond van een film of serie met precies dezelfde titel en bewaart het resultaat
/// (gevonden 30 dagen, niet gevonden 3 dagen). Begrensd en traag: alleen programma's die in beeld zijn, een
/// wachtrij van hoogstens 12, een zoekopdracht per 1,5 seconde en hoogstens 250 per sessie. Nieuws, weer en sport
/// krijgen nooit een afbeelding. Zonder TMDB-sleutel in de app gebeurt er niets.
@MainActor
final class ProgramArt198: ObservableObject {
    static let shared = ProgramArt198()

    /// Verandert als er een nieuwe afbeelding bij is, zodat de kaart opnieuw tekent
    @Published private(set) var version = 0
    private let cache = Cache179("programart", limit: 1500)
    private var urls: [String: URL] = [:]
    private var queue: [String] = []
    private var queries: [String: Build198.ProgramQuery] = [:]
    private var runner: Task<Void, Never>?
    private var lookups = 0

    private struct Multi: Decodable {
        struct R: Decodable {
            let media_type: String?
            let title: String?, name: String?, original_title: String?, original_name: String?
            let backdrop_path: String?
            let genre_ids: [Int]?
            let popularity: Double?
            let release_date: String?, first_air_date: String?
        }
        let results: [R]?
    }

    private var enabled: Bool { !Screenshots.isActive && Secrets.isSet(Secrets.tmdbAPIKey) }

    /// De afbeelding van dit programma uit de cache, of nil (nog niet gezocht, niets gevonden of niet van toepassing)
    func url(for program: EPGProgram?) -> URL? {
        guard enabled, let program, let q = Build198.programQuery(program.title) else { return nil }
        if let u = urls[q.key] { return u }
        guard let hit = cache.get(q.key), let d = hit.data,
              Build198.cacheFresh(at: hit.at, found: true, now: Date().timeIntervalSince1970),
              let s = String(data: d, encoding: .utf8), let u = URL(string: s) else { return nil }
        urls[q.key] = u
        return u
    }

    /// Vraagt een afbeelding aan voor een programma dat in beeld is
    func want(_ program: EPGProgram?) {
        guard enabled, let program, Build197.programImageURL(program.image) == nil,
              let q = Build198.programQuery(program.title) else { return }
        if urls[q.key] != nil { return }
        if let hit = cache.get(q.key), Build198.cacheFresh(at: hit.at, found: hit.data != nil, now: Date().timeIntervalSince1970) { return }
        queries[q.key] = q
        queue = Build198.enqueue(queue, q.key)
        queries = queries.filter { queue.contains($0.key) }
        start()
    }

    /// Het programma is niet meer in beeld: niet meer opzoeken
    func drop(_ program: EPGProgram?) {
        guard let program, let q = Build198.programQuery(program.title) else { return }
        queue.removeAll { $0 == q.key }
        queries[q.key] = nil
    }

    private func start() {
        guard runner == nil else { return }
        runner = Task { [weak self] in
            while let self, !Task.isCancelled {
                guard let key = self.queue.popLast(), let q = self.queries.removeValue(forKey: key),
                      self.lookups < Build198.maxLookupsPerSession else { break }
                self.lookups += 1
                await self.lookup(q)
                try? await Task.sleep(nanoseconds: UInt64(Build198.spacing * 1_000_000_000))
            }
            self?.runner = nil
            if let self, !self.queue.isEmpty, self.lookups < Build198.maxLookupsPerSession { self.start() }
        }
    }

    private func lookup(_ q: Build198.ProgramQuery) async {
        var query = ["query": q.title, "include_adult": "false", "language": TMDB.language, "page": "1"]
        if let y = q.year { query["year"] = String(y) }
        guard let r: Multi = await TMDB.get("/search/multi", query) else { return }   // netwerkfout: niet als "niet gevonden" bewaren
        let list = (r.results ?? []).map { i in
            Build198.Candidate(
                mediaType: i.media_type ?? "",
                titles: [i.title, i.name, i.original_title, i.original_name].compactMap { $0 }.filter { !$0.isEmpty },
                backdrop: i.backdrop_path, genres: i.genre_ids ?? [], popularity: i.popularity ?? 0,
                year: (i.release_date ?? i.first_air_date).flatMap { Int($0.prefix(4)) })
        }
        guard !Task.isCancelled else { return }
        if let path = Build198.pickBackdrop(q, list), let u = TMDB.img(path, "w780") {
            urls[q.key] = u
            cache.set(q.key, Data(u.absoluteString.utf8))
            version += 1
        } else {
            cache.set(q.key, nil)
        }
    }
}
