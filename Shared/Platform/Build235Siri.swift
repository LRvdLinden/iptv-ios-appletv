import Foundation
#if !os(tvOS)
import AppIntents

// Build 235: Siri en Opdrachten (App Shortcuts) op iPhone, iPad en Mac:
//   "Zet {zender} aan in Bingr" / "Play {channel} in Bingr"  en  "Ga verder met kijken in Bingr" / "Continue watching in Bingr".
// De intents openen de app met de bestaande bingr://-links (live?channel=…, continue); de zenderlijst voor de keuze staat
// in de App Group (Build235Bridge). De Nederlandse zinnen staan in Shared/Resources/AppShortcuts.xcstrings.

struct Build235ChannelEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Channel"
    static var defaultQuery = Build235ChannelQuery()

    var id: String
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct Build235ChannelQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [Build235ChannelEntity] {
        let wanted = Set(identifiers)
        return Build235Shared.readChannels().filter { wanted.contains($0.id) }.map { Build235ChannelEntity(id: $0.id, name: $0.name) }
    }

    func entities(matching string: String) async throws -> [Build235ChannelEntity] {
        let q = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return try await suggestedEntities() }
        let hits = Build235Shared.readChannels().filter { $0.name.localizedCaseInsensitiveContains(q) }
        return hits.prefix(30).map { Build235ChannelEntity(id: $0.id, name: $0.name) }
    }

    func suggestedEntities() async throws -> [Build235ChannelEntity] {
        Build235Shared.readChannels().prefix(30).map { Build235ChannelEntity(id: $0.id, name: $0.name) }
    }
}

struct PlayChannelIntent235: AppIntent {
    static var title: LocalizedStringResource = "Play channel"
    static var openAppWhenRun: Bool = true

    @Parameter(title: "Channel")
    var channel: Build235ChannelEntity

    init() {}
    init(channel: Build235ChannelEntity) { self.channel = channel }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let url = URL(string: Build235Shared.channelLink(channel.id)) { PushService.shared.openLink(url) }
        return .result()
    }
}

struct ContinueWatchingIntent235: AppIntent {
    static var title: LocalizedStringResource = "Continue watching"
    static var openAppWhenRun: Bool = true

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        if let url = URL(string: Build235Shared.continueLink(key: nil)) { PushService.shared.openLink(url) }
        return .result()
    }
}

struct Build235Shortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayChannelIntent235(),
                    phrases: ["Play \(\.$channel) in \(.applicationName)", "Watch \(\.$channel) in \(.applicationName)"],
                    shortTitle: "Play channel", systemImageName: "play.tv")
        AppShortcut(intent: ContinueWatchingIntent235(),
                    phrases: ["Continue watching in \(.applicationName)", "Resume watching in \(.applicationName)"],
                    shortTitle: "Continue watching", systemImageName: "play.circle")
    }
}
#endif
