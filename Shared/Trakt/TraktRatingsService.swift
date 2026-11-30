import Foundation

/// Build 206: beoordelingen van Trakt voor de detailschermen (film, serie, seizoen, aflevering). Publiek: geen Trakt-account
/// of -token nodig en niet afhankelijk van een Lifetime-abonnement. Cache 12 uur (1 uur als er niets is), 429/`Retry-After`
/// wordt gerespecteerd en er gaan hooguit 450 aanvragen per 5 minuten naar Trakt. Een fout laat de pagina gewoon zonder
/// Trakt-beoordeling; lokale kijkstatus en afspelen worden hier nooit geraakt.
actor TraktRatingsService {
    static let shared = TraktRatingsService()

    private struct Entry: Codable { var info: TraktRatingInfo?; var at: Double }
    private var cache: [String: Entry] = [:]
    private var loaded = false
    private var history: [Double] = []
    private var blockedUntil: Double = 0
    private var inflight: [String: Task<TraktRatingInfo?, Never>] = [:]
    private static let storeKey = "trakt.ratings206"

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let d = UserDefaults.standard.data(forKey: Self.storeKey), let c = try? JSONDecoder().decode([String: Entry].self, from: d) { cache = c }
    }
    private func save() {
        if cache.count > 300 {   // oudste eruit
            for k in cache.sorted(by: { $0.value.at < $1.value.at }).prefix(cache.count - 250).map(\.key) { cache[k] = nil }
        }
        if let d = try? JSONEncoder().encode(cache) { UserDefaults.standard.set(d, forKey: Self.storeKey) }
    }

    /// `id` = IMDb-id of Trakt-slug. nil = geen gegevens (of nu niet op te halen).
    func ratings(kind: TraktRatings206.Kind, id: String?) async -> TraktRatingInfo? {
        guard Secrets.traktReady, let id = id?.trimmingCharacters(in: .whitespaces), !id.isEmpty else { return nil }
        load()
        let key = TraktRatings206.cacheKey(kind: kind, id: id)
        let now = Date().timeIntervalSince1970
        if let e = cache[key], TraktRatings206.cacheValid(fetchedAt: e.at, found: e.info != nil, now: now) { return e.info }
        if let t = inflight[key] { return await t.value }
        guard now >= blockedUntil, TraktRatings206.allowRequest(history: history, now: now) else { return cache[key]?.info }
        let task = Task { await self.fetch(kind: kind, id: id, key: key) }
        inflight[key] = task
        let r = await task.value
        inflight[key] = nil
        return r
    }

    private func fetch(kind: TraktRatings206.Kind, id: String, key: String) async -> TraktRatingInfo? {
        let now = Date().timeIntervalSince1970
        history = TraktRatings206.prune(history, now: now) + [now]
        do {
            let d = try await TraktClient.shared.getRaw(TraktRatings206.path(kind: kind, id: id), query: ["extended": "all"], auth: false)
            let info = TraktRatings206.parse(d)
            cache[key] = Entry(info: info, at: now); save()
            return info
        } catch TraktError.rateLimited(let after) {
            blockedUntil = now + max(after ?? 60, 5)
            return cache[key]?.info
        } catch HTTPError.status(let code, _) where code == 404 {
            cache[key] = Entry(info: nil, at: now); save()   // onbekend bij Trakt: een uur niet opnieuw vragen
            return nil
        } catch {
            return cache[key]?.info   // netwerkfout of 5xx: niets bewaren, later opnieuw
        }
    }
}
