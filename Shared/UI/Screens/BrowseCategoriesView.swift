import SwiftUI

/// "Categorieën" (build 85), in Netflix-stijl: tegels per genre (TMDB/IMDb-genres en de naam van de categorie op je
/// server) en de categorieën van je server zelf ("Van je server"). Volgt verborgen categorieën, het kinderslot en
/// de leeftijdsgrens van het profiel, want alles komt uit de al gefilterde bibliotheek.
struct BrowseCategoriesView: View {
    var initialScope: BrowseScope = .all
    /// Als blad geopend (tegel "Alle categorieën" op Home): met sluitknop
    var modal = false
    /// Build 86: geopend vanuit Mijn Bingr (in de navigatie): titel in de navigatiebalk
    var pushed = false
    /// Build 140: als tabblad (naast Series): ook de categorieën van Live TV
    var asTab = false

    @EnvironmentObject var playlists: PlaylistService
    @EnvironmentObject var meta: MetadataService
    @ObservedObject private var ages = AgeRatingService.shared
    @ObservedObject private var store = BrowseIndexStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var scope: BrowseScope?
    @State private var open: BrowseCategory?
    /// Build 140: Live TV gekozen (alleen als tabblad)
    @State private var live = false
    @State private var openGroup: ChannelGroupTarget?
    /// Build 171: filterchip (nil = Alle, "★" = vastgepind, anders een land/regio)
    @State private var region: String?
    /// Build 171: vastgepinde categorieën (per profiel)
    @ObservedObject private var cloud = CloudStore.shared

    private var current: BrowseScope { scope ?? initialScope }

    /// Build 171: past deze categorie bij de gekozen chip?
    private func matches(_ name: String) -> Bool {
        switch region {
        case nil: return true
        case .some(CategoryRegionChips.pinnedTag): return cloud.isPinned171(name)
        case let r?: return CategoryRaw171.region(name) == r
        }
    }

    /// Build 171: vastgepinde eerst, dan op de chip gefilterd
    private func arranged<T>(_ list: [T], name: (T) -> String) -> [T] {
        CategoryRegion171.ordered(list.filter { matches(name($0)) }) { cloud.isPinned171(name($0)) }
    }

