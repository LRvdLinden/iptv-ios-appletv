import Foundation
import SwiftUI

/// BingrTV (build 226): de lijst met eigen video's van Bingr uit de Supabase-functie `bingrtv` (`list`), alleen in het
/// geheugen (geen opslag: de links verlopen na `ttl`), en de anonieme afspeelberichten (`event`).
/// Staat los van de aanbiedercatalogus (`PlaylistService`, `Build225`-vingerafdrukken): niets hiervan telt daar mee.
@MainActor
final class BingrTVStore: ObservableObject {
    static let shared = BingrTVStore()
    static let enabledKey = "bingrtv.enabled"

    @Published private(set) var items: [Build226.Item] = []
    private(set) var fetchedAt: Date?
    private var ttl: TimeInterval = Build226.defaultTTL
    private var inflight: Task<Bool, Never>?

    private init() {}

    /// Schakelaar in de instellingen (standaard aan)
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// Alleen tonen met minstens één toegevoegde server, nooit in een kinderprofiel (of streng leeftijdsfilter).
    func isVisible(enabled: Bool = BingrTVStore.enabled, store: CloudStore = .shared) -> Bool {
        Build226.isVisible(enabled: enabled, serverCount: store.playlists.count,
                           restrictedProfile: store.activeProfile?.strictAgeFilter ?? false, itemCount: items.count)
    }

    func item(uuid: String) -> Build226.Item? { items.first { $0.id == uuid.lowercased() } }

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
            guard let data = await Self.post(["action": "list"], timeout: 10),
                  let listing = Build226.parseList(data), let self else { return false }
            self.ttl = listing.ttl
            self.fetchedAt = Date()
            if listing.items != self.items { self.items = listing.items }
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

    /// Een item als serie: poster = cover, één seizoen met één aflevering ("Aflevering 1") die de mp4 is.
    func series(_ i: Build226.Item) -> Series {
        let id = Build226.itemID(i.id)
        let url = Build226.pickVideo(i, light: PlayerSettings.lightDevice)
        let ep = Episode(id: id + ":1", seriesID: id, season: 1, number: 1, title: L("Episode %d", 1), streamURL: url,
                         still: i.cover, plot: i.description.isEmpty ? nil : i.description)
        return Series(id: id, title: i.title, poster: i.cover, group: Build226.categoryName,
                      plot: i.description.isEmpty ? nil : i.description, episodes: [ep])
    }

    /// Een item als afspeelbaar "kanaal" in Live TV: speelt de mp4 vanaf het begin (geen gids, geen zappen).
    func liveItem(_ i: Build226.Item) -> PlayableItem {
        var p = PlayableItem(id: Build226.itemID(i.id), title: i.title, subtitle: Build226.categoryName,
                             url: Build226.pickVideo(i, light: PlayerSettings.lightDevice), type: .movie, artwork: i.cover)
        p.bingrTV = Build226.Tag(item: i.id, surface: "live")
        return p
    }
}
