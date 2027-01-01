import Foundation
#if os(iOS) || os(tvOS)
import os
#endif

/// Build 149: het geheugen raakt op tijdens het bijwerken (heel grote server, vooral op Apple TV): netjes stoppen,
/// de vorige (bewaarde) lijst blijft staan.
struct ServerTooLargeError: LocalizedError {
    var errorDescription: String? { L("This server is very large. Hide categories you don't use and it will load faster.") }

    /// Bijna aan de geheugengrens van de app? (iOS/tvOS: wat het systeem de app nog geeft; macOS: nooit)
    static func nearLimit() -> Bool {
        #if os(iOS) || os(tvOS)
        let left = os_proc_available_memory()
        return left > 0 && left < 220 * 1_048_576
        #else
        return false
        #endif
    }
}

/// Xtream Codes player_api.php
struct XtreamClient {
    let server: String
    let username: String
    let password: String
    let preferHLS: Bool

    init(source: PlaylistSource, password: String) {
        var s = source.serverURL.trimmedSlash
        if !s.lowercased().hasPrefix("http") { s = "http://" + s }
        server = s; username = source.username; self.password = password; preferHLS = source.preferHLS
    }

    /// Build 149: login-adres (`player_api.php` zonder actie), voor de bereikbaarheidscheck in de diagnose
    func loginURL() -> URL? { api() }

    private func api(_ action: String? = nil, _ extra: [String: String] = [:]) -> URL? {
        var c = URLComponents(string: server + "/player_api.php")
        var q = [URLQueryItem(name: "username", value: username), URLQueryItem(name: "password", value: password)]
        if let action { q.append(URLQueryItem(name: "action", value: action)) }
        extra.forEach { q.append(URLQueryItem(name: $0, value: $1)) }
        c?.queryItems = q
        return c?.url
    }

    // MARK: DTO's

