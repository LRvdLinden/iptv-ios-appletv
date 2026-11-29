import Foundation
import Combine
#if canImport(UIKit)
import UIKit
#endif

/// Build 201: update-popup. `app-update` (publiek, zonder login) zegt of deze build te oud is. Fail-open: bij een
/// netwerkfout, time-out (5 s), 5xx of ongeldige JSON komt er nooit een popup. Logica in `Build201` (parseUpdate e.a.).
@MainActor
final class AppUpdate201: ObservableObject {
    static let shared = AppUpdate201()

    /// true = blokkerende popup tot de app bijgewerkt is
    @Published private(set) var required = false
    @Published private(set) var link = Build201.updateLink(nil)

    private var lastCheck: Date?
    private var running = false

    private init() {}

    static var build: Int {
        Int((Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "") ?? 0
    }

    static var platform: String {
        #if os(tvOS)
        return Build201.updatePlatform(tvOS: true, macOS: false, pad: false)
        #elseif os(macOS)
        return Build201.updatePlatform(tvOS: false, macOS: true, pad: false)
        #else
        return Build201.updatePlatform(tvOS: false, macOS: false, pad: UIDevice.current.userInterfaceIdiom == .pad)
        #endif
    }

    /// Kan dit platform een link openen (de App Store)? Apple TV niet.
    static var canOpenLink: Bool {
        #if os(tvOS)
        return false
        #else
        return true
        #endif
    }

    /// Controleren (bij het starten en bij terugkeer naar de voorgrond, hooguit eens per uur). Blokkeert niets.
    func check(force: Bool = false) async {
        guard !running, force || Build201.updateCheckDue(last: lastCheck, now: Date()) else { return }
        guard Secrets.accountsConfigured, let url = URL(string: Secrets.supabaseURL + "/functions/v1/app-update") else { return }
        running = true
        defer { running = false }
        let build = Self.build
        var req = URLRequest(url: url, timeoutInterval: 5)
        req.httpMethod = "POST"
        req.setValue(Secrets.supabaseAnonKey, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["platform": Self.platform, "build": build])
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5
        cfg.timeoutIntervalForResource = 5
        let session = URLSession(configuration: cfg)
        do {
            let (data, resp) = try await session.data(for: req)
            lastCheck = Date()
            let status = (resp as? HTTPURLResponse)?.statusCode
            let c = Build201.parseUpdate(status: status, data: data)
            let need = Build201.updateRequired(c, build: build)
            if need { link = Build201.updateLink(c?.url) }
            if required != need { required = need }
        } catch {
            // fail-open: een bestaande popup blijft staan tot een geldig antwoord zegt dat het niet meer hoeft; geen nieuwe
        }
    }
}
