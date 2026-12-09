import SwiftUI

// BingrTV (build 226): het logo, de categorie in Live TV, de rij in Series, het watermerk in de speler en de
// anonieme sessieberichten. Logica en getallen staan in `Build226`, de lijst in `BingrTVStore`.

/// Het BingrTV-logo (vector uit de asset-catalogus), op de donkere achtergrond van de app.
struct BingrTVLogo: View {
    var height: CGFloat = 22
    var body: some View {
        Image("BingrTVLogo")
            .resizable()
            .renderingMode(.original)
            .aspectRatio(CGFloat(Build226.logoRatio), contentMode: .fit)
            .frame(height: height)
            .accessibilityLabel(Build226.categoryName)
    }
}

/// Live TV, categorie BingrTV: per item één "kanaal" (cover + titel); speelt de mp4 vanaf het begin, zonder gids.
struct BingrTVLiveView: View {
    @ObservedObject private var tv = BingrTVStore.shared
    let onPlay: (PlayableItem) -> Void

    #if os(tvOS)
    private let columns = [GridItem(.adaptive(minimum: 420, maximum: 520), spacing: 40, alignment: .top)]
    #else
    private let columns = [GridItem(.adaptive(minimum: 240, maximum: 360), spacing: 12, alignment: .top)]
    #endif

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: tvScaled(18)) {
                ForEach(tv.channels, id: \.id) { i in
                    Button { onPlay(tv.liveItem(i)) } label: {
                        VStack(alignment: .leading, spacing: tvScaled(6)) {
                            RemoteImage(url: i.cover, placeholder: i.title)
                                .aspectRatio(16 / 9, contentMode: .fill)
                                .frame(maxWidth: .infinity)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: tvScaled(8)))
                            Text(i.title).font(.system(size: tvScaled(15), weight: .semibold)).lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(Build226.categoryName).font(.system(size: tvScaled(12))).foregroundStyle(Theme.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .cardButton()
                }
            }
            .padding(.horizontal, tvScaled(12)).padding(.vertical, tvScaled(10))
        }
        .task { await tv.refreshIfStale() }
    }
}

/// Series: één rij BingrTV (poster = cover); een tik opent de detailpagina van de serie met "Aflevering 1".
struct BingrTVSeriesRow: View {
    @ObservedObject private var tv = BingrTVStore.shared
    @EnvironmentObject var store: CloudStore
    @AppStorage(BingrTVStore.enabledKey) private var enabled = true
    let onOpen: (Series) -> Void

