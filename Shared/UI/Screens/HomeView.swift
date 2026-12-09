import SwiftUI

struct HomeView: View {
    enum Filter { case all, movies, series }
    let filter: Filter

    @EnvironmentObject var app: AppState
    @EnvironmentObject var playlists: PlaylistService
    @EnvironmentObject var store: CloudStore
    @EnvironmentObject var trakt: TraktSync

    @State private var detail: DetailTarget?
    @State private var hero: DetailTarget?
    /// Build 140: vaste, roulerende selectie voor het billboard (Voor jou + Nieuw op Bingr), wisselt om de 8 seconden;
    /// de start schuift elke dag één plek op (HeroRotation)
    @State private var heroItems: [DetailTarget] = []
    @State private var heroIndex = 0
    @State private var trendingMovies: [Movie] = []
    @State private var trendingSeries: [Series] = []
    @State private var forYou: [DetailTarget] = []
    /// Build 221: rij Populair van Trakt (alleen met Trakt gekoppeld), onder de Top 10 films vandaag
    @State private var traktPopular: [DetailTarget] = []
    /// Build 140: zonder kijkgeschiedenis van dit profiel: populaire titels onder de kop "Populair"
    @State private var forYouPopular = false
    /// Build 179: rij "Voor jou" uit te zetten (Instellingen > Startscherm, alleen dit apparaat) en de duimen
    @AppStorage("home.forYou") private var forYouOn = true
    @ObservedObject private var thumbs = Thumbs179.shared
    /// Build 140: Nieuw op Bingr: laatst toegevoegd aan de bibliotheek (alle servers), nieuwste eerst
    @State private var newOnBingr: [DetailTarget] = []
    @State private var category: CategoryTarget?
    @State private var showSearch = false
    @State private var resumeChoice: ResumeChoice?
    /// Rijen één keer per lijst opbouwen (op de achtergrond), niet bij elke schermverversing
    @State private var index = HomeIndex()
    /// Films die je in een andere app (via Trakt) half keek — één keer gekoppeld, niet per frame
    @State private var traktContinue: [ContinueItem] = []
    /// Build 195: nieuwe aflevering van een serie in Mijn lijst waar je bij mee bent (onthouden, tegel wordt live gefilterd)
    @State private var newEpisodes: [ContinueItem] = []
    /// Build 196: wanneer en met welke gegevens de nieuwe afleveringen voor het laatst berekend zijn
    @State private var newEpisodesRan: (key: String, at: Date)? = nil
    /// Scrollpositie apart bijhouden: alleen de bovenbalk leest hem, zodat Home niet bij elke scrollframe opnieuw rekent.
    @State private var scroll = ScrollTracker()
    /// Inhoud van de collecties (één keer per lijst of wijziging, op de achtergrond)
    @State private var collectionContent: [String: CollectionContent] = [:]
    @State private var collecting: CollectionTarget?
    /// Build 86: rij Categorieën op Home (tegels) en het overzicht via "Alle categorieën"
    @State private var showCategories = false
    @State private var browseOpen: BrowseCategory?
    @ObservedObject private var browse = BrowseIndexStore.shared
    /// Build 149: logo's van streamingdiensten (TMDB) voor de rij Ontdek categorieën
    @ObservedObject private var providerLogos = ProviderLogos.shared
    /// Build 128: items van andere servers (Mijn lijst, Verder kijken, favoriete zenders, collecties)
    @ObservedObject private var cross = CrossServer.shared
    /// Build 196: aantal nieuwe afleveringen per serie voor de rode banner (Verder kijken en Mijn lijst)
    @ObservedObject private var newCounts = NewEpisodeCounts.shared
    /// Build 143: echte posters voor Verder kijken (TMDB)
    @ObservedObject private var covers = ContinueCovers.shared
    /// build 157: Verder kijken is Lifetime
    @ObservedObject private var ent = EntitlementsService.shared
    /// Build 227/229: BingrTV in Verder kijken (uit het profiel) en Mijn lijst
    @ObservedObject private var bingrTVStore = BingrTVStore.shared
    @ObservedObject private var bingrTVLocal = BingrTVProfile.shared
    @AppStorage(BingrTVStore.enabledKey) private var bingrTVOn = true
    @State private var prompt: CrossServer.Prompt?
    /// P0-fix: `.task` start bij elke terugkeer naar het tabblad opnieuw. Onthouden wat al klaar is, zodat Home,
    /// Films en Series dan niet opnieuw door de hele bibliotheek lopen (dat bevroor de app).
    @State private var indexVersion = -1
    @State private var preparedKey: String?
    @State private var preparedAt = Date.distantPast
    @State private var traktMatchedKey: TraktMatchKey?
    @State private var collectionsDone: CollectionsKey?
    /// Build 111: rijen Binnenkort op Bingr / Nieuw op Bingr (TMDB, gekoppeld aan je bibliotheek op de achtergrond)
    @State private var discover: [DiscoverKind: [DiscoverEntry]] = [:]
    /// Build 111: telt op als TMDB-titels uit Mijn lijst (van een ander apparaat) opgezocht zijn
    @State private var discoverKnownTick = 0
    /// Build 176: pagina "Nieuw en populair" (via "Alles" bij Binnenkort op Bingr)
    @State private var newPopular = false
    /// Build 151: rij Zenders (zenderlogo's van de eigen server)
    @State private var logoChannels: [Channel] = []

