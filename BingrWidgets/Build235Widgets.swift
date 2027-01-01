import SwiftUI
import WidgetKit
#if os(iOS)
import UIKit
private typealias W235Image = UIImage
#else
import AppKit
private typealias W235Image = NSImage
#endif

// Build 235: de widgets "Verder kijken" en "Favoriete zenders" (klein en middel) op iPhone, iPad en Mac. De gegevens zet de
// app klaar in de App Group (Build235Store.swift → Build235Bridge); tikken opent de app via bingr://-links.

private let w235Red = Color(red: 0xE5 / 255, green: 0x09 / 255, blue: 0x14 / 255)

private enum W235Files {
    static func snapshot() -> Build235Shared.Snapshot? { Build235Shared.readSnapshot() }
    static func image(_ file: String?) -> W235Image? {
        guard let file, let dir = Build235Shared.directory else { return nil }
        return W235Image(contentsOfFile: dir.appendingPathComponent(file).path)
    }
}

private func w235Image(_ img: W235Image) -> Image {
    #if os(iOS)
    return Image(uiImage: img)
    #else
    return Image(nsImage: img)
    #endif
}

/// Teksten in de galerie (vóór de app iets heeft klaargezet); daarna komen ze uit de app
private enum W235Text {
    static var lang: String { String((Locale.preferredLanguages.first ?? "en").prefix(2)) }

    static var continueName: String {
        switch lang {
        case "nl": return "Verder kijken"
        case "de": return "Weiterschauen"
        case "fr": return "Reprendre la lecture"
        case "es": return "Seguir viendo"
        case "it": return "Continua a guardare"
        case "pt": return "Continuar a ver"
        case "tr": return "İzlemeye devam et"
        case "pl": return "Kontynuuj oglądanie"
        case "ar": return "متابعة المشاهدة"
        case "zh": return "继续观看"
        default: return "Continue watching"
        }
    }
    static var continueDesc: String {
        switch lang {
        case "nl": return "Ga verder waar je gebleven was."
        case "de": return "Mach dort weiter, wo du aufgehört hast."
        case "fr": return "Reprenez là où vous vous étiez arrêté."
        case "es": return "Sigue donde lo dejaste."
        case "it": return "Riprendi da dove avevi lasciato."
        case "pt": return "Continua onde ficaste."
        case "tr": return "Kaldığın yerden devam et."
        case "pl": return "Wróć do miejsca, w którym skończyłeś."
        case "ar": return "تابع من حيث توقفت."
        case "zh": return "从上次停下的地方继续。"
        default: return "Pick up where you left off."
        }
    }
    static var favoritesName: String {
        switch lang {
        case "nl": return "Favoriete zenders"
        case "de": return "Lieblingssender"
        case "fr": return "Chaînes favorites"
        case "es": return "Canales favoritos"
        case "it": return "Canali preferiti"
        case "pt": return "Canais favoritos"
        case "tr": return "Favori kanallar"
        case "pl": return "Ulubione kanały"
        case "ar": return "القنوات المفضلة"
        case "zh": return "收藏的频道"
        default: return "Favorite channels"
        }
    }
    static var favoritesDesc: String {
        switch lang {
        case "nl": return "Je favoriete zenders met één tik live."
        case "de": return "Deine Lieblingssender mit einem Tipp live."
        case "fr": return "Vos chaînes favorites en direct d'un geste."
        case "es": return "Tus canales favoritos en directo con un toque."
        case "it": return "I tuoi canali preferiti in diretta con un tocco."
        case "pt": return "Os teus canais favoritos em direto com um toque."
        case "tr": return "Favori kanalların tek dokunuşla canlı."
        case "pl": return "Ulubione kanały na żywo jednym dotknięciem."
        case "ar": return "قنواتك المفضلة مباشرة بنقرة واحدة."
        case "zh": return "一键直播你收藏的频道。"
        default: return "Your favorite channels live with one tap."
        }
    }
    static var emptyContinue: String {
        switch lang {
        case "nl": return "Nog niets om verder te kijken. Begin met kijken in Bingr."
        case "de": return "Noch nichts zum Weiterschauen. Starte etwas in Bingr."
        case "fr": return "Rien à reprendre pour l'instant. Commencez dans Bingr."
        case "es": return "Aún nada que seguir viendo. Empieza en Bingr."
        case "it": return "Ancora niente da riprendere. Inizia a guardare in Bingr."
        case "pt": return "Ainda nada para continuar. Começa a ver no Bingr."
        case "tr": return "Devam edilecek bir şey yok. Bingr'da izlemeye başla."
        case "pl": return "Nic do kontynuowania. Zacznij oglądać w Bingr."
        case "ar": return "لا شيء للمتابعة بعد. ابدأ المشاهدة في Bingr."
        case "zh": return "还没有可继续的内容。在 Bingr 中开始观看。"
        default: return "Nothing to continue yet. Start watching in Bingr."
        }
    }
    static var emptyFavorites: String {
        switch lang {
        case "nl": return "Nog geen favoriete zenders. Voeg ze toe in Bingr."
        case "de": return "Noch keine Lieblingssender. Füge sie in Bingr hinzu."
        case "fr": return "Pas encore de chaînes favorites. Ajoutez-en dans Bingr."
        case "es": return "Aún no hay canales favoritos. Añádelos en Bingr."
        case "it": return "Ancora nessun canale preferito. Aggiungili in Bingr."
        case "pt": return "Ainda sem canais favoritos. Adiciona-os no Bingr."
        case "tr": return "Henüz favori kanal yok. Bingr'da ekle."
        case "pl": return "Brak ulubionych kanałów. Dodaj je w Bingr."
        case "ar": return "لا توجد قنوات مفضلة بعد. أضفها في Bingr."
        case "zh": return "还没有收藏的频道。请在 Bingr 中添加。"
        default: return "No favorite channels yet. Add them in Bingr."
        }
    }
}