    struct AuthResponse: Decodable {
        struct UserInfo: Decodable {
            let auth: Flex?; let status: String?; let exp_date: Flex?; let max_connections: Flex?
            /// Lopende verbindingen volgens de provider (loopt vaak achter)
            let active_cons: Flex?
        }
        /// Build 178: tijdzone van de server (voor de terugkijk-URL)
        struct ServerInfo: Decodable { let timezone: String? }
        let user_info: UserInfo?
        let server_info: ServerInfo?
        private enum K: String, CodingKey { case user_info, server_info }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            user_info = try? c.decode(UserInfo.self, forKey: .user_info)
            server_info = try? c.decode(ServerInfo.self, forKey: .server_info)
        }
    }
    // Lijsten en velden worden tolerant gelezen: servers sturen tekst soms als getal (of andersom), lege
    // velden als [] of false, en één afwijkend item mag nooit de hele lijst (alle films/zenders/series) kosten.
    struct Cat: Decodable {
        let category_id: Flex; let category_name: String?
        private enum K: String, CodingKey { case category_id, category_name }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            category_id = try c.decode(Flex.self, forKey: .category_id)
            category_name = c.flexString(.category_name)
        }
    }
    struct Live: Decodable {
        let stream_id: Flex; let name: String?; let stream_icon: String?; let epg_channel_id: String?
        let category_id: Flex?; let num: Flex?; let tv_archive: Flex?; let tv_archive_duration: Flex?
        /// Build 171: "live" of "radio_streams"
        let stream_type: String?
        private enum K: String, CodingKey { case stream_id, name, stream_icon, epg_channel_id, category_id, num, tv_archive, tv_archive_duration, stream_type }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            stream_id = try c.decode(Flex.self, forKey: .stream_id)
            name = c.flexString(.name); stream_icon = c.flexString(.stream_icon); epg_channel_id = c.flexString(.epg_channel_id)
            category_id = try? c.decode(Flex.self, forKey: .category_id); num = try? c.decode(Flex.self, forKey: .num)
            tv_archive = try? c.decode(Flex.self, forKey: .tv_archive); tv_archive_duration = try? c.decode(Flex.self, forKey: .tv_archive_duration)
            stream_type = c.flexString(.stream_type)
        }
    }
    struct Vod: Decodable {
        let stream_id: Flex; let name: String?; let stream_icon: String?; let category_id: Flex?
        let container_extension: String?; let rating: Flex?; let added: Flex?; let year: Flex?; let tmdb: Int?
        private enum K: String, CodingKey { case stream_id, name, title, stream_icon, cover, category_id, container_extension, rating, added, year, tmdb, tmdb_id }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            stream_id = try c.decode(Flex.self, forKey: .stream_id)
            name = c.flexString(.name) ?? c.flexString(.title)
            stream_icon = c.flexString(.stream_icon) ?? c.flexString(.cover)
            category_id = try? c.decode(Flex.self, forKey: .category_id)
            container_extension = c.flexString(.container_extension).flatMap { $0.isEmpty ? nil : $0 }
            rating = try? c.decode(Flex.self, forKey: .rating); added = try? c.decode(Flex.self, forKey: .added)
            year = try? c.decode(Flex.self, forKey: .year)
            tmdb = ((try? c.decode(Flex.self, forKey: .tmdb)) ?? (try? c.decode(Flex.self, forKey: .tmdb_id)))?.int.flatMap { $0 > 0 ? $0 : nil }
        }
    }
    struct SeriesDTO: Decodable {
        let series_id: Flex; let name: String?; let cover: String?; let category_id: Flex?
        let plot: String?; let rating: Flex?; let releaseDate: String?; let year: Flex?; let tmdb: Int?
        /// Build 111: laatst bijgewerkt (Unix-tijd), voor "Nieuw toegevoegd"
        let last_modified: Flex?
        private enum K: String, CodingKey { case series_id, name, title, cover, category_id, plot, rating, releaseDate, release_date, year, tmdb, tmdb_id, last_modified }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            series_id = try c.decode(Flex.self, forKey: .series_id)
            name = c.flexString(.name) ?? c.flexString(.title); cover = c.flexString(.cover)
            category_id = try? c.decode(Flex.self, forKey: .category_id); plot = c.flexString(.plot)
            rating = try? c.decode(Flex.self, forKey: .rating)
            releaseDate = c.flexString(.releaseDate) ?? c.flexString(.release_date)
            year = try? c.decode(Flex.self, forKey: .year)
            tmdb = ((try? c.decode(Flex.self, forKey: .tmdb)) ?? (try? c.decode(Flex.self, forKey: .tmdb_id)))?.int.flatMap { $0 > 0 ? $0 : nil }
            last_modified = try? c.decode(Flex.self, forKey: .last_modified)
        }
    }
    /// Lijst waarin een kapot item wordt overgeslagen in plaats van de hele lijst te laten mislukken.
    struct LossyList<T: Decodable>: Decodable {
        let items: [T]
        private struct Item: Decodable {
            let value: T?
            init(from decoder: Decoder) throws { value = try? T(from: decoder) }
        }
        init(from decoder: Decoder) throws {
            // sommige servers sturen een object {"0": item, "1": item} in plaats van een lijst
            if let a = try? [Item](from: decoder) { items = a.compactMap(\.value) }
            else if let d = try? [String: Item](from: decoder) {
                items = d.sorted { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) }.compactMap { $0.value.value }
            } else { items = [] }
        }
    }
    /// get_series_info. Servers verschillen sterk: `episodes` kan een object per seizoen zijn ({"1":[…]}),
    /// een lijst met lijsten ([[…],[…]]), een platte lijst of leeg; `info` kan een object of een lege lijst zijn.
    /// Alles wordt daarom per veld tolerant gelezen: één afwijkend veld mag de hele serie niet laten mislukken.
    struct SeriesInfo: Decodable {
        struct Ep: Decodable {
            struct Info: Decodable {
                let movie_image: String?; let plot: String?; let duration_secs: Flex?
                let releasedate: String?; let air_date: String?; let rating: Flex?
                private enum K: String, CodingKey { case movie_image, plot, duration_secs, releasedate, air_date, rating, cover_big }
                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: K.self)
                    movie_image = (try? c.decode(Flex.self, forKey: .movie_image))?.string ?? (try? c.decode(Flex.self, forKey: .cover_big))?.string
                    plot = (try? c.decode(Flex.self, forKey: .plot))?.string
                    duration_secs = try? c.decode(Flex.self, forKey: .duration_secs)
                    releasedate = (try? c.decode(Flex.self, forKey: .releasedate))?.string
                    air_date = (try? c.decode(Flex.self, forKey: .air_date))?.string
                    rating = try? c.decode(Flex.self, forKey: .rating)
                }
            }
            let id: Flex; let episode_num: Flex?; let title: String?; let container_extension: String?
            let season: Flex?; let info: Info?
            private enum K: String, CodingKey { case id, stream_id, episode_num, title, name, container_extension, season, info }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: K.self)
                if let i = try? c.decode(Flex.self, forKey: .id), i.string != nil { id = i }
                else { id = try c.decode(Flex.self, forKey: .stream_id) }
                episode_num = try? c.decode(Flex.self, forKey: .episode_num)
                title = (try? c.decode(Flex.self, forKey: .title))?.string ?? (try? c.decode(Flex.self, forKey: .name))?.string
                container_extension = (try? c.decode(Flex.self, forKey: .container_extension))?.string
                season = try? c.decode(Flex.self, forKey: .season)
                info = try? c.decode(Info.self, forKey: .info)   // soms [] i.p.v. een object
            }
        }
        struct SInfo: Decodable {
            let name: String?; let cover: String?; let plot: String?; let cast: String?; let director: String?
            let genre: String?; let releaseDate: String?; let rating: Flex?; let backdrop_path: StringOrArray?
            let youtube_trailer: String?; let tmdb: Flex?; let episode_run_time: Flex?
            private enum K: String, CodingKey {
                case name, cover, plot, cast, director, genre, releaseDate, release_date, rating, backdrop_path, youtube_trailer, tmdb, tmdb_id, episode_run_time
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: K.self)
                func str(_ k: K) -> String? { (try? c.decode(Flex.self, forKey: k))?.string }
                name = str(.name); cover = str(.cover); plot = str(.plot); cast = str(.cast); director = str(.director)
                genre = str(.genre); releaseDate = str(.releaseDate) ?? str(.release_date)
                rating = try? c.decode(Flex.self, forKey: .rating)
                backdrop_path = try? c.decode(StringOrArray.self, forKey: .backdrop_path)
                youtube_trailer = str(.youtube_trailer)
                tmdb = (try? c.decode(Flex.self, forKey: .tmdb)) ?? (try? c.decode(Flex.self, forKey: .tmdb_id))
                episode_run_time = try? c.decode(Flex.self, forKey: .episode_run_time)
            }
        }
        /// Element dat mag mislukken zonder de rest mee te nemen.
        private struct Lossy<T: Decodable>: Decodable {
            let value: T?
            init(from decoder: Decoder) throws { value = try? T(from: decoder) }
        }
        let episodes: [String: [Ep]]?
        let info: SInfo?
        private enum K: String, CodingKey { case episodes, info }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            info = try? c.decode(SInfo.self, forKey: .info)
            if let d = try? c.decode([String: [Lossy<Ep>]].self, forKey: .episodes) {
                // {"1": [ep, ep], "2": [...]}
                episodes = d.mapValues { $0.compactMap(\.value) }
            } else if let d = try? c.decode([String: [String: Lossy<Ep>]].self, forKey: .episodes) {
                // {"1": {"0": ep, "1": ep}}
                episodes = d.mapValues { group in
                    group.sorted { a, b in (Int(a.key) ?? 0) < (Int(b.key) ?? 0) }.compactMap { pair in pair.value.value }
                }
            } else if let a = try? c.decode([[Lossy<Ep>]].self, forKey: .episodes) {
                // [[ep, ep], [ep]]: seizoen = veld "season" of de positie
                var out: [String: [Ep]] = [:]
                for (i, group) in a.enumerated() {
                    for e in group.compactMap(\.value) { out[e.season?.string ?? String(i + 1), default: []].append(e) }
                }
                episodes = out
            } else if let a = try? c.decode([Lossy<Ep>].self, forKey: .episodes) {
                // platte lijst [ep, ep, ...]
                var out: [String: [Ep]] = [:]
                for e in a.compactMap(\.value) { out[e.season?.string ?? "1", default: []].append(e) }
                episodes = out
            } else {
                episodes = nil
            }
        }
    }
    struct VodInfo: Decodable {
        struct Info: Decodable {
            let imdb_id: String?; let plot: String?; let rating: Flex?; let youtube_trailer: String?
            let tmdb_id: Flex?; let name: String?; let cover_big: String?; let movie_image: String?
            let backdrop_path: StringOrArray?; let director: String?; let cast: String?; let actors: String?
            let genre: String?; let releasedate: String?; let duration: String?; let duration_secs: Flex?
            let description: String?; let country: String?
            private enum K: String, CodingKey {
                case imdb_id, plot, rating, youtube_trailer, tmdb_id, tmdb, name, o_name, cover_big, movie_image, backdrop_path,
                     director, cast, actors, genre, releasedate, release_date, duration, duration_secs, description, country
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: K.self)
                imdb_id = c.flexString(.imdb_id); plot = c.flexString(.plot); rating = try? c.decode(Flex.self, forKey: .rating)
                youtube_trailer = c.flexString(.youtube_trailer)
                tmdb_id = (try? c.decode(Flex.self, forKey: .tmdb_id)) ?? (try? c.decode(Flex.self, forKey: .tmdb))
                name = c.flexString(.name) ?? c.flexString(.o_name); cover_big = c.flexString(.cover_big); movie_image = c.flexString(.movie_image)
                backdrop_path = try? c.decode(StringOrArray.self, forKey: .backdrop_path)
                director = c.flexString(.director); cast = c.flexString(.cast); actors = c.flexString(.actors); genre = c.flexString(.genre)
                releasedate = c.flexString(.releasedate) ?? c.flexString(.release_date); duration = c.flexString(.duration)
                duration_secs = try? c.decode(Flex.self, forKey: .duration_secs)
                description = c.flexString(.description); country = c.flexString(.country)
            }
        }
        let info: Info?
        private enum K: String, CodingKey { case info }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            info = try? c.decode(Info.self, forKey: .info)   // soms [] i.p.v. een object
        }
    }
    struct ShortEPG: Decodable {
        struct L: Decodable { let title: String?; let description: String?; let start_timestamp: Flex?; let stop_timestamp: Flex? }
        let epg_listings: [L]?
    }

    // MARK: Calls

    func authenticate() async throws {
        guard let u = api() else { throw HTTPError.badURL }
        let r = try await HTTP.json(AuthResponse.self, u)
        guard r.user_info?.auth?.int == 1 else { throw XtreamError.auth }
        if let c = ProviderConnections(r.user_info) { await ProviderLimit.store(c, server: server, username: username) }
        XtreamTimeZone178.store(r.server_info?.timezone, server: server, username: username)
        Build235ExpiryStore.note(expDate: r.user_info?.exp_date?.string, server: server, username: username)   // build 235
    }

    /// Verbindingslimiet van de provider (user_info.max_connections / active_cons), of nil als de server die niet
    /// meestuurt. Korte time-out: wordt alleen gebruikt om de juiste foutmelding te kiezen.
    func connections(timeout: TimeInterval = 6, fresh: Bool = false) async -> ProviderConnections? {
        guard let u = api() else { return nil }
        var req = URLRequest(url: u); req.timeoutInterval = timeout
        if fresh {   // build 221: verse controle, nooit uit een cache (ook niet van een tussenserver)
            req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        }
        guard let res = try? await HTTP.data(req), (200..<300).contains(res.1.statusCode),
              let r = try? JSONDecoder.lenient.decode(AuthResponse.self, from: res.0),
              let c = ProviderConnections(r.user_info) else { return nil }
        await ProviderLimit.store(c, server: server, username: username)
        Build235ExpiryStore.note(expDate: r.user_info?.exp_date?.string, server: server, username: username)   // build 235
        return c
    }

    func library(playlistID: UUID) async throws -> Library {
        try await libraryWithStatus(playlistID: playlistID).0
    }

    /// Build 147: catalogus plus de uitkomst per soort (zenders, films, series) voor de diagnose. Elke lijst wordt los
    /// opgehaald, met een ruime time-out (grote providers rekenen soms lang aan `get_series` voor het eerste byte komt)
    /// en één nieuwe poging; een fout bij series raakt films en zenders niet (en andersom).
    ///
    /// Build 148: eerst alles tegelijk ophalen (`onFetched` als dat klaar is), daarna de lijsten één voor één en in
    /// stukken inlezen (`JSONChunks`): nooit de hele lijst als tussenboom in het geheugen, de ruwe bytes van een lijst
    /// meteen weg na het inlezen, en de items per stuk meteen omgezet naar de lichte modellen.
    ///
    /// Build 151: `skip` (verborgen categorieën): die items worden niet als zender/film/serie ingelezen, alleen geteld per
    /// categorie en (films en series) als compacte rij voor het zoeken bewaard (`Library.skipped`), zoals Android en web.
    ///
    /// Build 225: met `check` krijgt elke download een SHA-256 (in de downloadtaak, buiten de hoofdthread). Zijn alle zes
    /// gelijk aan die van de vorige geslaagde import (en de handtekening ook), dan stopt dit met `CatalogUnchanged225`
    /// zonder iets in te lezen. Anders gaat het als vanouds verder; `beforeParse` loopt dan vóór het inlezen.
    func libraryWithStatus(playlistID: UUID, onFetched: (@Sendable () -> Void)? = nil,
                           skip: SkipFilter? = nil, check: CatalogCheck225? = nil,
                           beforeParse: (@Sendable () async -> Void)? = nil) async throws -> (Library, [FetchStatus.Entry]) {
        guard let lc = api("get_live_categories"), let ls = api("get_live_streams"),
              let vc = api("get_vod_categories"), let vs = api("get_vod_streams"),
              let sc = api("get_series_categories"), let ss = api("get_series") else { throw HTTPError.badURL }
        let jobs: [(String, URL, TimeInterval)] = [("lc", lc, 60), ("ls", ls, 120), ("vc", vc, 60), ("vs", vs, 180),
                                                   ("sc", sc, 60), ("ss", ss, 180)]
        let hashing = check != nil
        // (niet als tuple bewaren: de ruwe bytes moeten per lijst weg kunnen na het inlezen, zie `take`)
        var (got, fetchedHashes) = await withTaskGroup(of: (String, Data?, Error?, String?).self) { g -> ([String: (data: Data?, error: Error?)], [String: String]) in
            for (k, u, t) in jobs {
                g.addTask {
                    let r = await Self.download(u, timeout: t)
                    // build 225: vingerafdruk meteen in de downloadtaak (buiten de hoofdthread); alleen van een geslaagde download
                    let h: String? = (hashing && r.error == nil) ? r.data.map { Build225Hash.sha256Hex($0) } : nil
                    return (k, r.data, r.error, h)
                }
            }
            var out: [String: (data: Data?, error: Error?)] = [:]
            var hs: [String: String] = [:]
            for await (k, d, e, h) in g { out[k] = (d, e); if let h { hs[k] = h } }
            return (out, hs)
        }
        onFetched?()
        if let check {
            check.record(fetchedHashes)
            fetchedHashes = [:]
            try Task.checkCancellation()
            if check.unchanged(check.hashes) {
                got = [:]   // de ruwe bytes meteen vrijgeven
                throw CatalogUnchanged225()
            }
            await beforeParse?()
        }
        func take(_ k: String) -> (data: Data?, error: Error?) { got.removeValue(forKey: k) ?? (nil, nil) }
        func cats(_ k: String) -> [String: String] {
            let r = take(k)
            guard let d = r.data, let list = try? JSONDecoder.lenient.decode(LossyList<Cat>.self, from: d) else { return [:] }
            return Self.catMap(list.items)
        }
        let lcMap = cats("lc"), vcMap = cats("vc"), scMap = cats("sc")
        var lib = Library()
        /// Eén lijst in stukken inlezen; de bytes gaan daarna meteen weg (`take`)
        func read<T: Decodable>(_ k: String, _ t: T.Type, _ each: ([T]) -> Void) -> Error? {
            var r = take(k)
            guard let d = r.data else { return r.error }
            r.data = nil
            if JSONChunks.decode(t, from: d, chunk: 1500, decoder: JSONDecoder.lenient, each: each) == nil {
                // geen lijst: leeg (zoals `false` of `{}`), of geen JSON (bijv. een HTML-foutpagina)
                if (try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])) == nil, !d.isEmpty {
                    return HTTPError.decoding("")
                }
            }
            return nil
        }
        // build 149: per stuk het geheugen bewaken; bijna op = stoppen met de melding (niet wegvallen)
        var tooLarge = false
        func guardMemory() { if !tooLarge && ServerTooLargeError.nearLimit() { tooLarge = true } }
        // build 151: verborgen categorieën alleen tellen (en films/series als compacte zoekrij)
        let other = L("Other")
        let skipped = skip.map { _ in SkippedCatalog.Builder() }
        func group(_ id: Flex?, _ map: [String: String]) -> String { map[id?.string ?? ""] ?? other }
        let lErr = read("ls", Live.self) { chunk in
            guard !tooLarge else { return }
            if let skip, let skipped {
                let keep = chunk.filter { l in
                    let g = group(l.category_id, lcMap)
                    guard skip.skip(g) else { return true }
                    skipped.count(.live, g)
                    return false
                }
                lib.channels += mapLive(keep, lcMap)
            } else { lib.channels += mapLive(chunk, lcMap) }
            guardMemory()
        }
        try Task.checkCancellation()
        if tooLarge { throw ServerTooLargeError() }
        let vErr = read("vs", Vod.self) { chunk in
            guard !tooLarge else { return }
            if let skip, let skipped {
                let keep = chunk.filter { v in
                    let g = group(v.category_id, vcMap)
                    guard skip.skip(g) else { return true }
                    if let sid = v.stream_id.string {
                        skipped.add(.movie, id: "xv\(sid)", title: v.name ?? "", group: g, year: v.year?.int,
                                    poster: v.stream_icon, ext: v.container_extension, tmdb: v.tmdb)
                    } else { skipped.count(.movie, g) }
                    return false
                }
                lib.movies += mapVod(keep, vcMap)
            } else { lib.movies += mapVod(chunk, vcMap) }
            guardMemory()
        }
        try Task.checkCancellation()
        if tooLarge { throw ServerTooLargeError() }
        let sErr = read("ss", SeriesDTO.self) { chunk in
            guard !tooLarge else { return }
            if let skip, let skipped {
                let keep = chunk.filter { x in
                    let g = group(x.category_id, scMap)
                    guard skip.skip(g) else { return true }
                    if let sid = x.series_id.int {
                        skipped.add(.series, id: "xs\(sid)", title: x.name ?? "", group: g,
                                    year: x.year?.int ?? x.releaseDate.flatMap { Int($0.prefix(4)) }, poster: x.cover, tmdb: x.tmdb)
                    } else { skipped.count(.series, g) }
                    return false
                }
                lib.series += mapSeries(keep, scMap)
            } else { lib.series += mapSeries(chunk, scMap) }
            guardMemory()
        }
        if tooLarge { throw ServerTooLargeError() }
        lib.skipped = skipped?.finish()
        let now = Date().timeIntervalSince1970
        let sk = lib.skipped
        let status: [FetchStatus.Entry] = [
            .init(kind: .live, delivered: lErr == nil ? SkippedCatalog.delivered(loaded: lib.channels.count, sk, .live) : nil,
                  error: lErr.map(Self.fetchCode), at: now),
            .init(kind: .movie, delivered: vErr == nil ? SkippedCatalog.delivered(loaded: lib.movies.count, sk, .movie) : nil,
                  error: vErr.map(Self.fetchCode), at: now),
            .init(kind: .series, delivered: sErr == nil ? SkippedCatalog.delivered(loaded: lib.series.count, sk, .series) : nil,
                  error: sErr.map(Self.fetchCode), at: now),
        ]
        return (lib, status)
    }

    /// Eén lijst ophalen (zonder inlezen) met een eigen time-out en één nieuwe poging bij een fout (niet na annuleren).
    private static func download(_ url: URL, timeout: TimeInterval) async -> (data: Data?, error: Error?) {
        var last: Error?
        for attempt in 0..<2 {
            if Task.isCancelled { return (nil, CancellationError()) }
            do {
                var req = URLRequest(url: url)
                req.timeoutInterval = timeout
                let (d, h) = try await HTTP.data(req)
                guard (200..<300).contains(h.statusCode) else { throw HTTPError.status(h.statusCode, "") }
                return (d, nil)
            } catch {
                last = error
                if error is CancellationError || (error as? URLError)?.code == .cancelled { break }
                // inloggegevens of de lijst zelf zijn fout: opnieuw proberen helpt niet
                if case HTTPError.status(let c, _)? = error as? HTTPError, [401, 403, 404].contains(c) { break }
                if attempt == 0 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
            }
        }
        return (nil, last)
    }

    /// Korte foutcode zonder URL of tekst van de server (diagnose)
    static func fetchCode(_ error: Error) -> String {
        if let h = error as? HTTPError {
            switch h {
            case .badURL: return "bad_url"
            case .status(let c, _): return "http_\(c)"
            case .decoding: return "decode"
            }
        }
        return FetchStatus.code(error)
    }

    static func catMap(_ cats: [Cat]) -> [String: String] {
        Dictionary(cats.compactMap { c in c.category_id.string.map { ($0, c.category_name ?? L("Other")) } },
                   uniquingKeysWith: { a, _ in a })
    }

    /// Zet de (tolerant gelezen) lijsten om naar een Library. Ook gebruikt door "Bron controleren",
    /// zodat die precies telt wat de app zelf inleest.
    func makeLibrary(liveCats: [Cat], live: [Live], vodCats: [Cat], vod: [Vod], serCats: [Cat], series ser: [SeriesDTO]) -> Library {
        var lib = Library()
        lib.channels = mapLive(live, Self.catMap(liveCats))
        lib.movies = mapVod(vod, Self.catMap(vodCats))
        lib.series = mapSeries(ser, Self.catMap(serCats))
        return lib
    }

    func mapLive(_ live: [Live], _ lcMap: [String: String]) -> [Channel] {
        let liveExt = preferHLS ? "m3u8" : "ts"
        let other = L("Other")
        return live.compactMap { l in
            guard let sid = l.stream_id.string else { return nil }
            return Channel(id: "x\(sid)", name: l.name ?? "Channel", logo: l.stream_icon?.urlValue,
                           group: lcMap[l.category_id?.string ?? ""] ?? other,
                           streamURL: URL(string: "\(server)/live/\(username)/\(password)/\(sid).\(liveExt)"),
                           epgID: l.epg_channel_id.flatMap { $0.isEmpty ? nil : $0 },
                           number: l.num?.int,
                           catchupDays: Build178.xtreamDays(archive: l.tv_archive?.string, duration: l.tv_archive_duration?.string),
                           radio: Radio171.isRadio(streamType: l.stream_type) ? true : nil)
        }
    }

    func mapVod(_ vod: [Vod], _ vcMap: [String: String]) -> [Movie] {
        let other = L("Other")
        return vod.compactMap { v in
            guard let sid = v.stream_id.string else { return nil }
            let p = TitleCleaner.parse(v.name ?? "")
            return Movie(id: "xv\(sid)", title: p.title, year: v.year?.int ?? p.year, poster: v.stream_icon?.urlValue,
                         group: vcMap[v.category_id?.string ?? ""] ?? other,
                         streamURL: URL(string: "\(server)/movie/\(username)/\(password)/\(sid).\(v.container_extension ?? "mp4")"),
                         rating: v.rating?.double,
                         addedAt: v.added?.double.map { Date(timeIntervalSince1970: $0) },
                         xtreamVodID: Int(sid), tmdbID: v.tmdb)
        }
    }

    func mapSeries(_ ser: [SeriesDTO], _ scMap: [String: String]) -> [Series] {
        let other = L("Other")
        return ser.compactMap { s in
            guard let sid = s.series_id.int else { return nil }
            let p = TitleCleaner.parse(s.name ?? "")
            let y = s.year?.int ?? s.releaseDate.flatMap { Int($0.prefix(4)) } ?? p.year
            return Series(id: "xs\(sid)", title: p.title, year: y, poster: s.cover?.urlValue,
                          group: scMap[s.category_id?.string ?? ""] ?? other,
                          plot: s.plot, rating: s.rating?.double, xtreamSeriesID: sid, tmdbID: s.tmdb,
                          addedAt: s.last_modified?.double.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil })
        }
    }

    /// Build 151: een treffer uit de compacte zoekindex (verborgen categorie) als film, zoals `mapVod` hem maakt
    func movie(_ r: SkippedCatalog.Row, group: String) -> Movie? {
        guard r.k == .movie, r.i.hasPrefix("xv") else { return nil }
        let sid = String(r.i.dropFirst(2))
        let p = TitleCleaner.parse(r.t)
        return Movie(id: r.i, title: p.title, year: r.y ?? p.year, poster: r.p?.urlValue, group: group,
                     streamURL: URL(string: "\(server)/movie/\(username)/\(password)/\(sid).\(r.x ?? "mp4")"),
                     xtreamVodID: Int(sid), tmdbID: r.d)
    }

    /// Build 151: idem als serie (afleveringen worden bij openen opgehaald)
    func series(_ r: SkippedCatalog.Row, group: String) -> Series? {
        guard r.k == .series, r.i.hasPrefix("xs"), let sid = Int(r.i.dropFirst(2)) else { return nil }
        let p = TitleCleaner.parse(r.t)
        return Series(id: r.i, title: p.title, year: r.y ?? p.year, poster: r.p?.urlValue, group: group,
                      xtreamSeriesID: sid, tmdbID: r.d)
    }

    // MARK: Bron controleren

    /// Ruwe antwoord van de server (zonder decoderen), voor "Bron controleren".
    func rawData(_ action: String? = nil) async throws -> Data {
        guard let u = api(action) else { throw HTTPError.badURL }
        return try await HTTP.get(u)
    }

    /// Eén lijst zoals de server hem stuurt: het aantal elementen rechtstreeks uit de JSON geteld
    /// (los van het decoderen) en de items die Bingr er via dezelfde LossyList als `library()` uit leest.
    struct RawList<T: Decodable> {
        var serverCount: Int?
        var items: [T] = []
        var error: String?
    }

    func rawList<T: Decodable>(_ action: String, as type: T.Type) async -> RawList<T> {
        let data: Data
        do { data = try await rawData(action) } catch { return RawList(serverCount: nil, error: error.localizedDescription) }
        var out = RawList<T>(serverCount: nil)
        if data.isEmpty { out.serverCount = 0 }
        else if let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            if let a = obj as? [Any] { out.serverCount = a.count }
            else if let d = obj as? [String: Any] { out.serverCount = d.count }
            else { out.serverCount = 0 }    // false, null of een getal: geen lijst
        } else {
            out.error = L("The server did not send valid JSON")
        }
        out.items = (try? JSONDecoder.lenient.decode(LossyList<T>.self, from: data))?.items ?? []
        return out
    }

    func episodes(for series: Series) async throws -> [Episode] {
        guard let sid = series.xtreamSeriesID, let u = api("get_series_info", ["series_id": String(sid)]) else { return [] }
        let info = try await HTTP.json(SeriesInfo.self, u)
        var out: [Episode] = []
        var seen = Set<String>()
        for (seasonKey, eps) in info.episodes ?? [:] {
            for e in eps {
                guard let eid = e.id.string, seen.insert(eid).inserted else { continue }
                out.append(Episode(id: "xe\(eid)", seriesID: series.id,
                                   season: e.season?.int ?? Int(seasonKey) ?? 1,
                                   number: e.episode_num?.int ?? 0,
                                   title: e.title ?? L("Episode"),
                                   streamURL: URL(string: "\(server)/series/\(username)/\(password)/\(eid).\(e.container_extension ?? "mp4")"),
                                   still: e.info?.movie_image?.urlValue, plot: e.info?.plot,
                                   durationSeconds: e.info?.duration_secs?.int))
            }
        }
        return out.sorted { ($0.season, $0.number) < ($1.season, $1.number) }
    }

    func seriesInfo(_ seriesID: Int) async -> SeriesInfo? {
        guard let u = api("get_series_info", ["series_id": String(seriesID)]) else { return nil }
        return try? await HTTP.json(SeriesInfo.self, u)
    }

    func vodInfo(_ vodID: Int) async -> VodInfo.Info? {
        guard let u = api("get_vod_info", ["vod_id": String(vodID)]) else { return nil }
        return try? await HTTP.json(VodInfo.self, u).info
    }

    var xmltvURL: URL? {
        var c = URLComponents(string: server + "/xmltv.php")
        c?.queryItems = [URLQueryItem(name: "username", value: username), URLQueryItem(name: "password", value: password)]
        return c?.url
    }

    /// Catch-up / terugkijken (tv_archive). Build 178: de tijd in de tijdzone van de server (`server_info.timezone`;
    /// onbekend = die van het apparaat, zoals voorheen) en de duur naar boven afgerond.
    func catchupURL(channel: Channel, program: EPGProgram) -> URL? {
        guard channel.id.hasPrefix("x") else { return nil }
        let sid = String(channel.id.dropFirst())
        return URL(string: Build178.xtreamURL(server: server, user: username, pass: password, streamID: sid,
                                              start: program.start.timeIntervalSince1970, end: program.end.timeIntervalSince1970,
                                              timeZone: XtreamTimeZone178.zone(server: server, username: username)))
    }

    /// Build 178: de gids van één zender met archief (`get_simple_data_table`: ook programma's van vroeger, met
    /// `has_archive`). Leeg bij een fout.
    func archiveEPG(channel: Channel) async -> [EPGProgram] {
        guard channel.id.hasPrefix("x"), let u = api("get_simple_data_table", ["stream_id": String(channel.id.dropFirst())]) else { return [] }
        var req = URLRequest(url: u); req.timeoutInterval = 20
        guard let res = try? await HTTP.data(req), (200..<300).contains(res.1.statusCode) else { return [] }
        let key = channel.epgID ?? channel.id
        return Build178.simpleTable(res.0).map {
            EPGProgram(channelID: key, title: $0.title, description: $0.description,
                       start: Date(timeIntervalSince1970: $0.start), end: Date(timeIntervalSince1970: $0.end), archive: $0.archive)
        }
    }
}

