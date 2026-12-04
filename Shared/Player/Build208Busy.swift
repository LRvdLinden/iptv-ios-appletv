import SwiftUI

/// Build 208 (versie 1.1.5): de netwerkkant en het scherm bij een bezette server (de logica staat in `Build208.swift`).
///
/// Bezet = de IPTV-provider heeft zijn maximale aantal verbindingen bereikt (Xtream `user_info.max_connections` /
/// `active_cons`). Dat is iets anders dan "Too many people are watching" (limiet van het Bingr-account).
@MainActor
enum BusyFallback208 {
    /// Build 221: per PROVIDER (server + gebruikersnaam), niet per server-id: twee servers op dezelfde provider delen
    /// één verbindingslimiet. Bewaard op het apparaat (een gedode app sluit zijn stream nooit netjes) en met een
    /// hartslag tijdens het kijken, zodat ook na een geforceerd afsluiten het venster van 60 s klopt.
    private static let trackerKey = "bingr.busyReleased.v221"
    private static var tracker: Busy221.Tracker = Busy221.Tracker.decode(UserDefaults.standard.data(forKey: trackerKey))
    private static var heartbeat: Task<Void, Never>?
    /// Laatste controle per server (voor de tellingen in de melding)
    private static var lastChecks: [UUID: Busy221.ServerCheck] = [:]

    private static func key(of id: UUID?) -> String? {
        guard let id, let s = CloudStore.shared.playlists.first(where: { $0.id == id }), s.kind == .xtream else { return nil }
        return Busy221.providerKey(server: s.serverURL, username: s.username)
    }

    private static func stamp(_ k: String) {
        tracker.note(k, at: Date())
        if let d = tracker.encoded() { UserDefaults.standard.set(d, forKey: trackerKey) }
    }

    /// Dezelfde provider als de eigen stream die nu loopt (of laadt, of gepauzeerd is: telt ook als eigen)?
    static func sameProvider(_ a: UUID?, _ b: UUID?) -> Bool {
        guard let ka = key(of: a), let kb = key(of: b) else { return a != nil && a == b }
        return ka == kb
    }

