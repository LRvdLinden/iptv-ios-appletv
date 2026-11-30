import Foundation
import CryptoKit

struct TraktTokens: Codable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var username: String?
}

struct TraktDeviceCode: Decodable {
    let device_code: String
    let user_code: String
    let verification_url: String
    let expires_in: Int
    let interval: Int
}

struct TraktIDs: Codable, Hashable { var trakt: Int?; var slug: String?; var imdb: String?; var tmdb: Int?; var tvdb: Int? }

/// Trakt API v2 — inloggen via koppelcode (werkt ook op Apple TV), daarna Bearer-token.
actor TraktClient {
    static let shared = TraktClient()
    private let base = URL(string: "https://api.trakt.tv")!
    private let tokenKey = "trakt.tokens"

    var tokens: TraktTokens? { Keychain.getCodable(TraktTokens.self, tokenKey) }
    var isLoggedIn: Bool { tokens != nil }

    // MARK: inloggen (device flow)

    /// Build 206: /oauth/* (device code/token, token + refresh, revoke) staat op auth.trakt.tv (developer.trakt.tv).
    /// api.trakt.tv is alleen een terugval als auth.trakt.tv niet bereikbaar is (netwerkfout of 5xx, nooit bij een 4xx
    /// zoals invalid_grant). Een eerder bewaarde of via de account binnengekomen host api.trakt.tv wint niet meer.
    static let oauthHosts = TraktOAuth.hosts
    static func allowedOAuthHost(_ v: String) -> String? { TraktOAuth.allowed(v) }
    /// User-Agent "Bingr/<versie>" op elke Trakt-aanroep
    static var userAgent: String {
        TraktOAuth.userAgent(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
    }

    /// POST naar /oauth/…: eerst auth.trakt.tv, alleen bij een netwerkfout of 5xx daarna api.trakt.tv.
    /// Geeft nil bij een netwerkfout op alle hosts. Het antwoord (ook de body van een fout) blijft bewaard voor de classificatie.
    private func oauthPost(_ path: String, _ body: [String: Any]) async throws -> (Data, HTTPURLResponse)? {
        var last: (Data, HTTPURLResponse)?
        for h in TraktOAuth.hosts {
            guard let host = URL(string: h) else { continue }
            let req = try oauthRequest(path, body, host: host)
            let res: (Data, HTTPURLResponse)?
            do { res = try await HTTP.data(req) }
            catch is CancellationError { throw CancellationError() }
            catch { res = nil }
            if let res { last = res }
            if !TraktOAuth.shouldFallback(status: res?.1.statusCode) { return res }
        }
        return last
    }
    /// PKCE-verifier voor deze koppelpoging (nieuwe Trakt-apps hebben geen client secret meer).
    private var verifier = ""

    /// Body met client_secret alleen als de app er (nog) een heeft.
    private func oauthBody(_ b: [String: Any]) -> [String: Any] {
        var b = b
        b["client_id"] = Secrets.traktClientID
        if Secrets.isSet(Secrets.traktClientSecret) { b["client_secret"] = Secrets.traktClientSecret }
        return b
    }

    private func oauthRequest(_ path: String, _ body: [String: Any], host: URL? = nil) throws -> URLRequest {
        var req = URLRequest(url: (host ?? URL(string: TraktOAuth.primary)!).appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("2", forHTTPHeaderField: "trakt-api-version")
        req.setValue(Secrets.traktClientID, forHTTPHeaderField: "trakt-api-key")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    private static func randomVerifier() -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return String((0..<64).map { _ in chars.randomElement()! })
    }
    private static func challenge(_ v: String) -> String {
        Data(SHA256.hash(data: Data(v.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    func startDeviceLogin() async throws -> TraktDeviceCode {
        verifier = Self.randomVerifier()
        let body: [String: Any] = ["client_id": Secrets.traktClientID,
                                   "code_challenge": Self.challenge(verifier), "code_challenge_method": "S256"]
        guard let (d, r) = try await oauthPost("/oauth/device/code", body) else { throw HTTPError.status(0, "Trakt") }
        if (200..<300).contains(r.statusCode), let c = try? JSONDecoder().decode(TraktDeviceCode.self, from: d) { return c }
        throw HTTPError.status(r.statusCode, "Trakt")
    }

    /// Pollt tot de gebruiker de code heeft bevestigd op trakt.tv/activate.
    func pollForToken(_ code: TraktDeviceCode) async throws -> TraktTokens {
        let deadline = Date().addingTimeInterval(TimeInterval(code.expires_in))
        var interval = UInt64(max(code.interval, 5))
        while Date() < deadline {
            try await Task.sleep(nanoseconds: interval * 1_000_000_000)
            // Netwerkfouten (bijv. "verbinding verbroken" terwijl je in Safari op trakt.tv/activate zit
            // en de app op de achtergrond staat) niet als fout behandelen: gewoon opnieuw proberen.
            guard let (d, r) = try await oauthPost("/oauth/device/token", oauthBody(["code": code.device_code, "code_verifier": verifier])) else {
                interval = max(interval, 3); continue
            }
            switch r.statusCode {
            case 200:
                let t = try JSONDecoder().decode(TokenResponse.self, from: d)
                var tok = t.tokens
                tok.username = try? await fetchUsername(tok.accessToken)
                Keychain.setCodable(tok, for: tokenKey)
                return tok
            case 400: continue                    // nog niet bevestigd
            case 429: interval += 1               // te snel
            case 404, 409, 410, 418: throw TraktError.denied(r.statusCode)
            default: continue
            }
        }
        throw TraktError.expired
    }

    func logout() {
        if let t = tokens {
            Task { _ = try? await self.oauthPost("/oauth/revoke", self.oauthBody(["token": t.accessToken])) }
        }
        Keychain.set(nil, for: tokenKey)
    }

    private struct TokenResponse: Decodable {
        let access_token: String, refresh_token: String, expires_in: Int, created_at: Int
        var tokens: TraktTokens {
            TraktTokens(accessToken: access_token, refreshToken: refresh_token,
                        expiresAt: Date(timeIntervalSince1970: TimeInterval(created_at + expires_in)))
        }
    }

    private func fetchUsername(_ token: String) async throws -> String? {
        struct S: Decodable { struct U: Decodable { let username: String? }; let user: U? }
        var r = URLRequest(url: base.appendingPathComponent("/users/settings"))
        headers(token).forEach { r.setValue($1, forHTTPHeaderField: $0) }
        let (d, _) = try await HTTP.data(r)
        return try JSONDecoder().decode(S.self, from: d).user?.username
    }

    /// Redirect-URI's zoals ze bij de Trakt-app geregistreerd kunnen zijn.
    static let redirectURIs = ["https://github.com/LRvdLinden/iptv-ios-appletv", "urn:ietf:wg:oauth:2.0:oob"]

    /// Tokens uit de Bingr-account zetten of wissen (StateSync), zonder intrekken bij Trakt.
    func store(_ t: TraktTokens?) {
        Keychain.setCodable(t, for: tokenKey)
    }

    /// Trakt-tokens zijn eenmalig bij verversen: eerst de account lezen (een ander apparaat kan al
    /// ververst hebben), daarna pas zelf verversen, en de nieuwe tokens meteen terugzetten in de account.
    /// Build 154 (docs/ACCOUNT.md, "Trakt"): verversen pas als het token minder dan 1 uur geldig is of na een 401
    /// (was: < 24 uur, dus bij elk verzoek); één verversing tegelijk per apparaat (single-flight); een mislukte
    /// verversing leest eerst `connections` opnieuw en neemt een nieuwer token over, en wist het token **nooit**
    /// (dus nooit `trakt: null` in het account). Alleen een bewuste uitlog wist het.
    private var refreshTask: Task<String, Error>?
    /// Laatste verversing mislukt (voor de diagnose; nooit het token zelf)
    private(set) var lastRefreshFailure: String?

    private func validToken(forceRefresh: Bool = false) async throws -> String {
        guard let t = tokens else { throw TraktError.notLoggedIn }
        guard forceRefresh || TraktTokenPolicy.needsRefresh(expiresAt: t.expiresAt) else { return t.accessToken }
        if let r = refreshTask { return try await r.value }
        let stale = t.accessToken
        let task = Task { () throws -> String in try await self.performRefresh(stale: stale, force: forceRefresh) }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    private func performRefresh(stale: String, force: Bool) async throws -> String {
        // eerst de account: een ander apparaat kan al ververst hebben
        await StateSync.beforeTraktRefresh()
        guard var t = tokens else { throw TraktError.notLoggedIn }
        if t.accessToken != stale, !TraktTokenPolicy.needsRefresh(expiresAt: t.expiresAt) { return t.accessToken }
        if !force, !TraktTokenPolicy.needsRefresh(expiresAt: t.expiresAt) { return t.accessToken }
        // Inloggen gaat met een apparaatcode (geen redirect). Bij verversen eist Trakt wel een
        // geregistreerde redirect-URI; we proberen de veilige https-variant en de oude "oob".
        // build 173: per poging de status (nil = netwerkfout), om "opnieuw inloggen" van "later opnieuw" te scheiden
        // build 206: ook de body van de fout (invalid_grant / "session not found") voor de classificatie
        var statuses: [Int?] = []
        var sessionGone = false
        for redirect in Self.redirectURIs {
            let res = try await oauthPost("/oauth/token", oauthBody([
                "refresh_token": t.refreshToken, "redirect_uri": redirect, "grant_type": "refresh_token"]))
            guard let (d, r) = res else { statuses.append(nil); continue }
            statuses.append(r.statusCode)
            if r.statusCode == 200, let n = try? JSONDecoder().decode(TokenResponse.self, from: d) {
                let user = t.username; t = n.tokens; t.username = user
                Keychain.setCodable(t, for: tokenKey)
                lastRefreshFailure = nil
                await StateSync.traktTokensRefreshed()
                Task { @MainActor in TraktSync.shared.tokenRefreshed() }
                return t.accessToken
            }
            // refresh-token van vóór de Trakt-authenticatiemigratie: een andere redirect-URI helpt niet
            if TraktOAuth.isSessionGone(status: r.statusCode, body: d) { sessionGone = true; break }
        }
        // mislukt: de account opnieuw lezen en een nieuwer token overnemen; anders het huidige houden (nooit wissen)
        await StateSync.beforeTraktRefresh()
        lastRefreshFailure = ISO8601DateFormatter().string(from: Date())
        if let latest = tokens,
           TraktTokenPolicy.afterFailedRefresh(local: (access: t.accessToken, expiresAt: t.expiresAt),
                                               account: (access: latest.accessToken, expiresAt: latest.expiresAt)) == .adopt {
            return latest.accessToken
        }
        if sessionGone {
            await AccountService.shared.traktReport("refresh_invalid_grant")   // alleen een teller, geen gegevens
            throw TraktError.reauthRequired
        }
        if t.expiresAt > Date() { return t.accessToken }
        // build 173: weigert Trakt het refresh-token (400/401 invalid_grant), dan helpt alleen opnieuw inloggen
        if TraktHealth173.refreshFailure(statuses: statuses) == .reauth {
            await AccountService.shared.traktReport("refresh_invalid_grant")   // build 205: alleen een teller, geen gegevens
            throw TraktError.reauthRequired
        }
        throw TraktError.refreshFailed
    }

    // MARK: requests

    private func headers(_ token: String?) -> [String: String] {
        var h = ["Content-Type": "application/json", "trakt-api-version": "2", "trakt-api-key": Secrets.traktClientID,
                 "User-Agent": Self.userAgent]
        if let token { h["Authorization"] = "Bearer \(token)" }
        return h
    }

    /// Verzoek met token; bij een 401 één keer verversen en het verzoek opnieuw doen. 429 → `TraktError.rateLimited`.
    private func send(_ base: URLRequest, auth: Bool) async throws -> (Data, HTTPURLResponse) {
        var r = base
        var token: String?
        if auth { token = try await validToken() }
        headers(token).forEach { r.setValue($1, forHTTPHeaderField: $0) }
        var (d, h) = try await HTTP.data(r)
        if auth, h.statusCode == 401 {
            token = try await validToken(forceRefresh: true)
            headers(token).forEach { r.setValue($1, forHTTPHeaderField: $0) }
            (d, h) = try await HTTP.data(r)
        }
        if h.statusCode == 429 {
            throw TraktError.rateLimited(TraktBackoff.retryAfter(h.value(forHTTPHeaderField: "Retry-After")))
        }
        // build 173: ook na verversen nog 401 (of 403): de koppeling is niet meer geldig; 423: account vergrendeld
        if auth {
            switch h.statusCode {
            case 401, 403: throw TraktError.reauthRequired
            case 423: throw TraktError.locked
            default: break
            }
        }
        return (d, h)
    }

    func get<T: Decodable>(_ path: String, query: [String: String] = [:], auth: Bool = true) async throws -> T {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0, value: $1) } }
        let (d, h) = try await send(URLRequest(url: c.url!), auth: auth)
        guard (200..<300).contains(h.statusCode) else { throw HTTPError.status(h.statusCode, "Trakt") }
        return try JSONDecoder.lenient.decode(T.self, from: d)
    }

    /// Build 206: ruwe GET (voor de publieke ratings-endpoints, zonder token met `auth: false`). 429 → `TraktError.rateLimited`.
    func getRaw(_ path: String, query: [String: String] = [:], auth: Bool = false) async throws -> Data {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0, value: $1) } }
        let (d, h) = try await send(URLRequest(url: c.url!), auth: auth)
        guard (200..<300).contains(h.statusCode) else { throw HTTPError.status(h.statusCode, "Trakt") }
        return d
    }

    /// Trakt staat één POST per seconde toe (per gebruiker): scrobble start/stop en de wachtrij kort na elkaar gaven een 429.
    private var nextPostAt = Date.distantPast
    private func waitForPostSlot() async {
        let now = Date()
        let slot = max(now, nextPostAt)
        nextPostAt = slot.addingTimeInterval(1.05)
        let wait = slot.timeIntervalSince(now)
        if wait > 0.01 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
    }

    @discardableResult
    func postRaw(_ path: String, body: Any, auth: Bool = true) async throws -> Data {
        await waitForPostSlot()
        var r = URLRequest(url: base.appendingPathComponent(path))
        r.httpMethod = "POST"
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (d, h) = try await send(r, auth: auth)
        guard (200..<300).contains(h.statusCode) || h.statusCode == 409 else {
            throw HTTPError.status(h.statusCode, "Trakt")
        }
        return d
    }

    func delete(_ path: String) async throws {
        var r = URLRequest(url: base.appendingPathComponent(path))
        r.httpMethod = "DELETE"
        _ = try await send(r, auth: true)
    }

    func post<T: Decodable>(_ path: String, body: Any, auth: Bool = true) async throws -> T {
        let d = try await postRaw(path, body: body, auth: auth)
        return try JSONDecoder.lenient.decode(T.self, from: d)
    }
}

enum TraktError: LocalizedError {
    case notLoggedIn, expired, denied(Int)
    /// Build 154: verversen mislukt en het token is verlopen (het blijft bewaard; opnieuw proberen of opnieuw koppelen)
    case refreshFailed
    /// Build 154: 429, met `Retry-After` in seconden
    case rateLimited(Double?)
    /// Build 173: Trakt weigert het token blijvend (opnieuw inloggen nodig)
    case reauthRequired
    /// Build 173: 423, het Trakt-account is vergrendeld
    case locked
    var errorDescription: String? {
        switch self {
        case .reauthRequired: return L("Link with Trakt again")
        case .locked: return L("Your Trakt account is locked. Check trakt.tv.")
        case .refreshFailed: return L("Trakt: could not connect")
        case .rateLimited: return L("Trakt: could not connect")
        case .notLoggedIn: return L("Not signed in to Trakt.")
        case .expired: return L("The code has expired. Please try again.")
        case .denied(let c): return L("Trakt refused the connection (%d).", c)
        }
    }
}
