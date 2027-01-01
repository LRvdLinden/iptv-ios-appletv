import Foundation
import Combine
import ImageIO
import UniformTypeIdentifiers
#if !os(tvOS)
import UserNotifications
import WidgetKit
#else
import TVServices
#endif

extension Notification.Name {
    static let build235ExpiryChanged = Notification.Name("nl.lrvdlinden.bingr.build235.expiry")
}

/// Build 235: instellingen per profiel (favorieten bovenaan, dubbele zenders invouwen) en de EPG-verschuivingen per profiel
/// en bron. Lokaal op dit apparaat (UserDefaults), net als de andere kijkvoorkeuren die niet via de account lopen.
@MainActor
final class Build235Store: ObservableObject {
    static let shared = Build235Store()
    /// Telt op bij elke wijziging (schermen die dit volgen tekenen opnieuw)
    @Published private(set) var revision = 0

    private let defaults = UserDefaults.standard
    private var profileKey: String { CloudStore.shared.activeProfileID?.uuidString ?? "main" }

    // MARK: c en d. zenderlijst

    var favoritesFirst: Bool { defaults.bool(forKey: "build235.favfirst." + profileKey) }
    var foldDuplicates: Bool { defaults.bool(forKey: "build235.fold." + profileKey) }

    func setFavoritesFirst(_ on: Bool) {
        defaults.set(on, forKey: "build235.favfirst." + profileKey)
        revision += 1
    }

    func setFoldDuplicates(_ on: Bool) {
        defaults.set(on, forKey: "build235.fold." + profileKey)
        revision += 1
    }

    // MARK: b. EPG-verschuiving

    private func shiftKey(_ source: UUID) -> String { "build235.shift." + profileKey + "." + source.uuidString }

    func shiftRules(source: UUID) -> Build235.Shift.Rules {
        guard let d = defaults.data(forKey: shiftKey(source)),
              let r = try? JSONDecoder().decode(Build235.Shift.Rules.self, from: d) else { return Build235.Shift.Rules() }
        return r
    }

    func setShift(source: UUID, channel: String? = nil, group: String? = nil, minutes: Int) {
        var r = shiftRules(source: source)
        if let channel { r.setChannel(channel, minutes: minutes) }
        if let group { r.setGroup(group, minutes: minutes) }
        if r.isEmpty { defaults.removeObject(forKey: shiftKey(source)) }
        else if let d = try? JSONEncoder().encode(r) { defaults.set(d, forKey: shiftKey(source)) }
        revision += 1
    }

    /// Regels van een verwijderde bron weghalen
    func pruneShifts(validSources: Set<UUID>) {
        let valid = Set(validSources.map(\.uuidString))
        for k in defaults.dictionaryRepresentation().keys where k.hasPrefix("build235.shift.") {
            guard let last = k.split(separator: ".").last, !valid.contains(String(last)) else { continue }
            defaults.removeObject(forKey: k)
        }
    }
}

/// Build 235 (a): einddatum van het abonnement per server, zoals de server die bij het inloggen meestuurt (`exp_date`).
enum Build235ExpiryStore {
    static let key = "build235.expiry.dates"

    /// Onthoudt de einddatum (0 = onbeperkt/onbekend); meldt een wijziging zodat de herinneringen opnieuw gepland worden.
    nonisolated static func note(expDate raw: String?, server: String, username: String) {
        let k = Build235.Expiry.storeKey(server: server, username: username)
        var d = (UserDefaults.standard.dictionary(forKey: key) as? [String: Double]) ?? [:]
        let v = Build235.Expiry.parse(raw)?.timeIntervalSince1970 ?? 0
        guard d[k] != v else { return }
        d[k] = v
        UserDefaults.standard.set(d, forKey: key)
        NotificationCenter.default.post(name: .build235ExpiryChanged, object: nil)
    }

    static func dates() -> [String: Double] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: Double]) ?? [:]
    }
}

#if !os(tvOS)
/// Build 235 (a): plant per Xtream-bron lokale meldingen 7 dagen en 1 dag vóór het einde. Bij elke wijziging (bron erbij of
/// weg, nieuwe einddatum, schakelaar) worden alle meldingen van dit soort eerst weggehaald en opnieuw gepland: zo verdwijnen
/// ze ook als een bron verwijderd wordt.
@MainActor
final class Build235ExpiryCenter {
    static let shared = Build235ExpiryCenter()
    static let enabledKey = "build235.expiry.on"

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    private var bag = Set<AnyCancellable>()
    private var started = false
    private var pending: Task<Void, Never>?

