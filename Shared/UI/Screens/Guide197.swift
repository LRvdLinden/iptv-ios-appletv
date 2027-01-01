import SwiftUI

// Build 197: onderdelen van de opgeruimde Live TV-gids (ontwerp: de Apple TV-mockups van Léon): een ronde menuknop en
// zoekknop in de kopregel, het menu met Alle zenders / Weergave / Ga naar, de "Nu"-chip en de programma-afbeelding.
// Kleuren en vormen zijn die van de app (zwart, witte actieve pil met zwarte tekst, rood, donkergrijze vakken).

/// Een rij in de categoriekeuze van het menu
struct GuideMenuItem197: Identifiable {
    let id: String
    let title: String
    let icon: String?
    /// Build 226: toon het BingrTV-logo in plaats van de titel
    var logo = false
}

/// Ronde knop in de kopregel (menu en zoeken); op de Apple TV met tv-lift bij focus
struct GuideRoundButton197: View {
    let symbol: String
    let label: String
    var on = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: tvScaled(18), weight: .semibold))
                .foregroundStyle(on ? Color.black : Color.white)
                .frame(width: tvScaled(44), height: tvScaled(44))
                .background(on ? Color.white : Color(hex: 0x1C1C1C), in: Circle())
        }
        .plainTVButton()
        .accessibilityLabel(label)
    }
}

/// Zoeken: een ronde knop die uitklapt tot een zoekveld (zoeken gaat door alle zenders, naam, nummer, groep en programma)
struct GuideSearch197: View {
    @Binding var text: String
    @Binding var open: Bool
    @FocusState private var focused: Bool

    var body: some View {
        if open || !text.trimmingCharacters(in: .whitespaces).isEmpty {
            HStack(spacing: tvScaled(8)) {
                Image(systemName: "magnifyingglass").font(.system(size: tvScaled(16), weight: .semibold)).foregroundStyle(Theme.secondary)
                TextField(L("Search channel or program"), text: $text)
                    .font(.system(size: tvScaled(15)))
                    .focused($focused)
                    #if !os(tvOS)
                    .textFieldStyle(.plain)
                    .submitLabel(.search)
                    #endif
                    .frame(width: tvScaled(170))
                Button { text = ""; open = false } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: tvScaled(18))).foregroundStyle(Theme.secondary)
                }
                .plainTVButton()
                .accessibilityLabel(L("Clear search"))
            }
            .padding(.horizontal, tvScaled(14)).frame(height: tvScaled(44))
            .background(Color(hex: 0x1C1C1C), in: Capsule())
            .onAppear { focused = true }
        } else {
            GuideRoundButton197(symbol: "magnifyingglass", label: L("Search")) { open = true }
        }
    }
}

/// De kleine "Nu"-chip (rode stip en "Nu") in plaats van een groot LIVE-blok dat het beeld bedekt
struct NuChip197: View {
    var body: some View {
        HStack(spacing: tvScaled(5)) {
            Circle().fill(Theme.red).frame(width: tvScaled(7), height: tvScaled(7))
            Text(L("Now")).font(.system(size: tvScaled(12), weight: .bold)).foregroundStyle(.white)
        }
        .padding(.horizontal, tvScaled(9)).padding(.vertical, tvScaled(4))
        .background(Color.black.opacity(0.62), in: Capsule())
    }
}

/// Focusrand (Apple TV): alleen zichtbaar als de knop waar dit in staat de focus heeft
struct FocusRing197: View {
    var radius: CGFloat = 12
    @Environment(\.tvFocused) private var focused
    var body: some View {
        RoundedRectangle(cornerRadius: radius).stroke(Color.white, lineWidth: focused ? 4 : 0)
    }
}

/// Lichte vulling achter een regel als hij de focus heeft (Apple TV)
struct FocusFill197: View {
    var radius: CGFloat = 10
    @Environment(\.tvFocused) private var focused
    var body: some View {
        RoundedRectangle(cornerRadius: radius).fill(Color.white.opacity(focused ? 0.14 : 0))
    }
}

