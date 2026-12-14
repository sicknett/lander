import Foundation

public struct LanderError: Error, CustomStringConvertible, Sendable {
    public let message: String
    public let status: Int
    public init(_ message: String, status: Int = 400) {
        self.message = message
        self.status = status
    }
    public var description: String { message }
}

/// Everything Lander knows about its titles, kept in memory (a few thousand titles is a few
/// megabytes) and in the database. Libraries are read from their catalogues in the background
/// and kept, so browsing never waits on an addon; a show's seasons and episodes are read once
/// and then refreshed in the background too.
public actor Catalog {
    let store: Store
    let addonClient: AddonClient
    let tmdb: TMDB
    let log: LanderLog

    /// Films, shows and seasons. Episodes (by far the most) stay in the database and are read a
    /// show at a time, so memory stays small however large the libraries are.
    private var titles: [String: Title] = [:]
    /// A show's seasons, and a season's episodes, in order (ids only, for every show).
    private var children: [String: [String]] = [:]
    /// The episodes of the shows used lately, by show.
    private var episodeCache: [String: [String: Title]] = [:]
    private var cacheOrder: [String] = []
    private static let cachedShows = 48
    private var libraries: [LibraryInfo] = []
    private var libraryItems: [String: [String]] = [:]
    private var installed: [InstalledAddon] = []
    private var detailing: [String: Task<Void, Never>] = [:]
    private var refreshing: Task<Void, Never>?

    /// How long a show's episode list is believed before it is read again.
    public var seriesFreshFor: TimeInterval = 12 * 3600
    /// How long a request for a season or episode that a stale list does not hold waits for the
    /// list to be read again, before answering from the stale one.
    public var staleWait: TimeInterval = 8
    /// How long an id nobody could describe is not asked about again; and when the asking failed
    /// (an addon or TMDB timed out or could not be reached) rather than answered "unknown".
    public static let missFor: TimeInterval = 600
    public static let failedMissFor: TimeInterval = 45
    /// On-demand shows (not in any library) read again with the libraries, at most this many.
    public static let onDemandRefreshMost = 300
    /// How long between background reads of every library.
    public var refreshEvery: TimeInterval = 6 * 3600

    public init(store: Store, addonClient: AddonClient = .shared, tmdb: TMDB, log: LanderLog) {
        self.store = store
        self.addonClient = addonClient
        self.tmdb = tmdb
        self.log = log
        let all = store.titlesExceptEpisodes()
        var titles: [String: Title] = [:]
        for t in all { titles[t.id] = t }
        self.titles = titles
        var owners: [String: String] = [:]
        for t in all where t.kind == .movie || t.kind == .series { owners[Trailers.itemId(for: t)] = t.id }
        self.trailerOwners = owners
        var children = Self.makeChildren(all)
        for (season, episodes) in store.episodeIndex() { children[season] = episodes }
        self.children = children
        self.libraries = store.libraries()
        self.libraryItems = store.libraryItems()
        self.installed = store.addons()
    }

    private static func makeChildren(_ all: [Title]) -> [String: [String]] {
        var children: [String: [Title]] = [:]
        for t in all {
            switch t.kind {
            case .season: if let s = t.seriesId { children[s, default: []].append(t) }
            case .episode: if let s = t.seasonId { children[s, default: []].append(t) }
            default: break
            }
        }
        return children.mapValues { list in
            list.sorted { ($0.season ?? 0, $0.episode ?? 0) < ($1.season ?? 0, $1.episode ?? 0) }.map(\.id)
        }
    }

    // MARK: - Addons

    public func addons() -> [InstalledAddon] { installed }

    public func enabledAddons(_ resource: Resource, type: String, id: String?) -> [InstalledAddon] {
        installed.filter { $0.answers(resource, type: type, id: id) }
    }

    /// Cinemeta, built in: the metadata source used when no installed addon describes a title, so
    /// a Lander with only a stream addon still has names, pictures and episodes. Never stored.
    public static let builtInMeta: InstalledAddon = {
        let types = ["movie", "series"]
        let manifest = Manifest(id: "com.linvo.cinemeta", name: "Cinemeta (built in)", types: types,
                                resources: [.detailed(name: "meta", types: types, idPrefixes: ["tt"])], catalogs: [], idPrefixes: ["tt"])
        return InstalledAddon(url: "https://v3-cinemeta.strem.io/manifest.json", manifest: manifest, enabled: true, position: Int.max)
    }()

    /// Whether the built-in metadata source may be used (the admin can turn it off).
    public var useBuiltInMeta = true

    public func setUseBuiltInMeta(_ on: Bool) { useBuiltInMeta = on }

    /// The addons asked for a title's details: the installed ones that describe it, else the
    /// built-in one.
    public func metaAddons(type: String, id: String, origin: String? = nil) -> [InstalledAddon] {
        var own = enabledAddons(.meta, type: type, id: id)
        if let origin, let addon = installed.first(where: { $0.id == origin && $0.enabled && $0.provides(.meta) }), !own.contains(addon) {
            own.insert(addon, at: 0)
        }
        if !own.isEmpty || !useBuiltInMeta { return own }
        return Self.builtInMeta.answers(.meta, type: type, id: id) ? [Self.builtInMeta] : []
    }

    /// Whether anything at all can describe titles: a metadata addon, the built-in one, or TMDB.
    public func hasMetadataSource() -> Bool {
        // An addon counts only if it describes titles by their IMDb ids (one that describes only
        // its own ids, as a debrid library does, cannot name a film from elsewhere).
        useBuiltInMeta || tmdb.hasKey
            || installed.contains { $0.answers(.meta, type: "movie", id: "tt0000001") || $0.answers(.meta, type: "series", id: "tt0000001") }
    }

    /// The addons asked for a title's sources: those whose stream resource covers its id, and
    /// the addon whose catalogue listed it.
    public func streamAddons(for t: Title) -> [InstalledAddon] {
        var list = enabledAddons(.stream, type: t.addonType, id: t.contentId)
        if let origin = t.origin, let addon = installed.first(where: { $0.id == origin && $0.enabled && $0.provides(.stream) }), !list.contains(addon) {
            list.append(addon)
        }
        return list
    }

    /// Adds the addon at `link`, or refreshes its manifest if it is already here.
    @discardableResult
    public func install(_ link: String) async throws -> InstalledAddon {
        guard let url = AddonClient.manifestURL(from: link) else {
            throw LanderError("That is not an addon link. It should look like https://…/manifest.json")
        }
        // An addon at a home or local address may be fetched there, and only there, from now
        // on: decided now, from what its address is today (`HomeAccess`).
        let link = url.absoluteString
        let home = await Task.detached { OutboundGuard.homeAccess(for: link) }.value
        let manifest: Manifest
        do {
            manifest = try await addonClient.manifest(url, home: home)
        } catch {
            throw LanderError("The addon did not answer (\(SafeError.describe(error))).", status: 502)
        }
        var addon = InstalledAddon(url: url.absoluteString, manifest: manifest, enabled: true, position: installed.count, home: home)
        if let at = installed.firstIndex(where: { $0.id == manifest.id }) {
            addon.position = installed[at].position
            addon.enabled = installed[at].enabled
            installed[at] = addon
        } else {
            installed.append(addon)
        }
        try store.saveAddon(addon)
        log.info("addon added: \(manifest.name)")
        return addon
    }

    public func removeAddon(_ id: String) throws {
        installed.removeAll { $0.id == id }
        try store.deleteAddon(id)
        for lib in libraries where lib.addonId == id { try removeLibrary(lib.id) }
        try renumberAddons()
    }

    public func setAddonEnabled(_ id: String, _ enabled: Bool) throws {
        guard let at = installed.firstIndex(where: { $0.id == id }) else { throw LanderError("No such addon.", status: 404) }
        installed[at].enabled = enabled
        try store.saveAddon(installed[at])
    }

    /// Moves an addon one place up or down. The order is the order addons are asked in, and the
    /// provider order sources are ranked by.
    public func moveAddon(_ id: String, by offset: Int) throws {
        guard let at = installed.firstIndex(where: { $0.id == id }) else { throw LanderError("No such addon.", status: 404) }
        let to = at + offset
        guard installed.indices.contains(to) else { return }
        installed.swapAt(at, to)
        try renumberAddons()
    }

    private func renumberAddons() throws {
        for i in installed.indices {
            installed[i].position = i
            try store.saveAddon(installed[i])
        }
    }

    // MARK: - Libraries

    public func allLibraries() -> [LibraryInfo] { libraries }

    public func library(_ id: String) -> LibraryInfo? { libraries.first { $0.id == StableID.normalise(id) } }

    @discardableResult
    public func addLibrary(addonId: String, type: String, catalogId: String, name: String?) throws -> LibraryInfo {
        guard let addon = installed.first(where: { $0.id == addonId }),
              let catalog = addon.manifest.catalogs.first(where: { $0.type == type && $0.id == catalogId }) else {
            throw LanderError("That addon has no such catalogue.", status: 404)
        }
        guard catalog.canBeLibrary else { throw LanderError("That catalogue cannot be a library (it needs a search or holds neither films nor shows).") }
        let fallback = "\(catalog.name ?? catalog.id) · \(type == "series" ? "Shows" : "Films")"
        var lib = LibraryInfo(addonId: addonId, type: type, catalogId: catalogId, name: name?.isEmpty == false ? name! : fallback,
                              position: libraries.count)
        if let existing = libraries.first(where: { $0.id == lib.id }) { lib = existing }
        else { libraries.append(lib) }
        try store.saveLibrary(lib)
        return lib
    }

    public func removeLibrary(_ id: String) throws {
        libraries.removeAll { $0.id == id }
        libraryItems[id] = nil
        try store.deleteLibrary(id)
        for i in libraries.indices {
            libraries[i].position = i
            try store.saveLibrary(libraries[i])
        }
    }

    public func renameLibrary(_ id: String, _ name: String) throws {
        guard let at = libraries.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        libraries[at].name = name
        try store.saveLibrary(libraries[at])
    }

    public func setLibraryLimit(_ id: String, _ limit: Int) throws {
        guard let at = libraries.firstIndex(where: { $0.id == id }) else { return }
        libraries[at].limit = max(20, min(limit, 2000))
        try store.saveLibrary(libraries[at])
    }

    public func moveLibrary(_ id: String, by offset: Int) throws {
        guard let at = libraries.firstIndex(where: { $0.id == id }) else { return }
        let to = at + offset
        guard libraries.indices.contains(to) else { return }
        libraries.swapAt(at, to)
        for i in libraries.indices {
            libraries[i].position = i
            try store.saveLibrary(libraries[i])
        }
    }

    public func items(inLibrary id: String) -> [Title] {
        (libraryItems[StableID.normalise(id)] ?? []).compactMap { titles[$0] }
    }

    /// Every film and show in any library, each once, in library order.
    public func allLibraryTitles() -> [Title] {
        var seen = Set<String>()
        var out: [Title] = []
        for lib in libraries {
            for id in libraryItems[lib.id] ?? [] where seen.insert(id).inserted {
                if let t = titles[id] { out.append(t) }
            }
        }
        return out
    }

    /// The libraries that list a title, for its parent and for "Latest" by library.
    public func libraryIds(containing id: String) -> [String] {
        libraries.filter { libraryItems[$0.id]?.contains(id) == true }.map(\.id)
    }

    // MARK: - Titles

    public func title(_ id: String) -> Title? {
        let id = StableID.normalise(id)
        if let t = titles[id] { return t }
        if let stub = stubs[id], Date().timeIntervalSince(stub.made) < Self.stubLife {
            stubs[id]?.made = Date()
            return stub.title
        }
        for show in cacheOrder.reversed() { if let t = episodeCache[show]?[id] { return t } }
        // An episode: read it, and its show's other episodes with it (the next is often wanted).
        guard let t = store.title(id: id), t.kind == .episode, let show = t.seriesId else { return nil }
        return episodesOf(show)[id] ?? t
    }

    public func titles(_ ids: [String]) -> [Title] { ids.compactMap { title($0) } }

    /// The film or show a trailer id belongs to (`Trailers.itemId`): one dictionary lookup, kept up
    /// to date as films and shows are added, so a made-up id costs nothing.
    public func title(trailerId: String) -> Title? {
        let id = StableID.normalise(trailerId)
        guard StableID.isValid(id), let owner = trailerOwners[id] else { return nil }
        return titles[owner]
    }

    /// Trailer id → the film or show it belongs to.
    private var trailerOwners: [String: String] = [:]

    public func title(key: String) -> Title? { title(StableID.make(key)) }

    public func children(of id: String) -> [Title] {
        guard let ids = children[id], !ids.isEmpty else { return [] }
        if let season = titles[id], season.kind == .season, let show = season.seriesId {
            let episodes = episodesOf(show)
            return ids.compactMap { episodes[$0] }
        }
        return ids.compactMap { titles[$0] }
    }

    /// A show's episodes by id, from the cache or the database.
    private func episodesOf(_ show: String) -> [String: Title] {
        if let hit = episodeCache[show] {
            if cacheOrder.last != show { cacheOrder.removeAll { $0 == show }; cacheOrder.append(show) }
            return hit
        }
        var byId: [String: Title] = [:]
        for e in store.episodes(seriesId: show) { byId[e.id] = e }
        remember(show, byId)
        return byId
    }

    private func remember(_ show: String, _ episodes: [String: Title]) {
        episodeCache[show] = episodes
        cacheOrder.removeAll { $0 == show }
        cacheOrder.append(show)
        while cacheOrder.count > Self.cachedShows { episodeCache[cacheOrder.removeFirst()] = nil }
    }

    func setChildrenForTests(_ id: String, _ list: [String]) { children[id] = list }
    /// A details read under way, standing in for one (tests).
    func setDetailingForTests(_ id: String, _ task: Task<Void, Never>) { detailing[StableID.normalise(id)] = task }

    func put(_ list: [Title]) {
        var shows: [String: [String: Title]] = [:]
        for t in list {
            // Confirmed: no longer a stand-in.
            stubs[t.id] = nil
            if t.kind == .episode, let show = t.seriesId {
                shows[show, default: episodeCache[show] ?? [:]][t.id] = t
            } else {
                titles[t.id] = t
                if t.kind == .movie || t.kind == .series { trailerOwners[Trailers.itemId(for: t)] = t.id }
            }
        }
        for (show, episodes) in shows { remember(show, episodes) }
        try? store.saveTitles(list)
    }

    /// A show's seasons, read from its addon (and TMDB) first if they were never read.
    public func seasons(of seriesId: String) async -> [Title] {
        await ensureDetails(seriesId)
        return children(of: StableID.normalise(seriesId))
    }

    /// A show's episodes, every season or one. `episode` (with `season`) names the one the asker
    /// wants: when the list is stale and does not hold it, the list being read again is waited for
    /// (up to `staleWait`), so a new episode is not reported missing for hours.
    public func episodes(of seriesId: String, season: Int? = nil, seasonId: String? = nil, episode: Int? = nil) async -> [Title] {
        await ensureDetails(seriesId, wanting: season.map { Wanted(season: $0, episode: episode) })
        var list: [Title] = []
        for s in children(of: StableID.normalise(seriesId)) {
            if let season, s.season != season { continue }
            if let seasonId, s.id != StableID.normalise(seasonId) { continue }
            list += children(of: s.id)
        }
        return list
    }

    /// The episode after this one: the next in its season, else the first of the next season.
    public func nextEpisode(after episode: Title) async -> Title? {
        guard episode.kind == .episode, let seriesId = episode.seriesId else { return nil }
        let all = await episodes(of: seriesId).filter { ($0.season ?? 0) > 0 }
        guard let at = all.firstIndex(where: { $0.id == episode.id }), at + 1 < all.count else { return nil }
        return all[at + 1]
    }

    /// A season, or one episode of it, that a request asks for.
    public struct Wanted: Sendable {
        public var season: Int
        public var episode: Int?
        public init(season: Int, episode: Int? = nil) {
            self.season = season
            self.episode = episode
        }
    }

    /// Whether the show's list as held has the season (and the episode).
    func holds(_ seriesId: String, _ wanted: Wanted) -> Bool {
        for s in children(of: StableID.normalise(seriesId)) where s.season == wanted.season {
            let episodes = children(of: s.id)
            guard let episode = wanted.episode else { return !episodes.isEmpty }
            if episodes.contains(where: { $0.episode == episode }) { return true }
        }
        return false
    }

    /// Reads a title's full details once (a show's episodes, TMDB's extras); later calls return
    /// at once and a stale copy is refreshed in the background. A stale list that lacks what the
    /// request wants (`wanting`) is not answered from at once: the refresh is waited for, up to
    /// `staleWait`.
    public func ensureDetails(_ id: String, wanting: Wanted? = nil) async {
        let id = StableID.normalise(id)
        // A title answered from its id alone: its metadata read is under way; wait for it.
        if titles[id] == nil, let stub = stubs[id] {
            _ = await stub.task.value
        }
        guard let t = titles[id], t.kind == .movie || t.kind == .series else { return }
        let fresh = t.detailed.map { Date().timeIntervalSince1970 - $0 < seriesFreshFor } ?? false
        if fresh { return }
        let lacking = t.kind == .series && wanting.map { !holds(id, $0) } ?? false
        let task: Task<Void, Never>
        if let running = detailing[id] {
            task = running
        } else {
            task = Task { await self.readDetails(id) }
            detailing[id] = task
        }
        if t.detailed == nil {
            await task.value
        } else if lacking {
            let started = Date()
            let done = await Self.finished(task, within: staleWait)
            log.info("\(t.name): waited \(Int(Date().timeIntervalSince(started) * 1000)) ms for its episode list to be read again (\(done ? "read" : "still reading"))")
        }
    }

    /// Whether the task finished within `seconds`. The task itself goes on either way.
    static func finished(_ task: Task<Void, Never>, within seconds: TimeInterval) async -> Bool {
        let wrapped = Task<String?, Never> {
            await task.value
            return "done"
        }
        return await value(of: wrapped, within: seconds) != nil
    }

    /// Starts reading a title's full details without waiting for them.
    func startDetails(_ id: String) {
        guard detailing[id] == nil else { return }
        detailing[id] = Task { await self.readDetails(id) }
    }

    private func readDetails(_ id: String) async {
        defer { detailing[id] = nil }
        guard var t = titles[id] else { return }
        let metaAddons = metaAddons(type: t.addonType, id: t.contentId, origin: t.origin)
        var meta: Meta?
        do {
            meta = try await addonClient.meta(type: t.addonType, id: t.contentId, from: metaAddons)
        } catch {
            log.warning("details for \(t.name) could not be read: \(SafeError.describe(error))")
        }
        guard var current = titles[id] else { return }
        if let meta { current = MetaReading.merge(meta, into: current, full: true) }
        t = current
        if tmdb.hasKey, t.enriched.map({ Date().timeIntervalSince1970 - $0 > 7 * 24 * 3600 }) ?? true {
            t = await enrich(t)
        }
        var seasons: [Title] = []
        var episodes: [Title] = []
        if t.kind == .series {
            (seasons, episodes) = MetaReading.episodes(of: t, videos: meta?.videos ?? [])
            if tmdb.hasKey, let tmdbId = t.tmdb {
                (seasons, episodes) = await enrichEpisodes(series: t, tmdbId: tmdbId, seasons: seasons, episodes: episodes)
            }
            // Pictures and play state from before stay with the same ids.
            let known = episodesOf(t.id)
            for i in episodes.indices { if let old = known[episodes[i].id] { episodes[i].added = old.added } }
            // The read is the whole list: episodes no longer listed are dropped from memory.
            episodeCache[t.id] = [:]
        }
        if meta != nil || t.enriched != nil { t.detailed = Date().timeIntervalSince1970 }
        put([t] + seasons + episodes)
        if t.kind == .series, !(seasons.isEmpty && episodes.isEmpty) {
            children[t.id] = seasons.map(\.id)
            for s in seasons { children[s.id] = episodes.filter { $0.seasonId == s.id }.map(\.id) }
        }
    }

    /// TMDB's details merged into a film or show, when there is a key and TMDB knows it.
    private func enrich(_ title: Title) async -> Title {
        let kind: TMDB.Kind = title.kind == .movie ? .movie : .tv
        do {
            var tmdbId = title.tmdb
            if tmdbId == nil, let imdb = title.imdb { tmdbId = try await tmdb.find(imdb: imdb, kind: kind) }
            guard let tmdbId, let details = try await tmdb.details(kind, tmdbId) else { return title }
            return MetaReading.enrich(title, with: details, language: await tmdb.language)
        } catch {
            log.warning("TMDB details for \(title.name) could not be read: \(SafeError.describe(error))")
            return title
        }
    }

    /// Episode stills, summaries and season posters from TMDB. A show no addon lists episodes for
    /// gets them from TMDB alone.
    private func enrichEpisodes(series: Title, tmdbId: Int, seasons: [Title], episodes: [Title]) async -> ([Title], [Title]) {
        var seasons = seasons
        var episodes = episodes
        var numbers = seasons.compactMap(\.season)
        if numbers.isEmpty, let details = try? await tmdb.details(.tv, tmdbId) {
            numbers = (details.seasons ?? []).map(\.seasonNumber)
        }
        let tmdb = self.tmdb
        let answers = await withTaskGroup(of: (Int, TMDBSeason?).self) { group in
            for n in numbers { group.addTask { (n, try? await tmdb.season(tmdbId, n)) } }
            var out: [Int: TMDBSeason] = [:]
            for await (n, s) in group { if let s { out[n] = s } }
            return out
        }
        let today = ISO8601Day.string(Date())
        for n in numbers.sorted() {
            guard let answer = answers[n] else { continue }
            var seasonAt = seasons.firstIndex { $0.season == n }
            if seasonAt == nil {
                var s = Title(key: Title.seasonKey(series.contentId, n), kind: .season, contentId: series.contentId,
                              name: n == 0 ? "Specials" : "Season \(n)", added: series.added)
                s.season = n
                s.seriesId = series.id
                s.seriesName = series.name
                s.imdb = series.imdb
                seasons.append(s)
                seasonAt = seasons.count - 1
            }
            if let poster = answer.posterPath { seasons[seasonAt!].poster = "tmdb:\(poster)" }
            if let name = answer.name, !name.isEmpty, n > 0, !name.hasPrefix("Season ") { seasons[seasonAt!].name = name }
            let seasonId = seasons[seasonAt!].id
            for e in answer.episodes ?? [] {
                if let at = episodes.firstIndex(where: { $0.season == n && $0.episode == e.episodeNumber }) {
                    if let still = e.stillPath { episodes[at].thumb = "tmdb:\(still)" }
                    if episodes[at].overview == nil, let o = e.overview, !o.isEmpty { episodes[at].overview = o }
                    if let r = e.runtime, r > 0 { episodes[at].runtimeMinutes = r }
                    if let name = e.name, !name.isEmpty, episodes[at].name.hasPrefix("Episode ") { episodes[at].name = name }
                } else if let air = MetaReading.day(e.airDate), air <= today, let imdb = series.imdb {
                    // TMDB knows an aired episode the addon did not list.
                    var ep = Title(key: Title.episodeKey(series.contentId, n, e.episodeNumber), kind: .episode,
                                   contentId: "\(imdb):\(n):\(e.episodeNumber)", name: e.name ?? "Episode \(e.episodeNumber)", added: series.added)
                    ep.overview = e.overview
                    ep.premiere = air
                    ep.year = MetaReading.years(air).start
                    ep.thumb = e.stillPath.map { "tmdb:\($0)" }
                    ep.runtimeMinutes = e.runtime
                    ep.season = n
                    ep.episode = e.episodeNumber
                    ep.seriesId = series.id
                    ep.seriesName = series.name
                    ep.seasonId = seasonId
                    ep.imdb = series.imdb
                    episodes.append(ep)
                }
            }
        }
        seasons.sort { ($0.season ?? 0) < ($1.season ?? 0) }
        episodes.sort { ($0.season ?? 0, $0.episode ?? 0) < ($1.season ?? 0, $1.episode ?? 0) }
        return (seasons, episodes)
    }

    // MARK: - Reading the libraries

    /// Reads every library whose last read is older than `refreshEvery` (all of them with
    /// `force`), then fills in details in the background. Only one pass runs at a time.
    public func refreshLibraries(force: Bool = false) async {
        if let refreshing {
            await refreshing.value
            return
        }
        let task = Task { await self.runRefresh(force: force) }
        refreshing = task
        await task.value
        refreshing = nil
    }

    private func runRefresh(force: Bool) async {
        let now = Date().timeIntervalSince1970
        for lib in libraries where force || (lib.refreshed.map { now - $0 > refreshEvery } ?? true) {
            await refresh(lib.id)
        }
        await fillDetails()
    }

    /// Reads one library's catalogue, page by page, up to its limit.
    public func refresh(_ libraryId: String) async {
        guard let lib = libraries.first(where: { $0.id == libraryId }),
              let addon = installed.first(where: { $0.id == lib.addonId }), addon.enabled else { return }
        let catalog = addon.manifest.catalogs.first { $0.type == lib.type && $0.id == lib.catalogId }
        let pages = catalog?.supports("skip") ?? false
        var metas: [Meta] = []
        var seen = Set<String>()
        do {
            while metas.count < lib.limit {
                let extra: [(String, String)] = metas.isEmpty ? [] : [("skip", String(metas.count))]
                let page = try await addonClient.catalog(addon, type: lib.type, id: lib.catalogId, extra: extra, fresh: true)
                let new = page.filter { seen.insert($0.id).inserted }
                metas += new
                if new.isEmpty || !pages { break }
            }
        } catch {
            log.warning("library \(lib.name) could not be read: \(SafeError.describe(error))")
            if metas.isEmpty { return }
        }
        var list: [Title] = []
        let now = Date().timeIntervalSince1970
        for (i, var meta) in metas.prefix(lib.limit).enumerated() {
            if meta.type.isEmpty { meta.type = lib.type }
            let probe = MetaReading.merge(meta, into: nil, full: false)
            var t = MetaReading.merge(meta, into: titles[probe.id], full: false)
            if t.origin == nil { t.origin = lib.addonId }
            // New titles are dated in catalogue order, so "recently added" lists them as the
            // catalogue does (its first entry newest).
            if titles[probe.id] == nil { t.added = now - Double(i) * 0.001 }
            list.append(t)
        }
        put(list)
        libraryItems[lib.id] = list.map(\.id)
        try? store.setLibraryItems(lib.id, list.map(\.id))
        if let at = libraries.firstIndex(where: { $0.id == lib.id }) {
            libraries[at].refreshed = Date().timeIntervalSince1970
            try? store.saveLibrary(libraries[at])
        }
        log.info("library \(lib.name): \(list.count) titles")
    }

    /// Details for every library title not read lately, four at a time, so a show's episodes
    /// and a film's art are ready before anyone opens them. Shows found on demand (asked for by
    /// id, in no library) that were read before are read again too, most recently read first:
    /// otherwise a new episode of one stayed missing until someone happened to open it.
    public func fillDetails() async {
        let now = Date().timeIntervalSince1970
        let library = allLibraryTitles()
        let due = library.filter { t in t.detailed.map { now - $0 > seriesFreshFor } ?? true }.map(\.id)
        let onDemand = onDemandShowsDue(now: now, except: Set(library.map(\.id)))
        let all = due + onDemand
        guard !all.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            var next = all.makeIterator()
            for _ in 0..<4 {
                guard let id = next.next() else { break }
                group.addTask { await self.ensureDetails(id) }
            }
            while await group.next() != nil {
                if let id = next.next() { group.addTask { await self.ensureDetails(id) } }
            }
        }
        log.info("details read for \(due.count) library titles and \(onDemand.count) on-demand shows")
    }

    /// On-demand shows whose details were read once and have gone stale.
    func onDemandShowsDue(now: TimeInterval, except library: Set<String>) -> [String] {
        titles.values
            .filter { $0.kind == .series && !library.contains($0.id) && ($0.detailed.map { now - $0 > seriesFreshFor } ?? false) }
            .sorted { ($0.detailed ?? 0) > ($1.detailed ?? 0) }
            .prefix(Self.onDemandRefreshMost)
            .map(\.id)
    }

    /// Reads the libraries now and then, for as long as the server runs.
    public func runBackgroundRefresh() async {
        while !Task.isCancelled {
            await refreshLibraries()
            try? await Task.sleep(nanoseconds: UInt64(min(refreshEvery, 3600) * 1_000_000_000))
        }
    }

    // MARK: - Finding any title by its ids

    /// An id another service knows a title by, as `AnyProviderIdEquals` names it.
    public struct ProviderRef: Hashable, Sendable {
        public enum Provider: String, Sendable { case imdb, tmdb, tvdb }
        public var provider: Provider
        public var value: String

        /// `imdb.tt0111161`, `Imdb.tt0111161`, `tmdb.603`, `tvdb:81189`, or a bare IMDb id.
        public init?(_ text: String) {
            let t = text.trimmingCharacters(in: .whitespaces)
            if ContentID.isIMDb(t) { provider = .imdb; value = t; return }
            guard let at = t.firstIndex(where: { $0 == "." || $0 == ":" || $0 == "=" }) else { return nil }
            let name = t[..<at].lowercased()
            let v = String(t[t.index(after: at)...]).trimmingCharacters(in: .whitespaces)
            guard !v.isEmpty else { return nil }
            switch name {
            case "imdb": guard ContentID.isIMDb(v) else { return nil }; provider = .imdb
            case "tmdb", "themoviedb": guard Int(v) != nil else { return nil }; provider = .tmdb
            case "tvdb", "thetvdb": guard Int(v) != nil else { return nil }; provider = .tvdb
            default: return nil
            }
            value = v
        }
    }

    private var lookups: [String: Task<String?, Never>] = [:]
    /// Until when each id nobody could describe is not asked about again.
    private var misses: [String: Date] = [:]

    /// The titles these ids name, of these kinds: those already known, and any other an addon (or
    /// TMDB) can describe, made on the spot with the same stable ids a library would give them, so
    /// their pages, sources and episodes work as any other's. Asked in parallel; an id nobody
    /// knows is not asked again for ten minutes.
    public func lookup(_ refs: [ProviderRef], kinds: Set<ItemKind>) async -> [Title] {
        let kinds = kinds.intersection([.movie, .series]).isEmpty ? [.movie, .series] : kinds.intersection([.movie, .series])
        // Answers keep the order the ids were asked in.
        var found: [(Int, String)] = []
        await withTaskGroup(of: [(Int, String)].self) { group in
            for (at, ref) in refs.enumerated() {
                // Known as one kind: that is what it is, whatever else was asked (a film asked for
                // as a show is not made into one).
                let already = [ItemKind.movie, .series].compactMap { known(ref, $0) }
                if !already.isEmpty { found += already.filter { kinds.contains($0.kind) }.map { (at, $0.id) }; continue }
                for kind in kinds {
                    let key = "\(kind.rawValue):\(ref.provider.rawValue):\(ref.value)"
                    if let until = misses[key], Date() < until { continue }
                    let task = lookups[key] ?? Task {
                        let made = await self.make(ref, kind)
                        await self.lookupDone(key, made.id, failed: made.failed)
                        return made.id
                    }
                    lookups[key] = task
                    let budget = lookupBudget
                    // Only for the one kind asked: a stand-in of both kinds would be a guess.
                    let mayStub = ref.provider == .imdb && kinds.count == 1
                    group.addTask {
                        if let answer = await Self.value(of: task, within: budget) { return answer.map { [(at, $0)] } ?? [] }
                        // The metadata addons are slow: an IMDb id is answered now with a title
                        // made from the id alone (sources are found by that id anyway), and its
                        // details fill in when the addons answer.
                        guard mayStub, let id = await self.stub(ref.value, kind, task, lookupKey: key) else { return [] }
                        return [(at, id)]
                    }
                }
            }
            for await ids in group { found += ids }
        }
        found.sort { $0.0 < $1.0 }
        var seen = Set<String>()
        return found.map(\.1).filter { seen.insert($0).inserted }.compactMap { title($0) }
    }

    /// How long a lookup waits for the metadata addons before answering from the id alone. Apps
    /// give a lookup a few seconds (ROVE six), and a slow addon must not make a title unplayable.
    public var lookupBudget: TimeInterval = 2.5

    public func setLookupBudget(_ seconds: TimeInterval) { lookupBudget = seconds }

    /// The task's answer if it comes within `seconds`; nil (not `.some(nil)`) when it does not.
    /// The task itself goes on either way.
    static func value(of task: Task<String?, Never>, within seconds: TimeInterval) async -> String?? {
        let first = FirstAnswer()
        return await withCheckedContinuation { (c: CheckedContinuation<String??, Never>) in
            first.set(c)
            Task { first.give(.some(await task.value)) }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                first.give(nil)
            }
        }
    }

    /// Titles answered from an IMDb id alone while the addons are slow: kept in memory only, for
    /// a short while and a few hundred at most, never written to the catalogue. The metadata read
    /// either confirms one (and the real title is saved) or finds nothing (and it is dropped), so
    /// lookups for made-up ids leave nothing behind.
    private struct Stub {
        var title: Title
        var made: Date
        var task: Task<String?, Never>
    }

    private var stubs: [String: Stub] = [:]
    static let stubLife: TimeInterval = 3 * 3600
    static let mostStubs = 500

    /// A film or show known only by its IMDb id for now; nil when too many are waiting already.
    private func stub(_ imdb: String, _ kind: ItemKind, _ task: Task<String?, Never>, lookupKey: String) -> String? {
        let key = kind == .movie ? Title.movieKey(imdb) : Title.seriesKey(imdb)
        if let known = title(key: key) { return known.id }
        // The read finished just now (with nothing, or the title is saved): no stand-in.
        guard lookups[lookupKey] != nil else { return nil }
        let now = Date()
        if stubs.count >= Self.mostStubs { stubs = stubs.filter { now.timeIntervalSince($0.value.made) < Self.stubLife } }
        guard stubs.count < Self.mostStubs else { return nil }
        var t = Title(key: key, kind: kind, contentId: imdb, name: imdb)
        t.imdb = imdb
        stubs[t.id] = Stub(title: t, made: now, task: task)
        log.info("\(imdb) answered from its id while its addons are slow")
        return t.id
    }

    /// A title made from an IMDb id alone, when no metadata source exists: kept in memory (as the
    /// stand-ins are) and kept alive while it is used, never written to the catalogue.
    private func idOnly(_ imdb: String, _ kind: ItemKind) -> String {
        let key = kind == .movie ? Title.movieKey(imdb) : Title.seriesKey(imdb)
        var t = Title(key: key, kind: kind, contentId: imdb, name: imdb)
        t.imdb = imdb
        let done = Task<String?, Never> { t.id }
        let now = Date()
        if stubs.count >= Self.mostStubs { stubs = stubs.filter { now.timeIntervalSince($0.value.made) < Self.stubLife } }
        if stubs.count >= Self.mostStubs, let oldest = stubs.min(by: { $0.value.made < $1.value.made })?.key { stubs[oldest] = nil }
        stubs[t.id] = Stub(title: t, made: now, task: done)
        log.info("\(imdb) answered from its id alone: no metadata source is set up")
        return t.id
    }

    /// How many stand-ins are waiting (for tests).
    func stubCount() -> Int { stubs.count }

    /// Seconds until an id is asked about again, nil when it is not held back (for tests).
    func missRemembered(_ key: String) -> TimeInterval? {
        misses[key].map { $0.timeIntervalSinceNow }.flatMap { $0 > 0 ? $0 : nil }
    }

    /// `failed`: no answer came (an addon or TMDB timed out, could not be reached, or answered
    /// with an error), so the id is asked about again soon instead of after ten minutes.
    func lookupDone(_ key: String, _ id: String?, failed: Bool = false) {
        lookups[key] = nil
        // Nobody could describe it: its stand-in goes.
        if id == nil {
            let parts = key.split(separator: ":", maxSplits: 2).map(String.init)
            if parts.count == 3, parts[1] == "imdb" {
                stubs[StableID.make(parts[0] == "movie" ? Title.movieKey(parts[2]) : Title.seriesKey(parts[2]))] = nil
            }
        }
        if id == nil { misses[key] = Date().addingTimeInterval(failed ? Self.failedMissFor : Self.missFor) } else { misses[key] = nil }
        if misses.count > 5000 { misses = misses.filter { Date() < $0.value } }
    }

    static func looksLikeSeries(_ meta: Meta) -> Bool {
        if (meta.videos ?? []).contains(where: { $0.season != nil }) { return true }
        return meta.type == "series" && meta.videos == nil
    }

    private func known(_ ref: ProviderRef, _ kind: ItemKind) -> Title? {
        if ref.provider == .imdb {
            let key = kind == .movie ? Title.movieKey(ref.value) : Title.seriesKey(ref.value)
            if let t = title(key: key) { return t }
        }
        return titles.values.first { t in
            guard t.kind == kind else { return false }
            switch ref.provider {
            case .imdb: return t.imdb == ref.value || t.contentId == ref.value
            case .tmdb: return t.tmdb == Int(ref.value) || t.contentId == "tmdb:\(ref.value)"
            case .tvdb: return t.tvdb == Int(ref.value) || t.contentId == "tvdb:\(ref.value)"
            }
        }
    }

    /// Makes the title: from the metadata addons by IMDb id (TMDB turns TMDB and TVDB ids into
    /// one when there is a key), else by the addon's own id form (`tmdb:603`), else from TMDB alone.
    /// `failed`: no title was made because a source did not answer (not because none knows it).
    private func make(_ ref: ProviderRef, _ kind: ItemKind) async -> (id: String?, failed: Bool) {
        let note = FailureNote()
        let id = await makeTitle(ref, kind, note)
        return (id, note.failed && id == nil)
    }

    /// Whether any source asked while making a title failed to answer.
    private final class FailureNote: @unchecked Sendable {
        var failed = false
    }

    /// The answer, or nil when asking threw: remembered as a failure, not as a "no".
    private func asking<T>(_ note: FailureNote, _ work: () async throws -> T?) async -> T? {
        do { return try await work() } catch {
            note.failed = true
            return nil
        }
    }

    private func makeTitle(_ ref: ProviderRef, _ kind: ItemKind, _ note: FailureNote) async -> String? {
        let type = kind == .movie ? "movie" : "series"
        let tmdbKind: TMDB.Kind = kind == .movie ? .movie : .tv
        var imdb: String? = ref.provider == .imdb ? ref.value : nil
        var tmdbId: Int? = ref.provider == .tmdb ? Int(ref.value) : nil
        var details: TMDBDetails?
        if tmdb.hasKey {
            if ref.provider == .tvdb, let n = Int(ref.value) { tmdbId = await asking(note) { try await tmdb.find(tvdb: n, kind: tmdbKind) } }
            if imdb == nil, let id = tmdbId {
                details = await asking(note) { try await tmdb.details(tmdbKind, id) }
                if let i = details?.externalIds?.imdbId ?? details?.imdbId, ContentID.isIMDb(i) { imdb = i }
            }
        }
        // The id addons are asked with: IMDb when known, else the provider's own form.
        let contentId = imdb ?? "\(ref.provider.rawValue):\(ref.value)"
        var meta: Meta?
        let addons = metaAddons(type: type, id: contentId)
        if !addons.isEmpty { meta = await asking(note) { try await addonClient.meta(type: type, id: contentId, from: addons) } }
        // Some addons answer a film's request for a show's id (and the other way round) with the
        // same entry: a show is what has seasons.
        if let m = meta, Self.looksLikeSeries(m) != (kind == .series) { meta = nil }
        if var meta, meta.type == type || meta.type.isEmpty {
            meta.type = type
            if meta.imdbId == nil, let imdb { meta.imdbId = imdb }
            var t = MetaReading.merge(meta, into: title(key: kind == .movie ? Title.movieKey(MetaReading.contentId(meta)) : Title.seriesKey(MetaReading.contentId(meta))), full: true)
            if ref.provider == .tvdb, let n = Int(ref.value) { t.tvdb = n }
            if let tmdbId, t.tmdb == nil { t.tmdb = tmdbId }
            put([t])
            log.info("found \(t.name) on demand (\(ref.provider.rawValue))")
            // Answered at once; the full details (a show's episodes) are read behind it, and
            // whatever asks for them next waits for that read.
            startDetails(t.id)
            return t.id
        }
        // No addon knows it: TMDB alone, when there is a key.
        guard tmdb.hasKey else {
            // Nothing at all can describe titles (only stream addons): an IMDb id is still a title
            // the stream addons can play, so it is answered from the id alone.
            if ref.provider == .imdb, !hasMetadataSource() { return idOnly(ref.value, kind) }
            return nil
        }
        if tmdbId == nil, let imdb { tmdbId = await asking(note) { try await tmdb.find(imdb: imdb, kind: tmdbKind) } }
        guard let id = tmdbId else { return nil }
        if details == nil { details = await asking(note) { try await tmdb.details(tmdbKind, id) } }
        guard let details, let name = details.title ?? details.name else { return nil }
        let cid = imdb ?? "tmdb:\(id)"
        var t = title(key: kind == .movie ? Title.movieKey(cid) : Title.seriesKey(cid))
            ?? Title(key: kind == .movie ? Title.movieKey(cid) : Title.seriesKey(cid), kind: kind, contentId: cid, name: name)
        t = MetaReading.enrich(t, with: details, language: await tmdb.language)
        if ref.provider == .tvdb, let n = Int(ref.value) { t.tvdb = n }
        put([t])
        log.info("found \(t.name) on demand from TMDB (\(ref.provider.rawValue))")
        startDetails(t.id)
        return t.id
    }

    // MARK: - Search

    /// Titles whose name matches: those already known first, then what addons that can search
    /// find (kept, so they can be opened).
    public func search(_ term: String, kinds: Set<ItemKind>, limit: Int) async -> [Title] {
        let needle = Self.fold(term)
        guard !needle.isEmpty else { return [] }
        var out = titles.values.filter { kinds.contains($0.kind) && Self.fold($0.name).contains(needle) }
            .sorted { a, b in
                let ap = Self.fold(a.name).hasPrefix(needle), bp = Self.fold(b.name).hasPrefix(needle)
                return ap != bp ? ap : a.sortName < b.sortName
            }
        var seen = Set(out.map(\.id))
        let searchable = installed.filter { $0.enabled }.flatMap { addon in
            addon.manifest.catalogs.filter { $0.canSearch && kinds.contains($0.type == "series" ? .series : .movie) }.map { (addon, $0) }
        }
        let client = addonClient
        let found = await withTaskGroup(of: (Int, [Meta], String).self) { group in
            for (i, pair) in searchable.enumerated() {
                group.addTask {
                    let metas = (try? await client.catalog(pair.0, type: pair.1.type, id: pair.1.id, extra: [("search", term)])) ?? []
                    return (i, metas.map { var m = $0; if m.type.isEmpty { m.type = pair.1.type }; return m }, pair.0.id)
                }
            }
            var all: [(Int, [Meta], String)] = []
            for await answer in group { all.append(answer) }
            return all.sorted { $0.0 < $1.0 }.flatMap { a in a.1.map { ($0, a.2) } }
        }
        var fresh: [Title] = []
        for (meta, addonId) in found {
            let probe = MetaReading.merge(meta, into: nil, full: false)
            guard seen.insert(probe.id).inserted else { continue }
            var t = MetaReading.merge(meta, into: titles[probe.id], full: false)
            if t.origin == nil { t.origin = addonId }
            fresh.append(t)
        }
        put(fresh)
        out += fresh
        return Array(out.prefix(limit))
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespaces)
    }

    // MARK: - What mapping items needs

    /// For a list of titles: the shows and seasons they belong to, how many children each show
    /// and season has, the episodes under each (to count what is unplayed), and the library each
    /// film or show is listed in.
    public func family(of list: [Title]) -> (parents: [String: Title], childCounts: [String: Int], episodes: [String: [String]], libraryOf: [String: String]) {
        var parents: [String: Title] = [:]
        var counts: [String: Int] = [:]
        var episodes: [String: [String]] = [:]
        var libraryOf: [String: String] = [:]
        let wanted = Set(list.filter { $0.kind == .movie || $0.kind == .series }.map(\.id))
        if !wanted.isEmpty {
            for lib in libraries {
                for id in libraryItems[lib.id] ?? [] where wanted.contains(id) && libraryOf[id] == nil { libraryOf[id] = lib.id }
            }
        }
        for t in list {
            for p in [t.seriesId, t.seasonId].compactMap({ $0 }) where parents[p] == nil { parents[p] = titles[p] }
            switch t.kind {
            case .series:
                let seasons = children[t.id] ?? []
                counts[t.id] = seasons.count
                episodes[t.id] = seasons.filter { titles[$0]?.season != 0 }.flatMap { children[$0] ?? [] }
            case .season:
                let eps = children[t.id] ?? []
                counts[t.id] = eps.count
                episodes[t.id] = eps
            default:
                break
            }
        }
        return (parents, counts, episodes, libraryOf)
    }

    // MARK: - Counts for the dashboard

    public func counts() -> (titles: Int, episodes: Int) {
        let seasons = titles.values.filter { $0.kind == .season }.map(\.id)
        return (titles.values.filter { $0.kind == .movie || $0.kind == .series }.count, seasons.reduce(0) { $0 + (children[$1]?.count ?? 0) })
    }
}

/// Hands on whichever of two answers comes first, once.
private final class FirstAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String??, Never>?

    func set(_ c: CheckedContinuation<String??, Never>) {
        lock.lock()
        continuation = c
        lock.unlock()
    }

    func give(_ value: String??) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}