    func start() {
        guard !started else { return }
        started = true
        CloudStore.shared.$playlists
            .removeDuplicates { a, b in a.map { $0.id } == b.map { $0.id } && a.map { $0.name } == b.map { $0.name } && a.map { $0.username } == b.map { $0.username } }
            .sink { [weak self] list in
                Build235Store.shared.pruneShifts(validSources: Set(list.map { $0.id }))
                self?.schedule()
            }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: .build235ExpiryChanged)
            .sink { [weak self] _ in self?.schedule() }
            .store(in: &bag)
    }

    /// Schakelaar in de instellingen: bij aanzetten zo nodig om toestemming vragen
    static func setEnabled(_ on: Bool) {
        isEnabled = on
        Task { @MainActor in
            if on {
                let c = UNUserNotificationCenter.current()
                let s = await c.notificationSettings()
                if s.authorizationStatus == .notDetermined { _ = try? await c.requestAuthorization(options: [.alert, .sound]) }
            }
            shared.schedule()
        }
    }

    func schedule() {
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            await self.rebuild()
        }
    }

    private func rebuild() async {
        let center = UNUserNotificationCenter.current()
        let existing = await center.pendingNotificationRequests()
        let old = existing.map { $0.identifier }.filter { $0.hasPrefix(Build235.Expiry.idPrefix) }
        if !old.isEmpty { center.removePendingNotificationRequests(withIdentifiers: old) }
        guard Self.isEnabled else { return }
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        let dates = Build235ExpiryStore.dates()
        let now = Date()
        for p in CloudStore.shared.playlists where p.kind == .xtream {
            let k = Build235.Expiry.storeKey(server: p.serverURL, username: p.username)
            guard let t = dates[k], t > 0 else { continue }
            for r in Build235.Expiry.plan(expiry: Date(timeIntervalSince1970: t), now: now, source: p.id.uuidString) {
                let c = UNMutableNotificationContent()
                c.title = L("Subscription ends soon")
                c.body = r.daysBefore <= 1 ? L("Your IPTV subscription “%@” ends tomorrow.", p.name)
                                           : L("Your IPTV subscription “%@” ends in %d days.", p.name, r.daysBefore)
                c.sound = .default
                let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: r.fire)
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                try? await center.add(UNNotificationRequest(identifier: r.identifier, content: c, trigger: trigger))
            }
        }
    }
}
#endif

/// Build 235: "Verder kijken" openen vanuit een widget, de Top Shelf of Siri (`bingr://continue[?key=]`).
@MainActor
enum Build235Resume {
    static func run(key: String?, app: AppState, playlists: PlaylistService) async {
        let store = CloudStore.shared
        let entries = store.progress.filter { store.belongsToActive($0.value.profileID) && !Build226.isOwnID($0.key) }
        let pick: (key: String, value: ProgressEntry)?
        if let key, let e = entries[key] { pick = (key: key, value: e) }
        else { pick = entries.max { $0.value.updated < $1.value.updated }.map { (key: $0.key, value: $0.value) } }
        guard let p = pick else { return }
        // de bibliotheek kan nog laden (app net gestart): hooguit 10 s wachten
        for _ in 0..<20 where playlists.library.isEmptyLibrary { try? await Task.sleep(nanoseconds: 500_000_000) }
        let other = p.value.playlistID.flatMap { $0 == playlists.source?.id ? nil : $0 }
        _ = await ResumePlayer.play(key: p.key, title: p.value.title, restart: false, source: other, detail: nil,
                                    app: app, playlists: playlists, trakt: TraktSync.shared)
    }
}

/// Build 235: zet "Verder kijken", de favoriete zenders en de zenderlijst voor Siri klaar in de App Group (widgets, Top
/// Shelf, Siri) en laat de widgets en de Top Shelf verversen als er iets verandert.
@MainActor
final class Build235Bridge {
    static let shared = Build235Bridge()
    private var bag = Set<AnyCancellable>()
    private var started = false
    private var writeTask: Task<Void, Never>?
    private var imageTask: Task<Void, Never>?
    private weak var service: PlaylistService?
    private var lastSnapshot: Build235Shared.Snapshot?
    private var lastChannels: [Build235Shared.ChannelRef] = []

