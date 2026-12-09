import Foundation
import Combine
import os

struct ProgressEntry: Codable, Hashable {
    var fraction: Double
    var position: Double
    var updated: Date
    var title: String
    var artwork: URL?
    var playlistID: UUID?
    /// Van welk kijkprofiel (nil = van vóór de profielen → hoort bij het hoofdaccount)
    var profileID: UUID? = nil
    /// Build 229: extra velden van BingrTV-voortgang (`playlistID: "bingrtv"`, serie, seizoen, aflevering); nil bij gewone items
    var btv: Build229.ProgressExtra? = nil
}

/// Alles wat tussen iPhone/iPad en Apple TV gedeeld wordt, via iCloud Key-Value Store.
/// (Max 1 MB — ruim genoeg voor configuratie, favorieten en kijkvoortgang.)
@MainActor
final class CloudStore: ObservableObject {
    static let shared = CloudStore()

    @Published private(set) var playlists: [PlaylistSource] = []
    @Published private(set) var favorites: Set<String> = []          // "<playlistID>|<itemID>"
    @Published private(set) var myList: Set<String> = []
    @Published private(set) var progress: [String: ProgressEntry] = [:] // key: itemKey
    @Published private(set) var localWatched: Set<String> = [] {      // bekeken in Bingr (per profiel), naast Trakt
        didSet { localEpisodeIndex = nil; contentEpisodeIndex = nil }
    }
    /// serie-id → "seizoen-aflevering" uit `localWatched` (één keer opgebouwd i.p.v. per poster de hele set door te lopen)
    private var localEpisodeIndex: [String: Set<String>]?
    /// Build 154: show-vorm (`tmdb:…`, `imdb:…`, `t:…|jaar`) → "seizoen-aflevering" uit de `w:e:`-sleutels
    private var contentEpisodeIndex: [String: Set<String>]?
    @Published private(set) var recentChannels: [String] = []
    /// Build 140: categorieën die uit staan voor het hele account (alle niet-kinderprofielen), over alle servers:
    /// "<server-id kleine letters>|<categorienaam>" (state-section `account`, docs/ACCOUNT.md → "Build 140").
    /// Tot build 139 per profiel (`profile.<id>.hiddenCategories`); die blijven onaangeroerd staan voor oudere apps.
    @Published private(set) var hiddenCategories: Set<String> = [] { didSet { hiddenGroupsCache = [:] } }
    private var hiddenGroupsCache: [UUID: Set<String>] = [:]
    /// Build 171: per profiel verborgen zenders ("<server-id kleine letters>|<stream-id>"), vastgepinde categorieën
    /// ("<server-id kleine letters>|<categorienaam>") en geblokkeerde titels ("<server-id>|movie:<id>" / "…|series:<id>"),
    /// in `profile.<id>` (docs/ACCOUNT.md → Build 171). Van het actieve profiel; andere profielen via `profileData`.
    @Published private(set) var hiddenChannels: Set<String> = []
    @Published private(set) var pinnedCategories: Set<String> = []
    @Published private(set) var blockedTitles: Set<String> = []
    /// Build 172 (Sport): favoriete teams (naam zoals getoond), competities (id uit `Sport173.competitions`) en gedempte
    /// wedstrijden (automatisch belletje uitgezet: sleutel van `Sport173.matchKey`), per profiel in `profile.<id>`
    @Published private(set) var favoriteTeams: Set<String> = []
    @Published private(set) var favoriteCompetitions: Set<String> = []
    @Published private(set) var sportMuted: Set<String> = []
    /// Build 176: vergrendelde zenders en titels (sleutels als `hiddenChannels` / `blockedTitles`), per profiel
    @Published private(set) var lockedChannels: Set<String> = []
    @Published private(set) var lockedTitles: Set<String> = []
    @Published var lastSync: Date?
    /// Per afspeellijst: hernoemd, verborgen, volgorde, samengevoegd
    @Published private(set) var customizations: [UUID: Customization] = [:]
    @Published private(set) var parental = ParentalSettings()
    @Published private(set) var reminders: [ProgramReminder] = []
    /// Eigen profielfoto's per afspeellijst (klein JPEG, ±15 KB, via iCloud gedeeld)
    @Published private(set) var photos: [UUID: Data] = [:]
    /// Kijkgeschiedenis, per profiel (afspeellijst)
    @Published private(set) var history: [HistoryEntry] = []
    /// Eigen collecties van alle profielen op dit apparaat (build 54: per profiel, zie `owner`), inclusief
    /// tombstones (`deleted`). Zonder `owner`: nog niet gemigreerd (build 51–53, voor het hele account).
    @Published private(set) var collections: [BingrCollection] = [] { didSet { refreshActiveCollections() } }
    /// Startscherm per profiel (profiel-ID → indeling)
    @Published private(set) var homeLayouts: [String: HomeLayout] = [:]
    /// Het profiel dat nu open is (gezet door PlaylistService)
    var activePlaylistID: UUID?

    // MARK: profielen ("Wie kijkt er?")
    //
    // Eén hoofdaccount met de server(s), Trakt en OpenSubtitles; daaronder kijkprofielen.
    // Per profiel apart: Mijn lijst, favorieten, kijkvoortgang/Verder kijken, bekeken, recente zenders,
    // kijkgeschiedenis, avatar/foto en leeftijdsgrens. Gedeeld: server(s), aanpassingen, Trakt, OpenSubtitles.

    @Published private(set) var profiles: [ViewerProfile] = [] { didSet { refreshActiveCollections() } }
    /// De server die alle profielen gebruiken
    @Published private(set) var mainSourceID: UUID?
    /// Gekozen profiel op dít apparaat (per Apple TV-gebruiker apart)
    @Published private(set) var activeProfileID: UUID? = UserDefaults.standard.string(forKey: "activeProfileID").flatMap(UUID.init) {
        didSet { refreshActiveCollections() }
    }

    var activeProfile: ViewerProfile? { profiles.first { $0.id == activeProfileID } }

    /// Het hoofdaccount: alleen dat profiel stelt de server, Trakt, OpenSubtitles, kinderslot,
    /// categorieën en profielen in. Standaard het eerste profiel.
    @Published private(set) var mainProfileIDStored: UUID? { didSet { refreshActiveCollections() } }
    var mainProfileID: UUID? {
        if let m = mainProfileIDStored, profiles.contains(where: { $0.id == m }) { return m }
        return profiles.first?.id
    }
    var isMainActive: Bool { activeProfileID != nil && activeProfileID == mainProfileID }
    func isMain(_ p: ViewerProfile) -> Bool { p.id == mainProfileID }
    var mainSource: PlaylistSource? { playlists.first { $0.id == mainSourceID } ?? playlists.first }

    /// Sleutel per profiel ("favorites.v1.<profiel>")
    private func pk(_ base: String) -> String { activeProfileID.map { "\(base).\($0.uuidString)" } ?? base }
    /// Lezen per profiel; bestaat die nog niet, dan de gegevens van vóór de profielen (eenmalige overname)
    private func scoped<T: Decodable>(_ t: T.Type, _ base: String) -> T? {
        if let v = decode(t, pk(base)) { return v }
        // alleen het hoofdaccount neemt de gegevens van vóór de profielen over; nieuwe profielen beginnen leeg
        return (activeProfileID == nil || activeProfileID == mainProfileID) ? decode(t, base) : nil
    }

    private func loadProfileData() {
        assign(\.favorites, scoped(Set<String>.self, K.favorites) ?? [])
        assign(\.myList, scoped(Set<String>.self, K.myList) ?? [])
        assign(\.localWatched, scoped(Set<String>.self, K.watched) ?? [])
        assign(\.recentChannels, scoped([String].self, K.recent) ?? [])
        assign(\.history, scoped([HistoryEntry].self, K.history) ?? [])
        // build 171: alleen per profiel (geen gegevens van vóór de profielen)
        assign(\.hiddenChannels, decode(Set<String>.self, pk(K.hiddenChannels)) ?? [])
        assign(\.pinnedCategories, decode(Set<String>.self, pk(K.pinnedCategories)) ?? [])
        assign(\.blockedTitles, decode(Set<String>.self, pk(K.blockedTitles)) ?? [])
        assign(\.favoriteTeams, decode(Set<String>.self, pk(K.favoriteTeams)) ?? [])
        assign(\.favoriteCompetitions, decode(Set<String>.self, pk(K.favoriteCompetitions)) ?? [])
        assign(\.sportMuted, decode(Set<String>.self, pk(K.sportMuted)) ?? [])
        assign(\.lockedChannels, decode(Set<String>.self, pk(K.lockedChannels)) ?? [])
        assign(\.lockedTitles, decode(Set<String>.self, pk(K.lockedTitles)) ?? [])
    }

    /// Build 171: de drie sets per profiel
    enum ProfileSet171: String, CaseIterable {
        case hiddenChannels, pinnedCategories, blockedTitles
        /// build 172 (Sport)
        case favoriteTeams, favoriteCompetitions, sportMuted
        /// build 176: vergrendelen met pincode
        case lockedChannels, lockedTitles
    }

    private static func key171(_ f: ProfileSet171) -> String {
        switch f {
        case .hiddenChannels: return K.hiddenChannels
        case .pinnedCategories: return K.pinnedCategories
        case .blockedTitles: return K.blockedTitles
        case .favoriteTeams: return K.favoriteTeams
        case .favoriteCompetitions: return K.favoriteCompetitions
        case .sportMuted: return K.sportMuted
        case .lockedChannels: return K.lockedChannels
        case .lockedTitles: return K.lockedTitles
        }
    }

    /// Build 171: de set van een profiel (nil = het actieve)
    func profileSet(_ f: ProfileSet171, profile: UUID? = nil) -> Set<String> {
        let id = profile ?? activeProfileID
        if id == nil || id == activeProfileID {
            switch f {
            case .hiddenChannels: return hiddenChannels
            case .pinnedCategories: return pinnedCategories
            case .blockedTitles: return blockedTitles
            case .favoriteTeams: return favoriteTeams
            case .favoriteCompetitions: return favoriteCompetitions
            case .sportMuted: return sportMuted
            case .lockedChannels: return lockedChannels
            case .lockedTitles: return lockedTitles
            }
        }
        return decode(Set<String>.self, "\(Self.key171(f)).\(id!.uuidString)") ?? []
    }

    /// Build 171: sleutels toevoegen of (in alle schrijfwijzen) weghalen, voor het actieve profiel of een ander
    /// (de ouder voor een kinderprofiel). Gaat via StateSync naar `profile.<id>`.
    func updateProfileSet(_ f: ProfileSet171, profile: UUID? = nil, insert: Set<String> = [], remove: Set<String> = []) {
        guard let id = profile ?? activeProfileID ?? mainProfileID else { return }
        var set = profileSet(f, profile: id)
        set.subtract(remove)
        set.formUnion(insert)
        guard set != profileSet(f, profile: id) else { return }
        write(set, "\(Self.key171(f)).\(id.uuidString)")
        if id == activeProfileID || activeProfileID == nil {
            switch f {
            case .hiddenChannels: hiddenChannels = set
            case .pinnedCategories: pinnedCategories = set
            case .blockedTitles: blockedTitles = set
            case .favoriteTeams: favoriteTeams = set
            case .favoriteCompetitions: favoriteCompetitions = set
            case .sportMuted: sportMuted = set
            case .lockedChannels: lockedChannels = set
            case .lockedTitles: lockedTitles = set
            }
        }
        stateEdited.send((id, .profile))
    }

    /// Build 140: verborgen categorieën van het account (alleen lokaal bewaard; de account-sync brengt ze mee).
    private func loadAccountCategories() {
        let set = (local.data(forKey: K.accountCategories)).flatMap { try? JSONDecoder().decode(Set<String>.self, from: $0) } ?? []
        assign(\.hiddenCategories, set)
    }

    private func saveAccountCategories() {
        guard !Screenshots.isActive, let d = try? JSONEncoder().encode(hiddenCategories) else { return }
        local.set(d, forKey: K.accountCategories)
    }

    /// Bestaande afspeellijsten (vroeger = profielen) omzetten naar kijkprofielen.
    private func migrateToProfiles() {
        guard profiles.isEmpty, !playlists.isEmpty, data(K.profiles) == nil else { return }
        var photosCopy = photos
        profiles = playlists.map { p in
            let prof = ViewerProfile(name: p.name, avatar: p.avatar, ageLimit: p.ageLimit)
            if let ph = photos[p.id] { photosCopy[prof.id] = ph }
            return prof
        }
        photos = photosCopy
        write(photos, K.photos)
        write(profiles, K.profiles)
        mainProfileIDStored = profiles.first?.id
        write(mainProfileIDStored, K.mainProfile)
        let last = UserDefaults.standard.string(forKey: "lastPlaylistID").flatMap(UUID.init)
        mainSourceID = playlists.first { $0.id == last }?.id ?? playlists.first?.id
        write(mainSourceID, K.mainSource)
    }

    func selectProfile(_ p: ViewerProfile) {
        // App Store-screenshots: alleen het profiel kiezen, de demo-gegevens blijven staan (niets lezen of opslaan)
        if Screenshots.isActive {
            activeProfileID = p.id
            applyActiveAccent()
            return
        }
        // build 91: het hoofdprofiel verlaten → zijn huidige kijkvoorkeuren vastleggen; anders neemt het bij terugkeer
        // de voorkeuren van het andere profiel over (lege velden = de globale waarden, die dat profiel heeft overschreven)
        if let cur = activeProfile, isMain(cur), p.id != cur.id {
            var m = cur
            if m.effectiveSubtitleMode == nil { m.subtitleMode = TrackPreferences.subtitleMode.rawValue }
            if m.streamSubtitleLanguage == nil { m.streamSubtitleLanguage = TrackPreferences.subtitle == "off" ? "" : TrackPreferences.subtitle }
            if m.audioLanguage == nil { m.audioLanguage = TrackPreferences.audio }
            if m.subtitleLanguage == nil { m.subtitleLanguage = OpenSubtitles.shared.defaultLanguage }
            if m != cur { upsertProfile(m) }
        }
        activeProfileID = p.id
        UserDefaults.standard.set(p.id.uuidString, forKey: "activeProfileID")
        applyPreferences(of: p)
        applyActiveAccent()
        loadProfileData()
        progress = scoped([String: ProgressEntry].self, K.progress) ?? [:]
    }

    /// Kijkvoorkeuren van dit profiel actief maken (automatische ondertitels, talen).
    private func applyPreferences(of p: ViewerProfile) {
        let d = UserDefaults.standard
        let fresh = !isMain(p)   // nieuw/ander profiel zonder eigen keuze → standaardwaarden, niet die van een ander
        if let v = p.autoSubtitles { d.set(v, forKey: "autoSubtitles") } else if fresh { d.set(false, forKey: "autoSubtitles") }
        // build 59: ondertitels automatisch (uit / wanneer nodig / altijd)
        if let v = p.effectiveSubtitleMode { d.set(v, forKey: TrackPreferences.subtitleModeKey) }
        // oud "off" als ondertiteltaal zonder gekozen modus = automatisch uit
        else if p.streamSubtitleLanguage == "off" { d.set(TrackPreferences.SubtitleMode.off.rawValue, forKey: TrackPreferences.subtitleModeKey) }
        else if fresh { d.set(TrackPreferences.SubtitleMode.whenNeeded.rawValue, forKey: TrackPreferences.subtitleModeKey) }
        if let v = p.audioLanguage { d.set(v, forKey: TrackPreferences.audioKey) } else if fresh { d.set("", forKey: TrackPreferences.audioKey) }
        if let v = p.streamSubtitleLanguage { d.set(v, forKey: TrackPreferences.subtitleKey) } else if fresh { d.set("", forKey: TrackPreferences.subtitleKey) }
        if let v = p.subtitleLanguage { OpenSubtitles.shared.defaultLanguage = v }
        else if fresh { OpenSubtitles.shared.defaultLanguage = String(Localizer.shared.language.prefix(2)) }
    }

    /// Kijkvoorkeur van het actieve profiel opslaan.
    func updateActivePreferences(_ change: (inout ViewerProfile) -> Void) {
        guard var p = activeProfile else { return }
        let old = p
        change(&p)
        // build 91: niets veranderd (bijv. een waarde die net uit de sync of een profielwissel kwam) → niet opnieuw uploaden
        guard p != old else { return }
        upsertProfile(p)
    }

    func upsertProfile(_ p: ViewerProfile) {
        if let i = profiles.firstIndex(where: { $0.id == p.id }) { profiles[i] = p } else { profiles.append(p) }
        write(profiles, K.profiles)
        if p.id == activeProfileID { applyActiveAccent() }
        edited(.prefs)
    }

    // MARK: accentkleur per profiel (build 54)

    /// De accentkleur van het actieve profiel actief maken (de app tekent dan meteen opnieuw, zie BingrApp).
    /// Zonder actief profiel ("Wie kijkt er?") blijft de laatste kleur staan.
    func applyActiveAccent() {
        guard let p = activeProfile else { return }
        let v = AccentChoice.of(p).rawValue
        if local.string(forKey: AccentChoice.key) != v { local.set(v, forKey: AccentChoice.key) }
    }

    /// Eenmalige migratie: de oude kleur van het account (`settings.shared.accentColor`, build 52/53) naar elk
    /// profiel zonder eigen `accentColor`, zodat niemands kleur verandert. Daarna wordt de oude kleur niet meer gelezen.
    /// Zonder bekende oude kleur gebeurt er nog niets (die kan later via de account binnenkomen).
    func migrateLegacyAccent() {
        guard !local.bool(forKey: AccentChoice.migratedKey) else { return }
        guard let legacy = AccentChoice.legacy, !profiles.isEmpty else { return }
        var changed = false
        for i in profiles.indices where profiles[i].accentColor == nil {
            profiles[i].accentColor = legacy.rawValue
            changed = true
        }
        if changed { write(profiles, K.profiles) }
        local.set(true, forKey: AccentChoice.migratedKey)
        applyActiveAccent()
    }

    /// Profiel op dít apparaat verwijderd: ProfileSync zet er een tombstone voor in de Bingr-account
    /// (zie "Profielen volledig synchroniseren (build 41)" in docs/ACCOUNT.md).
    let profileDeleted = PassthroughSubject<UUID, Never>()

    func deleteProfile(_ p: ViewerProfile) {
        guard !isMain(p) else { return }   // het hoofdaccount blijft altijd bestaan
        profiles.removeAll { $0.id == p.id }
        write(profiles, K.profiles)
        setPhoto(nil, for: p.id)
        purgeProfileData(p.id)
        if activeProfileID == p.id { activeProfileID = nil; UserDefaults.standard.removeObject(forKey: "activeProfileID") }
        profileDeleted.send(p.id)
    }

    /// De lokale gegevens van een (verwijderd) profiel wissen: lijsten, voortgang, geschiedenis en pincode.
    func purgeProfileData(_ id: UUID) {
        guard id != mainProfileID else { return }
        for base in [K.favorites, K.myList, K.watched, K.recent, K.history, K.progress, K.categories] {
            let key = "\(base).\(id.uuidString)"
            kv.removeObject(forKey: key)
            local.removeObject(forKey: key)
        }
        kv.synchronize()
        if Keychain.get("profile.\(id.uuidString).pin") != nil { Keychain.set(nil, for: "profile.\(id.uuidString).pin") }
        // collecties van dit profiel (build 54)
        if collections.contains(where: { $0.owner == id }) {
            collections.removeAll { $0.owner == id }
            write(collections, K.collections)
        }
        // en zijn herinneringen
        purgeReminders(of: id)
    }

    /// Profielen uit de Bingr-account overnemen (importeren/samenvoegen, zie ProfileSync).
    /// `mainID` nil = het huidige hoofdprofiel houden.
    func replaceProfiles(_ list: [ViewerProfile], mainID: UUID?) {
        let removed = profiles.filter { old in !list.contains { $0.id == old.id } }
        // gelijke waarden niet opnieuw publiceren (elke sync-ronde liet anders alle schermen opnieuw tekenen)
        assign(\.profiles, list)
        write(profiles, K.profiles)
        if let mainID {
            assign(\.mainProfileIDStored, mainID)
            write(mainProfileIDStored, K.mainProfile)
        }
        for p in removed where photos[p.id] != nil { setSyncedPhoto(nil, for: p.id) }
        if let a = activeProfileID, !list.contains(where: { $0.id == a }) {
            activeProfileID = nil
            UserDefaults.standard.removeObject(forKey: "activeProfileID")
        }
        applyActiveAccent()   // kleur van het actieve profiel kan op een ander apparaat gewijzigd zijn
    }

    func setMainSource(_ id: UUID) {
        assign(\.mainSourceID, id)
        write(mainSourceID, K.mainSource)
    }

    /// Build 144: geen iCloud KV meer (alles via de Bingr-account, zonder account alleen dit apparaat). `kv` is een lege
    /// stand-in, zodat de bestaande code niets meer naar iCloud schrijft of eruit leest; de eenmalige overname van wat er
    /// alleen in iCloud stond, doet `importFromICloudOnce` (op de achtergrond, na het eerste beeld).
    private let kv = NoCloudKV()
    /// build 158: grote gegevens in bestanden, kleine in UserDefaults (op tvOS mag UserDefaults samen hooguit 1 MB)
    private let local = BigDefaults.shared
    private var observer: NSObjectProtocol?

    private enum K {
        static let playlists = "playlists.v1", favorites = "favorites.v1", myList = "mylist.v1",
                   progress = "progress.v1", watched = "watched.v1", recent = "recent.v1",
                   custom = "custom.v1", parental = "parental.v1", reminders = "reminders.v1",
                   photos = "photos.v1", history = "history.v1",
                   profiles = "profiles.v1", mainSource = "mainsource.v1", mainProfile = "mainprofile.v1",
                   collections = "collections.v1", homeLayout = "homelayout.v1",
                   categories = "categories.v1", accountCategories = "categories.account.v140",
                   hiddenChannels = "hiddenchannels.v171", pinnedCategories = "pinnedcategories.v171",
                   blockedTitles = "blockedtitles.v171",
                   favoriteTeams = "favoriteteams.v172", favoriteCompetitions = "favoritecompetitions.v172",
                   sportMuted = "sportmuted.v172",
                   lockedChannels = "lockedchannels.v176", lockedTitles = "lockedtitles.v176"
    }

    private init() {
        // App Store-screenshots: niets uit iCloud of van dit apparaat lezen (de demo zet zijn eigen gegevens)
        if Screenshots.isActive { return }
        // build 144: geen iCloud-melding meer volgen (geen iCloud KV)
        load(mergeProgress: false)
    }

    // MARK: laden / opslaan

    private func data(_ key: String) -> Data? {
        // build 97: met een Bingr-account staan voortgang, geschiedenis en foto's alleen lokaal (de account-sync
        // brengt ze mee); een oude of andermans kopie in iCloud KV dan niet lezen
        if accountCarriesBulk && Self.isBulkKey(key) { return local.data(forKey: key) }
        // build 140: met een Bingr-account ook Mijn lijst, favorieten, bekeken, recente zenders en categorieën alleen
        // lokaal lezen. Een ander apparaat zette anders via iCloud KV zijn (oudere) hele lijst over de lokale heen
        // (de laatste schrijver wint per sleutel): een net toegevoegd item verdween dan weer uit Mijn lijst, en de
        // volgende sync-ronde legde dat vast als verwijdering. De account-sync voegt per item samen.
        if accountCarriesBulk && Self.isListKey(key) { return local.data(forKey: key) }
        return kv.data(forKey: key) ?? local.data(forKey: key)
    }

    private func write<T: Encodable>(_ value: T, _ key: String) {
        guard !Screenshots.isActive else { return }   // screenshotmodus: nooit opslaan (ook niet in iCloud)
        // build 141: adressen met inloggegevens (M3U/EPG) in de sleutelhanger, niet in iCloud KV
        let encoded: Data?
        if key == K.playlists, let list = value as? [PlaylistSource] {
            // build 144: volledige adressen alleen op dit apparaat (UserDefaults, geen iCloud); niets meer naar de sleutelhanger
            encoded = try? JSONEncoder().encode(list)
        } else {
            encoded = try? JSONEncoder().encode(value)
        }
        guard let d = encoded else { return }
        local.set(d, forKey: key)
        if accountCarriesBulk && Self.isBulkKey(key) {
            // build 97: niet (meer) in iCloud KV (max 1 MB); een oude kopie opruimen
            if kv.object(forKey: key) != nil { kv.removeObject(forKey: key); kv.synchronize() }
        } else if accountCarriesBulk && Self.isListKey(key) {
            // build 140: lijsten gaan met een account alleen via de account-sync (zie `data(_:)`)
        } else if key == K.photos, let photos = value as? [UUID: Data] {
            // build 97: zonder account geen grote foto's in iCloud KV (lokaal blijven ze bewaard)
            let small = photos.filter { $0.value.count <= Self.maxCloudPhotoBytes }
            if let sd = try? JSONEncoder().encode(small) { kv.set(sd, forKey: key) }
            kv.synchronize()
        } else {
            kv.set(d, forKey: key)
            kv.synchronize()
        }
        touchLastSync()
    }

    // MARK: adressen met inloggegevens (build 141)
    //
    // Een M3U- of EPG-adres met inloggegevens (`get.php?username=…&password=…`, `user:pass@host`, token) staat in de
    // iCloud-sleutelhanger (synchroniseerbaar, end-to-end versleuteld) onder `source.<id>.m3uURL` / `.epgURL`. In
    // iCloud KV en UserDefaults staat dan alleen `keychainURLMarker`. Bewust een eigen voorvoegsel (niet
    // `playlist.<id>.`): SourceSync beheert die geheimen en zou onbekende sleutels weghalen. Niets gaat verloren:
    // ontbreekt de sleutelhanger-waarde (nog niet gesynchroniseerd), dan blijft het adres dat al in het geheugen stond.

    nonisolated static let keychainURLMarker = "bingr-keychain:"
    nonisolated static func secretURLKeys(_ id: UUID) -> (m3u: String, epg: String) {
        ("source.\(id.uuidString).m3uURL", "source.\(id.uuidString).epgURL")
    }
    /// Laatst bekende sleutelhanger-waarden (minder trage sleutelhanger-aanroepen op de hoofdthread)
    private var secretURLCache: [String: String] = [:]

    /// Bevat dit adres inloggegevens?
    nonisolated static func urlHasCredentials(_ s: String) -> Bool {
        guard !s.isEmpty, !s.hasPrefix(keychainURLMarker), let c = URLComponents(string: s.trimmingCharacters(in: .whitespaces)) else { return false }
        if c.user != nil || c.password != nil { return true }
        let names: Set<String> = ["username", "user", "password", "pass", "pwd", "passwd", "token", "key", "apikey", "api_key",
                                  "auth", "access_token", "mac"]
        return c.queryItems?.contains { names.contains($0.name.lowercased()) && !($0.value ?? "").isEmpty } ?? false
    }

    /// Synchroniseerbare sleutelhanger, anders de kopie op dit apparaat (iCloud-sleutelhanger uit of nog niet binnen).
    private func keychainURL(_ key: String) -> String? {
        if let v = secretURLCache[key] { return v }
        let v = Keychain.get(key) ?? Keychain.getLocalOnly(key)
        if let v { secretURLCache[key] = v }
        return v
    }

    private func storeKeychainURL(_ value: String?, _ key: String) {
        if let value, !value.isEmpty {
            guard secretURLCache[key] != value else { return }
            if Keychain.get(key) != value { Keychain.set(value, for: key) }
            if Keychain.getLocalOnly(key) != value { Keychain.setLocalOnly(value, for: key) }
            secretURLCache[key] = value
        } else if secretURLCache[key] != nil || Keychain.get(key) != nil || Keychain.getLocalOnly(key) != nil {
            Keychain.set(nil, for: key); Keychain.setLocalOnly(nil, for: key); secretURLCache[key] = nil
        }
    }

    /// Oude, volledige kopie op dit apparaat (UserDefaults van een build vóór 141), als laatste terugval.
    private func legacyLocalURLs() -> [UUID: (m3u: String, epg: String)] {
        guard let d = local.data(forKey: K.playlists), let list = try? JSONDecoder().decode([PlaylistSource].self, from: d) else { return [:] }
        return Dictionary(list.map { ($0.id, ($0.m3uURL, $0.epgURL)) }, uniquingKeysWith: { a, _ in a })
    }

    /// Kopie voor iCloud KV/UserDefaults: adressen met inloggegevens naar de sleutelhanger, in de kopie een verwijzing.
    private func sealSecretURLs(_ list: [PlaylistSource]) -> [PlaylistSource] {
        list.map { p in
            var p = p
            let k = Self.secretURLKeys(p.id)
            if p.m3uURL.hasPrefix(Self.keychainURLMarker) {
                // geen adres in het geheugen (sleutelhanger nog niet binnen): verwijzing laten staan
            } else if Self.urlHasCredentials(p.m3uURL) {
                storeKeychainURL(p.m3uURL, k.m3u); p.m3uURL = Self.keychainURLMarker
            } else { storeKeychainURL(nil, k.m3u) }
            if p.epgURL.hasPrefix(Self.keychainURLMarker) {
            } else if Self.urlHasCredentials(p.epgURL) {
                storeKeychainURL(p.epgURL, k.epg); p.epgURL = Self.keychainURLMarker
            } else { storeKeychainURL(nil, k.epg) }
            return p
        }
    }

    /// Verwijzingen vervangen door het adres uit de sleutelhanger. `reseal`: er stond nog een volledig adres met
    /// inloggegevens in de opslag (overzetten en opnieuw wegschrijven).
    private func unsealSecretURLs(_ list: [PlaylistSource]) -> ([PlaylistSource], reseal: Bool) {
        var reseal = false
        // een ander apparaat kan het adres in de sleutelhanger gewijzigd hebben: opnieuw lezen
        secretURLCache.removeAll()
        var legacy: [UUID: (m3u: String, epg: String)]?
        func fallback(_ id: UUID, _ m3u: Bool) -> String {
            if let c = playlists.first(where: { $0.id == id }) {
                let v = m3u ? c.m3uURL : c.epgURL
                if !v.isEmpty, !v.hasPrefix(Self.keychainURLMarker) { return v }
            }
            if legacy == nil { legacy = legacyLocalURLs() }
            let v = legacy?[id].map { m3u ? $0.m3u : $0.epg } ?? ""
            return v.hasPrefix(Self.keychainURLMarker) ? "" : v
        }
        let out = list.map { p in
            var p = p
            let k = Self.secretURLKeys(p.id)
            // build 144: geen adres gevonden (de overzetting uit de sleutelhanger loopt nog): de verwijzing laten staan,
            // nooit een leeg adres (dat zou de sync als "adres gewist" zien); `secretsMigrated` vult het later in
            if p.m3uURL.hasPrefix(Self.keychainURLMarker) {
                let v = keychainURL(k.m3u) ?? fallback(p.id, true)
                if !v.isEmpty { p.m3uURL = v; reseal = true }
            }
            if p.epgURL.hasPrefix(Self.keychainURLMarker) {
                let v = keychainURL(k.epg) ?? fallback(p.id, false)
                if !v.isEmpty { p.epgURL = v; reseal = true }
            }
            return p
        }
        return (out, reseal)
    }

    /// Build 144: de overzetting uit de sleutelhanger is klaar: adressen die nog een verwijzing waren invullen.
    func secretsMigrated() {
        guard !Screenshots.isActive, playlists.contains(where: { $0.m3uURL.hasPrefix(Self.keychainURLMarker) || $0.epgURL.hasPrefix(Self.keychainURLMarker) }) else { return }
        let (list, changed) = unsealSecretURLs(playlists)
        guard changed else { return }
        assign(\.playlists, list)
        write(playlists, K.playlists)
    }

    /// Build 144: eenmalig wat alleen in iCloud KV stond (bijv. door een ander apparaat zonder account) naar dit apparaat,
    /// op de achtergrond na het eerste beeld; daarna wordt iCloud KV niet meer gebruikt. Fouten: overslaan.
    /// build 158: geen iCloud KV meer, ook niet eenmalig (gaf bij de start "SyncedDefaults … No account"). Blijft als lege
    /// functie bestaan; de vlag van build 144 wordt gezet.
    nonisolated static func importFromICloudOnce() {
        UserDefaults.standard.set(true, forKey: "icloud.imported.v144")
    }

    // MARK: grootte van iCloud KV (build 97)

    private static let log = Logger(subsystem: "nl.lrvdlinden.bingr", category: "icloud")
    /// build 97: zonder account: maximaal zoveel voortgang en geschiedenis per profiel, foto's tot 64 KB in iCloud KV
    static let maxCloudProgress = 100
    static let maxCloudHistory = 100
    static let maxCloudPhotoBytes = 64 * 1024

    /// build 97: ingelogd bij een Bingr-account: voortgang, geschiedenis en foto's gaan via de account-sync,
    /// niet via iCloud KV
    private var accountCarriesBulk: Bool { Secrets.accountsConfigured && AccountService.shared.isSignedIn }

    /// Build 140: lijsten per profiel (Mijn lijst, favorieten, bekeken, recente zenders, categorieën van build 128)
    private static func isListKey(_ key: String) -> Bool {
        [K.myList, K.favorites, K.watched, K.recent, K.categories, K.hiddenChannels, K.pinnedCategories, K.blockedTitles,
         K.favoriteTeams, K.favoriteCompetitions, K.sportMuted, K.lockedChannels, K.lockedTitles].contains { key == $0 || key.hasPrefix($0 + ".") }
    }

    /// Voortgang, geschiedenis (per profiel) en foto's
    private static func isBulkKey(_ key: String) -> Bool {
        [K.progress, K.history, K.photos].contains { key == $0 || key.hasPrefix($0 + ".") }
    }

    /// Foto's: zonder account de kleine uit iCloud, aangevuld met de grote die alleen lokaal staan (build 97).
    private func loadPhotos() -> [UUID: Data] {
        func dec(_ d: Data?) -> [UUID: Data]? { d.flatMap { try? JSONDecoder().decode([UUID: Data].self, from: $0) } }
        let localAll = dec(local.data(forKey: K.photos))
        if accountCarriesBulk { return localAll ?? [:] }
        guard var cloud = dec(kv.data(forKey: K.photos)) else { return localAll ?? [:] }
        for (id, d) in localAll ?? [:] where cloud[id] == nil && d.count > Self.maxCloudPhotoBytes { cloud[id] = d }
        return cloud
    }

    /// build 97: iCloud KV meldt dat de 1 MB vol is: het oudste van voortgang en geschiedenis weghalen en grote
    /// foto's uit iCloud halen (lokaal blijft alles staan).
    private func trimCloudForQuota() {
        Self.log.error("iCloud KV quota violation: trimming progress, history and photos")
        let keep = 50
        for key in kv.dictionaryRepresentation.keys {
            if key == K.progress || key.hasPrefix(K.progress + "."),
               let d = kv.data(forKey: key), let p = try? JSONDecoder().decode([String: ProgressEntry].self, from: d) {
                let newest = p.sorted { $0.value.updated > $1.value.updated }.prefix(keep)
                let trimmed = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
                if let e = try? JSONEncoder().encode(trimmed) { kv.set(e, forKey: key) }
            } else if key == K.history || key.hasPrefix(K.history + "."),
                      let d = kv.data(forKey: key), let h = try? JSONDecoder().decode([HistoryEntry].self, from: d) {
                let newest = Array(h.sorted { $0.date > $1.date }.prefix(keep))
                if let e = try? JSONEncoder().encode(newest) { kv.set(e, forKey: key) }
            } else if key == K.photos, let d = kv.data(forKey: key),
                      let ph = try? JSONDecoder().decode([UUID: Data].self, from: d) {
                let small = ph.filter { $0.value.count <= Self.maxCloudPhotoBytes / 2 }
                if let e = try? JSONEncoder().encode(small) { kv.set(e, forKey: key) }
            }
        }
        kv.synchronize()
    }

    /// "Laatst gesynchroniseerd" toont alleen uren en minuten: niet bij elke opslag (bijv. voortgang tijdens het
    /// kijken) publiceren, want dat laat elk scherm dat de store volgt opnieuw tekenen.
    private func touchLastSync() {
        let now = Date()
        if let l = lastSync, Calendar.current.isDate(l, equalTo: now, toGranularity: .minute) { return }
        lastSync = now
    }

    /// Alleen toewijzen als de waarde echt anders is: elke toewijzing aan een @Published-eigenschap (ook een gelijke)
    /// laat alle schermen die de store volgen opnieuw rekenen.
    private func assign<T: Equatable>(_ path: ReferenceWritableKeyPath<CloudStore, T>, _ value: T) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    private func decode<T: Decodable>(_ t: T.Type, _ key: String) -> T? {
        guard let d = data(key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    func load(mergeProgress: Bool) {
        guard !Screenshots.isActive else { return }
        // bij elke iCloud-wijziging van een ander apparaat: alleen wat echt veranderd is opnieuw publiceren
        // build 141: M3U/EPG-adressen met inloggegevens komen uit de sleutelhanger; staat er nog een volledig adres in
        // iCloud KV (oudere versie of ander apparaat), dan gaat dat naar de sleutelhanger en KV krijgt een verwijzing
        let (loaded, reseal) = unsealSecretURLs(decode([PlaylistSource].self, K.playlists) ?? [])
        assign(\.playlists, loaded)
        if reseal { write(playlists, K.playlists) }
        assign(\.profiles, decode([ViewerProfile].self, K.profiles) ?? [])
        assign(\.mainSourceID, decode(UUID.self, K.mainSource))
        assign(\.mainProfileIDStored, decode(UUID.self, K.mainProfile))
        migrateToProfiles()
        loadProfileData()
        loadAccountCategories()
        // zonder Bingr-account in deze build: migraties alleen lokaal (anders na de sync, zie ProfileSync/StateSync)
        if !Secrets.accountsConfigured { migrateLegacyAccent() }
        applyActiveAccent()
        assign(\.customizations, decode([UUID: Customization].self, K.custom) ?? [:])
        assign(\.parental, decode(ParentalSettings.self, K.parental) ?? ParentalSettings())
        assign(\.photos, loadPhotos())
        assign(\.collections, decode([BingrCollection].self, K.collections) ?? collections)
        assign(\.homeLayouts, decode([String: HomeLayout].self, K.homeLayout) ?? homeLayouts)
        if !Secrets.accountsConfigured { migrateLegacyCollections() }
        // build 144: de overzetting uit de sleutelhanger/iCloud start na het eerste beeld (RootView), niet hier
        assign(\.reminders, (decode([ProgramReminder].self, K.reminders) ?? []).filter { $0.start > Date().addingTimeInterval(-3600) })
        let remote = scoped([String: ProgressEntry].self, K.progress) ?? [:]
        if mergeProgress {
            var merged = progress
            for (k, v) in remote where (merged[k]?.updated ?? .distantPast) < v.updated { merged[k] = v }
            assign(\.progress, merged)
        } else {
            assign(\.progress, remote)
        }
        touchLastSync()
    }

    /// App Store-screenshots (ScreenshotMode.swift): demo-gegevens alleen in het geheugen.
    func applyScreenshotDemo(_ d: ScreenshotStoreData) {
        guard Screenshots.isActive else { return }
        playlists = d.playlists
        profiles = d.profiles
        mainSourceID = d.playlists.first?.id
        mainProfileIDStored = d.mainProfile
        activeProfileID = d.active
        favorites = d.favorites
        myList = d.myList
        progress = d.progress
        localWatched = d.watched
        recentChannels = d.recent
        customizations = d.customizations
        homeLayouts = d.homeLayouts
        lastSync = d.lastSync
    }

    // MARK: playlists

    func upsert(_ p: PlaylistSource) {
        var p = p; p.updatedAt = Date()
        if let i = playlists.firstIndex(where: { $0.id == p.id }) { playlists[i] = p } else { playlists.append(p) }
        write(playlists, K.playlists)
        // eerste server: meteen hoofdserver, en een eerste profiel als er nog geen is
        if mainSourceID == nil || !playlists.contains(where: { $0.id == mainSourceID }) { setMainSource(p.id) }
        if profiles.isEmpty {
            let main = ViewerProfile(name: p.name, avatar: p.avatar)
            upsertProfile(main)
            mainProfileIDStored = main.id
            write(mainProfileIDStored, K.mainProfile)
            if activeProfileID == nil { selectProfile(main) }
        }
    }

    /// Eigen foto gekozen, gewijzigd of verwijderd op dít apparaat (niet via iCloud of de account-sync).
    /// ProfileSync uploadt of verwijdert hem dan in de Bingr-account.
    let photoEdited = PassthroughSubject<UUID, Never>()

    func setPhoto(_ data: Data?, for playlist: UUID) {
        photos[playlist] = data
        write(photos, K.photos)
        photoEdited.send(playlist)
    }

    /// Foto uit de Bingr-account toepassen (gaat ook via iCloud, maar telt niet als eigen wijziging).
    func setSyncedPhoto(_ data: Data?, for profile: UUID) {
        guard photos[profile] != data else { return }
        photos[profile] = data
        write(photos, K.photos)
    }

    /// Server op dít apparaat verwijderd: SourceSync zet er een tombstone voor in de Bingr-account
    /// (zie "Servers en afspeellijsten via het account (build 43)" in docs/ACCOUNT.md).
    let sourceDeleted = PassthroughSubject<UUID, Never>()

    func delete(_ p: PlaylistSource) {
        removeSource(p.id)
        sourceDeleted.send(p.id)
    }

    /// Server lokaal verwijderen, met zijn aanpassingen, wachtwoorden/tokens en cache (zonder tombstone).
    func removeSource(_ id: UUID) {
        let old = playlists.first { $0.id == id }
        playlists.removeAll { $0.id == id }
        if mainSourceID == id { mainSourceID = playlists.first?.id; write(mainSourceID, K.mainSource) }
        if customizations[id] != nil { customizations[id] = nil; write(customizations, K.custom) }
        if photos[id] != nil { setPhoto(nil, for: id) }
        let prefix = Self.secretPrefix(id)
        let pl = parental.lockedGroups.filter { $0.hasPrefix(id.uuidString + "|") }
        if !pl.isEmpty { updateParental { $0.lockedGroups.subtract(pl) } }
        let urlKeys = Self.secretURLKeys(id)
        secretURLCache[urlKeys.m3u] = nil; secretURLCache[urlKeys.epg] = nil
        DispatchQueue.global(qos: .utility).async {
            for k in Keychain.keys(withPrefix: prefix) { Keychain.set(nil, for: k) }
            for k in [urlKeys.m3u, urlKeys.epg] { Keychain.set(nil, for: k); Keychain.setLocalOnly(nil, for: k) }   // build 141
        }
        if let old {
            try? FileManager.default.removeItem(at: PlaylistService.cacheURL(old))
            try? FileManager.default.removeItem(at: PlaylistService.catalogURL(old))
        }
        write(playlists, K.playlists)
        // build 128: zijn categoriekeuzes in alle profielen weg (als verwijdering, dus ook op de andere apparaten)
        purgeCategories(of: id)
    }

    /// Servers en profielen van het vorige account op dit apparaat (zie `wipeAccountData`)
    nonisolated static let foreignSourcesKey = "account.foreignSources.v1"
    nonisolated static let foreignProfilesKey = "account.foreignProfiles.v1"

    /// Voorvoegsel van alle geheime velden van een bron in de sleutelhanger: `playlist.<id>.`
    nonisolated static func secretPrefix(_ id: UUID) -> String { "playlist.\(id.uuidString)." }

    /// Servers uit de Bingr-account overnemen (importeren/samenvoegen, zie SourceSync). `updatedAt` blijft
    /// zoals gegeven. `mainID` nil = de huidige hoofdserver houden (zolang die bestaat).
    func replaceSources(_ list: [PlaylistSource], mainID: UUID?) {
        assign(\.playlists, list)
        write(playlists, K.playlists)
        if let mainID, list.contains(where: { $0.id == mainID }) {
            setMainSource(mainID)
        } else if mainSourceID == nil || !list.contains(where: { $0.id == mainSourceID }) {
            mainSourceID = list.first?.id
            write(mainSourceID, K.mainSource)
        }
        // eerste server en nog geen profiel: een hoofdprofiel (ProfileSync vervangt het als de account er heeft)
        if profiles.isEmpty, let p = list.first {
            let main = ViewerProfile(name: p.name, avatar: p.avatar)
            upsertProfile(main)
            mainProfileIDStored = main.id
            write(mainProfileIDStored, K.mainProfile)
        }
    }

    /// Aanpassingen van één bron in één keer zetten (uit de account-sync).
    func setCustomization(_ playlist: UUID, _ c: Customization?) {
        guard customizations[playlist] != c else { return }
        customizations[playlist] = c
        write(customizations, K.custom)
    }

    /// Kinderslot-groepen van één bron (`<id>|<groep>`) in één keer zetten (uit de account-sync).
    func setLockedGroups(_ playlist: UUID, _ groups: [String]) {
        let prefix = playlist.uuidString + "|"
        var set = parental.lockedGroups.filter { !$0.hasPrefix(prefix) }
        for g in groups { set.insert(prefix + g) }
        guard set != parental.lockedGroups else { return }
        updateParental { $0.lockedGroups = set }
    }

    /// Een **ander** account logt in op dit apparaat: eerst de servers, profielen en gegevens van het
    /// vorige account lokaal wissen (zie "Uitloggen" in "Servers en afspeellijsten via het account").
    func wipeAccountData() {
        let ids = playlists.map(\.id)
        let profileIDs = profiles.map(\.id)
        for p in playlists { try? FileManager.default.removeItem(at: PlaylistService.cacheURL(p)) }
        let bases = [K.favorites, K.myList, K.watched, K.recent, K.history, K.progress, K.categories]
        let keys = Set(kv.dictionaryRepresentation.keys).union(local.dictionaryRepresentation().keys)
            .filter { k in bases.contains { k == $0 || k.hasPrefix($0 + ".") } }
        for k in keys { kv.removeObject(forKey: k); local.removeObject(forKey: k) }
        playlists = []; write(playlists, K.playlists)
        secretURLCache = [:]
        profiles = []; write(profiles, K.profiles)
        mainSourceID = nil; write(mainSourceID, K.mainSource)
        mainProfileIDStored = nil; write(mainProfileIDStored, K.mainProfile)
        customizations = [:]; write(customizations, K.custom)
        parental = ParentalSettings(); write(parental, K.parental)
        reminders = []; write(reminders, K.reminders)
        photos = [:]; write(photos, K.photos)
        collections = []; write(collections, K.collections)
        homeLayouts = [:]; write(homeLayouts, K.homeLayout)
        // oude accentkleur van het vorige account niet naar de profielen van dit account kopiëren
        local.removeObject(forKey: AccentChoice.legacyKey)
        local.removeObject(forKey: AccentChoice.migratedKey)
        favorites = []; myList = []; localWatched = []; recentChannels = []; history = []; progress = [:]; hiddenCategories = []
        hiddenChannels = []; pinnedCategories = []; blockedTitles = []
        local.removeObject(forKey: K.accountCategories)
        local.removeObject(forKey: Self.accountCategoriesMigratedKey)
        activeProfileID = nil
        activePlaylistID = nil
        local.removeObject(forKey: "activeProfileID")
        local.removeObject(forKey: "lastPlaylistID")
        // iCloud kan de oude servers en profielen later terugbrengen: die horen niet bij het nieuwe account
        // en worden dan door SourceSync en ProfileSync lokaal weer gewist (niet geüpload)
        local.set(ids.map(\.uuidString), forKey: Self.foreignSourcesKey)
        local.set(profileIDs.map(\.uuidString), forKey: Self.foreignProfilesKey)
        kv.synchronize()
        DispatchQueue.global(qos: .utility).async {
            for id in ids {
                for k in Keychain.keys(withPrefix: Self.secretPrefix(id)) { Keychain.set(nil, for: k) }
                let u = Self.secretURLKeys(id)
                for k in [u.m3u, u.epg] { Keychain.set(nil, for: k); Keychain.setLocalOnly(nil, for: k) }   // build 141
            }
            for id in profileIDs { Keychain.set(nil, for: "profile.\(id.uuidString).pin") }
            Keychain.set(nil, for: "parental.pin")
        }
    }

    // MARK: overige gegevens via de Bingr-account (build 44, zie StateSync)

    /// Soort lokale wijziging, zodat StateSync weet wat er (vertraagd) naar de account moet.
    enum StateEdit { case profile, progress, prefs, reminders, settings, collections, account }
    /// Eigen wijziging op dit apparaat: (profiel-ID of nil, soort). Niet bij overnemen uit iCloud of de account.
    let stateEdited = PassthroughSubject<(UUID?, StateEdit), Never>()

    private func edited(_ kind: StateEdit) {
        stateEdited.send((activeProfileID ?? mainProfileID, kind))
    }

    /// Op dít apparaat bewust uit Verder kijken gehaald (uitgekeken of "Verwijder uit Verder kijken"): (profiel, sleutel,
    /// tijd). StateSync legt de verwijdering meteen vast (synchroon, zonder `receive(on:)`). Alleen dit telt als
    /// verwijdering van voortgang: een sleutel die lokaal ontbreekt (bijv. een onvolledige kopie op schijf) is dat niet,
    /// anders wiste een sync-ronde (zoals na "Mijn lijst") Verder kijken op alle apparaten.
    let progressCleared = PassthroughSubject<(UUID, String, Date), Never>()
    /// Idem voor de kijkgeschiedenis ("Verwijder uit geschiedenis", wissen): (profiel, id's, tijd).
    let historyRemoved = PassthroughSubject<(UUID, [String], Date), Never>()

    /// Lijsten, voortgang en geschiedenis van één profiel (ook als het niet actief is).
    struct ProfileData: Equatable {
        var favorites: Set<String> = []
        var myList: Set<String> = []
        var watched: Set<String> = []
        var recentChannels: [String] = []
        var history: [HistoryEntry] = []
        var progress: [String: ProgressEntry] = [:]
        /// Build 128: categorieën uit ("<server-id>|<categorienaam>")
        var hiddenCategories: Set<String> = []
        /// Build 171: verborgen zenders, vastgepinde categorieën en geblokkeerde titels
        var hiddenChannels: Set<String> = []
        var pinnedCategories: Set<String> = []
        var blockedTitles: Set<String> = []
        /// Build 172 (Sport): favoriete teams en competities, gedempte wedstrijden
        var favoriteTeams: Set<String> = []
        var favoriteCompetitions: Set<String> = []
        var sportMuted: Set<String> = []
        /// Build 176: vergrendeld met pincode
        var lockedChannels: Set<String> = []
        var lockedTitles: Set<String> = []
    }

    /// Gegevens van een profiel lezen. Het hoofdprofiel neemt (net als `scoped`) de gegevens van vóór de profielen over.
    func profileData(_ id: UUID) -> ProfileData {
        // het actieve profiel: wat nu in het geheugen staat (dat is altijd het nieuwste)
        if id == activeProfileID {
            // build 140: `hiddenCategories` is in het geheugen de account-set; de per-profiel-set (van oudere apps) van schijf
            return ProfileData(favorites: favorites, myList: myList, watched: localWatched,
                               recentChannels: recentChannels, history: history, progress: progress,
                               hiddenCategories: decode(Set<String>.self, "\(K.categories).\(id.uuidString)") ?? [],
                               hiddenChannels: hiddenChannels, pinnedCategories: pinnedCategories, blockedTitles: blockedTitles,
                               favoriteTeams: favoriteTeams, favoriteCompetitions: favoriteCompetitions, sportMuted: sportMuted,
                               lockedChannels: lockedChannels, lockedTitles: lockedTitles)
        }
        func read<T: Decodable>(_ t: T.Type, _ base: String) -> T? {
            if let v = decode(t, "\(base).\(id.uuidString)") { return v }
            return id == mainProfileID ? decode(t, base) : nil
        }
        return ProfileData(favorites: read(Set<String>.self, K.favorites) ?? [],
                           myList: read(Set<String>.self, K.myList) ?? [],
                           watched: read(Set<String>.self, K.watched) ?? [],
                           recentChannels: read([String].self, K.recent) ?? [],
                           history: read([HistoryEntry].self, K.history) ?? [],
                           progress: read([String: ProgressEntry].self, K.progress) ?? [:],
                           hiddenCategories: decode(Set<String>.self, "\(K.categories).\(id.uuidString)") ?? [],
                           hiddenChannels: decode(Set<String>.self, "\(K.hiddenChannels).\(id.uuidString)") ?? [],
                           pinnedCategories: decode(Set<String>.self, "\(K.pinnedCategories).\(id.uuidString)") ?? [],
                           blockedTitles: decode(Set<String>.self, "\(K.blockedTitles).\(id.uuidString)") ?? [],
                           favoriteTeams: decode(Set<String>.self, "\(K.favoriteTeams).\(id.uuidString)") ?? [],
                           favoriteCompetitions: decode(Set<String>.self, "\(K.favoriteCompetitions).\(id.uuidString)") ?? [],
                           sportMuted: decode(Set<String>.self, "\(K.sportMuted).\(id.uuidString)") ?? [],
                           lockedChannels: decode(Set<String>.self, "\(K.lockedChannels).\(id.uuidString)") ?? [],
                           lockedTitles: decode(Set<String>.self, "\(K.lockedTitles).\(id.uuidString)") ?? [])
    }

    /// Gegevens van een profiel uit de Bingr-account zetten (StateSync). Alleen wat veranderd is wordt geschreven;
    /// is het profiel actief, dan ziet de app het meteen.
    func setProfileData(_ id: UUID, _ d: ProfileData) {
        let old = profileData(id)
        guard old != d else { return }
        let suffix = ".\(id.uuidString)"
        if old.favorites != d.favorites { write(d.favorites, K.favorites + suffix) }
        if old.myList != d.myList { write(d.myList, K.myList + suffix) }
        if old.watched != d.watched { write(d.watched, K.watched + suffix) }
        if old.recentChannels != d.recentChannels { write(d.recentChannels, K.recent + suffix) }
        if old.history != d.history { write(d.history, K.history + suffix) }
        if old.progress != d.progress { write(d.progress, K.progress + suffix) }
        if old.hiddenCategories != d.hiddenCategories { write(d.hiddenCategories, K.categories + suffix) }
        if old.hiddenChannels != d.hiddenChannels { write(d.hiddenChannels, K.hiddenChannels + suffix) }
        if old.pinnedCategories != d.pinnedCategories { write(d.pinnedCategories, K.pinnedCategories + suffix) }
        if old.blockedTitles != d.blockedTitles { write(d.blockedTitles, K.blockedTitles + suffix) }
        if old.favoriteTeams != d.favoriteTeams { write(d.favoriteTeams, K.favoriteTeams + suffix) }
        if old.favoriteCompetitions != d.favoriteCompetitions { write(d.favoriteCompetitions, K.favoriteCompetitions + suffix) }
        if old.sportMuted != d.sportMuted { write(d.sportMuted, K.sportMuted + suffix) }
        if old.lockedChannels != d.lockedChannels { write(d.lockedChannels, K.lockedChannels + suffix) }
        if old.lockedTitles != d.lockedTitles { write(d.lockedTitles, K.lockedTitles + suffix) }
        if id == activeProfileID {
            // alleen wat veranderd is: anders tekent elk scherm opnieuw bij elke sync-ronde
            assign(\.favorites, d.favorites); assign(\.myList, d.myList); assign(\.localWatched, d.watched)
            assign(\.recentChannels, d.recentChannels); assign(\.history, d.history); assign(\.progress, d.progress)
            assign(\.hiddenChannels, d.hiddenChannels); assign(\.pinnedCategories, d.pinnedCategories)
            assign(\.blockedTitles, d.blockedTitles)
            assign(\.favoriteTeams, d.favoriteTeams); assign(\.favoriteCompetitions, d.favoriteCompetitions)
            assign(\.sportMuted, d.sportMuted)
            assign(\.lockedChannels, d.lockedChannels); assign(\.lockedTitles, d.lockedTitles)
        }
    }

    /// Kijkvoorkeuren van een profiel uit de account zetten; is het profiel actief, dan ook meteen toepassen.
    func setSyncedPreferences(_ id: UUID, _ change: (inout ViewerProfile) -> Void) {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        var p = profiles[i]
        change(&p)
        guard p != profiles[i] else { return }
        profiles[i] = p
        write(profiles, K.profiles)
        if id == activeProfileID { applyPreferences(of: p); applyActiveAccent() }
    }

    /// Kinderslot aan/uit en volwassenengroepen (zonder de groepen per server) uit de account zetten.
    func setSyncedParental(enabled: Bool, autoLockAdult: Bool) {
        guard parental.enabled != enabled || parental.autoLockAdult != autoLockAdult else { return }
        parental.enabled = enabled
        parental.autoLockAdult = autoLockAdult
        write(parental, K.parental)
    }

    // MARK: collecties (build 51, per profiel sinds build 54)

    /// Het profiel waarvan de collecties nu gelden: het actieve, anders het hoofdprofiel.
    var collectionOwner: UUID? { activeProfileID ?? mainProfileID }

    /// Collecties van het actieve profiel zoals de app ze toont: zonder tombstones, op volgorde. Een profiel ziet
    /// alleen zijn eigen collecties, nooit die van het hoofdprofiel of van een ander profiel. Collecties zonder
    /// eigenaar (nog niet gemigreerd, build 51–53) horen bij het hoofdprofiel (build 74).
    /// Eén keer uitgerekend bij een wijziging (niet bij elke schermverversing; Home en Live TV vragen dit per rij op).
    private(set) var activeCollections: [BingrCollection] = []
    private var activeCollectionsByID: [String: BingrCollection] = [:]

    private func refreshActiveCollections() {
        let list = computeActiveCollections()
        guard list != activeCollections else { return }
        activeCollections = list
        activeCollectionsByID = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func computeActiveCollections() -> [BingrCollection] {
        let me = collectionOwner
        let mine = collections.filter { $0.owner != nil && $0.owner == me }
        let mineIDs = Set(mine.map(\.id))   // ook tombstones: een eigen verwijdering verbergt de oude versie
        let legacy = me != nil && me == mainProfileID
            ? collections.filter { $0.owner == nil && !mineIDs.contains($0.id) } : []
        return (mine + legacy).filter { !$0.deleted }
            .sorted { $0.order != $1.order ? $0.order < $1.order : $0.name < $1.name }
    }

    func collection(_ id: String) -> BingrCollection? { activeCollectionsByID[id] }

    /// Index van de collectie van het actieve profiel. Bestaat alleen nog een oude (zonder eigenaar), dan wordt
    /// die eerst een eigen kopie van het hoofdprofiel (alleen als dat het actieve profiel is).
    private func ownedCollectionIndex(_ id: String) -> Int? {
        let me = collectionOwner
        if let i = collections.firstIndex(where: { $0.id == id && $0.owner != nil && $0.owner == me }) { return i }
        guard let me, me == mainProfileID,
              let old = collections.first(where: { $0.id == id && $0.owner == nil }) else { return nil }
        var c = old
        c.owner = me
        collections.append(c)
        return collections.count - 1
    }

    /// Nieuw of gewijzigd, voor het actieve profiel (eigen wijziging: `updatedAt` = nu). Elk profiel mag dit,
    /// ook een kinderprofiel: de inhoud komt uit de bibliotheek van dat profiel, die al op leeftijd gefilterd is.
    func upsertCollection(_ c: BingrCollection) {
        var c = c
        c.updatedAt = Date()
        c.owner = collectionOwner
        if let i = ownedCollectionIndex(c.id) {
            collections[i] = c
        } else {
            c.order = (activeCollections.map(\.order).max() ?? -1) + 1
            collections.append(c)
        }
        write(collections, K.collections)
        stateEdited.send((nil, .collections))
    }

    /// Verwijderen = tombstone (zelfde regels als bij profielen), alleen bij het actieve profiel.
    func deleteCollection(_ id: String) {
        guard let i = ownedCollectionIndex(id) else { return }
        let now = Date()
        collections[i].deleted = true
        collections[i].deletedAt = now
        collections[i].updatedAt = now
        collections[i].items = []
        write(collections, K.collections)
        stateEdited.send((nil, .collections))
    }

    /// Nieuwe volgorde (ids van boven naar beneden).
    func reorderCollections(_ ids: [String]) {
        let now = Date()
        for (n, id) in ids.enumerated() {
            guard let i = ownedCollectionIndex(id), collections[i].order != n else { continue }
            collections[i].order = n
            collections[i].updatedAt = now
        }
        write(collections, K.collections)
        stateEdited.send((nil, .collections))
    }

    func toggleInCollection(_ id: String, _ item: CollectionItem) {
        guard var c = collection(id), c.kind == .manual else { return }
        if let i = c.items.firstIndex(of: item) { c.items.remove(at: i) } else { c.items.append(item) }
        upsertCollection(c)
    }

    /// Collecties uit de Bingr-account (StateSync); telt niet als eigen wijziging.
    func replaceCollections(_ list: [BingrCollection]) {
        guard list != collections else { return }
        collections = list
        write(collections, K.collections)
    }

    /// Zonder account: oude collecties zonder eigenaar (build 51–53) gaan naar het hoofdprofiel (zelfde `id` en
    /// `updatedAt`), zodat niets verdwijnt. Met een account doet StateSync dit.
    /// Build 54–73 kopieerde ze naar élk profiel; die ongewijzigde kopieën bij andere profielen (zelfde `id` en
    /// `updatedAt` als bij het hoofdprofiel) worden verwijderd: een profiel ziet geen collecties van een ander.
    func migrateLegacyCollections() {
        guard let main = mainProfileID, !profiles.isEmpty else { return }
        let legacy = collections.filter { $0.owner == nil }
        var list = collections.filter { $0.owner != nil }
        for c in legacy where !list.contains(where: { $0.owner == main && $0.id == c.id }) {
            var copy = c
            copy.owner = main
            list.append(copy)
        }
        let mainStamps = Dictionary(list.filter { $0.owner == main }.map { ($0.id, $0.updatedAt) },
                                    uniquingKeysWith: { a, _ in a })
        list.removeAll { c in
            guard let o = c.owner, o != main, let t = mainStamps[c.id] else { return false }
            return abs(t.timeIntervalSince(c.updatedAt)) < 1
        }
        guard list != collections else { return }
        collections = list
        write(collections, K.collections)
    }

    // MARK: startscherm per profiel (build 51)

    /// Indeling van het startscherm van het actieve profiel.
    var homeLayout: HomeLayout { (activeProfileID ?? mainProfileID).flatMap { homeLayouts[$0.uuidString] } ?? HomeLayout() }

    func homeLayout(for profile: UUID) -> HomeLayout? { homeLayouts[profile.uuidString] }

    /// Eigen wijziging van het startscherm van het actieve profiel.
    func setHomeLayout(_ l: HomeLayout) {
        guard let id = activeProfileID ?? mainProfileID else { return }
        var l = l
        l.updatedAt = Date()
        homeLayouts[id.uuidString] = l
        write(homeLayouts, K.homeLayout)
        edited(.profile)
    }

    /// Startscherm uit de Bingr-account (StateSync); telt niet als eigen wijziging.
    func setSyncedHomeLayout(_ profile: UUID, _ l: HomeLayout?) {
        guard homeLayouts[profile.uuidString] != l else { return }
        homeLayouts[profile.uuidString] = l
        write(homeLayouts, K.homeLayout)
    }

    // MARK: terugkijk-correctie per zender (build 51)

    /// Minuten (−120…120) die het begintijdstip van terugkijken verschuiven; 0 = geen correctie.
    func catchupOffset(_ playlist: UUID, _ channelID: String) -> Int {
        playlists.first { $0.id == playlist }?.catchupOffsets?[channelID] ?? 0
    }

    func setCatchupOffset(_ playlist: UUID, _ channelID: String, _ minutes: Int) {
        guard var p = playlists.first(where: { $0.id == playlist }) else { return }
        let m = min(max(minutes, -120), 120)
        var offsets = p.catchupOffsets ?? [:]
        guard (offsets[channelID] ?? 0) != m else { return }
        offsets[channelID] = m == 0 ? nil : m
        p.catchupOffsets = offsets
        upsert(p)
    }

    // MARK: favorieten / mijn lijst

    func key(_ playlist: UUID, _ item: String) -> String { "\(playlist.uuidString)|\(item)" }

    /// Is `stored` de sleutel van dit item, ongeacht hoofdletters in de server-id? Deze app schrijft de id met
    /// hoofdletters (`uuidString`), web/Android/Samsung TV soms met kleine letters (server daar aangemaakt). Het
    /// item-id blijft exact. Opgeslagen sleutels blijven zoals ze zijn (oudere apps lezen ze ongewijzigd).
    static func sameKey(_ stored: String, _ playlist: UUID, _ item: String) -> Bool {
        let p = playlist.uuidString
        guard stored.count == p.count + 1 + item.count, stored.hasSuffix("|" + item) else { return false }
        return stored.prefix(p.count).caseInsensitiveCompare(p) == .orderedSame
    }
    private func keys(in set: Set<String>, _ playlist: UUID, _ item: String) -> Set<String> {
        set.filter { Self.sameKey($0, playlist, item) }
    }
    /// Build 147: twee opzoekingen (server-id in hoofdletters of kleine letters), niet meer de hele set doorlopen: dat
    /// was per tegel en per film O(n) op de hoofdthread (bijv. Mijn Bingr liep zo voor elke schermverversing door alle films).
    private func contains(_ set: Set<String>, _ playlist: UUID, _ item: String) -> Bool {
        set.contains(key(playlist, item)) || ListKeys.contains(set, playlist: playlist.uuidString, item: item)
    }

    func toggleFavorite(_ playlist: UUID, _ item: String) {
        if item.hasPrefix(Build226.idPrefix) { return }   // build 227: de vastgepinde BingrTV-zender hoort niet in de account
        // uit: alle schrijfwijzen weg (anders komt het via de andere terug); aan: in de eigen schrijfwijze
        let found = keys(in: favorites, playlist, item)
        if !found.isEmpty { favorites.subtract(found) } else { favorites.insert(key(playlist, item)) }
        write(favorites, pk(K.favorites))
        edited(.profile)
    }
    func isFavorite(_ playlist: UUID, _ item: String) -> Bool { contains(favorites, playlist, item) }

    func toggleMyList(_ playlist: UUID, _ item: String) {
        if item.hasPrefix(Build226.idPrefix) {   // build 229: BingrTV staat in de gewone Mijn lijst onder `bingrtv|bingrtv:<uuid>`
            if let u = Build226.uuid(fromID: item) { toggleBingrTVMyList(show: u) }
            return
        }
        let found = keys(in: myList, playlist, item)
        if !found.isEmpty { myList.subtract(found) } else { myList.insert(key(playlist, item)) }
        write(myList, pk(K.myList))
        edited(.profile)
    }
    func inMyList(_ playlist: UUID, _ item: String) -> Bool {
        if item.hasPrefix(Build226.idPrefix) { return Build226.uuid(fromID: item).map { inBingrTVMyList(show: $0) } ?? false }   // build 229
        return contains(myList, playlist, item)
    }

    // MARK: build 229: BingrTV in het gewone profiel (Mijn lijst, voortgang, gezien)

    func inBingrTVMyList(show: String) -> Bool { Build229.inMyList(myList, show: show) }

    func toggleBingrTVMyList(show: String) {
        let k = Build229.myListKey(show: show)
        if myList.contains(k) { myList.remove(k) } else { myList.insert(k) }
        write(myList, pk(K.myList))
        edited(.profile)
    }

    /// Voortgang en gezien van BingrTV van het actieve profiel, in de vorm van de oude lokale opslag
    func bingrTVLocalState() -> Build226.Local {
        var rows: [Build229.ProgressRow] = []
        for (k, e) in progress where belongsToActive(e.profileID) {
            guard let v = Build229.uuid(fromProgressKey: k) else { continue }
            rows.append(Build229.ProgressRow(video: v, fraction: e.fraction, position: e.position,
                                             updated: e.updated.timeIntervalSince1970, surface: e.btv?.surface))
        }
        return Build229.localState(progress: rows, watched: Array(localWatched.filter { Build229.isBingrTVKey($0) }))
    }

    /// Voortgang van een BingrTV-video bewaren (of als gezien vastleggen); schrijft naar het profiel en synchroniseert mee
    func recordBingrTV(video: String, title: String, extra: Build229.ProgressExtra, artwork: URL?, action: Build229.Record) {
        let key = Build229.progressKey(video: video)
        switch action {
        case .ignore:
            return
        case .watched:
            clearProgress(key)
            setLocalWatched(Build229.watchedKey(video: video), true)
        case let .progress(fraction, position):
            if localWatched.contains(Build229.watchedKey(video: video)) { setLocalWatched(Build229.watchedKey(video: video), false) }
            setProgress(key, ProgressEntry(fraction: fraction, position: position, updated: Date(), title: title,
                                           artwork: artwork, playlistID: nil, profileID: activeProfileID, btv: extra))
        }
    }

    /// "Gezien" voor een BingrTV-aflevering aan of uit (aan: voortgang weg)
    func setBingrTVWatched(video: String, _ watched: Bool) {
        if watched, progress[Build229.progressKey(video: video)] != nil { clearProgress(Build229.progressKey(video: video)) }
        setLocalWatched(Build229.watchedKey(video: video), watched)
    }
    /// Build 221: sleutels uit Mijn lijst halen / erbij zetten (de sync met Trakt en de knop over server-id's heen)
    func removeMyListKeys(_ keys: Set<String>) {
        guard !keys.isEmpty, !myList.isDisjoint(with: keys) else { return }
        myList.subtract(keys)
        write(myList, pk(K.myList))
        edited(.profile)
    }
    func addMyListKeys(_ keys: [String]) {
        let new = keys.filter { !myList.contains($0) }
        guard !new.isEmpty else { return }
        myList.formUnion(new)
        write(myList, pk(K.myList))
        edited(.profile)
    }
    func setMyList(_ playlist: UUID, _ item: String, _ on: Bool) {
        guard inMyList(playlist, item) != on else { return }
        toggleMyList(playlist, item)
    }

    // MARK: voortgang

    /// `profile`: build 97: het profiel dat aan het kijken was toen het afspelen begon (bijv. wisselen tijdens
    /// beeld-in-beeld); nil of het actieve profiel = zoals altijd.
    func setProgress(_ itemKey: String, _ entry: ProgressEntry, profile: UUID? = nil) {
        if let other = otherProfile(profile) {
            var d = profileData(other)
            d.progress[itemKey] = entry
            d.progress = cappedProgress(d.progress)
            setProfileData(other, d)
            stateEdited.send((other, .progress))
            return
        }
        progress[itemKey] = entry
        let capped = cappedProgress(progress)
        if capped.count != progress.count { progress = capped }
        write(progress, pk(K.progress))
        edited(.progress)
    }
    func clearProgress(_ itemKey: String, profile: UUID? = nil) {
        if let other = otherProfile(profile) {
            var d = profileData(other)
            guard d.progress[itemKey] != nil else { return }
            d.progress[itemKey] = nil
            setProfileData(other, d)
            progressCleared.send((other, itemKey, Date()))
            stateEdited.send((other, .profile))
            return
        }
        let existed = progress[itemKey] != nil
        progress[itemKey] = nil; write(progress, pk(K.progress))
        if existed, let id = activeProfileID ?? mainProfileID { progressCleared.send((id, itemKey, Date())) }
        edited(.profile)
    }

    /// build 97: een ander (bestaand) profiel dan het actieve, anders nil
    private func otherProfile(_ id: UUID?) -> UUID? {
        guard let id, id != activeProfileID, profiles.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    /// Oudste weggooien. build 97: zonder account (iCloud KV, max 1 MB) hooguit 100 per profiel.
    private func cappedProgress(_ p: [String: ProgressEntry]) -> [String: ProgressEntry] {
        let (limit, keepCount) = accountCarriesBulk ? (300, 250) : (Self.maxCloudProgress, Self.maxCloudProgress)
        guard p.count > limit else { return p }
        let keep = p.sorted { $0.value.updated > $1.value.updated }.prefix(keepCount)
        return Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
    }

    // MARK: lokaal bekeken (als Trakt niet gekoppeld is)

    /// Aflevering als gezien per serie bewaren (seizoen-aflevering), zodat het vinkje en "X GEZIEN" ook kloppen
    /// als de afleveringen pas later geladen worden. Geldt per profiel, ook zonder Trakt.
    static func episodeKey(series: String, season: Int, episode: Int) -> String { "ep:\(series)|\(season)-\(episode)" }
    func setEpisodeWatched(_ e: Episode, _ watched: Bool) {
        let k = Self.episodeKey(series: e.seriesID, season: e.season, episode: e.number)
        if watched { localWatched.insert(e.id); localWatched.insert(k) } else { localWatched.remove(e.id); localWatched.remove(k) }
        write(localWatched, pk(K.watched))
        edited(.profile)
    }
    func localWatchedCount(series id: String) -> Int { localWatchedEpisodes(series: id).count }

    /// Afleveringen ("seizoen-aflevering") die dit profiel in Bingr als gezien heeft gemarkeerd of uitkeek.
    func localWatchedEpisodes(series id: String) -> Set<String> {
        if localEpisodeIndex == nil {
            var idx: [String: Set<String>] = [:]
            for k in localWatched where k.hasPrefix("ep:") {
                guard let bar = k.lastIndex(of: "|") else { continue }
                idx[String(k[k.index(k.startIndex, offsetBy: 3)..<bar]), default: []].insert(String(k[k.index(after: bar)...]))
            }
            localEpisodeIndex = idx
        }
        return localEpisodeIndex?[id] ?? []
    }

    /// Build 154: "gezien" als inhoudssleutels (`w:e:<show>|s-e`) per show-vorm, voor het label "N bekeken"
    func contentWatchedEpisodes(forms: [String]) -> Set<String> {
        if contentEpisodeIndex == nil { contentEpisodeIndex = Self.episodeIndex(localWatched) }
        var out = Set<String>()
        // build 200: dezelfde serie op een andere server zonder (of met ander) jaar telt ook mee
        let needsScan = forms.contains { $0.hasSuffix("|0") }
        for f in Build200.expandForms(forms, known: needsScan ? (contentEpisodeIndex?.keys.map { $0 } ?? []) : []) { if let x = contentEpisodeIndex?[f] { out.formUnion(x) } }
        return out
    }

    /// `w:e:<show>|<s>-<e>` → show → {"s-e"} (de show-vorm kan zelf een "|" bevatten: `t:<norm>|<jaar>`)
    nonisolated static func episodeIndex(_ set: Set<String>) -> [String: Set<String>] {
        var idx: [String: Set<String>] = [:]
        for k in set where k.hasPrefix("w:e:") {
            guard let bar = k.lastIndex(of: "|") else { continue }
            let form = k[k.index(k.startIndex, offsetBy: 4)..<bar]
            idx[String(form), default: []].insert(String(k[k.index(after: bar)...]))
        }
        return idx
    }

    /// Build 154: de set "gezien" van een profiel (het actieve, of een ander bestaand profiel)
    func watchedSet(profile: UUID? = nil) -> Set<String> {
        if let other = otherProfile(profile) { return profileData(other).watched }
        return localWatched
    }

    /// Build 154: meerdere sleutels tegelijk (id-sleutel en inhoudssleutels), in één keer bewaard
    @discardableResult
    func setLocalWatched(keys: [String], _ watched: Bool, profile: UUID? = nil) -> Bool {
        guard !keys.isEmpty else { return false }
        if let other = otherProfile(profile) {
            var d = profileData(other)
            let before = d.watched
            if watched { d.watched.formUnion(keys) } else { d.watched.subtract(keys) }
            guard d.watched != before else { return false }
            setProfileData(other, d)
            stateEdited.send((other, .profile))
            return true
        }
        var next = localWatched
        if watched { next.formUnion(keys) } else { next.subtract(keys) }
        guard next != localWatched else { return false }
        localWatched = next
        write(localWatched, pk(K.watched))
        edited(.profile)
        return true
    }

    func setLocalWatched(_ itemKey: String, _ watched: Bool, profile: UUID? = nil) {
        // build 97: voor het profiel dat aan het kijken was (zie `setProgress`)
        if let other = otherProfile(profile) {
            var d = profileData(other)
            if watched { d.watched.insert(itemKey) } else { d.watched.remove(itemKey) }
            setProfileData(other, d)
            stateEdited.send((other, .profile))
            return
        }
        if watched { localWatched.insert(itemKey) } else { localWatched.remove(itemKey) }
        write(localWatched, pk(K.watched))
        edited(.profile)
    }

    /// Build 128: een zender uit de recente zenders halen (melding "niet gevonden")
    func removeRecentChannel(_ playlist: UUID, _ channelID: String) {
        let before = recentChannels.count
        recentChannels.removeAll { Self.sameKey($0, playlist, channelID) }
        guard recentChannels.count != before else { return }
        write(recentChannels, pk(K.recent))
        edited(.profile)
    }

    func pushRecentChannel(_ playlist: UUID, _ channelID: String) {
        let k = key(playlist, channelID)
        recentChannels.removeAll { Self.sameKey($0, playlist, channelID) }
        recentChannels.insert(k, at: 0)
        recentChannels = Array(recentChannels.prefix(20))
        write(recentChannels, pk(K.recent))
        edited(.profile)
    }

    // MARK: categorieën per account (build 140, docs/ACCOUNT.md → "Build 140"; tot build 139 per profiel)

    /// Sleutel van een categorie: server-id in kleine letters, categorienaam exact (build 140)
    static func categoryKey(_ playlist: UUID, _ group: String) -> String {
        AccountCategories.key(sid: playlist.uuidString, group: group)
    }

    /// Categorieën die op deze server uit staan voor het account (server-id hoofdletterongevoelig). Kinderprofielen
    /// gebruiken deze set niet (zie `PlaylistService.context(for:)`).
    func hiddenGroups(for playlist: UUID) -> Set<String> {
        if let c = hiddenGroupsCache[playlist] { return c }
        let out = AccountCategories.groups(hiddenCategories, sid: playlist.uuidString)
        hiddenGroupsCache[playlist] = out
        return out
    }

    func isCategoryHidden(_ playlist: UUID, _ group: String) -> Bool { hiddenGroups(for: playlist).contains(group) }

    /// Categorieën aan of uit voor het hele account. `items`: (server, categorienaam).
    func setCategories(_ items: [(UUID, String)], hidden: Bool) {
        var set = hiddenCategories
        for (pl, g) in items {
            let k = Self.categoryKey(pl, g)
            if hidden { set.insert(k) } else { set.remove(k) }
        }
        guard set != hiddenCategories else { return }
        hiddenCategories = set
        saveAccountCategories()
        stateEdited.send((mainProfileID, .account))
    }

    /// Account-set uit de Bingr-account (StateSync, section `account`).
    func setSyncedAccountCategories(_ set: Set<String>) {
        guard set != hiddenCategories else { return }
        hiddenCategories = set
        saveAccountCategories()
    }

    /// Server verwijderd: zijn categoriekeuzes weg uit de account-set (als verwijdering, dus gesynct) en, zoals sinds
    /// build 128, uit de per-profiel-sets.
    private func purgeCategories(of playlist: UUID) {
        let p = playlist.uuidString
        func strip(_ s: Set<String>) -> Set<String> {
            s.filter { k in
                guard let bar = k.firstIndex(of: "|") else { return true }
                return k[..<bar].caseInsensitiveCompare(p) != .orderedSame
            }
        }
        let account = strip(hiddenCategories)
        if account != hiddenCategories {
            hiddenCategories = account
            saveAccountCategories()
            stateEdited.send((mainProfileID, .account))
        }
        for prof in profiles {
            var d = profileData(prof.id)
            let next = strip(d.hiddenCategories)
            guard next != d.hiddenCategories else { continue }
            d.hiddenCategories = next
            setProfileData(prof.id, d)
            stateEdited.send((prof.id, .profile))
        }
    }

    nonisolated static let accountCategoriesMigratedKey = "categories.migrated.v140"
    var accountCategoriesMigrated: Bool { local.bool(forKey: Self.accountCategoriesMigratedKey) }

    /// Eenmalige migratie (build 140, per apparaat): de unie van de per-profiel-sets van alle niet-kinderprofielen naar
    /// de account-set. Geeft de toegevoegde sleutels terug (StateSync geeft ze een oude tijd, zodat een keuze die een
    /// ander apparaat al in `account` maakte voorgaat). De per-profiel-sets blijven staan (oudere apps).
    @discardableResult
    func migrateAccountCategories() -> [String] {
        guard !Screenshots.isActive, !profiles.isEmpty, !accountCategoriesMigrated else { return [] }
        local.set(true, forKey: Self.accountCategoriesMigratedKey)
        let union = AccountCategories.migrate(profiles.filter { !$0.kids }.map { profileData($0.id).hiddenCategories })
        let added = union.subtracting(hiddenCategories)
        guard !added.isEmpty else { return [] }
        hiddenCategories.formUnion(added)
        saveAccountCategories()
        return Array(added)
    }

    /// Eenmalige migratie (build 128): categorieën die tot build 127 voor het hele account per server uit stonden
    /// (`group:<naam>` in de aanpassingen van de server) gaan naar elk profiel. Per (profiel, server) één keer.
    /// Geeft per profiel de toegevoegde sleutels terug (StateSync geeft ze een oude tijd, zodat een keuze die een
    /// ander apparaat al per profiel maakte voorgaat).
    @discardableResult
    func migrateLegacyCategories() -> [UUID: [String]] {
        guard !Screenshots.isActive, !profiles.isEmpty else { return [:] }
        let doneKey = "categories.migrated.v128"
        var done = Set(local.stringArray(forKey: doneKey) ?? [])
        var added: [UUID: [String]] = [:]
        for prof in profiles {
            var d = profileData(prof.id)
            var changed = false
            for src in playlists {
                let pair = "\(prof.id.uuidString)|\(src.id.uuidString)"
                guard !done.contains(pair) else { continue }
                done.insert(pair)
                for h in customization(src.id).hidden where h.hasPrefix("group:") {
                    let g = String(h.dropFirst("group:".count))
                    guard !d.hiddenCategories.contains(where: { Self.sameKey($0, src.id, g) }) else { continue }
                    let k = "\(src.id.uuidString)|\(g)"
                    d.hiddenCategories.insert(k)
                    added[prof.id, default: []].append(k)
                    changed = true
                }
            }
            if changed { setProfileData(prof.id, d) }
        }
        local.set(Array(done).sorted(), forKey: doneKey)
        return added
    }

    // MARK: build 128: remap (één lijst over alle servers)

    /// Gegevens van een profiel na een remap zetten (telt als eigen wijziging: gaat naar de account).
    func applyRemappedProfileData(_ id: UUID, _ d: ProfileData) {
        guard d != profileData(id) else { return }
        setProfileData(id, d)
        stateEdited.send((id, .profile))
    }

    /// Collecties na een remap of het invullen van `sid` (eigen wijziging: gaat naar de account).
    func applyRemappedCollections(_ list: [BingrCollection]) {
        guard list != collections else { return }
        collections = list
        write(collections, K.collections)
        stateEdited.send((nil, .collections))
    }

    // MARK: beheren (hernoemen / verbergen / volgorde / samenvoegen)

    func customization(_ playlist: UUID) -> Customization { customizations[playlist] ?? Customization() }

    func updateCustomization(_ playlist: UUID, _ change: (inout Customization) -> Void) {
        var c = customization(playlist)
        change(&c)
        customizations[playlist] = c
        write(customizations, K.custom)
    }

    // MARK: kinderslot

    func updateParental(_ change: (inout ParentalSettings) -> Void) {
        change(&parental)
        write(parental, K.parental)
        edited(.settings)
    }

    // MARK: kijkgeschiedenis

    func addHistory(_ e: HistoryEntry) {
        // build 97: met een account hetzelfde maximum als in de account; zonder (iCloud KV, max 1 MB) 100
        let limit = accountCarriesBulk ? 500 : Self.maxCloudHistory
        // build 97: voor het profiel van de vermelding (wisselen tijdens beeld-in-beeld)
        if let other = otherProfile(e.profileID) {
            var d = profileData(other)
            d.history.removeAll { $0.itemID == e.itemID && $0.playlistID == e.playlistID }
            d.history.insert(e, at: 0)
            if d.history.count > limit { d.history = Array(d.history.prefix(limit)) }
            setProfileData(other, d)
            stateEdited.send((other, .profile))
            return
        }
        history.removeAll { $0.itemID == e.itemID && $0.playlistID == e.playlistID }
        history.insert(e, at: 0)
        if history.count > limit { history = Array(history.prefix(limit)) }
        write(history, pk(K.history))
        edited(.profile)
    }
    func removeHistory(_ e: HistoryEntry) {
        history.removeAll { $0.id == e.id }
        write(history, pk(K.history))
        // bewust verwijderd: als verwijdering vastleggen (een ontbrekende vermelding telt niet meer als verwijdering)
        if let id = activeProfileID ?? mainProfileID { historyRemoved.send((id, [e.id], Date())) }
        edited(.profile)
    }
    func clearHistory(playlist: UUID?) {
        let gone = history.filter { $0.playlistID == playlist }.map(\.id)
        history.removeAll { $0.playlistID == playlist }
        write(history, pk(K.history))
        if !gone.isEmpty, let id = activeProfileID ?? mainProfileID { historyRemoved.send((id, gone, Date())) }
        edited(.profile)
    }
    /// Kijkgeschiedenis van het actieve profiel (en de server).
    func history(for playlist: UUID?) -> [HistoryEntry] {
        history.filter { $0.playlistID == playlist && belongsToActive($0.profileID) }
    }
    /// Hoort een opgeslagen item bij het actieve profiel? Oude items zonder profiel horen bij het hoofdaccount.
    func belongsToActive(_ profile: UUID?) -> Bool {
        guard let active = activeProfileID else { return true }
        if let profile { return profile == active }
        return active == mainProfileID
    }

    // MARK: herinneringen

    func addReminder(_ r: ProgramReminder) {
        reminders.removeAll { $0.id == r.id }
        reminders.append(r)
        write(reminders, K.reminders)
        edited(.reminders)
    }
    func removeReminder(_ id: String) {
        reminders.removeAll { $0.id == id }
        write(reminders, K.reminders)
        edited(.reminders)
    }

    /// Herinneringen uit de Bingr-account in één keer zetten (StateSync); telt niet als eigen wijziging.
    func replaceReminders(_ list: [ProgramReminder]) {
        guard list != reminders else { return }
        reminders = list
        write(reminders, K.reminders)
    }
    func hasReminder(_ id: String) -> Bool { reminders.contains { $0.id == id } }

    // Herinneringen per profiel: elk profiel ziet en wijzigt alleen zijn eigen herinneringen (via de ID per profiel).
    // `reminders` bevat die van alle profielen: meldingen komen voor elk profiel, ook als een ander profiel open staat.
    // Oude herinneringen zonder profiel horen bij het hoofdprofiel.

    /// ID van de herinnering van het actieve profiel voor dit programma.
    func reminderID(channelID: String, start: Date) -> String {
        ProgramReminder.makeID(channelID: channelID, start: start, profile: activeProfileID ?? mainProfileID, main: mainProfileID)
    }
    /// Heeft het actieve profiel een herinnering voor dit programma?
    func hasReminder(channelID: String, start: Date) -> Bool { hasReminder(reminderID(channelID: channelID, start: start)) }

    /// Naam van het profiel van deze herinnering, alleen als het account meer dan één profiel heeft (voor de melding).
    func reminderProfileName(_ r: ProgramReminder) -> String? {
        guard profiles.count > 1, let id = r.owner ?? mainProfileID else { return nil }
        let name = profiles.first { $0.id == id }?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? nil : name
    }

    /// Herinneringen van een verwijderd profiel weghalen (ook de geplande meldingen); de verwijdering gaat mee naar de account.
    private func purgeReminders(of id: UUID) {
        let gone = reminders.filter { $0.owner == id }
        guard !gone.isEmpty else { return }
        reminders.removeAll { $0.owner == id }
        write(reminders, K.reminders)
        for r in gone { ReminderCenter.shared.cancelNotification(r.id) }
        edited(.reminders)
    }
}

/// Eén keer kijken: film, aflevering of zender.
struct HistoryEntry: Codable, Hashable, Identifiable {
    var id: String { "\(playlistID?.uuidString ?? "-")|\(itemID)" }
    var itemID: String
    var playlistID: UUID?
    var title: String
    var subtitle: String?
    var artwork: URL?
    var type: MediaType
    var channelID: String?
    var date: Date
    /// Van welk kijkprofiel (nil = van vóór de profielen → hoort bij het hoofdaccount)
    var profileID: UUID? = nil
}

/// Aanpassingen van de gebruiker op een afspeellijst (gesynchroniseerd via iCloud).
struct Customization: Codable, Hashable {
    var renamed: [String: String] = [:]        // item-id of "group:<naam>" → nieuwe naam
    var hidden: Set<String> = []               // item-id of "group:<naam>"
    var groupOrder: [String] = []              // groepen in eigen volgorde (live)
    var channelOrder: [String: [String]] = [:] // groep → kanaal-id's
    var merged: [String: String] = [:]         // groep → doelgroep

    static func groupKey(_ g: String) -> String { "group:\(g)" }
}

struct ParentalSettings: Codable, Hashable {
    var enabled = false
    var lockedGroups: Set<String> = []          // "<playlistID>|<groep>"
    var autoLockAdult = true                    // groepen met "adult", "xxx", "18+" automatisch op slot
}

struct ProgramReminder: Codable, Hashable, Identifiable {
    var id: String               // channelID + start; bij een ander profiel dan het hoofdprofiel met "p:<profiel>:" ervoor
    var playlistID: UUID
    var channelID: String
    var channelName: String
    var title: String
    var start: Date
    /// Van welk profiel (nil = hoofdprofiel, of van vóór de herinneringen per profiel)
    var profileID: UUID? = nil
    /// Build 172 (Sport, docs/ACCOUNT.md → "Build 172: Sport"): minuten vóór de start voor de melding (0, 5 of 15;
    /// nil = zoals altijd, 2 minuten), de competitie voor de tekst, de vaste sleutel van de wedstrijd en of het belletje
    /// automatisch gezet is (favoriet team of competitie)
    var leadMin: Int? = nil
    var competition: String? = nil
    var matchKey: String? = nil
    var auto: Bool? = nil
    /// Build 176 (docs/ACCOUNT.md → "Build 176" (4)): herinnering op de releasedatum (`kind: "release"`), met het
    /// TMDB-id, `movie`/`tv` en bij een nieuw seizoen het seizoensnummer
    var kind: String? = nil
    var tmdb: Int? = nil
    var mediaType: String? = nil
    var season: Int? = nil

    /// Sportherinnering (build 172)
    var isSport: Bool { matchKey != nil }
    /// Build 176: releaseherinnering (Binnenkort / Nieuw en populair)
    var isRelease: Bool { kind == "release" }
    /// Moment van de melding: bij sport `leadMin` minuten vóór de start, bij een release op `start`, anders 2 minuten.
    var notifyAt: Date {
        if isRelease { return start }
        return start.addingTimeInterval(-Double(isSport ? Sport173.lead(leadMin) : 2) * 60)
    }
    /// Build 176: titel-link naar de detailpagina (bibliotheek via TMDB-id, anders zoeken)
    var releaseLink: TitleLink? {
        guard isRelease else { return nil }
        return TitleLink(kind: mediaType == "tv" ? .tv : .movie, tmdbID: tmdb, query: title, year: nil)
    }
}

extension ProgramReminder {
    /// ID per profiel (zie docs/ACCOUNT.md → "Herinneringen per profiel"): het hoofdprofiel houdt
    /// "<zender>-<start in s>" (zoals oudere apps), een ander profiel "p:<profiel-ID in kleine letters>:<zender>-<start>".
    /// Zo kunnen twee profielen een herinnering voor hetzelfde programma hebben, en blijft het profiel bekend
    /// als een oudere app het veld `profileID` niet meeschrijft.
    static func makeID(channelID: String, start: Date, profile: UUID?, main: UUID?) -> String {
        let base = "\(channelID)-\(Int(start.timeIntervalSince1970))"
        guard let profile, profile != main else { return base }
        return "p:\(profile.uuidString.lowercased()):\(base)"
    }

    /// Profiel uit de ID ("p:<profiel>:…"), nil = geen profiel in de ID.
    static func profile(fromID id: String) -> UUID? {
        guard id.hasPrefix("p:") else { return nil }
        let rest = id.dropFirst(2)
        guard let colon = rest.firstIndex(of: ":") else { return nil }
        return UUID(uuidString: String(rest[..<colon]))
    }

    /// Het profiel van deze herinnering (nil = hoofdprofiel).
    var owner: UUID? { profileID ?? Self.profile(fromID: id) }

    /// Build 172: ID van een sportherinnering: de vaste sleutel van de wedstrijd ("sport:…"), bij een ander profiel dan
    /// het hoofdprofiel met "p:<profiel>:" ervoor. Zo krijgt een wedstrijd op meerdere zenders één belletje.
    static func makeSportID(key: String, profile: UUID?, main: UUID?) -> String {
        guard let profile, profile != main else { return key }
        return "p:\(profile.uuidString.lowercased()):\(key)"
    }
}


/// Build 144: lege stand-in voor iCloud KV: niets lezen, niets schrijven (zie `CloudStore.kv`).
private final class NoCloudKV {
    func data(forKey: String) -> Data? { nil }
    func object(forKey: String) -> Any? { nil }
    func dictionary(forKey: String) -> [String: Any]? { nil }
    func set(_ v: Any?, forKey: String) {}
    func removeObject(forKey: String) {}
    @discardableResult func synchronize() -> Bool { true }
    var dictionaryRepresentation: [String: Any] { [:] }
}
