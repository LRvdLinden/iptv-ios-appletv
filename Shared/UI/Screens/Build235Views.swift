import SwiftUI

// Build 235: dunne UI voor de nieuwe functies (de logica staat in Build235.swift en Build235Store.swift).

/// Instellingen: Favorieten bovenaan en dubbele zenders invouwen (per profiel)
struct Build235ListSettingsSection: View {
    @ObservedObject private var prefs = Build235Store.shared

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { prefs.favoritesFirst }, set: { prefs.setFavoritesFirst($0) })) {
                Label(L("Favorites on top"), systemImage: "pin")
            }
            Toggle(isOn: Binding(get: { prefs.foldDuplicates }, set: { prefs.setFoldDuplicates($0) })) {
                Label(L("Fold duplicate channels"), systemImage: "rectangle.stack")
            }
        } header: {
            Text(L("Channel list"))
        } footer: {
            Text(L("Favorites on top puts your favorite channels first in the channel list. Folding shows channels with the same guide ID or name and quality once, with the other sources in the channel menu."))
        }
    }
}

#if !os(tvOS)
/// Instellingen: herinnering vóór het einde van het IPTV-abonnement
struct Build235ExpirySettingsSection: View {
    @State private var on = Build235ExpiryCenter.isEnabled

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { on }, set: { on = $0; Build235ExpiryCenter.setEnabled($0) })) {
                Label(L("Remind me before my subscription ends"), systemImage: "calendar.badge.clock")
            }
        } footer: {
            Text(L("Bingr sends a notification 7 days and 1 day before an IPTV subscription ends, for servers that report an end date."))
        }
    }
}
#endif

/// Waar de tijdverschuiving voor geldt: één zender of een hele groep
struct EPGShiftTarget235: Identifiable {
    enum Kind { case channel(Channel), group(String) }
    let kind: Kind
    var id: String {
        switch kind {
        case .channel(let c): return "c|" + c.id
        case .group(let g): return "g|" + g
        }
    }
}

/// EPG-tijdverschuiving per zender of per groep, in stappen van 15 minuten en 1 uur (−12…+12 uur)
struct EPGShiftSheet235: View {
    let target: EPGShiftTarget235
    @EnvironmentObject var playlists: PlaylistService
    @Environment(\.dismiss) private var dismiss
    @State private var minutes = 0
    @State private var loaded = false

    private var sourceID: UUID? {
        if case .channel(let c) = target.kind { return c.sourceID ?? playlists.source?.id }
        return playlists.source?.id
    }

    private var name: String {
        switch target.kind {
        case .channel(let c): return c.name
        case .group(let g): return CategoryName.clean(g)
        }
    }

    private var valueText: String {
        if minutes == 0 { return L("No shift") }
        let m = abs(minutes)
        var parts: [String] = []
        if m / 60 > 0 { parts.append(L("%d h", m / 60)) }
        if m % 60 > 0 { parts.append(L("%d min", m % 60)) }
        return (minutes > 0 ? "+" : "−") + parts.joined(separator: " ")
    }

    var body: some View {
        VStack(spacing: tvScaled(18)) {
            Text(L("EPG time shift")).font(.system(size: tvScaled(22), weight: .bold))
            Text(name).foregroundStyle(Theme.secondary)
            Text(valueText).font(.system(size: tvScaled(38), weight: .heavy).monospacedDigit())
            HStack(spacing: tvScaled(12)) {
                stepButton("−1 h", -60)
                stepButton("−15", -15)
                stepButton("+15", 15)
                stepButton("+1 h", 60)
            }
            Text(L("Shifts the guide times, for when the program guide is an hour or so off. Catch-up follows the corrected times."))
                .font(.system(size: tvScaled(13))).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
            HStack(spacing: tvScaled(14)) {
                NetflixButton(title: L("Reset"), icon: "arrow.counterclockwise", kind: .secondary) { minutes = 0 }
                NetflixButton(title: L("Save"), icon: "checkmark", kind: .accent) { save() }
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
            guard let sid = sourceID else { return }
            let rules = Build235Store.shared.shiftRules(source: sid)
            switch target.kind {
            case .channel(let c): minutes = rules.minutes(channel: c.id, group: c.group, tvgHours: c.tvgShift)
            case .group(let g): minutes = rules.groups[g] ?? 0
            }
        }
    }

    private func save() {
        if let sid = sourceID {
            switch target.kind {
            case .channel(let c): Build235Store.shared.setShift(source: sid, channel: c.id, minutes: minutes)
            case .group(let g): Build235Store.shared.setShift(source: sid, group: g, minutes: minutes)
            }
            _ = playlists.applyCustomizations()
        }
        dismiss()
    }

    private func stepButton(_ title: String, _ step: Int) -> some View {
        Button { minutes = Build235.Shift.clamp(minutes + step) } label: {
            Text(title).font(.system(size: tvScaled(16), weight: .bold).monospacedDigit())
                .frame(minWidth: tvScaled(56)).padding(.vertical, tvScaled(10))
                .background(Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: tvScaled(8)))
        }
        .plainTVButton()
    }
}