    /// Er loopt (of laadt, of staat op pauze) een eigen stream naar deze server: elke 15 s bijwerken.
    static func hold(_ server: UUID?) {
        heartbeat?.cancel(); heartbeat = nil
        guard let k = key(of: server) else { return }
        stamp(k)
        heartbeat = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if !Task.isCancelled { stamp(k) }
            }
        }
    }

    static func noteReleased(_ server: UUID?) {
        heartbeat?.cancel(); heartbeat = nil
        guard let k = key(of: server) else { return }
        stamp(k)
    }

    /// Aantal eigen verbindingen naar `server` dat de nieuwe stream vervangt of dat net is losgelaten.
    static func releasing(server: UUID, replacingNow: Bool) -> Int {
        guard let k = key(of: server) else { return replacingNow ? 1 : 0 }
        return tracker.releasing(k, replacingNow: replacingNow, now: Date())
    }

    /// Eén controle: provider-telling min de eigen stream die niet meetelt. nil = onbekend.
    private static func check(_ s: PlaylistSource, replacingNow: Bool, fresh: Bool) async -> Busy221.ServerCheck? {
        guard s.kind == .xtream else { return nil }
        let x = XtreamClient(source: s, password: Keychain.get(s.passwordKey) ?? "")
        guard let c = await x.connections(timeout: 3, fresh: fresh) else { return nil }
        let own = releasing(server: s.id, replacingNow: replacingNow)
        return Busy221.ServerCheck(name: s.name, active: c.active, limit: c.max, own: own)
    }

    /// Voorcontrole: zit de provider van deze server vol? nil = onbekend (M3U, MAC-portal, geen antwoord binnen de
    /// korte time-out): dan niet blokkeren, het afspelen zelf beslist. Build 221: ziet de eerste controle "vol", dan
    /// volgt na ± 3 s een verse tweede; pas als die het ook zegt is de server bezet. Telling en log per server.
    /// `replacingNow`: de eigen stream naar deze provider wordt door de nieuwe vervangen.
    static func probe(_ s: PlaylistSource, replacingNow: Bool = false) async -> Bool? {
        guard let first = await check(s, replacingNow: replacingNow, fresh: false) else { return nil }
        lastChecks[s.id] = first
        BingrLog221.add(Busy221.logLine(first, stage: "1"))
        guard first.busy else { return false }
        try? await Task.sleep(nanoseconds: UInt64(Busy221.recheckDelay * 1_000_000_000))
        let second = await check(s, replacingNow: replacingNow, fresh: true)
        if let second { lastChecks[s.id] = second; BingrLog221.add(Busy221.logLine(second, stage: "2")) }
        else { BingrLog221.add("busy221 2 \(s.name): geen antwoord → niet blokkeren") }
        return Busy221.confirmedBusy(first: first, second: second)
    }

    /// Wie kijkt er al (device-auth `list_streams`, korte time-out, fouten genegeerd). nil = niet op te halen (geen
    /// account, Gratis-abonnement, offline): dan toont de melding niets over kijkers.
    static func watchers() async -> [Busy221.WatchLine]? {
        let fetch = Task { @MainActor in try? await AccountService.shared.listStreams() }
        let limit = Task { try? await Task.sleep(nanoseconds: 4_000_000_000); fetch.cancel() }
        let r = await fetch.value
        limit.cancel()
        guard let r else { return nil }
        let ws = r.streams.map {
            Busy221.Watcher(deviceID: $0.deviceID, profile: $0.profileName, device: $0.deviceName,
                            title: $0.title, lastPing: $0.lastPing)
        }
        return Busy221.lines(ws, ownDeviceID: AccountService.shared.deviceID, now: Date())
    }

    enum Outcome {
        /// Speel dit af (de bezette server wordt genoemd voor de banner)
        case play(AlternativeSource, busyName: String)
        case allBusy(Busy208.Report)
    }

    /// Zoekt de eerste treffer op een server met een vrije stream. `busy` bevat de servers die al als bezet bekend
    /// zijn (en wordt aangevuld); `tried` de treffers die al geprobeerd zijn. Probeert de servers op volgorde en
    /// neemt de eerste die vrij is of waarvan de limiet onbekend is.
    static func resolve(title: String, original: PlaylistSource?, alternatives: [AlternativeSource], tried: Set<String>,
                        busy: inout Set<UUID>, somethingPlaying: Bool) async -> Outcome {
        if let o = original { busy.insert(o.id) }
        var byKey: [String: AlternativeSource] = [:]
        var candidates: [Busy208.Candidate] = []
        for a in alternatives where byKey[a.id] == nil {
            byKey[a.id] = a
            candidates.append(Busy208.Candidate(key: a.id, serverID: a.source.id, serverName: a.source.name))
        }
        while let c = Busy208.nextCandidate(candidates, busyServers: busy, triedKeys: tried), let alt = byKey[c.key] {
            if await probe(alt.source) == true {
                busy.insert(c.serverID)
                continue
            }
            return .play(alt, busyName: original?.name ?? "")
        }
        var hasTitle = Set(candidates.map(\.serverID))
        if let o = original { hasTitle.insert(o.id) }
        let servers = CloudStore.shared.playlists.map { (id: $0.id, name: $0.name) }
        var report = Busy208.report(title: title, servers: servers, hasTitle: hasTitle, somethingPlaying: somethingPlaying)
        for i in report.rows.indices {
            if let id = servers.first(where: { $0.name == report.rows[i].serverName })?.id, report.rows[i].status == .busy,
               let c = lastChecks[id], c.limit > 0 { report.rows[i].count = c.countText }
        }
        report.watchers = await watchers()
        return .allBusy(report)
    }
}

/// Build 221: korte log van de bezet-controles (laatste 30 regels, alleen tellingen), voor Diagnose en meldingen.
@MainActor
enum BingrLog221 {
    private static let key = "bingr.busyLog.v221"
    static var lines: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func add(_ line: String) {
        var l = lines
        l.append(ISO8601DateFormatter().string(from: Date()) + " " + line)
        UserDefaults.standard.set(Array(l.suffix(30)), forKey: key)
    }
}

/// De melding "Alle streams bezet": titel, uitleg, de geprobeerde servers en twee knoppen. Op Apple TV staat de focus
/// bij het openen op de eerste knop ("Opnieuw proberen"). Sluiten (of Terug op tv) sluit alleen de melding; wat al
/// speelt, speelt door.
struct AllBusyView208: View {
    let report: Busy208.Report
    let onRetry: () -> Void
    let onClose: () -> Void

