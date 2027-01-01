import SwiftUI
import Combine

@main
struct BingrApp: App {
    @StateObject private var app = AppState()
    @StateObject private var localizer = Localizer.shared
    // Gedeelde objecten die alleen worden doorgegeven: niet als @StateObject, anders rekent de hele app-scene
    // opnieuw bij elke wijziging (bijv. elke nieuwe IMDb-score of sync-ronde). De schermen volgen ze zelf.
    // build 141: start-rooktest in CI (alleen Debug, launch-argument `-BingrSmoke YES`): eerst de testgegevens, dan pas
    // CloudStore (die leest ze bij het aanmaken)
    private let store: CloudStore = {
        // build 158: grote sleutels uit UserDefaults naar bestanden, vóór er iets geschreven wordt (tvOS: max. 1 MB samen)
        BigDefaults.shared.migrate()
        StartDiagnostics.shared.start()   // build 143: startdiagnose (mijlpalen, vangnet), zo vroeg mogelijk
        // build 144: de geheimen staan in een eigen bestand (geen sleutelhanger meer); alvast inlezen. Build 147: geen
        // mijlpaal "sleutelhanger" meer (dat klopte niet: het is het lezen van één klein bestand)
        #if os(tvOS)
        DispatchQueue.global(qos: .userInitiated).async { _ = Keychain.warmUp() }
        #else
        Keychain.warmUp()
        #endif
        SmokeTest.seedIfNeeded()
        let s = CloudStore.shared
        StartDiagnostics.shared.mark("opslag")
        return s
    }()
    private let trakt = TraktSync.shared
    private let meta = MetadataService.shared
    private let subs = OpenSubtitles.shared
    private let parental = ParentalControl.shared
    private let reminders = ReminderCenter.shared
    private let account = AccountService.shared
    @Environment(\.scenePhase) private var phase
    /// Accentkleur van het actieve profiel (build 54): wisselen (ook door een ander profiel te kiezen) → alles opnieuw tekenen
    @AppStorage(AccentChoice.key) private var accent = AccentChoice.current.rawValue
    /// De accentkleur waarmee nu getekend is; een wijziging (ook via de account) pas toepassen als er niets speelt
    @State private var shownAccent = AccentChoice.current.rawValue
    /// Build 88: accentkleuren alleen met Lifetime (Gratis tekent met de standaardkleur)
    @AppStorage(EntitlementsService.themesKey) private var themesAllowed = true
    #if os(iOS)
    /// Downloads op de achtergrond (build 52): het systeem maakt de app wakker als ze klaar zijn
    @UIApplicationDelegateAdaptor(BingrAppDelegate.self) private var appDelegate
    #elseif os(macOS)
    /// Pushmeldingen op de Mac (APNs-devicetoken via AppKit)
    @NSApplicationDelegateAdaptor(BingrMacAppDelegate.self) private var appDelegate
    #endif