/// Build 178: tijdzone van een Xtream-server (`server_info.timezone` bij het inloggen), bewaard per server en
/// gebruiker (alleen de naam van de tijdzone, gehasht als sleutel). Onbekend = de tijdzone van het apparaat.
enum XtreamTimeZone178 {
    private static let lock = NSLock()
    private static var memory: [String: String] = [:]
    private static func key(_ server: String, _ username: String) -> String { "xtream.tz.178." + stableHash(server + "|" + username) }

    static func store(_ name: String?, server: String, username: String) {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, TimeZone(identifier: name) != nil else { return }
        let k = key(server, username)
        lock.lock(); memory[k] = name; lock.unlock()
        UserDefaults.standard.set(name, forKey: k)
    }

    static func zone(server: String, username: String) -> TimeZone {
        let k = key(server, username)
        lock.lock(); let m = memory[k]; lock.unlock()
        let name = m ?? UserDefaults.standard.string(forKey: k)
        return name.flatMap { TimeZone(identifier: $0) } ?? .current
    }
}

/// Limiet van de IPTV-provider (Xtream). Staat los van de streamlimiet van Bingr (eigen telling op de server,
/// docs/ACCOUNT.md): die wordt hier nooit uit afgeleid. Alleen om bij een mislukte stream te kunnen zeggen dat de
/// provider vol zit, in plaats van een algemene fout. Niet vooraf blokkeren: `active` loopt bij providers achter.
struct ProviderConnections: Equatable {
    /// max_connections; 0 = onbekend of onbeperkt
    let max: Int
    /// active_cons
    let active: Int

