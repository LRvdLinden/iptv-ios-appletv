import Foundation
import Network
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Tegelijk kijken (build 51, docs/ACCOUNT.md): de stream van dit apparaat bij de Bingr-account aanmelden
/// (`stream_start`), elke 30 s `stream_ping` (ook bij pauze) en afmelden (`stream_stop`) bij sluiten of als de app
/// naar de achtergrond gaat — behalve bij beeld-in-beeld, AirPlay of Chromecast.
///
/// Eén stream per apparaat: zappen, de volgende aflevering en Multiview roepen gewoon opnieuw `start` aan;
/// de server vervangt dan de lopende stream. Netwerkfouten blokkeren het afspelen nooit.
///
/// Build 235 (stream bleef te lang bezet): `stream_stop` wordt tot 3 keer opnieuw geprobeerd (0, 2 en 5 s), wacht niet
/// meer onbeperkt op een hangende ping of start, en er staat een markering "stream staat nog open" in UserDefaults
/// (aangemeld bij `start`, gewist zodra de stop is bevestigd). Is de stop mislukt (geen verbinding, app beëindigd), dan
/// stuurt `flushPendingStop()` hem bij de volgende app-start, voorgrond of netwerkherstel alsnog. Logica: `Stop235`.
@MainActor
final class StreamSession {
    static let shared = StreamSession()

    struct Info: Equatable {
        let title: String
        let kind: String
        let contentID: String
        /// Build 68 (statistieken): bij een aflevering de serie waar hij bij hoort
        var seriesID: String? = nil
        var seriesTitle: String? = nil
    }

    /// build 167: `activation` = 403 `activation_required`; de stream is niet aangemeld en de app toont Activeer Lifetime
    enum Result { case ok, limit(AccountService.StreamLimit), activation }

    /// Wat er nu op dit apparaat speelt (nil = niets).
    private(set) var current: Info?
    /// Op de achtergrond afgemeld; bij terugkeer naar de voorgrond opnieuw aanmelden.
    private var suspended = false
    /// Build 171: afgemeld door "Kijk je nog?" zonder antwoord; pas weer aanmelden met `idleResume` (niet bij de voorgrond)
    private(set) var idlePaused = false
    /// Build 171: wordt aangeroepen als een andere speler (owner) de stream overneemt (radio stopt dan)
    var onReplaced: (@MainActor () -> Void)?
    private var generation = 0
    /// Wie de stream heeft aangemeld (speler of Multiview): een late stop van een vorige speler telt niet.
    private var owner: ObjectIdentifier?
    /// Build 235: zwakke verwijzing naar die owner. Is de speler weg zonder dat hij afmeldde (scherm zonder onDisappear
    /// weggehaald, vervangen), dan meldt de eerstvolgende ping de stream alsnog af in plaats van hem tot je eigen limiet
    /// te laten meetellen.
    private weak var ownerObject: AnyObject?
    private var pingTask: Task<Void, Never>?
    /// Aanvragen op volgorde (een stop mag een nieuwe start niet inhalen).
    private var queue: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    /// Build 235: netwerkherstel → een mislukte stop alsnog versturen
    private let pathMonitor = NWPathMonitor()
    /// Build 235: er loopt een reeks stop-pogingen (flush start er dan geen tweede)
    private var stopRunning = false
    private static let markerKey = "bingr.streamOpen235"

    /// Gezet door het spelerscherm: `true` = op de achtergrond doorlopen (beeld-in-beeld, AirPlay, Chromecast).
    var keepAliveInBackground: (@MainActor () -> Bool)?
    /// Actuele titel voor de ping (bij live verandert het programma).
    var titleProvider: (@MainActor () -> String?)?
    /// Limiet bereikt bij een herstart (na `stopped` of terug uit de achtergrond): de speler stopt en toont het scherm.
    var onLimit: (@MainActor (AccountService.StreamLimit) -> Void)?
    /// Naar de achtergrond zonder beeld-in-beeld/AirPlay/Chromecast: de speler (of Multiview) stopt het beeld echt,
    /// zodat ook de verbinding met de IPTV-provider vrijkomt (anders speelt VLC het geluid door en telt de provider
    /// de verbinding nog, terwijl Bingr hem al afgemeld heeft). `onForeground` start op dezelfde plek opnieuw.
    var onBackground: (@MainActor () -> Void)?
    var onForeground: (@MainActor () -> Void)?