    init() {
        // grotere beeldcache: posters (ook in de intro) laden direct
        URLCache.shared = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 400 * 1024 * 1024)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .onAppear {
                    StartDiagnostics.shared.mark("eerste frame")   // build 143
                    // build 144: eenmalig uit de oude sleutelhanger en iCloud KV overzetten, op de achtergrond, ná het
                    // eerste beeld; fouten worden stil opgevangen
                    Keychain.migrateIfNeeded()
                    CloudStore.importFromICloudOnce()
                }
                .id(localizer.language + "|" + shownAccent)     // taal of accentkleur wisselen → alles opnieuw opbouwen
                .environmentObject(app)
                .environmentObject(app.playlists)
                .environmentObject(store)
                .environmentObject(trakt)
                .environmentObject(meta)
                .environmentObject(subs)
                .environmentObject(localizer)
                .environmentObject(parental)
                .environmentObject(reminders)
                .environmentObject(account)
                .environment(\.locale, localizer.locale)
                .environment(\.layoutDirection, localizer.isRTL ? .rightToLeft : .leftToRight)
                .preferredColorScheme(.dark)
                .tint(Theme.red)
                // build 120: links uit e-mails van Bingr (universele link https://bingr.online/titel/… en bingr://title)
                .onOpenURL { PushService.shared.openLink($0) }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL { PushService.shared.openLink(url) }
                }
                .onAppear {
                    reminders.start()
                    StreamSession.shared.flushPendingStop()   // build 235: een eerder mislukte stream_stop alsnog versturen
                    BingrTVStore.shared.refreshInBackground()   // build 226: BingrTV-lijst bij elke start verversen
                    #if os(iOS)
                    ExternalDisplay.shared.start()   // extern scherm: video daar, bediening hier
                    DownloadManager.shared.start()   // downloads hervatten (build 52)
                    #endif
                    // gekozen app-icoon na een update gelijktrekken; Mac: in het Dock (build 52/54)
                    AppIconChoice.reconcile()
                    #if os(macOS)
                    if Screenshots.isActive {
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 800_000_000)
                            ScreenshotDemo.sizeMacWindow()
                        }
                    }
                    #endif
                }
                .onChange(of: accent) { _, _ in
                    if app.playing == nil && !app.showMultiview { shownAccent = AccentChoice.current.rawValue }
                }
                .onChange(of: themesAllowed) { _, _ in
                    if app.playing == nil && !app.showMultiview { shownAccent = AccentChoice.current.rawValue }
                }
                .onChange(of: app.playing) { _, p in
                    if p == nil && shownAccent != AccentChoice.current.rawValue { shownAccent = AccentChoice.current.rawValue }
                }
                #if os(macOS)
                .frame(minWidth: 900, minHeight: 600)
                // build 120: een link (bingr://, https://bingr.online/titel/…) in het open venster, geen nieuw venster
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 1280, height: 820)
        #endif
        .onChange(of: phase) { _, p in
            // App Store-screenshots: geen sync, geen verversen, geen account
            if p == .active && !Screenshots.isActive {
                // build 143: sleutelhanger op de achtergrond opnieuw lezen (wijzigingen van andere apparaten)
                Keychain.revalidate()
                Secrets.reload()
                store.load(mergeProgress: true)
                // build 97: Trakt en de account-sync hooguit eens per minuut (op de Mac wordt de app bij elke
                // wissel tussen apps weer actief)
                // build 154: bij terugkeer naar de voorgrond ook de Trakt-wachtrij opnieuw proberen
                if app.traktRefreshDue() { Task { await trakt.appBecameActive() } }
                // build 179: wel vanzelf verversen als de termijn verstreken is (op de achtergrond, niet tijdens afspelen)
                AutoRefresh179.shared.check()
                // build 145: bij terugkeer naar de app niets ophalen en niet opnieuw vragen (één keer per keer openen)
                // gekoppelde apparaten: heartbeat (of registreren) bij terugkeer naar de voorgrond
                if app.accountRefreshDue() {
                    Task {
                        await account.checkDevice()
                        await ProfileSync.shared.syncNow()
                        await SourceSync.shared.syncNow()
                        await StateSync.shared.syncNow()
                        // app-sleutels: alleen opnieuw als het nog niet gelukt is (bijv. offline gestart)
                        await account.fetchConfig(force: false)
                        // abonnement (build 88): bij terugkeer naar de voorgrond; build 97: niet als de heartbeat
                        // hierboven het abonnement net al meestuurde
                        await EntitlementsService.shared.refreshUnlessRecent(60)
                    }
                }
                // pushmeldingen: toestemming kan in de systeeminstellingen gewijzigd zijn; token/taal/build bijwerken
                PushService.shared.appBecameActive()
            }
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    enum Stage { case splash, auth, picker, main }
    @Published var stage: Stage = .splash
    @Published var playing: PlayableItem?
    @Published var liveZapList: [Channel] = []
    @Published var showMultiview = false
    @Published var multiviewStart: [Channel] = []
    /// Na wisselen van afspeellijst (globaal zoeken): dit item openen
    @Published var pendingItemID: String?
    /// Build 120: titel uit een link (e-mail van Bingr): `MainTabView` zoekt hem zodra de bibliotheek geladen is
    @Published var pendingTitleLink: TitleLink?
    /// Build 227: BingrTV-serie uit een link (uuid); `MainTabView` opent de detailpagina of gaat stil naar Home
    @Published var pendingBingrTV: String?
    /// Build 52 "Start bij laatste zender": na het kiezen van een profiel de laatste zender openen zodra de lijst er is
    @Published var resumeLastChannelPending = false
    /// Gekozen tabblad (blijft staan als de interface opnieuw wordt opgebouwd, bijv. na een andere accentkleur)
    @Published var selectedTab: Int?
    /// Profielmenu (build 72): Mijn Bingr openen, eventueel meteen op een pagina (Instellingen, Account…)
    @Published var myBingrRequest: MyBingrRequest?
    /// Build 140: op iPhone, iPad en Mac is Mijn Bingr geen tabblad meer (daar staat nu Categorieën): via het profiel
    /// bovenin opent het als blad. Apple TV houdt het tabblad met de avatar aan het eind van de menubalk.
    @Published var showingMyBingr = false
    /// build 97: laatste keer dat Trakt en de account-sync bij het actief worden van de app liepen (of bij het starten)
    var lastTraktRefresh: Date = .distantPast
    var lastAccountRefresh: Date = .distantPast

    /// build 97: minstens 60 seconden geleden? Dan nu (en het tijdstip bijwerken).
    func traktRefreshDue() -> Bool {
        guard Date().timeIntervalSince(lastTraktRefresh) >= 60 else { return false }
        lastTraktRefresh = Date()
        return true
    }
    func accountRefreshDue() -> Bool {
        guard Date().timeIntervalSince(lastAccountRefresh) >= 60 else { return false }
        lastAccountRefresh = Date()
        return true
    }
    let playlists = PlaylistService()

    private let lastKey = "lastPlaylistID"

    private var bag = Set<AnyCancellable>()
    private let skipKey = "account.skipped"

    init() {
        PiPCenter.shared.present = { [weak self] item in self?.playing = item }
        // App Store-screenshots (-BingrScreenshots YES): demo in het geheugen, geen account, sync of netwerk
        if Screenshots.isActive {
            ScreenshotDemo.start(self)
            return
        }
        // Bingr-account: sessie op de achtergrond vernieuwen; ongeldig, uitgelogd of verwijderd → inlogscherm
        AccountService.shared.$isSignedIn
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] signedIn in
                guard let self, !signedIn else { return }
                // build 82: account geblokkeerd → speler/multiview sluiten, zodat de melding op het inlogscherm te zien is.
                // build 97: ook bij een ingetrokken apparaat (en elk ander uitloggen) alles stoppen, inclusief
                // beeld-in-beeld (dat speelde anders gewoon door)
                self.playing = nil
                self.showMultiview = false
                PiPCenter.shared.stopActive()
                self.showAuthIfNeeded()
            }
            .store(in: &bag)
        // build 143: pincodes alvast in het geheugen (ook als er profielen bij komen)
        ParentalControl.shared.prefetchPINs()
        CloudStore.shared.$profiles.map { $0.map(\.id) }.removeDuplicates().dropFirst()
            .sink { _ in ParentalControl.shared.prefetchPINs() }
            .store(in: &bag)
        // build 160: eerste gebruik op dit apparaat (beoordelingsprompt na 4 uur; lokaal, niet via het account)
        ReviewPrompt.recordFirstUse()
        // build 171: eigen crashrapporten (MetricKit en NSException), versturen bij de start
        CrashReporter.shared.start()
        RadioPlayer.shared.service = playlists   // build 171: radio (ook CarPlay)
        // build 235: widgets, Top Shelf en Siri (gegevens in de App Group), herinneringen voor het einde van het abonnement
        Build235Bridge.shared.start(playlists: playlists)
        #if !os(tvOS)
        Build235ExpiryCenter.shared.start()
        #endif
        // build 174: CarPlay, de widget of de Live Activity start radio terwijl de app nog niet open was: de server van het
        // laatst gekozen profiel laden (uit de bewaarde lijst; een kinderprofiel krijgt alleen toegestane zenders)
        RadioPlayer.shared.ensureLoaded = { [weak self] in
            guard let self, self.playlists.source == nil, !self.playlists.isLoading, let src = self.preferredSource else { return }
            let store = CloudStore.shared
            guard store.profiles.isEmpty || store.activeProfileID != nil else { return }
            await self.playlists.select(src)
        }
        #if os(iOS) || os(macOS)
        RadioBridge174.shared.start()   // build 174: widget "Bingr Radio" en de Live Activity; build 175: ook de Mac
        #endif
        StartDiagnostics.shared.mark("account")
        ProfileSync.shared.start()
        SourceSync.shared.start()
        // abonnement (build 88): ophalen na het inloggen, bij de heartbeat en op de voorgrond
        EntitlementsService.shared.start()
        // build 167: StoreKit 2 (Transaction.updates vanaf de start, onafgeronde aankopen na het inloggen)
        LifetimeStore.shared.start()
        // build 181: Bingr Premium (abonnementen en Lifetime 49,99)
        PremiumStore.shared.start()
        StateSync.shared.start()
        // build 128: één lijst over alle servers (opzoeken op andere servers, remap, catalogmeta); wacht tijdens afspelen
        CrossServer.shared.start(playlists: playlists, isPlaying: { [weak self] in self?.playing != nil })
        // build 145: servers bijwerken alleen als het hoofdscherm open is en er niets speelt
        playlists.isPlaying = { [weak self] in self?.playing != nil || self?.showMultiview == true }
        playlists.mayLoad = { [weak self] in self?.stage == .main }
        // build 225: een verversing die iets verandert, pas publiceren als de gebruiker niet in Live TV zit of kijkt
        playlists.isLiveScreen = { [weak self] in self?.stage == .main && self?.selectedTab == 1 }
        $selectedTab.map { _ in () }
            .merge(with: $playing.map { _ in () }, $showMultiview.map { _ in () }, $stage.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.playlists.flushPending225() }
            .store(in: &bag)
        // build 179: gids en servers vanzelf verversen (per apparaat, docs/ACCOUNT.md → "Build 179")
        AutoRefresh179.shared.start(playlists: playlists)
        // build 145: de oude vernieuwtermijn wordt eenmalig "Vragen"
        StartLoad.migrateIfNeeded()
        // servers uit de Bingr-account geïmporteerd, gewijzigd of verwijderd → bibliotheek laden of verversen
        SourceSync.shared.changes
            .receive(on: DispatchQueue.main)
            .sink { [weak self] change in self?.sourcesChanged(change) }
            .store(in: &bag)
        // het actieve profiel is op een ander apparaat verwijderd → terug naar "Wie kijkt er?"
        ProfileSync.shared.activeProfileRemoved
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self, self.stage == .main else { return }
                self.playing = nil
                self.showMultiview = false
                PiPCenter.shared.stopActive()
                self.switchPlaylist()
            }
            .store(in: &bag)
        // met een sessie meteen door naar "Wie kijkt er?" en op de achtergrond vernieuwen + profielen synchroniseren
        // build 97: de start telt als volledige ronde (het eerste "actief" vlak daarna slaat de account-sync over)
        if Secrets.accountsConfigured, AccountService.shared.isSignedIn { lastAccountRefresh = Date() }
        // build 130: vangnet, mocht de intro nooit klaar melden
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            self?.markSplashDone()
        }
        Task { [weak self] in
            // build 130: de sync (die lijsten, profielen en servers op de main thread toepast) pas na de intro
            await self?.afterSplash()
            guard Secrets.accountsConfigured, AccountService.shared.isSignedIn else { return }
            let r = await AccountService.shared.refresh()
            guard r == .ok || r == .offline else { return }
            // app-sleutels (Trakt, OpenSubtitles, OMDb, TMDB) van de server op de achtergrond
            Task { await AccountService.shared.fetchConfig() }
            // heartbeat bij het starten (sessies van vóór build 39: eerst registreren, met de limiet-afhandeling)
            await AccountService.shared.checkDevice(force: true)
            await ProfileSync.shared.syncNow()
            await SourceSync.shared.syncNow()
            // Trakt, OpenSubtitles, instellingen, lijsten, voortgang, pincodes en herinneringen
            await StateSync.shared.syncNow()
        }
        // build 147: opslag voor de diagnose alvast meten (buiten de hoofdthread, ruim na de start)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 90_000_000_000)
            await StorageSnapshot.shared.refresh()
        }
        // elke 5 minuten zolang de app open is
        Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 300 * 1_000_000_000)
                // build 145: geen automatisch verversen op tijd meer (alleen de vraag bij het openen, Altijd of handmatig)
                await AccountService.shared.checkDevice(force: true)
                // account_data opnieuw lezen: nieuwe of verwijderde profielfoto's van andere apparaten
                await ProfileSync.shared.syncNow()
                await SourceSync.shared.syncNow()
                await StateSync.shared.syncNow()
                await AccountService.shared.fetchConfig(force: false)
            }
        }
        // build 167: Activeer Lifetime (na de overgang, of 403 `activation_required`): spelers sluiten, zodat het
        // scherm zichtbaar is
        EntitlementsService.shared.$current
            .map { e in e.map { $0.access == .activate && $0.plan != .lifetime } ?? false }   // de nieuwe waarde (willSet)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] need in
                guard let self, need else { return }
                self.playing = nil
                self.showMultiview = false
                PiPCenter.shared.stopActive()
            }
            .store(in: &bag)
                // "Too many devices" bij het starten: spelers sluiten zodat het scherm zichtbaar is
        AccountService.shared.$deviceLimit
            .map { $0 != nil }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] hit in
                guard let self, hit, self.stage == .picker || self.stage == .main else { return }
                self.playing = nil
                self.showMultiview = false
                PiPCenter.shared.stopActive()
            }
            .store(in: &bag)
    }

    /// (build 143: mijlpaal na het opzetten van account en sync staat in `init`)
    /// Zonder sleutels in deze build kan de gebruiker "Doorgaan zonder account" kiezen (onthouden).
    var skippedAccounts: Bool {
        get { UserDefaults.standard.bool(forKey: skipKey) }
        set { UserDefaults.standard.set(newValue, forKey: skipKey) }
    }

    private var needsAuth: Bool {
        if Screenshots.isActive { return false }
        if Secrets.accountsConfigured { return !AccountService.shared.isSignedIn }
        return !skippedAccounts
    }

    private func showAuthIfNeeded() {
        guard stage != .splash, stage != .auth, needsAuth else { return }
        playing = nil
        showMultiview = false
        PiPCenter.shared.stopActive()
        withAnimation(.easeInOut(duration: 0.4)) { stage = .auth }
    }

    /// Build 146: Instellingen → Account zonder account: naar het inlogscherm
    func showAuth() {
        guard Secrets.accountsConfigured, !Screenshots.isActive else { return }
        playing = nil
        showMultiview = false
        showingMyBingr = false
        withAnimation(.easeInOut(duration: 0.4)) { stage = .auth }
    }

    /// Ingelogd (of zonder account verder) → "Wie kijkt er?"
    func authFinished(skipped: Bool = false) {
        if skipped { skippedAccounts = true }
        withAnimation(.easeInOut(duration: 0.5)) { stage = .picker }
    }

    var lastPlaylistID: UUID? {
        get { UserDefaults.standard.string(forKey: lastKey).flatMap(UUID.init) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: lastKey) }
    }

    // MARK: build 130: zwaar opstartwerk pas na de intro (anders haperde de animatie, vooral op Apple TV)

    private var splashDone = false
    private var splashWaiters: [CheckedContinuation<Void, Never>] = []

    /// Wacht tot de intro klaar is (meteen terug als dat al zo is; hooguit 6 seconden, zie `init`).
    func afterSplash() async {
        if splashDone { return }
        await withCheckedContinuation { splashWaiters.append($0) }
    }

    private func markSplashDone() {
        guard !splashDone else { return }
        splashDone = true
        let w = splashWaiters
        splashWaiters = []
        for c in w { c.resume() }
    }

    func splashFinished() {
        StartDiagnostics.shared.mark("intro klaar")
        markSplashDone()
        withAnimation(.easeInOut(duration: 0.5)) { stage = needsAuth ? .auth : .picker }
        SmokeTest.drive(self)
    }

    /// Build 130: alle servers van het account zijn er voor elk profiel. Kiest een subprofiel een andere server, dan
    /// geldt die keuze alleen voor dat profiel op dit apparaat (lokaal); de actieve server van het account
    /// (`mainSourceID`, gesynct) verandert alleen vanuit het hoofdaccount. Beheer (toevoegen, wijzigen,
    /// verwijderen) blijft bij het hoofdaccount.
    private func profileSourceKey(_ profile: UUID) -> String { "profile.\(profile.uuidString).activeSource" }

    /// De server die het actieve profiel opent: de eigen keuze van een subprofiel (als die server nog bestaat),
    /// anders de actieve server van het account.
    var preferredSource: PlaylistSource? {
        let store = CloudStore.shared
        if !store.isMainOrSolo, let pid = store.activeProfileID,
           let id = UserDefaults.standard.string(forKey: profileSourceKey(pid)).flatMap(UUID.init),
           let p = store.playlists.first(where: { $0.id == id }) {
            return p
        }
        return store.mainSource
    }

    // MARK: build 145: servers laden bij openen (Vragen / Altijd / Nooit, zie `StartLoad`)

    /// De vraag "Servers bijwerken?" staat open (alleen op het hoofdscherm, niet tijdens het afspelen)
    @Published var startPrompt = false
    /// Deze sessie (dit keer openen) is er al beslist: niet opnieuw vragen, ook niet na terugkeer uit de achtergrond
    private(set) var startDecided = false

    /// Na het openen van een profiel, met de server open: vragen, meteen bijwerken of niets.
    private func decideStart(hadCache: Bool) {
        guard !Screenshots.isActive, stage == .main else { return }
        // build 179: is de termijn van het vanzelf verversen verstreken, dan meteen op de achtergrond (geen vraag)
        if !startDecided, AutoRefresh179.shared.activeFullDue() {
            startDecided = true
            if SmokeTest.isActive { SmokeTest.say("servers laden bij openen: vanzelf verversen (179)") }
            AutoRefresh179.shared.check()
            return
        }
        let mode = StartLoad.current
        let kids = CloudStore.shared.activeProfile?.kids ?? false
        let d = StartLoad.decide(mode: mode, hasCache: hadCache, kids: kids, decided: startDecided)
        startDecided = StartLoad.consumes(mode: mode, kids: kids, decided: startDecided)
        if SmokeTest.isActive { SmokeTest.say("servers laden bij openen: \(mode.rawValue) → \(d)") }
        switch d {
        case .ask: startPrompt = true
        case .update: playlists.startServerUpdate(justLoaded: !hadCache)
        case .none: break
        }
    }

    /// "Nu bijwerken" of "Later"
    func answerStartPrompt(update: Bool) {
        guard startPrompt else { return }
        startPrompt = false
        if update { playlists.startServerUpdate() }
    }

    /// Profiel gekozen ("Wie kijkt er?") → de server van dit profiel openen (standaard die van het hoofdaccount).
    func open(profile: ViewerProfile) {
        StartDiagnostics.shared.mark("profiel")
        // build 145: wissel van profiel: het bijwerken stopt, een open vraag verdwijnt
        playlists.cancelServerUpdate()
        startPrompt = false
        let store = CloudStore.shared
        store.selectProfile(profile)
        resumeLastChannelPending = PlayerSettings.resumeLastChannel
        selectedTab = nil
        if !store.isMain(profile) { ParentalControl.shared.lock() }   // ontgrendeling van het hoofdaccount niet meenemen
        Task { await TraktSync.shared.applyProfile(isMain: store.isMain(profile)) }
        guard let src = preferredSource else { return }
        // al geladen, of al aan het laden (bijv. na het importeren uit de account)
        if playlists.source?.id == src.id && (!playlists.library.isEmptyLibrary || playlists.isLoading) {
            withAnimation(.easeInOut(duration: 0.4)) { stage = .main }
            playlists.applyCustomizations()
            // build 145: de lijst staat er al (bewaard of eerder geladen); wordt hij nog geladen, dan beslist `open(_:)`
            if !playlists.isLoading { decideStart(hadCache: true) }
            return
        }
        open(src)
    }

    func open(_ p: PlaylistSource, thenShow itemID: String? = nil) {
        StartDiagnostics.shared.mark("servers")
        lastPlaylistID = p.id
        let store = CloudStore.shared
        if store.isMainOrSolo {
            if store.mainSourceID != p.id { store.setMainSource(p.id) }
        } else if let pid = store.activeProfileID {
            // subprofiel: eigen keuze, lokaal (de server van het account blijft)
            if p.id == store.mainSourceID { UserDefaults.standard.removeObject(forKey: profileSourceKey(pid)) }
            else { UserDefaults.standard.set(p.id.uuidString, forKey: profileSourceKey(pid)) }
        }
        pendingItemID = itemID
        withAnimation(.easeInOut(duration: 0.4)) { stage = .main }
        Task { [weak self] in
            guard let self else { return }
            await self.playlists.select(p)
            // build 145: daarna (bewaarde lijst meteen in beeld, of zonder cache net geladen) vragen, bijwerken of niets
            guard self.playlists.source?.id == p.id else { return }
            self.decideStart(hadCache: self.playlists.lastSelectHadCache)
        }
    }

    /// SourceSync heeft servers uit de Bingr-account toegepast. In de app: is de open server verwijderd of
    /// gewijzigd, of is de hoofdserver veranderd, dan de (nieuwe) hoofdserver laden. Daarbuiten (inloggen,
    /// "Wie kijkt er?"): de bibliotheek van de hoofdserver alvast laden.
    private func sourcesChanged(_ change: SourceSync.Change) {
        let store = CloudStore.shared
        let current = playlists.source?.id
        if stage == .main {
            guard let cur = current else {
                if let src = preferredSource { open(src) }
                return
            }
            if change.removed.contains(cur) || !store.playlists.contains(where: { $0.id == cur }) {
                if let src = preferredSource { open(src) } else { switchPlaylist() }
            } else if change.mainChanged, let src = preferredSource, src.id != cur {
                open(src)
            } else if change.updated.contains(cur), let src = store.playlists.first(where: { $0.id == cur }) {
                // instellingen of inloggegevens gewijzigd: op de achtergrond opnieuw ophalen
                Task { await playlists.refresh(src, showSpinner: false, ignoreHash: true) }   // build 225: gewijzigde server: altijd volledig
            }
            return
        }
        // build 143: niet meer alvast laden of ophalen tijdens "Wie kijkt er?" of het pincodescherm: dat gebeurt pas als
        // er een profiel gekozen is (`open(profile:)`), met de bewaarde lijst van schijf
    }

    /// Naar het tabblad Mijn Bingr, en daar (optioneel) meteen een pagina openen.
    func showMyBingr(_ route: MyBingrRoute? = nil) {
        #if os(tvOS)
        selectedTab = 5
        #else
        showingMyBingr = true
        #endif
        myBingrRequest = MyBingrRequest(route: route)
    }

    func switchPlaylist() {
        // build 145: nooit laden in de profielkeuze of op het pincodescherm
        playlists.cancelServerUpdate()
        startPrompt = false
        withAnimation(.easeInOut(duration: 0.35)) { stage = .picker }
    }

    func play(_ item: PlayableItem, zap: [Channel] = []) {
        // build 176: vergrendelde zender of titel → eerst de pincode van het hoofdprofiel
        if let key = CloudStore.shared.lockedKey(item), Profile176.shared.asks(key) {
            LockGate176.shared.open(key) { [weak self] in self?.play(item, zap: zap) }
            return
        }
        // build 59: tijdmeting van het startpad (al begonnen op de detailpagina? dan alleen een tussenstap)
        PlaybackTiming.begin(item.title, step: "app.play", keepRecent: true)
        PiPCenter.shared.stopActive()
        ChannelPreview.shared.stop(release: true)
        liveZapList = zap
        playing = item
    }

    /// Build 164: volledig scherm vanuit het live voorbeeld van de tv-gids, met dezelfde speler (zonder opnieuw te laden).
    func playHandoff(_ ctrl: PlayerController, zap: [Channel] = []) {
        PlaybackTiming.begin(ctrl.item.title, step: "app.playHandoff", keepRecent: true)
        PiPCenter.shared.stopActive()
        ChannelPreview.shared.stop(release: true)
        PiPCenter.shared.handOff(ctrl)
        liveZapList = zap
        playing = ctrl.item
    }

    func openMultiview(start: [Channel], candidates: [Channel]) {
        PiPCenter.shared.stopActive()
        ChannelPreview.shared.stop(release: true)
        multiviewStart = start
        liveZapList = candidates
        showMultiview = true
    }
}