    init?(_ u: XtreamClient.AuthResponse.UserInfo?) {
        guard let u, let m = u.max_connections?.int else { return nil }
        max = m; active = u.active_cons?.int ?? 0
    }

    /// Alle verbindingen van de provider in gebruik
    var atLimit: Bool { max > 0 && active >= max }

    /// Melding als het afspelen mislukt en de provider vol zit
    var message: String {
        max == 1
            ? L("Your IPTV subscription allows 1 connection at a time and it is in use. This is a limit of your provider, not of Bingr.")
            : L("Your IPTV subscription allows up to %d connections at the same time and they are all in use. This is a limit of your provider, not of Bingr.", max)
    }
}

/// Laatst bekende providerlimiet per server + gebruikersnaam (geheugen, niet bewaard).
@MainActor
enum ProviderLimit {
    private static var cache: [String: (ProviderConnections, Date)] = [:]

    static func store(_ c: ProviderConnections, server: String, username: String) {
        cache[server + "|" + username] = (c, Date())
    }

    static func cached(server: String, username: String) -> ProviderConnections? {
        cache[server + "|" + username]?.0
    }

    /// Vóór het afspelen: de limiet van de provider alvast (op de achtergrond) ophalen, alleen voor Xtream.
    static func prime(_ source: PlaylistSource?) {
        guard let s = source, s.kind == .xtream else { return }
        let x = XtreamClient(source: s, password: Keychain.get(s.passwordKey) ?? "")
        if let t = cache[x.server + "|" + x.username]?.1, Date().timeIntervalSince(t) < 60 { return }
        Task { _ = await x.connections() }
    }

    /// Na een mislukte stream: de providerlimiet opnieuw controleren. Geeft de melding als alle verbindingen van de
    /// provider in gebruik zijn, anders nil (dan blijft de gewone foutmelding staan). M3U e.d.: altijd nil.
    static func failureMessage(_ source: PlaylistSource?) async -> String? {
        guard let s = source, s.kind == .xtream else { return nil }
        let x = XtreamClient(source: s, password: Keychain.get(s.passwordKey) ?? "")
        let c = await x.connections() ?? cached(server: x.server, username: x.username)
        guard let c, c.atLimit else { return nil }
        return c.message + "\n\n" + tip
    }

    /// Tip onder de providermelding: een net gesloten verbinding telt bij de provider vaak nog even mee.
    static var tip: String {
        L("Stop the stream on your other device, or wait a moment: your provider sometimes only releases a connection you just closed after a minute.")
    }
}

enum XtreamError: LocalizedError {
    case auth
    var errorDescription: String? { L("Couldn't sign in to the server. Check the server, username and password.") }
}