    func start(playlists: PlaylistService) {
        guard !started, !Screenshots.isActive else { return }
        started = true
        service = playlists
        let store = CloudStore.shared
        Publishers.Merge4(store.$progress.map { _ in () }.eraseToAnyPublisher(),
                          store.$favorites.map { _ in () }.eraseToAnyPublisher(),
                          store.$activeProfileID.map { _ in () }.eraseToAnyPublisher(),
                          playlists.$libraryVersion.map { _ in () }.eraseToAnyPublisher())
            .debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.write() }
            .store(in: &bag)
    }

    static var texts: [String: String] {
        ["continueTitle": L("Continue watching"), "favoritesTitle": L("Favorite channels"),
         "emptyContinue": L("Nothing to continue yet. Start watching in Bingr."),
         "emptyFavorites": L("No favorite channels yet. Add them in Bingr.")]
    }

    private func write() {
        guard let service, let dir = Build235Shared.directory, let pid = service.source?.id else { return }
        let store = CloudStore.shared
        let lib = service.library
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        struct Row { let key: String; let entry: ProgressEntry }
        var rows: [Row] = []
        for (k, e) in store.progress {
            guard store.belongsToActive(e.profileID), !Build226.isOwnID(k), e.playlistID == nil || e.playlistID == pid,
                  e.fraction >= 0.02, e.fraction < 0.95 else { continue }
            rows.append(Row(key: k, entry: e))
        }
        rows.sort { $0.entry.updated > $1.entry.updated }
        var images: [(url: URL, file: String, px: Int)] = []
        let cont: [Build235Shared.Item] = rows.prefix(Build235Shared.maxItems).map { r in
            let left = max(0, r.entry.position / max(r.entry.fraction, 0.01) - r.entry.position)
            var file: String? = nil
            if let u = r.entry.artwork {
                file = Build235Shared.imageFileName(u.absoluteString)
                images.append((u, file!, 360))
            }
            return Build235Shared.Item(id: r.key, title: r.entry.title, subtitle: L("%d min left", Int(left / 60)),
                                       progress: r.entry.fraction, image: file, link: Build235Shared.continueLink(key: r.key))
        }

        var favs: [Build235Shared.Item]
        var refs: [Build235Shared.ChannelRef]
        if lib.channels.isEmpty {
            favs = lastSnapshot?.favorites ?? []
            refs = lastChannels
        } else {
            var favChannels: [Channel] = []
            for c in lib.channels where store.isFavorite(c.sourceID ?? pid, c.id) {
                favChannels.append(c)
                if favChannels.count >= Build235Shared.maxItems { break }
            }
            favs = favChannels.map { c in
                var file: String? = nil
                if let u = c.logo {
                    file = Build235Shared.imageFileName(u.absoluteString)
                    images.append((u, file!, 160))
                }
                return Build235Shared.Item(id: c.id, title: c.name, subtitle: lib.nowPlaying(c)?.title, progress: nil,
                                           image: file, link: Build235Shared.channelLink(c.id))
            }
            // Siri: alle zenders (favorieten eerst), alleen id en naam
            let favIDs = Set(favChannels.map { $0.id })
            let others = lib.channels.filter { !favIDs.contains($0.id) }
            refs = (favChannels + others).prefix(Build235Shared.maxChannels).map { Build235Shared.ChannelRef(id: $0.id, name: $0.name) }
        }

        let snap = Build235Shared.Snapshot(continueItems: cont, favorites: favs, texts: Self.texts)
        if snap.withoutDate != lastSnapshot?.withoutDate, let data = snap.encoded() {
            lastSnapshot = snap
            try? data.write(to: dir.appendingPathComponent(Build235Shared.snapshotFile), options: .atomic)
            reloadExtensions()
        }
        if refs != lastChannels {
            lastChannels = refs
            if let data = try? JSONEncoder().encode(refs) {
                try? data.write(to: dir.appendingPathComponent(Build235Shared.channelsFile), options: .atomic)
            }
        }
        writeImages(images, dir: dir, keep: Set(snap.continueItems.compactMap { $0.image } + snap.favorites.compactMap { $0.image }))
    }

    private func reloadExtensions() {
        #if os(tvOS)
        TVTopShelfContentProvider.topShelfContentDidChange()
        #else
        WidgetCenter.shared.reloadTimelines(ofKind: Build235Shared.continueKind)
        WidgetCenter.shared.reloadTimelines(ofKind: Build235Shared.favoritesKind)
        #endif
    }

    /// Kleine afbeeldingen (alleen nieuwe) en oude opruimen
    private func writeImages(_ list: [(url: URL, file: String, px: Int)], dir: URL, keep: Set<String>) {
        imageTask?.cancel()
        imageTask = Task.detached(priority: .utility) {
            var wrote = false
            for i in list {
                if Task.isCancelled { return }
                let target = dir.appendingPathComponent(i.file)
                if FileManager.default.fileExists(atPath: target.path) { continue }
                guard let cg = await ImagePipeline.shared.load(i.url, maxPixel: i.px), let png = Build235Bridge.png(cg) else { continue }
                try? png.write(to: target, options: .atomic)
                wrote = true
            }
            // bestanden die nergens meer in staan weghalen (alleen afbeeldingen)
            if let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
                for f in files where f.hasSuffix(".png") && !keep.contains(f) {
                    try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
                }
            }
            if wrote { await MainActor.run { Build235Bridge.shared.reloadExtensions() } }
        }
    }

    nonisolated static func png(_ cg: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
