import Foundation

/// Build 211: de splash en het inlogscherm tonen de echte covers van de 10 populairste films en 10 populairste series van
/// de week. De server (`splash-covers`, publiek, zonder login, TMDB-sleutel alleen daar) geeft de lijst; de app bewaart
/// hem lokaal (UserDefaults) en ververst hem hooguit eens per 24 uur. Fail-open: bij een fout blijft de oude lijst staan,
/// en zonder lijst vallen de schermen terug op covers uit je eigen bibliotheek.
enum SplashCovers211 {
    private static let key = "splash.top"
    private static let stampKey = "splash.top.at"
    static let maxAge: TimeInterval = 24 * 3600

    /// Antwoord van de server -> covers (eerst films, dan series, afwisselend), alleen https-URL's van image.tmdb.org.
    static func parse(_ data: Data) -> [URL] {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], o["ok"] as? Bool == true else { return [] }
        func list(_ k: String) -> [URL] {
            ((o[k] as? [[String: Any]]) ?? []).prefix(10).compactMap { item in
                guard let s = item["poster"] as? String, let u = URL(string: s), u.scheme == "https", u.host == "image.tmdb.org" else { return nil }
                return u
            }
        }
        let m = list("movies"), t = list("tv")
        var out: [URL] = []
        for i in 0..<max(m.count, t.count) {
            if i < m.count { out.append(m[i]) }
            if i < t.count { out.append(t[i]) }
        }
        return out.count >= 6 ? out : []
    }

    static func stored() -> [URL] {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).compactMap { URL(string: $0) }
    }

    static func isDue(now: Date = Date()) -> Bool {
        guard !stored().isEmpty, let at = UserDefaults.standard.object(forKey: stampKey) as? Date else { return true }
        return now.timeIntervalSince(at) > maxAge || at > now
    }

    /// Ophalen en bewaren. `timeout` is kort (de splash wacht er hooguit even op); bij een fout verandert er niets.
    @discardableResult
    static func refresh(timeout: TimeInterval = 5) async -> Bool {
        guard Secrets.accountsConfigured, let url = URL(string: Secrets.supabaseURL + "/functions/v1/splash-covers") else { return false }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue(Secrets.supabaseAnonKey, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout
        guard let (data, resp) = try? await URLSession(configuration: cfg).data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
        let urls = parse(data)
        guard !urls.isEmpty else { return false }
        UserDefaults.standard.set(urls.map(\.absoluteString), forKey: key)
        UserDefaults.standard.set(Date(), forKey: stampKey)
        return true
    }

    /// Bij het starten: alleen als de lijst oud is of ontbreekt; wacht niet (de app start gewoon door).
    static func refreshInBackground() {
        guard isDue() else { return }
        Task.detached(priority: .utility) { _ = await refresh() }
    }
}
