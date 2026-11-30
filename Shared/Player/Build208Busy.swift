import SwiftUI

/// Build 208 (versie 1.1.5): de netwerkkant en het scherm bij een bezette server (de logica staat in `Build208.swift`).
///
/// Bezet = de IPTV-provider heeft zijn maximale aantal verbindingen bereikt (Xtream `user_info.max_connections` /
/// `active_cons`). Dat is iets anders dan "Too many people are watching" (limiet van het Bingr-account).
@MainActor
enum BusyFallback208 {
    /// Wanneer een eigen stream naar een server het laatst is losgelaten: de provider telt hem nog even mee
    /// (`active_cons` loopt achter), dus dan telt die ene verbinding niet mee als "bezet".
    private static var released: [UUID: Date] = [:]
    private static let releaseWindow: TimeInterval = 90

    static func noteReleased(_ server: UUID?) {
        guard let server else { return }
        released[server] = Date()
    }

    /// Aantal eigen verbindingen naar `server` dat de nieuwe stream vervangt of dat net is losgelaten.
    static func releasing(server: UUID, replacingNow: Bool) -> Int {
        if replacingNow { return 1 }
        if let t = released[server], Date().timeIntervalSince(t) < releaseWindow { return 1 }
        return 0
    }

    /// Goedkope voorcontrole: zit de provider van deze server vol? nil = onbekend (M3U, MAC-portal, geen antwoord
    /// binnen de korte time-out): dan niet blokkeren, het afspelen zelf beslist.
    static func probe(_ s: PlaylistSource, releasing: Int) async -> Bool? {
        guard s.kind == .xtream else { return nil }
        let x = XtreamClient(source: s, password: Keychain.get(s.passwordKey) ?? "")
        guard let c = await x.connections(timeout: 3) else { return nil }
        return Busy208.isBusy(limit: c.max, active: c.active, ownReleasing: releasing)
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
            if await probe(alt.source, releasing: 0) == true {
                busy.insert(c.serverID)
                continue
            }
            return .play(alt, busyName: original?.name ?? "")
        }
        var hasTitle = Set(candidates.map(\.serverID))
        if let o = original { hasTitle.insert(o.id) }
        let servers = CloudStore.shared.playlists.map { (id: $0.id, name: $0.name) }
        return .allBusy(Busy208.report(title: title, servers: servers, hasTitle: hasTitle, somethingPlaying: somethingPlaying))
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
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(report.rows.enumerated()), id: \.offset) { i, row in
                            HStack(spacing: tvScaled(12)) {
                                Text(row.serverName).font(.system(size: tvScaled(15), weight: .semibold)).lineLimit(1)
                                Spacer(minLength: tvScaled(8))
                                Text(row.status == .busy ? L("busy") : L("not available"))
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