struct W235Entry: TimelineEntry {
    let date: Date
    let snapshot: Build235Shared.Snapshot?
}

struct W235Provider: TimelineProvider {
    func placeholder(in context: Context) -> W235Entry {
        let items = [Build235Shared.Item(id: "1", title: "Bingr", subtitle: nil, progress: 0.4, image: nil, link: "bingr://continue"),
                     Build235Shared.Item(id: "2", title: "Bingr", subtitle: nil, progress: 0.7, image: nil, link: "bingr://continue")]
        return W235Entry(date: Date(), snapshot: Build235Shared.Snapshot(continueItems: items, favorites: items))
    }
    func getSnapshot(in context: Context, completion: @escaping (W235Entry) -> Void) {
        completion(W235Entry(date: Date(), snapshot: W235Files.snapshot() ?? placeholder(in: context).snapshot))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<W235Entry>) -> Void) {
        // de app vraagt zelf om een nieuwe tijdlijn (WidgetCenter.reloadTimelines) als er iets verandert
        completion(Timeline(entries: [W235Entry(date: Date(), snapshot: W235Files.snapshot())], policy: .never))
    }
}

struct ContinueWidget235: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Build235Shared.continueKind, provider: W235Provider()) { entry in
            W235ListView(entry: entry, favorites: false)
                .containerBackground(for: .widget) { Color.black }
        }
        .configurationDisplayName(W235Text.continueName)
        .description(W235Text.continueDesc)
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct FavoritesWidget235: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Build235Shared.favoritesKind, provider: W235Provider()) { entry in
            W235ListView(entry: entry, favorites: true)
                .containerBackground(for: .widget) { Color.black }
        }
        .configurationDisplayName(W235Text.favoritesName)
        .description(W235Text.favoritesDesc)
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct W235ListView: View {
    let entry: W235Entry
    let favorites: Bool
    @Environment(\.widgetFamily) private var family

    private var items: [Build235Shared.Item] {
        guard let s = entry.snapshot else { return [] }
        return favorites ? s.favorites : s.continueItems
    }
    private var title: String {
        favorites ? (entry.snapshot?.text("favoritesTitle", W235Text.favoritesName) ?? W235Text.favoritesName)
                  : (entry.snapshot?.text("continueTitle", W235Text.continueName) ?? W235Text.continueName)
    }
    private var empty: String {
        favorites ? (entry.snapshot?.text("emptyFavorites", W235Text.emptyFavorites) ?? W235Text.emptyFavorites)
                  : (entry.snapshot?.text("emptyContinue", W235Text.emptyContinue) ?? W235Text.emptyContinue)
    }

    var body: some View {
        if items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                header
                Spacer(minLength: 0)
                Text(empty).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .widgetURL(URL(string: "bingr://continue"))
        } else if family == .systemMedium {
            VStack(alignment: .leading, spacing: 8) {
                header
                HStack(alignment: .top, spacing: 10) {
                    ForEach(Array(items.prefix(3)), id: \.id) { item in
                        Link(destination: URL(string: item.link) ?? URL(string: "bingr://continue")!) { tile(item, height: 78) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            let item = items[0]
            VStack(alignment: .leading, spacing: 6) {
                header
                tile(item, height: 70)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .widgetURL(URL(string: item.link))
        }
    }

    private var header: some View {
        HStack(spacing: 5) {
            Image(systemName: favorites ? "tv" : "play.circle.fill").font(.caption2.weight(.bold)).foregroundStyle(w235Red)
            Text(title).font(.caption2.weight(.bold)).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func tile(_ item: Build235Shared.Item, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ZStack {
                Color.white.opacity(0.12)
                if let img = W235Files.image(item.image) {
                    w235Image(img).resizable().scaledToFit().padding(favorites ? 6 : 0)
                } else {
                    Image(systemName: favorites ? "tv" : "film").foregroundStyle(.white.opacity(0.6))
                }
            }
            .frame(maxWidth: .infinity).frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            if let p = item.progress {
                ProgressView(value: min(max(p, 0), 1)).tint(w235Red).scaleEffect(x: 1, y: 0.6)
            }
            Text(item.title).font(.caption2.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
        }
    }
}
