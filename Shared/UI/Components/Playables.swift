import SwiftUI

/// Bouwt afspeelbare items en combineert "bekeken"-status van Trakt + lokaal (iCloud).
@MainActor
enum Playables {
    static func movie(_ m: Movie, imdb: String?) -> PlayableItem {
        var p = PlayableItem(id: m.id, title: m.title, subtitle: m.year.map { String($0) }, url: m.streamURL, type: .movie,
                             imdbID: imdb, artwork: m.poster, stalkerCmd: m.stalkerCmd,
                             resumeAt: resume(m.id, imdb: imdb))
        if m.streamURL == nil, m.stalkerCmd == nil, let id = m.imdbID ?? imdb { p.stremio = "movie|\(id)" }
        p.sourceID = m.sourceID   // build 128: afspelen via de eigen server van de titel
        p.tmdbID = m.tmdbID ?? ContentLanguage.Facts.shared.tmdbID(m.id)   // build 154: ids.tmdb naar Trakt
        p.year = m.year
        applyLanguage(ContentLanguage.of(m), to: &p)
        return p
    }

    /// Taal van de titel meegeven aan de speler (automatische ondertitels) en de hervatpositie in seconden (build 59).
    private static func applyLanguage(_ l: ContentLanguage?, to p: inout PlayableItem) {
        p.audioLanguage = (l?.multi ?? false) ? nil : l?.audioBase
        p.burnedSubtitles = l?.subtitlesBase
        if p.resumeAt > 0.01, let e = CloudStore.shared.progress[p.id], e.position > 0,
           abs(e.fraction - p.resumeAt) < 0.001 { p.resumeSeconds = e.position }
    }

    static func episode(_ e: Episode, of s: Series, imdb: String?) -> PlayableItem {
        var p = PlayableItem(id: e.id, title: s.title,
                             subtitle: L("S%d:E%d · %@", e.season, e.number, cleanEpisodeTitle(e)),
                             url: e.streamURL, type: .episode, imdbID: imdb, season: e.season, episode: e.number,
                             artwork: e.still ?? s.poster, resumeAt: resume(e.id, imdb: nil))
        if e.streamURL == nil, e.id.hasPrefix("se") { p.stremio = "series|\(e.id.dropFirst(2))" }
        p.seriesID = s.id
        p.sourceID = s.sourceID ?? e.sourceID
        p.tmdbID = s.tmdbID ?? ContentLanguage.Facts.shared.tmdbID(s.id)   // build 154: de serie, voor ids.tmdb naar Trakt
        p.year = s.year
        applyLanguage(ContentLanguage.of(s), to: &p)
        // build 226: een aflevering van BingrTV
        if let u = Build228.videoUUID(fromEpisodeID: e.id) ?? Build226.uuid(fromID: s.id) {
            p.bingrTV = Build226.Tag(item: u, surface: "series"); BingrTVStore.applyResume(&p)   // build 228: de video van de aflevering
        }
        return p
    }

    static func channel(_ c: Channel, now: EPGProgram?) -> PlayableItem {
        var p = PlayableItem(id: c.id, title: c.name, subtitle: now?.title, url: c.streamURL, type: .live,
                             artwork: c.logo, stalkerCmd: c.stalkerCmd, channelID: c.id)
        p.sourceID = c.sourceID
        return p
    }

    static func resume(_ id: String, imdb: String?) -> Double {
        if let p = CloudStore.shared.progress[id]?.fraction { return p }
        return TraktSync.shared.playbackProgress(movie: imdb) ?? 0
    }

    /// Build 154: ook via de inhoudssleutels (tmdb, imdb, titel + jaar), dus ook als je het op een andere server keek
    static func isWatched(movie m: Movie, imdb: String?) -> Bool {
        TraktSync.shared.isWatched(movie: imdb) || Watched154.isWatched(movie: m, imdb: imdb)
    }

    static func isWatched(_ e: Episode, imdb: String?, series: Series? = nil) -> Bool {
        if let v = Build228.videoUUID(fromEpisodeID: e.id) { return BingrTVProfile.shared.isWatched(v) }   // build 229: uit het profiel
        return TraktSync.shared.isWatched(show: imdb, season: e.season, episode: e.number)
            || Watched154.isWatched(e, series: series, imdb: imdb)
    }

    /// Build 154: seriekaart "gezien" (`w:s:`: alle uitgezonden afleveringen gezien)
    static func isSeriesWatched(_ s: Series, imdb: String?) -> Bool { Watched154.isSeriesWatched(s, imdb: imdb) }

    /// Aantal bekeken afleveringen van een serie voor het label "N BEKEKEN" (build 75): Trakt (alleen het hoofdaccount;
    /// bij andere profielen is die leeg) samen met wat dit profiel in Bingr afvinkte of uitkeek, zonder dubbeltellingen.
    static func watchedEpisodeCount(_ s: Series, imdb: String?) -> Int {
        let store = CloudStore.shared
        if Build226.isOwnID(s.id) {   // build 229: BingrTV: gezien uit het profiel (niet via Trakt of inhoudssleutels)
            return s.episodes.filter { e in Build228.videoUUID(fromEpisodeID: e.id).map { BingrTVProfile.shared.isWatched($0) } ?? false }.count
        }
        var keys = TraktSync.shared.watchedEpisodeKeys(show: imdb)
        keys.formUnion(store.localWatchedEpisodes(series: s.id))
        keys.formUnion(Watched154.watchedEpisodeKeys(s, imdb: imdb))   // build 154: ook van andere servers
        // oudere markeringen op aflevering-id (van vóór de sleutel per serie)
        for e in s.episodes where store.localWatched.contains(e.id) { keys.insert("\(e.season)-\(e.number)") }
        return keys.count
    }

    static func cleanEpisodeTitle(_ e: Episode) -> String {
        if Build226.isOwnID(e.id) { return e.title }   // build 228: BingrTV: de eigen titel van de aflevering
        let parts = e.title.components(separatedBy: " - ")
        if parts.count >= 3, let last = parts.last, TitleCleaner.parse(last).season == nil {
            return CategoryName.display(last.trimmingCharacters(in: .whitespaces))   // build 153
        }
        let p = TitleCleaner.parse(e.title)
        return (p.season != nil || p.title.isEmpty) ? L("Episode %d", e.number) : p.title
    }
}