    /// Build 171: chips voor wat er nu getoond wordt (Live TV of de categorieën van de server)
    private func chips(_ names: [String]) -> some View {
        CategoryRegionChips(regions: CategoryRegion171.chips(names.map { CategoryRaw171.region($0) }),
                            hasPinned: names.contains { cloud.isPinned171($0) }, selection: $region)
    }
    private var showsLive: Bool { asTab && !playlists.library.channels.isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: tvScaled(22)) {
                header
                if live && showsLive {
                    chips(channelGroups.map(\.name))
                    liveSection
                } else {
                    let idx = store.index
                    let genres = region == nil ? idx.genres.filter { $0.count(current) > 0 } : []
                    let allServer = idx.server.filter { $0.count(current) > 0 }
                    let server = arranged(allServer) { $0.title }
                    chips(allServer.map(\.title))
                    if genres.isEmpty && server.isEmpty {
                        emptyState
                    } else {
                        // build 171: met een chip alleen de categorieën van je server (vastgepinde bovenaan)
                        if !server.isEmpty && region != nil { section(L("From your server"), server, menu: true) }
                        if !genres.isEmpty { section(L("Genres"), genres) }
                        if !server.isEmpty && region == nil { section(L("From your server"), server, menu: true) }
                    }
                }
            }
            .padding(.bottom, 40)
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task(id: store.key(playlists) + "\(meta.cache.count / 50)-\(ages.cache.count / 50)") {
            store.refresh(playlists)
        }
        .fullScreenCover(item: $open) { BrowseCategoryView(category: $0, initialScope: current) }
        .fullScreenCover(item: $openGroup) { ChannelGroupView(group: $0.name) }
        .navigationTitle(pushed ? L("Categories") : "")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: tvScaled(12)) {
            if !pushed {
                HStack(spacing: 12) {
                    Text(L("Categories")).font(.system(size: tvScaled(28), weight: .heavy)).foregroundStyle(.white)
                    Spacer()
                    #if !os(tvOS)
                    if modal {
                        Button { dismiss() } label: {
                            Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                                .frame(width: 40, height: 40).background(.ultraThinMaterial, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("Close"))
                    }
                    #endif
                }
            }
            if showsLive {
                // build 140: Live TV, Films, Series (en Alles)
                Picker("", selection: Binding(get: { live ? "live" : current.rawValue },
                                              set: { v in
                                                  if v == "live" { live = true }
                                                  else { live = false; scope = BrowseScope(rawValue: v) }
                                              })) {
                    Text(L("Live TV")).tag("live")
                    ForEach(BrowseScope.allCases) { s in Text(s.title).tag(s.rawValue) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: tvScaled(560))
            } else {
                Picker("", selection: Binding(get: { current }, set: { scope = $0 })) {
                    ForEach(BrowseScope.allCases) { s in Text(s.title).tag(s) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: tvScaled(420))
            }
        }
        .padding(.horizontal, Theme.edge)
        .padding(.top, tvScaled(modal ? 16 : 8))
    }

    @ViewBuilder private var emptyState: some View {
        VStack(spacing: 12) {
            if store.isBuilding || playlists.isLoading || playlists.isFiltering {
                ProgressView().tint(.white)
            } else {
                Image(systemName: "square.grid.2x2").font(.system(size: tvScaled(40))).foregroundStyle(Theme.secondary)
                Text(L("No titles found in this playlist.")).foregroundStyle(Theme.secondary)
            }
        }
        .frame(maxWidth: .infinity).padding(.top, 80)
    }

    /// Build 140: categorieën van Live TV (de zendergroepen zoals Live TV ze toont, al gefilterd voor dit profiel)
    @ViewBuilder private var liveSection: some View {
        let groups = arranged(channelGroups) { $0.name }
        if groups.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: tvScaled(40))).foregroundStyle(Theme.secondary)
                Text(L("No channels found.")).foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity).padding(.top, 80)
        } else {
            LazyVGrid(columns: columns, spacing: tvScaled(12)) {
                ForEach(groups) { g in
                    Button { openGroup = ChannelGroupTarget(name: g.name) } label: {
                        ChannelGroupTile(title: g.name, count: g.count, logos: g.logos)
                    }
                    .cardButton()
                    .tileHover()
                    .contextMenu { CategoryTileMenu(display: g.name) }   // build 171: vastpinnen, verbergen
                    .overlay(alignment: .topLeading) { pinBadge(g.name) }
                    .accessibilityLabel("\(g.name), \(L("%d channels", g.count))")
                }
            }
            .padding(.horizontal, Theme.edge)
            #if os(tvOS)
            .padding(.vertical, 20)
            #endif
        }
    }

    private var channelGroups: [ChannelGroupInfo] {
        var order: [String] = []
        var count: [String: Int] = [:]
        var logos: [String: [URL]] = [:]
        for c in playlists.library.channels {
            if count[c.group] == nil { order.append(c.group) }
            count[c.group, default: 0] += 1
            if let l = c.logo, (logos[c.group]?.count ?? 0) < 4 { logos[c.group, default: []].append(l) }
        }
        return order.map { ChannelGroupInfo(name: $0, count: count[$0] ?? 0, logos: logos[$0] ?? []) }
    }

    private var columns: [GridItem] {
        #if os(tvOS)
        Array(repeating: GridItem(.flexible(), spacing: 40, alignment: .top), count: 4)
        #else
        [GridItem(.adaptive(minimum: 160, maximum: 300), spacing: 12, alignment: .top)]
        #endif
    }

    /// Build 171: speldje op een vastgepinde categorie
    @ViewBuilder private func pinBadge(_ name: String) -> some View {
        if cloud.isPinned171(name) {
            Image(systemName: "pin.fill").font(.system(size: tvScaled(11), weight: .bold))
                .foregroundStyle(.white).padding(tvScaled(6))
                .background(Theme.red, in: Circle()).padding(tvScaled(6))
                .allowsHitTesting(false)
        }
    }

    private func section(_ title: String, _ list: [BrowseCategory], menu: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: tvScaled(10)) {
            Text(title).font(Theme.titleFont).foregroundStyle(.white).padding(.horizontal, Theme.edge)
            LazyVGrid(columns: columns, spacing: tvScaled(12)) {
                ForEach(list) { c in
                    Button { open = c } label: {
                        BrowseCategoryTile(title: c.title, count: c.count(current), covers: c.covers(current), colors: c.colors)
                    }
                    .cardButton()
                    .tileHover()
                    .contextMenu { if menu { CategoryTileMenu(display: c.title) } }
                    .overlay(alignment: .topLeading) { if menu { pinBadge(c.title) } }
                    .accessibilityLabel("\(c.title), \(L("%d titles", c.count(current)))")
                }
            }
            .padding(.horizontal, Theme.edge)
            #if os(tvOS)
            .padding(.vertical, 20)
            #endif
        }
    }
}

