import SwiftUI

/// Detailpagina in UHF/Netflix-stijl: grote afbeelding met logo, score, afspeelknop,
/// Mijn lijst + Andere bronnen, beschrijving, afleveringen, beoordelingen, cast en aanbevelingen.
struct DetailView: View {
    let target: DetailTarget

    @EnvironmentObject var app: AppState
    @EnvironmentObject var playlists: PlaylistService
    @EnvironmentObject var store: CloudStore
    @EnvironmentObject var trakt: TraktSync
    /// Build 176: ontgrendeld
    @ObservedObject private var p176 = Profile176.shared
    /// Build 179: duim omhoog/omlaag (`profile.<id>.ratings`)
    @ObservedObject private var thumbs = Thumbs179.shared
    /// Build 179: beoordelingen van MDBList (via de server-functie `ratings`); nil = niet (meer) beschikbaar
    @State private var moreRatings: [TitleDetails.Rating]?
    /// Build 221: sleutels van deze titel in Mijn lijst onder een andere server-id (of als tmdb-sleutel, bijv. via Bingr Track)
    @State private var listKeys221: Set<String> = []
    // build 206: beoordelingen van Trakt (publiek, zonder Trakt-account); bij een fout of geen gegevens gewoon verborgen
    @State private var traktRating: TraktRatingInfo?
    @State private var traktSeasonRating: [Int: TraktRatingInfo] = [:]
    @State private var traktEpisodeRating: [String: TraktRatingInfo] = [:]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var d: TitleDetails?
    @State private var episodes: [Episode] = []
    /// Build 226/229: BingrTV voortgang en gezien uit het profiel
    @ObservedObject private var bingrLocal = BingrTVProfile.shared
    @State private var season = 1
    /// build 200: seizoenkeuze met status (tv: menu onder de knop, telefoon/iPad/Mac: onderste blad)
    @State private var seasonMenuOpen = false
    #if os(tvOS)
    @FocusState private var seasonFocus: Int?
    #endif
    @State private var seasonInfo: [String: TitleDetails.EpisodeInfo] = [:]
    @State private var loading = true
    /// build 191: gekozen tabblad (Afleveringen / Meer zoals dit / Trailers)
    @State private var tab191: DetailTabs191.Tab?
    @State private var showTrailer = false
    @State private var showSources = false
    @State private var sources: [PlaylistService.OtherHit] = []
    @State private var nested: DetailTarget?
    /// Geopende acteur/actrice uit de cast
    @State private var person: PersonRef?
    @State private var toast: String?
    /// Scrollpositie apart: alleen de kopafbeelding en de balk lezen hem (anders rekent de hele pagina per frame opnieuw)
    @State private var scroll = ScrollTracker()
    /// Aanbevelingen die in je lijst staan (één keer opgezocht, niet bij elke scrollframe)
    @State private var recMatches: [String: DetailTarget] = [:]
    @State private var ageGate = false
    @State private var afterPIN: (() -> Void)?
    @State private var pinOK = false
    @State private var collecting: CollectionTarget?
    /// Leeftijdsclassificatie uit TMDB (Kijkwijzer eerst), build 53
    @State private var ageInfo: AgeInfo?
    /// Trailer per seizoen (TMDB), seizoen → YouTube-ID; build 53
    @State private var seasonTrailers: [Int: String] = [:]
    /// De trailer die in het blad speelt
    @State private var trailerID: String?
    /// Build 59: dezelfde titel in andere talen in je bibliotheek
    @State private var languageVersions: [LanguageVersion] = []
    @State private var showLanguages = false
    /// Build 174: breedte van de pagina (telefoon: vaste knoppenrij met Meer)
    @State private var pageWidth: CGFloat = 0
    /// Build 202 (iPhone Duo): bovenste veilige gebied van de pagina; de vaste 58 pt (sluit- en trailerknop) en 50 pt
    /// (titelbalk) gelden tot dit duidelijk groter is (Duo202.overlayTop)
    @State private var safeTop: CGFloat = 0
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var hSizeClass
    #endif
    /// Build 174: Apple TV zonder YouTube-app → melding met de App Store-link
    @State private var youtubeMissing = false
    #if !os(tvOS)
    /// Build 82: trailer automatisch (zonder geluid) in de kop
    @StateObject private var heroTrailer = HeroTrailerModel()
    @AppStorage(Trailer.autoplayKey) private var autoplayTrailers = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    #endif
    #if os(tvOS)
    /// Build 85: de kop beweegt (Ken Burns) zolang de pagina echt in beeld is
    @Environment(\.scenePhase) private var scenePhase
    /// Apple TV: focus in de afleveringenrij begint bij de aflevering waar je bent
    @FocusState private var focusedEpisode: String?
    @Namespace private var episodeNS
    @State private var episodeFocusRedirected = false
    #endif

    /// Build 128: de server van deze titel (een andere server als hij daarvandaan komt), anders de open server
    private var pid: UUID? { target.sourceID ?? playlists.source?.id }
    /// Build 128: titel van een andere server die nog niet gevonden is: zoeken of de melding
    @State private var crossPrompt: CrossServer.Prompt?
    /// Build 171: de pincode van het ouderprofiel (kinderprofiel) vóór het blokkeren
    @State private var blockPIN = false
    #if os(iOS)
    /// Build 175: bevestiging bij Hele serie downloaden of downloads van de serie verwijderen
    @State private var downloadConfirm: DownloadConfirm175?
    #endif
    /// Build 171: titel geblokkeerd voor dit profiel → melding in plaats van de pagina
    private var blockedHere: Bool {
        guard let pid, !DiscoverItem.isExternal(target.id) else { return false }
        return store.isTitleBlocked(pid, target.hideKind171, target.id)
    }
    /// Build 176: vergrendelde titel en nog niet ontgrendeld op dit apparaat → sleutel (melding met pincode)
    private var lockedHere: String? {
        guard let pid, !DiscoverItem.isExternal(target.id) else { return nil }
        _ = p176.revision
        let k = store.lockedTitleKey(pid, target.hideKind171, target.id)
        return p176.asks(k) ? k : nil
    }
    private var isLockedTitle: Bool {
        guard let pid, !DiscoverItem.isExternal(target.id) else { return false }
        return store.lockedTitleKey(pid, target.hideKind171, target.id) != nil
    }
    private func toggleLock() {
        guard let pid else { return }
        let kind = target.hideKind171, id = target.id
        if isLockedTitle {
            LockGate176.shared.confirm { CloudStore.shared.setTitleLocked(pid, kind, id, false) }
        } else if p176.mainHasPIN {
            store.setTitleLocked(pid, kind, id, true)
            flash(L("Locked with PIN"))
        } else {
            LockNotice176.shared.show()
        }
    }
    private var baseTitle: String { switch target { case .movie(let m): return m.title; case .series(let s): return s.title } }
    /// Titel zonder taallabel ("Animal (IT)" → "Animal"), build 59
    private var title: String { d?.title ?? ContentLanguage.displayTitle(baseTitle) }
    /// Taal van deze versie (label in de titel/categorie, anders de originele taal uit TMDB)
    private var language: ContentLanguage? {
        switch target {
        case .movie(let m): return ContentLanguage.of(m)
        case .series(let s): return ContentLanguage.of(s)
        }
    }
    private var imdb: String? {
        switch target {
        case .movie(let m): return trakt.imdb(for: m) ?? d?.imdbID
        case .series(let s): return trakt.imdb(for: s) ?? d?.imdbID
        }
    }
    private var heroImage: URL? {
        #if os(tvOS)
        return d?.backdrop ?? d?.poster ?? basePoster
        #else
        return d?.poster ?? basePoster ?? d?.backdrop
        #endif
    }
    #if os(tvOS)
    /// Build 85: de hoofdafbeelding plus maximaal twee andere achtergronden (TMDB/server) voor de bewegende kop
    private var heroBackdrops: [URL] {
        let extra = d?.backdrop == nil ? [] : (d?.backdrops ?? [])
        return Array(orderedUnique([heroImage].compactMap { $0 } + extra).prefix(3))
    }
    /// Niet wisselen als er iets speelt of een ander scherm erover ligt
    private var heroActive: Bool {
        app.playing == nil && scenePhase == .active && nested == nil && person == nil && !showSources
            && !showLanguages && collecting == nil && !ageGate
    }
    #endif
    private var basePoster: URL? { switch target { case .movie(let m): return m.poster; case .series(let s): return s.poster } }
    private var seasons: [Int] { orderedUnique(episodes.map(\.season)).sorted() }
    private var isMovie: Bool { if case .movie = target { return true }; return false }
    private var headerHeight: CGFloat {
        #if os(tvOS)
        return 760
        #else
        return 560
        #endif
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: tvScaled(22)) {
                    header
                    VStack(alignment: .leading, spacing: tvScaled(22)) {
                        metaRow
                        actions
                        if let o = d?.overview, !o.isEmpty {
                            Text(o).font(.system(size: tvScaled(16))).foregroundStyle(.white.opacity(0.92))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: tvScaled(700), alignment: .leading)
                        } else if loading {
                            ProgressView().tint(.white).frame(maxWidth: .infinity)
                        }
                        if !(d?.genres.isEmpty ?? true) || d?.director != nil || (!compactLayout && seriesPercentText != nil) { creditsBlock }
                        // build 111: titel uit TMDB (Binnenkort op Bingr / Nieuw op Bingr): niet in je afspeellijst en
                        // de datum (build 112: bronvermelding staat in Instellingen → Over)
                        if let note = DiscoverStore.detailNote(for: target.id) {
                            Text(note).font(.system(size: tvScaled(12))).foregroundStyle(Theme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, Theme.edge)

                    tabsSection191   // build 191: Afleveringen · Meer zoals dit · Trailers
                    if !allRatings.isEmpty { ratingsSection(allRatings) }
                    if let t = traktRating { traktRatingSection206(t) }   // build 206
                    if let c = d?.cast, !c.isEmpty { castSection(c) }
                    Color.clear.frame(height: 40)
                }
                // build 174: de pagina is nooit breder dan het scherm (een te brede knoppenrij of metaregel schoof eerst
                // de hele pagina links buiten beeld)
                .containerRelativeFrame(.horizontal, alignment: .leading)
                #if !os(tvOS)
                .background(GeometryReader { g in
                    Color.clear.preference(key: DetailOffsetKey.self, value: g.frame(in: .named("detail")).minY)
                })
                #endif
            }
            .coordinateSpace(name: "detail")
            #if !os(tvOS)
            .onPreferenceChange(DetailOffsetKey.self) { y in
                let v = max(-800, min(400, y))
                if abs(v - scroll.y) >= 2 { scroll.y = v }
            }
            #endif
            .ignoresSafeArea(edges: .top)

            #if !os(tvOS)
            stickyBar
            #endif

