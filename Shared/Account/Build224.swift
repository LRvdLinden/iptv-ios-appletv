import Foundation

/// Build 224 (1.1.8): zuivere logica (alleen Foundation; getest in de zelftest) voor
/// 1) de serverlijst in het profielmenu en
/// 2) de lichte Live TV-modus op Apple TV HD (AppleTV5,3) en, vanaf build 225, Apple TV 4K 1e generatie (AppleTV6,2): standaard geen live voorbeeld in de gids, het voorbeeld
///    start pas na 2,5 s stilstaan, en kleinere plaatjes in de gids. De layout verandert nergens.
enum Build224 {
    // MARK: serverlijst in het profielmenu

    /// Serverlijst in het profielmenu: alleen bij 2 of meer servers, en niet in een kinderprofiel (zoals "Servers vernieuwen").
    static func showsServerList(serverCount: Int, kids: Bool) -> Bool { serverCount >= 2 && !kids }

    /// Een tik op een server wisselt alleen als het een andere is dan de actieve (zoals Instellingen > Servers).
    static func shouldSwitch(tapped: UUID, active: UUID?) -> Bool { tapped != active }

    // MARK: lichte modus (Apple TV HD)

    /// Modellen met de lichte modus (`hw.machine`): Apple TV HD (AppleTV5,3) en, vanaf build 225, Apple TV 4K
    /// 1e generatie (AppleTV6,2, A1842). Andere modellen blijven ongemoeid.
    static let lightModels: Set<String> = ["AppleTV5,3", "AppleTV6,2"]

    static func isLightModel(_ identifier: String) -> Bool {
        lightModels.contains(identifier.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Op het lichte model start het voorbeeld pas na zo lang stilstaan (seconden).
    static let lightPreviewDelay: Double = 2.5

    /// Wachttijd voor het voorbeeld: op het lichte model minstens `lightPreviewDelay`; 0 (direct, na een tik) blijft 0.
    static func previewDelay(base: Double, light: Bool) -> Double {
        guard light, base > 0 else { return base }
        return max(base, lightPreviewDelay)
    }

    /// Grootste zijde (pixels) van programma-afbeeldingen in de gids: 480 normaal, 320 op het lichte model.
    static func guideImagePixel(light: Bool) -> Int { light ? 320 : 480 }

    /// Moet een binnenkomende gids-keuze uit de account worden overgenomen? Op het lichte model zonder eigen keuze
    /// telt de standaard van andere apparaten ("Alleen wifi") niet als keuze; een andere waarde wel.
    static func acceptsSyncedMode(light: Bool, hasOwnChoice: Bool, incoming: GuidePreviewMode164) -> Bool {
        guard light, !hasOwnChoice else { return true }
        return incoming != .wifi
    }

    /// Moet dit apparaat zijn gids-keuze naar de account sturen? Niet als het lichte model nog niets koos
    /// (anders verspreidt de lichte standaard "Nooit" zich naar andere apparaten).
    static func sendsModeToAccount(light: Bool, hasOwnChoice: Bool) -> Bool { !light || hasOwnChoice }

    /// Staat het vak naast de zenderlijst (Apple TV, lijstweergave) er nog? Altijd bij een voorbeeld; op het lichte model
    /// ook bij de standaard "Nooit" (dan met het stilstaande beeld of logo), niet bij een bewuste keuze voor Nooit.
    static func showsPreviewPane(mode: GuidePreviewMode164, light: Bool, hasOwnChoice: Bool) -> Bool {
        mode != .never || (light && !hasOwnChoice)
    }

    /// Zonder live voorbeeld toch de gekozen zender in het vak tonen (logo)? Alleen op het lichte model, zonder eigen keuze Nooit.
    static func showsStillInPane(light: Bool, hasOwnChoice: Bool) -> Bool { light && !hasOwnChoice }
}
