import Foundation
import Combine

/// Build 221 (1.1.7): Mijn lijst ↔ Trakt-kijklijst ("Beginnen met kijken" in Trakt en in BingrTrack), twee kanten op,
/// direct bij een wijziging en bij het openen van de app (docs/SYNC221.md). Alleen met Trakt gekoppeld, op het
/// hoofdprofiel. De zuivere logica staat in `ListSync221` (Build221.swift).
@MainActor
final class TraktListBridge221 {
    static let shared = TraktListBridge221()

    private var running = false
    private var again = false
    private var task: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var started = false

    private init() {}

    /// Een wijziging van Mijn lijst start de sync (3 s gebundeld).
    func start() {
        guard !started, !Screenshots.isActive else { return }
        started = true
        CloudStore.shared.$myList
            .dropFirst()
            .removeDuplicates()
            .debounce(for: .seconds(3), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.schedule(delay: 0) }
            .store(in: &cancellables)
    }

    func schedule(delay: TimeInterval) {
        guard !Screenshots.isActive else { return }
        task?.cancel()
        task = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            await self?.run()
        }
    }

    private var eligible: Bool {
        let trakt = TraktSync.shared
        return trakt.isLoggedIn && trakt.watchlistLoaded && CloudStore.shared.isMainActive
            && EntitlementsService.shared.allows(.trakt)
    }

    private var syncedKey: String { "bingr.traktListSynced.v1." + (TraktSync.shared.username ?? "") }
    private func loadSynced() -> Set<ListEntry221>? {
        guard let a = UserDefaults.standard.stringArray(forKey: syncedKey) else { return nil }
        return ListSync221.decode(a)
    }
    private func saveSynced(_ s: Set<ListEntry221>) { UserDefaults.standard.set(ListSync221.encode(s), forKey: syncedKey) }

    func run() async {
        if running { again = true; return }
        guard eligible else { return }
        running = true
        defer { running = false; if again { again = false; schedule(delay: 1) } }

        let trakt = TraktSync.shared, store = CloudStore.shared
        let wl = trakt.watchlistEntries
        let t = Set(wl.map { ListEntry221(tmdb: $0.tmdb, isShow: $0.isShow) })
        let mine = store.myList.filter { !Build229.isBingrTVKey($0) }   // build 229: BingrTV hoort niet bij Trakt

        // TMDB-id van sleutels zonder tmdb-id: catalogmeta, daarna de bibliotheek van de open server
        let meta = CrossServer.shared.meta
        var needLib = Set<String>()
        var fromMeta: [String: ListEntry221] = [:]
        for k in mine {
            guard let it = ListSync221.item(of: k), ListSync221.tmdbEntry(ofItem: it) == nil else { continue }
            if let m = meta.item(forKey: k), let tm = m.tmdb, m.kind == .movie || m.kind == .series {
                fromMeta[k] = ListEntry221(tmdb: tm, isShow: m.kind == .series)
            } else { needLib.insert(it) }
        }
        var fromLib: [String: ListEntry221] = [:]
        if !needLib.isEmpty, let lib = CrossServer.shared.playlists?.library {
            fromLib = await Task.detached(priority: .utility) { () -> [String: ListEntry221] in
                var out: [String: ListEntry221] = [:]
                for m in lib.movies where needLib.contains(m.id) { if let x = m.tmdbID { out[m.id] = ListEntry221(tmdb: x, isShow: false) } }
                for s in lib.series where needLib.contains(s.id) { if let x = s.tmdbID { out[s.id] = ListEntry221(tmdb: x, isShow: true) } }
                return out
            }.value
        }
        let lookup: (String) -> ListEntry221? = { key in
            if let e = fromMeta[key] { return e }
            return ListSync221.item(of: key).flatMap { fromLib[$0] }
        }

        var l = Set<ListEntry221>()
        var unresolved = 0
        for k in mine {
            if let e = ListSync221.entry(forKey: k, lookup: lookup) { l.insert(e) } else { unresolved += 1 }
        }

        let synced = loadSynced()
        var plan = ListSync221.plan(trakt: t, list: l, synced: synced)
        // Sleutels waarvan het TMDB-id (nog) niet bekend is (catalogus niet geladen) tellen niet mee: dan nooit iets van
        // Trakt halen op grond van "staat niet meer in Mijn lijst"
        let libLoaded = CrossServer.shared.playlists.map { !$0.library.movies.isEmpty || !$0.library.series.isEmpty } ?? false
        if unresolved > 0 && !libLoaded { plan.removeFromTrakt = [] }

        // 1. naar Mijn lijst
        if !plan.removeFromList.isEmpty {
            var gone = Set<String>()
            for e in plan.removeFromList { gone.formUnion(ListSync221.keys(in: mine, of: e, lookup: lookup)) }
            store.removeMyListKeys(gone)
        }
        if !plan.addToList.isEmpty {
            let sid = ListSync221.serverForNewKeys(existing: mine, open: CrossServer.shared.playlists?.source?.id.uuidString)
            store.addMyListKeys(plan.addToList.sorted { ($0.isShow ? 1 : 0, $0.tmdb) < ($1.isShow ? 1 : 0, $1.tmdb) }
                .map { ListSync221.key(server: sid, $0) })
        }

        // 2. naar Trakt
        var failedAdd = Set<ListEntry221>(), failedRemove = Set<ListEntry221>()
        if !plan.addToTrakt.isEmpty || !plan.removeFromTrakt.isEmpty {
            func w(_ e: ListEntry221) -> TraktSync.WatchEntry {
                wl.first { $0.tmdb == e.tmdb && $0.isShow == e.isShow } ?? TraktSync.WatchEntry(tmdb: e.tmdb, isShow: e.isShow)
            }
            let r = await trakt.applyWatchlist(add: plan.addToTrakt.map(w), remove: plan.removeFromTrakt.map(w))
            let okAdd = Set(r.added.map { ListEntry221(tmdb: $0.tmdb, isShow: $0.isShow) })
            let okRemove = Set(r.removed.map { ListEntry221(tmdb: $0.tmdb, isShow: $0.isShow) })
            failedAdd = plan.addToTrakt.subtracting(okAdd)
            failedRemove = plan.removeFromTrakt.subtracting(okRemove)
        }
        saveSynced(ListSync221.nextSynced(trakt: t, plan: plan, failedAdd: failedAdd, failedRemove: failedRemove))
    }
}