    private init() {
        #if canImport(UIKit)
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { StreamSession.shared.enteredBackground() }
        })
        observers.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                StreamSession.shared.enteredForeground()
                StreamSession.shared.flushPendingStop()   // build 235
            }
        })
        observers.append(nc.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { StreamSession.shared.terminating() }
        })
        #elseif canImport(AppKit)
        // Mac: de app afsluiten (Cmd-Q) = afmelden, anders telt de stream nog tot de TTL (90 s) mee
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                                                queue: .main) { _ in
            MainActor.assumeIsolated { StreamSession.shared.terminating() }
        })
        #endif
        // build 235: zodra er weer verbinding is, een eerder mislukte stop alsnog versturen
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in self?.flushPendingStop() }
        }
        pathMonitor.start(queue: DispatchQueue(label: "bingr.stream.path"))
    }

    // MARK: titel en soort

    /// Titel zoals het contract hem wil: bij live "Zender · Programma", bij een aflevering "Serie · S1:E2 · Titel".
    static func info(for item: PlayableItem) -> Info {
        let kind: String
        var title = item.title
        switch item.type {
        case .live:
            kind = "live"
            if let s = item.subtitle, !s.isEmpty { title += " · " + s }
        case .movie:
            // terugkijken uit de gids (id "<zender>-cu-<start>"): titel "Zender · Programma", telt bij de zender
            if let r = item.id.range(of: "-cu-") {
                let channelID = String(item.id[..<r.lowerBound])
                if let s = item.subtitle, !s.isEmpty { title = s + " · " + title }
                return Info(title: String(title.prefix(200)), kind: "catchup", contentID: item.channelID ?? channelID)
            }
            kind = "movie"
        case .episode, .series:
            kind = "episode"
            if let s = item.subtitle, !s.isEmpty { title += " · " + s }
            return Info(title: String(title.prefix(200)), kind: kind, contentID: item.id,
                        seriesID: item.seriesID, seriesTitle: item.title)
        }
        return Info(title: String(title.prefix(200)), kind: kind, contentID: item.channelID ?? item.id)
    }

    // MARK: aanmelden en afmelden

    /// Aanmelden. Bij `.limit` is de stream niet aangemeld en moet de speler stoppen.
    func start(_ info: Info, owner: AnyObject) async -> Result {
        // build 235: staat er nog een eigen stop open (mislukt, of de vorige stream is afgemeld zonder bevestiging)? Dan
        // die eerst vrijmaken, in dezelfde wachtrij vóór de nieuwe start, zodat de oude stream niet meetelt voor de limiet.
        let pendingStop = (current == nil || suspended) && Self.loadMarker() != nil
        // build 171: een andere speler (video na radio) neemt over: de vorige stopt
        // (eerst de nieuwe owner zetten: een stop van de vorige telt dan niet meer)
        let replaced = self.owner != ObjectIdentifier(owner) ? onReplaced : nil
        if replaced != nil { onReplaced = nil }
        self.owner = ObjectIdentifier(owner)
        self.ownerObject = owner
        replaced?()
        idlePaused = false
        generation += 1
        let gen = generation
        current = info
        suspended = false
        Self.saveMarker()   // build 235: staat open tot een stop is bevestigd
        startPinging()
        let (r, freed) = await send { () -> (AccountService.StreamStartResult, Bool) in
            var stopOK = true
            if pendingStop { stopOK = await AccountService.shared.streamStop() }
            let res = await AccountService.shared.streamStart(profileID: Self.profileID, profileName: Self.profileName,
                                                              title: info.title, kind: info.kind,
                                                              contentID: info.contentID, seriesID: info.seriesID,
                                                              seriesTitle: info.seriesTitle)
            return (res, stopOK)
        }
        // intussen gezapt of gesloten: dit antwoord telt niet meer
        guard gen == generation else { return .ok }
        if case .limit(let l) = r {
            current = nil
            pingTask?.cancel(); pingTask = nil
            if freed { Self.clearMarker() }   // niet aangemeld bij de server
            return .limit(l)
        }
        if case .activation = r {
            current = nil
            pingTask?.cancel(); pingTask = nil
            if freed { Self.clearMarker() }
            return .activation
        }
        return .ok
    }

    func start(item: PlayableItem, owner: AnyObject) async -> Result { await start(Self.info(for: item), owner: owner) }

    /// Is deze speler (of Multiview) degene die nu aangemeld is?
    func isOwner(_ o: AnyObject) -> Bool { owner == ObjectIdentifier(o) }

    /// Afmelden (sluiten, stoppen), alleen als `owner` de stream heeft aangemeld.
    func stop(owner o: AnyObject) {
        guard owner == ObjectIdentifier(o) else { return }
        owner = nil
        idlePaused = false
        onReplaced = nil
        ownerObject = nil
        guard current != nil || suspended else { return }
        generation += 1
        current = nil
        let wasSuspended = suspended
        suspended = false
        pingTask?.cancel(); pingTask = nil
        keepAliveInBackground = nil
        titleProvider = nil
        onLimit = nil
        onBackground = nil
        onForeground = nil
        // build 235: ook als er al eerder (achtergrond, "Kijk je nog?") is afgemeld, maar dat niet bevestigd is
        if !wasSuspended || Self.loadMarker() != nil { stopWithRetries(gen: generation) }
    }

    // MARK: build 235: afmelden met nieuwe pogingen

    /// `stream_stop` met nieuwe pogingen, ook als de app net naar de achtergrond gaat (iOS/tvOS: om extra tijd vragen).
    private func stopWithRetries(gen: Int) {
        #if canImport(UIKit)
        let bg = BackgroundTime()
        bg.id = UIApplication.shared.beginBackgroundTask(withName: "bingr.stream_stop") {
            MainActor.assumeIsolated { bg.end() }
        }
        Task { @MainActor in
            await self.runStop(gen: gen)
            bg.end()
        }
        #else
        Task { @MainActor in await self.runStop(gen: gen) }
        #endif
    }

    /// Tot `Stop235.maxAttempts` pogingen met oplopende wachttijd. Is er intussen een nieuwe stream aangemeld
    /// (`generation` veranderd), dan stopt dit: de nieuwe `stream_start` vervangt de oude stream bij de server.
    /// Mislukt alles, dan blijft de markering staan voor `flushPendingStop()`.
    private func runStop(gen: Int) async {
        stopRunning = true
        defer { stopRunning = false }
        for attempt in 1...Stop235.maxAttempts {
            let wait = Stop235.delay(beforeAttempt: attempt)
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard gen == generation else { return }
            if await sendStopRequest(gen: gen) {
                if gen == generation { Self.clearMarker() }
                return
            }
        }
    }

    /// Eén `stream_stop`-aanvraag. Wacht hooguit `Stop235.queueWait` s op eerdere aanvragen (een hangende ping of start
    /// mag de stop niet tot 40 s ophouden) en zet zichzelf daarna in de wachtrij, zodat een latere start hem niet inhaalt.
    private func sendStopRequest(gen: Int) async -> Bool {
        if let previous = queue {
            let once = Once235()
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                once.arm(c)
                Task { @MainActor in await previous.value; once.fire() }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(Stop235.queueWait * 1_000_000_000))
                    once.fire()
                }
            }
        }
        // tijdens het wachten is er een nieuwe stream aangemeld: niet stoppen (dit telt als gedaan)
        guard gen == generation else { return true }
        let stop = Task { @MainActor in await AccountService.shared.streamStop() }
        let prev = queue
        queue = Task { @MainActor in
            await prev?.value
            _ = await stop.value
        }
        return await stop.value
    }

    /// Een stop die eerder mislukte (geen verbinding, app beëindigd of gedood) alsnog versturen. Aangeroepen bij de
    /// start van de app, terug op de voorgrond en bij netwerkherstel. Een stream die nu echt speelt blijft ongemoeid.
    func flushPendingStop() {
        guard !stopRunning else { return }
        let live = current != nil && !suspended && !idlePaused
        switch Stop235.flush(marker: Self.loadMarker(), now: Date(), signedIn: AccountService.shared.isSignedIn,
                             hasLiveSession: live) {
        case .none: return
        case .drop: Self.clearMarker()
        case .send: stopWithRetries(gen: generation)
        }
    }

    private static func saveMarker() {
        UserDefaults.standard.set(Stop235.Marker(since: Date().timeIntervalSince1970).encoded(), forKey: markerKey)
    }
    private static func loadMarker() -> Stop235.Marker? {
        Stop235.Marker.decode(UserDefaults.standard.data(forKey: markerKey))
    }
    private static func clearMarker() { UserDefaults.standard.removeObject(forKey: markerKey) }

    private func startPinging() {
        pingTask?.cancel()
        pingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard !Task.isCancelled, let self else { return }
                await self.ping()
            }
        }
    }

    private func ping() async {
        guard let info = current, !suspended else { return }
        if owner != nil && ownerObject == nil {
            // build 235: de speler is verdwenen zonder af te melden: nu afmelden
            owner = nil
            generation += 1
            current = nil
            pingTask?.cancel(); pingTask = nil
            keepAliveInBackground = nil; titleProvider = nil; onLimit = nil; onBackground = nil; onForeground = nil
            stopWithRetries(gen: generation)
            return
        }
        let gen = generation
        let title = titleProvider?() ?? info.title
        let alive = await send { await AccountService.shared.streamPing(title: title) }
        guard !alive, gen == generation, let cur = current else { return }
        // telt niet meer (bijv. te lange pauze of verwijderd op een ander apparaat): opnieuw aanmelden
        let r = await AccountService.shared.streamStart(profileID: Self.profileID, profileName: Self.profileName,
                                                        title: titleProvider?() ?? cur.title, kind: cur.kind,
                                                        contentID: cur.contentID, seriesID: cur.seriesID,
                                                        seriesTitle: cur.seriesTitle)
        guard gen == generation else { return }
        if case .activation = r { current = nil; pingTask?.cancel(); pingTask = nil; return }
        guard case .limit(let l) = r else { return }
        reportLimit(l)
    }

    private func reportLimit(_ l: AccountService.StreamLimit) {
        let handler = onLimit
        current = nil
        pingTask?.cancel(); pingTask = nil
        handler?(l)
    }

    // MARK: achtergrond

    private func enteredBackground() {
        guard current != nil, !suspended else { return }
        if keepAliveInBackground?() == true { return }
        suspended = true
        generation += 1
        pingTask?.cancel(); pingTask = nil
        // eerst het beeld (en de providerverbinding) echt stoppen, dan afmelden (met nieuwe pogingen, build 235)
        onBackground?()
        // de app wordt kort na het naar de achtergrond gaan bevroren: `stopWithRetries` vraagt om tijd (iOS/tvOS)
        stopWithRetries(gen: generation)
    }

    /// App wordt afgesloten: meteen (zonder wachtrij of tokenvernieuwing) afmelden, kort blokkerend.
    private func terminating() {
        guard current != nil, !suspended else { return }
        generation += 1
        current = nil
        pingTask?.cancel(); pingTask = nil
        // build 235: lukt dit niet (geen geldig token, geen verbinding), dan blijft de markering staan en gaat de stop
        // bij de volgende start van de app alsnog uit
        if AccountService.shared.streamStopNow(wait: 1.5) { Self.clearMarker() }
    }

    // MARK: build 171: "Kijk je nog?"

    /// Geen antwoord op "Kijk je nog?": net als naar de achtergrond het beeld echt stoppen (ook de verbinding met de
    /// aanbieder) en `stream_stop`. Verder pas met `idleResume`, ook als de app intussen op de achtergrond was.
    func idleSuspend(owner o: AnyObject) {
        guard owner == ObjectIdentifier(o), current != nil, !idlePaused else { return }
        idlePaused = true
        guard !suspended else { return }   // al afgemeld (achtergrond)
        suspended = true
        generation += 1
        pingTask?.cancel(); pingTask = nil
        onBackground?()
        stopWithRetries(gen: generation)
    }

    /// "Gepauzeerd" → Afspelen: op dezelfde plek verder (live: weer live) en opnieuw `stream_start`.
    func idleResume(owner o: AnyObject) {
        guard owner == ObjectIdentifier(o), idlePaused else { return }
        idlePaused = false
        enteredForeground()
    }

    private func enteredForeground() {
        guard suspended, !idlePaused, let info = current else { return }
        suspended = false
        generation += 1
        let gen = generation
        startPinging()
        onForeground?()
        Task { @MainActor in
            let r = await self.send { await AccountService.shared.streamStart(profileID: Self.profileID, profileName: Self.profileName,
                                                                               title: self.titleProvider?() ?? info.title,
                                                                               kind: info.kind, contentID: info.contentID,
                                                                               seriesID: info.seriesID, seriesTitle: info.seriesTitle) }
            guard gen == self.generation else { return }
            if case .activation = r { self.current = nil; self.pingTask?.cancel(); self.pingTask = nil; return }
            guard case .limit(let l) = r else { return }
            self.reportLimit(l)
        }
    }

    // MARK: hulp

    private static var profileID: String? { CloudStore.shared.activeProfile?.id.uuidString }
    private static var profileName: String? { CloudStore.shared.activeProfile?.name }

    /// Voert aanvragen na elkaar uit, in de volgorde waarin ze gedaan zijn.
    private func send<T>(_ work: @escaping @MainActor () async -> T) async -> T {
        let previous = queue
        let task = Task { @MainActor () -> T in
            await previous?.value
            return await work()
        }
        queue = Task { @MainActor in _ = await task.value }
        return await task.value
    }
}

#if canImport(UIKit)
/// Extra tijd op de achtergrond voor één aanvraag (stream_stop); eindigt hooguit één keer.
@MainActor
private final class BackgroundTime {
    var id = UIBackgroundTaskIdentifier.invalid
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif
