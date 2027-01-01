import SwiftUI

struct LiveTVView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var playlists: PlaylistService
    @EnvironmentObject var store: CloudStore
    @State private var group: String = Self.allKey
    /// Build 165: Live TV opent altijd in de tv-gids (ook na een herstart). De knop wisselt naar de lijst, alleen zolang
    /// je in Live TV bent; er is geen bewaarde voorkeur. App Store-screenshots: scherm "live" toont de lijst.
    @State private var mode: Mode = Self.startMode
    @State private var guideFor: Channel?
    /// Build 171: scherm Radio
    @State private var showRadio = false
    /// Build 171: zijn er radiozenders (één keer per bibliotheek uitgerekend)
    @State private var hasRadio = false
    @State private var program: ProgramTarget?
    @State private var filterText = ""
    /// Het voorbeeld niet volgen (build 56): anders tekende heel Live TV (lijst, groepen, gids) opnieuw bij elke
    /// focusstap en elke start van het voorbeeld. Alleen de voorbeeldvakken hieronder volgen het.
    private var preview: ChannelPreview { ChannelPreview.shared }
    /// Evenementzenders (één keer per lijst uitgelezen, op de achtergrond)
    @State private var events: [(channel: Channel, info: EventInfo)] = []
    /// Groepen van de zenders (één keer per lijst, niet bij elke schermverversing)
    @State private var channelGroups: [String] = []
    /// Zenders van de gekozen groep, collectie of zoekopdracht: buiten de hoofdthread samengesteld (build 56)
    @State private var shown: [Channel] = []
    @State private var shownKey: ListKey?
    /// Build 128: favorieten en recente zenders van andere servers
    @ObservedObject private var cross = CrossServer.shared
    /// Build 226: BingrTV (eigen content van Bingr) als categorie, los van de aanbiedercatalogus
    @ObservedObject private var bingrTV = BingrTVStore.shared
    @AppStorage(BingrTVStore.enabledKey) private var bingrTVOn = true
    @State private var prompt: CrossServer.Prompt?
    @State private var collecting: CollectionTarget?
    @State private var offsetFor: Channel?
    /// Build 235: EPG-tijdverschuiving (zender of groep), instellingen van de lijst en de ingevouwen dubbele zenders
    @State private var shiftFor: EPGShiftTarget235?
    @ObservedObject private var prefs235 = Build235Store.shared
    @State private var foldAlts: [String: [Channel]] = [:]
    /// Voor welke lijstversie groepen en evenementen klaar zijn (niet bij elke terugkeer naar Live TV opnieuw)
    @State private var groupsVersion = -1
    /// Build 146: einde van het laatste programma in de gids (nil = geen gids) en of de melding weggeklikt is
    @State private var guideEnd: Date?
    @State private var guideNoticeClosed = false
    /// Build 197: het menu achter de ronde menuknop (alle platforms), het zoekveld en een actie die na het sluiten van
    /// het menu start (Radio, Multiview: niet tegelijk met het sluiten van het menu presenteren)
    @State private var menuOpen = false
    @State private var searchOpen = false
    @State private var menuAction: (() -> Void)?
    /// Build 194: zijn er zenders met terugkijken (open server of een andere) en die van de andere servers
    @State private var hasCatchup = false
    @State private var catchupForeign: [Channel] = []

    enum Mode: String { case list, grid }
    /// Build 165: altijd de gids als start (behalve het screenshot "live", dat de lijst laat zien)
    @MainActor static var startMode: Mode { Screenshots.isActive && Screenshots.screen == "live" ? .list : .grid }
    struct ProgramTarget: Identifiable { var id: String { channel.id + p.id }; let channel: Channel; let p: EPGProgram }

    static let favKey = "★", recentKey = "◷", allKey = "*", eventsKey = "\u{2301}events", collectionPrefix = "▤"
    /// Build 194: alle zenders waarvan je kunt terugkijken (over alle servers)
    static let catchupKey = "\u{2301}catchup"
    /// Build 226: de categorie BingrTV
    static let bingrTVKey = "\u{2301}bingrtv"
    private var showsBingrTV: Bool { bingrTV.isVisible(spot: .live, enabled: bingrTVOn, store: store) }   // build 228: minstens één zender
    private var lib: Library { playlists.library }
    private var pid: UUID { playlists.source?.id ?? UUID() }

    private var groups: [String] {
        // uniek: een groep die toevallig zo heet als een vaste sleutel gaf een dubbele id in de ForEach
        orderedUnique([Self.allKey, Self.favKey, Self.recentKey] + (hasCatchup ? [Self.catchupKey] : []) + (events.isEmpty ? [] : [Self.eventsKey])
            + (showsBingrTV ? [Self.bingrTVKey] : [])
            + channelCollections.map { Self.collectionPrefix + $0.id } + channelGroups)
    }

    /// Collecties waar zenders in (kunnen) staan
    private var channelCollections: [BingrCollection] {
        _ = cross.version
        return store.activeCollections.filter { c in
            (c.kind == .smart ? c.allows(.channel) : c.items.contains { $0.type == .channel })
                // build 129: ook een collectie van een andere server, als daar zenders in staan
                && (CollectionResolver.matchesSource(c, playlists.source?.id) || !cross.collectionContent(c, active: pid).channels.isEmpty)
        }
    }

    private func collection(for g: String) -> BingrCollection? {
        guard g.hasPrefix(Self.collectionPrefix) else { return nil }
        return store.collection(String(g.dropFirst(Self.collectionPrefix.count)))
    }

    private func title(_ g: String) -> String {
        switch g {
        case Self.favKey: return L("Favorites")
        case Self.recentKey: return L("Recent")
        case Self.allKey: return L("All channels")
        case Self.eventsKey: return L("Events")
        case Self.catchupKey: return L("Catch-up")
        case Self.bingrTVKey: return Build226.categoryName
        default:
            if let c = collection(for: g) { return c.name }
            return g
        }
    }

    /// Zoeken gaat altijd door álle zenders (los van de gekozen groep): naam, nummer, groep en wat er nu speelt.
    private var searching: Bool { !query.isEmpty }
    private var query: String { filterText.trimmingCharacters(in: .whitespaces) }

    /// Wat de zenderlijst bepaalt; verandert dit, dan wordt de lijst (op de achtergrond) opnieuw samengesteld.
    struct ListKey: Equatable {
        let version: Int
        let source: UUID?
        let group: String
        let query: String
        /// Alleen bij Favorieten/Recent: de zender-ID's daarvan (op volgorde voor Recent)
        let favorites: Set<String>
        let recent: [String]
        /// Alleen bij een collectie
        let collection: BingrCollection?
        /// Build 128: zenders van andere servers (favorieten/recent)
        var foreign: [Channel] = []
        /// Build 235: favorieten bovenaan (de zender-id's; leeg = uit) en dubbele zenders invouwen
        var favoritesOnTop: Set<String> = []
        var fold = false
    }

    /// Build 235: alleen in de gewone lijsten (alle zenders, een groep, terugkijken), niet bij zoeken, favorieten, recent,
    /// evenementen, BingrTV of een collectie
    private var arrangeApplies235: Bool {
        !searching && group != Self.favKey && group != Self.recentKey && group != Self.eventsKey && group != Self.bingrTVKey
            && collection(for: group) == nil
    }

    private var listKey: ListKey {
        let prefix = store.key(pid, "")
        func ids<S: Sequence>(_ keys: S) -> [String] where S.Element == String {
            // server-id hoofdletterongevoelig (web/Android/Samsung TV: soms kleine letters); elke zender één keer
            var seen = Set<String>()
            return keys.compactMap { k -> String? in
                guard k.count > prefix.count, k.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame else { return nil }
                let id = String(k.dropFirst(prefix.count))
                return seen.insert(id).inserted ? id : nil
            }
        }
        return ListKey(version: playlists.libraryVersion, source: playlists.source?.id, group: group, query: query,
                       favorites: !searching && group == Self.favKey ? Set(ids(store.favorites)) : [],
                       recent: !searching && group == Self.recentKey ? ids(store.recentChannels) : [],
                       collection: searching ? nil : collection(for: group),
                       foreign: searching ? [] : foreignChannels,
                       favoritesOnTop: arrangeApplies235 && prefs235.favoritesFirst ? Set(ids(store.favorites)) : [],
                       fold: arrangeApplies235 && prefs235.foldDuplicates)
    }

    /// Build 128: favorieten (op volgorde van toevoegen) of recente zenders van andere servers
    private var foreignChannels: [Channel] {
        _ = cross.version
        let prefix = store.key(pid, "")
        func other(_ k: String) -> Bool { !(k.count > prefix.count && k.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame) }
        switch group {
        case Self.favKey:
            return store.favorites.filter(other)
                .sorted { cross.addedAt($0, field: "favorites") > cross.addedAt($1, field: "favorites") }
                .compactMap { cross.channel(forKey: $0) }
        case Self.recentKey:
            return store.recentChannels.filter(other).compactMap { cross.channel(forKey: $0) }
        case Self.catchupKey:
            return catchupForeign   // build 194: zenders met terugkijken van andere servers
        default:
            // build 129: zenders van andere servers in een collectie (handmatig en slim)
            guard let c = collection(for: group) else { return [] }
            return cross.collectionContent(c, active: pid).channels
        }
    }

    /// De zenders die nu in beeld staan. Evenementen zijn al klaar; de rest (ook Alle zenders) komt uit `shown`.
    /// P0-fix: Alle zenders was `lib.channels` rechtstreeks; staat dezelfde zender (zelfde stream/id) twee keer in
    /// de lijst, dan kreeg de ForEach in de LazyVStack dubbele id's en liep SwiftUI vast (vooral tvOS-focus).
    /// Build 227: de eerste BingrTV-zender staat vastgepind bovenaan elke categorie (niet in BingrTV zelf, niet bij zoeken);
    /// alleen voor weergave: zappen, Multiview en zoeken gebruiken `visibleChannels` en tellen hem dus niet dubbel.
    private var pinnedBingrTV: [Channel] {
        guard Build226.pinsFirstChannel(visible: showsBingrTV, inBingrTVCategory: group == Self.bingrTVKey, searching: searching) else { return [] }
        // build 230: BingrTV is één zender met een nagebootst dagschema; de zender wijst naar de video die nu "loopt"
        // (de gids zelf zet de video's als programma's onder de zender, oud naar nieuw)
        let ordered = Build226.guideOrder(bingrTV.channels)
        let w = GuideDays164.window(Date())
        let slots = Build226.schedule(count: ordered.count, dayStart: w.from, nextDayStart: w.to)
        guard let now = Build226.nowSlot(slots, now: Date()) ?? slots.first else { return [] }
        let i = ordered[now.index]
        return [Channel(id: Build226.itemID(i.id), name: Build226.categoryName, logo: i.cover, group: Build226.categoryName,
                        streamURL: Build226.pickVideo(i, light: PlayerSettings.lightDevice))]
    }
    private var displayChannels: [Channel] { pinnedBingrTV + visibleChannels }

    private var visibleChannels: [Channel] {
        if !searching && group == Self.eventsKey { return events.map { $0.channel } }
        return shown
    }

    /// Lijst samenstellen buiten de hoofdthread (filteren door tienduizenden zenders, slimme collecties, zoeken).
    private func rebuildList(_ key: ListKey) async {
        // al samengesteld (bijv. terug naar Live TV): niet opnieuw door alle zenders
        if key == shownKey { return }
        if !key.query.isEmpty {
            // tijdens het typen: pas zoeken als er even niet getypt wordt
            try? await Task.sleep(nanoseconds: 200_000_000)
            if Task.isCancelled { return }
        }
        let l = lib
        let result: [Channel]
        if !key.query.isEmpty {
            let q = key.query
            result = await Task.detached(priority: .userInitiated) { () -> [Channel] in
                let byName = l.channels.filter {
                    $0.name.localizedCaseInsensitiveContains(q) || ($0.number.map { "\($0)" == q } ?? false)
                }
                let nameIDs = Set(byName.map(\.id))
                let now = Date()
                let byOther = l.channels.filter { c in
                    !nameIDs.contains(c.id) && (c.group.localizedCaseInsensitiveContains(q)
                        || (l.nowPlaying(c, at: now)?.title.localizedCaseInsensitiveContains(q) ?? false))
                }
                return uniqueByID(byName + byOther)
            }.value
        } else if let c = key.collection {
            // slimme collecties: zelfde bewaarde uitkomst als op Home (per lijst, server en collectie)
            let chans = await CollectionCache.shared.channels(c, lib: l, version: key.version, source: key.source)
            result = await Task.detached(priority: .userInitiated) { uniqueByID(chans) }.value
        } else {
            enum Pick { case favorites(Set<String>), recent([String]), group(String), all, catchup, none }
            let pick: Pick
            switch key.group {
            case Self.favKey: pick = .favorites(key.favorites)
            case Self.recentKey: pick = .recent(key.recent)
            case Self.allKey: pick = .all
            case Self.catchupKey: pick = .catchup
            case Self.eventsKey: pick = .none   // staat al klaar (zie `visibleChannels`)
            default: pick = .group(key.group)
            }
            result = await Task.detached(priority: .userInitiated) { () -> [Channel] in
                switch pick {
                case .favorites(let favs): return uniqueByID(l.channels.filter { favs.contains($0.id) })
                case .recent(let recent):
                    var byID: [String: Channel] = [:]
                    for ch in l.channels where byID[ch.id] == nil { byID[ch.id] = ch }
                    return uniqueByID(recent.compactMap { byID[$0] })
                case .group(let g): return uniqueByID(l.channels.filter { $0.group == g })
                case .all: return uniqueByID(l.channels)
                case .catchup: return uniqueByID(l.channels.filter { $0.catchupDays > 0 })
                case .none: return []
                }
            }.value
        }
        guard !Task.isCancelled else { return }
        var result2 = result
        if !key.foreign.isEmpty {
            if key.group == Self.recentKey {
                // recente zenders: op de volgorde van de lijst, over alle servers
                let byKey = Dictionary((result.map { (pid.uuidString + "|" + $0.id, $0) } + key.foreign.map { (($0.sourceID ?? pid).uuidString + "|" + $0.id, $0) })
                                        .map { (CatalogKey.normalize($0.0), $0.1) }, uniquingKeysWith: { a, _ in a })
                result2 = store.recentChannels.compactMap { byKey[CatalogKey.normalize($0)] }
            } else if key.group == Self.catchupKey {
                // build 194: terugkijken van alle servers: de open server eerst, dezelfde zender op twee servers één keer
                result2 = Build194.select(active: result, others: key.foreign, days: { $0.catchupDays }, id: { $0.id },
                                          identity: { CrossServer.identity($0) })
            } else {
                result2 = result + key.foreign
            }
            result2 = CrossServer.dedupe(uniqueByID(result2), identity: CrossServer.identity)
        }
        // build 235: favorieten bovenaan en dubbele zenders invouwen
        var folds: [String: [Channel]] = [:]
        if !key.favoritesOnTop.isEmpty {
            let top = key.favoritesOnTop
            result2 = Build235.Arrange.favoritesFirst(result2, isFavorite: { top.contains($0.id) })
        }
        if key.fold {
            let f = Build235.Arrange.fold(result2, input: { Build235.Arrange.FoldInput(id: $0.id, name: $0.name, epg: $0.epgID) })
            result2 = f.kept
            folds = f.alternatives
        }
        if folds != foldAlts { foldAlts = folds }
        if result2 != shown { shown = result2 }
        shownKey = key
    }

    var body: some View {
        NavigationStack {
            content
                .background(Color.black)
                .navigationTitle(L("Live TV"))
                #if os(tvOS)
                // build 177: eigen vaste kop in `content` (zie daar)
                .toolbar(.hidden, for: .navigationBar)
                #endif
                .crossServerPrompt($prompt)
                .parentGate171()   // build 171: zender verbergen in een kinderprofiel = ouderpincode
                // build 197: Lijst/Raster, Radio en Multiview zitten in het menu in de kopregel; hier alleen het profielmenu
                #if !os(tvOS)
                .toolbar {
                    // build 72: ook hier het profielmenu achter de avatar
                    ToolbarItem(placement: .primaryAction) {
                        ProfileMenuButton { ProfileAvatar(size: 28) }
                    }
                }
                #endif
        }
        .sheet(item: $guideFor) { c in GuideSheet(channel: c) }
        .sheet(item: $program) { t in ProgramSheet(channel: t.channel, program: t.p) }
        .sheet(item: $collecting) { AddToCollectionSheet(target: $0) }
        .sheet(item: $offsetFor) { CatchupOffsetSheet(channel: $0) }
        .sheet(item: $shiftFor) { EPGShiftSheet235(target: $0) }   // build 235
        #if os(tvOS)
        .fullScreenCover(isPresented: $showRadio) { RadioView() }
        #else
        .sheet(isPresented: $showRadio) { RadioView() }
        #endif
        .task(id: playlists.libraryVersion) { hasRadio = !lib.radioChannels.isEmpty }
        // build 197: Radio en Multiview starten pas als het menu dicht is
        .onChange(of: menuOpen) { _, open in
            if !open, let a = menuAction {
                menuAction = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { a() }
            }
        }
        .task(id: playlists.libraryVersion) {
            let v = playlists.libraryVersion
            guard groupsVersion != v else { return }   // al klaar: niet bij elke terugkeer naar Live TV
            let chans = lib.channels
            let (found, groups) = await Task.detached(priority: .utility) { () -> ([(channel: Channel, info: EventInfo)], [String]) in
                var seen = Set<String>()
                // elke zender één keer (dubbele id's laten de lijst vastlopen)
                let ev = EventChannels.events(chans).filter { seen.insert($0.channel.id).inserted }
                return (ev, orderedUnique(chans.map(\.group)))
            }.value
            guard !Task.isCancelled else { return }
            if groups != channelGroups { channelGroups = groups }
            events = found
            if group == Self.eventsKey && found.isEmpty { group = Self.allKey }
            // build 194: Terugkijken alleen in de keuze als er zenders met terugkijken zijn (open server of een andere)
            let activeHas = await Task.detached(priority: .utility) { chans.contains { $0.catchupDays > 0 } }.value
            let other = await cross.catchupChannelsOfOtherServers()
            guard !Task.isCancelled else { return }
            if other != catchupForeign { catchupForeign = other }
            let shows = Build194.showsCategory(activeHasCatchup: activeHas, otherCount: other.count)
            if shows != hasCatchup { hasCatchup = shows }
            group = Build194.validSelection(group, catchupKey: Self.catchupKey, shows: shows, allKey: Self.allKey)
            groupsVersion = v
        }
        .task(id: listKey) { await rebuildList(listKey) }
        .onChange(of: group) { _, _ in preview.stop() }
        // build 226: BingrTV verdwijnt (uitgezet, kinderprofiel, geen server): terug naar Alle zenders
        .onChange(of: showsBingrTV) { _, shows in if !shows && group == Self.bingrTVKey { group = Self.allKey } }
        .task { await bingrTV.refreshIfStale() }
        // build 165: Live TV verlaten (ander tabblad) = de volgende keer weer de gids. Niet bij onDisappear: dat komt
        // ook bij het afspelen (volledig scherm) en dan hoort de gekozen lijst te blijven.
        .onChange(of: app.selectedTab) { _, t in
            if t != 1, mode != Self.startMode { mode = Self.startMode }
        }
        // Live TV verlaten: ook de bewaarde voorbeeldspeler loslaten
        .onDisappear { preview.stop(release: true) }
    }

    @ViewBuilder private var content: some View {
        #if os(tvOS)
        // build 177: de titel als vaste kop boven de knoppen (de titel van de navigatiebalk stond over de dagpillen
        // heen en scrolde mee met de gids)
        VStack(alignment: .leading, spacing: 18) {
            Text(L("Live TV"))
                .font(.system(size: 48, weight: .bold))
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
            if mode == .grid {
                // build 197: de gids over de hele breedte; menu- en zoekknop en de dagen in de kopregel
                channelArea
            } else {
                tvListLayout
            }
        }
        #else
        VStack(spacing: 0) {
            // in de gids zit de kopregel in de gids zelf (naast de dagen); in de lijst staat hij hier
            if mode == .list { guideHeaderRow }
            channelArea
        }
        #endif
    }

    // MARK: Build 197: kopregel, menu en zoeken

    /// Naam in het menu en de categoriekeuze: vaste lijsten zoals voorheen, categorieën van de server opgeschoond
    private func pickerTitle(_ g: String) -> String {
        switch g {
        case Self.favKey, Self.recentKey, Self.allKey, Self.eventsKey, Self.catchupKey, Self.bingrTVKey: return title(g)
        default:
            if collection(for: g) != nil { return title(g) }
            let c = CategoryName.clean(g)
            return c.isEmpty ? g : c
        }
    }

    /// Icoon van een categorie in het menu (geen emoji): vaste lijsten en collecties; categorieën van de server zonder
    private func groupIcon(_ g: String) -> String? {
        switch g {
        case Self.allKey: return "tv"
        case Self.favKey: return "star"
        case Self.recentKey: return "clock"
        case Self.catchupKey: return "clock.arrow.circlepath"
        case Self.eventsKey: return "bolt"
        default: return collection(for: g) != nil ? "rectangle.stack" : nil
        }
    }

    /// Links in de kopregel: de ronde menuknop (schuifjes) en de ronde zoekknop
    private var guideHeader: some View {
        HStack(spacing: tvScaled(10)) {
            GuideRoundButton197(symbol: "slider.horizontal.3", label: L("Menu")) { menuOpen = true }
                #if os(tvOS)
                .sheet(isPresented: $menuOpen) { guideMenu }
                #else
                .popover(isPresented: $menuOpen) { guideMenu }
                #endif
            GuideSearch197(text: $filterText, open: $searchOpen)
        }
    }

    /// De kopregel boven de lijst (in de gids staat hij in de gids zelf)
    private var guideHeaderRow: some View {
        guideHeader
            .padding(.horizontal, tvScaled(16)).padding(.vertical, tvScaled(8))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Build 235: "EPG-tijdverschuiving voor deze categorie" in het menu (alleen bij een echte categorie)
    private var groupShiftAction235: (() -> Void)? {
        guard !searching, arrangeApplies235, group != Self.allKey else { return nil }
        let g = group
        return { menuAction = { shiftFor = EPGShiftTarget235(kind: .group(g)) } }
    }

    private var guideMenu: some View {
        GuideMenu197(groups: groups.map { GuideMenuItem197(id: $0, title: pickerTitle($0), icon: groupIcon($0), logo: $0 == Self.bingrTVKey) },
                     selected: searching ? nil : group,
                     currentTitle: searching ? L("Category") : pickerTitle(group),
                     currentIcon: searching ? "magnifyingglass" : groupIcon(group),
                     gridOn: mode == .grid,
                     hasRadio: hasRadio,
                     multiviewEnabled: !lib.channels.isEmpty,
                     pickGroup: { g in group = g; filterText = ""; searchOpen = false },
                     setGrid: { on in withAnimation { mode = on ? .grid : .list } },
                     openRadio: { menuAction = { showRadio = true } },
                     openMultiview: { menuAction = { app.openMultiview(start: Array(visibleChannels.prefix(1)), candidates: visibleChannels) } },
                     openGroupShift: groupShiftAction235)
    }

    #if os(tvOS)
    /// Apple TV, lijstweergave: de kopregel met menu en zoeken, daaronder de zijkolom met de categorieën en de lijst
    private var tvListLayout: some View {
        VStack(alignment: .leading, spacing: 18) {
            guideHeader.padding(.horizontal, 60).focusSection()
            HStack(alignment: .top, spacing: 40) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(groups, id: \.self) { g in
                            Button { group = g; filterText = ""; searchOpen = false } label: {
                                HStack(spacing: 12) {
                                    Capsule().fill(group == g && !searching ? Theme.red : .clear).frame(width: 5, height: 30)
                                    if g == Self.bingrTVKey {
                                        BingrTVLogo(height: 30).opacity(group == g ? 1 : 0.7)
                                    } else {
                                        Text(title(g)).font(.system(size: 26, weight: .medium))
                                            .foregroundStyle(group == g ? .white : Theme.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .plainTVButton()
                        }
                    }.padding(.vertical, 20)
                }
                .frame(width: 420)
                channelArea
            }
            .padding(.horizontal, 60)
        }
    }
    #endif

    /// Build 146: de gids volgt "Servers laden bij openen" en ververst niet meer zelf op tijd. Loopt hij leeg, dan een
    /// kleine, niet-blokkerende melding met Bijwerken (alle servers, zoals Servers vernieuwen).
    @ViewBuilder private var guideNotice: some View {
        if !guideNoticeClosed, !playlists.isRefreshing, !playlists.refreshingAll, GuideExpiry.isExpired(latestEnd: guideEnd) {
            HStack(spacing: tvScaled(10)) {
                Image(systemName: "calendar.badge.exclamationmark").foregroundStyle(Theme.imdb)
                Text(L("The TV guide has expired. Update your servers."))
                    .font(.system(size: tvScaled(13), weight: .semibold))
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button(L("Update")) {
                    guideNoticeClosed = true
                    Task { await playlists.refreshAll() }
                }
                #if os(tvOS)
                .buttonStyle(.bordered)
                #else
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                #endif
                Button { guideNoticeClosed = true } label: { Image(systemName: "xmark") }
                    .plainTVButton()
                    .accessibilityLabel(L("Close"))
            }
            .padding(.horizontal, tvScaled(12)).padding(.vertical, tvScaled(8))
            .background(Theme.elevated, in: RoundedRectangle(cornerRadius: tvScaled(10)))
            .padding(.horizontal, tvScaled(12)).padding(.bottom, tvScaled(6))
            .transition(.opacity)
        }
    }

    @ViewBuilder private var channelArea: some View {
        VStack(spacing: 0) {
            guideNotice
            channelAreaContent
        }
        .task(id: playlists.libraryVersion) {
            let epg = lib.epg
            let end = await Task.detached(priority: .utility) { () -> Date? in
                epg.values.compactMap { $0.last?.end }.max()
            }.value
            guideEnd = end
            if end.map({ !GuideExpiry.isExpired(latestEnd: $0) }) ?? true { guideNoticeClosed = false }
        }
    }

    @ViewBuilder private var channelAreaContent: some View {
        if group == Self.bingrTVKey && !searching && showsBingrTV {
            // build 226: BingrTV: eigen video's, geen gids; in de lijstweergave staat de kopregel al boven het scherm
            VStack(alignment: .leading, spacing: 0) {
                if mode == .grid {
                    #if os(tvOS)
                    guideHeaderRow.focusSection()
                    #else
                    guideHeaderRow
                    #endif
                }
                BingrTVLiveView { item in app.play(item) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else if mode == .grid && visibleChannels.isEmpty {
            // build 165: de gids is nu het startscherm; geen lege gids tijdens het samenstellen, en bij zoeken,
            // Favorieten of een lege groep dezelfde melding als in de lijst
            VStack(alignment: .leading, spacing: 0) {
                // build 197: ook zonder zenders de kopregel met menu en zoeken (anders kom je er niet meer uit)
                #if os(tvOS)
                guideHeaderRow.focusSection()
                #else
                guideHeaderRow
                #endif
                emptyMessage
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else if mode == .grid {
            // build 164: nieuwe gids met het live voorbeeld in de gids zelf
            GuideGridView(channels: displayChannels,
                          onPlay: { c in play(c) },
                          onProgram: { c, p in
                              // build 230: BingrTV: een regel in het schema speelt meteen die video
                              if Build226.isOwnID(c.id), let u = Build226.uuid(fromID: p.channelID), let i = bingrTV.item(uuid: u) { app.play(bingrTV.liveItem(i)); return }
                              program = ProgramTarget(channel: c, p: p)
                          },
                          leading: AnyView(guideHeader))
        } else {
            #if os(tvOS)
            HStack(alignment: .top, spacing: 40) {
                channelList
                if PlayerSettings.previewPaneVisible { LivePreviewPane().frame(width: 560) }
            }
            #else
            channelList.overlay(alignment: .bottomTrailing) { FloatingChannelPreview(onPlay: { play($0) }) }
            #endif
        }
    }

    private func play(_ c: Channel) {
        // build 227: de vastgepinde BingrTV-zender speelt de mp4 vanaf het begin (geen zappen, geen server)
        if let u = Build226.uuid(fromID: c.id), let i = bingrTV.item(uuid: u) { app.play(bingrTV.liveItem(i)); return }
        // build 128: een zender van een andere server: via die server; nog niet gevonden → zoeken, anders de melding
        let list: CrossServer.ListKind = group == Self.recentKey || group == Self.catchupKey ? .recentChannels
            : (collection(for: group).map { CrossServer.ListKind.collection($0.id) } ?? .favorites)
        CrossServerOpen.channel(c, list: list, onChannel: { x in
            store.pushRecentChannel(x.sourceID ?? pid, x.id)
            app.play(Playables.channel(x, now: lib.nowPlaying(x)), zap: visibleChannels)
        }, onPrompt: { prompt = $0 })
    }

    /// Lege lijst of gids: pas een melding als de lijst klaar is (niet tijdens het samenstellen)
    @ViewBuilder private var emptyMessage: some View {
        if visibleChannels.isEmpty && (shownKey == listKey || (!searching && group == Self.eventsKey)) {
            Text(searching ? L("No channels found.") :
                 group == Self.favKey ? L("No favorites yet. Hold a channel to add it.") : L("No channels."))
                .foregroundStyle(Theme.secondary).padding(.top, 40)
                .frame(maxWidth: .infinity)
        }
    }

    private var channelList: some View {
        let list = visibleChannels
        let rows = displayChannels
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: tvScaled(2)) {
                if searching {
                    Text(L("%d channels for “%@”", list.count, query))
                        .font(.system(size: tvScaled(13), weight: .semibold)).foregroundStyle(Theme.secondary)
                        .padding(.horizontal, tvScaled(8)).padding(.top, tvScaled(6))
                }
                if list.isEmpty { emptyMessage }
                let eventInfo: [String: EventInfo] = group == Self.eventsKey && !searching
                    ? Dictionary(events.map { ($0.channel.id, $0.info) }, uniquingKeysWith: { a, _ in a }) : [:]
                ForEach(rows) { c in
                    Button { play(c) } label: {
                        Group {
                            if let info = eventInfo[c.id] {
                                EventRow(channel: c, info: info)
                            } else {
                                // gids per zender op begintijd: binair zoeken, geen lus door alle programma's per rij
                                ChannelRow(channel: c, now: lib.nowPlaying(c), next: lib.upcoming(c, count: 2).dropFirst().first,
                                           favorite: store.isFavorite(c.sourceID ?? pid, c.id), more: foldAlts[c.id]?.count ?? 0)
                            }
                        }
                        #if os(tvOS)
                        .background(FocusProbe { f in if f { preview.select(c, playlists: playlists) } })
                        #endif
                    }
                    .plainTVButton()
                    #if os(iOS)
                    .onHover { inside in if inside { preview.select(c, playlists: playlists) } }
                    .contextMenu { if !Build226.isOwnID(c.id) { channelMenu(c, list: list) } } preview: { ContextChannelPreview(channel: c, playlists: playlists) }
                    #elseif os(macOS)
                    .onHover { inside in if inside { preview.select(c, playlists: playlists) } }
                    .contextMenu { if !Build226.isOwnID(c.id) { channelMenu(c, list: list) } }
                    #else
                    .contextMenu { if !Build226.isOwnID(c.id) { channelMenu(c, list: list) } }
                    #endif
                }
            }
            .padding(.horizontal, tvScaled(8))
        }
    }

    @ViewBuilder private func channelMenu(_ c: Channel, list: [Channel]) -> some View {
        let cp = c.sourceID ?? pid
        Button { store.toggleFavorite(cp, c.id); PlusCheckFeedback.toggled() } label: {
            Label(store.isFavorite(cp, c.id) ? L("Remove from favorites") : L("Add to favorites"),
                  systemImage: PlusCheckGlyph.symbol(store.isFavorite(cp, c.id)))   // plus / vinkje (was een ster)
        }
        Button { guideFor = c } label: {
            Label(c.catchupDays > 0 ? L("Guide & catch-up") : L("Guide"), systemImage: "list.bullet.rectangle")
        }
        Button { collecting = .channel(c) } label: {
            Label(L("Add to collection…"), systemImage: "rectangle.stack.badge.plus")
        }
        if c.catchupDays > 0 {
            Button { offsetFor = c } label: {
                Label(L("Catch-up offset…"), systemImage: "clock.badge.questionmark")
            }
        }
        // build 235: EPG-tijdverschuiving voor deze zender en (als de zender in een groep staat) voor de groep
        Button { shiftFor = EPGShiftTarget235(kind: .channel(c)) } label: {
            Label(L("EPG time shift…"), systemImage: "clock.arrow.2.circlepath")
        }
        if !searching, group != Self.allKey, arrangeApplies235 {
            Button { shiftFor = EPGShiftTarget235(kind: .group(group)) } label: {
                Label(L("EPG time shift for this category…"), systemImage: "clock.arrow.2.circlepath")
            }
        }
        // build 235: ingevouwde dubbele zenders
        ForEach(foldAlts[c.id] ?? []) { a in
            Button { play(a) } label: {
                Label(L("Alternative: %@", a.name), systemImage: "rectangle.stack")
            }
        }
        Button { app.openMultiview(start: [c], candidates: list) } label: {
            Label(L("Open in Multiview"), systemImage: "square.grid.2x2")
        }
        HideChannelMenuItem(channel: c, server: pid)   // build 171
        LockChannelMenuItem(channel: c, server: pid)   // build 176
    }
}

/// Apple TV: het voorbeeld naast de lijst, met wat er nu op is. Volgt zelf het voorbeeld (build 56), zodat alleen
/// dit vak opnieuw tekent als het voorbeeld wisselt.
private struct LivePreviewPane: View {
    @ObservedObject private var preview = ChannelPreview.shared
    @EnvironmentObject var playlists: PlaylistService

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ChannelPreviewView(placeholder: nil)
            if let c = preview.channel {
                Text(c.name).font(.system(size: 30, weight: .bold)).lineLimit(1)
                if let now = playlists.library.nowPlaying(c) {
                    Text("\(TimeText.short(now.start))–\(TimeText.short(now.end))  \(CategoryName.display(now.title))")
                        .font(.system(size: 24)).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
                    ProgressBar(value: now.progress).frame(height: 4).clipShape(Capsule())
                    if let d = now.description {
                        Text(d).font(.system(size: 20)).foregroundStyle(Theme.secondary).lineLimit(4)
                    }
                }
            } else {
                Text(L("Select a channel for a preview")).font(.system(size: 22)).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 20)
    }
}

/// iPad/Mac (aanwijzer) en de tv-gids: een klein voorbeeld rechtsonder; tik = kijken.
private struct FloatingChannelPreview: View {
    @ObservedObject private var preview = ChannelPreview.shared
    let onPlay: (Channel) -> Void

    var body: some View {
        if let c = preview.channel, preview.floating {
            #if os(tvOS)
            ChannelPreviewView(placeholder: nil).frame(width: 480).padding(30)
                .shadow(color: .black.opacity(0.6), radius: 16)
            #else
            ZStack(alignment: .topTrailing) {
                Button { onPlay(c) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        ChannelPreviewView(placeholder: nil)
                        Text(c.name).font(.system(size: 12, weight: .semibold)).lineLimit(1).padding(.horizontal, 4)
                    }
                    .padding(6)
                    .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                Button { preview.stop() } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 20)).foregroundStyle(.white, .black.opacity(0.6))
                }
                .buttonStyle(.plain)
                .padding(10)
                .accessibilityLabel(L("Close"))
            }
            .frame(width: 260)
            .padding(16)
            .shadow(color: .black.opacity(0.6), radius: 12)
            .transition(.opacity)
            #endif
        }
    }
}

#if os(iOS)
/// iPhone/iPad: lang indrukken toont het menu met een live voorbeeld (zonder geluid).
private struct ContextChannelPreview: View {
    let channel: Channel
    /// Los meegegeven: het voorbeeld van een contextmenu krijgt de omgeving van het scherm niet altijd mee
    let playlists: PlaylistService

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ChannelPreviewView(placeholder: channel, cornerRadius: 0)
            VStack(alignment: .leading, spacing: 2) {
                Text(channel.name).font(.headline).lineLimit(1)
                if let now = playlists.library.nowPlaying(channel) {
                    Text(CategoryName.display(now.title)).font(.subheadline).foregroundStyle(Theme.secondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 10)
        }
        .frame(width: 320)
        .background(Color(hex: 0x141414))
        .onAppear { ChannelPreview.shared.select(channel, playlists: playlists, delay: 0.3, floating: false) }
        .onDisappear { ChannelPreview.shared.stop() }
    }
}
#endif

/// Evenement: titel, begintijd in de lokale tijd en LIVE zodra het begonnen is.
private struct EventRow: View {
    let channel: Channel
    let info: EventInfo

    var body: some View {
        let live = info.isLive()
        HStack(spacing: tvScaled(12)) {
            RemoteImage(url: channel.logo, contentMode: .fit, placeholder: String(channel.name.prefix(3)))
                .frame(width: tvScaled(64), height: tvScaled(40))
                .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 4) {
                Text(CategoryName.display(info.title)).font(.system(size: tvScaled(15), weight: .bold)).lineLimit(2)
                HStack(spacing: 8) {
                    if live {
                        Text(L("LIVE")).font(.system(size: tvScaled(10), weight: .heavy))
                            .foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Theme.red, in: Capsule())
                    }
                    if let t = info.startText {
                        Label(t, systemImage: "calendar").font(.system(size: tvScaled(12), weight: .medium))
                            .foregroundStyle(live ? .white : Theme.secondary)
                    }
                    Text(channel.group).font(.system(size: tvScaled(11))).foregroundStyle(Theme.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(tvScaled(10))
        .background(live ? Color(hex: 0x2A1215) : Theme.card, in: RoundedRectangle(cornerRadius: tvScaled(10)))
        .overlay(RoundedRectangle(cornerRadius: tvScaled(10)).stroke(live ? Theme.red.opacity(0.6) : .clear, lineWidth: 1))
        .opacity(info.isExpired() ? 0.5 : 1)
        .padding(.vertical, tvScaled(2))
        .contentShape(Rectangle())
    }
}

/// Terugkijk-correctie per zender: −120…+120 minuten, gedeeld met al je apparaten (en Android).
struct CatchupOffsetSheet: View {
    let channel: Channel
    @EnvironmentObject var store: CloudStore
    @EnvironmentObject var playlists: PlaylistService
    @Environment(\.dismiss) private var dismiss
    @State private var minutes = 0
    @State private var loaded = false

    var body: some View {
        VStack(spacing: tvScaled(18)) {
            Text(L("Catch-up offset")).font(.system(size: tvScaled(22), weight: .bold))
            Text(channel.name).foregroundStyle(Theme.secondary)
            Text(minutes == 0 ? L("No offset") : (minutes > 0 ? "+" : "−") + L("%d min", abs(minutes)))
                .font(.system(size: tvScaled(40), weight: .heavy).monospacedDigit())
            HStack(spacing: tvScaled(12)) {
                stepButton("−10", -10)
                stepButton("−1", -1)
                stepButton("+1", 1)
                stepButton("+10", 10)
            }
            Text(L("Shifts the start time of catch-up for this channel, for when programs start too early or too late."))
                .font(.system(size: tvScaled(13))).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
            HStack(spacing: tvScaled(14)) {
                NetflixButton(title: L("Reset"), icon: "arrow.counterclockwise", kind: .secondary) { minutes = 0 }
                NetflixButton(title: L("Save"), icon: "checkmark", kind: .accent) {
                    if let pid = channel.sourceID ?? playlists.source?.id { store.setCatchupOffset(pid, channel.id, minutes) }
                    dismiss()
                }
            }
        }
        .padding(Theme.edge)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(hex: 0x141414).ignoresSafeArea())
        #if !os(tvOS)
        .presentationDetents([.medium])
        #endif
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let pid = channel.sourceID ?? playlists.source?.id { minutes = store.catchupOffset(pid, channel.id) }
        }
    }

    private func stepButton(_ title: String, _ step: Int) -> some View {
        Button { minutes = min(max(minutes + step, -120), 120) } label: {
            Text(title).font(.system(size: tvScaled(16), weight: .bold).monospacedDigit())
                .frame(minWidth: tvScaled(56)).padding(.vertical, tvScaled(10))
                .background(Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: tvScaled(8)))
        }
        .plainTVButton()
    }
}

private struct ChannelRow: View {
    let channel: Channel
    let now: EPGProgram?
    let next: EPGProgram?
    let favorite: Bool
    /// Build 235: aantal ingevouwen alternatieve bronnen
    var more = 0

    var body: some View {
        HStack(spacing: tvScaled(12)) {
            if let n = channel.number {
                Text("\(n)").font(.system(size: tvScaled(12), weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.secondary).frame(width: tvScaled(34), alignment: .trailing)
            }
            Group {
                if Build226.isOwnID(channel.id) { GuideLogo(channel: channel) }   // build 229: BingrTV-logo op zwart
                else { RemoteImage(url: channel.logo, contentMode: .fit, placeholder: String(channel.name.prefix(3))) }
            }
                .frame(width: tvScaled(64), height: tvScaled(40))
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(channel.name).font(.system(size: tvScaled(15), weight: .semibold)).lineLimit(1)
                    if favorite { Image(systemName: "star.fill").font(.system(size: tvScaled(10))).foregroundStyle(Theme.imdb) }
                    if channel.catchupDays > 0 { Image(systemName: "clock.arrow.circlepath").font(.system(size: tvScaled(10))).foregroundStyle(Theme.secondary) }
                    if more > 0 {
                        Text("+\(more)").font(.system(size: tvScaled(10), weight: .bold)).foregroundStyle(Theme.secondary)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.white.opacity(0.15), in: Capsule())
                    }
                }
                if let now {
                    Text("\(TimeText.short(now.start))  \(CategoryName.display(now.title))")
                        .font(.system(size: tvScaled(12))).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                    ProgressBar(value: now.progress).frame(height: 2).frame(maxWidth: tvScaled(220))
                }
                if let next {
                    Text(L("Next %@  %@", TimeText.short(next.start), next.title))
                        .font(.system(size: tvScaled(11))).foregroundStyle(Theme.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, tvScaled(8)).padding(.horizontal, tvScaled(8))
        .contentShape(Rectangle())
    }
}

/// EPG van één zender: kijken, terugkijken of herinnering zetten.
struct GuideSheet: View {
    let channel: Channel
    @EnvironmentObject var playlists: PlaylistService
    @State private var programs: [EPGProgram] = []
    @State private var selected: EPGProgram?

    var body: some View {
        NavigationStack {
            List {
                if programs.isEmpty { Text(L("No guide information")).foregroundStyle(Theme.secondary) }
                ForEach(programs) { p in
                    Button { selected = p } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(p.start.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(Theme.secondary)
                                if p.isNow { Text(L("NOW")).font(.caption2.bold()).foregroundStyle(Theme.red) }
                                if case .past(replay: true) = GuideArchive178.state(p, channel, Date()) {
                                    Image(systemName: "clock.arrow.circlepath").font(.caption).foregroundStyle(Theme.secondary)
                                }
                                if CloudStore.shared.hasReminder(channelID: channel.id, start: p.start) {
                                    Image(systemName: "bell.fill").font(.caption).foregroundStyle(Theme.imdb)
                                }
                            }
                            Text(CategoryName.display(p.title)).font(.headline)
                            if let d = p.description { Text(d).font(.caption).foregroundStyle(Theme.secondary).lineLimit(3) }
                        }
                    }
                }
            }
            .navigationTitle(channel.name)
            .task {
                // build 128: een zender van een andere server: de gids van die server
                let foreign = channel.sourceID != nil && channel.sourceID != playlists.source?.id
                let all = foreign ? await playlists.foreignEPG(channel) : (playlists.library.epg[channel.epgID ?? channel.id] ?? [])
                let from = Date().addingTimeInterval(-Double(max(channel.catchupDays, 0)) * 86400)
                let base = all.isEmpty ? await playlists.shortEPG(channel) : all.filter { $0.end > from }
                programs = base
                // build 178: programma's van vroeger uit het archief van de server erbij (met has_archive)
                if channel.catchupDays > 0 {
                    let arch = await playlists.archiveEPG(channel).filter { $0.end > from }
                    if !arch.isEmpty { programs = GuideArchive178.merged(base, arch) }
                }
            }
            .sheet(item: $selected) { p in ProgramSheet(channel: channel, program: p) }
        }
    }
}
