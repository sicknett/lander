import Foundation

// Choosing a source without asking, and the order sources are listed in: ROVE's rules, kept the
// same here so the first media source the server lists is the one ROVE would have picked. Pure
// functions on plain values, so they can be tested on their own.

/// How Play chooses a source.
public enum AutoPlayMode: String, CaseIterable, Codable, Sendable {
    /// Always open the list.
    case off
    /// The first source in the list.
    case first
    /// The release that played the last episode, else the first source.
    case binge
    /// The first source whose text matches the user's pattern, else the list.
    case regex

    public var label: String {
        switch self {
        case .off: return "Always ask"
        case .first: return "First source"
        case .binge: return "Same release as the last episode"
        case .regex: return "First source matching a pattern"
        }
    }
}

/// Everything automatic choice goes by.
public struct PickRules: Equatable, Codable, Sendable {
    public var mode: AutoPlayMode = .binge
    public var pattern = ""
    /// The binge group of the source that played this title's last episode.
    public var bingeGroup: String?
    public var preferBingeGroup = true
    /// The sharpest picture to choose without asking; nil for any.
    public var maxResolution: Resolution?
    public var preferHDR = false
    public var avoidDolbyVision = false

    public init() {}
}

public enum SourcePicker {
    /// Provider order first (servers, then addons, or the user's own), then each provider's own.
    public static func order(_ sources: [SourcedStream], addonOrder: [String]) -> [SourcedStream] {
        let at = Dictionary(addonOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return sources.sorted { (at[$0.addonId] ?? .max, $0.rank) < (at[$1.addonId] ?? .max, $1.rank) }
    }

    /// Why a quality preference keeps this source from being picked without asking, in words for
    /// the source list, or nil when none does. A source that names no resolution is never over
    /// the limit: it cannot be told, so it stays.
    public static func setAside(_ s: StreamLink, _ r: PickRules) -> String? {
        let d = SourceDetails.of(s)
        if r.avoidDolbyVision, d.isDolbyVision { return "Dolby Vision, which you set never to be used" }
        if let cap = r.maxResolution, d.height > cap.lines { return "Above your \(cap.rawValue) limit" }
        return nil
    }

    /// The release these rules ask to stay with: the one that played the last episode.
    public static func groupToFollow(_ r: PickRules) -> String? {
        // "First source" means the top pick every time, whatever played before.
        guard r.mode != .off, r.mode != .first, r.preferBingeGroup, let g = r.bingeGroup, !g.isEmpty else { return nil }
        return g
    }

    /// What the rule alone picks from `pool`, which is in list order.
    private static func pickByRule(_ pool: [SourcedStream], _ r: PickRules) -> SourcedStream? {
        guard !pool.isEmpty else { return nil }
        if let group = groupToFollow(r), let same = pool.first(where: { $0.stream.bingeGroup == group }) { return same }
        switch r.mode {
        case .off: return nil
        // Without a previous release to follow, the top pick is the best guess.
        case .first, .binge: return pool.first
        case .regex: return pool.first { SourceText.matches(r.pattern, $0.stream) }
        }
    }

    /// The source to start without asking, or nil to show the list. The quality preferences
    /// narrow what the rule may pick from: sources they set aside are never picked (when all are,
    /// the list opens); with HDR preferred, the rule picks among the HDR sources when there are
    /// any, and among the rest only when it finds nothing there; then the rule itself.
    public static func autoPick(_ ordered: [SourcedStream], _ r: PickRules) -> SourcedStream? {
        let eligible = ordered.filter { $0.stream.playableURL != nil && setAside($0.stream, r) == nil }
        guard !eligible.isEmpty, r.mode != .off else { return nil }
        if r.preferHDR {
            let hdr = eligible.filter { SourceDetails.of($0.stream).isHDR }
            if hdr.count < eligible.count, let pick = pickByRule(hdr, r) { return pick }
        }
        return pickByRule(eligible, r)
    }

    public enum Decision: Equatable, Sendable {
        case play(SourcedStream)
        case ask
        case wait
    }

    /// What to do while providers are still answering: start a source, open the list, or keep
    /// waiting. Play must not hang on the slowest addon, so a pick is taken as soon as the
    /// providers still to answer cannot change it, and otherwise when the grace period ends.
    /// `providerFirst` is false when the user's own order puts a rule ahead of the provider: then
    /// any provider may bring the source that sorts first, and only the end of the wait settles it.
    public static func decide(ordered: [SourcedStream], addonOrder: [String], waiting: [String], graceOver: Bool, rules r: PickRules,
                       providerFirst: Bool = true) -> Decision {
        let pick = autoPick(ordered, r)
        if waiting.isEmpty { return pick.map(Decision.play) ?? .ask }
        guard let pick else {
            // Sources exist but none fits the rule: let the user choose instead of waiting for the rest.
            return graceOver && ordered.contains { $0.stream.playableURL != nil } ? .ask : .wait
        }
        if graceOver { return .play(pick) }
        // "Prefer HDR" with no HDR source yet: a slower provider may still have one.
        let hdrMayCome = r.preferHDR && !SourceDetails.of(pick.stream).isHDR
        let group = groupToFollow(r)
        if let group, pick.stream.bingeGroup == group, !hdrMayCome { return .play(pick) }
        func at(_ id: String) -> Int { addonOrder.firstIndex(of: id) ?? 99 }
        let displaceable = group != nil || hdrMayCome || !providerFirst || waiting.contains { at($0) < at(pick.addonId) }
        return displaceable ? .wait : .play(pick)
    }
}

// MARK: - The user's own source order

/// The two kinds of provider. On the server every provider is an addon; the kind is kept so the
/// rules read the same as ROVE's.
public enum ProviderKind: String, CaseIterable, Codable, Sendable {
    case servers, addons