/// De afbeelding van een programma (16:9, vult het vak). Zonder afbeelding, of als laden mislukt: het stilstaande beeld
/// van de zender, anders het zenderlogo op een donkere tegel in de kleur van de zender. Laadt lazy (alleen als hij in
/// beeld komt) via de beeldcache van de app.
struct ProgramArt197: View {
    let channel: Channel
    let program: EPGProgram?
    @State private var image: CGImage?
    @State private var failedURL: URL?
    /// Build 198: zonder afbeelding in de EPG een afbeelding via TMDB (zie ProgramArt198)
    /// Build 224: niet meer als `@ObservedObject` (dan tekende elke kaart bij elke nieuwe TMDB-afbeelding opnieuw);
    /// `tmdbURL` verandert alleen als er voor déze kaart iets bij komt.
    private let fallback = ProgramArt198.shared
    @State private var tmdbURL: URL?
    private let pixel = Build224.guideImagePixel(light: PlayerSettings.lightDevice)

    private var url: URL? {
        _ = tmdbURL
        return Build197.programImageURL(program?.image) ?? fallback.url(for: program)
    }

    var body: some View {
        Group {
            if let u = url, failedURL != u {
                Color(hex: 0x141414)
                    .overlay {
                        if let image {
                            Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                        }
                    }
                    .clipped()
                    .task(id: u) {
                        if let hit = ImagePipeline.shared.cached(u, maxPixel: pixel) { image = hit; return }
                        image = nil
                        let loaded = await ImagePipeline.shared.load(u, maxPixel: pixel)
                        guard !Task.isCancelled else { return }
                        if let loaded { image = loaded } else { failedURL = u }
                    }
            } else {
                GuideStillView(channel: channel, plainLogo: true)
            }
        }
        // build 198: elke minuut verspringt het Nu-programma; de afbeelding wordt alleen gezocht zolang de kaart in beeld is
        .onReceive(fallback.$version) { _ in
            let u = fallback.url(for: program)
            if u != tmdbURL { tmdbURL = u }
        }
        .task(id: program?.id) { fallback.want(program) }
        .onDisappear { fallback.drop(program) }
    }
}

/// Het menu achter de ronde menuknop: Zenders (de huidige categorie, met doorklik naar alle categorieën), Weergave
/// (Raster of Lijst) en Ga naar (Radio, Multiview). De categorieën zijn precies die van de categoriekeuze.
struct GuideMenu197: View {
    let groups: [GuideMenuItem197]
    /// nil tijdens zoeken (dan is geen categorie gekozen)
    let selected: String?
    let currentTitle: String
    let currentIcon: String?
    let gridOn: Bool
    let hasRadio: Bool
    let multiviewEnabled: Bool
    var pickGroup: (String) -> Void
    var setGrid: (Bool) -> Void
    var openRadio: () -> Void
    var openMultiview: () -> Void
    /// Build 235: EPG-tijdverschuiving voor de gekozen categorie (nil = niet beschikbaar)
    var openGroupShift: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var page: Page = .root
    private enum Page { case root, categories }

