import Foundation
import Combine

/// Abonnementen (build 88): Gratis of Lifetime, zie docs/ACCOUNT.md (device-auth `entitlements`).
///
/// De server is leidend. Ophalen na het inloggen, bij terugkeer naar de voorgrond en met de heartbeat
/// (en overnemen als `entitlements` in het antwoord van `config` of `heartbeat` staat). Per account bewaard
/// in UserDefaults, zodat de app offline dezelfde stand toont.
/// Build 201: een bewaarde of eerder ontvangen stand geldt alleen zolang hij jonger is dan de TTL (gratis of proef
/// 7 dagen, betaald 30 dagen, nooit voorbij een bekende einddatum; zie `Build201`). Voor een ingelogd account zonder
/// geldige stand (nooit antwoord, geen cache of verlopen) komt het scherm "Verbinding vereist" in plaats van alles
/// toestaan. Zonder Supabase-sleutels of zonder account blijft alles zoals het was.
@MainActor
final class EntitlementsService: ObservableObject {
    static let shared = EntitlementsService()

    enum Plan: String, Codable { case free, lifetime }

    enum Feature: String, CaseIterable, Identifiable {
        case stats, nowWatching = "now_watching", trakt, multiServer = "multi_server", themes
        /// build 157
        case continueWatching = "continue_watching", kidsProfiles = "kids_profiles", opensubtitles
        var id: String { rawValue }

        var title: String {
            switch self {
            case .stats: return L("Statistics")
            case .nowWatching: return L("Watching now and watch history")
            case .trakt: return "Trakt"
            case .multiServer: return L("More than one server")
            case .themes: return L("Accent colors")
            case .continueWatching: return L("Continue watching")
            case .kidsProfiles: return L("Kids profiles")
            case .opensubtitles: return L("OpenSubtitles subtitles")
            }
        }

        var icon: String {
            switch self {
            case .stats: return "chart.bar.xaxis"
            case .nowWatching: return "play.tv"
            case .trakt: return "checkmark.rectangle.stack.fill"
            case .multiServer: return "server.rack"
            case .themes: return "paintpalette"
            case .continueWatching: return "play.circle"
            case .kidsProfiles: return "figure.and.child.holdhands"
            case .opensubtitles: return "captions.bubble"
            }
        }
    }

    struct Limits: Codable, Equatable {
        var streams: Int?
        var devices: Int?
        /// nil = onbeperkt
        var servers: Int?
    }

    struct Features: Codable, Equatable {
        var stats = true
        var nowWatching = true
        var trakt = true
        var multiServer = true
        var themes = true
        /// build 157
        var continueWatching = true
        var kidsProfiles = true
        var openSubtitles = true

        init() {}

        init(_ f: FeatureFlags157) {
            stats = f.stats; nowWatching = f.nowWatching; trakt = f.trakt; multiServer = f.multiServer; themes = f.themes
            continueWatching = f.continueWatching; kidsProfiles = f.kidsProfiles; openSubtitles = f.openSubtitles
        }

        var flags: FeatureFlags157 {
            var f = FeatureFlags157(all: true)
            f.stats = stats; f.nowWatching = nowWatching; f.trakt = trakt; f.multiServer = multiServer; f.themes = themes
            f.continueWatching = continueWatching; f.kidsProfiles = kidsProfiles; f.openSubtitles = openSubtitles
            return f
        }

        init(from decoder: Decoder) throws { try self.init(from: decoder, lifetime: true) }

