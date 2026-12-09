import Foundation
import SwiftUI

/// BingrTV (build 226): de lijst met eigen video's van Bingr uit de Supabase-functie `bingrtv` (`list`), alleen in het
/// geheugen (geen opslag: de links verlopen na `ttl`), en de anonieme afspeelberichten (`event`).
/// Staat los van de aanbiedercatalogus (`PlaylistService`, `Build225`-vingerafdrukken): niets hiervan telt daar mee.
@MainActor
final class BingrTVStore: ObservableObject {
    static let shared = BingrTVStore()
    nonisolated static let enabledKey = "bingrtv.enabled"

    @Published private(set) var items: [Build226.Item] = []
    /// Build 228: de kaarten voor Series en Home (series en losse video's) en de zenders voor Live TV
    @Published private(set) var shows: [Build228.Show] = []
    var channels: [Build226.Item] { Build228.channels(items) }
    private(set) var fetchedAt: Date?
    private var ttl: TimeInterval = Build226.defaultTTL
    private var inflight: Task<Bool, Never>?

    private init() {}

    /// Schakelaar in de instellingen (standaard aan)
    nonisolated static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// Alleen tonen met minstens één toegevoegde server, nooit in een kinderprofiel (of streng leeftijdsfilter).
    /// Build 228: per plek: Live TV heeft minstens één zender nodig, Series en Home minstens één serie.
    func isVisible(spot: Build228.Spot = .series, enabled: Bool = BingrTVStore.enabled, store: CloudStore = .shared) -> Bool {
        Build228.isVisible(spot: spot, enabled: enabled, serverCount: store.playlists.count,
                           restrictedProfile: store.activeProfile?.strictAgeFilter ?? false,
                           channelCount: channels.count, showCount: shows.count)
    }

    func item(uuid: String) -> Build226.Item? { items.first { $0.id == uuid.lowercased() } }

    /// De kaart (serie of losse video) met dit id
    func show(id: String) -> Build228.Show? { shows.first { $0.id == id.lowercased() } }

    /// De kaart bij een uuid uit een link: serie-uuid, video-uuid van een losse video of van een aflevering
    func show(forLinkUUID uuid: String) -> Build228.Show? {
        Build228.showID(forUUID: uuid, items: items, shows: shows).flatMap { show(id: $0) }
    }

    /// De kaart waar deze video een aflevering van is
    func show(containing video: String) -> Build228.Show? {
        let v = video.lowercased()
        return shows.first { $0.episodes.contains { $0.id == v } }
    }

    /// Bij het starten van de app: lijst ophalen zonder te wachten.
    func refreshInBackground() {
        guard Self.enabled else { return }
        Task { _ = await refresh(force: true) }
    }

    /// Opnieuw ophalen als de links bijna verlopen zijn (bij het openen van Live TV of Series).
    func refreshIfStale() async {
        guard Self.enabled else { return }
        if Build226.isStale(fetchedAt: fetchedAt, ttl: ttl, now: Date()) { _ = await refresh(force: true) }
    }

    /// Lijst ophalen. Bij een fout blijft de oude lijst staan. true = nieuwe lijst binnen.
    @discardableResult
    func refresh(force: Bool = false) async -> Bool {
        if let t = inflight { return await t.value }
        if !force, !Build226.isStale(fetchedAt: fetchedAt, ttl: ttl, now: Date()) { return false }
        let t = Task { @MainActor [weak self] () -> Bool in
            defer { self?.inflight = nil }
            guard let data = await Self.post(["action": "list", "v": 2], timeout: 10),
                  let listing = Build226.parseList(data), let self else { return false }
            self.ttl = listing.ttl
            self.fetchedAt = Date()
            let newShows = Build228.shows(items: listing.items, series: listing.series)
            if listing.items != self.items { self.items = listing.items }
            if newShows != self.shows { self.shows = newShows }
            BingrTVLocal.shared.prune(valid: Build228.validKeys(items: listing.items, shows: newShows))   // alleen als de lijst echt binnen is
            return true
        }
        inflight = t
        return await t.value
    }

    /// De mp4 van een item om nu af te spelen: verse links (stale of onbekend = eerst verversen), 1080p op een licht apparaat.
    /// Valt terug op de link die het item al had.
    func playURL(for tag: Build226.Tag, fallback: URL?) async -> URL? {
        await refreshIfStale()
        if items.isEmpty { _ = await refresh(force: true) }
        guard let i = item(uuid: tag.item) else { return fallback }
        return Build226.pickVideo(i, light: PlayerSettings.lightDevice)
    }

    // MARK: netwerk

