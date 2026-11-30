import SwiftUI

/// Tot 4 live-streams tegelijk. Het geselecteerde beeld heeft geluid.
struct MultiviewScreen: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var playlists: PlaylistService
    @Environment(\.dismiss) private var dismiss

    @State private var tiles: [Tile] = []
    @State private var active: UUID?
    @State private var picking = false
    /// Tegelijk kijken: Multiview telt als één stream; dit object meldt hem aan en af.
    @State private var streamOwner = StreamOwner()
    @State private var streamLimit: AccountService.StreamLimit?
    /// Zenders die stopten door de limiet (voor "Try again")
    @State private var stoppedChannels: [Channel] = []
    /// Build 171: "Kijk je nog?" (alle beelden)
    @StateObject private var still = StillWatchingModel()
    /// Build 208: bezette server (provider-verbindingslimiet): de melding "Alle streams bezet", de banner na het
    /// overschakelen naar een andere server en "Opnieuw proberen". De tegels die al spelen blijven altijd doorspelen.
    @State private var allBusy: Busy208.Report?
    @State private var busyNotice: String?
    @State private var busyRetry: (() -> Void)?

    final class StreamOwner {}

    struct Tile: Identifiable {
        let id = UUID()
        let channel: Channel
        let controller: PlayerController
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            GeometryReader { geo in
                let cols = tiles.count <= 1 ? 1 : 2
                let rows = tiles.count <= 2 ? 1 : 2
                let w = geo.size.width / CGFloat(cols), h = geo.size.height / CGFloat(rows)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(w), spacing: 0), count: cols), spacing: 0) {
                    ForEach(tiles) { t in
                        tile(t).frame(width: w, height: h)
                    }
                }
            }
            .ignoresSafeArea()

            HStack(spacing: 14) {
                #if !os(tvOS)
                Button { closeAll() } label: { Image(systemName: "xmark").font(.system(size: 18, weight: .bold)).padding(10) }
                #endif
                Text("Multiview").font(.system(size: tvScaled(15), weight: .bold))
                Spacer()
                if tiles.count < 4 {
                    Button { picking = true } label: {
                        Label(L("Add channel"), systemImage: "plus").font(.system(size: tvScaled(13), weight: .semibold))
                            .padding(.horizontal, 12).padding(.vertical, 7).background(.black.opacity(0.6), in: Capsule())
                    }
                    .plainTVButton()
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, Theme.edge).padding(.top, tvScaled(8))

            if let l = streamLimit {
                StreamLimitView(limit: l, onRetry: {
                    streamLimit = nil
                    registerStream()
                    let again = stoppedChannels
                    stoppedChannels = []
                    for c in again { add(c) }
                }, onClose: { closeAll() })
            }

            if let busyNotice {
                BusyBanner208(text: busyNotice)
                    .frame(maxHeight: .infinity, alignment: .top).padding(.top, tvScaled(48))
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
            }

            // build 208: alle servers bezet; de beelden die al spelen blijven doorspelen
            if let r = allBusy {
                AllBusyView208(report: r, onRetry: {
                    allBusy = nil
                    busyRetry?()
                }, onClose: { allBusy = nil })
                .zIndex(6)
                .transition(.opacity)
            }

            StillWatchingOverlay(model: still, onStop: { closeAll() })   // build 171
        }
        #if os(tvOS)
        .onExitCommand { if allBusy != nil { allBusy = nil } else { closeAll() } }
        #endif
        .onDisappear {
            still.stop()
            StreamSession.shared.stop(owner: streamOwner)
            // build 60: ook gesloten van buitenaf (uitgelogd, profiel verwijderd, apparaatlimiet, Esc op de Mac):
            // alle beelden stoppen, anders bleven ze (met geluid en timers) op de achtergrond doorspelen
            tiles.forEach { $0.controller.stop() }
        }
        .sheet(isPresented: $picking) {
            ChannelPicker(channels: playlists.library.channels) { c in add(c) }
        }
        .onAppear {
            setupStillWatching()
            if tiles.isEmpty {
                registerStream()
                for c in app.multiviewStart.prefix(4) { add(c) }
                if tiles.isEmpty { picking = true }
            }
        }
    }

    private func tile(_ t: Tile) -> some View {
        Button { focus(t) } label: {
            ZStack(alignment: .bottomLeading) {
                if Screenshots.isActive {
                    ScreenshotStill(channel: t.channel)   // App Store-screenshots: getekend beeld, geen stream
                } else {
                    EngineView(controller: t.controller)
                    BufferingOverlay(controller: t.controller)
                }
                HStack(spacing: 6) {
                    Image(systemName: active == t.id ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    Text(t.channel.name).lineLimit(1)
                }
                .font(.system(size: tvScaled(12), weight: .semibold))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.black.opacity(0.6), in: Capsule())
                .padding(8)
            }
            .overlay(Rectangle().stroke(active == t.id ? Theme.red : .clear, lineWidth: 3))
        }
        .plainTVButton()
        .contextMenu {
            Button { fullscreen(t) } label: { Label(L("Full screen"), systemImage: "arrow.up.left.and.arrow.down.right") }
            Button(role: .destructive) { remove(t) } label: { Label(L("Remove"), systemImage: "xmark") }
        }
    }

    private func add(_ c: Channel) {
        guard tiles.count < 4 else { return }
        guard !Screenshots.isActive else { startTile(c, url: nil); return }
        // build 208: eerst controleren of de provider van deze zender nog een verbinding vrij heeft; de tegels die al
        // spelen worden daarbij nooit aangeraakt. Onbekend (geen Xtream, geen antwoord) = gewoon starten.
        Task { @MainActor in
            guard let srv = playlists.source(for: c.sourceID), srv.kind == .xtream,
                  await BusyFallback208.probe(srv, releasing: BusyFallback208.releasing(server: srv.id, replacingNow: false)) == true
            else { startTile(c, url: nil); return }
            let found = await AlternativeSources.liveMatches(for: c.id, playlists: playlists)
            var busy: Set<UUID> = []
            let outcome = await BusyFallback208.resolve(title: c.name, original: srv, alternatives: found, tried: [],
                                                        busy: &busy, somethingPlaying: !tiles.isEmpty)
            switch outcome {
            case .play(let alt, let busyName):
                guard tiles.count < 4, app.showMultiview else { return }
                let b = Busy208.banner(from: busyName, title: c.name, to: alt.source.name)
                startTile(alt.channel ?? c, url: alt.url)
                withAnimation { busyNotice = L("%@ is busy. Bingr is now playing %@ via %@.", b.from, b.title, b.to) }
                let shown = busyNotice
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                withAnimation { if busyNotice == shown { busyNotice = nil } }
            case .allBusy(let report):
                guard app.showMultiview else { return }
                busyRetry = { add(c) }
                withAnimation { allBusy = report }
            }
        }
    }

    private func startTile(_ c: Channel, url altURL: URL?) {
        guard tiles.count < 4 else { return }
        var item = Playables.channel(c, now: playlists.library.nowPlaying(c))
        if let altURL { item.url = altURL; item.stalkerCmd = nil }
        let ctrl = PlayerController(item: item)
        ctrl.isPreview = true
        let t = Tile(channel: c, controller: ctrl)
        tiles.append(t)
        if Screenshots.isActive {
            if active == nil { focus(t) } else { t.controller.muted = true }
            return
        }
        Task {
            let u = await playlists.resolve(ctrl.item)
            // tegel intussen weggehaald of Multiview gesloten → niet alsnog starten
            guard tiles.contains(where: { $0.id == t.id }) else { return }
            if let u { ctrl.start(url: u) }
            if active == nil { focus(t) } else { t.controller.muted = true }
        }
    }

    private func focus(_ t: Tile) {
        still.interaction()   // build 171
        if active == t.id { fullscreen(t); return }
        active = t.id
        for x in tiles { x.controller.muted = x.id != t.id }
    }

    private func remove(_ t: Tile) {
        still.interaction()
        t.controller.stop()
        tiles.removeAll { $0.id == t.id }
        if active == t.id, let f = tiles.first { active = nil; focus(f) }
    }

    private func fullscreen(_ t: Tile) {
        let zap = app.liveZapList
        closeAll()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            app.play(Playables.channel(t.channel, now: playlists.library.nowPlaying(t.channel)), zap: zap)
        }
    }

    /// Multiview = één stream voor dit apparaat, hoeveel beelden er ook spelen.
    private func registerStream() {
        guard !Screenshots.isActive else { return }
        let owner = streamOwner
        let session = StreamSession.shared
        session.keepAliveInBackground = nil
        session.titleProvider = nil
        Task { @MainActor in
            let r = await session.start(StreamSession.Info(title: "Multiview", kind: "live", contentID: "multiview"), owner: owner)
            // build 167: 403 `activation_required`: Multiview sluiten; de app toont Activeer Lifetime
            if case .activation = r { closeAll(); return }
            guard case .limit(let l) = r, app.showMultiview else { return }
            hitLimit(l)
        }
        session.onLimit = { l in hitLimit(l) }
        // naar de achtergrond: alle beelden echt stoppen (providerverbindingen vrij), terug = weer live
        session.onBackground = { tiles.forEach { $0.controller.suspendForBackground() } }
        session.onForeground = { tiles.forEach { $0.controller.resumeFromBackground() } }
    }

    /// Build 171: "Kijk je nog?" voor Multiview: zonder antwoord stoppen alle beelden en gaat er `stream_stop` uit
    private func setupStillWatching() {
        let owner = streamOwner
        still.canAsk = { !tiles.isEmpty && streamLimit == nil }
        still.onTimeout = {
            StreamSession.shared.idleSuspend(owner: owner)
            if !StreamSession.shared.idlePaused { tiles.forEach { $0.controller.pause() } }
        }
        still.onResume = {
            if StreamSession.shared.idlePaused { StreamSession.shared.idleResume(owner: owner) }
            else { tiles.forEach { $0.controller.resume() } }
        }
        still.start()
    }

    private func hitLimit(_ l: AccountService.StreamLimit) {
        stoppedChannels = tiles.map(\.channel)
        tiles.forEach { $0.controller.stop() }
        tiles = []
        active = nil
        picking = false
        streamLimit = l
    }

    private func closeAll() {
        StreamSession.shared.stop(owner: streamOwner)
        tiles.forEach { $0.controller.stop() }
        tiles = []
        app.showMultiview = false
        dismiss()
    }
}

/// Zender kiezen (met zoeken).
struct ChannelPicker: View {
    let channels: [Channel]
    let onPick: (Channel) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var q = ""

    var body: some View {
        NavigationStack {
            List(filtered) { c in
                Button { onPick(c); dismiss() } label: {
                    HStack(spacing: 12) {
                        RemoteImage(url: c.logo, contentMode: .fit, placeholder: String(c.name.prefix(3)))
                            .frame(width: tvScaled(48), height: tvScaled(30))
                        VStack(alignment: .leading) {
                            Text(c.name)
                            Text(c.group).font(.caption).foregroundStyle(Theme.secondary)
                        }
                    }
                }
            }
            .searchable(text: $q, prompt: L("Search channel"))
            .navigationTitle(L("Add channel"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { BarButton202(L("Cancel"), icon: "xmark") { dismiss() } } }
        }
    }

    private var filtered: [Channel] {
        let list = q.isEmpty ? channels : channels.filter { $0.name.localizedCaseInsensitiveContains(q) }
        return Array(list.prefix(300))
    }
}

private struct BufferingOverlay: View {
    @ObservedObject var controller: PlayerController
    var body: some View {
        if controller.isBuffering || controller.reconnecting {
            ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
