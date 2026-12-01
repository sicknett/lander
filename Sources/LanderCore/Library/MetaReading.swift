import Foundation

/// Turns what addons and TMDB say about a title into Lander's `Title`, without losing what is
/// already known: a catalogue's short entry never wipes the fuller details read before.
public enum MetaReading {
    /// The first four-digit year in text like "1994", "2011–2019" or "2011-".
    public static func years(_ text: String?) -> (start: Int?, end: Int?) {
        guard let text else { return (nil, nil) }
        var found: [Int] = []
        var digits = ""
        for ch in text + " " {
            if ch.isNumber { digits.append(ch) } else {
                if digits.count == 4, let y = Int(digits), y > 1800, y < 2200 { found.append(y) }
                digits = ""
            }
        }
        return (found.first, found.count > 1 ? found[1] : nil)
    }

    /// Minutes from "142 min", "2h 22min", "1h", "45".
    public static func minutes(_ text: String?) -> Int? {
        guard let text = text?.lowercased(), !text.isEmpty else { return nil }
        var hours = 0, mins = 0, number = ""
        var sawUnit = false
        for ch in text + " " {
            if ch.isNumber { number.append(ch); continue }
            if ch == "h", let n = Int(number) { hours = n; number = ""; sawUnit = true; continue }
            if ch == "m", let n = Int(number) { mins = n; number = ""; sawUnit = true; continue }
            if !number.isEmpty, !sawUnit, ch == " " { mins = Int(number) ?? 0; number = "" }
        }
        let total = hours * 60 + mins
        return total > 0 ? total : nil
    }