    private var lib: Library { playlists.library }
    private var pid: UUID? { playlists.source?.id }
    private var prepareKey: String {
        "\(store.activeProfileID?.uuidString ?? "")-\(pid?.uuidString ?? "")-\(lib.movies.count)-\(lib.series.count)"
    }
    /// Zelfde sleutel als de gedeelde titel-index (MatcherCache)
    private var matcherKey: String { "\(pid?.uuidString ?? "")-\(lib.movies.count)-\(lib.series.count)" }
    private var collectionsKey: CollectionsKey {
        CollectionsKey(version: playlists.libraryVersion, source: pid, collections: store.activeCollections)
    }

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: tvScaled(26)) {
                    // App Store-screenshots: scherm "top10" begint direct met de Top 10
                    if let hero, !(Screenshots.isActive && Screenshots.screen == "top10") {
                        HeroBanner(target: hero, onPlay: { play(hero) }, onInfo: { detail = hero })
                    } else {
                        Color.clear.frame(height: tvScaled(90))
                    }
                    // build 167: "Bingr wordt Lifetime op <datum>" (alleen gratis accounts, vóór de overgang)
                    if !Screenshots.isActive {
                        LifetimeAnnouncementCard(dismissible: true)
                            .padding(.horizontal, Theme.edge)
                    }
                    rows
                }
                .padding(.bottom, 40)
                .background(GeometryReader { g in
                    Color.clear.preference(key: OffsetKey.self, value: g.frame(in: .named("scroll")).minY)
                })
            }
            .coordinateSpace(name: "scroll")
            .onPreferenceChange(OffsetKey.self) { y in
                ScrollActivity.shared.touch()   // zwaar achtergrondwerk wacht tot het scrollen stopt
                let v = max(-400, min(0, y))   // alleen het stuk waar de balk van kleur verandert
                if abs(v - scroll.y) >= 2 || (v == 0) != (scroll.y == 0) { scroll.y = v }
            }
            .ignoresSafeArea(edges: .top)

            #if !os(tvOS)
            HomeTopBar(scroll: scroll, filter: filter, onSearch: { showSearch = true },   // op Apple TV zit Zoeken al in de menubalk
                       onTab: { app.selectedTab = $0 })
            #endif
        }
        .fullScreenCover(isPresented: $showSearch) { SearchView(modal: true) }
        .fullScreenCover(isPresented: $showCategories) { BrowseCategoriesView(modal: true) }
        .fullScreenCover(item: $browseOpen) { BrowseCategoryView(category: $0) }
        .parentGate171()   // build 171
        .background(Color.black)
        .task(id: prepareKey) { await prepare() }
        .task(id: newEpisodeTrigger) { await newEpisodeLoop() }   // build 195, build 196: elke 2 uur opnieuw
        .task(id: heroItems.map(\.id)) { await rotateHero() }
        .task(id: playlists.libraryVersion) {
            let v = playlists.libraryVersion
            guard indexVersion != v else { return }   // al gebouwd: niet bij elke terugkeer naar het tabblad
            // één keer per lijstversie gebouwd en gedeeld door Home, Films en Series
            let built = await HomeIndexCache.shared.index(for: lib, version: v)
            guard !Task.isCancelled else { return }
            index = built
            indexVersion = v
        }
        // Trakt-voortgang koppelen zodra de index er is of Trakt iets nieuws heeft (ook bij gewijzigd percentage)
        .task(id: TraktMatchKey(version: indexVersion, playback: trakt.playback)) { await matchTraktPlayback() }
        .task(id: playlists.libraryVersion) { if filter == .all { browse.refresh(playlists) } }
        .onAppear {
            if filter == .all { browse.refresh(playlists) }
            // build 143: startdiagnose (Home in beeld). Build 147: "klaar" = Home met de catalogus in beeld (niet meer
            // laden of filteren, hooguit 60 s wachten), plus een seconde om de rijen te tekenen
            if filter == .all {
                StartDiagnostics.shared.mark("home")
                if !StartDiagnostics.shared.has(StartDiag.finalMark) {
                    Task { @MainActor in
                        var waited = 0.0
                        while waited < 60 && (playlists.isLoading || playlists.isFiltering || playlists.library.isEmptyLibrary) {
                            try? await Task.sleep(nanoseconds: 250_000_000)
                            waited += 0.25
                        }
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        StartDiagnostics.shared.mark(StartDiag.finalMark)
                    }
                }
            }
        }
        // build 111: TMDB-rijen (12 uur bewaard) zodra de index er is; opnieuw bij ander profiel, taal of indeling
        .task(id: DiscoverKey(version: indexVersion, profile: store.activeProfileID, kinds: discoverKinds,
                              language: Localizer.shared.language)) { await loadDiscover() }
        // build 176: Nieuw en populair
        #if os(tvOS)
        .fullScreenCover(isPresented: $newPopular) { NewPopularView() }
        #else
        .sheet(isPresented: $newPopular) { NewPopularView() }
        #endif
        // build 111: TMDB-titels in Mijn lijst die dit apparaat nog niet kent (op een ander apparaat toegevoegd)
        .task(id: store.myList) { await resolveExternalMyList() }
        // build 151: rij Zenders opnieuw kiezen bij een nieuwe lijst, andere recente/favoriete zenders of ander profiel
        .task(id: LogoChannelsKey(version: playlists.libraryVersion, recent: store.recentChannels, favorites: store.favorites,
                                  profile: store.activeProfileID)) { await buildLogoChannels() }
        // build 143: posters voor Verder kijken opzoeken (ook voor oude items en items van andere apparaten)
        .task(id: continueCoverKey) { await resolveContinueCovers() }
        .task(id: collectionsKey) {
            let key = collectionsKey
            guard key != collectionsDone else { return }   // al bijgewerkt: niet bij elke terugkeer opnieuw
            // Build 56: wijzigingen (sync, nieuwe lijst) komen vaak vlak na elkaar; even wachten, en niet midden in
            // het scrollen herberekenen. De eerste keer meteen.
            if !collectionContent.isEmpty {
                try? await Task.sleep(nanoseconds: 300_000_000)
                await ScrollActivity.shared.waitUntilIdle()
                if Task.isCancelled { return }
            }
            let l = lib, list = store.activeCollections, src = pid, version = playlists.libraryVersion
            // buiten de hoofdthread, en per (lijst, server, collectie) bewaard: alleen gewijzigde collecties rekenen opnieuw
            let raw = await CollectionCache.shared.content(for: list, lib: l, version: version, source: src)
            // geen dubbele id's in de rijen (op de achtergrond)
            let out = await Task.detached(priority: .userInitiated) {
                raw.mapValues { c in
                    CollectionContent(channels: uniqueByID(c.channels), movies: uniqueByID(c.movies), series: uniqueByID(c.series))
                }
            }.value
            guard !Task.isCancelled else { return }
            if out != collectionContent { collectionContent = out }   // gelijk = Home niet opnieuw tekenen
            collectionsDone = key
        }
        .sheet(item: $collecting) { AddToCollectionSheet(target: $0) }
        .fullScreenCover(item: $category) { CategoryView(target: $0) }
        .resumeDialog($resumeChoice) { detail = $0 }
        .crossServerPrompt($prompt)
        #if !os(tvOS)
        .sheet(item: $detail) { DetailView(target: $0).presentationDragIndicator(.visible) }
        #else
        .fullScreenCover(item: $detail) { DetailView(target: $0) }
        #endif
        // build 160: beoordelingsprompt alleen op Home, en niet met een eigen blad of volledig scherm open
        .reviewPromptHost(enabled: filter == .all,
                          busy: detail != nil || category != nil || showSearch || showCategories || browseOpen != nil
                              || collecting != nil || resumeChoice != nil || prompt != nil)
    }

    // MARK: rijen

    @ViewBuilder private var rows: some View {
        switch filter {
        case .all:
            // Home: de rijen zoals ingesteld bij Mijn Bingr → Startscherm (per profiel)
            ForEach(homeSlots) { slot in homeSlot(slot) }
        case .movies:
            continueRow
            myListRows
            recentRow
            forYouRow
            top10MoviesRow
            traktPopularRow   // build 221
            ForEach(store.activeCollections) { c in collectionRow(c) }
        case .series:
            continueRow
            myListRows
            BingrTVSeriesRow { s in detail = .series(s) }   // build 226: eigen content van Bingr
            forYouRow
            top10SeriesRow
            ForEach(store.activeCollections) { c in collectionRow(c) }
        }

        if filter == .movies {
            ForEach(index.movieGroups.prefix(40)) { g in
                movieRow(g.id, Array(g.items.prefix(40)), all: g.items)
            }
        }
        if filter == .series {
            ForEach(index.seriesGroups.prefix(40)) { g in
                seriesRow(g.id, Array(g.items.prefix(40)), all: g.items)
            }
        }

        if lib.movies.isEmpty && lib.series.isEmpty && !playlists.isLoading && !playlists.isFiltering {
            VStack(spacing: 10) {
                Image(systemName: "film").font(.system(size: tvScaled(40))).foregroundStyle(Theme.secondary)
                Text(filter == .all ? L("This playlist only contains live TV.") : L("No titles found in this playlist."))
                    .foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity).padding(.top, 60)
        }
    }

    /// Eén rij op Home. Build 86: de vaste rijen zijn opgesplitst tot op de rij (Top 10 = twee rijen, "Rijen per
    /// categorie" = één rij per categorie), zodat er precies 5 rijen tussen Nu live en de rij Categorieën kunnen staan.
    enum HomeSlot: Hashable, Identifiable {
        case key(String)
        case top10Series, top10Movies
        /// Build 221: Populair op Trakt, direct onder de Top 10 films
        case traktPopular
        case movieGroup(String), seriesGroup(String)
        case browse
        /// Build 149: Ontdek categorieën
        case discover
        /// Build 151: rij Zenders (logo's)
        case channels
        /// Build 227: de rij BingrTV, direct boven Nieuw op Bingr
        case bingrTV
        var id: Self { self }
    }

    /// Rijen van het startscherm zoals ingesteld bij Mijn Bingr → Startscherm (per profiel), alleen die iets tonen.
    /// De rij Categorieën ("browse") staat standaard direct na "live" in de indeling; dan staan er precies 5 getoonde
    /// rijen tussen Nu live en Categorieën (hij is de 6e rij eronder; zijn er minder rijen, dan onderaan; staat Nu live uit of is hij leeg, dan telt de plek
    /// waar Nu live had gestaan). Heeft het profiel hem zelf ergens anders neergezet, dan staat hij daar.
    private var homeSlots: [HomeSlot] {
        let layout = store.homeLayout.effective(collections: store.activeCollections)
        let hasBrowse = !browse.index.isEmpty
        var slots: [(slot: HomeSlot, shown: Bool)] = []
        var liveAt: Int?
        var autoBrowse = false
        for (i, r) in layout.enumerated() {
            switch r.key {
            case "browse":
                if i > 0 && layout[i - 1].key == "live" { autoBrowse = r.visible }
                else if r.visible && hasBrowse { slots.append((.browse, true)) }
            case "live":
                liveAt = slots.count
                slots.append((.key("live"), r.visible && !liveChannels.list.isEmpty))
            case "top10":
                guard r.visible else { continue }
                // zoals Netflix: eerst de Top 10 series, daarna de films
                slots.append((.top10Series, !trendingSeries.isEmpty))
                slots.append((.top10Movies, !trendingMovies.isEmpty))
                slots.append((.traktPopular, !traktPopular.isEmpty))   // build 221
            case "categories":
                guard r.visible else { continue }
                for g in index.movieGroups.prefix(8) { slots.append((.movieGroup(g.id), true)) }
                for g in index.seriesGroups.prefix(8) { slots.append((.seriesGroup(g.id), true)) }
            default:
                guard r.visible else { continue }
                slots.append((.key(r.key), hasContent(r.key)))
            }
        }
        if autoBrowse && hasBrowse {
            var at = slots.count
            var seen = 0
            for j in ((liveAt ?? -1) + 1)..<max((liveAt ?? -1) + 1, slots.count) where slots[j].shown {
                seen += 1
                if seen == HomeLayout.browseOffset { at = j + 1; break }
            }
            slots.insert((.browse, true), at: min(at, slots.count))
        }
        var out = slots.filter { $0.shown }.map { $0.slot }
        // build 227: de rij BingrTV altijd op Home (als BingrTV zichtbaar is): direct boven Nieuw op Bingr
        if bingrTVStore.isVisible(spot: .series, enabled: bingrTVOn, store: store) {
            out.insert(.bingrTV, at: Build226.homeRowIndex(streaming: out.firstIndex(of: .key("streaming")),
                                                           mylist: out.firstIndex(of: .key("mylist")),
                                                           continueIndex: out.firstIndex(of: .key("continue"))))
        }
        // build 149: Ontdek categorieën direct na de rij Categorieën, anders als 4e rij
        if !discoverCategories.isEmpty {
            let at = out.firstIndex(of: .browse).map { $0 + 1 } ?? min(3, out.count)
            out.insert(.discover, at: at)
        }
        // build 151: rij Zenders direct na Ontdek categorieën (anders na Categorieën, anders als 4e rij)
        if !logoChannels.isEmpty {
            let at = (out.firstIndex(of: .discover) ?? out.firstIndex(of: .browse)).map { $0 + 1 } ?? min(3, out.count)
            out.insert(.channels, at: at)
        }
        return out
    }

    /// Build 149: de grootste zichtbare categorieën van de server (bibliotheek is al gefilterd)
    private var discoverCategories: [DiscoverCategory] {
        DiscoverCategory.build(browse.index, kids: store.activeProfile?.kids ?? false)
    }

    /// Build 149: rij Ontdek categorieën: tegels met posters en een gekleurde balk (of het logo van de dienst)
    @ViewBuilder private var discoverRow: some View {
        let items = discoverCategories
        if !items.isEmpty {
            let w = Theme.landscapeWidth * 1.15
            MediaRow(title: L("Discover categories")) {
                ForEach(items) { c in
                    let logo = providerLogos.logo(for: c.category.title)
                    Button { browseOpen = c.category } label: {
                        DiscoverCategoryTile(item: c, logo: logo).frame(width: w)
                    }
                    .cardButton()
                    .tileHover()
                    .accessibilityLabel("\(logo?.name ?? c.title), \(L("%d titles", c.count))")
                }
            }
            .onAppear { providerLogos.load() }
        }
    }

    // MARK: build 151: geen dubbele titels in de rijen (meer servers)

    private func dedupeKeys(_ m: Movie) -> [String] {
        HomeDedupe.titleKeys(series: false, title: ContentLanguage.searchTitle(m.title), year: m.year, tmdb: m.tmdbID, imdb: m.imdbID)
    }
    private func dedupeKeys(_ x: Series) -> [String] {
        HomeDedupe.titleKeys(series: true, title: ContentLanguage.searchTitle(x.title), year: x.year, tmdb: x.tmdbID, imdb: x.imdbID)
    }
    private func dedupeKeys(_ t: DetailTarget) -> [String] {
        switch t { case .movie(let m): return dedupeKeys(m); case .series(let x): return dedupeKeys(x) }
    }
    /// Bron in de audio-/app-taal eerst, dan de actieve server, dan de rest
    private func sourceRank(_ lang: ContentLanguage?, _ sid: UUID?) -> Int {
        HomeDedupe.rank(audio: lang?.audioBase, multi: (lang?.multi ?? false) || (lang?.dual ?? false),
                        preferredAudio: TrackPreferences.preferredAudio, appLanguage: TrackPreferences.appLanguage,
                        active: sid == nil || sid == pid)
    }
    private func sourceRank(_ t: DetailTarget) -> Int {
        switch t {
        case .movie(let m): return sourceRank(ContentLanguage.of(m), m.sourceID)
        case .series(let x): return sourceRank(ContentLanguage.of(x), x.sourceID)
        }
    }
    private func dedupeTitles(_ xs: [DetailTarget]) -> [DetailTarget] {
        HomeDedupe.unique(xs, keys: { (t: DetailTarget) in dedupeKeys(t) }, rank: { (t: DetailTarget) in sourceRank(t) })
    }
    private func dedupeTitles(_ xs: [Movie]) -> [Movie] {
        HomeDedupe.unique(xs, keys: { (m: Movie) in dedupeKeys(m) }, rank: { (m: Movie) in sourceRank(ContentLanguage.of(m), m.sourceID) })
    }
    private func dedupeTitles(_ xs: [Series]) -> [Series] {
        HomeDedupe.unique(xs, keys: { (x: Series) in dedupeKeys(x) }, rank: { (x: Series) in sourceRank(ContentLanguage.of(x), x.sourceID) })
    }

    struct LogoChannelsKey: Equatable {
        var version: Int
        var recent: [String]
        var favorites: Set<String>
        var profile: UUID?
    }

    /// Build 151: zenders voor de rij Zenders: recent bekeken en favorieten (van de open server) eerst, aangevuld uit de
    /// grootste zichtbare live-categorieën; hooguit 15. De lijst is al gefilterd (verborgen categorieën, kinderslot en
    /// bij een kinderprofiel alleen kinderzenders die het kinderfilter toelaat).
    private func buildLogoChannels() async {
        guard filter == .all, let pid else { logoChannels = []; return }
        let channels = lib.channels
        guard !channels.isEmpty else { if !logoChannels.isEmpty { logoChannels = [] }; return }
        let p = pid.uuidString
        func local(_ k: String) -> String? {
            guard k.count > p.count + 1, k.prefix(p.count).caseInsensitiveCompare(p) == .orderedSame else { return nil }
            return String(k.dropFirst(p.count + 1))
        }
        let favKeys = store.favorites.sorted { cross.addedAt($0, field: "favorites") > cross.addedAt($1, field: "favorites") }
        let first = (store.recentChannels + favKeys).compactMap(local)
        let picked = await Task.detached(priority: .utility) { () -> [Channel] in
            var byID: [String: Channel] = [:]
            var order: [String] = [], ids: [String: [String]] = [:]
            for c in channels {
                if byID[c.id] == nil { byID[c.id] = c }
                if ids[c.group] == nil { order.append(c.group) }
                ids[c.group, default: []].append(c.id)
            }
            let groups = order.map { (group: $0, ids: ids[$0] ?? []) }
            let pick = ChannelLogoRow.pick(first: first.filter { byID[$0] != nil }, groups: groups,
                                           hasLogo: { byID[$0]?.logo != nil }, max: 30)
            // build 151: dezelfde zender (opgeschoonde naam, bijv. in twee categorieën of in HD en SD) één keer
            return Array(HomeDedupe.unique(pick.compactMap { byID[$0] }, keys: { [HomeDedupe.channelKey($0.name)] }).prefix(15))
        }.value
        guard !Task.isCancelled else { return }
        if picked.map(\.id) != logoChannels.map(\.id) { logoChannels = picked }
    }

    /// Build 151: rij Zenders: het logo van de zender op een neutrale achtergrond (zonder logo de opgeschoonde naam),
    /// eronder klein het programma van nu; klikken start de zender meteen
    @ViewBuilder private var logoChannelsRow: some View {
        let list = logoChannels
        if !list.isEmpty {
            let w = Theme.landscapeWidth * 0.62
            MediaRow(title: L("Channels")) {
                ForEach(list) { c in
                    let now = lib.nowPlaying(c)
                    let name = CategoryName.clean(c.name, title: true)
                    Button {
                        app.play(Playables.channel(c, now: now), zap: list)
                    } label: {
                        VStack(alignment: .leading, spacing: tvScaled(5)) {
                            ZStack {
                                Color(hex: 0x1C1C1E)
                                if c.logo != nil {
                                    RemoteImage(url: c.logo, contentMode: .fit, placeholder: name, maxPixel: 360)
                                        .padding(tvScaled(14))
                                } else {
                                    Text(name).font(.system(size: tvScaled(15), weight: .bold)).foregroundStyle(.white.opacity(0.9))
                                        .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7).padding(tvScaled(10))
                                }
                            }
                            .frame(width: w, height: w * 0.5625)
                            .clipShape(RoundedRectangle(cornerRadius: tvScaled(8)))
                            Text(now?.title ?? name).font(.system(size: tvScaled(11)))
                                .foregroundStyle(Theme.secondary).lineLimit(1)
                                .frame(width: w, alignment: .leading)
                        }
                    }
                    .cardButton()
                    .tileHover()
                    .accessibilityLabel(now.map { "\(name), \($0.title)" } ?? name)
                    .contextMenu {
                        Button { collecting = .channel(c) } label: {
                            Label(L("Add to collection…"), systemImage: "rectangle.stack.badge.plus")
                        }
                    }
                }
            }
        }
    }

    /// Toont deze vaste rij (of collectie) iets?
    private func hasContent(_ key: String) -> Bool {
        switch key {
        case "continue": return !continueWatching.isEmpty
        case "mylist": return !(myListMovies.isEmpty && myListSeries.isEmpty)
        case "recent": return !index.recentTitles.isEmpty   // build 111: Home = films én series, laatste 30 dagen
        case "upcoming": return !(discover[.upcoming] ?? []).isEmpty
        case "nowplaying": return !(discover[.cinema] ?? []).isEmpty   // build 152: Nu in de bioscoop
        case "streaming": return !newOnBingrItems.isEmpty   // build 140: Nieuw op Bingr uit je bibliotheek
        case "foryou": return !forYou.isEmpty && forYouOn
        case "movies": return !index.popularMovies.isEmpty
        case "series": return !index.popularSeries.isEmpty
        default:
            guard key.hasPrefix(HomeLayout.collectionPrefix),
                  let c = store.collection(String(key.dropFirst(HomeLayout.collectionPrefix.count))) else { return false }
            let content = collectionContent[c.id] ?? CollectionContent()
            return !(content.channels.isEmpty && content.movies.isEmpty && content.series.isEmpty)
                || !cross.collectionContent(c, active: pid).isEmpty
        }
    }

    @ViewBuilder private func homeSlot(_ slot: HomeSlot) -> some View {
        switch slot {
        case .top10Series: top10SeriesRow
        case .top10Movies: top10MoviesRow
        case .traktPopular: traktPopularRow
        case .movieGroup(let id):
            if let g = index.movieGroups.first(where: { $0.id == id }) { movieRow(g.id, Array(g.items.prefix(40)), all: g.items) }
        case .seriesGroup(let id):
            if let g = index.seriesGroups.first(where: { $0.id == id }) { seriesRow(g.id, Array(g.items.prefix(40)), all: g.items) }
        case .browse: browseRow
        case .discover: discoverRow
        case .channels: logoChannelsRow
        case .bingrTV: BingrTVSeriesRow { s in detail = .series(s) }
        case .key(let key): homeRow(key)
        }
    }

    @ViewBuilder private func homeRow(_ key: String) -> some View {
        switch key {
        case "continue": continueRow
        case "mylist": myListRows
        case "recent": recentRow
        case "upcoming": discoverRow(.upcoming)
        case "nowplaying": discoverRow(.cinema)   // build 152
        case "streaming": newOnBingrRow
        case "foryou": forYouRow
        case "live": favoriteChannelsRow
        case "movies":
            let top = index.popularMovies
            if !top.isEmpty { movieRow(L("Movies"), Array(top.prefix(30)), all: top) }
        case "series":
            let top = index.popularSeries
            if !top.isEmpty { seriesRow(L("Series"), Array(top.prefix(30)), all: top) }
        default:
            if key.hasPrefix(HomeLayout.collectionPrefix),
               let c = store.collection(String(key.dropFirst(HomeLayout.collectionPrefix.count))) {
                collectionRow(c)
            }
        }
    }

    /// Build 86: rij Categorieën: de grootste genres (en categorieën van je server) als tegels, met als laatste
    /// "Alle categorieën".
    @ViewBuilder private var browseRow: some View {
        let tiles = browse.index.homeTiles()
        if !tiles.isEmpty {
            let w = Theme.landscapeWidth * 0.8
            MediaRow(title: L("Categories"), onSeeAll: { showCategories = true }) {
                ForEach(tiles) { c in
                    Button { browseOpen = c } label: {
                        BrowseCategoryTile(title: c.title, count: c.count(.all), covers: c.covers(.all), colors: c.colors)
                            .frame(width: w)
                    }
                    .cardButton()
                    .tileHover()
                    .accessibilityLabel("\(c.title), \(L("%d titles", c.count(.all)))")
                }
                Button { showCategories = true } label: { BrowseAllTile().frame(width: w) }
                    .cardButton()
                    .tileHover()
            }
        }
    }

    @ViewBuilder private var top10MoviesRow: some View {
        let kids = store.activeProfile?.kids ?? false
        if !trendingMovies.isEmpty {
            top10Row(kids ? L("Top 10 kids movies") : L("Top 10 movies today"), movies: Array(trendingMovies.prefix(10)))
        }
    }

    /// Build 221: Populair op Trakt (films en series door elkaar), alleen met Trakt gekoppeld en op het hoofdprofiel
    @ViewBuilder private var traktPopularRow: some View {
        let items = traktPopular.filter { t in
            switch (filter, t) {
            case (.movies, .series), (.series, .movie): return false
            default: return true
            }
        }
        if items.count >= TraktRows221.minPopular && trakt.isLoggedIn && store.isMainActive {
            let title = L("Popular")
            MediaRow(title: title, onSeeAll: { category = CategoryTarget(title: title, items: items) }) {
                ForEach(items) { t in
                    Button { detail = t } label: {
                        switch t {
                        case .movie(let m):
                            PosterCard(title: m.title, poster: m.poster,
                                       watched: Playables.isWatched(movie: m, imdb: trakt.imdb(for: m)),
                                       badge: L("MOVIE"), badgeAlignment: .topLeading, language: ContentLanguage.of(m))
                                .titlePreview176(.movie(m))
                        case .series(let s):
                            PosterCard(title: s.title, poster: s.poster,
                                       watched: Playables.isSeriesWatched(s, imdb: trakt.imdb(for: s)), badge: L("SERIES"), watchedEpisodes: Playables.watchedEpisodeCount(s, imdb: trakt.imdb(for: s)),
                                       badgeAlignment: .topLeading, language: ContentLanguage.of(s))
                                .titlePreview176(.series(s))
                        }
                    }
                    .cardButton()
                }
            }
        }
    }

    /// Build 221: Populair van Trakt (`/movies/popular` en `/shows/popular`), gekoppeld aan de servers van het account
    /// (titel + jaar), films en series afwisselend, hooguit 20. Zonder Trakt, op een ander profiel dan het hoofdprofiel
    /// en op een kinderprofiel: geen rij.
    private func loadTraktPopular(matcher: TitleMatcher, others: [(UUID, Library)], kids: Bool) async {
        guard store.isMainActive, trakt.isLoggedIn, !kids else { if !traktPopular.isEmpty { traktPopular = [] }; return }
        async let pm = trakt.popular(shows: false)
        async let ps = trakt.popular(shows: true)
        let (m, x) = await (pm, ps)
        guard !Task.isCancelled else { return }
        func ext(_ l: [TraktSync.TraktMedia]) -> [ExternalTitle] { l.compactMap { t in t.title.map { ExternalTitle(titles: [$0], year: t.year) } } }
        let other = await AccountLibrary.shared.othersMatcher(others)
        var movies: [DetailTarget] = [], shows: [DetailTarget] = []
        for e in ext(m).prefix(40) {
            if let hit = matcher.movies([e], limit: 1).first { movies.append(.movie(hit)) }
            else if let hit = other?.movies([e], limit: 1).first { movies.append(.movie(hit)) }
        }
        for e in ext(x).prefix(40) {
            if let hit = matcher.series([e], limit: 1).first { shows.append(.series(hit)) }
            else if let hit = other?.series([e], limit: 1).first { shows.append(.series(hit)) }
        }
        var byID: [String: DetailTarget] = [:]
        func k(_ t: DetailTarget) -> String { (t.isSeries ? "s|" : "m|") + t.id }
        for t in movies + shows { byID[k(t)] = t }
        let order = TraktRows221.interleave(movies.map(k), shows.map(k), limit: TraktRows221.maxPopular)
        let result = dedupeTitles(order.compactMap { byID[$0] })
        if result != traktPopular { traktPopular = result }
    }

    @ViewBuilder private var top10SeriesRow: some View {
        let kids = store.activeProfile?.kids ?? false
        if !trendingSeries.isEmpty {
            top10Row(kids ? L("Top 10 kids series") : L("Top 10 series today"), series: Array(trendingSeries.prefix(10)))
        }
    }

    /// Favoriete zenders; zonder favorieten de laatst bekeken zenders.
    /// Build 128: van alle servers (andere servers via CrossServer); dezelfde zender op twee servers één keer.
    private var liveChannels: (list: [Channel], favs: [Channel]) {
        _ = cross.version
        func channel(_ k: String) -> Channel? {
            if let p = pid, isActive(k) { return index.channel(forKey: k, playlist: p) }
            return cross.channel(forKey: k)
        }
        let favKeys = store.favorites.sorted { cross.addedAt($0, field: "favorites") > cross.addedAt($1, field: "favorites") }
        let favs = CrossServer.dedupe(uniqueByID(favKeys.compactMap(channel)), identity: CrossServer.identity)
        let recent = favs.isEmpty ? CrossServer.dedupe(store.recentChannels.compactMap(channel), identity: CrossServer.identity) : []
        return (favs.isEmpty ? recent : favs, favs)
    }

    /// Hoort deze sleutel bij de open server? (server-id hoofdletterongevoelig)
    private func isActive(_ key: String) -> Bool {
        guard let pid, let bar = key.firstIndex(of: "|") else { return false }
        return key[..<bar].caseInsensitiveCompare(pid.uuidString) == .orderedSame
    }

    @ViewBuilder private var favoriteChannelsRow: some View {
        let lc = liveChannels
        let list = lc.list, favs = lc.favs
        if !list.isEmpty {
            MediaRow(title: favs.isEmpty ? L("Recently watched channels") : L("Favorite channels")) {
                ForEach(list) { c in
                    Button {
                        CrossServerOpen.channel(c, list: favs.isEmpty ? .recentChannels : .favorites,
                                                onChannel: { app.play(Playables.channel($0, now: lib.nowPlaying($0)), zap: list) },
                                                onPrompt: { prompt = $0 })
                    } label: {
                        ChannelCard(channel: c, now: lib.nowPlaying(c), favorite: !favs.isEmpty)
                    }
                    .cardButton()
                    .contextMenu {
                        Button { collecting = .channel(c) } label: {
                            Label(L("Add to collection…"), systemImage: "rectangle.stack.badge.plus")
                        }
                    }
                }
            }
        }
    }

    /// Rij van een eigen collectie (op Films/Series alleen de films of series daaruit).
    @ViewBuilder private func collectionRow(_ c: BingrCollection) -> some View {
        let content = mergedCollection(c)
        let channels = filter == .all ? content.channels : []
        let movies = filter == .series ? [] : content.movies
        let series = filter == .movies ? [] : content.series
        if !(channels.isEmpty && movies.isEmpty && series.isEmpty) {
            let titles: [DetailTarget] = movies.map { .movie($0) } + series.map { .series($0) }
            MediaRow(title: c.name, onSeeAll: seeAll(c.name, titles)) {
                ForEach(channels.prefix(40)) { ch in
                    Button {
                        CrossServerOpen.channel(ch, list: .collection(c.id),
                                                onChannel: { app.play(Playables.channel($0, now: lib.nowPlaying($0)), zap: channels) },
                                                onPrompt: { prompt = $0 })
                    } label: {
                        ChannelCard(channel: ch, now: lib.nowPlaying(ch))
                    }
                    .cardButton()
                    .contextMenu { collectionItemMenu(c, .init(type: .channel, id: ch.id, sid: ch.sourceID?.uuidString)) }
                }
                ForEach(titles.prefix(60)) { t in
                    Button { open(t, .collection(c.id)) } label: {
                        switch t {
                        case .movie(let m):
                            PosterCard(title: m.title, poster: m.poster, imdbID: trakt.imdb(for: m),
                                       watched: Playables.isWatched(movie: m, imdb: trakt.imdb(for: m)),
                                       progress: store.progress[m.id]?.fraction, language: ContentLanguage.of(m))
                                .titlePreview176(.movie(m))
                        case .series(let se):
                            let imdb = trakt.imdb(for: se)
                            PosterCard(title: se.title, poster: se.poster, imdbID: imdb,
                                       watched: Playables.isSeriesWatched(se, imdb: imdb), watchedEpisodes: Playables.watchedEpisodeCount(se, imdb: imdb),
                                           newEpisodes: newCounts.count(for: se, active: pid), language: ContentLanguage.of(se))
                                .titlePreview176(.series(se))
                        }
                    }
                    .cardButton()
                    .contextMenu {
                        collectionItemMenu(c, t.isSeries ? .init(type: .series, id: t.id, sid: t.sourceID?.uuidString)
                                                         : .init(type: .movie, id: t.id, sid: t.sourceID?.uuidString))
                    }
                }
            }
        }
    }

    /// Build 128: collectie met de items van andere servers erbij (dezelfde titel op twee servers één keer)
    private func mergedCollection(_ c: BingrCollection) -> CollectionContent {
        var content = collectionContent[c.id] ?? CollectionContent()
        let other = cross.collectionContent(c, active: pid)
        guard !other.isEmpty else { return content }
        content.channels = CrossServer.dedupe(uniqueByID(content.channels + other.channels), identity: CrossServer.identity)
        content.movies = CrossServer.dedupe(uniqueByID(content.movies + other.movies), identity: CrossServer.identity)
        content.series = CrossServer.dedupe(uniqueByID(content.series + other.series), identity: CrossServer.identity)
        return content
    }

    /// Titel openen; van een andere server en nog niet gevonden → eerst zoeken, anders de melding (build 128)
    private func open(_ t: DetailTarget, _ list: CrossServer.ListKind) {
        CrossServerOpen.title(t, list: list, onTarget: { detail = $0 }, onPrompt: { prompt = $0 })
    }

    private func seeAll(_ title: String, _ items: [DetailTarget]) -> (() -> Void)? {
        guard items.count > 6 else { return nil }
        return { category = CategoryTarget(title: title, items: items) }
    }

    @ViewBuilder private func collectionItemMenu(_ c: BingrCollection, _ item: CollectionItem) -> some View {
        if c.kind == .manual {
            Button(role: .destructive) { store.toggleInCollection(c.id, item) } label: {
                Label(L("Remove from collection"), systemImage: "minus.circle")
            }
        }
        Button { collecting = CollectionTarget(item: item, title: c.name) } label: {
            Label(L("Add to collection…"), systemImage: "rectangle.stack.badge.plus")
        }
    }

    @ViewBuilder private var myListRows: some View {
        if filter == .all {
            // Home: films én series uit Mijn lijst in één rij
            let mine: [DetailTarget] = myListMovies.map { DetailTarget.movie($0) } + myListSeries.map { DetailTarget.series($0) }
            if !mine.isEmpty {
                MediaRow(title: L("My List"), onSeeAll: { category = CategoryTarget(title: L("My List"), items: mine) }) {
                    ForEach(mine) { t in
                        Button { open(t, .myList) } label: {
                            switch t {
                            case .movie(let m):
                                PosterCard(title: m.title, poster: m.poster, imdbID: trakt.imdb(for: m),
                                           watched: Playables.isWatched(movie: m, imdb: trakt.imdb(for: m)), progress: store.progress[m.id]?.fraction, language: ContentLanguage.of(m))
                                    .titlePreview176(.movie(m))
                            case .series(let se) where Build226.isOwnID(se.id):   // build 229: BingrTV in de gewone Mijn lijst
                                PosterCard(title: se.title, poster: se.poster, watchedEpisodes: Playables.watchedEpisodeCount(se, imdb: nil))
                            case .series(let se):
                                let imdb = trakt.imdb(for: se)
                                PosterCard(title: se.title, poster: se.poster, imdbID: imdb,
                                           watched: Playables.isSeriesWatched(se, imdb: imdb), watchedEpisodes: Playables.watchedEpisodeCount(se, imdb: imdb), language: ContentLanguage.of(se))
                                    .titlePreview176(.series(se))
                            }
                        }
                        .cardButton()
                    }
                }
            }
        }
        if filter == .movies {
            let mine = myListMovies
            if !mine.isEmpty { movieRow(L("My List"), mine, all: mine) }
        }
        if filter == .series {
            let mine = myListSeries
            if !mine.isEmpty { seriesRow(L("My List"), mine, all: mine, banner: true) }
        }
    }

    @ViewBuilder private var recentRow: some View {
        if filter == .all {
            // build 111: "Nieuw toegevoegd": films én series van de laatste 30 dagen, nieuwste eerst (max. 30)
            let items = index.recentTitles
            if !items.isEmpty {
                MediaRow(title: L("Recently added"), onSeeAll: seeAll(L("Recently added"), items)) {
                    ForEach(items) { t in titleButton(t) }
                }
            }
        } else {
            let all = index.recent
            if !all.isEmpty { movieRow(L("Recently added"), Array(all.prefix(30)), all: all) }
        }
    }

    /// Mijn lijst via de opgeslagen sleutels (snel), niet door de hele bibliotheek te lopen.
    /// Build 111: plus TMDB-titels (Binnenkort / Nieuw op streamingdiensten) die niet in je bibliotheek staan.
    /// Build 128: Mijn lijst over alle servers, laatst toegevoegd eerst; dezelfde titel op twee servers één tegel
    /// (die van de open server gaat voor).
    private var myListMovies: [Movie] {
        guard let pid else { return [] }
        _ = cross.version
        let ext = showExternalInMyList
        var mine: [(Movie, Double)] = [], other: [(Movie, Double)] = []
        // build 141: herkomst per sleutel zoals in de zelftest (MyListID): open server, TMDB-titel of andere server
        for k in store.myList {
            switch MyListID.origin(of: k, activeSID: pid.uuidString) {
            case .active?:
                if let m = index.movie(forKey: k, playlist: pid) { mine.append((m, cross.addedAt(k, field: "myList"))) }
            case .external?:
                if ext, let m = DiscoverKnown.shared.movie(forKey: k, playlist: pid) { mine.append((m, cross.addedAt(k, field: "myList"))) }
            case .otherServer?:
                if let m = cross.movie(forKey: k) { other.append((m, cross.addedAt(k, field: "myList"))) }
            case nil: break
            }
        }
        return dedupeTitles(Self.ordered(mine + other, identity: CrossServer.identity))   // build 151
    }
    /// Build 229: BingrTV-series in de gewone Mijn lijst (`bingrtv|bingrtv:<uuid>`), met de tijd van toevoegen
    private var bingrTVMyListSeries: [(Series, Double)] {
        guard bingrTVStore.isVisible(spot: .series, enabled: bingrTVOn, store: store) else { return [] }
        let entries = Build229.orderedMyList(keys: Array(store.myList), at: { cross.addedAt($0, field: "myList") },
                                             items: bingrTVStore.items, shows: bingrTVStore.shows)
        return entries.map { (bingrTVStore.series($0.show), $0.at) }
    }
    private var myListSeries: [Series] {
        let bingr = filter == .movies ? [] : bingrTVMyListSeries
        guard let pid else { return Self.ordered(bingr, identity: CrossServer.identity) }
        _ = cross.version
        let ext = showExternalInMyList
        var mine: [(Series, Double)] = [], other: [(Series, Double)] = []
        for k in store.myList {
            switch MyListID.origin(of: k, activeSID: pid.uuidString) {
            case .active?:
                if let s = index.series(forKey: k, playlist: pid) { mine.append((s, cross.addedAt(k, field: "myList"))) }
            case .external?:
                if ext, let s = DiscoverKnown.shared.series(forKey: k, playlist: pid) { mine.append((s, cross.addedAt(k, field: "myList"))) }
            case .otherServer?:
                if let s = cross.series(forKey: k) { other.append((s, cross.addedAt(k, field: "myList"))) }
            case nil: break
            }
        }
        return dedupeTitles(Self.ordered(mine + other + bingr, identity: CrossServer.identity))   // build 151/229
    }

    /// Eén tegel per titel (de eerste, dus de open server), daarna laatst toegevoegd eerst (bij gelijke tijd op titel)
    private static func ordered<T: Identifiable>(_ items: [(T, Double)], identity: (T) -> String) -> [T] where T.ID == String {
        var seenID = Set<String>(), seenWork = Set<String>()
        let kept = items.filter { seenID.insert($0.0.id).inserted && seenWork.insert(identity($0.0)).inserted }
        return kept.sorted { a, b in a.1 != b.1 ? a.1 > b.1 : identity(a.0) < identity(b.0) }.map { $0.0 }
    }
    /// TMDB-titels alleen zonder leeftijdsgrens (die profielen zien alleen hun eigen, gefilterde bibliotheek)
    private var showExternalInMyList: Bool {
        _ = discoverKnownTick   // opnieuw tekenen zodra titels van een ander apparaat opgezocht zijn
        return store.activeProfile?.effectiveAgeLimit == nil
    }

    // MARK: build 111: Binnenkort op Bingr / Nieuw op Bingr (TMDB; namen sinds build 112)

    /// Rijen die in de Home-indeling aan staan (alleen die worden opgehaald)
    private var discoverKinds: [DiscoverKind] {
        guard filter == .all else { return [] }
        let rows = store.homeLayout.effective(collections: store.activeCollections)
        // build 140: Nieuw op Bingr komt uit je eigen bibliotheek (NewOnBingr), niet meer van TMDB
        return DiscoverKind.allCases.filter { k in k != .streaming && rows.contains { $0.key == k.homeKey && $0.visible } }
    }

    @ViewBuilder private func discoverRow(_ kind: DiscoverKind) -> some View {
        // build 151: dezelfde titel (op meer servers) één keer
        let list = HomeDedupe.unique(discover[kind] ?? [], keys: { (e: DiscoverEntry) -> [String] in e.match.map { dedupeKeys($0) } ?? ["e|" + e.item.id] },
                                     rank: { (e: DiscoverEntry) -> Int in e.match.map { sourceRank($0) } ?? 9 })
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: tvScaled(4)) {
                MediaRow(title: kind.title, onSeeAll: kind == .upcoming ? { newPopular = true } : nil) {
                    ForEach(list) { e in
                        if let m = e.match {
                            titleButton(m)
                        } else {
                            Button { detail = e.item.target } label: {
                                // build 112: datum als rood label linksboven (zoals SERIE/FILM)
                                PosterCard(title: e.item.title, poster: e.item.poster, badge: e.item.dateLabel,
                                           badgeAlignment: .topLeading)
                            }
                            .cardButton()
                            .contextMenu {
                                if let pid {
                                    Button { store.toggleMyList(pid, e.item.id); PlusCheckFeedback.toggled() } label: {
                                        Label(store.inMyList(pid, e.item.id) ? L("Remove from My List") : L("Add to My List"),
                                              systemImage: PlusCheckGlyph.symbol(store.inMyList(pid, e.item.id)))
                                    }
                                }
                            }
                        }
                    }
                }
                // build 112: geen bronvermelding meer onder de rij (staat in Instellingen → Over)
            }
        }
    }

    /// Build 140: Nieuw op Bingr (op Films/Series alleen dat soort)
    private var newOnBingrItems: [DetailTarget] {
        newOnBingr.filter { t in
            switch (filter, t) {
            case (.movies, .series), (.series, .movie): return false
            default: return true
            }
        }
    }

    @ViewBuilder private var newOnBingrRow: some View {
        let items = newOnBingrItems
        if !items.isEmpty {
            MediaRow(title: L("New on Bingr"), onSeeAll: seeAll(L("New on Bingr"), items)) {
                // build 141: met het label Film/Serie, zoals bij Voor jou
                ForEach(items) { t in titleButton(t, kindBadge: true) }
            }
        }
    }

    /// Build 140: het billboard wisselt vanzelf (om de 8 seconden), niet tijdens het afspelen.
    private func rotateHero() async {
        guard heroItems.count > 1 else { return }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(HeroRotation.interval * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if app.playing != nil || Screenshots.isActive { continue }
            // build 141: de selectie kan intussen leeg of korter zijn (bijv. ander profiel of bibliotheek ververst,
            // terwijl deze taak nog niet geannuleerd is, zoals op een tabblad dat niet in beeld is): nooit delen door
            // nul of buiten de lijst lezen
            let items = heroItems
            guard items.count > 1 else { return }
            heroIndex = (min(max(heroIndex, 0), items.count - 1) + 1) % items.count
            withAnimation(.easeInOut(duration: 0.6)) { hero = items[heroIndex] }
        }
    }

    /// Build 140: de vaste selectie voor het billboard: om en om uit Voor jou (op volgorde van relevantie) en Nieuw op
    /// Bingr, maximaal 8, met poster en van het soort van dit tabblad. Geen willekeur per opening.
    private func updateHeroItems(forYouRanked: [DetailTarget]) {
        guard !Screenshots.isActive else { return }
        func ok(_ t: DetailTarget) -> Bool {
            switch (filter, t) {
            case (.movies, .series), (.series, .movie): return false
            default: return t.posterURL != nil
            }
        }
        let fy = forYouRanked.filter(ok), nw = newOnBingr.filter(ok)
        let ids = HeroRotation.pick(forYou: fy.map(\.id), new: nw.map(\.id))
        let byID = Dictionary((fy + nw).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var items = HeroRotation.rotated(ids.compactMap { byID[$0] }, day: HeroRotation.day(Date()))
        if items.isEmpty {
            // nog niets: de Top 10 van vandaag (vaste volgorde)
            var t: [DetailTarget] = []
            if filter != .series { t += trendingMovies.prefix(4).map { .movie($0) } }
            if filter != .movies { t += trendingSeries.prefix(4).map { .series($0) } }
            items = HeroRotation.rotated(t.filter(ok), day: HeroRotation.day(Date()))
        }
        guard !items.isEmpty, items.map(\.id) != heroItems.map(\.id) else { return }
        heroItems = items
        heroIndex = 0
        if hero?.id != items[0].id { withAnimation(.easeInOut(duration: 0.4)) { hero = items[0] } }
    }

    /// Poster van een titel uit je bibliotheek (film of serie), met het gewone menu.
    /// `kindBadge` (build 141): label FILM/SERIE linksboven, zoals bij Voor jou (rij Nieuw op Bingr)
    @ViewBuilder private func titleButton(_ t: DetailTarget, kindBadge: Bool = false) -> some View {
        switch t {
        case .movie(let m):
            let imdb = trakt.imdb(for: m)
            Button { detail = t } label: {
                PosterCard(title: m.title, poster: m.poster, imdbID: imdb,
                           watched: Playables.isWatched(movie: m, imdb: imdb),
                           progress: store.progress[m.id]?.fraction,
                           badge: kindBadge ? L("MOVIE") : nil, badgeAlignment: .topLeading, language: ContentLanguage.of(m))
                    .titlePreview176(.movie(m))
            }
            .cardButton()
            .contextMenu { movieMenu(m, imdb: imdb) }
        case .series(let s):
            let imdb = trakt.imdb(for: s)
            Button { detail = t } label: {
                PosterCard(title: s.title, poster: s.poster, imdbID: imdb,
                           watched: Playables.isSeriesWatched(s, imdb: imdb), badge: kindBadge ? L("SERIES") : nil,
                           watchedEpisodes: Playables.watchedEpisodeCount(s, imdb: imdb),
                           badgeAlignment: .topLeading, language: ContentLanguage.of(s))
                    .titlePreview176(.series(s))
            }
            .cardButton()
            .contextMenu {
                // build 140: de eigen server van de serie (een serie van een andere server kwam anders met de sleutel
                // van de open server in Mijn lijst en verscheen daar niet)
                if let pid = s.sourceID ?? pid {
                    Button { store.toggleMyList(pid, s.id); PlusCheckFeedback.toggled() } label: {
                        Label(store.inMyList(pid, s.id) ? L("Remove from My List") : L("Add to My List"),
                              systemImage: PlusCheckGlyph.symbol(store.inMyList(pid, s.id)))
                    }
                }
                Button { collecting = .series(s) } label: {
                    Label(L("Add to collection…"), systemImage: "rectangle.stack.badge.plus")
                }
                BlockTitleMenuItem(target: .series(s), server: pid)   // build 171
                LockTitleMenuItem(target: .series(s), server: pid)   // build 176
            }
        }
    }

    /// Eerst wat al bewaard is (meteen), daarna het netwerk (12 uur bewaard); koppelen aan je bibliotheek op de
    /// achtergrond. Kinderprofiel: animatie/familie; profiel met leeftijdsgrens: alleen titels uit de eigen bibliotheek.
    private func loadDiscover() async {
        let kinds = discoverKinds
        guard !kinds.isEmpty else { if !discover.isEmpty { discover = [:] }; return }
        guard indexVersion >= 0, !lib.movies.isEmpty || !lib.series.isEmpty else { return }
        let profile = store.activeProfile
        let kids = profile?.kids ?? false
        let onlyLibrary = profile?.effectiveAgeLimit != nil
        let idx = index
        let matcher = await MatcherCache.shared.matcher(for: lib, key: matcherKey)
        guard !Task.isCancelled else { return }
        var out: [DiscoverKind: [DiscoverEntry]] = [:]
        for k in kinds {
            let cached = await Task.detached(priority: .utility) { DiscoverStore.cached(k, kids: kids) }.value
            // build 112: Nieuw op Bingr alleen met titels uit je bibliotheek (k.onlyLibrary)
            if !cached.isEmpty { out[k] = await DiscoverStore.match(cached, matcher: matcher, index: idx, onlyLibrary: onlyLibrary || k.onlyLibrary) }
        }
        guard !Task.isCancelled else { return }
        if out != discover { discover = out }
        for k in kinds {
            let items = await DiscoverStore.shared.get(k, kids: kids)
            guard !Task.isCancelled else { return }
            out[k] = await DiscoverStore.match(items, matcher: matcher, index: idx, onlyLibrary: onlyLibrary || k.onlyLibrary)
        }
        guard !Task.isCancelled else { return }
        if out != discover { discover = out }
    }

    private func resolveExternalMyList() async {
        guard let pid else { return }
        // server-id hoofdletterongevoelig (web/Android/Samsung TV schrijven hem soms met kleine letters)
        // build 141: TMDB-titels onder elke server-id (zie MyListID.origin)
        _ = pid
        let ids = store.myList.compactMap { k -> String? in
            guard let bar = k.firstIndex(of: "|") else { return nil }
            let id = String(k[k.index(after: bar)...])
            return DiscoverItem.isExternal(id) ? id : nil
        }
        guard !ids.isEmpty else { return }
        let missing = await Task.detached(priority: .utility) { ids.filter { !DiscoverKnown.shared.contains($0) } }.value
        guard !missing.isEmpty else { return }
        if await DiscoverStore.shared.resolve(missing), !Task.isCancelled { discoverKnownTick += 1 }
    }

    /// P0-fix: voorheen `lib.movies.first(where: { trakt.imdb(for: $0) == imdb })` op de hoofdthread: per Trakt-item
    /// de hele bibliotheek door, met titel-opschoning (regex) per film. Bij tienduizenden films seconden vast, en dat
    /// in alle drie de tabbladen bij elke terugkeer en na elke Trakt-sync (bijv. na het kijken). Nu: IMDb-index, dan
    /// de gedeelde titel-index (op de achtergrond gebouwd) en alleen die ene kandidaat controleren.
    private func matchTraktPlayback() async {
        let key = TraktMatchKey(version: indexVersion, playback: trakt.playback)
        guard key != traktMatchedKey else { return }
        let items = trakt.playback.filter { $0.type == "movie" }
        guard !items.isEmpty else {
            if !traktContinue.isEmpty { traktContinue = [] }
            traktMatchedKey = key
            return
        }
        guard indexVersion >= 0 else { return }   // eerst de index
        let idx = index, l = lib, mk = matcherKey
        var matcher: TitleMatcher?
        var out: [ContinueItem] = []
        var seen = Set<String>()
        for p in items {
            guard let imdb = p.imdb else { continue }
            var found = idx.movie(imdb: imdb)
            if found == nil, !p.title.isEmpty {
                if matcher == nil { matcher = await MatcherCache.shared.matcher(for: l, key: mk) }
                if Task.isCancelled { return }
                if let c = matcher?.movie(ExternalTitle(titles: [p.title], year: nil)), trakt.imdb(for: c) == imdb { found = c }
            }
            guard let m = found, seen.insert(m.id).inserted else { continue }   // geen dubbele id's in de rij
            out.append(ContinueItem(id: m.id, title: m.title, subtitle: "Trakt · \(Int(p.progress))%", artwork: m.poster,
                                    fraction: p.progress / 100, updated: .distantPast, isMovie: true, traktPlaybackID: p.id))
        }
        guard !Task.isCancelled else { return }
        traktContinue = out
        traktMatchedKey = key
    }

    @ViewBuilder private var continueRow: some View {
        let items = continueWatching
        switch ContinueWatching157.row(allowed: ent.allows(.continueWatching), hasItems: !items.isEmpty) {
        case .hidden:
            EmptyView()
        case .locked:
            // build 157: Gratis: slotje met de vergelijking; de voortgang blijft bewaard en gesynct
            MediaRow(title: L("Continue watching")) {
                LifetimeLockCard(feature: .continueWatching, text: L("Your progress is saved. Continue watching is part of Lifetime."))
            }
        case .items:
            MediaRow(title: L("Continue watching")) {
                ForEach(items) { c in
                    Button { tapContinue(c) } label: {
                        ContinueCard(title: c.title, poster: c.artwork, fraction: c.fraction, caption: c.subtitle, newEpisodes: c.newCount)
                    }
                    .cardButton()
                    .contextMenu {
                        Button(role: .destructive) { removeFromContinue(c) } label: {
                            Label(L("Remove from Continue watching"), systemImage: "xmark.circle")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var forYouRow: some View {
        // altijd alfabetisch op titel, films en series door elkaar (zonder taallabel, hoofdletters en accenten)
        // build 179: "Voor jou" op volgorde van de score; alleen de terugval Populair blijft alfabetisch
        let filtered = forYou.filter { t in
            switch (filter, t) {
            case (.movies, .series), (.series, .movie): return false
            default: return true
            }
        }
        let items = forYouPopular ? filtered.sorted(by: Self.alphabetical) : filtered
        if !items.isEmpty && forYouOn {
            let title = forYouPopular ? L("Popular") : L("For you")
            MediaRow(title: title, onSeeAll: { category = CategoryTarget(title: title, items: items) }) {
                ForEach(items) { t in
                    Button { detail = t } label: {
                        switch t {
                        case .movie(let m):
                            PosterCard(title: m.title, poster: m.poster,
                                       watched: Playables.isWatched(movie: m, imdb: trakt.imdb(for: m)),
                                       badge: L("MOVIE"), badgeAlignment: .topLeading, language: ContentLanguage.of(m))
                                .titlePreview176(.movie(m))
                        case .series(let s):
                            // "N BEKEKEN" komt onder het label SERIE (zoals op bingr.online)
                            PosterCard(title: s.title, poster: s.poster,
                                       watched: Playables.isSeriesWatched(s, imdb: trakt.imdb(for: s)), badge: L("SERIES"), watchedEpisodes: Playables.watchedEpisodeCount(s, imdb: trakt.imdb(for: s)),
                                       badgeAlignment: .topLeading, language: ContentLanguage.of(s))
                                .titlePreview176(.series(s))
                        }
                    }
                    .cardButton()
                }
            }
        }
    }

    /// Alfabetisch op titel, zonder onderscheid in hoofdletters en accenten (bij gelijke titel op id)
    private static func alphabetical(_ a: DetailTarget, _ b: DetailTarget) -> Bool {
        let x = sortTitle(a), y = sortTitle(b)
        let r = x.compare(y, options: [.caseInsensitive, .diacriticInsensitive, .numeric, .widthInsensitive],
                          range: nil, locale: .current)
        return r == .orderedSame ? a.id < b.id : r == .orderedAscending
    }

    /// Titel om op te sorteren: zoals op de poster (zonder taallabel)
    private static func sortTitle(_ t: DetailTarget) -> String {
        switch t {
        case .movie(let m): return ContentLanguage.displayTitle(m.title)
        case .series(let s): return ContentLanguage.displayTitle(s.title)
        }
    }

    private func movieRow(_ title: String, _ items: [Movie], all: [Movie]? = nil) -> some View {
        MediaRow(title: title, onSeeAll: all.map { list in {
            let items: [DetailTarget] = list.map { .movie($0) }
            category = CategoryTarget(title: title, items: items, sortKey: CategoryTarget.key(title, kind: "movie", items: items))
        } }) {
            ForEach(items) { m in
                let imdb = trakt.imdb(for: m)
                Button { open(.movie(m), .myList) } label: {
                    PosterCard(title: m.title, poster: m.poster, imdbID: imdb,
                               watched: Playables.isWatched(movie: m, imdb: imdb),
                               progress: store.progress[m.id]?.fraction, language: ContentLanguage.of(m))
                        .titlePreview176(.movie(m))
                }
                .cardButton()
                .contextMenu { movieMenu(m, imdb: imdb) }
            }
        }
    }

    private func seriesRow(_ title: String, _ items: [Series], all: [Series]? = nil, banner: Bool = false) -> some View {
        MediaRow(title: title, onSeeAll: all.map { list in {
            let items: [DetailTarget] = list.map { .series($0) }
            category = CategoryTarget(title: title, items: items, sortKey: CategoryTarget.key(title, kind: "series", items: items))
        } }) {
            ForEach(items) { s in
                let imdb = Build226.isOwnID(s.id) ? nil : trakt.imdb(for: s)   // build 229: BingrTV zonder opzoeken
                Button { open(.series(s), .myList) } label: {
                    PosterCard(title: s.title, poster: s.poster, imdbID: imdb,
                               watched: Playables.isSeriesWatched(s, imdb: imdb), watchedEpisodes: Playables.watchedEpisodeCount(s, imdb: imdb),
                               newEpisodes: banner ? newCounts.count(for: s, active: pid) : 0, language: ContentLanguage.of(s))
                        .titlePreview176(.series(s))
                }
                .cardButton()
                .contextMenu {
                    if let pid = s.sourceID ?? pid {
                        Button { store.toggleMyList(pid, s.id); PlusCheckFeedback.toggled() } label: {
                            Label(store.inMyList(pid, s.id) ? L("Remove from My List") : L("Add to My List"),
                                  systemImage: PlusCheckGlyph.symbol(store.inMyList(pid, s.id)))
                        }
                    }
                    Button { collecting = .series(s) } label: {
                        Label(L("Add to collection…"), systemImage: "rectangle.stack.badge.plus")
                    }
                }
            }
        }
    }

    private func top10Row(_ title: String, movies: [Movie] = [], series: [Series] = []) -> some View {
        MediaRow(title: title, onSeeAll: {
            category = CategoryTarget(title: title, items: series.isEmpty ? trendingMovies.map { .movie($0) } : trendingSeries.map { .series($0) })
        }) {
            ForEach(Array(movies.enumerated()), id: \.element.id) { i, m in
                Button { detail = .movie(m) } label: {
                    Top10Card(rank: i + 1, title: m.title, poster: m.poster,
                              watched: Playables.isWatched(movie: m, imdb: trakt.imdb(for: m)),
                              badge: (m.addedAt ?? .distantPast) > Date().addingTimeInterval(-14 * 86400) ? L("Recently added") : nil, language: ContentLanguage.of(m))
                }.cardButton()
            }
            ForEach(Array(series.enumerated()), id: \.element.id) { i, s in
                Button { detail = .series(s) } label: {
                    Top10Card(rank: i + 1, title: s.title, poster: s.poster, language: ContentLanguage.of(s),
                              watchedEpisodes: Playables.watchedEpisodeCount(s, imdb: trakt.imdb(for: s)))
                }.cardButton()
            }
        }
    }

    @ViewBuilder private func movieMenu(_ m: Movie, imdb: String?) -> some View {
        Button { play(.movie(m)) } label: { Label(L("Play"), systemImage: "play.fill") }
        let watched = Playables.isWatched(movie: m, imdb: imdb)
        Button {
            Watched154.setMovie(m, imdb: imdb, !watched)   // build 154: ook de inhoudssleutels
            Task { await trakt.setWatched(Playables.movie(m, imdb: imdb), !watched) }
        } label: { Label(watched ? L("Mark as unwatched") : L("Mark as watched"), systemImage: watched ? "eye.slash" : "checkmark.circle") }
        if let pid = m.sourceID ?? pid {
            Button { store.toggleMyList(pid, m.id); PlusCheckFeedback.toggled() } label: {
                Label(store.inMyList(pid, m.id) ? L("Remove from My List") : L("Add to My List"),
                      systemImage: PlusCheckGlyph.symbol(store.inMyList(pid, m.id)))
            }
        }
        Button { collecting = .movie(m) } label: {
            Label(L("Add to collection…"), systemImage: "rectangle.stack.badge.plus")
        }
        BlockTitleMenuItem(target: .movie(m), server: pid)   // build 171
        LockTitleMenuItem(target: .movie(m), server: pid)   // build 176
    }

    // MARK: data

    struct ContinueItem: Identifiable {
        let id: String; let title: String; let subtitle: String; let artwork: URL?; let fraction: Double
        let updated: Date; let isMovie: Bool
        /// Build 227: een onafgemaakt BingrTV-item (lokale voortgang), gemengd met de gewone items
        var bingrTV: Build226.Tag? = nil
        var position: Double? = nil
        var traktPlaybackID: Int? = nil
        /// Build 128: van een andere server (nil = de open server)
        var source: UUID? = nil
        /// Build 195: nieuwe aflevering van een serie in Mijn lijst: serie-id, serverlijst-sleutel en afleveringssleutel ("1-5")
        var newSeriesID: String? = nil
        var newServer: UUID? = nil
        var newEpisodeKey: String? = nil
        /// Build 199: de serie zelf (ook van een andere server), zodat de tegel de aflevering via die server kan afspelen
        var newSeries: Series? = nil
        /// Build 196: aantal ongeziene afleveringen na de laatst gekeken aflevering (rode banner)
        var newCount: Int = 0
    }

    private var continueWatching: [ContinueItem] {
        let movieIDs = index.movieByID
        let seriesTitles = index.seriesTitles
        _ = cross.version
        var out: [ContinueItem] = store.progress.compactMap { key, e in
            guard store.belongsToActive(e.profileID), !Build226.isOwnID(key) else { return nil }   // alleen van dit profiel; build 229: BingrTV hieronder uit het profiel
            // build 128: ook van andere servers (opgezocht in de catalogus van die server, zie CrossServer)
            if let other = e.playlistID, other != pid { return foreignContinue(key, e, server: other) }
            let isMovie = movieIDs[key] != nil
            // build 154: een gezien item valt eruit (ook als het op een andere server of op Trakt gezien is)
            if let m = movieIDs[key], Playables.isWatched(movie: m, imdb: trakt.imdb(for: m)) { return nil }
            // afleveringen alleen als de serie (nog) zichtbaar is voor dit profiel (niet verborgen/op slot/te oud)
            if !isMovie && !seriesTitles.contains(e.title) { return nil }
            if filter == .movies && !isMovie { return nil }
            if filter == .series && isMovie { return nil }
            let left = max(0, e.position / max(e.fraction, 0.01) - e.position)
            // build 141/143: de cover van de film of serie, niet het beeld van de scène (dat staat in de voortgang)
            let cover = continueCover(title: e.title, movie: isMovie ? movieIDs[key] : nil,
                                      series: isMovie ? nil : index.seriesByTitle[e.title], fallback: e.artwork)
            return ContinueItem(id: key, title: e.title, subtitle: L("%d min left", Int(left / 60)),
                                artwork: cover, fraction: e.fraction, updated: e.updated, isMovie: isMovie,
                                position: e.position > 0 ? e.position : nil)
        }
        // films die je in een andere app (via Trakt) half hebt gekeken
        if filter != .series && !traktContinue.isEmpty {
            let known = Set(out.map(\.id))
            out += traktContinue.filter { !known.contains($0.id) }
        }
        // build 195: nieuwe afleveringen van series in Mijn lijst (live gefilterd: uit de lijst of weggehaald = weg;
        // een serie met een eigen voortgangstegel krijgt geen tweede)
        if filter != .movies {
            let withProgress = Set(out.filter { !$0.isMovie }.map { ContentLanguage.searchTitle($0.title) })
            let dismissed = NewEpisodeDismissals.load(profile: store.activeProfileID)
            out += newEpisodes.filter { n in
                guard let sid = n.newSeriesID, let ek = n.newEpisodeKey else { return false }
                guard let server = n.newServer ?? pid, store.inMyList(server, sid) else { return false }
                guard !withProgress.contains(ContentLanguage.searchTitle(n.title)) else { return false }
                let e = Build195.parse(ek)
                return !Build195.isDismissed(season: e?.season ?? 0, number: e?.number ?? 0,
                                             dismissed: dismissed[server.uuidString + "|" + sid])
            }
        }
        // build 227/229: onafgemaakte BingrTV-items (uit het profiel) horen in dezelfde lijst, op laatst-bekeken-volgorde
        // build 228: één tegel per serie (serieposter, serietitel, "S1 E2 · x min over"), hervat de laatst bekeken aflevering
        if filter != .movies, bingrTVStore.isVisible(spot: .any, enabled: bingrTVOn, store: store) {
            for e in Build228.continueEntries(bingrTVLocal.state, items: bingrTVStore.items, shows: bingrTVStore.shows) {
                let left = Build228.minutesLeft(e.progress)
                let sub = e.showsEpisode ? L("S%d E%d · %d min left", e.item.season, e.item.episode, left) : L("%d min left", left)
                out.append(ContinueItem(id: e.key, title: e.title, subtitle: sub,
                                        artwork: e.artwork, fraction: e.progress.fraction,
                                        updated: Date(timeIntervalSince1970: e.progress.updated), isMovie: false,
                                        bingrTV: Build226.Tag(item: e.item.id, surface: e.surface), position: e.progress.position))
            }
        }
        // build 151: hetzelfde item op twee servers één tegel, met de meest recente voortgang (de lijst staat op tijd)
        // build 196: eerst wat je half gekeken hebt (laatst bekeken eerst), daarna de nieuwe afleveringen; nieuwe tegels nooit ervoor
        let sorted = Build196.continueOrder(out, isNew: { $0.newSeriesID != nil }, updated: { $0.updated })
        return Array(HomeDedupe.unique(sorted, keys: { c in
            HomeDedupe.titleKeys(series: !c.isMovie, title: ContentLanguage.searchTitle(c.title), year: nil, tmdb: nil, imdb: nil)
        }).prefix(20))
    }

    /// Verder kijken van een andere server: film of aflevering (de serie moet daar zichtbaar zijn voor dit profiel);
    /// nog niet gevonden → de tegel met de bewaarde titel, bij aantikken zoeken of de melding.
    /// Build 143: cover voor Verder kijken: de TMDB-poster (opgezocht), anders de poster uit de bibliotheek, anders het
    /// opgeslagen beeld (nooit eerst het beeld van de scène).
    private func continueCover(title: String, movie: Movie?, series: Series?, fallback: URL?) -> URL? {
        if let m = movie { return covers.cover(title: m.title, year: m.year, isShow: false) ?? m.poster ?? fallback }
        if let s = series { return covers.cover(title: s.title, year: s.year, isShow: true) ?? s.poster ?? fallback }
        return covers.cover(title: title, year: nil, isShow: false) ?? fallback
    }

    private var continueCoverKey: String { store.progress.keys.sorted().joined(separator: ",") + "|\(indexVersion)" }

    private func resolveContinueCovers() async {
        let movieIDs = index.movieByID
        var want: [(title: String, year: Int?, isShow: Bool)] = []
        for (k, e) in store.progress where store.belongsToActive(e.profileID) && !Build226.isOwnID(k) {
            if let m = movieIDs[k] { want.append((m.title, m.year, false)) }
            else if let s = index.seriesByTitle[e.title] { want.append((s.title, s.year, true)) }
            else if let pidOther = e.playlistID {
                let full = pidOther.uuidString + "|" + k
                if let m = cross.movie(forKey: full) { want.append((m.title, m.year, false)) }
                else if let s = cross.episodeSeries(playlist: pidOther, key: k) { want.append((s.title, s.year, true)) }
            }
        }
        await covers.resolve(want)
    }

    private func foreignContinue(_ key: String, _ e: ProgressEntry, server: UUID) -> ContinueItem? {
        let full = server.uuidString + "|" + key
        let left = max(0, e.position / max(e.fraction, 0.01) - e.position)
        let isMovie: Bool
        var cover: URL?
        if let m = cross.movie(forKey: full), !cross.isMissing(full) {
            isMovie = true; cover = continueCover(title: e.title, movie: m, series: nil, fallback: nil)
        } else if let x = cross.episodeSeries(playlist: server, key: key) {
            isMovie = false; cover = continueCover(title: e.title, movie: nil, series: x, fallback: nil)
        }
        else if cross.isMissing(full), store.activeProfile?.effectiveAgeLimit == nil { isMovie = true }
        else { return nil }
        if filter == .movies && !isMovie { return nil }
        if filter == .series && isMovie && !cross.isMissing(full) { return nil }
        // build 141: cover van de film/serie (niet het beeld van de scène)
        return ContinueItem(id: key, title: e.title, subtitle: L("%d min left", Int(left / 60)), artwork: cover ?? e.artwork,
                            fraction: e.fraction, updated: e.updated, isMovie: isMovie,
                            position: e.position > 0 ? e.position : nil, source: server)
    }

    private func tapContinue(_ c: ContinueItem) {
        // build 227: BingrTV: direct hervatten op de lokale plek
        if let t = c.bingrTV, let i = bingrTVStore.item(uuid: t.item) { app.play(bingrTVStore.playable(i, surface: t.surface)); return }
        // build 195/199: nieuwe aflevering: altijd die aflevering vanaf het begin afspelen, via de server van de serie;
        // lukt dat niet, dan de serie openen of zoeken (nooit stil niets)
        if let sid = c.newSeriesID {
            Task { @MainActor in
                let series = c.newSeries ?? lib.series.first { $0.id == sid && ($0.sourceID == nil || $0.sourceID == pid) }
                switch await ResumePlayer.playNewEpisode(series: series, episodeID: c.id, episodeKey: c.newEpisodeKey,
                                                         app: app, playlists: playlists, trakt: trakt) {
                case .played: break
                case .detail(let d): detail = d
                case .notFound:
                    guard let server = Build199.server(ofSeries: c.newServer, active: pid) else { return }
                    switch await CrossServerOpen.open(key: server.uuidString + "|" + sid, list: .myList) {
                    case .series(let x): detail = .series(x)
                    case .prompt(let p): prompt = p
                    default: break
                    }
                }
            }
            return
        }
        guard let s = c.source, cross.isMissing(s.uuidString + "|" + c.id) else { resumeChoice = choice(for: c); return }
        Task { @MainActor in
            switch await CrossServerOpen.open(key: s.uuidString + "|" + c.id, list: .continueWatching) {
            case .movie(let m):
                resumeChoice = ResumeChoice(id: m.id, title: c.title, fraction: c.fraction, position: c.position,
                                            detail: .movie(m), source: m.sourceID)
            case .series(let x):
                detail = .series(x)
            case .channel: break
            case .prompt(let p): prompt = p
            }
        }
    }

    private func removeFromContinue(_ c: ContinueItem) {
        if let t = c.bingrTV {   // build 227/228: bij een serie de voortgang van alle afleveringen
            withAnimation {
                if let e = Build228.continueEntries(bingrTVLocal.state, items: bingrTVStore.items, shows: bingrTVStore.shows).first(where: { $0.key == c.id }) {
                    bingrTVStore.removeContinue(e)
                } else { bingrTVLocal.removeProgress(item: t.item) }
            }
            return
        }
        // build 195: een nieuwe-aflevering-tegel weghalen: onthouden, terug pas bij een nieuwere aflevering
        if let sid = c.newSeriesID, let ek = c.newEpisodeKey {
            withAnimation {
                NewEpisodeDismissals.set(profile: store.activeProfileID, server: c.newServer ?? pid, series: sid, episode: ek)
                newEpisodes.removeAll { $0.id == c.id }
            }
            return
        }
        withAnimation {
            store.clearProgress(c.id)
            if let id = c.traktPlaybackID { Task { await trakt.removePlayback(id) } }
        }
    }

    /// Tik op Verder kijken: kiezen tussen hervatten en opnieuw kijken.
    private func choice(for c: ContinueItem) -> ResumeChoice {
        if let s = c.source {
            let full = s.uuidString + "|" + c.id
            let d: DetailTarget? = c.isMovie ? cross.movie(forKey: full).map { .movie($0) }
                                             : cross.episodeSeries(playlist: s, key: c.id).map { .series($0) }
            return ResumeChoice(id: c.id, title: c.title, fraction: c.fraction, position: c.position, detail: d, source: s)
        }
        let d: DetailTarget? = c.isMovie ? lib.movies.first { $0.id == c.id }.map { .movie($0) }
                                         : lib.series.first { $0.title == c.title }.map { .series($0) }
        return ResumeChoice(id: c.id, title: c.title, fraction: c.fraction, position: c.position, detail: d)
    }

    /// Profielen met een leeftijdsgrens gaan via de detailpagina (die controleert de classificatie).
    private var ageLimited: Bool { store.activeProfile?.effectiveAgeLimit != nil }

    private func play(_ t: DetailTarget) {
        switch t {
        // build 111: TMDB-titel (niet in je bibliotheek, bijv. uit Mijn lijst) → detailpagina
        case .movie(let m) where !ageLimited && !DiscoverItem.isExternal(m.id): app.play(Playables.movie(m, imdb: trakt.imdb(for: m)))
        default: detail = t
        }
    }

    // MARK: build 195: nieuwe aflevering in Verder kijken

    /// Opnieuw berekenen als de lijst, het profiel, de bibliotheek of wat je keek verandert
    /// (build 196: ook als een serie van een andere server in je lijst gevonden is)
    private var newEpisodeTrigger: String {
        "\(prepareKey)|\(store.myList.count)|\(store.localWatched.count)|\(store.progress.count)|\(trakt.playback.count)|\(otherServerListedSeriesCount)|\(filter)"
    }

    /// Series in Mijn lijst van andere servers die al opgezocht zijn (de trigger verandert pas als er een bij komt)
    private var otherServerListedSeriesCount: Int {
        let active = pid?.uuidString
        return store.myList.reduce(0) { n, k in
            guard MyListID.origin(of: k, activeSID: active) == .otherServer, !cross.isMissing(k), cross.series(forKey: k) != nil else { return n }
            return n + 1
        }
    }

    /// Build 196: bij openen van Home en daarna elke 2 uur zolang het scherm open staat. Binnen 10 minuten met dezelfde
    /// gegevens niet nog eens (tabblad terug en weer). Daartussen houden de series zelf hun 2 uur aan (`refreshedEpisodes`).
    private func newEpisodeLoop() async {
        let key = newEpisodeTrigger
        if let last = newEpisodesRan, last.key == key, !Build196.dueForRefresh(last: last.at, now: Date(), minAge: 600) {
            try? await Task.sleep(nanoseconds: UInt64(max(60, Build196.refreshAge - Date().timeIntervalSince(last.at)) * 1_000_000_000))
        }
        while !Task.isCancelled {
            await refreshNewEpisodes()
            guard !Task.isCancelled else { return }
            newEpisodesRan = (key, Date())
            try? await Task.sleep(nanoseconds: UInt64(Build196.refreshAge * 1_000_000_000))
        }
    }

    /// Build 196: de series in Mijn lijst van alle servers van dit profiel: de open server uit de bibliotheek, de andere
    /// servers via hun opgezochte catalogus (`CrossServer`). Eén serie op meerdere servers telt één keer (de open server
    /// eerst). Series die niet (meer) gevonden zijn, of waarvan de server weg is, worden overgeslagen.
    /// `keys`: de tellingsleutels van deze serie én van dezelfde serie op andere servers in Mijn lijst (de banner staat
    /// dan op elke kopie).
    private func newEpisodeCandidates() -> [(series: Series, keys: [String])] {
        var out: [(series: Series, keys: [String])] = []
        var at: [String: Int] = [:]   // identiteit → plek in `out` (of -1 = geen gekeken aflevering)
        func add(_ s: Series) {
            let id = CrossServer.identity(s)
            let key = Build196.countKey(server: (s.sourceID ?? pid)?.uuidString, series: s.id)
            if let i = at[id] { if i >= 0 { out[i].keys.append(key) }; return }
            guard Playables.watchedEpisodeCount(s, imdb: trakt.imdb(for: s)) > 0 else { at[id] = -1; return }
            at[id] = out.count
            out.append((s, [key]))
        }
        for s in lib.series {
            guard let server = s.sourceID ?? pid, store.inMyList(server, s.id) else { continue }
            add(s)
        }
        let active = pid?.uuidString
        for k in store.myList.sorted() where MyListID.origin(of: k, activeSID: active) == .otherServer {
            guard !cross.isMissing(k), let s = cross.series(forKey: k), let server = s.sourceID,
                  playlists.source(for: server) != nil, store.inMyList(server, s.id) else { continue }
            add(s)
        }
        return out
    }

    /// Lopende afleveringen (Verder kijken-voortgang) van dit profiel, met server en (als bekend) het jaar van de serie,
    /// zodat een andere serie met dezelfde titel op een andere server niet ten onrechte blokkeert.
    private func newEpisodeProgressRefs() -> [Build196.ProgressRef] {
        store.progress.compactMap { key, e in
            guard store.belongsToActive(e.profileID), !Build226.isOwnID(key) else { return nil }
            let title = ContentLanguage.searchTitle(e.title)
            guard !title.isEmpty else { return nil }
            let server = e.playlistID ?? pid
            let year: Int?
            if let other = e.playlistID, other != pid { year = cross.episodeSeries(playlist: other, key: key)?.year }
            else { year = index.seriesByTitle[e.title]?.year }
            return Build196.ProgressRef(title: title, server: server?.uuidString, year: year)
        }
    }

    /// Alle series in Mijn lijst (alle servers) met minstens één gekeken aflevering: afleveringen verversen (hooguit eens per
    /// 2 uur per serie, de hele lijst, met 3 tegelijk) en de eerstvolgende ongeziene aflevering bepalen. Op de achtergrond;
    /// één mislukte serie stopt de rest niet en behoudt zijn vorige tegel; geen tegel als de aflevering nog niet in de
    /// bibliotheek van de server staat.
    private func refreshNewEpisodes() async {
        guard ent.allows(.continueWatching) else { newEpisodes = []; newCounts.replace([:]); return }
        guard filter != .movies else { newEpisodes = []; return }
        let profile = store.activeProfileID
        let candidates = newEpisodeCandidates()
        guard !candidates.isEmpty else { newEpisodes = []; newCounts.replace([:]); return }
        try? await Task.sleep(nanoseconds: 1_500_000_000)   // eerst het scherm laten opbouwen
        guard !Task.isCancelled else { return }
        let dismissed = NewEpisodeDismissals.load(profile: profile)
        let progress = newEpisodeProgressRefs()
        let previous = newEpisodes
        let service = playlists
        var found: [ContinueItem] = []
        var counts: [String: Int] = [:]
        let previousCounts = newCounts.counts
        // in blokken van 12 (met 3 tegelijk binnen een blok): tegels en banners verschijnen zodra hun blok er is, en wat nog
        // aan de beurt is houdt intussen de vorige tegel en telling (geen flikkeren of verspringen)
        let blockSize = 12
        var start = 0
        while start < candidates.count {
            let end = min(start + blockSize, candidates.count)
            let block = Array(candidates[start..<end])
            let results = await Build196.mapLimited(block.map { $0.series }, limit: Build196.concurrency, work: { (s: Series) async -> [Episode] in
                await service.refreshedEpisodes(for: s)
            })
            guard !Task.isCancelled else { return }
            for (i, cand) in block.enumerated() {
                let s = cand.series
                let server = s.sourceID ?? pid
                let sidKey = (server?.uuidString ?? "") + "|" + s.id
                let eps = results[i] ?? []
                // mislukt (geen afleveringen): de vorige tegel en telling van deze serie blijven staan
                guard !eps.isEmpty else {
                    if let old = previous.first(where: { $0.newSeriesID == s.id && ($0.newServer ?? pid) == server }) { found.append(old) }
                    for k in cand.keys { if let c = previousCounts[k] { counts[k] = c } }
                    continue
                }
                let imdb = trakt.imdb(for: s)
                // build 200: een nieuwe aflevering bijgekomen → een verouderd vinkje "bekeken" van deze serie weghalen
                Watched154.updateSeriesFlag(s, imdb: imdb, episodes: eps, allowSet: false)
                let list = eps.map { Build195.Ep(id: $0.id, season: $0.season, number: $0.number,
                                                watched: Playables.isWatched($0, imdb: imdb, series: s)) }
                let count = Build195.newCount(episodes: list)
                for k in cand.keys { counts[k] = count }
                let blocked = Build196.blocksNewTile(title: ContentLanguage.searchTitle(s.title), server: server?.uuidString,
                                                     year: s.year, progress: progress)
                if let n = Build195.nextNew(episodes: list, inList: true, hasProgress: blocked, dismissed: dismissed[sidKey]) {
                    let known = previous.first { $0.id == n.id }
                    found.append(ContinueItem(id: n.id, title: s.title,
                                              subtitle: L("New episode %@", Build195.code(season: n.season, number: n.number)),
                                              artwork: continueCover(title: s.title, movie: nil, series: s, fallback: s.poster),
                                              fraction: 0, updated: known?.updated ?? Date(), isMovie: false,
                                              newSeriesID: s.id, newServer: s.sourceID,
                                              newEpisodeKey: Build195.key(season: n.season, number: n.number), newSeries: s,
                                              newCount: count))
                }
            }
            start = end
            if start < candidates.count {
                // tussenstand: wat klaar is, plus de vorige stand voor de rest
                let rest = Set(candidates[start...].map { $0.series.id })
                newEpisodes = found + previous.filter { p in p.newSeriesID.map(rest.contains) ?? false }
                var merged = previousCounts
                for (k, v) in counts { merged[k] = v }
                newCounts.replace(merged)
                await Task.yield()
            }
        }
        guard !Task.isCancelled else { return }
        newEpisodes = found
        newCounts.replace(counts)
    }

    /// P0-fix: liep bij elke terugkeer naar het tabblad opnieuw, met meerdere lussen door de hele bibliotheek op de
    /// hoofdthread (Sets van alle id's, Top 10-aanvulling sorteren, groepen filteren). Nu: niet opnieuw voor dezelfde
    /// lijst/profiel binnen 15 minuten, en de opzoekingen via de (op de achtergrond gebouwde) HomeIndex.
    private func prepare() async {
        let pkey = prepareKey
        if preparedKey == pkey && Date().timeIntervalSince(preparedAt) < 15 * 60 { return }
        guard !lib.movies.isEmpty || !lib.series.isEmpty else { hero = nil; return }
        let l = lib, key = matcherKey
        let idx = await HomeIndexCache.shared.index(for: l, version: playlists.libraryVersion)
        guard !Task.isCancelled else { return }
        // 0. wat niet (meer) in de gefilterde lijst staat weghalen (ander profiel, leeftijdsgrens, verborgen groep)
        // build 140: titels van een andere server (Voor jou, Nieuw op Bingr) worden hieronder opnieuw bepaald
        if preparedKey != pkey { heroItems = []; newOnBingr = []; if !forYou.isEmpty { forYou = [] } }
        func known(_ t: DetailTarget) -> Bool {
            if let sid = t.sourceID, sid != pid { return true }
            return t.isSeries ? idx.seriesByID[t.id] != nil : idx.movieByID[t.id] != nil
        }
        if let h = hero, !known(h) { hero = nil }
        trendingMovies.removeAll { idx.movieByID[$0.id] == nil }
        trendingSeries.removeAll { idx.seriesByID[$0.id] == nil }
        forYou.removeAll { !known($0) }
        // 1. meteen iets laten zien: billboard en Top 10 uit de cache van vandaag (of je eigen lijst)
        if hero == nil { withAnimation(.easeInOut(duration: 0.4)) { hero = quickHero(l) } }
        let matcher = await MatcherCache.shared.matcher(for: l, key: key)   // op de achtergrond gebouwd
        guard !Task.isCancelled else { return }
        let kids = store.activeProfile?.kids ?? false
        applyTrending(matcher, idx, movies: TrendingStore.cached(shows: false, kids: kids), series: TrendingStore.cached(shows: true, kids: kids))
        // build 140: de andere servers (gefilterd voor dit profiel) voor Nieuw op Bingr en Voor jou
        let others = await AccountLibrary.shared.others(playlists)
        guard !Task.isCancelled else { return }
        let fresh = await NewOnBingr.shared.titles(active: l, activeID: pid, others: others)
        guard !Task.isCancelled else { return }
        let freshUnique = dedupeTitles(fresh)   // build 151
        if freshUnique != newOnBingr { newOnBingr = freshUnique }
        if forYou.isEmpty {
            let r = await buildForYou(useNetwork: false, matcher: matcher, idx: idx, lib: l, others: others)
            forYou = dedupeTitles(r.items)
            forYouPopular = r.popular
        }
        guard !Task.isCancelled else { return }
        updateHeroItems(forYouRanked: forYou)

        // 2. daarna pas het netwerk (gedeeld door alle tabbladen, 6 uur bewaard)
        async let mv = TrendingStore.shared.get(shows: false, kids: kids)
        async let sv = TrendingStore.shared.get(shows: true, kids: kids)
        let (m, s) = await (mv, sv)
        guard !Task.isCancelled else { return }
        applyTrending(matcher, idx, movies: m, series: s)
        await loadTraktPopular(matcher: matcher, others: others, kids: kids)   // build 221
        let fy = await buildForYou(useNetwork: true, matcher: matcher, idx: idx, lib: l, others: others)
        guard !Task.isCancelled else { return }
        forYou = dedupeTitles(fy.items)
        forYouPopular = fy.popular
        updateHeroItems(forYouRanked: forYou)
        preparedKey = pkey
        preparedAt = Date()
    }

    /// Billboard zonder te wachten: iets uit de Top 10-cache, anders de eerste titel met poster.
    /// Build 140: niet meer willekeurig; daarna neemt de vaste selectie (`updateHeroItems`) het over.
    private func quickHero(_ l: Library) -> DetailTarget? {
        if Screenshots.isActive, let t = ScreenshotDemo.hero(l, filter: filter) { return t }
        switch filter {
        case .series: return (trendingSeries.first ?? l.series.first { $0.poster != nil }).map { .series($0) }
        case .movies: return (trendingMovies.first ?? l.movies.first { $0.poster != nil }).map { .movie($0) }
        case .all:
            if let m = trendingMovies.first ?? l.movies.first(where: { $0.poster != nil }) { return .movie(m) }
            return l.series.first { $0.poster != nil }.map { .series($0) }
        }
    }

    /// Top 10: trending gekoppeld aan je lijst; te weinig treffers → aanvullen met je best beoordeelde/nieuwste titels
    /// (vooraf berekend in de HomeIndex; geen dubbele id's in de rij).
    private func applyTrending(_ matcher: TitleMatcher, _ idx: HomeIndex, movies: [ExternalTitle], series: [ExternalTitle]) {
        if filter != .series {
            let found = uniqueByID(matcher.movies(movies))
            if found.count >= 5 || trendingMovies.isEmpty {
                trendingMovies = dedupeTitles(found.count >= 5 ? found : found + idx.localTopMovies
                    .filter { m in !found.contains { $0.id == m.id } })
            }
        }
        if filter != .movies {
            let found = uniqueByID(matcher.series(series))
            if found.count >= 5 || trendingSeries.isEmpty {
                trendingSeries = dedupeTitles(found.count >= 5 ? found : found + idx.localTopSeries
                    .filter { s in !found.contains { $0.id == s.id } })
            }
        }
    }

    /// Build 140: "Voor jou" van HET actieve profiel: de titels die dit profiel het meest/laatst keek (Verder kijken,
    /// geschiedenis, bekeken), daarbij TMDB "recommendations" en "similar" (gekoppeld aan de bibliotheek van alle
    /// servers), en titels uit dezelfde categorieën met de meeste genre-overlap. Nooit al bekeken of begonnen titels;
    /// alleen wat in de (voor dit profiel gefilterde) bibliotheek staat. Het hoofdprofiel met Trakt krijgt ook zijn
    /// Trakt-aanbevelingen. Zonder kijkgeschiedenis: populaire titels onder de kop "Populair" (`popular`).
    private func buildForYou(useNetwork: Bool = true, matcher: TitleMatcher, idx: HomeIndex, lib: Library,
                             others: [(UUID, Library)] = []) async -> (items: [DetailTarget], popular: Bool) {
        // 1. wat dit profiel keek
        var watches: [ForYouSeeds.Watch] = []
        var seedTargets: [String: DetailTarget] = [:]
        func note(_ t: DetailTarget?, _ at: Date) {
            guard let t else { return }
            let k = (t.isSeries ? "s|" : "m|") + t.id
            seedTargets[k] = t
            watches.append(.init(key: k, at: at.timeIntervalSince1970))
        }
        for (k, e) in store.progress where (e.playlistID == nil || e.playlistID == pid) && !Build226.isOwnID(k) {
            if let m = idx.movieByID[k] { note(.movie(m), e.updated) }
            else if let se = idx.seriesByTitle[e.title] { note(.series(se), e.updated) }
        }
        for h in store.history where store.belongsToActive(h.profileID) && (h.playlistID == nil || h.playlistID == pid) {
            switch h.type {
            case .movie: note(idx.movieByID[h.itemID].map { .movie($0) }, h.date)
            case .series, .episode: note((idx.seriesByID[h.itemID] ?? idx.seriesByTitle[h.title]).map { .series($0) }, h.date)
            case .live: break
            }
        }
        for id in store.localWatched { if let m = idx.movieByID[id] { note(.movie(m), .distantPast) } }
        let seeds = ForYouSeeds.rank(watches, limit: 6).compactMap { seedTargets[$0] }
        // build 179: duimen. Zonder kijkgeschiedenis en zonder duim omhoog: Populair (zonder wat een duim omlaag kreeg)
        let liked = thumbs.keys(1), disliked = thumbs.keys(-1)
        let activeServer = pid.map { SourceSync.shared.serverID(for: $0) } ?? ""
        func tkey(_ t: DetailTarget) -> String {
            let server = t.sourceID.map { SourceSync.shared.serverID(for: $0) } ?? activeServer
            switch t {
            case .movie(let m): return Build179.thumbKey(tmdb: m.tmdbID, isShow: false, server: server, id: m.id)
            case .series(let x): return Build179.thumbKey(tmdb: x.tmdbID, isShow: true, server: server, id: x.id)
            }
        }
        // build 221: met Trakt gekoppeld (hoofdprofiel) begint "Voor jou" met je Trakt-aanbevelingen, gekoppeld aan de
        // servers van het account; daarna vult de eigen logica de rij aan. Zonder Trakt: de eigen logica.
        var traktRecs: [DetailTarget] = []
        if useNetwork && store.isMainActive && trakt.isLoggedIn && !(store.activeProfile?.kids ?? false) {
            func ext(_ l: [TraktSync.TraktMedia]) -> [ExternalTitle] { l.compactMap { t in t.title.map { ExternalTitle(titles: [$0], year: t.year) } } }
            var rm: [TraktSync.TraktMedia] = [], rs: [TraktSync.TraktMedia] = []
            if filter != .series { rm = await trakt.recommendations(shows: false) }
            if filter != .movies { rs = await trakt.recommendations(shows: true) }
            let om = await AccountLibrary.shared.othersMatcher(others)
            var ms: [DetailTarget] = [], ss: [DetailTarget] = []
            for e in ext(rm).prefix(50) {
                if let h = matcher.movies([e], limit: 1).first { ms.append(.movie(h)) }
                else if let h = om?.movies([e], limit: 1).first { ms.append(.movie(h)) }
            }
            for e in ext(rs).prefix(50) {
                if let h = matcher.series([e], limit: 1).first { ss.append(.series(h)) }
                else if let h = om?.series([e], limit: 1).first { ss.append(.series(h)) }
            }
            var byID: [String: DetailTarget] = [:]
            func k(_ t: DetailTarget) -> String { (t.isSeries ? "s|" : "m|") + t.id }
            for t in ms + ss { byID[k(t)] = t }
            traktRecs = TraktRows221.interleave(ms.map(k), ss.map(k), limit: 30).compactMap { byID[$0] }
            if Task.isCancelled { return ([], false) }
        }
        guard !seeds.isEmpty || !liked.isEmpty || !traktRecs.isEmpty else {
            return (popularTitles(idx).filter { !disliked.contains(tkey($0)) }, true)
        }

        var out: [DetailTarget] = []
        var seen = Set<String>()
        let seedIDs = Set(seeds.map(\.id))
        func add(_ t: DetailTarget) {
            guard !seen.contains(t.id), !seedIDs.contains(t.id), store.progress[t.id] == nil else { return }
            let tk = tkey(t)
            if disliked.contains(tk) || liked.contains(tk) { return }   // build 179: niets met een duim
            if filter == .movies, t.isSeries { return }
            if filter == .series, !t.isSeries { return }
            if case .movie(let m) = t, Playables.isWatched(movie: m, imdb: trakt.imdb(for: m)) { return }
            if case .series(let x) = t, Playables.watchedEpisodeCount(x, imdb: trakt.imdb(for: x)) > 0 { return }
            seen.insert(t.id); out.append(t)
        }

        for t in traktRecs { add(t) }   // build 221: Trakt-aanbevelingen eerst

        // build 179: de score van het contract (`forYou`): genres en cast van titels met een duim en bekeken titels,
        // plus TMDB-aanbevelingen (3 × bij duim omhoog, 1 × bij bekeken). Wat daarna volgt vult de rij aan.
        do {
            let ages = AgeRatingService.shared.cache
            let casts = Taste179.shared.all()
            var servers: [UUID: String] = [:]
            for (sid, _) in others { servers[sid] = SourceSync.shared.serverID(for: sid) }
            let wantMovies = filter != .series, wantSeries = filter != .movies
            let built = await Task.detached(priority: .utility) {
                Self.candidates179(lib: lib, others: others, activeServer: activeServer, servers: servers, ages: ages,
                                   casts: casts, movies: wantMovies, series: wantSeries)
            }.value
            let byKey = built.byKey
            var watchedKeys = Set<String>()
            for t in seedTargets.values { watchedKeys.insert(tkey(t)) }
            var recLiked: [String: Int] = [:], recWatched: [String: Int] = [:]
            if useNetwork {
                let otherMatcher = await AccountLibrary.shared.othersMatcher(others)
                func related(_ seed: DetailTarget) async -> Set<String> {
                    let ext = await relatedTitles(seed)
                    var keys = Set<String>()
                    for m in matcher.movies(ext, limit: 12) { keys.insert(tkey(DetailTarget.movie(m))) }
                    for x in matcher.series(ext, limit: 12) { keys.insert(tkey(DetailTarget.series(x))) }
                    if let om = otherMatcher {
                        for m in om.movies(ext, limit: 6) { keys.insert(tkey(DetailTarget.movie(m))) }
                        for x in om.series(ext, limit: 6) { keys.insert(tkey(DetailTarget.series(x))) }
                    }
                    return keys
                }
                for k in liked.sorted().prefix(6) {
                    guard let t = byKey[k] else { continue }
                    for hit in await related(t) { recLiked[hit, default: 0] += 1 }
                    if Task.isCancelled { return (out, false) }
                }
                for seed in seeds.prefix(4) where !liked.contains(tkey(seed)) {
                    for hit in await related(seed) { recWatched[hit, default: 0] += 1 }
                    if Task.isCancelled { return (out, false) }
                }
            }
            let cands = built.candidates, w2 = watchedKeys.subtracting(liked).subtracting(disliked), rl = recLiked, rw = recWatched
            let keys = await Task.detached(priority: .utility) {
                Build179.forYou(cands, liked: liked, disliked: disliked, watched: w2, blocked: [], recLiked: rl, recWatched: rw)
            }.value
            for k in keys { if let t = byKey[k] { add(t) } }
        }

        // 2. TMDB: aanbevelingen en vergelijkbare titels van wat dit profiel keek (eerst de open server, dan de andere)
        if useNetwork && out.count < 30 {
            let otherMatcher = await AccountLibrary.shared.othersMatcher(others)
            for seed in seeds.prefix(4) {
                let related = await relatedTitles(seed)
                if Task.isCancelled { return (out, false) }
                if seed.isSeries {
                    matcher.series(related, limit: 8).forEach { add(.series($0)) }
                    otherMatcher?.series(related, limit: 4).forEach { add(.series($0)) }
                } else {
                    matcher.movies(related, limit: 8).forEach { add(.movie($0)) }
                    otherMatcher?.movies(related, limit: 4).forEach { add(.movie($0)) }
                }
            }
        }

        // 3. dezelfde categorieën, op genre-overlap (TMDB-genres uit de cache) en daarna score (op de achtergrond)
        var seedGenres: [Int: Int] = [:], seedGroups: [String: Int] = [:]
        let ratings = AgeRatingService.shared.cache
        for t in seeds {
            switch t {
            case .movie(let m):
                seedGroups[m.group, default: 0] += 1
                for g in ratings[AgeRatingService.key(title: m.title, year: m.year, isShow: false)]?.genres ?? [] { seedGenres[g, default: 0] += 1 }
            case .series(let x):
                seedGroups[x.group, default: 0] += 1
                for g in ratings[AgeRatingService.key(title: x.title, year: x.year, isShow: true)]?.genres ?? [] { seedGenres[g, default: 0] += 1 }
            }
        }
        let groupMovies = filter == .series ? [] : seedGroups.keys.map { Array((idx.movieGroupItems[$0] ?? []).prefix(400)) }
        let groupSeries = filter == .movies ? [] : seedGroups.keys.map { Array((idx.seriesGroupItems[$0] ?? []).prefix(400)) }
        let sg = seedGenres, sgr = seedGroups
        let ranked = await Task.detached(priority: .utility) { () -> [DetailTarget] in
            var c: [(DetailTarget, Int, Double)] = []
            for list in groupMovies {
                for m in list {
                    let g = Set(ratings[AgeRatingService.key(title: m.title, year: m.year, isShow: false)]?.genres ?? [])
                    c.append((.movie(m), ForYouSeeds.score(genres: g, group: m.group, seedGenres: sg, seedGroups: sgr), m.rating ?? 0))
                }
            }
            for list in groupSeries {
                for x in list {
                    let g = Set(ratings[AgeRatingService.key(title: x.title, year: x.year, isShow: true)]?.genres ?? [])
                    c.append((.series(x), ForYouSeeds.score(genres: g, group: x.group, seedGenres: sg, seedGroups: sgr), x.rating ?? 0))
                }
            }
            c.sort { a, b in a.1 != b.1 ? a.1 > b.1 : (a.2 != b.2 ? a.2 > b.2 : a.0.id < b.0.id) }
            return c.prefix(120).map { $0.0 }
        }.value
        for t in ranked where out.count < 30 { add(t) }

        // build 221: de Trakt-aanbevelingen staan nu vooraan (zie boven)
        if out.isEmpty { return (popularTitles(idx).filter { !disliked.contains(tkey($0)) }, true) }
        return (Array(out.prefix(30)), false)
    }

    /// Build 179: alle titels van de servers als kandidaten voor "Voor jou" (op de achtergrond): sleutel zoals de duimen,
    /// genres uit de TMDB-cache, cast van bezochte detailpagina's, beoordeling van de server.
    nonisolated private static func candidates179(lib: Library, others: [(UUID, Library)], activeServer: String,
                                                  servers: [UUID: String], ages: [String: AgeInfo], casts: [String: [String]],
                                                  movies: Bool, series: Bool)
        -> (candidates: [Build179.Candidate], byKey: [String: DetailTarget]) {
        var byKey: [String: DetailTarget] = [:]
        var out: [Build179.Candidate] = []
        func scan(_ l: Library, server: String, mark: UUID?) {
            if movies {
                for item in l.movies {
                    let k = Build179.thumbKey(tmdb: item.tmdbID, isShow: false, server: server, id: item.id)
                    if byKey[k] != nil { continue }
                    var m = item
                    if let mark, m.sourceID == nil { m.sourceID = mark }
                    byKey[k] = DetailTarget.movie(m)
                    let g = ages[AgeRatingService.key(title: m.title, year: m.year, isShow: false)]?.genres ?? []
                    out.append(Build179.Candidate(key: k, title: m.title, genres: g.map { String($0) }, cast: casts[k] ?? [],
                                                  rating: m.rating ?? 0))
                }
            }
            if series {
                for item in l.series {
                    let k = Build179.thumbKey(tmdb: item.tmdbID, isShow: true, server: server, id: item.id)
                    if byKey[k] != nil { continue }
                    var x = item
                    if let mark, x.sourceID == nil { x.sourceID = mark }
                    byKey[k] = DetailTarget.series(x)
                    let g = ages[AgeRatingService.key(title: x.title, year: x.year, isShow: true)]?.genres ?? []
                    out.append(Build179.Candidate(key: k, title: x.title, genres: g.map { String($0) }, cast: casts[k] ?? [],
                                                  rating: x.rating ?? 0))
                }
            }
        }
        scan(lib, server: activeServer, mark: nil)
        for (sid, l) in others { scan(l, server: servers[sid] ?? "", mark: sid) }
        return (out, byKey)
    }

    /// Build 140: zonder kijkgeschiedenis: best beoordeelde/nieuwste titels met poster (rij "Populair")
    private func popularTitles(_ idx: HomeIndex) -> [DetailTarget] {
        var out: [DetailTarget] = []
        let m = filter == .series ? [] : Array(idx.popularMovies.prefix(15))
        let x = filter == .movies ? [] : Array(idx.popularSeries.prefix(15))
        for i in 0..<max(m.count, x.count) {
            if i < m.count { out.append(.movie(m[i])) }
            if i < x.count { out.append(.series(x[i])) }
        }
        return out
    }

    /// Build 140: TMDB "recommendations" en "similar" van een titel, als titels om aan de bibliotheek te koppelen.
    private func relatedTitles(_ t: DetailTarget) async -> [ExternalTitle] {
        let raw: String, year: Int?, tmdb: Int?, imdb: String?
        switch t {
        case .movie(let m): raw = m.title; year = m.year; tmdb = m.tmdbID; imdb = trakt.imdb(for: m)
        case .series(let x): raw = x.title; year = x.year; tmdb = x.tmdbID; imdb = trakt.imdb(for: x)
        }
        let parsed = TitleCleaner.parse(raw)
        let show = t.isSeries
        guard let r = await TMDB.details(imdb: imdb, tmdbID: tmdb, title: parsed.title, year: year ?? parsed.year, isShow: show) else {
            return []
        }
        var out = r.recommendations.map { ExternalTitle(titles: [$0.title], year: $0.year) }
        struct Similar: Decodable {
            struct R: Decodable {
                let title: String?, name: String?, original_title: String?, original_name: String?
                let release_date: String?, first_air_date: String?
            }
            let results: [R]?
        }
        let sim: Similar? = await TMDB.get(show ? "/tv/\(r.id)/similar" : "/movie/\(r.id)/similar", ["language": TMDB.language])
        for x in (sim?.results ?? []).prefix(15) {
            let titles = [show ? x.name : x.title, show ? x.original_name : x.original_title].compactMap { $0 }
            guard !titles.isEmpty else { continue }
            out.append(ExternalTitle(titles: titles, year: (show ? x.first_air_date : x.release_date).flatMap { Int($0.prefix(4)) }))
        }
        return out
    }

}

@Observable final class ScrollTracker { var y: CGFloat = 0 }

/// Opnieuw uitrekenen als de lijst of de collecties veranderen.
private struct CollectionsKey: Equatable {
    let version: Int
    let source: UUID?
    let collections: [BingrCollection]
}

/// Trakt-voortgang opnieuw koppelen als de index of de Trakt-lijst verandert.
private struct TraktMatchKey: Equatable {
    let version: Int
    let playback: [TraktSync.PlaybackItem]
}

/// Build 111: TMDB-rijen opnieuw ophalen/koppelen bij een andere index, profiel, indeling of taal.
private struct DiscoverKey: Equatable {
    let version: Int
    let profile: UUID?
    let kinds: [DiscoverKind]
    let language: String
}

/// Elke id één keer (de eerste blijft). Dubbele id's (bijv. dezelfde stream twee keer in een M3U-lijst) in een
/// ForEach in een Lazy-stack geven in SwiftUI ongedefinieerd gedrag: haperen of vastlopen, vooral met de focus op Apple TV.
func uniqueByID<T: Identifiable>(_ xs: [T]) -> [T] {
    var seen = Set<T.ID>()
    seen.reserveCapacity(xs.count)
    return xs.filter { seen.insert($0.id).inserted }
}

/// Eén HomeIndex per lijstversie, op de achtergrond gebouwd en gedeeld door Home, Films en Series
/// (voorheen bouwde elk tabblad hem bij elke terugkeer opnieuw).
@MainActor
final class HomeIndexCache {
    static let shared = HomeIndexCache()
    private var version = -1
    private var current: HomeIndex?
    private var building: Task<HomeIndex, Never>?

    func index(for lib: Library, version v: Int) async -> HomeIndex {
        if v == version, let current { return current }
        if v == version, let building { return await building.value }
        version = v
        current = nil
        let t = Task.detached(priority: .userInitiated) { HomeIndex.build(lib) }
        building = t
        let x = await t.value
        if version == v { current = x; building = nil }
        return x
    }
}

#if !os(tvOS)
/// iOS bovenbalk (wordt donker bij scrollen, zoals Netflix).
private struct HomeTopBar: View {
    let scroll: ScrollTracker
    let filter: HomeView.Filter
    let onSearch: () -> Void
    let onTab: (Int) -> Void

    var body: some View {
        let off = Double(-scroll.y)
        VStack(alignment: .leading, spacing: 8) {
            bar
        }
        .padding(.horizontal, 16).padding(.bottom, 10)
        .background(
            LinearGradient(colors: [.black.opacity(min(0.95, 0.55 + off / 300)), .black.opacity(min(0.9, off / 300))],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .top)
        )
    }

    // Build 87: de chips Series / Films onder het logo zijn weg (Films en Series staan in de tabbalk,
    // Categorieën in Mijn Bingr en als rij op Home).

    private var bar: some View {
        HStack(spacing: 14) {
            BingrLogo(size: 26)
            Spacer()
            Button(action: onSearch) {
                Image(systemName: "magnifyingglass").font(.system(size: 21, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 34, height: 34)
            }
            .accessibilityLabel(L("Search"))
            // build 72: profielmenu zoals op bingr.online (andere profielen, Mijn Bingr, Instellingen, Uitloggen…)
            ProfileMenuButton {
                HStack(spacing: 5) {
                    ProfileAvatar(size: 30)
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                }
                .frame(height: 34)
                .contentShape(Rectangle())
            }
        }
    }
}
#endif

private struct OffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Vooraf berekende rijen voor Home/Films/Series: één keer per lijst, op de achtergrond.
struct HomeIndex {
    struct Group<T>: Identifiable { let id: String; let items: [T] }
    var movieGroups: [Group<Movie>] = []
    var seriesGroups: [Group<Series>] = []
    var recent: [Movie] = []
    var movieByID: [String: Movie] = [:]
    var seriesByID: [String: Series] = [:]
    var channelByID: [String: Channel] = [:]
    var movieByIMDb: [String: Movie] = [:]
    var seriesTitles: Set<String> = []
    /// Rij "Films"/"Series" op het startscherm: best beoordeeld, anders nieuwst
    var popularMovies: [Movie] = []
    var popularSeries: [Series] = []
    /// Voor "Voor jou" en de Top 10-aanvulling (voorheen per keer op de hoofdthread door de hele lijst)
    var seriesByTitle: [String: Series] = [:]
    var movieGroupItems: [String: [Movie]] = [:]
    var seriesGroupItems: [String: [Series]] = [:]
    var localTopMovies: [Movie] = []
    var localTopSeries: [Series] = []
    /// Build 111: rij "Nieuw toegevoegd" op Home: films én series van de laatste 30 dagen (Xtream `added` /
    /// `last_modified`), nieuwste eerst, max. 30; zonder datum (M3U) blijft hij leeg
    var recentTitles: [DetailTarget] = []
    /// Build 111: TMDB-id van de bron → titel (rijen Binnenkort / Nieuw op streamingdiensten)
    var movieByTMDB: [Int: Movie] = [:]
    var seriesByTMDB: [Int: Series] = [:]

    static func build(_ lib: Library) -> HomeIndex {
        var x = HomeIndex()
        // zelfde id meer dan eens (dezelfde stream twee keer in de lijst): één keer per rij, anders loopt SwiftUI vast
        let movies = uniqueByID(lib.movies), series = uniqueByID(lib.series)
        var mOrder: [String] = [], mGroups: [String: [Movie]] = [:]
        for m in lib.movies {
            if mGroups[m.group] == nil { mOrder.append(m.group) }
            mGroups[m.group, default: []].append(m)
            x.movieByID[m.id] = m
            if let i = m.imdbID, !i.isEmpty { x.movieByIMDb[i] = m }
        }
        // build 150: samengevoegde categorieën ("NL | Netflix" + "Multi | Netflix"): dezelfde titel maar één keer
        for g in mOrder {
            mGroups[g] = CategoryMerge.unique(uniqueByID(mGroups[g] ?? [])) {
                CategoryMerge.titleKey(id: $0.id, title: ContentLanguage.displayTitle($0.title), year: $0.year, tmdb: $0.tmdbID, imdb: $0.imdbID)
            }
        }
        x.movieGroups = mOrder.map { Group(id: $0, items: mGroups[$0] ?? []) }
        x.movieGroupItems = mGroups
        var sOrder: [String] = [], sGroups: [String: [Series]] = [:]
        for s in lib.series {
            if sGroups[s.group] == nil { sOrder.append(s.group) }
            sGroups[s.group, default: []].append(s)
            x.seriesByID[s.id] = s
            x.seriesTitles.insert(s.title)
            if x.seriesByTitle[s.title] == nil { x.seriesByTitle[s.title] = s }
        }
        for g in sOrder {
            sGroups[g] = CategoryMerge.unique(uniqueByID(sGroups[g] ?? [])) {
                CategoryMerge.titleKey(id: $0.id, title: ContentLanguage.displayTitle($0.title), year: $0.year, tmdb: $0.tmdbID, imdb: $0.imdbID)
            }
        }
        x.seriesGroups = sOrder.map { Group(id: $0, items: sGroups[$0] ?? []) }
        x.seriesGroupItems = sGroups
        for c in lib.channels { x.channelByID[c.id] = c }
        x.recent = movies.filter { $0.addedAt != nil }.sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }
        x.popularMovies = Array(movies.filter { $0.poster != nil }
            .sorted { ($0.rating ?? 0, $0.addedAt ?? .distantPast) > ($1.rating ?? 0, $1.addedAt ?? .distantPast) }.prefix(60))
        x.popularSeries = Array(series.filter { $0.poster != nil }.sorted { ($0.rating ?? 0) > ($1.rating ?? 0) }.prefix(60))
        x.localTopMovies = localTop(movies, rating: \.rating, added: \.addedAt, poster: \.poster)
        x.localTopSeries = localTop(series, rating: \.rating, added: nil, poster: \.poster)
        // build 111
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        var fresh: [(t: DetailTarget, at: Date)] = []
        for m in movies { if let a = m.addedAt, a >= cutoff { fresh.append((.movie(m), a)) } }
        for s in series { if let a = s.addedAt, a >= cutoff { fresh.append((.series(s), a)) } }
        x.recentTitles = Array(fresh.sorted { $0.at > $1.at }.prefix(30).map(\.t))
        for m in movies { if let t = m.tmdbID, x.movieByTMDB[t] == nil { x.movieByTMDB[t] = m } }
        for s in series { if let t = s.tmdbID, x.seriesByTMDB[t] == nil { x.seriesByTMDB[t] = s } }
        return x
    }

    /// Eigen Top 10 als er (nog) geen trending-gegevens zijn: hoogste score, dan nieuwste, met poster.
    static func localTop<T>(_ items: [T], rating: KeyPath<T, Double?>, added: KeyPath<T, Date?>?, poster: KeyPath<T, URL?>) -> [T] {
        let withPoster = items.filter { $0[keyPath: poster] != nil }
        let pool = withPoster.isEmpty ? items : withPoster
        let rated = pool.filter { ($0[keyPath: rating] ?? 0) > 0 }
        if rated.count >= 10 {
            return Array(rated.sorted { ($0[keyPath: rating] ?? 0) > ($1[keyPath: rating] ?? 0) }.prefix(10))
        }
        if let added {
            let recent = pool.filter { $0[keyPath: added] != nil }.sorted { $0[keyPath: added]! > $1[keyPath: added]! }
            if recent.count >= 10 { return Array(recent.prefix(10)) }
        }
        return Array(pool.prefix(10))
    }

    /// `n` willekeurige elementen (zonder herhaling) die aan `ok` voldoen, zonder de hele lijst te filteren en te
    /// schudden; alleen als de steekproef te weinig oplevert, de hele lijst.
    static func sample<T>(_ xs: [T], _ n: Int, where ok: (T) -> Bool = { _ in true }) -> [T] {
        guard n > 0, !xs.isEmpty else { return [] }
        if xs.count > n * 4 {
            var out: [T] = [], picked = Set<Int>()
            var tries = 0
            while out.count < n && tries < n * 20 {
                tries += 1
                let i = Int.random(in: 0..<xs.count)
                if picked.insert(i).inserted && ok(xs[i]) { out.append(xs[i]) }
            }
            if out.count == n { return out }
        }
        return Array(xs.filter(ok).shuffled().prefix(n))
    }

    /// Willekeurig item met poster (steekproef; alleen bij weinig posters de hele lijst).
    static func randomWithPoster(_ xs: [Movie]) -> Movie? { sample(xs, 1, where: { $0.poster != nil }).first }
    static func randomWithPoster(_ xs: [Series]) -> Series? { sample(xs, 1, where: { $0.poster != nil }).first }

    private func itemID(_ key: String, _ playlist: UUID) -> Substring? {
        // server-id hoofdletterongevoelig: web/Android/Samsung TV schrijven hem soms met kleine letters
        let p = playlist.uuidString
        guard key.count > p.count + 1, key.prefix(p.count).caseInsensitiveCompare(p) == .orderedSame,
              key[key.index(key.startIndex, offsetBy: p.count)] == "|" else { return nil }
        return key.dropFirst(p.count + 1)
    }
    func movie(forKey k: String, playlist: UUID) -> Movie? { itemID(k, playlist).flatMap { movieByID[String($0)] } }
    func series(forKey k: String, playlist: UUID) -> Series? { itemID(k, playlist).flatMap { seriesByID[String($0)] } }
    func channel(forKey k: String, playlist: UUID) -> Channel? { itemID(k, playlist).flatMap { channelByID[String($0)] } }
    func movie(imdb: String) -> Movie? { movieByIMDb[imdb] }
}


/// Build 195: weggehaalde "Nieuwe aflevering"-tegels per profiel onthouden (serie → laatste weggehaalde aflevering "S-E").
/// De tegel komt pas terug bij een nieuwere aflevering. Staat op dit apparaat (de tegel zelf volgt uit je gesyncte lijst
/// en kijkgeschiedenis).
enum NewEpisodeDismissals {
    private static func storeKey(_ profile: UUID?) -> String { "newEpisodeDismissed.\(profile?.uuidString ?? "main")" }

    static func load(profile: UUID?) -> [String: String] {
        UserDefaults.standard.dictionary(forKey: storeKey(profile)) as? [String: String] ?? [:]
    }

    static func set(profile: UUID?, server: UUID?, series: String, episode: String) {
        var d = load(profile: profile)
        d[(server?.uuidString ?? "") + "|" + series] = episode
        UserDefaults.standard.set(d, forKey: storeKey(profile))
    }
}