    private enum Field: Hashable { case retry, close }
    @FocusState private var focus: Field?

    private var message: String {
        switch Busy208.closing(for: report) {
        case .keepsPlaying:
            return L("None of your servers has a free stream for %@. What you are already watching keeps playing.", report.title)
        case .tryLater:
            return L("None of your servers has a free stream for %@. Try again later.", report.title)
        }
    }

    /// Build 221: wie er al kijkt. Geen lijst (niet op te halen) = niets tonen; lege lijst = de verklarende zin.
    @ViewBuilder private var watchersView: some View {
        if let w = report.watchers {
            let n = Busy221.shown(w.count)
            VStack(alignment: .leading, spacing: tvScaled(4)) {
                if w.isEmpty {
                    Text(L("No other device on your account is watching. The provider still reports the connection as busy (it can be another account or an app outside Bingr)."))
                } else {
                    Text(L("Already watching on your account:")).fontWeight(.semibold)
                    ForEach(Array(w.prefix(n.shown).enumerated()), id: \.offset) { _, line in
                        Text(Busy221.text(line, template: L("%@ on %@ is watching %@"), thisDevice: L("this device")))
                    }
                    if n.more > 0 { Text(L("and %d more", n.more)) }
                }
            }
            .font(.system(size: tvScaled(14))).foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.88).ignoresSafeArea()
            VStack(alignment: .leading, spacing: tvScaled(16)) {
                Image(systemName: "externaldrive.badge.xmark").font(.system(size: tvScaled(34))).foregroundStyle(Theme.red)
                Text(L("All streams busy"))
                    .font(.system(size: tvScaled(26), weight: .bold)).foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(.system(size: tvScaled(15))).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                watchersView
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(report.rows.enumerated()), id: \.offset) { i, row in
                            HStack(spacing: tvScaled(12)) {
                                Text(row.serverName).font(.system(size: tvScaled(15), weight: .semibold)).lineLimit(1)
                                Spacer(minLength: tvScaled(8))
                                Text(row.status == .busy ? (row.count.map { L("busy") + " " + $0 } ?? L("busy")) : L("not available"))
                                    .font(.system(size: tvScaled(14)))
                                    .foregroundStyle(row.status == .busy ? Theme.alert : Theme.secondary)
                            }
                            .foregroundStyle(.white)
                            .padding(.vertical, tvScaled(8))
                            .accessibilityElement(children: .combine)
                            if i < report.rows.count - 1 { Divider().overlay(Color.white.opacity(0.12)) }
                        }
                    }
                }
                .frame(maxHeight: tvScaled(220))
                HStack(spacing: tvScaled(14)) {
                    NetflixButton(title: L("Retry search"), icon: "arrow.clockwise") { onRetry() }
                        .focused($focus, equals: .retry)
                    NetflixButton(title: L("Close"), icon: "xmark", kind: .secondary) { onClose() }
                        .focused($focus, equals: .close)
                }
                #if os(tvOS)
                .focusSection()
                #endif
                .padding(.top, tvScaled(6))
            }
            .padding(tvScaled(28))
            .frame(maxWidth: tvScaled(600), alignment: .leading)
            .background(Color(hex: 0x141414), in: RoundedRectangle(cornerRadius: tvScaled(14)))
            .overlay(RoundedRectangle(cornerRadius: tvScaled(14)).stroke(Color.white.opacity(0.08)))
            .padding(.horizontal, Theme.edge)
            .padding(.vertical, tvScaled(30))
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
        .onAppear {
            // tvOS: de focus meteen op de eerste knop (de dialoog neemt de focus over van de spelerbediening)
            focus = .retry
            DispatchQueue.main.async { focus = .retry }
        }
    }
}

/// Korte, niet-blokkerende banner (verdwijnt vanzelf), voor Multiview; de speler gebruikt zijn eigen toast.
struct BusyBanner208: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: tvScaled(14), weight: .semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: tvScaled(14)))
            .foregroundStyle(.white)
            .padding(.horizontal, Theme.edge)
            .accessibilityAddTraits(.updatesFrequently)
    }
}