    /// `yyyy-mm-dd` from an ISO date or date-time.
    public static func day(_ text: String?) -> String? {
        guard let text, text.count >= 10 else { return nil }
        let day = String(text.prefix(10))
        let parts = day.split(separator: "-")
        guard parts.count == 3, parts.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return nil }
        return day
    }

    /// The id a title should be filed under: its IMDb id when an addon gives one beside its own.
    public static func contentId(_ meta: Meta) -> String {
        if !ContentID.isIMDb(meta.id), let imdb = meta.imdbId, ContentID.isIMDb(imdb) { return imdb }
        return meta.id
    }

    /// A title made from, or brought up to date with, an addon's entry. `full` is true for a
    /// meta answer (believed over what is kept), false for a catalogue entry (fills gaps only).
    public static func merge(_ meta: Meta, into existing: Title?, full: Bool) -> Title {
        let cid = contentId(meta)
        let kind: ItemKind = meta.type == "series" ? .series : .movie
        let key = kind == .movie ? Title.movieKey(cid) : Title.seriesKey(cid)
        var t = existing ?? Title(key: key, kind: kind, contentId: cid, name: meta.name)
        func take<T>(_ path: WritableKeyPath<Title, T?>, _ value: T?) {
            guard let value else { return }
            if full || t[keyPath: path] == nil { t[keyPath: path] = value }
        }
        func takeList(_ path: WritableKeyPath<Title, [String]>, _ value: [String]?) {
            guard let value, !value.isEmpty else { return }
            if full || t[keyPath: path].isEmpty { t[keyPath: path] = value }
        }
        if full || t.name.isEmpty { t.name = meta.name }
        take(\.overview, meta.description.flatMap { $0.isEmpty ? nil : $0 })
        let y = years(meta.releaseInfo)
        take(\.year, y.start ?? years(meta.released).start)
        take(\.endYear, y.end)
        take(\.premiere, day(meta.released))
        take(\.rating, meta.imdbRating.flatMap(Double.init).flatMap { $0 > 0 ? $0 : nil })
        takeList(\.genres, meta.genres)
        take(\.runtimeMinutes, minutes(meta.runtime))
        takeList(\.cast, meta.cast.map { Array($0.prefix(30)) })
        takeList(\.directors, meta.director)
        takeList(\.writers, meta.writer)
        // Pictures already from TMDB are kept: they come in every size.
        if t.poster?.hasPrefix("tmdb:") != true { take(\.poster, meta.poster) }
        if t.backdrop?.hasPrefix("tmdb:") != true { take(\.backdrop, meta.background) }
        if t.logo?.hasPrefix("tmdb:") != true { take(\.logo, meta.logo) }
        if ContentID.isIMDb(cid) { t.imdb = cid }
        else if let imdb = meta.imdbId, ContentID.isIMDb(imdb) { t.imdb = imdb }
        if cid.hasPrefix("tmdb:"), let n = Int(ContentID.base(of: cid).dropFirst(5)) { t.tmdb = n }
        if kind == .series, let status = meta.status {
            let s = status.lowercased()
            t.status = s.contains("end") || s.contains("cancel") ? "Ended" : "Continuing"
        }
        return t
    }

    /// A show's seasons and aired episodes from its meta answer's videos.
    public static func episodes(of series: Title, videos: [Video], now: Date = Date()) -> (seasons: [Title], episodes: [Title]) {
        let today = ISO8601Day.string(now)
        var bySeason: [Int: [Video]] = [:]
        for v in videos {
            guard let s = v.season, let e = v.episode, s >= 0, e >= 0 else { continue }
            // Not yet aired: nothing could play it.
            if let released = day(v.released), released > today { continue }
            bySeason[s, default: []].append(v)
        }
        var seasons: [Title] = []
        var episodes: [Title] = []
        for (number, list) in bySeason.sorted(by: { $0.key < $1.key }) {
            var season = Title(key: Title.seasonKey(series.contentId, number), kind: .season, contentId: series.contentId,
                               name: number == 0 ? "Specials" : "Season \(number)", added: series.added)
            season.season = number
            season.seriesId = series.id
            season.seriesName = series.name
            season.imdb = series.imdb
            season.tmdb = series.tmdb
            var seen = Set<Int>()
            for v in list.sorted(by: { ($0.episode ?? 0) < ($1.episode ?? 0) }) {
                guard let e = v.episode, seen.insert(e).inserted else { continue }
                var ep = Title(key: Title.episodeKey(series.contentId, number, e), kind: .episode, contentId: v.id,
                               name: v.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Episode \(e)", added: series.added)
                ep.overview = v.overview.flatMap { $0.isEmpty ? nil : $0 }
                ep.premiere = day(v.released)
                ep.year = years(v.released).start
                ep.thumb = v.thumbnail
                ep.season = number
                ep.episode = e
                ep.seriesId = series.id
                ep.seriesName = series.name
                ep.seasonId = season.id
                ep.imdb = series.imdb
                ep.origin = series.origin
                episodes.append(ep)
            }
            seasons.append(season)
        }
        return (seasons, episodes)
    }

    /// Brings a film or show up to date with TMDB's details (TMDB's text and pictures are
    /// preferred: they come in every size and in the chosen language).
    public static func enrich(_ title: Title, with d: TMDBDetails, language: String) -> Title {
        var t = title
        t.tmdb = d.id
        if let o = d.overview, !o.isEmpty { t.overview = o }
        if let tag = d.tagline, !tag.isEmpty { t.tagline = tag }
        if let p = d.posterPath { t.poster = "tmdb:\(p)" }
        if let b = d.backdropPath { t.backdrop = "tmdb:\(b)" }
        if let l = d.logo(language: language) { t.logo = "tmdb:\(l)" }
        let genres = (d.genres ?? []).compactMap(\.name)
        if !genres.isEmpty { t.genres = genres }
        if let r = d.runtime, r > 0 { t.runtimeMinutes = r } else if let r = d.episodeRunTime?.first, r > 0, t.runtimeMinutes == nil { t.runtimeMinutes = r }
        if t.rating == nil, let v = d.voteAverage, v > 0 { t.rating = (v * 10).rounded() / 10 }
        if let c = d.certification { t.officialRating = c }
        if let day = day(d.releaseDate ?? d.firstAirDate) {
            t.premiere = day
            if t.year == nil { t.year = years(day).start }
        }
        let cast = (d.credits?.cast ?? []).sorted { ($0.order ?? 999) < ($1.order ?? 999) }.compactMap(\.name)
        if !cast.isEmpty { t.cast = Array(cast.prefix(30)) }
        let crew = d.credits?.crew ?? []
        let directors = crew.filter { $0.job == "Director" }.compactMap(\.name)
        if !directors.isEmpty { t.directors = directors }
        let writers = crew.filter { ["Screenplay", "Writer", "Story"].contains($0.job ?? "") }.compactMap(\.name)
        if !writers.isEmpty { t.writers = Array(Set(writers)).sorted() }
        if let imdb = d.externalIds?.imdbId ?? d.imdbId, ContentID.isIMDb(imdb), t.imdb == nil { t.imdb = imdb }
        if let tvdb = d.externalIds?.tvdbId { t.tvdb = tvdb }
        if t.kind == .series, let status = d.status {
            t.status = ["Ended", "Canceled", "Cancelled"].contains(status) ? "Ended" : "Continuing"
            if t.status == "Ended", let last = years(d.lastAirDate).start { t.endYear = last }
        }
        t.enriched = Date().timeIntervalSince1970
        return t
    }
}

/// Dates as Jellyfin writes them, and plain days.
public enum ISO8601Day {
    public static func string(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// `2014-11-05T00:00:00.0000000Z`, Jellyfin's own form.
    public static func jellyfin(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'0000Z'"
        return f.string(from: date)
    }

    public static func jellyfin(day: String) -> String { "\(day)T00:00:00.0000000Z" }
}