    public var label: String { self == .servers ? "Media servers" : "Addons" }
}

/// A rule the user's own order sorts by.
public enum SortRule: String, CaseIterable, Codable, Sendable {
    case provider, cached, resolution, hdr, sizeDesc, sizeAsc, seeders

    public var label: String {
        switch self {
        case .provider: return "Provider order"
        case .cached: return "Cached first"
        case .resolution: return "Higher resolution first"
        case .hdr: return "HDR first"
        case .sizeDesc: return "Larger files first"
        case .sizeAsc: return "Smaller files first"
        case .seeders: return "Most seeders first"
        }
    }

    public var hint: String {
        switch self {
        case .provider: return "Your providers in the order above. Rules below this one sort inside each provider; rules above it sort across all of them."
        case .cached: return "Sources a debrid service already has, and your own servers, before ones that must be fetched."
        case .resolution: return "4K, then 1440p, 1080p, 720p and 480p. Sources that name none come last."
        case .hdr: return "Sources named as HDR or Dolby Vision before the rest."
        case .sizeDesc: return "Usually the higher bitrate. Sources that give no size come last."
        case .sizeAsc: return "Easier on a slow connection. Sources that give no size come last."
        case .seeders: return "Only torrent addons say this; sources without a count come last."
        }
    }
}

public struct OrderPrefs: Equatable, Codable, Sendable {
    public var customOrder = false
    public var kindOrder: [ProviderKind] = [.servers, .addons]
    public var providerOrder: [String] = []
    public var sortRules: [SortRule] = [.provider]
    /// 0 for all of them.
    public var perProviderLimit = 0

    public init() {}
}

public enum SourceOrder {
    public static func isServer(_ providerId: String) -> Bool { providerId.hasPrefix("server:") }

    /// The rules in effect: each once, and only the first of the two size rules.
    public static func activeRules(_ rules: [SortRule]) -> [SortRule] {
        var out: [SortRule] = []
        for r in rules where !out.contains(r) {
            if (r == .sizeAsc && out.contains(.sizeDesc)) || (r == .sizeDesc && out.contains(.sizeAsc)) { continue }
            out.append(r)
        }
        return out
    }

    /// Both kinds, in the user's order; one missing from what was saved goes last.
    public static func kindsInOrder(_ order: [ProviderKind]) -> [ProviderKind] {
        var out: [ProviderKind] = []
        for k in order where !out.contains(k) { out.append(k) }
        return out + ProviderKind.allCases.filter { !out.contains($0) }
    }