    nonisolated static func post(_ body: [String: Any], timeout: TimeInterval) async -> Data? {
        guard Secrets.accountsConfigured, let url = URL(string: Secrets.supabaseURL + "/functions/v1/bingrtv"),
              let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue(Secrets.supabaseAnonKey, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout
        guard let (d, resp) = try? await URLSession(configuration: cfg).data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return d
    }

    /// Sessiebericht (anoniem); fouten worden genegeerd.
    static func sendEvent(session: String, tag: Build226.Tag, seconds: Int) {
        guard let body = Build226.eventBody(session: session, item: tag.item, surface: tag.surface,
                                            platform: AccountService.entitlementsPlatform, device: AppDevice.identifier,
                                            seconds: seconds) else { return }
        Task.detached(priority: .utility) { _ = await post(body, timeout: 10) }
    }

    // MARK: modellen voor de schermen

    /// "Seizoen 1 · Aflevering 2" in de taal van de app
    static func episodeLabel(season: Int, episode: Int) -> String { L("Season %d · Episode %d", season, episode) }

    /// Een kaart als serie: eigen titel, beschrijving en poster; seizoenen en afleveringen met eigen titel, beschrijving,
    /// cover (16:9) en stream. Een losse video is een serie met één aflevering.
    func series(_ show: Build228.Show) -> Series {
        let id = Build226.itemID(show.id)
        let eps = show.episodes.map { v in
            Episode(id: Build228.episodeID(show: show.id, video: v.id), seriesID: id, season: v.season, number: v.episode,
                    title: v.title, streamURL: Build226.pickVideo(v, light: PlayerSettings.lightDevice), still: v.cover,
                    plot: v.description.isEmpty ? nil : v.description)
        }
        return Series(id: id, title: show.title, poster: show.seriesPoster, group: Build226.categoryName,
                      plot: show.description.isEmpty ? nil : show.description, episodes: eps)
    }

    /// Een item als afspeelbaar "kanaal" in Live TV: speelt de mp4 vanaf het begin (geen gids, geen zappen).
    func liveItem(_ i: Build226.Item) -> PlayableItem {
        var p = PlayableItem(id: Build226.itemID(i.id), title: i.title, subtitle: Build226.categoryName,
                             url: Build226.pickVideo(i, light: PlayerSettings.lightDevice), type: .movie, artwork: i.cover)
        p.bingrTV = Build226.Tag(item: i.id, surface: "live")
        Self.applyResume(&p)
        return p
    }

    /// Hervatten waar je gebleven was (lokale voortgang van dit apparaat)
    static func applyResume(_ p: inout PlayableItem) {
        guard let t = p.bingrTV, let r = BingrTVLocal.shared.resume(item: t.item) else { return }
        p.resumeAt = r.fraction
        p.resumeSeconds = r.position
    }

    /// Afspeelbaar item voor Verder kijken: zoals het gestart is (Live TV of Series; een aflevering via zijn serie)
    func playable(_ i: Build226.Item, surface: String) -> PlayableItem {
        if surface == "series", let sh = show(containing: i.id) {
            let s = series(sh)
            let eid = Build228.episodeID(show: sh.id, video: i.id)
            if let ep = s.episodes.first(where: { $0.id == eid }) { return Playables.episode(ep, of: s, imdb: nil) }
        }
        return liveItem(i)
    }

    /// De aflevering na deze (voor "Volgende aflevering" in de speler); nil = laatste of geen BingrTV-aflevering
    func nextEpisode(after it: PlayableItem) -> PlayableItem? {
        guard let tag = it.bingrTV, let sid = it.seriesID, let uuid = Build226.uuid(fromID: sid), let sh = show(id: uuid),
              let n = Build228.nextEpisode(after: tag.item, in: sh) else { return nil }
        return playable(n, surface: "series")
    }

    /// Een tegel uit Verder kijken halen: bij een serie de voortgang van alle afleveringen
    func removeContinue(_ e: Build228.ContinueEntry) {
        for id in Build228.progressIDsToRemove(e) { BingrTVLocal.shared.removeProgress(item: id) }
    }
}

/// BingrTV: voortgang, gezien en Mijn lijst, ALLEEN op dit apparaat (UserDefaults). Nooit via CloudStore, de account of sync.
@MainActor
final class BingrTVLocal: ObservableObject {
    static let shared = BingrTVLocal()
    @Published private(set) var state: Build226.Local

    private init() {
        if let d = UserDefaults.standard.data(forKey: Build226.localKey),
           let s = try? JSONDecoder().decode(Build226.Local.self, from: d) { state = s } else { state = Build226.Local() }
    }

    private func set(_ s: Build226.Local) {
        guard s != state else { return }
        state = s
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: Build226.localKey) }
    }

    func record(item: String, fraction: Double, position: Double, duration: Double, surface: String) {
        set(Build226.record(state, item: item, fraction: fraction, position: position, duration: duration,
                            surface: surface, now: Date()))
    }
    func resume(item: String) -> Build226.Progress? { Build226.resume(state, item: item) }
    func removeProgress(item: String) { set(Build226.removeProgress(state, item: item)) }
    func prune(valid: Set<String>) { set(Build226.prune(state, valid: valid)) }
    func inMyList(_ item: String) -> Bool { state.myList.contains(item) }
    func toggleMyList(_ item: String) { set(Build226.toggleList(state, item: item)) }
}