        /// build 157: een bewaarde stand van een oudere build mist de nieuwe vlaggen; die volgen dan het abonnement.
        init(from decoder: Decoder, lifetime: Bool) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func f(_ k: CodingKeys) throws -> Bool { try c.decodeIfPresent(Bool.self, forKey: k) ?? lifetime }
            stats = try f(.stats); nowWatching = try f(.nowWatching); trakt = try f(.trakt)
            multiServer = try f(.multiServer); themes = try f(.themes)
            continueWatching = try f(.continueWatching); kidsProfiles = try f(.kidsProfiles); openSubtitles = try f(.openSubtitles)
        }
    }

    struct Upgrade: Codable, Equatable {
        var url: String?
        /// Mag de app naar de website linken (knop, link of QR)? Standaard niet (App Store-regels 3.1.1/3.1.3).
        /// build 97: op Apple genegeerd (zie `externalPurchaseAllowed`).
        var link = false
        var price: String?
        var priceEN: String?
        /// build 167: EU External Purchase Link (alleen samen met `ExternalPurchaseLink.canOpen` en een EU-storefront)
        var linkEUApple: Bool? = nil
    }

    struct Entitlements: Codable, Equatable {
        var plan: Plan
        var limits: Limits
        var features: Features
        var upgrade: Upgrade
        /// build 128: standaardlimieten van beide abonnementen van de server (`plans`), voor de vergelijking
        var plans: [String: Limits]? = nil
        /// build 167: `full` of `activate` (alleen het scherm Activeer Lifetime); oudere server = `full`
        var access: Access167 = .full
        /// build 167: de overgang naar alleen Lifetime (zonder code: die toont Apple nooit)
        var lifetimeOnly: LifetimeOnly167? = nil
        /// build 167: koopknop (StoreKit) aan?
        var iap = IAP167(apple: false)
        /// build 181: Bingr Premium (nil = oudere server of Premium staat uit)
        var premium: Premium181? = nil

        init(plan: Plan, limits: Limits, features: Features, upgrade: Upgrade, plans: [String: Limits]? = nil,
             access: Access167 = .full, lifetimeOnly: LifetimeOnly167? = nil, iap: IAP167 = IAP167(apple: false),
             premium: Premium181? = nil) {
            self.plan = plan; self.limits = limits; self.features = features; self.upgrade = upgrade; self.plans = plans
            self.access = access; self.lifetimeOnly = lifetimeOnly; self.iap = iap; self.premium = premium
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            plan = try c.decode(Plan.self, forKey: .plan)
            limits = try c.decode(Limits.self, forKey: .limits)
            features = try Features(from: c.superDecoder(forKey: .features), lifetime: plan == .lifetime)
            upgrade = try c.decode(Upgrade.self, forKey: .upgrade)
            plans = try c.decodeIfPresent([String: Limits].self, forKey: .plans)
            // build 167: een bewaarde stand van een oudere build heeft deze velden niet
            access = (try? c.decodeIfPresent(Access167.self, forKey: .access)) ?? .full
            lifetimeOnly = try? c.decodeIfPresent(LifetimeOnly167.self, forKey: .lifetimeOnly)
            iap = (try? c.decodeIfPresent(IAP167.self, forKey: .iap)) ?? IAP167(apple: false)
            premium = try? c.decodeIfPresent(Premium181.self, forKey: .premium)
        }
    }

    /// Standaardlimieten per abonnement (als de server een veld niet meestuurt; de vergelijking toont deze).
    /// build 157: Gratis 2 apparaten (was 8), zie `PlanDefaults157`.
    static let freeLimits = Limits(PlanDefaults157.free)
    static let lifetimeLimits = Limits(PlanDefaults157.lifetime)

    /// nil = (nog) onbekend. Build 201: voor een ingelogd account is dat niet toegestaan (`needsConnection`).
    @Published private(set) var current: Entitlements?
    /// build 181: de stand komt uit de cache en de server heeft deze sessie nog niet geantwoord (offline)
    @Published private(set) var fromCache = false

    /// Accentkleuren toegestaan? Ook buiten de main actor leesbaar (`AccentChoice.current`), daarom in UserDefaults.
    nonisolated static let themesKey = "entitlements.themes"
    nonisolated static var themesAllowed: Bool {
        UserDefaults.standard.object(forKey: themesKey) as? Bool ?? true
    }

    /// build 201: wanneer de server `current` voor het laatst bevestigde (bewaard naast de cache)
    private var answeredAt: Date?
    /// build 201: laatste contact met de server (een `entitlements`- of `stream_start`-antwoord), alleen in het geheugen
    private var lastContact: Date?
    /// build 201: `stream_start` weigerde door een ontbrekend recht; geldt tot het volgende `entitlements`-antwoord
    private var forcedConnect = false
    /// build 222: waarom het laatste ophalen mislukte (nil = gelukt of nog niet geprobeerd); voor de foutcode op het
    /// scherm "Verbinding vereist" en in de Diagnostiek
    @Published private(set) var lastFailure: Build222.Failure?
    /// build 222: begin van de coulance voor een nieuw gratis account (bewaard, zodat herstarten haar niet verlengt)
    private var graceStart: Date? = UserDefaults.standard.object(forKey: "entitlements.graceStart") as? Date
    private var retryTask: Task<Void, Never>?
    private var expiryTask: Task<Void, Never>?
    private var task: Task<Void, Never>?
    private var lastFetch: Date = .distantPast
    private var bag = Set<AnyCancellable>()
    private var started = false

    private init() {}

    // MARK: Afgeleide waarden

    var plan: Plan? { current?.plan }
    var isFree: Bool { current?.plan == .free }
    var limits: Limits { current?.limits ?? (graceActive ? Self.freeLimits : Self.lifetimeLimits) }

    // MARK: Geldigheid (build 201)

    /// einde van de gratis toegang (`existing_from` uit de publieke config), alleen als de groep Apple meedoet
    private var freeEnd: Date? {
        guard let p = LifetimeStore.shared.premiumPublic, p.enabled else { return nil }
        return p.existingFrom
    }

    /// Is de stand van de server nog geldig (jonger dan de TTL en niet voorbij een einddatum)?
    private func accessValid(now: Date = Date()) -> Bool {
        guard let c = current else { return false }
        return Build201.isValid(answeredAt: answeredAt, now: now, lifetimePlan: c.plan == .lifetime,
                                premium: c.premium, freeEnd: freeEnd)
    }

    /// build 201: ingelogd account zonder geldig toegangsrecht en zonder verse server (scherm "Verbinding vereist").
    /// Zonder Supabase-sleutels of zonder account: nooit.
    var needsConnection: Bool {
        if graceActive { return false }   // build 222: nieuw account, onbekende serverfout: tijdelijk door
        return Build201.needsConnection(accountsConfigured: Secrets.accountsConfigured, signedIn: AccountService.shared.isSignedIn,
                                 hasEntitlements: current != nil, valid: accessValid(), forced: forcedConnect)
    }

    /// build 222: loopt de coulance voor een nieuw gratis account (nog nooit een geldig antwoord, onbekende of 5xx-fout)?
    /// Dan gelden strikt de gratis functies en limieten, nooit meer.
    var graceActive: Bool {
        guard Secrets.accountsConfigured, AccountService.shared.isSignedIn else { return false }
        return Build222.graceActive(start: graceStart, now: Date(), hasEntitlements: current != nil, failure: lastFailure)
    }

    /// build 222: korte foutcode voor kleine tekst (nil als er geen fout is)
    var failureCode: String? { lastFailure.map { Build222.code($0) } }

    /// Ingelogd maar zonder (geldig) antwoord: functies zijn niet toegestaan.
    private var failClosed: Bool { needsConnection }

    /// build 201: mag het afspelen doorgaan nu `stream_start` geen bruikbaar antwoord gaf (`status` nil = netwerkfout
    /// of time-out; anders een serverfout als 5xx of 401)? Anders: scherm "Verbinding vereist".
    func streamFallbackAllowed(status: Int?) -> Bool {
        let ok = Build201.streamStartMayPlay(status: status, accessValid: accessValid(), lastContact: lastContact ?? answeredAt,
                                             now: Date())
        if !ok { forcedConnect = true; objectWillChange.send() }
        return ok
    }

    /// build 201: de server antwoordde op `stream_start` (ok, limiet of activatie): dat telt als contact.
    func noteServerContact() { lastContact = Date() }

    /// Timer: op het moment dat de stand verloopt het scherm bijwerken (ook als de app dan open staat).
    private func scheduleExpiry() {
        expiryTask?.cancel(); expiryTask = nil
        guard let c = current,
              let until = Build201.validUntil(answeredAt: answeredAt, now: Date(), lifetimePlan: c.plan == .lifetime,
                                              premium: c.premium, freeEnd: freeEnd) else { return }
        let delay = until.timeIntervalSinceNow
        guard delay > 0 else { return }
        let nanos = UInt64(min(delay, 365 * 24 * 3600) * 1_000_000_000)
        expiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            self?.objectWillChange.send()
        }
    }
    var upgrade: Upgrade { current?.upgrade ?? Upgrade() }

    /// build 167: de overgang naar alleen Lifetime. Nog onbekend = gewoon gebruik (`full`, geen kaart, geen koopknop).
    var lifetimeState: LifetimeState167 {
        guard let c = current else { return LifetimeState167(isLifetime: true) }   // nil: needsConnection gaat voor
        return LifetimeState167(isLifetime: c.plan == .lifetime, access: c.access, lifetimeOnly: c.lifetimeOnly,
                                iap: c.iap, linkEUApple: c.upgrade.linkEUApple ?? false)
    }

    /// build 167: alleen het scherm Activeer Lifetime (build 181: niet als Premium aan staat, dan "Kies je plan")
    var needsActivation: Bool { premiumScreen.paywall == .legacy && LifetimeUI167.showActivate(lifetimeState) }

    /// build 181: Bingr Premium van dit account (nil = oudere server)
    var premium: Premium181? { current?.premium }

    /// build 181: `premiumScreen` (docs/build181_cases.json `client`). Nog onbekend = niet blokkeren.
    var premiumScreen: PremiumUI181.Screen {
        guard let c = current else { return PremiumUI181.Screen(blocked: false, paywall: nil, trialBadge: false, manage: nil) }
        return PremiumUI181.screen(access: c.access, premium: c.premium, now: Date(), offline: fromCache)
    }

    /// build 181: schermvullend "Kies je plan" (afspelen geblokkeerd; gegevens blijven bewaard)
    var needsPremium: Bool {
        let s = premiumScreen
        return s.blocked && (s.paywall == .trial || s.paywall == .plans)
    }

    /// build 128: standaardlimieten van een abonnement (van de server, anders de bekende standaard) — voor de
    /// vergelijking Gratis/Lifetime; nooit de eigen limieten van dit account
    func standard(_ p: Plan) -> Limits {
        if let l = current?.plans?[p == .free ? "free" : "lifetime"] { return l }
        return p == .free ? Self.freeLimits : Self.lifetimeLimits
    }

    func allows(_ f: Feature) -> Bool {
        if failClosed { return false }   // build 201: ingelogd zonder geldig recht
        guard let c = current else {
            // build 222: coulance = strikt de gratis functies
            if graceActive { return Self.graceFeatures(f) }
            return true
        }
        switch f {
        case .stats: return c.features.stats
        case .nowWatching: return c.features.nowWatching
        case .trakt: return c.features.trakt
        case .multiServer: return c.features.multiServer
        case .themes: return c.features.themes
        case .continueWatching: return c.features.continueWatching
        case .kidsProfiles: return c.features.kidsProfiles
        case .opensubtitles: return c.features.openSubtitles
        }
    }

    /// build 222: de gratis functievlaggen voor de coulanceperiode
    private static func graceFeatures(_ f: Feature) -> Bool {
        let c = Features(FeatureFlags157(json: nil, lifetime: false))
        switch f {
        case .stats: return c.stats
        case .nowWatching: return c.nowWatching
        case .trakt: return c.trakt
        case .multiServer: return c.multiServer
        case .themes: return c.themes
        case .continueWatching: return c.continueWatching
        case .kidsProfiles: return c.kidsProfiles
        case .opensubtitles: return c.openSubtitles
        }
    }

    /// Mag er nog een server bij (bij `count` servers)? Bestaande extra servers blijven bruikbaar.
    func canAddServer(count: Int) -> Bool {
        if failClosed { return false }   // build 201
        guard let c = current else {
            if graceActive { return Self.graceFeatures(.multiServer) || (Self.freeLimits.servers.map { count < $0 } ?? true) }
            return true
        }
        guard !c.features.multiServer else { return true }
        guard let max = c.limits.servers else { return true }
        return count < max
    }

    /// build 97: Apple-apps tonen nooit een prijs, een externe aankooplink, een knop of een QR-code om te kopen,
    /// wat de server ook in `upgrade` (link, url, price) zet (App Store-regels 3.1.1/3.1.3). Het veld wordt nog
    /// gelezen (zelfde contract als Android), maar hier bewust niet gebruikt; daarom ook geen prijsopmaak meer.
    static let externalPurchaseAllowed = false

    // MARK: Ophalen

    /// Eén keer aanroepen bij het starten: volgt inloggen en uitloggen.
    func start() {
        guard !started else { return }
        started = true
        loadCache()
        AccountService.shared.$isSignedIn
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] signedIn in
                guard let self else { return }
                if signedIn {
                    self.loadCache()
                    Task { await self.refresh(force: true) }
                } else {
                    self.task?.cancel(); self.task = nil
                    self.lastFetch = .distantPast
                    self.answeredAt = nil; self.lastContact = nil; self.forcedConnect = false
                    self.lastFailure = nil; self.clearGrace()
                    self.expiryTask?.cancel(); self.expiryTask = nil
                    self.set(nil, store: false)
                    self.fromCache = false
                }
            }
            .store(in: &bag)
    }

    /// `force: false` haalt hooguit eens per 10 minuten op.
    func refresh(force: Bool = false) async {
        guard Secrets.accountsConfigured, AccountService.shared.isSignedIn else { return }
        if !force && Date().timeIntervalSince(lastFetch) < 600 { return }
        if let t = task { return await t.value }
        let t = Task { @MainActor in
            switch await AccountService.shared.fetchEntitlementsResult() {
            case .success(let j):
                if Self.parse(j) != nil { self.apply(j) } else { self.noteFailure(.noPlan) }
            case .failure(let f):
                self.noteFailure(f)
            }
        }
        task = t
        await t.value
        task = nil
        objectWillChange.send()   // build 201: de geldigheid kan intussen verlopen zijn
    }

    /// build 97: geforceerd ophalen, behalve als er de laatste `seconds` al een abonnement binnenkwam
    /// (bijv. met de heartbeat).
    func refreshUnlessRecent(_ seconds: TimeInterval) async {
        if Date().timeIntervalSince(lastFetch) < seconds { return }
        await refresh(force: true)
    }

    /// `entitlements` uit een antwoord (`entitlements`, `config` of `heartbeat`) overnemen.
    func apply(_ j: [String: Any]) {
        guard let e = Self.parse(j) else { return }
        lastFetch = Date()
        answeredAt = lastFetch
        lastContact = lastFetch
        forcedConnect = false
        lastFailure = nil
        clearGrace()
        if fromCache { fromCache = false }
        set(e, store: true)
    }

    // MARK: Coulance en herhaling (build 222)

    private func clearGrace() {
        graceStart = nil
        UserDefaults.standard.removeObject(forKey: "entitlements.graceStart")
        retryTask?.cancel(); retryTask = nil
        retryAttempt = 0
    }

    /// Het ophalen mislukte: onthoud de reden. Een nieuw account (nog nooit een geldig antwoord) krijgt bij een
    /// onbekende of 5xx-fout een coulanceperiode; daarna probeert de app het op de achtergrond opnieuw (backoff).
    private func noteFailure(_ f: Build222.Failure) {
        lastFailure = f
        if current == nil, Build222.grantsGrace(f), graceStart == nil {
            graceStart = Date()
            UserDefaults.standard.set(graceStart, forKey: "entitlements.graceStart")
        }
        if current == nil, AccountService.shared.isSignedIn { scheduleRetry() }
        scheduleGraceEnd()
        objectWillChange.send()
    }

    private var retryAttempt = 0

    /// Herhaal het ophalen op de achtergrond zolang er geen geldig antwoord is (alleen als de coulance niet verlopen is
    /// of het scherm zichtbaar is; een duidelijke weigering krijgt gewoon de knop "Try again").
    private func scheduleRetry() {
        guard retryTask == nil, let f = lastFailure, Build222.grantsGrace(f) else { return }
        let delay = Build222.retryDelay(attempt: retryAttempt)
        retryAttempt += 1
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.retryTask = nil
            guard self.current == nil, AccountService.shared.isSignedIn else { return }
            await self.refresh(force: true)
        }
    }

    /// Op het einde van de coulance het scherm bijwerken.
    private func scheduleGraceEnd() {
        guard let s = graceStart else { return }
        let delay = s.addingTimeInterval(Build222.newAccountGrace).timeIntervalSinceNow
        guard delay > 0 else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((delay + 1) * 1_000_000_000))
            self?.objectWillChange.send()
        }
    }

    /// De server weigerde een functie (403 `feature_locked`). build 97: één 403 verandert het abonnement niet en
    /// wordt niet bewaard: alleen die functie tijdelijk (in het geheugen) op slot, en opnieuw ophalen. Alleen een
    /// geslaagd `entitlements`-antwoord (`apply`) mag het abonnement veranderen.
    func serverLocked(_ feature: String?) {
        if var e = current {
            var f = e.features.flags
            f.lock(feature)
            e.features = Features(f)
            set(e, store: false)
        }
        Task { await refresh(force: true) }
    }

    /// build 167: 403 `activation_required` van `stream_start`: meteen het scherm Activeer Lifetime (alleen in het
    /// geheugen; het volgende `entitlements`-antwoord is leidend) en opnieuw ophalen.
    func activationRequired() {
        // build 181: ook voor een abonnement (niveau `lifetime`) als Premium aan staat
        if var e = current, e.access != .activate, e.premium?.enabled == true || e.plan != .lifetime {
            e.access = .activate
            if var p = e.premium, p.enabled { p.active = false; e.premium = p }
            set(e, store: false)
        }
        Task { await refresh(force: true) }
    }

    private func set(_ e: Entitlements?, store: Bool) {
        if current != e { current = e }
        let themes = e?.features.themes ?? true
        if Self.themesAllowed != themes { UserDefaults.standard.set(themes, forKey: Self.themesKey) }
        scheduleExpiry()
        guard store, let e, let key = cacheKey, let data = try? JSONEncoder().encode(e) else { return }
        UserDefaults.standard.set(data, forKey: key)
        if let a = answeredAt { UserDefaults.standard.set(a.timeIntervalSince1970, forKey: answeredKey(key)) }
    }

    /// build 201: bewaard moment van het laatste server-antwoord, naast de cache van dit account
    private func answeredKey(_ cache: String) -> String { cache.replacingOccurrences(of: "entitlements.cache.", with: "entitlements.answered.") }

    private var cacheKey: String? {
        guard let id = AccountService.shared.accountID, !id.isEmpty else { return nil }
        return "entitlements.cache." + id
    }

    private func loadCache() {
        guard AccountService.shared.isSignedIn else { set(nil, store: false); return }
        guard let key = cacheKey, let data = UserDefaults.standard.data(forKey: key) else { return }
        // build 158: een bewaarde stand die niet (meer) te lezen is: weg, en zonder slotjes verder tot de server antwoordt
        guard let e = try? JSONDecoder().decode(Entitlements.self, from: data) else {
            UserDefaults.standard.removeObject(forKey: key)
            return
        }
        // build 201: wanneer de server dit antwoordde; een stand van een oudere build heeft dat moment niet (de TTL start dan nu)
        if let t = UserDefaults.standard.object(forKey: answeredKey(key)) as? Double {
            answeredAt = Date(timeIntervalSince1970: t)
        } else {
            answeredAt = Date()
            UserDefaults.standard.set(answeredAt!.timeIntervalSince1970, forKey: answeredKey(key))
        }
        set(e, store: false)
        fromCache = true
    }

    // MARK: JSON

    /// Contract: `{plan, limits:{streams, devices, servers}, features:{stats, now_watching, trakt, multi_server, themes,
    /// continue_watching, kids_profiles, opensubtitles}, upgrade:{url, link, price, price_en}}`, eventueel genest onder
    /// `entitlements`. Ontbrekende features volgen het plan (build 157: oudere server zonder vlag + Gratis = op slot).
    static func parse(_ raw: [String: Any]) -> Entitlements? {
        let j = (raw["entitlements"] as? [String: Any]) ?? raw
        guard let p = (j["plan"] as? String)?.lowercased() else { return nil }
        let plan: Plan = p == "free" ? .free : .lifetime
        let base = plan == .free ? freeLimits : lifetimeLimits
        func int(_ v: Any?) -> Int? {
            if let n = v as? NSNumber { return n.intValue }
            if let s = v as? String { return Int(s) }
            return nil
        }
        let l = j["limits"] as? [String: Any] ?? [:]
        var limits = base
        if let v = int(l["streams"]) { limits.streams = v }
        if let v = int(l["devices"]) { limits.devices = v }
        if l.keys.contains("servers") { limits.servers = int(l["servers"]) }   // null = onbeperkt
        let features = Features(FeatureFlags157(json: j["features"], lifetime: plan == .lifetime))
        let u = j["upgrade"] as? [String: Any] ?? [:]
        let upgrade = Upgrade(url: u["url"] as? String, link: (u["link"] as? Bool) ?? false,
                              price: u["price"] as? String, priceEN: u["price_en"] as? String,
                              linkEUApple: (u["link_eu_apple"] as? Bool) ?? false)
        // build 157: ontbrekende abonnementen in `plans` krijgen de standaard (Gratis 1/2/1)
        var plans: [String: Limits]?
        if j["plans"] is [String: Any] {
            plans = PlanDefaults157.plans(j["plans"]).mapValues { Limits($0) }
        }
        // build 167: access, lifetime_only (zonder code) en iap
        return Entitlements(plan: plan, limits: limits, features: features, upgrade: upgrade, plans: plans,
                            access: Access167.parse(j["access"]), lifetimeOnly: LifetimeOnly167.parse(j["lifetime_only"]),
                            iap: IAP167.parse(j["iap"]), premium: Premium181.parse(j["premium"]))
    }
}

extension EntitlementsService.Limits {
    init(_ l: PlanDefaults157.Limits) { self.init(streams: l.streams, devices: l.devices, servers: l.servers) }
}

/// 403 `feature_locked` van de server (bijv. statistieken of "Nu aan het kijken" op een Gratis-account).
struct FeatureLockedError: LocalizedError {
    let feature: String?
    var errorDescription: String? { L("This is a Lifetime feature") }
}