struct RootView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var reminders: ReminderCenter
    @EnvironmentObject var playlists: PlaylistService
    @EnvironmentObject var account: AccountService
    /// Pushmeldingen (docs/PUSH.md): uitleg na het inloggen en tikken op een melding. Beheerberichten komen als push;
    /// de in-app mededelingen (build 62) zijn vervallen.
    @ObservedObject private var push = PushService.shared
    /// build 167: Activeer Lifetime
    @ObservedObject private var ent = EntitlementsService.shared
    /// build 201: update-popup
    @ObservedObject private var update = AppUpdate201.shared
    @Environment(\.scenePhase) private var scenePhase

    /// Uitleg over pushmeldingen alleen in de app zelf, niet tijdens het kijken of op andere schermen.
    private var showPushPrompt: Binding<Bool> {
        Binding(get: {
            guard app.stage == .main, app.playing == nil, !app.showMultiview, account.deviceLimit == nil,
                  !ent.needsActivation, !ent.needsPremium, !ent.needsConnection else { return false }
            return push.showPrompt
        }, set: { _ in
            // alleen de knoppen sluiten het venster (answerPrompt); verdwijnt het omdat er iets gaat spelen,
            // dan komt het daarna terug
        })
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
                // build 140: ouderpoort (rekensom) om een kinderprofiel te verlaten
                .kidsGateHost(KidsGate.shared)
            Group {
                if account.isSignedIn && account.deviceLimit != nil && (app.stage == .picker || app.stage == .main) {
                    // limiet bereikt (sessie van vóór build 39): eerst een apparaat verwijderen, of Cancel = uitloggen
                    TooManyDevicesView().transition(.opacity)
                } else if account.isSignedIn && ent.needsConnection && (app.stage == .picker || app.stage == .main) {
                    // build 201: geen geldig toegangsrecht en geen verbinding met de server: "Verbinding vereist"
                    ConnectRequiredView().transition(.opacity)
                } else if account.isSignedIn && ent.needsPremium && (app.stage == .picker || app.stage == .main) {
                    // build 181: Bingr Premium, "Kies je plan" (afspelen geblokkeerd; gegevens blijven bewaard)
                    PremiumPaywallView().transition(.opacity)
                } else if account.isSignedIn && ent.needsActivation && (app.stage == .picker || app.stage == .main) {
                    // build 167: Bingr is alleen Lifetime; dit account is (nog) niet geactiveerd. Gegevens blijven bewaard.
                    ActivateLifetimeView().transition(.opacity)
                } else {
                switch app.stage {
                case .splash:
                    // build 130: equatable, zodat opstartwerk dat RootView laat hertekenen de intro niet raakt
                    SplashView { app.splashFinished() }.equatable().transition(.opacity)
                case .auth:
                    AuthView().transition(.opacity)
                case .picker:
                    PlaylistPickerView().transition(.asymmetric(insertion: .scale(scale: 1.08).combined(with: .opacity),
                                                                removal: .opacity))
                case .main:
                    MainTabView().transition(.opacity)
                }
                }
            }
            .fullScreenCover(isPresented: $app.showMultiview) { MultiviewScreen() }
            // build 176: pincode voor vergrendelde zenders en titels
            .lockGate176()
            .lockNotice176()
            #if !os(tvOS)
            .sheet(isPresented: showPushPrompt) { PushPromptView() }
            #endif
            .onChange(of: app.stage) { _, stage in
                // na inloggen en het kiezen van een profiel: uitleg over pushmeldingen (eenmalig), en een melding
                // waarop getikt is terwijl de app nog niet in het hoofdscherm was
                guard stage == .main else { return }
                push.offerPromptIfNeeded()
                handlePushRoute()
            }
            .onChange(of: push.pendingRoute) { _, _ in handlePushRoute() }
            .onChange(of: account.deviceLimit) { _, _ in handlePushRoute() }

            if let r = reminders.due { reminderBanner(r) }
            if update.required { UpdateRequiredView().transition(.opacity) }
        }
        .fullScreenCover(item: $app.playing) { item in
            PlayerScreen(item: item, existing: PiPCenter.shared.takeReuse(for: item))
        }
        // build 201: update-popup; blokkeert het opstarten niet, hooguit eens per uur
        .task { await update.check() }
        .onChange(of: scenePhase) { _, p in
            if p == .active { Task { await update.check() } }
            if p == .background { playlists.flushPending225(backgrounded: true) }   // build 225
            if p == .background { SplashTune.stop() }   // build 234: geen tune op een vergrendelde telefoon
        }
        .onChange(of: update.required) { _, r in
            if r { app.playing = nil; app.showMultiview = false }
        }
    }

    /// Tik op een herinnering (push of lokale melding): de zender openen, zoals de knop "Watch" van de banner en
    /// met dezelfde profielcontrole. Wacht tot de app in het hoofdscherm is (na "Wie kijkt er?").
    private func handlePushRoute() {
        guard let route = push.pendingRoute, app.stage == .main, account.deviceLimit == nil else { return }
        push.pendingRoute = nil
        switch route {
        case let .reminder(channelID, profileID, playlistID):
            let store = CloudStore.shared
            // profiel-id van het hoofdprofiel telt als hoofdprofiel (nil), net als bij de herinneringen zelf
            let owner = profileID == store.mainProfileID ? nil : profileID
            guard reminders.canWatch(owner: owner) else { return }
            let known = store.reminders.first { $0.channelID == channelID && $0.owner == owner }
            if let c = playlists.library.channels.first(where: { $0.id == channelID }) {
                app.play(Playables.channel(c, now: playlists.library.nowPlaying(c)))
            } else if let p = (playlistID ?? known?.playlistID).flatMap({ id in store.playlists.first { $0.id == id } })
                        ?? store.mainSource {
                // bibliotheek nog aan het laden, of een andere server: openen zodra de zender er is (MainTabView)
                if playlists.source?.id == p.id { app.pendingItemID = channelID } else { app.open(p, thenShow: channelID) }
            }
        case let .title(link):
            // de detailpagina of het zoekscherm komt boven de tabbladen: speler en multiview eerst sluiten
            app.playing = nil
            app.showMultiview = false
            app.pendingTitleLink = link
        case let .resume(key):
            // build 235: Verder kijken (widget, Top Shelf, Siri)
            let pl = playlists
            Task { await Build235Resume.run(key: key, app: app, playlists: pl) }
        case let .bingrTV(id):
            app.playing = nil
            app.showMultiview = false
            app.pendingBingrTV = id
        case let .support(number):
            // build 146: Support-tab met dat ticket (404 of niet ingelogd: de lijst); een kinderprofiel krijgt eerst de
            // ouderpoort (Mijn Bingr vraagt die zelf)
            app.playing = nil
            app.showMultiview = false
            SupportCenter.shared.requestedTicket = number
            app.showMyBingr(.support)
        }
    }

    private func reminderBanner(_ r: ProgramReminder) -> some View {
        VStack {
            HStack(spacing: tvScaled(14)) {
                Image(systemName: "bell.fill").foregroundStyle(Theme.red)
                VStack(alignment: .leading, spacing: 2) {
                    // herinnering van een ander profiel: met de naam van dat profiel ("Voor Emma: …")
                    Text(reminders.displayTitle(r)).font(.system(size: tvScaled(15), weight: .bold)).lineLimit(1)
                    Text(reminders.bannerLine(r)).font(.system(size: tvScaled(12))).foregroundStyle(Theme.secondary)
                }
                Spacer()
                // niet via de banner langs het leeftijdsfilter: een herinnering van een ander profiel opent
                // de zender alleen als het actieve profiel geen leeftijdsgrens heeft
                if r.isRelease, let link = r.releaseLink {
                    // build 176: release → de detailpagina
                    Button {
                        reminders.due = nil
                        app.pendingTitleLink = link
                    } label: {
                        Text(L("View")).onAccentLabel()
                    }
                    .buttonStyle(.borderedProminent)
                } else if reminders.canWatch(r) {
                    Button {
                        reminders.due = nil
                        if let c = playlists.library.channels.first(where: { $0.id == r.channelID }) {
                            app.play(Playables.channel(c, now: playlists.library.nowPlaying(c)))
                        } else if let p = CloudStore.shared.playlists.first(where: { $0.id == r.playlistID }) {
                            app.open(p, thenShow: r.channelID)
                        }
                    } label: {
                        Text(L("Watch")).onAccentLabel()   // goud: donkere tekst op de knop
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button { reminders.due = nil } label: { Image(systemName: "xmark") }.plainTVButton()
                    .accessibilityLabel(L("Close"))
            }
            .padding(tvScaled(14))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, Theme.edge)
            Spacer()
        }
        .padding(.top, tvScaled(10))
        .transition(.move(edge: .top))
    }
}
