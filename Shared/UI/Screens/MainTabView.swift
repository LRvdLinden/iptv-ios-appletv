import SwiftUI

struct MainTabView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var playlists: PlaylistService
    @State private var pendingDetail: DetailTarget?
    /// Build 120: titel uit een link zonder eenduidige match → zoekscherm met de titel ingevuld
    @State private var linkSearch: LinkSearch?
    @State private var resolvingLink = false
    @State private var screenshotCategories = Screenshots.isActive && Screenshots.screen == "categories"
    @AppStorage("ui.startTab") private var startTab = 0
    @AppStorage("ui.showLive") private var showLive = true
    @AppStorage("ui.showMovies") private var showMovies = true
    @AppStorage("ui.showSeries") private var showSeries = true
    #if os(iOS)
    /// Build 179 (iPhone Duo): tabbladen per size class in plaats van per apparaat: compact = iPhone, buitenscherm van
    /// de iPhone Duo en iPad in een smal venster; regulier = iPad en het binnenscherm van de iPhone Duo
    @Environment(\.horizontalSizeClass) private var hSize
    #endif

    @ViewBuilder private var myBingrTab: some View {
        #if os(iOS)
        if let img = ProfileTabIcon.image(CloudStore.shared) {
            Label { Text(L("My Bingr")) } icon: { Image(uiImage: img) }
        } else {
            Label(L("My Bingr"), systemImage: "person.crop.circle")
        }
        #elseif os(tvOS)
        // build 72: de ronde avatar van het actieve profiel aan het eind van de menubalk (als tvOS hem toont)
        if let img = ProfileTabIcon.image(CloudStore.shared, size: 40) {
            Label { Text(CloudStore.shared.activeProfile?.name ?? L("My Bingr")) } icon: { Image(uiImage: img) }
        } else {
            Label(CloudStore.shared.activeProfile?.name ?? L("My Bingr"), systemImage: "person.crop.circle")
        }
        #else
        Label(CloudStore.shared.activeProfile?.name ?? L("My Bingr"), systemImage: "person.crop.circle")
        #endif
    }

    /// App Store-screenshots: detailpagina schermvullend op iPad en Mac
    private static var screenshotWideDetail: Bool {
        guard Screenshots.isActive else { return false }
        #if os(macOS)
        return true
        #else
        return !isPhoneIdiom
        #endif
    }

    /// Alleen voor de App Store-screenshots (niet voor de layout: die volgt de size class, build 179)
    private static var isPhoneIdiom: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    private var hasLive: Bool { !playlists.library.channels.isEmpty || !(playlists.source?.kind.isMediaServer ?? false) }
    /// Build 172: tabblad Sport (wedstrijden uit de tv-gids), alleen met live tv
    private var hasSport: Bool { hasLive && showLive }

    /// Build 143: de tabbladen die er nu echt zijn, op dit platform. Met de SDK van iOS/tvOS 27 kan een TabView crashen
    /// als de selectie een tabblad is dat (nu) niet bestaat (release notes iOS/iPadOS 27: "TabView might crash when its
    /// selection is set to a hidden or otherwise unavailable tab"). Bijv. Live TV dat tijdens het laden of na een
    /// profielwissel even weg is, Mijn Bingr (5) dat alleen op Apple TV een tabblad is, Zoeken (4) en Downloads (6)
    /// die op de iPhone geen tabblad zijn, of een opgeslagen starttabblad. De selectie valt daarom altijd terug op Home.
    private var availableTabs: Set<Int> {
        // build 172: Sport (8) naast Series; op de iPhone (max. 5 tabbladen) in plaats van Categorieën, dat via Home
        // en Live TV bereikbaar blijft. Build 179: regels in Duo179.tabs (per size class).
        Set(Duo179.tabs(compact: compactTabs, live: hasLive && showLive, movies: showMovies, series: showSeries,
                        sport: hasSport, downloads: Self.hasDownloads, tv: Self.isTV))
    }

    /// Build 179: compacte breedte = de tabbladen van de iPhone (max. 5)
    private var compactTabs: Bool {
        #if os(iOS)
        return hSize == .compact
        #else
        return false
        #endif
    }

    private static var hasDownloads: Bool {
        #if os(iOS)
        return true
        #else
        return false
        #endif
    }

    private static var isTV: Bool {
        #if os(tvOS)
        return true
        #else
        return false
        #endif
    }

    /// Altijd een bestaand tabblad (anders Home)
    private var tabSelection: Binding<Int> {
        Binding(get: {
            let t = app.selectedTab ?? 0
            return availableTabs.contains(t) ? t : 0
        }, set: { v in
            app.selectedTab = availableTabs.contains(v) ? v : 0
        })
    }

    /// Build 145: "Servers bijwerken?" alleen op het hoofdscherm, niet tijdens het afspelen of in multiview (dan komt
    /// hij daarna terug)
    private var showStartPrompt: Bool {
        app.startPrompt && app.stage == .main && app.playing == nil && !app.showMultiview
    }

    var body: some View {
        ZStack {
            TabView(selection: tabSelection) {
                HomeView(filter: .all).tag(0)
                    .tabItem { Label(L("Home"), systemImage: "house.fill") }
                if hasLive && showLive {
                    LiveTVView().tag(1)
                        .tabItem { Label(L("Live TV"), systemImage: "dot.radiowaves.left.and.right") }
                }
                if showMovies {
                    HomeView(filter: .movies).tag(2)
                        .tabItem { Label(L("Movies"), systemImage: "film.stack") }
                }
                if showSeries {
                    HomeView(filter: .series).tag(3)
                        .tabItem { Label(L("Series"), systemImage: "rectangle.stack.fill") }
                }
                // Build 172: Sport naast Films en Series (Apple TV: in de bovenbalk)
                if hasSport {
                    SportView().tag(8)
                        .tabItem { Label(L("Sport"), systemImage: "sportscourt") }
                }
                // Build 140: Categorieën (Live TV, Films, Series) naast Series, op de plek van Mijn Bingr. Mijn Bingr
                // zit nu achter het profiel bovenin (Apple TV: de avatar aan het eind van de menubalk).
                // Kinderprofiel: alleen kindercategorieën (de bibliotheek is al gefilterd).
                if !compactTabs || !hasSport {
                    BrowseCategoriesView(asTab: true).tag(7)
                        .tabItem { Label(L("Categories"), systemImage: "square.grid.2x2") }
                }
                // iPhone toont max. 5 tabbladen (anders "Meer"); zoeken zit daar al als vergrootglas op Home/Films/Series
                if !compactTabs {
                    SearchView().tag(4)
                        .tabItem { Label(L("Search"), systemImage: "magnifyingglass") }
                }
                #if os(iOS)
                // iPad: Downloads als eigen tabblad (iPhone: in Mijn Bingr, want daar passen maar 5 tabbladen)
                if !compactTabs {
                    NavigationStack { DownloadsView() }.tag(6)
                        .tabItem { Label(L("Downloads"), systemImage: "arrow.down.circle") }
                }
                #endif
                #if os(tvOS)
                MyBingrView().tag(5)
                    .tabItem { myBingrTab }
                #endif
            }
            #if os(iOS)
            .toolbarBackground(.black.opacity(0.92), for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
            #endif
            #if os(tvOS)
            // build 145: tijdens de vraag kan de focus alleen naar de knoppen van de vraag
            .disabled(showStartPrompt)
            #else
            // build 145: alleen de knoppen sluiten de vraag (verdwijnt hij omdat er iets gaat spelen, dan komt hij terug)
            .alert(L("Update servers?"), isPresented: Binding(get: { showStartPrompt }, set: { _ in })) {
                Button(L("Update now")) { app.answerStartPrompt(update: true) }
                Button(L("Later"), role: .cancel) { app.answerStartPrompt(update: false) }
            } message: {
                Text(L("Your saved list is ready. Do you want to update your servers now?"))
            }
            #endif

            #if !os(tvOS)
            // build 171: radio blijft spelen terwijl je bladert (kleine speler boven de tabbalk)
            // build 179: met de tabbalk aan de zijkant (iPhone Duo) niet meer boven de tabbalk, maar naast de zijbalk
            RadioMiniPlayer()
                .frame(maxWidth: 560)
                .modifier(MiniPlayerPlacement179())
            #endif

            if playlists.isLoading {
                LoadingOverlay(text: playlists.loadingText, source: playlists.source)
                    .transition(.opacity)
            } else if playlists.isRefreshing {
                // de bewaarde lijst staat al in beeld; verversen gebeurt op de achtergrond
                UpdatingPill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, tvScaled(70))
                    .allowsHitTesting(false)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            // build 179: na het verversen: titels die de aanbieder verwijderd heeft
            if let n = playlists.cleanupNotice, !playlists.isLoading, !playlists.isRefreshing {
                Text(n)
                    .font(.system(size: tvScaled(14), weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, tvScaled(16)).padding(.vertical, tvScaled(9))
                    .background(.black.opacity(0.8), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.12)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, tvScaled(70))
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            #if os(tvOS)
            if showStartPrompt {
                StartUpdatePromptTV(onUpdate: { app.answerStartPrompt(update: true) },
                                    onLater: { app.answerStartPrompt(update: false) })
                    .transition(.opacity)
                    .zIndex(2)
            }
            #endif
        }
        .animation(.easeInOut, value: playlists.isLoading)
        .animation(.easeInOut, value: showStartPrompt)
        .animation(.easeInOut, value: playlists.isRefreshing)
        .animation(.easeInOut, value: playlists.cleanupNotice)
        .alert(L("Couldn't load playlist"), isPresented: Binding(get: { playlists.error != nil },
                                                                 set: { if !$0 { playlists.error = nil } })) {
            Button(L("Try again")) { if let s = playlists.source { Task { await playlists.select(s, forceRefresh: true) } } }
            Button("OK", role: .cancel) {}
        } message: { Text(playlists.error ?? "") }
        .onChange(of: playlists.library.channels.count + playlists.library.movies.count + playlists.library.series.count) { _, _ in
            openPending()
            openTitleLink()
        }
        .onChange(of: app.pendingTitleLink) { _, _ in openTitleLink() }
        .onChange(of: app.pendingBingrTV) { _, _ in openBingrTV() }
        // build 160: beoordelingsprompt niet met een detail of zoekscherm uit een link open
        .onChange(of: pendingDetail != nil || linkSearch != nil || resolvingLink) { _, b in ReviewPrompt.shared.mainBusy = b }
        // build 143: verdwijnt het gekozen tabblad (bijv. Live TV), dan naar Home
        .onChange(of: availableTabs) { _, tabs in
            if let t = app.selectedTab, !tabs.contains(t) { app.selectedTab = 0 }
        }
        .onChange(of: app.selectedTab) { _, t in
            if let t, !availableTabs.contains(t) { app.selectedTab = 0 }
        }
        .onChange(of: playlists.isLoading) { was, loading in
            // klaar met laden, ook als de bibliotheek leeg bleef: dan het zoekscherm
            if was && !loading { openTitleLink(loaded: true) }
        }
        .onAppear {
            openPending()
            openTitleLink()
            openBingrTV()
            if app.selectedTab == nil {
                let allowed = [0, hasLive && showLive ? 1 : -1, showMovies ? 2 : -1, showSeries ? 3 : -1]
                app.selectedTab = allowed.contains(startTab) ? startTab : 0
            }
            if let t = app.selectedTab, !availableTabs.contains(t) { app.selectedTab = 0 }   // build 143
        }
        #if !os(tvOS)
        .sheet(item: Self.screenshotWideDetail ? Binding<DetailTarget?>.constant(nil) : $pendingDetail) { DetailView(target: $0) }
        // App Store-screenshots op iPad en Mac: de detailpagina schermvullend (een blad is daar klein)
        .fullScreenCover(item: Self.screenshotWideDetail ? $pendingDetail : Binding<DetailTarget?>.constant(nil)) { DetailView(target: $0) }
        #else
        .fullScreenCover(item: $pendingDetail) { DetailView(target: $0) }
        #endif
        .fullScreenCover(item: $linkSearch) { SearchView(modal: true, initialQuery: $0.query) }
        #if os(iOS)
        // build 140: Mijn Bingr via het profiel bovenin (geen tabblad meer)
        .sheet(isPresented: $app.showingMyBingr) { MyBingrView(modal: true).presentationDragIndicator(.visible) }
        #elseif os(macOS)
        .fullScreenCover(isPresented: $app.showingMyBingr) { MyBingrView(modal: true) }
        #endif
        // App Store-screenshots: scherm "categories" (categorieën aan/uit)
        .fullScreenCover(isPresented: $screenshotCategories) {
            NavigationStack { CategoriesView().navigationTitle(L("Categories")) }
                .background(Color.black.ignoresSafeArea())
        }
    }

    /// Build 120: titel uit een link (e-mail van Bingr, deelknop sinds build 132) in de bibliotheek van de actieve bron zoeken: op TMDB-id of
    /// titel (+ jaar). Eén goede match → detailpagina, anders het zoekscherm. Wacht tot de bibliotheek geladen is.
    /// Build 227: link naar een BingrTV-serie: de detailpagina; onbekend of niet zichtbaar (uitgezet, geen server,
    /// kinderprofiel): stil naar Home.
    private func openBingrTV() {
        guard let id = app.pendingBingrTV else { return }
        app.pendingBingrTV = nil
        Task { @MainActor in
            let tv = BingrTVStore.shared
            _ = await tv.refresh(force: tv.show(forLinkUUID: id) == nil)
            // build 228: een serie-uuid of een video-uuid (een aflevering opent zijn serie)
            guard tv.isVisible(spot: .series), let show = tv.show(forLinkUUID: id) else { app.selectedTab = 0; return }
            pendingDetail = .series(tv.series(show))
        }
    }

    private func openTitleLink(loaded: Bool = false) {
        guard let link = app.pendingTitleLink, !resolvingLink, !playlists.isLoading,
              let src = playlists.source, src.id == app.preferredSource?.id else { return }
        let lib = playlists.library
        guard loaded || !lib.isEmptyLibrary else { return }
        app.pendingTitleLink = nil
        resolvingLink = true
        let movies = lib.movies, series = lib.series
        let pref = TrackPreferences.preferredAudio
        // build 132: staat de titel niet (eenduidig) op de actieve server, dan op de andere servers van het account
        // (cache op dit apparaat, met het filter van het profiel per server); openen gaat dan via die server
        let others = CloudStore.shared.playlists.filter { $0.id != src.id }
        let ctx = Dictionary(uniqueKeysWithValues: others.map { p in (p.id, playlists.context(for: p)) })
        Task {
            let r = await Task.detached(priority: .userInitiated) { () -> TitleLink.Resolution in
                let here = TitleLink.resolve(link, movies: movies, series: series, preferredAudio: pref)
                if case .detail = here { return here }
                for p in others {
                    guard let raw = PlaylistService.readCache(p) ?? PlaylistService.readAnyCatalog(p)?.0 else { continue }
                    let other = ctx[p.id].map { PlaylistService.apply(raw, $0) } ?? raw
                    guard case .detail(let t) = TitleLink.resolve(link, movies: other.movies, series: other.series,
                                                                   preferredAudio: pref) else { continue }
                    switch t {
                    case .movie(var m): m.sourceID = p.id; return .detail(.movie(m))
                    case .series(var x): x.sourceID = p.id; return .detail(.series(x))
                    }
                }
                return here
            }.value
            resolvingLink = false
            pendingDetail = nil
            linkSearch = nil
            switch r {
            case .detail(let t): pendingDetail = t
            case .search(let q): linkSearch = LinkSearch(query: q)
            }
            // intussen nog een link geopend
            openTitleLink()
        }
    }

    /// Item uit een andere afspeellijst (globaal zoeken / herinnering) openen zodra de lijst geladen is.
    private func openPending() {
        resumeLastChannel()
        guard let id = app.pendingItemID else { return }
        let lib = playlists.library
        if let c = lib.channels.first(where: { $0.id == id }) {
            app.pendingItemID = nil
            app.play(Playables.channel(c, now: lib.nowPlaying(c)), zap: lib.channels)
        } else if let m = lib.movies.first(where: { $0.id == id }) {
            app.pendingItemID = nil; pendingDetail = .movie(m)
        } else if let s = lib.series.first(where: { $0.id == id }) {
            app.pendingItemID = nil; pendingDetail = .series(s)
        }
    }
}

extension MainTabView {
    /// "Start bij laatste zender" (build 52): de laatst bekeken zender van dit profiel op deze server openen.
    fileprivate func resumeLastChannel() {
        guard app.resumeLastChannelPending, app.playing == nil, let pid = playlists.source?.id else { return }
        let lib = playlists.library
        guard !lib.channels.isEmpty else { return }
        app.resumeLastChannelPending = false
        let prefix = pid.uuidString + "|"
        guard let k = CloudStore.shared.recentChannels.first(where: { $0.count > prefix.count && $0.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame }),
              let c = lib.channels.first(where: { $0.id == String(k.dropFirst(prefix.count)) }) else { return }
        // zappen binnen dezelfde groep, zoals vanuit Live TV
        app.play(Playables.channel(c, now: lib.nowPlaying(c)), zap: lib.channels.filter { $0.group == c.group })
    }
}

/// Zoekscherm voor een titel-link (build 120).
private struct LinkSearch: Identifiable {
    let id = UUID()
    let query: String
}

#if os(tvOS)
/// Build 145: "Servers bijwerken?" op de Apple TV: eigen venster, zodat de standaardfocus op "Later" ligt (bij een
/// systeemmelding kiest tvOS zelf). De menuknop van de afstandsbediening = Later.
private struct StartUpdatePromptTV: View {
    let onUpdate: () -> Void
    let onLater: () -> Void
    private enum Choice: Hashable { case update, later }
    @FocusState private var focus: Choice?

    var body: some View {
        ZStack {
            Color.black.opacity(0.72).ignoresSafeArea()
            VStack(spacing: 28) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 56, weight: .semibold))
                    .foregroundStyle(Theme.red)
                Text(L("Update servers?"))
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                Text(L("Your saved list is ready. Do you want to update your servers now?"))
                    .font(.system(size: 28))
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 40) {
                    Button(action: onUpdate) {
                        Text(L("Update now")).font(.system(size: 28, weight: .semibold)).frame(minWidth: 300)
                    }
                    .focused($focus, equals: .update)
                    Button(action: onLater) {
                        Text(L("Later")).font(.system(size: 28, weight: .semibold)).frame(minWidth: 300)
                    }
                    .focused($focus, equals: .later)
                }
                .focusSection()
                .padding(.top, 12)
            }
            .padding(60)
            .frame(maxWidth: 1100)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        }
        .defaultFocus($focus, .later)
        .onAppear {
            // standaardfocus op "Later" (ook als de focus net nog op Home stond)
            focus = .later
            DispatchQueue.main.async { if focus != .update { focus = .later } }
        }
        .onExitCommand(perform: onLater)
    }
}
#endif