    var body: some View {
        if tv.isVisible(spot: .series, enabled: enabled, store: store) {
            VStack(alignment: .leading, spacing: tvScaled(8)) {
                BingrTVLogo(height: Theme.titleSize)   // zo hoog als het lettertype van de gewone rijtitels
                    .padding(.horizontal, Theme.edge)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Theme.rowSpacing) {
                        ForEach(tv.shows, id: \.id) { sh in
                            Button { onOpen(tv.series(sh)) } label: { PosterCard(title: sh.title, poster: sh.seriesPoster) }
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
            .task { await tv.refreshIfStale() }
        }
    }
}

/// Watermerk rechtsboven in het videovlak (15% van de breedte, dekking 0,58). Niet aan te raken en niet focusbaar.
struct BingrTVWatermark: View {
    /// Ruimte onderin die de video niet gebruikt (zoals `videoBottom179` van de speler)
    var bottomInset: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let area = CGSize(width: geo.size.width, height: max(geo.size.height - bottomInset, 0))
            let f = Build226.watermarkFrame(in: area)
            if f.width > 0 {
                Image("BingrTVLogo")
                    .resizable()
                    .renderingMode(.original)
                    .aspectRatio(CGFloat(Build226.logoRatio), contentMode: .fit)
                    .frame(width: f.width, height: f.height)
                    .opacity(Build226.watermarkOpacity)
                    .position(x: f.midX, y: f.midY)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        #if os(tvOS)
        .focusable(false)
        #endif
    }
}

/// Onzichtbaar onderdeel van het spelerscherm: meldt anoniem de afspeelsessie van een BingrTV-item (start, elke 60 s
/// kijktijd, stop). Geen account-id, geen e-mail; de server slaat geen IP op.
struct BingrTVTracker: View {
    let player: PlayerController
    @State private var current: (session: String, tag: Build226.Tag)?
    @State private var clock = Build226.WatchClock()
    @State private var sinceSave = 0

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .task { await loop() }
            .onDisappear { finish() }
    }

    @MainActor private func loop() async {
        while !Task.isCancelled {
            let tag = player.item.bingrTV
            if tag != current?.tag {
                finish()
                if let tag {
                    current = (UUID().uuidString.lowercased(), tag)
                    clock = Build226.WatchClock()
                    sinceSave = 0
                    send()   // start, 0 seconden
                }
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, current != nil else { continue }
            let playing = player.isPlaying && !player.isBuffering
            if clock.tick(playing: playing) { send() }
            // lokale voortgang (alleen dit apparaat): elke 10 s kijktijd
            if playing { sinceSave += 1; if sinceSave >= Build226.progressInterval { sinceSave = 0; saveLocal() } }
        }
    }

    @MainActor private func send() {
        guard let c = current else { return }
        BingrTVStore.sendEvent(session: c.session, tag: c.tag, seconds: clock.seconds)
        clock.sent()
    }

    /// Voortgang lokaal bewaren (nooit naar de account); bijna klaar telt als gezien
    @MainActor private func saveLocal() {
        guard let c = current, player.duration > 0 else { return }
        BingrTVLocal.shared.record(item: c.tag.item, fraction: player.position, position: player.currentTime,
                                   duration: player.duration, surface: c.tag.surface)
    }

    /// Stoppen: nog een bericht als er kijktijd bij kwam sinds het laatste.
    @MainActor private func finish() {
        guard current != nil else { return }
        saveLocal()
        if clock.needsStop { send() }
        current = nil
    }
}

/// Instellingen: schakelaar "BingrTV" (standaard aan).
struct BingrTVSettingsToggle: View {
    @AppStorage(BingrTVStore.enabledKey) private var enabled = true
    var body: some View {
        Toggle(Build226.categoryName, isOn: $enabled)
            .onChange(of: enabled) { _, on in if on { BingrTVStore.shared.refreshInBackground() } }
    }
}

/// Een rij BingrTV met het logo en een titel (Verder kijken, Mijn lijst), alleen lokaal gevoed.
struct BingrTVLocalRow: View {
    enum Kind { case continueWatching, myList }
    let kind: Kind
    let onPlay: (PlayableItem) -> Void
    let onOpen: (Series) -> Void
    @ObservedObject private var tv = BingrTVStore.shared
    @ObservedObject private var local = BingrTVLocal.shared
    @EnvironmentObject var store: CloudStore
    @AppStorage(BingrTVStore.enabledKey) private var enabled = true
    @ObservedObject private var ent = EntitlementsService.shared

    /// Verder kijken: één tegel per serie; Mijn lijst: de kaarten (series en losse video's)
    private var continueEntries: [Build228.ContinueEntry] {
        Build228.continueEntries(local.state, items: tv.items, shows: tv.shows)
    }
    private var myListShows: [Build228.Show] { Build228.myListShows(local.state, shows: tv.shows) }
    private var isEmpty: Bool { kind == .continueWatching ? continueEntries.isEmpty : myListShows.isEmpty }

    var body: some View {
        let visible = tv.isVisible(spot: .any, enabled: enabled, store: store)
        if Build226.showsLocalRows(visible: visible, allowedContinue: kind == .myList || ent.allows(.continueWatching)), !isEmpty {
            VStack(alignment: .leading, spacing: tvScaled(8)) {
                HStack(spacing: tvScaled(12)) {
                    BingrTVLogo(height: Theme.titleSize)   // zo hoog als het lettertype van de gewone rijtitels
                    Text(kind == .continueWatching ? L("Continue watching") : L("My List"))
                        .font(Theme.titleFont).foregroundStyle(.white).lineLimit(1)
                }
                .padding(.horizontal, Theme.edge)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Theme.rowSpacing) {
                        if kind == .continueWatching {
                            ForEach(continueEntries, id: \.key) { e in
                                Button { onPlay(tv.playable(e.item, surface: e.surface)) } label: {
                                    ContinueCard(title: e.title, poster: e.artwork, fraction: e.progress.fraction,
                                                 caption: BingrTVLocalRow.caption(e), newEpisodes: 0)
                                }
                                .cardButton()
                            }
                        } else {
                            ForEach(myListShows, id: \.id) { sh in
                                Button { onOpen(tv.series(sh)) } label: { PosterCard(title: sh.title, poster: sh.seriesPoster) }
                                    .cardButton()
                            }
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
    }

    /// "S1 E2 · 12 min over" bij een serie, anders "BingrTV"
    static func caption(_ e: Build228.ContinueEntry) -> String {
        guard e.showsEpisode else { return Build226.categoryName }
        return L("S%d E%d · %d min left", e.item.season, e.item.episode, Build228.minutesLeft(e.progress))
    }
}