/// Tegel: naam en aantal op een kleurverloop, met een waaier van 3–4 posters rechts.
struct BrowseCategoryTile: View {
    let title: String
    let count: Int
    let covers: [URL]
    let colors: (UInt32, UInt32)
    @Environment(\.tvFocused) private var focused

    var body: some View {
        GeometryReader { g in
            let h = g.size.height
            let pw = h * 0.78 / 1.5
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: [Color(hex: colors.0), Color(hex: colors.1)], startPoint: .topLeading, endPoint: .bottomTrailing)
                // waaier van posters, de populairste vooraan
                ZStack {
                    ForEach(Array(covers.prefix(4).enumerated().reversed()), id: \.offset) { i, u in
                        RemoteImage(url: u, placeholder: "", maxPixel: 360)
                            .frame(width: pw, height: pw * 1.5)
                            .clipShape(RoundedRectangle(cornerRadius: tvScaled(4)))
                            .shadow(color: .black.opacity(0.5), radius: 6, x: -2, y: 3)
                            .rotationEffect(.degrees(Double(i) * 7 - 4), anchor: .bottom)
                            .offset(x: -CGFloat(i) * pw * 0.42, y: CGFloat(i) * h * 0.03)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .offset(x: pw * 0.18, y: h * 0.12)
                LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0.05)], startPoint: .leading, endPoint: .trailing)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: tvScaled(16), weight: .heavy))
                        .foregroundStyle(.white)
                        .lineLimit(2).minimumScaleFactor(0.7)
                        .shadow(color: .black.opacity(0.5), radius: 4)
                    Text(L("%d titles", count))
                        .font(.system(size: tvScaled(11), weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                }
                .frame(maxWidth: g.size.width * 0.6, alignment: .leading)
                .padding(tvScaled(10))
            }
            .frame(width: g.size.width, height: h)
        }
        .aspectRatio(16.0 / 9.5, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: tvScaled(8)))
        .overlay(RoundedRectangle(cornerRadius: tvScaled(8)).stroke(.white.opacity(focused ? 0.9 : 0.08), lineWidth: focused ? 3 : 1))
        .contentShape(RoundedRectangle(cornerRadius: tvScaled(8)))
    }
}

/// Build 86: laatste tegel van de rij Categorieën op Home, opent het overzicht.
struct BrowseAllTile: View {
    @Environment(\.tvFocused) private var focused

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x3F3F46), Color(hex: 0x111114)], startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: tvScaled(6)) {
                Image(systemName: "square.grid.2x2").font(.system(size: tvScaled(24), weight: .semibold))
                Text(L("All categories"))
                    .font(.system(size: tvScaled(15), weight: .heavy))
                    .lineLimit(2).minimumScaleFactor(0.7)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(.white)
            .padding(tvScaled(10))
        }
        .aspectRatio(16.0 / 9.5, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: tvScaled(8)))
        .overlay(RoundedRectangle(cornerRadius: tvScaled(8)).stroke(.white.opacity(focused ? 0.9 : 0.08), lineWidth: focused ? 3 : 1))
        .contentShape(RoundedRectangle(cornerRadius: tvScaled(8)))
    }
}

extension BrowseIndex {
    /// Build 86: tegels voor de rij op Home: de genres met de meeste titels, aangevuld met de grootste categorieën
    /// van je server.
    func homeTiles(_ n: Int = 10) -> [BrowseCategory] {
        var out = Array(genres.prefix(n))
        if out.count < n {
            out += server.sorted { $0.entries.count > $1.entries.count }.prefix(n - out.count)
        }
        return out
    }
}

// MARK: - Categoriepagina