            if let toast {
                Text(toast).font(.system(size: tvScaled(13), weight: .semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.black.opacity(0.8), in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 40)
                    .transition(.opacity)
            }
            if blockedHere { BlockedTitleNotice { dismiss() } }
            else if let k = lockedHere { LockedTitleNotice(key: k) { dismiss() } }   // build 176
        }
        .background(GeometryReader { g in
            Color.clear
                .onAppear { pageWidth = g.size.width; safeTop = g.safeAreaInsets.top }
                .onChange(of: g.size.width) { _, w in pageWidth = w }
                .onChange(of: g.safeAreaInsets.top) { _, t in safeTop = t }
        })
        // build 174: andere bronnen alvast opzoeken (telefoon: de knop Bronnen alleen als er meer dan deze ene is)
        .task(id: "\(target.id)-\(loading)-\(playlists.libraryVersion)") { await prefetchSources() }
        .alert(L("YouTube is not installed"), isPresented: $youtubeMissing) {
            Button(L("Open App Store")) { if let u = URL(string: Trailer174.youtubeAppStoreURL) { openURL(u) } }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("Trailers on Apple TV play in the YouTube app. Install it from the App Store."))
        }
        #if os(iOS)
        .alert(downloadConfirm?.title ?? "", isPresented: Binding(get: { downloadConfirm != nil },
                                                                 set: { if !$0 { downloadConfirm = nil } }),
               presenting: downloadConfirm) { c in
            switch c.kind {
            case .download:
                Button(L("Download")) {
                    DownloadActions175.run(c, playlists: playlists)
                    flash(L("%d episodes added to Downloads", c.count))
                }
            case .delete:
                Button(L("Delete"), role: .destructive) { DownloadActions175.run(c, playlists: playlists) }
            }
            Button(L("Cancel"), role: .cancel) {}
        } message: { c in
            Text(c.message)
        }
        #endif
        .sheet(isPresented: $blockPIN) {
            PINPad(title: L("Enter the PIN of the parent profile")) { pin in
                guard let main = store.mainProfileID, ParentalControl.shared.verify(pin, profile: main), let pid else { return false }
                store.setTitleBlocked(pid, target.hideKind171, target.id, true)
                return true
            }
        }
        .lockGate176()   // build 176
        .task(id: target.id) { await load() }
        .task(id: "\(target.id)-\(d?.tmdbID ?? -1)-\(imdb ?? "")") { await loadMoreRatings() }
        .task(id: "t206-\(target.id)-\(imdb ?? d?.traktSlug ?? "")") { await loadTraktRating206() }
        .task(id: target.id) { await resolveCrossServer() }
        .task(id: "l221-\(target.id)-\(d?.tmdbID ?? -1)") { refreshListKeys221() }   // build 221
        .onChange(of: store.myList) { refreshListKeys221() }
        .crossServerPrompt($crossPrompt)
        .task(id: "\(target.id)-\(playlists.libraryVersion)") { await loadLanguageVersions() }
        .task(id: d?.recommendations.map(\.id) ?? []) { await matchRecommendations() }
        #if !os(tvOS)
        .task(id: "\(target.id)-\(loading)-\(seasons.last ?? 0)") { await autoplayTrailer() }
        .onChange(of: trailerBlocked) { _, blocked in if blocked { heroTrailer.stop() } }
        .onChange(of: autoplayTrailers) { _, on in if !on { heroTrailer.stop() } }
        .onDisappear { heroTrailer.stop() }
        #endif
        .sheet(isPresented: $showSources) { sourcesSheet }
        .sheet(isPresented: $showLanguages) { languagesSheet }
        .sheet(item: $collecting) { AddToCollectionSheet(target: $0) }
        .sheet(isPresented: $ageGate, onDismiss: {
            // pas afspelen als het pincodescherm helemaal weg is (anders opent de speler niet, vooral op Apple TV)
            let run = pinOK ? afterPIN : nil
            afterPIN = nil; pinOK = false
            if let run { Task { @MainActor in try? await Task.sleep(nanoseconds: 150_000_000); run() } }
        }) {
            PINPad(title: L("This title is above the age limit of this profile. Enter PIN")) { pin in
                guard ParentalControl.shared.check(pin) else { return false }   // alleen deze titel, niet alles ontgrendelen
                pinOK = true
                return true
            }
        }
        #if !os(tvOS)
        .sheet(isPresented: $showTrailer) {
            if let t = trailerID ?? currentTrailer { TrailerSheet(youtubeID: t, title: title) }
        }
        .sheet(item: $nested) { DetailView(target: $0) }
        #else
        .fullScreenCover(item: $nested) { DetailView(target: $0) }
        #endif
        #if os(iOS)
        .sheet(item: $person) { PersonView(person: $0).presentationDragIndicator(.visible) }
        #else
        .fullScreenCover(item: $person) { PersonView(person: $0) }
        #endif
    }

    // MARK: kop

    private var header: some View {
        ZStack(alignment: .bottom) {
            #if os(tvOS)
            KenBurnsBackdrop(urls: heroBackdrops, height: headerHeight, active: heroActive, maxPixel: 1600)
            #else
            ParallaxImage(url: heroImage, height: headerHeight, scroll: scroll)
            heroTrailerLayer
            #endif
            LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.65), location: 0.75),
                                   .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom)
            #if os(tvOS)
            LinearGradient(colors: [.black.opacity(0.85), .clear], startPoint: .leading, endPoint: .center)
            #endif
            titleArt
                .padding(.horizontal, Theme.edge).padding(.bottom, tvScaled(8))
            #if !os(tvOS)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 44, height: 44).background(.ultraThinMaterial, in: Circle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.top, CGFloat(Duo202.overlayTop(base: 58, safeTop: Double(safeTop)))).padding(.trailing, 16)
            heroTrailerControls
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, CGFloat(Duo202.overlayTop(base: 58, safeTop: Double(safeTop)))).padding(.leading, 16)
            #endif
        }
        .frame(height: headerHeight)
    }

    #if !os(tvOS)
    // MARK: trailer in de kop (build 82)

    /// De trailer over de kopafbeelding; komt pas in beeld (overvloeiend) als hij echt speelt.
    @ViewBuilder private var heroTrailerLayer: some View {
        if let id = heroTrailer.videoID {
            HeroTrailerView(id: id, model: heroTrailer)
                .id(heroTrailer.token)
                .frame(height: headerHeight)
                .frame(maxWidth: .infinity)
                .clipped()
                .allowsHitTesting(false)
                .opacity(heroTrailer.isVisible ? 1 : 0)
                .animation(.easeInOut(duration: 0.8), value: heroTrailer.isVisible)
                .accessibilityHidden(true)
                .transition(.opacity.animation(.easeInOut(duration: 0.6)))
        }
    }

    /// Geluid aan/uit tijdens de trailer, daarna "Opnieuw afspelen".
    @ViewBuilder private var heroTrailerControls: some View {
        if heroTrailer.isVisible {
            heroControlButton(heroTrailer.muted ? "speaker.slash.fill" : "speaker.wave.2.fill") { heroTrailer.toggleMute() }
                .accessibilityLabel(heroTrailer.muted ? L("Sound on") : L("Sound off"))
                .transition(.opacity)
        } else if heroTrailer.phase == .finished, autoplayTrailers {
            heroControlButton("arrow.counterclockwise") { heroTrailer.replay() }
                .accessibilityLabel(L("Play trailer again"))
                .transition(.opacity)
        }
    }

    private func heroControlButton(_ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 44, height: 44).background(.ultraThinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
    }

    /// Trailer die automatisch speelt: film → die van de film; serie → die van het nieuwste seizoen,
    /// anders die van de serie.
    private func autoplayTrailerID() async -> String? {
        guard let d else { return nil }
        if isMovie { return d.trailerYouTubeID }
        if let newest = seasons.last {
            if let t = seasonTrailers[newest] { return t }
            if let tv = d.tmdbID, let t = await TMDB.seasonTrailer(tvID: tv, season: newest) {
                seasonTrailers[newest] = t
                return t
            }
        }
        return d.trailerYouTubeID
    }

    /// Mag de trailer nu (automatisch) spelen? Niet bij de instelling uit, Bewegingen beperken,
    /// de modus voor weinig data, iets wat speelt, een blad erover of de app op de achtergrond.
    private var trailerAllowed: Bool {
        autoplayTrailers && !reduceMotion && !NetworkStatus.shared.isConstrained && !trailerBlocked
            && !DataSaver176.active   // build 176
    }

    private var trailerBlocked: Bool {
        app.playing != nil || scenePhase != .active || showTrailer || showSources || showLanguages
            || nested != nil || person != nil || collecting != nil || ageGate
    }

    private func autoplayTrailer() async {
        _ = NetworkStatus.shared   // monitor alvast starten
        guard !loading, d != nil, heroTrailer.phase == .idle, trailerAllowed else { return }
        guard let id = await autoplayTrailerID() else { return }
        // even wachten zoals streamingdiensten; daarna opnieuw controleren
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        guard !Task.isCancelled, heroTrailer.phase == .idle, trailerAllowed else { return }
        heroTrailer.start(id)
    }
    #endif

    @ViewBuilder private var titleArt: some View {
        let align = alignLeadingOnTV
        if let logo = d?.logo {
            AsyncImage(url: logo) { img in img.resizable().scaledToFit() } placeholder: { titleText }
                .frame(maxWidth: tvScaled(300), maxHeight: tvScaled(110))
                .frame(maxWidth: .infinity, alignment: align)
                .shadow(color: .black.opacity(0.6), radius: 10)
        } else {
            titleText.frame(maxWidth: .infinity, alignment: align)
        }
    }

    private var titleText: some View {
        Text(title.uppercased())
            .font(.system(size: tvScaled(38), weight: .black)).kerning(1)
            .lineLimit(2).minimumScaleFactor(0.5)
            #if !os(tvOS)
            .multilineTextAlignment(.center)
            #endif
            .shadow(color: .black.opacity(0.7), radius: 10)
    }

    private var metaRow: some View {
        // build 174: afbreken in plaats van één te brede regel; "Taal: …" zakt naar een eigen regel als hij niet past
        WrapLayout174(spacing: tvScaled(14), lineSpacing: tvScaled(8), centered: alignLeadingOnTV == .center) {
            let main = d?.ratings.first { $0.source == "IMDb" } ?? d?.ratings.first
            // screenshotmodus: geen leeg "★ –" (de demo heeft bewust geen scores)
            if main != nil || !Screenshots.isActive {
                Text("★ \(main?.value ?? "–")")
                    .font(.system(size: tvScaled(15), weight: .bold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
            }
            if let y = d?.year { Text(String(y.prefix(4))) }
            if let c = certificationLabel { Text(c).font(.system(size: tvScaled(12), weight: .semibold))
                .padding(.horizontal, 5).padding(.vertical, 1).overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.secondary)) }
            if !isMovie, !seasons.isEmpty {
                Text(seasons.count == 1 ? L("1 season") : L("%d seasons", seasons.count))
            } else if let rt = d?.runtime { Text(rt) }
            if isWatchedTitle { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.green) }
            if compactLayout, let t = seriesPercentText { Text(t).foregroundStyle(Theme.secondary) }   // build 200
            // build 59: taal van deze versie ("Taal: Italiaans")
            if let lt = language?.detailText {
                Text(L("Language: %@", lt)).multilineTextAlignment(alignLeadingOnTV == .center ? .center : .leading)
            }
        }
        .font(.system(size: tvScaled(16)))
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: alignLeadingOnTV)
    }

    private var alignLeadingOnTV: Alignment {
        #if os(tvOS)
        return .leading
        #else
        return .center
        #endif
    }

    // MARK: knoppen

    @ViewBuilder private var actions: some View {
        #if os(tvOS)
        wideActions
        #else
        if compactLayout { compactActions } else { wideActions }
        #endif
    }

    /// Build 174: smal scherm (iPhone, iPad in een smal venster, smal Mac-venster): vaste rij onder Afspelen
    private var compactLayout: Bool {
        #if os(tvOS)
        return false
        #else
        if pageWidth > 0 { return Detail174.isCompact(width: Double(pageWidth)) }
        #if os(iOS)
        // build 202: size class in plaats van het toesteltype (iPhone Duo: binnenscherm = regulier)
        return Duo202.compactBeforeMeasured(regularWidth: hSizeClass.map { $0 == .regular })
        #else
        return false
        #endif
        #endif
    }

    @ViewBuilder private var wideActions: some View {
        VStack(spacing: tvScaled(12)) {
            playButton
            #if os(iOS)
            downloadPill   // build 191: ook op de iPad een brede donkergrijze knop
            #endif
            wideActionRow191   // build 191: Mijn lijst · Beoordelen · Delen, met symbool en tekst
            HStack(spacing: tvScaled(12)) {
                if !DiscoverItem.isExternal(target.id) {   // build 111: TMDB-titels niet in collecties
                    circleButton(inAnyCollection ? "rectangle.stack.fill.badge.plus" : "rectangle.stack.badge.plus") {
                        collecting = .detail(target)
                    }
                    .accessibilityLabel(L("Add to collection…"))
                }
                if let t = currentTrailer {
                    circleButton("film") { openTrailer(t) }
                        .accessibilityLabel(hasSeasonTrailer ? L("Trailer season %d", season) : L("Trailer"))
                }
                // build 171: verbergen voor dit profiel (kinderprofiel: ouderpincode)
                if let pid, !DiscoverItem.isExternal(target.id) {
                    circleButton("hand.raised") {
                        if store.needsParentPIN() { blockPIN = true }
                        else { store.setTitleBlocked(pid, target.hideKind171, target.id, true) }
                    }
                    .accessibilityLabel(L("Hide for this profile"))
                    // build 176: vergrendelen met pincode
                    circleButton(isLockedTitle ? "lock.fill" : "lock") { toggleLock() }
                        .accessibilityLabel(isLockedTitle ? L("Unlock") : L("Lock with PIN"))
                }
                if isMovie {
                    circleButton(isWatchedTitle ? "checkmark.circle.fill" : "checkmark.circle") { toggleWatchedMovie() }
                        .accessibilityLabel(isWatchedTitle ? L("Mark as unwatched") : L("Mark as watched"))   // build 97
                }
                Button { Task { await openSources() } } label: {
                    Label(L("Other sources"), systemImage: Theme.otherSourceIcon)
                        .font(.system(size: tvScaled(15), weight: .medium))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, tvScaled(10))
                        .frame(maxWidth: .infinity).frame(height: tvScaled(50))
                        .background(Color.white.opacity(0.12), in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.12)))
                }
                .plainTVButton()
            }
            // build 59: dezelfde titel in een andere taal
            if !languageVersions.isEmpty {
                Button { showLanguages = true } label: {
                    Label(L("Other language") + " · " + orderedUnique(languageVersions.map(\.label)).prefix(4).joined(separator: ", "),
                          systemImage: "globe")
                        .font(.system(size: tvScaled(15), weight: .medium))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, tvScaled(14))
                        .frame(maxWidth: .infinity).frame(height: tvScaled(46))
                        .background(Color.white.opacity(0.12), in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.12)))
                }
                .plainTVButton()
            }
        }
        .frame(maxWidth: tvScaled(700))
        .frame(maxWidth: .infinity, alignment: alignLeadingOnTV)
    }

    // MARK: build 191: actierij met symbool en tekst, en tabbladen

    /// Mijn lijst · Beoordelen · Delen (breed scherm: iPad, Mac, Apple TV). Wat niet kan, valt weg. Delen niet op tv's.
    @ViewBuilder private var wideActionRow191: some View {
        HStack(alignment: .top, spacing: tvScaled(10)) {
            if listID != nil {
                Button { toggleMyList() } label: {
                    DetailActionLabel191(title: L("My List")) {
                        PlusCheckGlyph(inList: inMyList, size: tvScaled(22)).foregroundStyle(inMyList ? Theme.red : .white)
                    }
                }
                .plainTVButton()
                .accessibilityLabel(inMyList ? L("In My List") : L("Add to My List"))
                .accessibilityAddTraits(inMyList ? .isSelected : [])
            }
            if let k = thumbKey {
                let v = thumbs.value(k)
                Menu {
                    Button { thumbs.toggle(k, 1) } label: {
                        Label(L("I like this"), systemImage: v == 1 ? "hand.thumbsup.fill" : "hand.thumbsup")
                    }
                    Button { thumbs.toggle(k, -1) } label: {
                        Label(L("Not for me"), systemImage: v == -1 ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                    }
                } label: {
                    DetailActionLabel191(title: L("Rate")) {
                        Image(systemName: v == 1 ? "hand.thumbsup.fill" : (v == -1 ? "hand.thumbsdown.fill" : "hand.thumbsup"))
                            .font(.system(size: tvScaled(21), weight: .semibold))
                            .foregroundStyle(v == 0 ? Color.white : Theme.red)
                    }
                }
                .plainTVButton()
                .accessibilityLabel(L("Rate"))
            }
            #if !os(tvOS)
            shareAction191   // geen deelknop (ook geen QR) op tv's, zie docs/ACCOUNT.md
            #endif
        }
        .frame(maxWidth: .infinity)
    }

    #if !os(tvOS)
    @ViewBuilder private var shareAction191: some View {
        if let url = shareURL {
            ShareLink(item: url, subject: Text(shareTitle), message: Text(shareText), preview: SharePreview(shareTitle)) {
                DetailActionLabel191(title: L("Share")) {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 21, weight: .semibold)).foregroundStyle(.white)
                }
            }
            .buttonStyle(.plain)
        } else {
            ShareLink(item: shareText, subject: Text(shareTitle), preview: SharePreview(shareTitle)) {
                DetailActionLabel191(title: L("Share")) {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 21, weight: .semibold)).foregroundStyle(.white)
                }
            }
            .buttonStyle(.plain)
        }
    }
    #endif

    /// Trailers van de titel: de hoofdtrailer en per seizoen een eigen trailer (zonder dubbelen).
    private var trailerEntries191: [Trailer191Entry] {
        var out: [Trailer191Entry] = []
        if let t = d?.trailerYouTubeID { out.append(Trailer191Entry(id: t, label: L("Trailer"))) }
        if !isMovie {
            for n in seasons {
                if let t = seasonTrailers[n], !out.contains(where: { $0.id == t }) {
                    out.append(Trailer191Entry(id: t, label: L("Trailer season %d", n)))
                }
            }
        }
        return out
    }

    private var tabs191: [DetailTabs191.Tab] {
        DetailTabs191.tabs(isSeries: !isMovie, hasEpisodes: !episodes.isEmpty,
                           hasSimilar: !(visibleRecommendations ?? []).isEmpty, hasTrailers: !trailerEntries191.isEmpty)
    }

    private func tabTitle191(_ t: DetailTabs191.Tab) -> String {
        switch t {
        case .episodes: return L("Episodes")
        case .similar: return L("More like this")
        case .trailers: return L("Trailers")
        }
    }

    /// Tabbladen onder de knoppen: alleen die met inhoud voor dit soort titel.
    @ViewBuilder private var tabsSection191: some View {
        let tabs = tabs191
        if !tabs.isEmpty {
            let current = DetailTabs191.selected(tab191, in: tabs)
            VStack(alignment: .leading, spacing: tvScaled(16)) {
                HStack(spacing: tvScaled(8)) {
                    ForEach(tabs, id: \.rawValue) { t in
                        Button { tab191 = t } label: { Text(tabTitle191(t)) }
                            .buttonStyle(DetailTabStyle191(active: current == t))
                            .accessibilityAddTraits(current == t ? .isSelected : [])
                    }
                }
                .padding(.horizontal, Theme.edge)
                #if os(tvOS)
                .focusSection()
                #endif
                if current == .episodes, case .series(let s) = target {
                    episodesSection(s)
                } else if current == .similar, let rec = visibleRecommendations, !rec.isEmpty {
                    recommendationsSection(rec)
                } else if current == .trailers {
                    trailersSection191
                }
            }
        }
    }

    private var trailersSection191: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: tvScaled(14)) {
                ForEach(trailerEntries191) { e in
                    Button { openTrailer(e.id) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            RemoteImage(url: URL(string: "https://img.youtube.com/vi/\(e.id)/hqdefault.jpg"), placeholder: e.label)
                                .frame(width: tvScaled(280), height: tvScaled(158)).clipped()
                                .clipShape(RoundedRectangle(cornerRadius: tvScaled(12)))
                                .overlay(Image(systemName: "play.circle.fill").font(.system(size: tvScaled(34)))
                                    .foregroundStyle(.white.opacity(0.9)))
                            Text(e.label).font(.system(size: tvScaled(14))).lineLimit(1)
                                .frame(width: tvScaled(280), alignment: .leading)
                        }
                    }
                    .cardButton()
                    .accessibilityLabel(e.label)
                }
            }
            .padding(.horizontal, Theme.edge)
            #if os(tvOS)
            .padding(.vertical, 30)
            #endif
        }
        #if os(tvOS)
        .scrollClipDisabled()
        #endif
    }

    #if os(iOS)
    /// Build 175: downloaden in Meer (submenu) of als ronde knop in de brede rij (iPad, alleen series)
    @ViewBuilder private func seriesOrMovieDownloadMenu(asCircle: Bool) -> some View {
        switch target {
        case .movie(let m):
            MovieDownloadMenu175(item: Playables.movie(m, imdb: imdb), poster: m.poster)
        case .series(let s):
            SeriesDownloadMenu175(series: s, episodes: episodes, season: season, nextUp: nextEpisode, imdb: imdb,
                                  asCircle: asCircle, circleSize: tvScaled(50),
                                  onConfirm: { downloadConfirm = $0 }, onMessage: { flash($0) })
        }
    }
    #endif

    #if !os(tvOS)
    // MARK: build 174: knoppen op de telefoon (Mijn lijst · Trailer · Bronnen · Gezien · Meer)

    private var compactActionList: [Detail174.Action] {
        Detail174.compactActions(hasListID: listID != nil, hasTrailer: currentTrailer != nil,
                                 otherSources: sources.count, languageVersions: languageVersions.count, isMovie: isMovie)
    }

    private var compactActions: some View {
        VStack(spacing: 16) {
            playButton
            #if os(iOS)
            downloadPill   // build 190
            #endif
            HStack(alignment: .top, spacing: 0) {
                ForEach(compactActionList, id: \.self) { a in
                    compactAction(a).frame(maxWidth: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    #if os(iOS)
    /// Build 190: Downloaden als donkergrijze pil onder Afspelen (alleen als de titel te downloaden is)
    @ViewBuilder private var downloadPill: some View {
        switch target {
        case .movie(let m):
            let it = Playables.movie(m, imdb: imdb)
            if DownloadManager.canDownload(it) {
                Menu { MovieDownloadMenu175(item: it, poster: m.poster) } label: {
                    DownloadPillLabel(title: L("Download"), icon: "arrow.down.to.line")
                }
                .accessibilityLabel(L("Download"))
            }
        case .series(let s):
            if !episodes.isEmpty {
                SeriesDownloadMenu175(series: s, episodes: episodes, season: season, nextUp: nextEpisode, imdb: imdb,
                                      pill: true, onConfirm: { downloadConfirm = $0 }, onMessage: { flash($0) })
            }
        }
    }
    #endif

    @ViewBuilder private func compactAction(_ a: Detail174.Action) -> some View {
        switch a {
        case .myList:
            Button { toggleMyList() } label: {
                DetailActionLabel174(title: L("My List")) {
                    PlusCheckGlyph(inList: inMyList, size: 22).foregroundStyle(inMyList ? Theme.red : .white)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(inMyList ? L("In My List") : L("Add to My List"))
            .accessibilityAddTraits(inMyList ? .isSelected : [])
        case .trailer:
            Button { if let t = currentTrailer { openTrailer(t) } } label: {
                DetailActionLabel174(title: L("Trailer")) { DetailActionIcon174(name: "film") }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(hasSeasonTrailer ? L("Trailer season %d", season) : L("Trailer"))
        case .sources:
            let label = DetailActionLabel174(title: L("Sources")) { DetailActionIcon174(name: Theme.otherSourceIcon) }
            switch Detail174.sourcesTarget(otherSources: sources.count, languageVersions: languageVersions.count) {
            case .choose:
                Menu {
                    Button { showSources = true } label: { Label(L("Other sources"), systemImage: Theme.otherSourceIcon) }
                    Button { showLanguages = true } label: {
                        Label(L("Other language") + " · " + orderedUnique(languageVersions.map(\.label)).prefix(4).joined(separator: ", "),
                              systemImage: "globe")
                    }
                } label: { label }
                .buttonStyle(.plain)
            case .languages:
                Button { showLanguages = true } label: { label }.buttonStyle(.plain)
            default:
                Button { showSources = true } label: { label }.buttonStyle(.plain)
            }
        case .watched:
            Button { toggleWatchedMovie() } label: {
                DetailActionLabel174(title: L("Watched")) {
                    DetailActionIcon174(name: isWatchedTitle ? "checkmark.circle.fill" : "checkmark.circle",
                                        tint: isWatchedTitle ? Theme.green : .white)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isWatchedTitle ? L("Mark as unwatched") : L("Mark as watched"))
        case .more:
            moreMenu
        }
    }

    /// Meer: de rest van de vroegere rij (collectie, downloaden, delen, link kopiëren, verbergen voor dit profiel)
    private var moreMenu: some View {
        Menu {
            if !DiscoverItem.isExternal(target.id) {
                Button { collecting = .detail(target) } label: {
                    Label(L("Add to collection…"),
                          systemImage: inAnyCollection ? "rectangle.stack.fill.badge.plus" : "rectangle.stack.badge.plus")
                }
            }
            #if os(iOS)
            // build 175: downloaden staat er altijd (serie: submenu; film: uitgegrijsd met de reden als het niet kan)
            seriesOrMovieDownloadMenu(asCircle: false)
            #endif
            if let url = shareURL {
                ShareLink(item: url, subject: Text(shareTitle), message: Text(shareText), preview: SharePreview(shareTitle)) {
                    Label(L("Share"), systemImage: "square.and.arrow.up")
                }
            } else {
                ShareLink(item: shareText, subject: Text(shareTitle), preview: SharePreview(shareTitle)) {
                    Label(L("Share"), systemImage: "square.and.arrow.up")
                }
            }
            // build 179: duim omhoog/omlaag
            if let k = thumbKey {
                let v = thumbs.value(k)
                Button { thumbs.toggle(k, 1) } label: {
                    Label(L("I like this"), systemImage: v == 1 ? "hand.thumbsup.fill" : "hand.thumbsup")
                }
                Button { thumbs.toggle(k, -1) } label: {
                    Label(L("Not for me"), systemImage: v == -1 ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                }
            }
            Button {
                UIPasteboard.general.string = shareURL?.absoluteString ?? shareText
                flash(L("Link copied"))
            } label: { Label(L("Copy link"), systemImage: "doc.on.doc") }
            if let pid, !DiscoverItem.isExternal(target.id) {
                Button(role: .destructive) {
                    if store.needsParentPIN() { blockPIN = true }
                    else { store.setTitleBlocked(pid, target.hideKind171, target.id, true) }
                } label: { Label(L("Hide for this profile"), systemImage: "hand.raised") }
                // build 176
                Button { toggleLock() } label: {
                    Label(isLockedTitle ? L("Unlock") : L("Lock with PIN"), systemImage: isLockedTitle ? "lock.open" : "lock")
                }
            }
        } label: {
            DetailActionLabel174(title: L("More")) { DetailActionIcon174(name: "ellipsis") }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("More"))
    }
    #endif

    /// Build 174: andere bronnen alvast opzoeken (na het laden), zodat de telefoon weet of Bronnen erbij hoort
    private func prefetchSources() async {
        guard !loading, compactLayout, !Task.isCancelled else { return }
        let year = d?.year.flatMap { Int($0.prefix(4)) }
        let found = await playlists.otherSources(title: title, year: year, isShow: target.isSeries, excluding: target.id)
        guard !Task.isCancelled else { return }
        sources = found
    }

    private var playButton: some View {
        Button { play() } label: {
            Label(playTitle, systemImage: "play.fill")
                .font(.system(size: tvScaled(16), weight: .semibold))
                .frame(maxWidth: .infinity).frame(height: tvScaled(52))
                .contentShape(Capsule())
                .overlay(alignment: .bottom) {
                    // voortgang: wit op de accentkleur (build 58; bij goud donker)
                    if let p = resumeFraction, p > 0.02 {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Theme.onAccent.opacity(0.3))
                                Capsule().fill(Theme.onAccent).frame(width: g.size.width * p)
                            }
                        }.frame(height: 3).padding(.horizontal, 24).padding(.bottom, 6)
                    }
                }
        }
        // afspeelknop in de accentkleur van het profiel, met eigen tvOS-focus (build 58)
        .buttonStyle(PlayButtonStyle())
        .disabled(isMovie ? false : episodes.isEmpty && !loading)
    }

    // MARK: delen

    /// Titel zonder IPTV-rommel ("NL | Reacher (2022) 4K" → "Reacher").
    private var shareTitle: String {
        if let t = d?.title { return t }
        return TitleCleaner.parse(baseTitle).title
    }
    private var shareYear: String? {
        if let y = d?.year { return y }
        switch target { case .movie(let m): return m.year.map(String.init); case .series(let s): return s.year.map(String.init) }
    }
    /// Build 132: de eigen Bingr-link (`https://bingr.online/titel/?type=&id=&q=&y=`, zie TitleLink): de pagina geeft een
    /// rijke preview (cover + meta) en opent de app op deze detailpagina. Zonder TMDB-id: type + titel + jaar (de app
    /// zoekt dan op titel). Een serie deelt altijd de serie (ook vanaf een aflevering).
    private var shareTMDBID: Int? {
        if let t = d?.tmdbID { return t }
        switch target {
        case .movie(let m): return m.tmdbID ?? ContentLanguage.Facts.shared.tmdbID(m.id)
        case .series(let s): return s.tmdbID ?? ContentLanguage.Facts.shared.tmdbID(s.id)
        }
    }
    private var shareURL: URL? {
        if let u = bingrTVUUID { return Build226.shareURL(uuid: u) }   // build 227: BingrTV-serie
        return TitleLink.shareURL(kind: isMovie ? .movie : .tv, tmdbID: shareTMDBID, title: shareTitle,
                           year: shareYear.flatMap { Int($0.prefix(4)) })
    }
    private var shareText: String {
        let name = shareYear.map { "\(shareTitle) (\($0))" } ?? shareTitle
        return L(isMovie ? "Movie tip: %@" : "Series tip: %@", name)
    }
    /// Poster als preview-afbeelding, alleen als hij al geladen is (geheugencache); anders alleen de titel.
    private var sharePoster: Image? {
        for u in [d?.poster, basePoster].compactMap({ $0 }) {
            if let cg = ImagePipeline.shared.cachedAny(u) { return Image(decorative: cg, scale: 1) }
        }
        return nil
    }

    #if !os(tvOS)
    private var shareButton: some View {
        Group {
            if let url = shareURL {
                if let img = sharePoster {
                    ShareLink(item: url, subject: Text(shareTitle), message: Text(shareText),
                              preview: SharePreview(shareTitle, image: img)) { shareIcon }
                } else {
                    ShareLink(item: url, subject: Text(shareTitle), message: Text(shareText),
                              preview: SharePreview(shareTitle)) { shareIcon }
                }
            } else {
                ShareLink(item: shareText, subject: Text(shareTitle), preview: SharePreview(shareTitle)) { shareIcon }
            }
        }
        .contextMenu {
            Button {
                UIPasteboard.general.string = shareURL?.absoluteString ?? shareText
                flash(L("Link copied"))
            } label: { Label(L("Copy link"), systemImage: "doc.on.doc") }
        }
        .accessibilityLabel(L("Share"))
    }

    private var shareIcon: some View {
        Image(systemName: "square.and.arrow.up").font(.system(size: tvScaled(19), weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: tvScaled(50), height: tvScaled(50))
            .background(Color.white.opacity(0.12), in: Circle())
            .overlay(Circle().stroke(.white.opacity(0.12)))
    }
    #endif

    /// Mijn lijst: plus als de titel er niet in staat, vinkje (accentkleur) als hij er wel in staat, met een korte
    /// animatie van plus naar vinkje (en terug) en een lichte tik op iPhone/iPad. Was tot nu toe een hartje.
    private var myListButton: some View {
        Button { toggleMyList() } label: {
            PlusCheckGlyph(inList: inMyList, size: tvScaled(19))
                .foregroundStyle(inMyList ? Theme.red : .white)
                .frame(width: tvScaled(50), height: tvScaled(50))
                .background(Color.white.opacity(0.12), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.12)))
                .contentShape(Circle())
        }
        .plainTVButton()
        .accessibilityLabel(inMyList ? L("In My List") : L("Add to My List"))
        .accessibilityAddTraits(inMyList ? .isSelected : [])
    }

    private func circleButton(_ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: tvScaled(19), weight: .semibold))
                .contentTransition(.symbolEffect(.replace))   // build 176: kleine animatie (gezien, slot)
                .foregroundStyle(.white)
                .frame(width: tvScaled(50), height: tvScaled(50))
                .background(Color.white.opacity(0.12), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.12)))
        }
        .plainTVButton()
    }

    private var playTitle: String {
        switch target {
        case .movie: return (resumeFraction ?? 0) > 0.02 ? L("Resume") : L("Play")
        case .series:
            guard let n = nextEpisode else { return L("Play") }
            // build 200: op de telefoon de korte vorm ("Afspelen S2:E5")
            if compactLayout { return L("Play S%d:E%d", n.season, n.number) }
            return L("Play Season %d: Episode %d", n.season, n.number)
        }
    }

    private var resumeFraction: Double? {
        switch target {
        case .movie(let m): return Playables.resume(m.id, imdb: imdb)
        case .series: return nextEpisode.flatMap { epFraction($0) }
        }
    }

    // MARK: blokken

    private var creditsBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let g = d?.genres, !g.isEmpty { creditLine(L("Genres"), g.joined(separator: ", ")) }
            if let dir = d?.director { creditLine(L("Director"), dir) }
            // build 200: het serie-percentage alleen als kleine grijze regel (op de telefoon staat het onder de titel)
            if !compactLayout, let t = seriesPercentText {
                Text(t).font(.system(size: tvScaled(13))).foregroundStyle(Theme.secondary)
            }
        }
    }

    /// "83% van de serie bekeken" (nil zonder voortgang of voor een film)
    private var seriesPercentText: String? {
        guard !isMovie, let f = watchedFraction(episodes), f > 0 else { return nil }
        return L("%d%% of the series watched", percent(f))
    }

    private func creditLine(_ k: String, _ v: String) -> some View {
        (Text("\(k): ").foregroundStyle(Theme.secondary) + Text(v).foregroundStyle(.white.opacity(0.85)))
            .font(.system(size: tvScaled(13))).lineLimit(2)
    }

    private func sectionTitle(_ t: String) -> some View {
        Text(t.uppercased()).font(.system(size: tvScaled(14), weight: .semibold)).kerning(0.5)
            .foregroundStyle(Theme.secondary).padding(.horizontal, Theme.edge)
    }

    @ViewBuilder private func episodesSection(_ s: Series) -> some View {
        VStack(alignment: .leading, spacing: tvScaled(14)) {
            sectionTitle(L("Episodes"))
            // build 200: één voortgang (dit seizoen) naast de knoppen; het serie-percentage staat bij Genres/onder de titel
            seasonHeader200
                .padding(.horizontal, Theme.edge)
                .zIndex(1)
            if let r = traktSeasonRating[season], r.score > 0 {
                traktLine206(r).padding(.horizontal, Theme.edge)   // build 206
            }

            if loading && episodes.isEmpty { ProgressView().tint(.white).frame(maxWidth: .infinity) }
            let list = episodes.filter { $0.season == season }
            let current = currentEpisodeID(in: list)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: tvScaled(14)) {
                        ForEach(list) { e in
                            episodeCard(e, s).id(e.id)
                            #if os(tvOS)
                                .focused($focusedEpisode, equals: e.id)
                                .prefersDefaultFocus(e.id == current, in: episodeNS)
                            #endif
                        }
                    }
                    .padding(.horizontal, Theme.edge)
                    #if os(tvOS)
                    .padding(.vertical, 30)
                    .focusScope(episodeNS)
                    #endif
                }
                #if os(tvOS)
                .scrollClipDisabled()
                #endif
                // meteen naar de aflevering waar je bent (volgende onbekeken of half gekeken), ook als de lijst later binnenkomt
                .task(id: "\(season)-\(list.count)-\(current ?? "")") {
                    guard let current else { return }
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    #if os(tvOS)
                    proxy.scrollTo(current, anchor: .leading)
                    #else
                    proxy.scrollTo(current, anchor: .center)
                    #endif
                }
            }
            #if os(tvOS)
            .disabled(seasonMenuOpen)
            .opacity(seasonMenuOpen ? 0.35 : 1)
            .onChange(of: focusedEpisode) { old, new in
                // eerste keer de rij in: naar de huidige aflevering, niet de dichtstbijzijnde kaart
                guard !episodeFocusRedirected, old == nil, let new else { return }
                episodeFocusRedirected = true
                if let current, current != new { focusedEpisode = current }
            }
            .onChange(of: season) { _, _ in episodeFocusRedirected = false }
            #endif
        }
        .task(id: "t206-\(season)-\(imdb ?? d?.traktSlug ?? "")-\(episodes.count)") { await loadTraktSeason206(season) }
        .task(id: "\(season)-\(d?.tmdbID ?? -1)-\(d != nil)") {
            guard let d else { return }
            let n = season
            // trailer van dit seizoen (TMDB), tegelijk met de afleveringsinfo; geen eigen trailer → die van de serie
            let tvID = seasonTrailers[n] == nil ? (d.tmdbID ?? -1) : -1
            async let trailer = TMDB.seasonTrailer(tvID: tvID, season: n)
            let info = await DetailsService.shared.seasonInfo(d, season: n)
            if !info.isEmpty { seasonInfo.merge(info) { _, new in new } }
            if let t = await trailer { seasonTrailers[n] = t }
        }
    }

    // MARK: build 200: seizoenknop, status per seizoen en één voortgang

    private func seasonCounts(_ n: Int) -> (watched: Int, total: Int) {
        let list = episodes.filter { $0.season == n }
        return (list.filter { Playables.isWatched($0, imdb: imdb, series: seriesTarget) }.count, list.count)
    }

    /// "4 van 6 bekeken" (met " · seizoen 2" erachter als er meer seizoenen zijn)
    private func summaryText(withSeason: Bool) -> String {
        let c = seasonCounts(season)
        return withSeason ? L("%d of %d watched · season %d", c.watched, c.total, season) : L("%d of %d watched", c.watched, c.total)
    }

    private func thinBar(_ f: Double) -> some View {
        Capsule().fill(Color.white.opacity(0.18)).frame(height: tvScaled(4))
            .overlay(alignment: .leading) {
                GeometryReader { g in Capsule().fill(Theme.red).frame(width: g.size.width * min(max(f, 0), 1)) }
            }
    }

    @ViewBuilder private var seasonHeader200: some View {
        let c = seasonCounts(season)
        let showSummary = c.total > 0
        if compactLayout {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    seasonButton200
                    Spacer(minLength: 8)
                    if showSummary {
                        Text(summaryText(withSeason: false)).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    markSeasonButton
                }
                if showSummary { thinBar(Build200.seasonFraction(watched: c.watched, total: c.total)) }
            }
        } else {
            HStack(spacing: 12) {
                seasonButton200
                if hasSeasonTrailer, let t = seasonTrailers[season] {
                    Button { openTrailer(t) } label: {
                        Label(L("Trailer season %d", season), systemImage: "play.rectangle")
                            .font(.system(size: tvScaled(14), weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .buttonStyle(PillStyle200())
                }
                Spacer(minLength: 12)
                if showSummary {
                    VStack(alignment: .trailing, spacing: 6) {
                        Text(summaryText(withSeason: seasons.count > 1))
                            .font(.system(size: tvScaled(14), weight: .semibold)).foregroundStyle(.white)
                            .lineLimit(1).minimumScaleFactor(0.8)
                        thinBar(Build200.seasonFraction(watched: c.watched, total: c.total))
                            .frame(width: tvScaled(300))
                    }
                    .accessibilityElement(children: .combine)
                }
                markSeasonButton
            }
            #if os(tvOS)
            .overlay(alignment: .topLeading) {
                if seasonMenuOpen { seasonDropdownTV.offset(y: tvScaled(64)) }
            }
            #endif
        }
    }

    /// Seizoenknop: op tvOS een witte gevulde pil bij focus (geen rode rand); elders opent hij het onderste blad
    @ViewBuilder private var seasonButton200: some View {
        if !seasons.isEmpty {
            let button = Button {
                guard seasons.count > 1 else { return }
                seasonMenuOpen.toggle()
                #if os(tvOS)
                if seasonMenuOpen { seasonFocus = season }
                #endif
            } label: {
                HStack(spacing: 6) {
                    Text(L("Season %d", season)).font(.system(size: tvScaled(16), weight: .semibold))
                    if seasons.count > 1 { Image(systemName: "chevron.down").font(.system(size: tvScaled(11), weight: .bold)) }
                }
            }
            .buttonStyle(PillStyle200())
            .accessibilityLabel(L("Choose season"))
            .accessibilityValue(L("Season %d", season))
            #if os(tvOS)
            button
            #else
            button.sheet(isPresented: $seasonMenuOpen) { seasonSheet200 }
            #endif
        }
    }

    /// Hele seizoen als bekeken markeren (zoals eerst)
    @ViewBuilder private var markSeasonButton: some View {
        let list = episodes.filter { $0.season == season }
        if !list.isEmpty {
            let all = list.allSatisfy { Playables.isWatched($0, imdb: imdb, series: seriesTarget) }
            Button {
                // build 154: ook de inhoudssleutels (gezien op alle servers) en daarna "serie gezien"
                // build 229: BingrTV: gezien in het profiel (geen inhoudssleutels, geen Trakt)
                if bingrTVUUID != nil {
                    for e in list { if let v = Build228.videoUUID(fromEpisodeID: e.id) { bingrLocal.setWatched(v, !all) } }
                    return
                }
                for e in list { Watched154.setEpisode(e, series: seriesTarget, imdb: imdb, !all, updateSeries: false) }
                if let s = seriesTarget {
                    Watched154.updateSeriesFlag(s, imdb: imdb, episodes: episodes)
                    if trakt.isLoggedIn, let first = list.first {
                        let show = Playables.episode(first, of: s, imdb: imdb)
                        Task { await trakt.setWatched(show: show, imdb: imdb, episodes: list, !all) }
                    }
                }
            } label: {
                Image(systemName: all ? "checkmark.circle.fill" : "checkmark.circle")
                    .font(.system(size: tvScaled(22))).foregroundStyle(all ? Theme.red : Theme.secondary)
            }
            .plainTVButton()
            .accessibilityLabel(all ? L("Mark as unwatched") : L("Mark as watched"))
        }
    }

    /// Rij van de seizoenkeuze: seizoen links, rechts de status
    private func seasonRow200(_ n: Int) -> some View {
        let c = seasonCounts(n)
        let status = Build200.seasonStatus(watched: c.watched, total: c.total)
        return HStack(spacing: 10) {
            Text(L("Season %d", n)).font(.system(size: tvScaled(17), weight: .bold))
            Spacer(minLength: 16)
            switch status {
            case .complete:
                Text(L("All watched")).font(.system(size: tvScaled(14), weight: .medium)).opacity(0.75)
                Image(systemName: "checkmark").font(.system(size: tvScaled(14), weight: .bold))
            case .partial(let w, let t):
                Text(L("%d of %d watched", w, t)).font(.system(size: tvScaled(14), weight: .medium)).opacity(0.75)
            case .notStarted:
                Text(L("Not watched yet")).font(.system(size: tvScaled(14), weight: .medium)).opacity(0.75)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(n == season ? .isSelected : [])
    }

    #if os(tvOS)
    /// Apple TV: menu onder de knop; de focus is een witte gevulde pil
    private var seasonDropdownTV: some View {
        VStack(spacing: 4) {
            ForEach(seasons, id: \.self) { n in
                Button { season = n; seasonMenuOpen = false } label: { seasonRow200(n) }
                    .buttonStyle(RowPillStyle200())
                    .focused($seasonFocus, equals: n)
            }
        }
        .padding(14)
        .frame(width: tvScaled(420))
        .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.08)))
        .focusSection()
        .onExitCommand { seasonMenuOpen = false }
    }
    #else
    /// Telefoon, iPad en Mac: onderste blad met een rij per seizoen
    private var seasonSheet200: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(seasons, id: \.self) { n in
                    Button { season = n; seasonMenuOpen = false } label: {
                        seasonRow200(n).padding(.vertical, 16)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    if n != seasons.last { Divider().overlay(Color.white.opacity(0.12)) }
                }
            }
            .padding(.horizontal, 20).padding(.top, 8)
        }
        .background(Color(white: 0.1).ignoresSafeArea())
        .presentationDetents([.height(CGFloat(min(seasons.count, 6)) * 60 + 70), .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }
    #endif

    // MARK: kijkvoortgang (build 53)

    /// Gezien = 1, half gekeken = de voortgang, anders 0.
    private func episodeFraction(_ e: Episode) -> Double {
        if Playables.isWatched(e, imdb: imdb, series: seriesTarget) { return 1 }
        return min(max(epFraction(e) ?? 0, 0), 1)
    }

    /// Build 228/229: voortgang van een aflevering; BingrTV-afleveringen per video uit het profiel.
    private func epFraction(_ e: Episode) -> Double? {
        if let v = Build228.videoUUID(fromEpisodeID: e.id) { return bingrLocal.resume(item: v)?.fraction }
        return store.progress[e.id]?.fraction
    }

    /// Deel van deze afleveringen dat je gezien hebt (nil als er geen afleveringen bekend zijn).
    private func watchedFraction(_ list: [Episode]) -> Double? {
        guard !list.isEmpty else { return nil }
        return list.reduce(0) { $0 + episodeFraction($1) } / Double(list.count)
    }

    /// Percentage zonder "0%" bij een begin of "100%" als er nog iets open staat.
    private func percent(_ f: Double) -> Int {
        let p = Int((f * 100).rounded())
        if f > 0 && p == 0 { return 1 }
        if f < 1 && p == 100 { return 99 }
        return p
    }

    /// De aflevering waar je bent in deze lijst: de half gekeken of volgende onbekeken.
    private func currentEpisodeID(in list: [Episode]) -> String? {
        guard let n = nextEpisode, list.contains(where: { $0.id == n.id }) else { return nil }
        return n.id
    }

    // MARK: trailer per seizoen (build 53)

    /// Seizoen met een eigen trailer (bij meer dan één seizoen)?
    private var hasSeasonTrailer: Bool { !isMovie && seasons.count > 1 && seasonTrailers[season] != nil }

    /// Trailer van het gekozen seizoen, anders die van de serie/film.
    private var currentTrailer: String? {
        if !isMovie, let t = seasonTrailers[season] { return t }
        return d?.trailerYouTubeID
    }

    /// Kijkwijzer als die er is, anders de classificatie van IMDb/Trakt of TMDB.
    private var certificationLabel: String? {
        if let a = ageInfo, a.country == "NL", let l = a.label { return l }
        return d?.certification ?? ageInfo?.label
    }

    private func info(_ e: Episode) -> TitleDetails.EpisodeInfo? {
        seasonInfo["\(e.season)-\(e.number)"] ?? d?.episodeInfo["\(e.season)-\(e.number)"]
    }

    private func episodeCard(_ e: Episode, _ s: Series) -> some View {
        let i = info(e)
        let watched = Playables.isWatched(e, imdb: imdb, series: seriesTarget)
        let progress = epFraction(e)
        let w = tvScaled(290)
        return Button { ageChecked { app.play(Playables.episode(e, of: s, imdb: imdb)) } } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottom) {
                    RemoteImage(url: i?.still ?? e.still ?? d?.backdrop ?? s.poster, placeholder: "")
                        .frame(width: w, height: w * 9 / 16).clipped()
                    if let progress, progress > 0 {
                        Capsule().fill(Color.white.opacity(0.3)).frame(height: 5)
                            .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: (w - 32) * progress, height: 5) }
                            .padding(.horizontal, 16).padding(.bottom, 12)
                    }
                    if watched {
                        WatchedBadge().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(8)
                    }
                }
                .frame(width: w, height: w * 9 / 16)
                .clipShape(RoundedRectangle(cornerRadius: tvScaled(12)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(Build228.videoUUID(fromEpisodeID: e.id) != nil ? BingrTVStore.episodeLabel(season: e.season, episode: e.number) : String(format: "S%02dE%02d", e.season, e.number)).font(.system(size: tvScaled(13))).foregroundStyle(Theme.secondary)
                    Text(i?.title.flatMap { $0.isEmpty ? nil : $0 } ?? Playables.cleanEpisodeTitle(e))
                        .font(.system(size: tvScaled(16), weight: .semibold)).lineLimit(1)
                    if let o = i?.overview ?? e.plot, !o.isEmpty {
                        Text(o).font(.system(size: tvScaled(13))).foregroundStyle(Theme.secondary).lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                    HStack(spacing: 8) {
                        if let a = i?.airDate { Text(a.formatted(date: .long, time: .omitted)) }
                        if let rt = i?.runtime ?? e.durationSeconds.map({ $0 / 60 }), rt > 0 { Text(L("%d min", rt)) }
                        if let r = traktEpisodeRating["\(e.season)-\(e.number)"], r.score > 0 {
                            Text("Trakt \(TraktRatings206.scoreText(r.score))")   // build 206
                        }
                    }
                    .font(.system(size: tvScaled(12))).foregroundStyle(.white.opacity(0.8))
                }
                .padding(.horizontal, 4)
            }
            .frame(width: w, alignment: .leading)
            .padding(.bottom, 8)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: tvScaled(14)))
        }
        .plainTVButton()
        #if os(iOS)
        .overlay(alignment: .topLeading) {
            // offline kijken (build 52)
            let item = Playables.episode(e, of: s, imdb: imdb)
            if DownloadManager.canDownload(item) {
                DownloadButton(item: item, seriesTitle: s.title, poster: s.poster, compact: true).padding(8)
            }
        }
        #endif
        .contextMenu {
            Button {
                if let v = Build228.videoUUID(fromEpisodeID: e.id) { bingrLocal.setWatched(v, !watched); return }   // build 229: BingrTV
                Watched154.setEpisode(e, series: s, imdb: imdb, !watched)   // build 154: ook de inhoudssleutels
                Task { await trakt.setWatched(Playables.episode(e, of: s, imdb: imdb), !watched) }
            } label: { Label(watched ? L("Mark as unwatched") : L("Mark as watched"), systemImage: watched ? "eye.slash" : "checkmark.circle") }
        }
    }

    // MARK: build 179: beoordelingen (MDBList) en duimen

    /// Sleutel van de duim: TMDB-id, anders server + id (docs/ACCOUNT.md → "Build 179", punt 11)
    private var thumbKey: String? {
        if let t = d?.tmdbID, t > 0 { return Build179.thumbKey(tmdb: t, isShow: target.isSeries, server: "", id: "") }
        guard !DiscoverItem.isExternal(target.id), let pid else { return nil }
        return Build179.thumbKey(tmdb: nil, isShow: target.isSeries, server: SourceSync.shared.serverID(for: pid), id: target.id)
    }

    /// Eén rij: wat MDBList heeft (IMDb, RT, publiek, MC, Letterboxd, Trakt, TMDB), daarna wat er al was en ontbreekt.
    private var allRatings: [TitleDetails.Rating] {
        let base = d?.ratings ?? []
        guard let more = moreRatings, !more.isEmpty else { return base }
        let have = Set(more.map(\.source))
        return more + base.filter { !have.contains($0.source) }
    }

    private func loadMoreRatings() async {
        guard let d else { return }
        // build 179: cast van deze titel bewaren voor "Voor jou"
        if let k = thumbKey, !d.cast.isEmpty { Taste179.shared.note(key: k, cast: d.cast.map(\.name)) }
        let tmdb = d.tmdbID
        guard (tmdb ?? 0) > 0 || imdb != nil else { return }
        guard let r = await Ratings179.shared.ratings(tmdb: tmdb, isShow: target.isSeries, imdb: imdb), !Task.isCancelled else { return }
        moreRatings = r.compactMap { x in
            Build179.ratingText(x.source, x.value).map {
                TitleDetails.Rating(source: Build179.ratingName(x.source, audience: L("Audience")), value: $0)
            }
        }
    }

    // MARK: build 206: beoordelingen van Trakt

    private var traktID206: String? { imdb ?? d?.traktSlug }

    private func loadTraktRating206() async {
        guard let id = traktID206 else { return }
        let r = await TraktRatingsService.shared.ratings(kind: isMovie ? .movie : .show, id: id)
        guard !Task.isCancelled else { return }
        traktRating = r
    }

    private func loadTraktSeason206(_ n: Int) async {
        guard !isMovie, let id = traktID206 else { return }
        if let r = await TraktRatingsService.shared.ratings(kind: .season(n), id: id), !Task.isCancelled { traktSeasonRating[n] = r }
        // per aflevering één aanvraag (uit de cache na de eerste keer); hooguit 40 per seizoen
        for e in episodes.filter({ $0.season == n }).prefix(40) {
            guard !Task.isCancelled else { return }
            if let r = await TraktRatingsService.shared.ratings(kind: .episode(n, e.number), id: id), !Task.isCancelled {
                traktEpisodeRating["\(n)-\(e.number)"] = r
            }
        }
    }

    private func traktLine206(_ r: TraktRatingInfo) -> some View {
        HStack(spacing: 6) {
            ratingLogo("Trakt")
            Text("Trakt \(TraktRatings206.scoreText(r.score))").font(.system(size: tvScaled(14), weight: .semibold))
            if r.votes > 0 { Text("· " + L("%@ votes", TraktRatings206.votesText(r.votes))).font(.system(size: tvScaled(13))).foregroundStyle(Theme.secondary) }
        }
    }

    /// Bronnen die al in de bestaande rij (MDBList) staan, tonen we niet dubbel
    private func alreadyShown206(_ name: String) -> Bool {
        let hints: [String]
        switch name {
        case "Metascore": hints = ["metascore", "metacritic"]
        case "Rotten Tomatoes": hints = ["rotten", "tomato"]
        default: hints = [name.lowercased()]
        }
        return allRatings.contains { r in hints.contains { r.source.lowercased().contains($0) } }
    }

    @ViewBuilder private func traktRatingSection206(_ r: TraktRatingInfo) -> some View {
        let ext = r.external.filter { !alreadyShown206($0.source) }
        if r.score > 0 || !ext.isEmpty {
            VStack(alignment: .leading, spacing: tvScaled(12)) {
                if allRatings.isEmpty { sectionTitle(L("Ratings")) }
                HStack(alignment: .bottom, spacing: tvScaled(28)) {
                    if r.score > 0 {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                ratingLogo("Trakt")
                                Text("Trakt").font(.system(size: tvScaled(16))).foregroundStyle(Theme.secondary)
                            }
                            Text(TraktRatings206.scoreText(r.score) + "/10").font(.system(size: tvScaled(22), weight: .bold))
                            if r.votes > 0 {
                                Text(L("%@ votes", TraktRatings206.votesText(r.votes)))
                                    .font(.system(size: tvScaled(13))).foregroundStyle(Theme.secondary)
                            }
                        }
                        let bars = TraktRatings206.barHeights(r.distribution)
                        if !bars.isEmpty {
                            HStack(alignment: .bottom, spacing: 3) {
                                ForEach(Array(bars.enumerated()), id: \.offset) { _, h in
                                    RoundedRectangle(cornerRadius: 2).fill(Color(hex: 0xED1C24).opacity(0.85))
                                        .frame(width: tvScaled(9), height: max(tvScaled(3), tvScaled(40) * h))
                                }
                            }
                            .accessibilityHidden(true)
                        }
                    }
                    ForEach(ext, id: \.source) { x in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                ratingLogo(x.source)
                                Text(x.source).font(.system(size: tvScaled(16))).foregroundStyle(Theme.secondary)
                            }
                            Text(TraktRatings206.externalText(source: x.source, value: x.value)).font(.system(size: tvScaled(22), weight: .bold))
                            if let aud = x.audience {   // Rotten Tomatoes: criticus-% hierboven, publiek-% eronder
                                Text(L("Audience") + " " + TraktRatings206.externalText(source: x.source, value: aud))
                                    .font(.system(size: tvScaled(13))).foregroundStyle(Theme.secondary)
                            }
                        }
                    }
                }
                .padding(.horizontal, Theme.edge)
            }
        }
    }

    private func ratingsSection(_ r: [TitleDetails.Rating]) -> some View {
        VStack(alignment: .leading, spacing: tvScaled(12)) {
            sectionTitle(L("Ratings"))
            WrapLayout174(spacing: tvScaled(40), lineSpacing: tvScaled(14), centered: false) {   // build 174: afbreken
                ForEach(r) { x in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            ratingLogo(x.source)
                            Text(x.source).font(.system(size: tvScaled(16))).foregroundStyle(Theme.secondary)
                        }
                        Text(x.value).font(.system(size: tvScaled(22), weight: .bold))
                    }
                }
            }
            .padding(.horizontal, Theme.edge)
        }
    }

    @ViewBuilder private func ratingLogo(_ source: String) -> some View {
        switch source {
        case "IMDb":
            Text("IMDb").font(.system(size: tvScaled(9), weight: .black)).foregroundStyle(.black)
                .padding(.horizontal, 4).padding(.vertical, 2).background(Theme.imdb, in: RoundedRectangle(cornerRadius: 3))
        case "Trakt":
            Image(systemName: "checkmark.square.fill").foregroundStyle(Color(hex: 0xED1C24)).font(.system(size: tvScaled(16)))
        default:
            Image(systemName: "star.fill").foregroundStyle(Theme.secondary).font(.system(size: tvScaled(13)))
        }
    }

    private func castSection(_ cast: [TitleDetails.CastMember]) -> some View {
        VStack(alignment: .leading, spacing: tvScaled(12)) {
            sectionTitle(L("Actors"))   // build 97: eigen sleutel ("Cast" is voor Chromecast)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: [GridItem(.fixed(tvScaled(76)), spacing: tvScaled(14)),
                                 GridItem(.fixed(tvScaled(76)), spacing: tvScaled(14))], spacing: tvScaled(26)) {
                    ForEach(cast) { c in
                        // tik/klik (Apple TV: focus + select) → eigen pagina van de acteur/actrice
                        if PersonService.shared.available {
                            Button { person = PersonRef(tmdbID: c.personID, name: c.name, photo: c.photo) } label: { castCell(c) }
                                .plainTVButton()
                        } else {
                            castCell(c)
                        }
                    }
                }
                .padding(.horizontal, Theme.edge)
                #if os(tvOS)
                .padding(.vertical, 20)
                #endif
            }
            #if os(tvOS)
            .scrollClipDisabled()
            #endif
        }
    }

    private func castCell(_ c: TitleDetails.CastMember) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Theme.elevated)
                if let p = c.photo { RemoteImage(url: p).clipShape(Circle()) }
                else { Text(initials(c.name)).font(.system(size: tvScaled(18), weight: .bold)).foregroundStyle(Theme.secondary) }
            }
            .frame(width: tvScaled(70), height: tvScaled(70))
            VStack(alignment: .leading, spacing: 2) {
                Text(c.name).font(.system(size: tvScaled(16), weight: .medium)).foregroundStyle(.white).lineLimit(1)
                if let ch = c.character, !ch.isEmpty {
                    Text(ch).font(.system(size: tvScaled(14))).foregroundStyle(Theme.secondary).lineLimit(1)
                }
            }
            .frame(width: tvScaled(170), alignment: .leading)
        }
        .contentShape(Rectangle())
    }

    private func initials(_ n: String) -> String {
        n.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined()
    }

    private func recommendationsSection(_ rec: [TitleDetails.Recommendation]) -> some View {
        VStack(alignment: .leading, spacing: tvScaled(12)) {
            sectionTitle(L("Recommendations"))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: tvScaled(14)) {
                    ForEach(rec) { r in
                        Button { openRecommendation(r) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                RemoteImage(url: r.poster, placeholder: r.title)
                                    .frame(width: tvScaled(160), height: tvScaled(240)).clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: tvScaled(12)))
                                    .overlay(alignment: .topTrailing) {
                                        if findInLibrary(r) != nil {
                                            Image(systemName: "play.circle.fill").font(.system(size: tvScaled(20)))
                                                .foregroundStyle(Theme.onAccent, Theme.red).padding(6)
                                        }
                                    }
                                Text(r.title).font(.system(size: tvScaled(14))).lineLimit(1)
                                    .frame(width: tvScaled(160), alignment: .leading)
                            }
                        }
                        .cardButton()
                    }
                }
                .padding(.horizontal, Theme.edge)
                #if os(tvOS)
                .padding(.vertical, 30)
                #endif
            }
            #if os(tvOS)
            .scrollClipDisabled()
            #endif
        }
    }

    #if !os(tvOS)
    private var stickyBar: some View {
        DetailStickyBar(title: title, threshold: -(headerHeight - 120), scroll: scroll, safeTop: safeTop) { dismiss() }
    }
    #endif

    private var sourcesSheet: some View {
        NavigationStack {
            List {
                if sources.isEmpty {
                    Text(L("This title isn't available in your other groups or playlists.")).foregroundStyle(Theme.secondary)
                }
                ForEach(sources) { h in
                    Button {
                        showSources = false
                        if h.playlist.id == playlists.source?.id { openLocal(h.itemID) } else { openOther(h) }
                    } label: {
                        HStack(spacing: 12) {
                            MiniAvatar(playlist: h.playlist, size: 34)
                            VStack(alignment: .leading) {
                                Text(h.playlist.name)
                                Text(h.subtitle).font(.caption).foregroundStyle(Theme.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(L("Other sources"))
            .toolbar { ToolbarItem(placement: .confirmationAction) { BarButton202(L("Close"), icon: "xmark") { showSources = false } } }
        }
    }

    /// Build 59: andere-taalversies; kiezen = die versie afspelen (film, met zijn eigen hervatpunt) of openen (serie).
    private var languagesSheet: some View {
        NavigationStack {
            List {
                if let l = language?.detailText {
                    Section(L("This version")) { Label(l, systemImage: "checkmark.circle.fill") }
                }
                Section(L("Other language")) {
                    ForEach(languageVersions) { v in
                        Button {
                            showLanguages = false
                            openVersion(v)
                        } label: {
                            HStack(spacing: 12) {
                                Text(v.label).font(.system(size: tvScaled(12), weight: .bold).smallCaps())
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(v.name)
                                    Text(v.group).font(.caption).foregroundStyle(Theme.secondary).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: isMovie ? "play.fill" : "chevron.right").foregroundStyle(Theme.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(L("Other language"))
            .toolbar { ToolbarItem(placement: .confirmationAction) { BarButton202(L("Close"), icon: "xmark") { showLanguages = false } } }
        }
    }

    private func openVersion(_ v: LanguageVersion) {
        switch v.target {
        case .movie(let m):
            let imdbID = imdb
            Task { @MainActor in
                // pas afspelen als het blad weg is (anders opent de speler niet, vooral op Apple TV)
                try? await Task.sleep(nanoseconds: 350_000_000)
                ageChecked { app.play(Playables.movie(m, imdb: imdbID)) }
            }
        case .series:
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 350_000_000)
                nested = v.target
            }
        }
    }

    private func loadLanguageVersions() async {
        let key = "\(playlists.source?.id.uuidString ?? "")-\(playlists.libraryVersion)"
        languageVersions = await LanguageVersions.shared.versions(of: target, in: playlists.library, key: key)
    }

    // MARK: acties

    private var isWatchedTitle: Bool {
        if case .movie(let m) = target { return Playables.isWatched(movie: m, imdb: imdb) }
        return false
    }

    /// Build 154: de serie van deze pagina (voor de inhoudssleutels van de afleveringen)
    private var seriesTarget: Series? {
        if case .series(let s) = target { return s }
        return nil
    }

    /// Mijn lijst van dít profiel (de Trakt-watchlist volgt mee, maar bepaalt niet wat er in je lijst staat).
    /// Build 128: geopend vanaf een plek zonder eigen afhandeling (bijv. "Alles bekijken") en nog niet gevonden op zijn
    /// server: nu zoeken; gevonden → die titel openen, anders de melding (en daarna deze pagina sluiten)
    private func resolveCrossServer() async {
        guard let sid = target.sourceID, CrossServer.shared.isMissing(target) else { return }
        switch await CrossServerOpen.open(key: sid.uuidString + "|" + target.id, list: .myList) {
        case .movie(let m): nested = .movie(m)
        case .series(let x): nested = .series(x)
        case .channel: break
        case .prompt(let p): crossPrompt = p
        }
    }

    private var inMyList: Bool {
        // build 229: BingrTV: in de gewone Mijn lijst van het profiel (`bingrtv|bingrtv:<uuid>`)
        if let u = bingrTVUUID { return store.inBingrTVMyList(show: u) }
        if !listKeys221.isEmpty { return true }   // build 221: ook onder een andere server-id of via Bingr Track
        guard let pid, let id = listID else { return false }
        return store.inMyList(pid, id)
    }

    /// Build 221: alle sleutels van deze titel (zelfde TMDB-id en soort) in Mijn lijst, onder welke server-id dan ook
    private func refreshListKeys221() {
        guard let tm = shareTMDBID else { if !listKeys221.isEmpty { listKeys221 = [] }; return }
        let e = ListEntry221(tmdb: tm, isShow: !isMovie)
        let items = CrossServer.shared.meta.items
        let found = ListSync221.keys(in: store.myList, of: e) { k in
            guard let m = items[CatalogKey.normalize(k)], let t = m.tmdb, m.kind == .movie || m.kind == .series else { return nil }
            return ListEntry221(tmdb: t, isShow: m.kind == .series)
        }
        if found != listKeys221 { listKeys221 = found }
    }

    /// Build 141: het id waaronder deze titel in Mijn lijst staat. Een titel die niet uit een bibliotheek komt (een
    /// aanbeveling, "rec-…") krijgt zijn TMDB-id ("tmdb-movie-123", zoals Binnenkort op Bingr), zodat Mijn lijst hem op
    /// elk apparaat kan tonen; tot nu toe kwam "rec-…" in de lijst en verscheen hij nergens. nil = (nog) niet bekend.
    private var listID: String? { MyListID.forTitle(id: target.id, tmdb: shareTMDBID, isShow: !isMovie) }

    /// Staat deze titel in een eigen (handmatige) collectie?
    private var inAnyCollection: Bool {
        let item = CollectionTarget.detail(target).item
        return store.activeCollections.contains { $0.kind == .manual && $0.contains(item) }
    }

    private var nextEpisode: Episode? {
        // de laatst bekeken aflevering met voortgang (niet zomaar de eerste in de lijst)
        let started = episodes.compactMap { e -> (Episode, Date)? in
            if let v = Build228.videoUUID(fromEpisodeID: e.id) {
                return bingrLocal.resume(item: v).map { (e, Date(timeIntervalSince1970: $0.updated)) }
            }
            return store.progress[e.id].flatMap { $0.fraction > 0.02 && $0.fraction < 0.95 ? (e, $0.updated) : nil }
        }
        if let resumed = started.max(by: { $0.1 < $1.1 })?.0 { return resumed }
        return episodes.first { !Playables.isWatched($0, imdb: imdb, series: seriesTarget) } ?? episodes.first
    }

    /// Leeftijdsfilter van dit profiel: boven de grens alleen met pincode.
    /// Classificatie: TMDB (Kijkwijzer eerst), anders IMDb/Trakt; onbekend bij een kinderprofiel = streng.
    private func ageChecked(_ action: @escaping () -> Void) {
        guard let profile = store.activeProfile, let limit = profile.effectiveAgeLimit else { action(); return }
        PlaybackTiming.begin(title, step: "age check")
        Task { @MainActor in
            // build 59: eerst de classificatie die al bekend is (de detailpagina haalt hem bij het openen al op).
            // Onbekend: een kinderprofiel wacht op TMDB (streng), andere profielen hooguit 1,5 seconde.
            var info: AgeInfo? = ageInfo ?? cachedAgeInfo
            if info == nil || !(info?.isFresh ?? false) {
                let lookup = Task { @MainActor in await currentAgeInfo() }
                if profile.strictAgeFilter {
                    info = await lookup.value ?? info
                } else {
                    let quick: AgeInfo? = await withTaskGroup(of: AgeInfo?.self) { g in
                        g.addTask { await lookup.value }
                        g.addTask { try? await Task.sleep(nanoseconds: 1_500_000_000); return nil }
                        let first = (await g.next()) ?? nil
                        g.cancelAll()
                        return first
                    }
                    info = quick ?? info
                }
            }
            if info != nil { ageInfo = info }
            PlaybackTiming.mark("age check done")
            let group: String = { switch target { case .movie(let m): return m.group; case .series(let s): return s.group } }()
            let cached: TitleMetadata? = {
                switch target {
                case .movie(let m): return MetadataService.shared.cached(m)
                case .series(let s): return MetadataService.shared.cached(s)
                }
            }()
            let rated = d?.certification ?? cached?.rated
            let genre = cached?.genre ?? d.map { $0.genres.joined(separator: ",") }
            if ParentalControl.shared.allowed(rated: rated, group: group, limit: limit, genre: genre,
                                              strict: profile.strictAgeFilter, info: info) { action(); return }
            if ParentalControl.shared.hasPIN { afterPIN = action; ageGate = true }
            else { flash(L("Not available on this profile (age limit).")) }
        }
    }

    /// Classificatie uit de cache (zonder netwerk), ook als hij oud is.
    private var cachedAgeInfo: AgeInfo? {
        switch target {
        case .movie(let m): return AgeRatingService.shared.cached(m)
        case .series(let s): return AgeRatingService.shared.cached(s)
        }
    }

    /// TMDB-classificatie van deze titel (gecachet; voor series die van de serie, niet van een film).
    private func currentAgeInfo() async -> AgeInfo? {
        switch target {
        case .movie(let m): return await AgeRatingService.shared.info(title: m.title, year: m.year, isShow: false, imdb: imdb, tmdbID: d?.tmdbID)
        case .series(let s): return await AgeRatingService.shared.info(title: s.title, year: s.year, isShow: true, imdb: imdb, tmdbID: d?.tmdbID)
        }
    }

    private func play() {
        #if !os(tvOS)
        heroTrailer.stop()
        #endif
        if store.activeProfile?.effectiveAgeLimit == nil { PlaybackTiming.begin(title) }
        ageChecked(playNow)
    }

    private func playNow() {
        switch target {
        case .movie(let m):
            // build 111: TMDB-titel (niet in deze afspeellijst): in je andere bronnen zoeken
            if DiscoverItem.isExternal(m.id) || (m.streamURL == nil && m.stalkerCmd == nil && m.imdbID == nil && imdb == nil) {
                Task { await openSources() }; return
            }
            app.play(Playables.movie(m, imdb: imdb))
        case .series(let s):
            if let n = nextEpisode { app.play(Playables.episode(n, of: s, imdb: imdb)) }
            else { Task { await openSources() } }
        }
    }

    /// Build 226: het uuid als dit een BingrTV-serie is
    private var bingrTVUUID: String? {
        if case .series(let s) = target { return Build226.uuid(fromID: s.id) }
        return nil
    }

    private func toggleMyList() {
        if let u = bingrTVUUID { store.toggleBingrTVMyList(show: u); PlusCheckFeedback.toggled(); return }
        guard let pid, let id = listID else { return }
        let on = !inMyList
        if on {
            if DiscoverItem.isExternal(id), let p = DiscoverItem.parse(id) {
                // build 141: TMDB-titel: hier meteen bekend (Mijn lijst toont hem zonder eerst op te zoeken)
                DiscoverKnown.shared.remember([DiscoverItem(tmdbID: p.tmdbID, isShow: p.isShow, title: title, originalTitle: nil,
                                                            date: shareYear.map { String($0.prefix(4)) + "-01-01" },
                                                            posterPath: TMDB.path(of: target.posterURL), backdropPath: nil,
                                                            overview: nil, kind: .streaming)])
            } else {
                // build 141: ook van een andere server meteen in de lijst, met de meta voor andere apparaten
                CrossServer.shared.noteListed(target, server: pid)
            }
        }
        if !on { store.removeMyListKeys(listKeys221) }   // build 221: ook onder andere server-id's en als tmdb-sleutel
        store.setMyList(pid, id, on)
        PlusCheckFeedback.toggled()
        if let imdb, store.isMainActive { Task { await trakt.setWatchlist(imdb: imdb, isShow: target.isSeries, on) } }
        flash(on ? L("Added to My List") : L("Removed from My List"))
    }

    private func toggleWatchedMovie() {
        guard case .movie(let m) = target else { return }
        let w = isWatchedTitle
        Watched154.setMovie(m, imdb: imdb, !w)   // build 154: ook de inhoudssleutels
        Task { await trakt.setWatched(Playables.movie(m, imdb: imdb), !w) }
    }

    private func openTrailer(_ t: String) {
        #if !os(tvOS)
        heroTrailer.stop()
        trailerID = t
        showTrailer = true
        #else
        // build 174: Apple TV heeft geen WebKit en zelf de stream ophalen mag niet (YouTube-voorwaarden): de YouTube-app;
        // is die er niet, dan een melding met de App Store-link (tot nu toe gebeurde er niets)
        if let u = Trailer.appURL(t) { openURL(u) { ok in if !ok { youtubeMissing = true } } }
        #endif
    }

    private func openSources() async {
        let year = d?.year.flatMap { Int($0.prefix(4)) }
        sources = await playlists.otherSources(title: title, year: year, isShow: target.isSeries, excluding: target.id)
        showSources = true
    }

    /// Build 129: dezelfde titel op een andere server openen via die server, zonder van server te wisselen. Alleen als
    /// hij daar niet meer in de catalogus staat: zoals voorheen naar die server.
    private func openOther(_ h: PlaylistService.OtherHit) {
        Task { @MainActor in
            guard let f = await playlists.foreignItem(h) else { dismiss(); app.open(h.playlist, thenShow: h.itemID); return }
            if let m = f.movie { nested = .movie(m) } else if let s = f.series { nested = .series(s) }
        }
    }

    private func openLocal(_ id: String) {
        if let m = playlists.library.movies.first(where: { $0.id == id }) { nested = .movie(m) }
        else if let s = playlists.library.series.first(where: { $0.id == id }) { nested = .series(s) }
    }

    private func findInLibrary(_ r: TitleDetails.Recommendation) -> DetailTarget? { recMatches[r.id] }

    /// Profielen met een leeftijdsgrens zien alleen aanbevelingen die (gefilterd) in hun lijst staan.
    private var visibleRecommendations: [TitleDetails.Recommendation]? {
        guard let rec = d?.recommendations else { return nil }
        guard store.activeProfile?.effectiveAgeLimit != nil else { return rec }
        return rec.filter { recMatches[$0.id] != nil }
    }

    private func matchRecommendations() async {
        guard let rec = d?.recommendations, !rec.isEmpty else { recMatches = [:]; return }
        let movies = playlists.library.movies, series = playlists.library.series
        recMatches = await Task.detached(priority: .userInitiated) {
            let wanted = Set(rec.map { PlaylistService.normTitle($0.title) })
            var mv: [String: [Movie]] = [:], sv: [String: Series] = [:]
            for m in movies { let n = PlaylistService.normTitle(m.title); if wanted.contains(n) { mv[n, default: []].append(m) } }
            for x in series { let n = PlaylistService.normTitle(x.title); if wanted.contains(n), sv[n] == nil { sv[n] = x } }
            var out: [String: DetailTarget] = [:]
            for r in rec {
                let n = PlaylistService.normTitle(r.title)
                if r.isShow { if let x = sv[n] { out[r.id] = .series(x) } }
                else if let m = mv[n]?.first(where: { r.year == nil || $0.year == nil || $0.year == r.year }) { out[r.id] = .movie(m) }
            }
            return out
        }.value
    }

    private func openRecommendation(_ r: TitleDetails.Recommendation) {
        if let t = findInLibrary(r) { nested = t; return }
        // niet in deze afspeellijst: toon de details (afspelen zoekt in andere bronnen / Stremio)
        if r.isShow {
            nested = .series(Series(id: "rec-\(r.id)", title: r.title, year: r.year, poster: r.poster, group: "", imdbID: r.imdbID))
        } else {
            nested = .movie(Movie(id: "rec-\(r.id)", title: r.title, year: r.year, poster: r.poster, group: "", imdbID: r.imdbID))
        }
    }

    private func flash(_ t: String) {
        withAnimation { toast = t }
        Task { try? await Task.sleep(nanoseconds: 1_600_000_000); withAnimation { if toast == t { toast = nil } } }
    }

    private func load() async {
        loading = true
        // build 59: bij een profiel met leeftijdsgrens de classificatie meteen (tegelijk met de details) ophalen,
        // zodat Afspelen er niet op hoeft te wachten
        if store.activeProfile?.effectiveAgeLimit != nil, ageInfo == nil {
            Task { @MainActor in if let info = await currentAgeInfo(), ageInfo == nil { ageInfo = info } }
        }
        var epsTask: Task<[Episode], Never>?
        if case .series(let s) = target {
            let pl = playlists
            epsTask = Task { await pl.episodes(for: s) }
        }
        d = await DetailsService.shared.details(for: target, playlists: playlists, knownIMDb: imdb)
        episodes = await epsTask?.value ?? []
        // al begonnen met kijken: het seizoen van de volgende aflevering; anders het nieuwste seizoen
        let started = episodes.contains { e in
            (epFraction(e) ?? 0) > 0.02 || Playables.isWatched(e, imdb: imdb, series: seriesTarget)
        }
        if started, let n = nextEpisode { season = n.season } else if let newest = seasons.last { season = newest }
        loading = false
        // classificatie voor de detailregel (Kijkwijzer) en het leeftijdsfilter
        if let info = await currentAgeInfo() { ageInfo = info }
    }
}

private struct DetailOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Kopafbeelding met parallax: leest als enige de scrollpositie.
private struct ParallaxImage: View {
    let url: URL?
    let height: CGFloat
    let scroll: ScrollTracker
    var body: some View {
        let y = scroll.y
        RemoteImage(url: url, placeholder: "", maxPixel: 1600)
            .frame(height: height + max(y, 0))
            .frame(maxWidth: .infinity)
            .clipped()
            .offset(y: y > 0 ? -y / 2 : 0)
    }
}

#if !os(tvOS)
/// Balk met titel die verschijnt als je voorbij de kop scrolt.
private struct DetailStickyBar: View {
    let title: String
    let threshold: CGFloat
    let scroll: ScrollTracker
    var safeTop: CGFloat = 0   // build 202 (iPhone Duo): zie Duo202.overlayTop
    let onClose: () -> Void
    var body: some View {
        let show = scroll.y < threshold
        HStack {
            Spacer()
            Text(title).font(.headline).lineLimit(1).opacity(show ? 1 : 0)
            Spacer()
        }
        .overlay(alignment: .trailing) {
            if show {
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 44, height: 44).background(.ultraThinMaterial, in: Circle())
                }.padding(.trailing, 16)
            }
        }
        .frame(height: 56)
        .padding(.top, CGFloat(Duo202.overlayTop(base: 50, safeTop: Double(safeTop))))
        .background(.ultraThinMaterial.opacity(show ? 1 : 0))
        .animation(.easeInOut(duration: 0.2), value: show)
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(show)
    }
}
#endif