    /// `ids` in the user's order: the ones they placed first, then the rest as they come.
    public static func inPersonOrder(_ ids: [String], _ placed: [String]) -> [String] {
        let at = Dictionary(placed.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return ids.enumerated().sorted { (at[$0.element] ?? .max, $0.offset) < (at[$1.element] ?? .max, $1.offset) }.map(\.element)
    }

    /// Provider ids in the order their sources are listed. Without the user's own order: the
    /// media servers, then the addons as installed.
    public static func providerRanking(servers: [String], addons: [String], _ prefs: OrderPrefs) -> [String] {
        guard prefs.customOrder else { return servers + addons }
        let byKind: [ProviderKind: [String]] = [.servers: inPersonOrder(servers, prefs.providerOrder),
                                                .addons: inPersonOrder(addons, prefs.providerOrder)]
        return kindsInOrder(prefs.kindOrder).flatMap { byKind[$0] ?? [] }
    }

    /// Whether the provider decides the order before anything else does. Then a source from a
    /// provider further down never comes ahead of one further up, so Play need not wait for the
    /// slower providers.
    public static func providerLeads(_ prefs: OrderPrefs) -> Bool {
        guard prefs.customOrder else { return true }
        let rules = activeRules(prefs.sortRules)
        return rules.isEmpty || rules.first == .provider
    }

    private struct Row {
        var s: SourcedStream
        var d: SourceDetails
        var provider: Int
        /// Starts at once: a debrid service has it, or it is on the user's own server.
        var cached: Bool
        var base: Int
        var aside: Bool
    }

    /// Higher first, and "says nothing" last.
    private static func desc(_ a: Double?, _ b: Double?) -> Int {
        let x = a ?? -1, y = b ?? -1
        return x == y ? 0 : (x > y ? -1 : 1)
    }

    private static func compare(_ rule: SortRule, _ a: Row, _ b: Row) -> Int {
        switch rule {
        case .provider: return a.provider == b.provider ? 0 : (a.provider < b.provider ? -1 : 1)
        case .cached: return a.cached == b.cached ? 0 : (a.cached ? -1 : 1)
        case .resolution: return desc(a.d.height > 0 ? Double(a.d.height) : nil, b.d.height > 0 ? Double(b.d.height) : nil)
        case .hdr: return a.d.isHDR == b.d.isHDR ? 0 : (a.d.isHDR ? -1 : 1)
        case .sizeDesc: return desc(a.d.sizeBytes, b.d.sizeBytes)
        case .sizeAsc:
            // Smaller first, but a source that gives no size still goes last.
            let x = a.d.sizeBytes ?? .infinity, y = b.d.sizeBytes ?? .infinity
            return x == y ? 0 : (x < y ? -1 : 1)
        case .seeders: return desc(a.d.seeders.map(Double.init), b.d.seeders.map(Double.init))
        }
    }

    /// Every source found, in the order it is listed and picked from: by provider and each
    /// provider's own order, or by the user's own rules and limit; sources a quality preference
    /// sets aside go below the rest. `ranking` is `providerRanking`'s answer.
    public static func arrange(_ streams: [SourcedStream], ranking: [String], prefs: OrderPrefs, rules: PickRules) -> [SourcedStream] {
        let base = SourcePicker.order(streams, addonOrder: ranking)
        let quality = rules.maxResolution != nil || rules.avoidDolbyVision
        guard prefs.customOrder || quality else { return base }
        let place = Dictionary(ranking.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var rows = base.enumerated().map { i, s -> Row in
            let d = SourceDetails.of(s.stream)
            return Row(s: s, d: d, provider: place[s.addonId] ?? 99, cached: d.cached || isServer(s.addonId), base: i,
                       aside: s.stream.playableURL != nil && SourcePicker.setAside(s.stream, rules) != nil)
        }
        if prefs.customOrder {
            let active = activeRules(prefs.sortRules)
            rows.sort { a, b in
                for rule in active {
                    let d = compare(rule, a, b)
                    if d != 0 { return d < 0 }
                }
                return a.base < b.base
            }
        }
        rows = rows.filter { !$0.aside } + rows.filter(\.aside)
        if prefs.customOrder, prefs.perProviderLimit > 0 {
            var taken: [String: Int] = [:]
            rows = rows.filter { r in
                // Rows without a link (an addon's notes) are not sources and do not count.
                guard r.s.stream.playableURL != nil else { return true }
                let n = taken[r.s.addonId, default: 0]
                taken[r.s.addonId] = n + 1
                return n < prefs.perProviderLimit
            }
        }
        return rows.map(\.s)
    }
}