/// Eén categorie: naam en aantal, Alles/Films/Series, sorteren (Populair, Nieuwste, A–Z, Beoordeling) en een raster
/// van posters dat in porties bijlaadt.
struct BrowseCategoryView: View {
    let category: BrowseCategory
    var initialScope: BrowseScope = .all

    @EnvironmentObject var app: AppState
    @EnvironmentObject var playlists: PlaylistService
    @EnvironmentObject var store: CloudStore
    @EnvironmentObject var trakt: TraktSync
    @EnvironmentObject var meta: MetadataService
    @Environment(\.dismiss) private var dismiss
    @AppStorage("browse.sort") private var sortRaw = BrowseSort.popular.rawValue
    @ObservedObject private var browseStore = BrowseIndexStore.shared
    @ObservedObject private var ageRatings = AgeRatingService.shared   // build 218: loopt de TMDB-aanvulling nog?
    @State private var scope: BrowseScope?
    /// build 217: gekozen genres (indexen in BrowseGenre.all) en de aantallen voor het menu
    @State private var genreSel: Set<Int> = []
    @State private var genreCounts: [Int: Int] = [:]
    @State private var lastKey = ""
    @State private var list: [BrowseEntry] = []
    @State private var sorting = true
    @State private var limit = BrowseCategoryView.page
    @State private var detail: DetailTarget?
    @State private var collecting: CollectionTarget?

    private static let page = 60
    private var sort: BrowseSort { BrowseSort(rawValue: sortRaw) ?? .popular }
    /// Gekozen soort; zonder films of zonder series altijd Alles
    private var current: BrowseScope {
        let s = scope ?? initialScope
        return live.count(s) > 0 ? s : .all
    }
    /// De nieuwste versie van deze categorie (de index wordt aangevuld met genres van TMDB terwijl de pagina open staat)
    private var live: BrowseCategory {
        (category.source == .genre ? browseStore.index.genres : browseStore.index.server).first { $0.id == category.id } ?? category
    }
    /// Op een genretegel is dat genre zelf geen keuze (alle titels hebben het al)
    private var ownGenre: Set<Int> {
        guard category.id.hasPrefix("genre:") else { return [] }
        let key = String(category.id.dropFirst(6))
        return Set(BrowseGenre.all.indices.filter { BrowseGenre.all[$0].key == key })
    }
    private var genreItems: [GenreFilter217.MenuItem] {
        GenreFilter217.menu(counts: genreCounts, selected: genreSel, hidden: ownGenre)
    }
    private var pid: UUID? { playlists.source?.id }
    private var bothKinds: Bool { live.movieCount > 0 && live.seriesCount > 0 }

    #if os(tvOS)
    private let gap: CGFloat = 40
    private let minWidth: CGFloat = 230
    #else
    private let gap: CGFloat = 10
    private let minWidth: CGFloat = 105
    #endif