    var body: some View {
        Group {
            switch page {
            case .root: root
            case .categories: categories
            }
        }
        .padding(tvScaled(14))
        #if os(tvOS)
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(hex: 0x0D0D0D).ignoresSafeArea())
        .onExitCommand { if page == .categories { page = .root } else { dismiss() } }
        #else
        .frame(minWidth: 300, idealWidth: 340, maxWidth: 420)
        .background(Color(hex: 0x141414).ignoresSafeArea())
        .preferredColorScheme(.dark)
        #endif
    }

    private func header(_ s: String) -> some View {
        Text(s).font(.system(size: tvScaled(12), weight: .bold)).tracking(1.2)
            .foregroundStyle(Theme.secondary)
            .textCase(.uppercase)
            .padding(.horizontal, tvScaled(8)).padding(.top, tvScaled(10)).padding(.bottom, tvScaled(2))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ icon: String?, _ title: String, chevron: Bool = false, check: Bool = false, on: Bool = false,
                     enabled: Bool = true, logo: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: tvScaled(12)) {
                if let icon { Image(systemName: icon).font(.system(size: tvScaled(17), weight: .medium)).frame(width: tvScaled(26)) }
                else { Color.clear.frame(width: tvScaled(26), height: 1) }
                if logo { BingrTVLogo(height: tvScaled(20)) }
                else { Text(title).font(.system(size: tvScaled(17), weight: on ? .bold : .medium)).lineLimit(1) }
                Spacer(minLength: 0)
                if check { Image(systemName: "checkmark").font(.system(size: tvScaled(15), weight: .bold)) }
                if chevron { Image(systemName: "chevron.right").font(.system(size: tvScaled(14), weight: .bold)).foregroundStyle(Theme.secondary) }
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, tvScaled(12)).frame(height: tvScaled(44))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? Color(hex: 0x262626) : Color.clear, in: RoundedRectangle(cornerRadius: tvScaled(10)))
            .contentShape(Rectangle())
        }
        .plainTVButton()
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }

    private func segment(_ icon: String, _ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: tvScaled(8)) {
                Image(systemName: icon).font(.system(size: tvScaled(15), weight: .semibold))
                Text(title).font(.system(size: tvScaled(16), weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(on ? Color.black : Color.white)
            .frame(maxWidth: .infinity).frame(height: tvScaled(40))
            .background(on ? Color.white : Color.clear, in: RoundedRectangle(cornerRadius: tvScaled(9)))
            .contentShape(Rectangle())
        }
        .plainTVButton()
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var root: some View {
        VStack(alignment: .leading, spacing: tvScaled(4)) {
            header(L("Channels"))
            row(currentIcon ?? "tv", currentTitle, chevron: true) { page = .categories }
                .accessibilityLabel(L("Category") + ": " + currentTitle)
            header(L("Display"))
            HStack(spacing: tvScaled(4)) {
                segment("square.grid.2x2", L("Grid"), on: gridOn) { setGrid(true); dismiss() }
                segment("list.bullet", L("List"), on: !gridOn) { setGrid(false); dismiss() }
            }
            .padding(tvScaled(4))
            .background(Color(hex: 0x1C1C1C), in: RoundedRectangle(cornerRadius: tvScaled(12)))
            header(L("Go to"))
            if hasRadio {
                row("radio", L("Radio"), chevron: true) { openRadio(); dismiss() }
            }
            row("square.grid.2x2", "Multiview", chevron: true, enabled: multiviewEnabled) { openMultiview(); dismiss() }
            if let shift = openGroupShift {
                header(L("Guide"))
                row("clock.arrow.2.circlepath", L("EPG time shift for this category…"), chevron: true) { shift(); dismiss() }
            }
        }
    }

    private var categories: some View {
        VStack(alignment: .leading, spacing: tvScaled(8)) {
            HStack(spacing: tvScaled(10)) {
                Button { page = .root } label: {
                    Image(systemName: "chevron.left").font(.system(size: tvScaled(16), weight: .bold)).foregroundStyle(Color.white)
                        .frame(width: tvScaled(36), height: tvScaled(36)).background(Color(hex: 0x262626), in: Circle())
                }
                .plainTVButton()
                .accessibilityLabel(L("Back"))
                Text(L("Category")).font(.system(size: tvScaled(22), weight: .heavy))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: tvScaled(2)) {
                        ForEach(groups) { g in
                            row(g.icon, g.title, check: g.id == selected, on: g.id == selected, logo: g.logo) { pickGroup(g.id); dismiss() }
                                .id(g.id)
                        }
                    }
                }
                #if !os(tvOS)
                .frame(maxHeight: 440)
                #endif
                .onAppear { if let s = selected { proxy.scrollTo(s, anchor: .center) } }
            }
        }
    }
}