/// Klein "Bijwerken…"-label tijdens het verversen op de achtergrond.
private struct UpdatingPill: View {
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().tint(.white).scaleEffect(0.7)
            Text(L("Updating…")).font(.system(size: tvScaled(12), weight: .semibold))
        }
        .padding(.horizontal, tvScaled(14)).padding(.vertical, tvScaled(6))
        .background(.black.opacity(0.75), in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.12)))
    }
}

private struct LoadingOverlay: View {
    let text: String
    let source: PlaylistSource?
    @State private var pulse = false
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: tvScaled(22)) {
                if let source {
                    AvatarTile(name: CloudStore.shared.activeProfile?.name ?? source.name,
                               avatar: CloudStore.shared.activeProfile?.avatar ?? source.avatar,
                               photo: CloudStore.shared.photos[CloudStore.shared.activeProfile?.id ?? source.id])
                        .frame(width: tvScaled(110))
                        .scaleEffect(pulse ? 1.05 : 0.97)
                        .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulse)
                }
                ProgressView().tint(Theme.red).scaleEffect(tvScaled(1.3))
                Text(text).font(.system(size: tvScaled(14))).foregroundStyle(Theme.secondary)
            }
        }
        .onAppear { pulse = true }
    }
}

#if !os(tvOS)
/// Build 171/179: plek van de radio-minispeler. Gewoon: onderin boven de tabbalk (iPhone/iPad; de Mac heeft de tabs
/// bovenaan). iPhone Duo met de tabbalk/toolbar verticaal aan de zijkant (iOS 27.1-SDK): onderin, met ruimte aan de
/// kant van de zijbalk.
private struct MiniPlayerPlacement179: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS) && compiler(>=6.4) && canImport(SwiftUICore, _version: 8.0.85)
        if #available(iOS 27.1, *) {
            VerticalBarAware179(content: content)
        } else {
            plain(content)
        }
        #else
        plain(content)
        #endif
    }

    private func plain(_ content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, Self.bottom)
    }

    static var bottom: CGFloat {
        #if os(iOS)
        return 58
        #else
        return 16
        #endif
    }
}

#if os(iOS) && compiler(>=6.4) && canImport(SwiftUICore, _version: 8.0.85)
@available(iOS 27.1, *)
private struct VerticalBarAware179: View {
    let content: MiniPlayerPlacement179.Content
    @Environment(\.toolbarVerticalEdge) private var edge

    var body: some View {
        if let edge {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 12)
                .padding(edge == .leading ? .leading : .trailing, 72)
        } else {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, MiniPlayerPlacement179.bottom)
        }
    }
}
#endif
#endif