    var body: some View {
        GeometryReader { g in
            let avail = max(200, g.size.width - Theme.edge * 2)
            let cols = max(3, Int((avail + gap) / (minWidth + gap)))
            let w = floor((avail - gap * CGFloat(cols - 1)) / CGFloat(cols))
            ScrollView {
                VStack(alignment: .leading, spacing: tvScaled(16)) {
                    header
                    if sorting && list.isEmpty {
                        ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 60)
                    } else if list.isEmpty && !genreSel.isEmpty {
                        VStack(spacing: tvScaled(14)) {
                            Text(L("No titles with these genres."))
                                .font(.system(size: tvScaled(15), weight: .semibold)).foregroundStyle(Theme.secondary)
                            Button { genreSel = [] } label: {
                                Text(L("Clear filter"))
                                    .font(.system(size: tvScaled(14), weight: .semibold)).foregroundStyle(.white)
                                    .padding(.horizontal, tvScaled(14)).padding(.vertical, tvScaled(8))
                                    .background(Theme.elevated, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: .infinity).padding(.top, 60)
                    } else {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(w), spacing: gap, alignment: .top), count: cols),
                                  alignment: .leading, spacing: tvScaled(12)) {
                            ForEach(list.prefix(limit)) { e in
                                cell(e, width: w)
                                    .onAppear { if e.id == list.prefix(limit).last?.id { loadMore() } }
                            }
                        }
                        .padding(.horizontal, Theme.edge)
                        #if os(tvOS)
                        .padding(.vertical, 30)
                        #endif
                        if limit < list.count {
                            ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.vertical, 20)
                                .onAppear { loadMore() }
                        }
                    }
                }
                .padding(.bottom, 40)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task(id: "\(category.id)-\(live.entries.count)-\(browseStore.revision)-\(current.rawValue)-\(sort.rawValue)-\(genreSel.sorted())") { await resort() }
        // build 217: de genres van TMDB komen op de achtergrond binnen; zo lang de pagina open staat de index af en toe verversen
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                await MainActor.run { browseStore.refresh(playlists) }
            }
        }
        .sheet(item: $collecting) { AddToCollectionSheet(target: $0) }
        .parentGate171()   // build 171
        #if !os(tvOS)
        .sheet(item: $detail) { DetailView(target: $0).presentationDragIndicator(.visible) }
        #else
        .fullScreenCover(item: $detail) { DetailView(target: $0) }
        #endif
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: tvScaled(12)) {
            HStack(alignment: .center, spacing: tvScaled(10)) {
                #if !os(tvOS)
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Back"))
                #endif
                VStack(alignment: .leading, spacing: 2) {
                    Text(category.title)
                        .font(.system(size: tvScaled(26), weight: .heavy)).foregroundStyle(.white)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text(L("%d titles", genreSel.isEmpty ? live.count(current) : list.count))
                        .font(.system(size: tvScaled(13), weight: .semibold)).foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 8)
            }
            HStack(spacing: tvScaled(12)) {
                if bothKinds {
                    Picker("", selection: Binding(get: { current }, set: { scope = $0 })) {
                        ForEach(BrowseScope.allCases) { s in Text(s.title).tag(s) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: tvScaled(360))
                }
                Spacer(minLength: 0)
                if GenreFilter217.showsMenu(genres: genreItems.count, busy: ageRatings.isPrefetching) {
                    genreMenu
                }
                Menu {
                    Picker(L("Sort"), selection: $sortRaw) {
                        ForEach(BrowseSort.allCases) { s in Text(s.title).tag(s.rawValue) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.arrow.down")
                        Text(sort.title)
                    }
                    .font(.system(size: tvScaled(14), weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, tvScaled(12)).padding(.vertical, tvScaled(7))
                    .background(Theme.elevated, in: Capsule())
                }
                #if os(macOS)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                #endif
                .accessibilityLabel(L("Sort"))
            }
        }
        .padding(.horizontal, Theme.edge - tvScaled(4))
        .padding(.top, tvScaled(10))
    }

    /// Genrefilter (build 217): meerdere genres tegelijk; een titel moet ze allemaal hebben
    private var genreMenu: some View {
        Menu {
            ForEach(genreItems, id: \.genre) { (item: GenreFilter217.MenuItem) in
                Button {
                    genreSel = GenreFilter217.toggled(genreSel, item.genre)
                } label: {
                    if genreSel.contains(item.genre) {
                        Label("\(BrowseGenre.all[item.genre].title) (\(item.count))", systemImage: "checkmark")
                    } else {
                        Text("\(BrowseGenre.all[item.genre].title) (\(item.count))")
                    }
                }
            }
            if !genreSel.isEmpty {
                Divider()
                Button(role: .destructive) { genreSel = [] } label: {
                    Label(L("Clear filter"), systemImage: "xmark.circle")
                }
            }
            // build 218: de genres die er al zijn staan hierboven; zolang er wordt aangevuld een kleine regel onderaan
            if GenreFilter217.showsBusyLine(busy: ageRatings.isPrefetching) {
                if !genreItems.isEmpty { Divider() }
                Text(L("Adding genres…"))
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: genreSel.isEmpty ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                Text(genreSel.isEmpty ? L("Genre") : "\(L("Genre")) · \(genreSel.count)")
            }
            .font(.system(size: tvScaled(14), weight: .semibold))
            .foregroundStyle(genreSel.isEmpty ? Color.white : Theme.onAccent)
            .padding(.horizontal, tvScaled(12)).padding(.vertical, tvScaled(7))
            .background(genreSel.isEmpty ? Theme.elevated : Theme.red, in: Capsule())
        }
        #if os(macOS)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        #endif
        .accessibilityLabel(L("Genre"))
    }

    @ViewBuilder private func cell(_ e: BrowseEntry, width: CGFloat) -> some View {
        Button { detail = e.target } label: {
            switch e.target {
            case .movie(let m):
                let imdb = trakt.imdb(for: m)
                let recent = (m.addedAt ?? .distantPast) > Date().addingTimeInterval(-14 * 86400)
                PosterCard(title: m.title, poster: m.poster ?? meta.cached(m)?.poster, imdbID: imdb,
                           watched: Playables.isWatched(movie: m, imdb: imdb),
                           progress: store.progress[m.id]?.fraction,
                           badge: recent ? L("Recently added") : nil,
                           width: width, language: ContentLanguage.of(m))
                    .titlePreview176(.movie(m))
            case .series(let s):
                let imdb = trakt.imdb(for: s)
                PosterCard(title: s.title, poster: s.poster ?? meta.cached(s)?.poster, imdbID: imdb,
                           watched: Playables.isSeriesWatched(s, imdb: imdb), watchedEpisodes: Playables.watchedEpisodeCount(s, imdb: imdb),
                           width: width, language: ContentLanguage.of(s))
                    .titlePreview176(.series(s))
            }
        }
        .cardButton()
        .contextMenu { menu(e.target) }
    }

    @ViewBuilder private func menu(_ t: DetailTarget) -> some View {
        switch t {
        case .movie(let m):
            let imdb = trakt.imdb(for: m)
            Button { play(m) } label: { Label(L("Play"), systemImage: "play.fill") }
            let watched = Playables.isWatched(movie: m, imdb: imdb)
            Button {
                Watched154.setMovie(m, imdb: imdb, !watched)   // build 154: ook de inhoudssleutels
                Task { await trakt.setWatched(Playables.movie(m, imdb: imdb), !watched) }
            } label: { Label(watched ? L("Mark as unwatched") : L("Mark as watched"), systemImage: watched ? "eye.slash" : "checkmark.circle") }
        case .series:
            Button { detail = t } label: { Label(L("More info"), systemImage: "info.circle") }
        }
        // build 140: de sleutel van de eigen server van de titel (anders kwam hij met de verkeerde server in Mijn lijst)
        if let pid = t.sourceID ?? pid {
            Button { store.toggleMyList(pid, t.id); PlusCheckFeedback.toggled() } label: {
                Label(store.inMyList(pid, t.id) ? L("Remove from My List") : L("Add to My List"),
                      systemImage: PlusCheckGlyph.symbol(store.inMyList(pid, t.id)))
            }
        }
        Button { collecting = .detail(t) } label: {
            Label(L("Add to collection…"), systemImage: "rectangle.stack.badge.plus")
        }
        BlockTitleMenuItem(target: t, server: pid)   // build 171
        LockTitleMenuItem(target: t, server: pid)   // build 176
    }

    /// Profielen met een leeftijdsgrens gaan via de detailpagina (die controleert de classificatie), zoals op Home.
    private func play(_ m: Movie) {
        if store.activeProfile?.effectiveAgeLimit != nil { detail = .movie(m); return }
        app.play(Playables.movie(m, imdb: trakt.imdb(for: m)))
    }

    private func loadMore() {
        guard limit < list.count else { return }
        limit = min(list.count, limit + Self.page)
    }

    /// Sorteren buiten de hoofdthread (categorieën kunnen duizenden titels hebben).
    private func resort() async {
        let entries = live.entries, s = sort, sc = current
        // alleen bij een andere keuze (soort, sortering, genre) terug naar boven; een aanvulling van de index laat de lijst staan
        let key = "\(category.id)-\(sc.rawValue)-\(s.rawValue)-\(genreSel.sorted())"
        let reset = key != lastKey
        if reset { sorting = true }
        let sel = genreSel
        let (out, counts, all) = await Task.detached(priority: .userInitiated) { () -> ([BrowseEntry], [Int: Int], Set<Int>) in
            let scoped = entries.filter { sc.includes($0) }
            let counts = GenreFilter217.counts(scoped, selected: sel, genres: { $0.genres })
            let every = Set(scoped.flatMap(\.genres))
            return (s.sorted(GenreFilter217.filter(scoped, selected: sel, genres: { $0.genres })), counts, every)
        }.value
        guard !Task.isCancelled else { return }
        genreCounts = counts
        // een gekozen genre dat in deze lijst niet (meer) voorkomt valt weg
        let kept = GenreFilter217.pruned(sel, available: all)
        if kept != sel { genreSel = kept }
        list = out
        if reset { limit = Self.page; lastKey = key }
        sorting = false
    }
}

extension View {
    /// Muis/trackpad (iPad en Mac): tegel licht op en komt iets naar voren.
    @ViewBuilder func tileHover() -> some View {
        #if os(iOS)
        self.hoverEffect(.lift)
        #elseif os(macOS)
        self.modifier(MacHoverLift())
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct MacHoverLift: ViewModifier {
    @State private var hover = false
    func body(content: Content) -> some View {
        content
            .scaleEffect(hover ? 1.03 : 1)
            .brightness(hover ? 0.06 : 0)
            .shadow(color: .black.opacity(hover ? 0.5 : 0), radius: 10, y: 6)
            .animation(.easeOut(duration: 0.15), value: hover)
            .onHover { hover = $0 }
    }
}
#endif

// MARK: - Build 140: categorieën van Live TV

struct ChannelGroupInfo: Identifiable {
    let name: String
    let count: Int
    let logos: [URL]
    var id: String { name }
}

struct ChannelGroupTarget: Identifiable, Hashable {
    let name: String
    var id: String { name }
}

/// Tegel van een zendergroep: naam en aantal, met een paar zenderlogo's.
struct ChannelGroupTile: View {
    let title: String
    let count: Int
    let logos: [URL]
    @Environment(\.tvFocused) private var focused

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [Color(hex: 0x27272A), Color(hex: 0x111114)], startPoint: .topLeading, endPoint: .bottomTrailing)
            HStack(spacing: tvScaled(6)) {
                ForEach(Array(logos.prefix(3).enumerated()), id: \.offset) { _, u in
                    RemoteImage(url: u, contentMode: .fit, placeholder: "", maxPixel: 200)
                        .frame(width: tvScaled(34), height: tvScaled(34))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(tvScaled(10))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: tvScaled(16), weight: .heavy))
                    .foregroundStyle(.white)
                    .lineLimit(2).minimumScaleFactor(0.7)
                Text(L("%d channels", count))
                    .font(.system(size: tvScaled(11), weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .padding(tvScaled(10))
        }
        .aspectRatio(16.0 / 9.5, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: tvScaled(8)))
        .overlay(RoundedRectangle(cornerRadius: tvScaled(8)).stroke(.white.opacity(focused ? 0.9 : 0.08), lineWidth: focused ? 3 : 1))
        .contentShape(RoundedRectangle(cornerRadius: tvScaled(8)))
    }
}

/// De zenders van één groep; kiezen = afspelen (zappen binnen de groep, zoals vanuit Live TV).
struct ChannelGroupView: View {
    let group: String
    @EnvironmentObject var app: AppState
    @EnvironmentObject var playlists: PlaylistService
    @Environment(\.dismiss) private var dismiss

    private var channels: [Channel] { uniqueByID(playlists.library.channels.filter { $0.group == group }) }

    private var columns: [GridItem] {
        #if os(tvOS)
        Array(repeating: GridItem(.flexible(), spacing: 40, alignment: .top), count: 4)
        #else
        [GridItem(.adaptive(minimum: 160, maximum: 260), spacing: 12, alignment: .top)]
        #endif
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: tvScaled(16)) {
                HStack(spacing: 12) {
                    Text(group).font(.system(size: tvScaled(26), weight: .heavy)).foregroundStyle(.white).lineLimit(2)
                    Spacer()
                    #if !os(tvOS)
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 40, height: 40).background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("Close"))
                    #endif
                }
                .padding(.horizontal, Theme.edge)
                .padding(.top, tvScaled(16))
                let list = channels
                LazyVGrid(columns: columns, spacing: tvScaled(12)) {
                    ForEach(list) { c in
                        Button {
                            let lib = playlists.library
                            app.play(Playables.channel(c, now: lib.nowPlaying(c)), zap: list)
                        } label: {
                            ChannelCard(channel: c, now: playlists.library.nowPlaying(c))
                        }
                        .cardButton()
                    }
                }
                .padding(.horizontal, Theme.edge)
                #if os(tvOS)
                .padding(.vertical, 20)
                #endif
            }
            .padding(.bottom, 40)
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}
