import Foundation

/// One playable source for a film or episode, as clients will see it: a Jellyfin media source.
public struct ResolvedSource: Sendable, Equatable {
    /// A stable id made from the addon and the link, so the same source keeps its id.
    public var id: String
    public var source: SourcedStream
    public var details: SourceDetails
    /// Subtitles the stream came with and those subtitle addons offer for the title.
    public var subtitles: [SubtitleRef]

    public var url: URL? { source.stream.playableURL }
    /// A source whose addon asks for headers is passed through Lander; any other is a redirect.
    public var needsProxy: Bool { !(source.stream.requestHeaders ?? [:]).isEmpty }
}

/// The source rules the admin set in the dashboard: ROVE's own order and quality preferences.
public struct SourceRules: Codable, Sendable, Equatable {
    public var order = OrderPrefs()
    public var pick = PickRules()

    public init() {}

    enum CodingKeys: String, CodingKey { case order, pick }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        order = (try? c.decode(OrderPrefs.self, forKey: .order)) ?? OrderPrefs()
        pick = (try? c.decode(PickRules.self, forKey: .pick)) ?? PickRules()
    }
}

/// Finds a title's sources before anyone presses Play: every addon that has streams is asked at
/// once, each with a time limit, and the answers are ranked by ROVE's rules and kept for a
/// while. A request waits only until the top source cannot change (the providers still to answer
/// sort below it), or until the wait budget runs out; slower addons keep answering in the
/// background and are merged in for the next request.
public actor StreamResolver {
    private struct Entry {
        var sources: [SourcedStream] = []
        var subtitles: [SubtitleRef] = []
        var pending: Set<String> = []
        /// Set once the addons to ask are known; until then nothing can be decided.
        var asked = false
        var ranking: [String] = []
        var started = Date()
        var finished: Date?
        var ranked: [ResolvedSource] = []
    }

    private var entries: [String: Entry] = [:]
    /// Every source found lately, with the title it was found for: a source is only ever played
    /// or passed through for that title.
    private var known: [String: (key: String, source: ResolvedSource, at: Date)] = [:]
    private let catalog: Catalog
    private let client: AddonClient
    private let rules: @Sendable () -> SourceRules
    private let log: LanderLog

    /// How long a title's sources are kept.
    public var keepFor: TimeInterval = 30 * 60
    /// The longest any one addon is waited for.
    public var addonTimeout: TimeInterval = 20
    /// The longest a request waits before answering with what it has.
    public var waitBudget: TimeInterval = 8

    public init(catalog: Catalog, client: AddonClient = .shared, rules: @escaping @Sendable () -> SourceRules, log: LanderLog) {
        self.catalog = catalog
        self.client = client
        self.rules = rules
        self.log = log
    }

    public func configure(keepFor: TimeInterval? = nil, addonTimeout: TimeInterval? = nil, waitBudget: TimeInterval? = nil) {
        if let keepFor { self.keepFor = keepFor }
        if let addonTimeout { self.addonTimeout = addonTimeout }
        if let waitBudget { self.waitBudget = waitBudget }
    }

    /// Made from the title, the addon and the link: a media source's id belongs to one title, as
    /// Jellyfin's do.
    public static func sourceId(titleKey: String, addonId: String, url: String) -> String {
        StableID.make("source:\(titleKey):\(addonId):\(url)")
    }

    private static func key(_ title: Title) -> String { "\(title.addonType)|\(title.contentId)" }

    /// The sources already found for a title, if they are still fresh, without asking anyone.
    public func cached(_ title: Title) -> [ResolvedSource]? {
        guard let e = entries[Self.key(title)], e.finished != nil || !e.ranked.isEmpty, fresh(e) else { return nil }
        return e.ranked
    }

    private func fresh(_ e: Entry) -> Bool {
        guard let done = e.finished else { return true }
        // Nothing found (addons down, or nothing yet) is asked again after a minute.
        return Date().timeIntervalSince(done) < (e.ranked.isEmpty ? min(60, keepFor) : keepFor)
    }

    /// A source by its id, from any title resolved lately.
    /// A source by its id, if it was found for this title.
    public func source(_ id: String, for title: Title) -> ResolvedSource? {
        guard let hit = known[StableID.normalise(id)], hit.key == Self.key(title) else { return nil }
        return hit.source
    }

    /// Starts finding a title's sources without waiting (the next episode while this one plays).
    public func prefetch(_ title: Title) {
        guard title.kind.isPlayable else { return }
        start(title)
    }

    /// The title's sources, best first. `group` is the release that played this show's last
    /// episode, which goes first when it is there.
    public func resolve(_ title: Title, group: String? = nil, budget: TimeInterval? = nil) async -> [ResolvedSource] {
        guard title.kind.isPlayable else { return [] }
        let key = start(title)
        let budget = budget ?? waitBudget
        let begun = Date()
        var pick = rules().pick
        pick.bingeGroup = group
        let order = rules().order
        while true {
            guard let e = entries[key] else { return [] }
            let elapsed = Date().timeIntervalSince(begun)
            if !e.asked {
                try? await Task.sleep(nanoseconds: 5_000_000)
                continue
            }
            if e.pending.isEmpty { return Self.personal(e.ranked, group: group, pick: pick) }
            if elapsed > addonTimeout + 1 { return Self.personal(e.ranked, group: group, pick: pick) }
            let decision = SourcePicker.decide(ordered: e.ranked.map(\.source), addonOrder: e.ranking, waiting: Array(e.pending),
                                               graceOver: elapsed >= budget, rules: pick, providerFirst: SourceOrder.providerLeads(order))
            switch decision {
            case .play, .ask: return Self.personal(e.ranked, group: group, pick: pick)
            case .wait: try? await Task.sleep(nanoseconds: 25_000_000)
            }
            if Task.isCancelled { return Self.personal(entries[key]?.ranked ?? [], group: group, pick: pick) }
        }
    }

    /// The list for one user: the source Play would pick by the rules (the same release as the
    /// last episode, HDR when preferred) moved to the top, so the first is what plays.
    static func personal(_ ranked: [ResolvedSource], group: String?, pick: PickRules) -> [ResolvedSource] {
        guard let top = SourcePicker.autoPick(ranked.map(\.source), pick), let at = ranked.firstIndex(where: { $0.source == top }), at > 0 else {
            return ranked
        }
        var list = ranked
        let chosen = list.remove(at: at)
        return [chosen] + list
    }

    @discardableResult
    private func start(_ title: Title) -> String {
        let key = Self.key(title)
        if let e = entries[key], fresh(e) { return key }
        entries[key] = Entry()
        Task { await self.ask(title, key: key) }
        return key
    }

    private func ask(_ title: Title, key: String) async {
        let streamAddons = await catalog.enabledAddons(.stream, type: title.addonType, id: title.contentId)
        let subtitleAddons = await catalog.enabledAddons(.subtitles, type: title.addonType, id: title.contentId)
        let ranking = await catalog.addons().filter(\.enabled).map(\.id)
        guard var e = entries[key] else { return }
        e.pending = Set(streamAddons.map(\.id))
        e.asked = true
        e.ranking = ranking
        entries[key] = e
        if streamAddons.isEmpty {
            finish(key)
            return
        }
        let client = self.client
        let timeout = addonTimeout
        let type = title.addonType
        let id = title.contentId
        let name = title.name
        let log = self.log
        // Subtitles from subtitle addons, once per title, beside the sources.
        if !subtitleAddons.isEmpty {
            Task {
                var all: [SubtitleRef] = []
                for addon in subtitleAddons { all += await client.subtitles(addon, type: type, id: id, for: nil) }
                await self.addSubtitles(key, all)
            }
        }
        await withTaskGroup(of: Void.self) { group in
            for addon in streamAddons {
                group.addTask {
                    let begun = Date()
                    do {
                        let found = try await client.streams(addon, type: type, id: id, timeout: timeout)
                        await self.add(key, addon.id, found)
                        log.debug("sources for \(name) from \(addon.manifest.name): \(found.count) in \(Int(Date().timeIntervalSince(begun) * 1000)) ms")
                    } catch {
                        log.warning("sources for \(name) from \(addon.manifest.name) failed: \(SafeError.describe(error))")
                        await self.add(key, addon.id, [])
                    }
                }
            }
        }
        finish(key)
    }

    private func add(_ key: String, _ addonId: String, _ found: [SourcedStream]) {
        guard var e = entries[key] else { return }
        e.sources += found
        e.pending.remove(addonId)
        e.ranked = rank(e, key: key)
        entries[key] = e
    }

    private func addSubtitles(_ key: String, _ subtitles: [SubtitleRef]) {
        guard var e = entries[key] else { return }
        e.subtitles = subtitles
        e.ranked = rank(e, key: key)
        entries[key] = e
    }

    private func finish(_ key: String) {
        guard var e = entries[key] else { return }
        e.pending = []
        e.asked = true
        e.finished = Date()
        e.ranked = rank(e, key: key)
        entries[key] = e
        // Old titles go, so memory stays small however long the server runs.
        if entries.count > 500 { entries = entries.filter { fresh($0.value) } }
        if known.count > 5000 {
            let cutoff = Date().addingTimeInterval(-6 * 3600)
            known = known.filter { $0.value.at > cutoff }
        }
    }

    /// Playable sources in the admin's order: ROVE's `SourceOrder.arrange` over the addons'
    /// answers, torrents and website links left out.
    private func rank(_ e: Entry, key: String) -> [ResolvedSource] {
        let r = rules()
        let playable = e.sources.filter { $0.stream.playableURL != nil }
        let ranking = SourceOrder.providerRanking(servers: [], addons: e.ranking, r.order)
        let arranged = SourceOrder.arrange(playable, ranking: ranking, prefs: r.order, rules: r.pick)
        var seen = Set<String>()
        var out: [ResolvedSource] = []
        for s in arranged {
            let id = Self.sourceId(titleKey: key, addonId: s.addonId, url: s.stream.url ?? "")
            guard seen.insert(id).inserted else { continue }
            // Subtitles that came with the stream are fetched under the stream addon's host rule.
            let own = (s.stream.subtitles ?? []).map { sub -> SubtitleRef in
                var sub = sub
                sub.originHost = s.addonHost
                return sub
            }
            let resolved = ResolvedSource(id: id, source: s, details: SourceDetails.of(s.stream), subtitles: own + e.subtitles)
            known[id] = (key: key, source: resolved, at: Date())
            out.append(resolved)
        }
        return out
    }

    /// Forgets every title's sources (after the addons or the rules change).
    public func forgetAll() {
        entries = [:]
    }
}
