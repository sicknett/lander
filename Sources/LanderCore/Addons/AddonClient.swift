import Foundation

public enum LanderVersion {
    public static let version = "0.1.0"
}

/// Talks to Stremio-protocol addons and remembers answers for a while, so the same question is
/// not asked twice in quick succession. Addon links can carry keys: nothing here logs a link.
public actor AddonClient {
    public static let shared = AddonClient()

    private struct Kept {
        let until: Date
        let data: Data
    }

    private var kept: [URL: Kept] = [:]
    private var asking: [URL: Task<Data, Error>] = [:]
    private let http: HTTPClient

    public init(http: HTTPClient = .shared) {
        self.http = http
    }

    // MARK: Links

    /// Accepts `stremio://` links and links without `/manifest.json`.
    public nonisolated static func manifestURL(from text: String) -> URL? {
        var link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else { return nil }
        if link.lowercased().hasPrefix("stremio://") { link = "https://" + link.dropFirst("stremio://".count) }
        if !link.contains("://") { link = "https://" + link }
        guard var parts = URLComponents(string: link), let scheme = parts.scheme?.lowercased(),
              scheme == "http" || scheme == "https", parts.host?.isEmpty == false else { return nil }
        if !parts.path.lowercased().hasSuffix("/manifest.json") {
            parts.path = (parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path) + "/manifest.json"
        }
        return parts.url
    }

    /// Where an addon's resources live: its manifest link without the file name.
    public nonisolated static func base(of manifestLink: String) -> String {
        var link = manifestLink
        if let query = link.firstIndex(of: "?") { link = String(link[..<query]) }
        if link.lowercased().hasSuffix("/manifest.json") { link = String(link.dropLast("/manifest.json".count)) }
        return link
    }

    private static let segment: CharacterSet = {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.!~*'()")
        return allowed
    }()

    private nonisolated static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: segment) ?? text
    }

    public nonisolated static func resourceURL(_ addon: InstalledAddon, _ resource: Resource, type: String, id: String,
                                               extra: [(String, String)] = []) -> URL? {
        let extras = extra.filter { !$0.1.isEmpty }.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
        let path = "\(base(of: addon.url))/\(resource.rawValue)/\(encode(type))/\(encode(id))\(extras.isEmpty ? "" : "/\(extras)").json"
        return URL(string: path)
    }

    // MARK: Fetching

    private func fetch(_ url: URL, keepFor ttl: TimeInterval, timeout: TimeInterval) async throws -> Data {
        if let hit = kept[url], hit.until > Date() { return hit.data }
        if let running = asking[url] { return try await running.value }
        let http = self.http
        // An addon's own resources may be on its own (home) host; a redirect anywhere else private is refused.
        let task = Task<Data, Error> { try await http.get(url, timeout: timeout, limit: Limits.json, destination: .outside(allowedHost: url.host)) }
        asking[url] = task
        defer { asking[url] = nil }
        let data = try await task.value
        if ttl > 0 {
            kept[url] = Kept(until: Date().addingTimeInterval(ttl), data: data)
            keptBytes += data.count
            if keptBytes > Self.maxKeptBytes || kept.count > 2000 { trim() }
        }
        return data
    }

    /// Kept answers stay under this many bytes (a show's meta answer can be large), so memory
    /// stays small; what is parsed from them is saved in the database anyway.
    private static let maxKeptBytes = 16 << 20
    private var keptBytes = 0

    private func trim() {
        let now = Date()
        kept = kept.filter { $0.value.until > now }
        // Still too much: the answers closest to expiring go first.
        if kept.reduce(0, { $0 + $1.value.data.count }) > Self.maxKeptBytes / 2 {
            var total = 0
            kept = Dictionary(uniqueKeysWithValues: kept.sorted { $0.value.until > $1.value.until }.filter { entry in
                total += entry.value.data.count
                return total <= Self.maxKeptBytes / 2
            }.map { ($0.key, $0.value) })
        }
        keptBytes = kept.reduce(0) { $0 + $1.value.data.count }
    }

    public func forget(_ url: URL) { kept[url] = nil }

    public func forgetAll() {
        kept = [:]
        keptBytes = 0
    }

    public func manifest(_ url: URL) async throws -> Manifest {
        try JSONDecoder().decode(Manifest.self, from: try await fetch(url, keepFor: 0, timeout: 20))
    }

    private struct Metas: Decodable {
        var metas: [Meta]
        enum CodingKeys: String, CodingKey { case metas }
        init(from decoder: Decoder) throws {
            metas = (try decoder.container(keyedBy: CodingKeys.self)).list(.metas) ?? []
        }
    }

    private struct OneMeta: Decodable {
        var meta: Meta?
        enum CodingKeys: String, CodingKey { case meta }
        init(from decoder: Decoder) throws {
            meta = (try decoder.container(keyedBy: CodingKeys.self)).value(.meta)
        }
    }

    private struct Streams: Decodable {
        var streams: [StreamLink]
        enum CodingKeys: String, CodingKey { case streams }
        init(from decoder: Decoder) throws {
            streams = (try decoder.container(keyedBy: CodingKeys.self)).list(.streams) ?? []
        }
    }

    private struct Subtitles: Decodable {
        var subtitles: [SubtitleRef]
        enum CodingKeys: String, CodingKey { case subtitles }
        init(from decoder: Decoder) throws {
            subtitles = (try decoder.container(keyedBy: CodingKeys.self)).list(.subtitles) ?? []
        }
    }

    /// One page of a catalogue. `fresh` asks the addon again even if an answer is kept.
    public func catalog(_ addon: InstalledAddon, type: String, id: String, extra: [(String, String)] = [], fresh: Bool = false) async throws -> [Meta] {
        guard let url = Self.resourceURL(addon, .catalog, type: type, id: id, extra: extra) else { return [] }
        if fresh { kept[url] = nil }
        let answer = try JSONDecoder().decode(Metas.self, from: try await fetch(url, keepFor: 600, timeout: 25))
        return answer.metas.filter { !$0.id.isEmpty && !$0.name.isEmpty && ($0.type == "movie" || $0.type == "series" || $0.type.isEmpty) }
    }

    /// A title's full details from the first addon, in the admin's order, that knows it.
    public func meta(type: String, id: String, from addons: [InstalledAddon], fresh: Bool = false) async throws -> Meta? {
        var failure: Error?
        for addon in addons {
            guard let url = Self.resourceURL(addon, .meta, type: type, id: id) else { continue }
            if fresh { kept[url] = nil }
            do {
                let data = try await fetch(url, keepFor: 3600, timeout: 20)
                if var meta = try JSONDecoder().decode(OneMeta.self, from: data).meta, !meta.id.isEmpty {
                    if meta.type.isEmpty { meta.type = type }
                    return meta
                }
            } catch let status as HTTPStatusError where status.code == 404 {
                // An addon answers 404 for a title it does not have: that is an answer.
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if failure == nil { failure = error }
            }
        }
        if let failure { throw failure }
        return nil
    }

    public func streams(_ addon: InstalledAddon, type: String, id: String, timeout: TimeInterval) async throws -> [SourcedStream] {
        guard let url = Self.resourceURL(addon, .stream, type: type, id: id) else { return [] }
        let answer = try JSONDecoder().decode(Streams.self, from: try await fetch(url, keepFor: 0, timeout: timeout))
        let host = OutboundGuard.host(of: addon.url)
        return answer.streams.enumerated().map {
            SourcedStream(stream: $1, addonId: addon.manifest.id, addonName: addon.manifest.name, rank: $0, addonHost: host)
        }
    }

    public func subtitles(_ addon: InstalledAddon, type: String, id: String, for stream: StreamLink?) async -> [SubtitleRef] {
        var extra: [(String, String)] = []
        if let hash = stream?.videoHash { extra.append(("videoHash", hash)) }
        if let size = stream?.videoSize { extra.append(("videoSize", String(Int(size)))) }
        if let filename = stream?.filename { extra.append(("filename", filename)) }
        guard let url = Self.resourceURL(addon, .subtitles, type: type, id: id, extra: extra),
              let data = try? await fetch(url, keepFor: 1800, timeout: 10) else { return [] }
        let host = OutboundGuard.host(of: addon.url)
        return ((try? JSONDecoder().decode(Subtitles.self, from: data))?.subtitles ?? []).map {
            var s = $0
            s.originHost = host
            return s
        }
    }
}
