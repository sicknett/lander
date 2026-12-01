import Foundation

// The addon protocol's shapes (the Stremio addon protocol). Addons are loose about types: a
// rating may be text or a number, a list may hold one bad entry. Everything here is read
// forgivingly, so one odd field never loses a whole catalogue.

// MARK: - Forgiving decoding

/// A value an addon sends as text or as a number, read as text.
public struct Flexible: Codable, Hashable, Sendable {
    public let text: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { text = s }
        else if let i = try? c.decode(Int.self) { text = String(i) }
        else if let d = try? c.decode(Double.self) { text = String(d) }
        else if let b = try? c.decode(Bool.self) { text = b ? "true" : "false" }
        else { throw DecodingError.typeMismatch(String.self, .init(codingPath: decoder.codingPath, debugDescription: "not text or a number")) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(text)
    }
}

/// A list that keeps the entries it can read and drops the rest.
struct Lossy<Element: Decodable>: Decodable {
    var elements: [Element] = []

    private struct Anything: Decodable {}

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        while !c.isAtEnd {
            if let element = try? c.decode(Element.self) { elements.append(element) } else { _ = try? c.decode(Anything.self) }
        }
    }
}

extension KeyedDecodingContainer {
    func text(_ key: Key) -> String? {
        (try? decodeIfPresent(Flexible.self, forKey: key))?.text
    }

    func int(_ key: Key) -> Int? {
        guard let text = text(key) else { return nil }
        return Int(text) ?? Double(text).map { Int($0) }
    }

    func flag(_ key: Key) -> Bool? {
        try? decodeIfPresent(Bool.self, forKey: key)
    }

    func list<T: Decodable>(_ key: Key, of type: T.Type = T.self) -> [T]? {
        (try? decodeIfPresent(Lossy<T>.self, forKey: key))?.elements
    }

    func value<T: Decodable>(_ key: Key, of type: T.Type = T.self) -> T? {
        try? decodeIfPresent(T.self, forKey: key)
    }
}

// MARK: - Manifest

public struct ManifestExtra: Codable, Hashable, Sendable {
    public var name: String
    public var isRequired: Bool?
    public var options: [String]?

    enum CodingKeys: String, CodingKey { case name, isRequired, options }

    public init(name: String, isRequired: Bool? = nil, options: [String]? = nil) {
        self.name = name
        self.isRequired = isRequired
        self.options = options
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        isRequired = c.flag(.isRequired)
        options = c.list(.options)
    }
}

public struct ManifestCatalog: Codable, Hashable, Sendable {
    public var type: String
    public var id: String
    public var name: String?
    public var extra: [ManifestExtra]?
    /// Older form of `extra`.
    public var extraSupported: [String]?
    public var extraRequired: [String]?
    public var genres: [String]?
    public var showInHome: Bool?

    enum CodingKeys: String, CodingKey { case type, id, name, extra, extraSupported, extraRequired, genres, showInHome }

    public init(type: String, id: String, name: String?, extra: [ManifestExtra]? = nil, showInHome: Bool? = nil) {
        self.type = type
        self.id = id
        self.name = name
        self.extra = extra
        self.showInHome = showInHome
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        id = try c.decode(String.self, forKey: .id)
        name = c.text(.name)
        extra = c.list(.extra)
        extraSupported = c.list(.extraSupported)
        extraRequired = c.list(.extraRequired)
        genres = c.list(.genres)
        showInHome = c.flag(.showInHome)
    }

    public var extras: [ManifestExtra] {
        extra ?? (extraSupported ?? []).map { ManifestExtra(name: $0, isRequired: (extraRequired ?? []).contains($0)) }
    }

    public var requiredExtras: [String] { extras.filter { $0.isRequired == true }.map(\.name) }

    public func supports(_ name: String) -> Bool { extras.contains { $0.name == name } }

    /// Can be listed as a library: nothing is required to ask for it, and it holds films or shows.
    public var canBeLibrary: Bool {
        requiredExtras.isEmpty && (type == "movie" || type == "series")
    }

    /// Can be searched: it takes a search term and needs nothing else.
    public var canSearch: Bool {
        supports("search") && requiredExtras.allSatisfy { $0 == "search" } && (type == "movie" || type == "series")
    }
}

/// A manifest lists a resource either by name alone or with the types and ids it covers.
public enum ManifestResource: Codable, Hashable, Sendable {
    case name(String)
    case detailed(name: String, types: [String]?, idPrefixes: [String]?)

    private enum CodingKeys: String, CodingKey { case name, types, idPrefixes }

    public init(from decoder: Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) {
            self = .name(name)
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self = .detailed(name: try c.decode(String.self, forKey: .name), types: c.list(.types), idPrefixes: c.list(.idPrefixes))
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .name(let name):
            var c = encoder.singleValueContainer()
            try c.encode(name)
        case .detailed(let name, let types, let idPrefixes):
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(name, forKey: .name)
            try c.encodeIfPresent(types, forKey: .types)
            try c.encodeIfPresent(idPrefixes, forKey: .idPrefixes)
        }
    }
}

public struct Manifest: Codable, Hashable, Sendable {
    public struct Hints: Codable, Hashable, Sendable {
        public var configurable: Bool?
        public var configurationRequired: Bool?
        public var adult: Bool?
        public var p2p: Bool?
    }

    public var id: String
    public var version: String?
    public var name: String
    public var description: String?
    public var logo: String?
    public var types: [String]?
    public var resources: [ManifestResource]
    public var catalogs: [ManifestCatalog]
    public var idPrefixes: [String]?
    public var behaviorHints: Hints?

    enum CodingKeys: String, CodingKey { case id, version, name, description, logo, types, resources, catalogs, idPrefixes, behaviorHints }

    public init(id: String, name: String, types: [String], resources: [ManifestResource], catalogs: [ManifestCatalog], idPrefixes: [String]? = nil) {
        self.id = id
        self.name = name
        self.types = types
        self.resources = resources
        self.catalogs = catalogs
        self.idPrefixes = idPrefixes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.text(.name) ?? id
        version = c.text(.version)
        description = c.text(.description)
        logo = c.text(.logo)
        types = c.list(.types)
        resources = c.list(.resources) ?? []
        catalogs = c.list(.catalogs) ?? []
        idPrefixes = c.list(.idPrefixes)
        behaviorHints = c.value(.behaviorHints)
    }
}

/// The resources an addon can be asked for.
public enum Resource: String, Sendable {
    case catalog, meta, stream, subtitles
}

/// An addon the admin added: its manifest link (which can carry a secret, so it is kept only in
/// the database and never logged) and what it said it offers.
public struct InstalledAddon: Codable, Hashable, Sendable, Identifiable {
    public var url: String
    public var manifest: Manifest
    public var enabled: Bool
    public var position: Int
    /// Set when the admin added the addon at a home or local address: the addresses and port its
    /// own files may be fetched from (`OutboundGuard`). Nil for an addon on a public address.
    public var home: HomeAccess?

    public var id: String { manifest.id }

    public init(url: String, manifest: Manifest, enabled: Bool = true, position: Int = 0, home: HomeAccess? = nil) {
        self.url = url
        self.manifest = manifest
        self.enabled = enabled
        self.position = position
        self.home = home
    }

    private func spec(_ resource: Resource) -> (types: [String]?, idPrefixes: [String]?)? {
        for entry in manifest.resources {
            switch entry {
            case .name(let name) where name == resource.rawValue:
                return (manifest.types, manifest.idPrefixes)
            case .detailed(let name, let types, let idPrefixes) where name == resource.rawValue:
                return (types ?? manifest.types, idPrefixes ?? manifest.idPrefixes)
            default:
                continue
            }
        }
        return nil
    }

    public func provides(_ resource: Resource) -> Bool { spec(resource) != nil }

    /// Whether this addon answers `resource` for this type and id. Id prefixes do not apply to
    /// catalogues.
    public func answers(_ resource: Resource, type: String, id: String?) -> Bool {
        guard enabled, let spec = spec(resource) else { return false }
        if let types = spec.types, !types.isEmpty, !types.contains(type) { return false }
        if resource != .catalog, let id, !ContentID.matches(id, prefixes: spec.idPrefixes) { return false }
        return true
    }

    /// The link with anything after the host hidden, for showing in the dashboard: addon links
    /// often carry a key in their path or query.
    public var maskedURL: String {
        guard let parts = URLComponents(string: url), let host = parts.host else { return "(hidden)" }
        let scheme = parts.scheme ?? "https"
        let hidden = parts.path.count > "/manifest.json".count || parts.query != nil
        return "\(scheme)://\(host)\(parts.port.map { ":\($0)" } ?? "")\(hidden ? "/…" : "")/manifest.json"
    }
}

// MARK: - Titles

public struct Video: Codable, Hashable, Sendable {
    public var id: String
    public var title: String?
    public var released: String?
    public var season: Int?
    public var episode: Int?
    public var thumbnail: String?
    public var overview: String?

    enum CodingKeys: String, CodingKey { case id, title, name, released, season, episode, number, thumbnail, overview, description }

    public init(id: String, title: String? = nil, released: String? = nil, season: Int? = nil, episode: Int? = nil,
                thumbnail: String? = nil, overview: String? = nil) {
        self.id = id
        self.title = title
        self.released = released
        self.season = season
        self.episode = episode
        self.thumbnail = thumbnail
        self.overview = overview
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = c.text(.title) ?? c.text(.name)
        released = c.text(.released)
        season = c.int(.season)
        episode = c.int(.episode) ?? c.int(.number)
        thumbnail = c.text(.thumbnail)
        overview = c.text(.overview) ?? c.text(.description)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(released, forKey: .released)
        try c.encodeIfPresent(season, forKey: .season)
        try c.encodeIfPresent(episode, forKey: .episode)
        try c.encodeIfPresent(thumbnail, forKey: .thumbnail)
        try c.encodeIfPresent(overview, forKey: .overview)
    }
}

/// A title as a catalogue lists it, and (with `videos` and the rest filled) as its meta answer
/// gives it.
public struct Meta: Codable, Hashable, Sendable {
    public var id: String
    public var type: String
    public var name: String
    public var poster: String?
    public var background: String?
    public var logo: String?
    public var description: String?
    public var releaseInfo: String?
    public var released: String?
    public var imdbRating: String?
    public var genres: [String]?
    public var runtime: String?
    public var cast: [String]?
    public var director: [String]?
    public var writer: [String]?
    public var imdbId: String?
    public var status: String?
    public var videos: [Video]?

    enum CodingKeys: String, CodingKey {
        case id, type, name, poster, background, logo, description, releaseInfo, released, year, imdbRating, genres, genre, runtime,
             cast, director, writer, imdb_id, status, videos
    }

    public init(id: String, type: String, name: String) {
        self.id = id
        self.type = type
        self.name = name
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = c.text(.type) ?? "movie"
        name = c.text(.name) ?? ""
        poster = c.text(.poster)
        background = c.text(.background)
        logo = c.text(.logo)
        description = c.text(.description)
        releaseInfo = c.text(.releaseInfo) ?? c.text(.year)
        released = c.text(.released)
        imdbRating = c.text(.imdbRating)
        genres = c.list(.genres) ?? c.list(.genre)
        runtime = c.text(.runtime)
        cast = c.list(.cast)
        director = c.list(.director)
        writer = c.list(.writer)
        imdbId = c.text(.imdb_id)
        status = c.text(.status)
        videos = c.list(.videos)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(type, forKey: .type)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(poster, forKey: .poster)
        try c.encodeIfPresent(background, forKey: .background)
        try c.encodeIfPresent(logo, forKey: .logo)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(releaseInfo, forKey: .releaseInfo)
        try c.encodeIfPresent(released, forKey: .released)
        try c.encodeIfPresent(imdbRating, forKey: .imdbRating)
        try c.encodeIfPresent(genres, forKey: .genres)
        try c.encodeIfPresent(runtime, forKey: .runtime)
        try c.encodeIfPresent(cast, forKey: .cast)
        try c.encodeIfPresent(director, forKey: .director)
        try c.encodeIfPresent(writer, forKey: .writer)
        try c.encodeIfPresent(imdbId, forKey: .imdb_id)
        try c.encodeIfPresent(status, forKey: .status)
        try c.encodeIfPresent(videos, forKey: .videos)
    }
}

// MARK: - Sources

public struct SubtitleRef: Codable, Hashable, Sendable {
    public var id: String?
    public var url: String
    public var lang: String?
    /// The subtitle's own name, when the addon gives one.
    public var label: String?
    /// Marked by the addon as for the deaf or hard of hearing.
    public var hearingImpaired: Bool?
    /// The home access of the addon that gave this subtitle. Set by Lander, never read from the addon.
    public var originHome: HomeAccess?

    enum CodingKeys: String, CodingKey { case id, url, lang, label, hearingImpaired }

    /// The other spellings addons use for the same things.
    private enum Other: String, CodingKey {
        case name, title, release, releaseName, filename, fileName, file_name, hearing_impaired, hi, sdh
    }

    public init(id: String? = nil, url: String, lang: String? = nil, label: String? = nil, hearingImpaired: Bool? = nil) {
        self.id = id
        self.url = url
        self.lang = lang
        self.label = label
        self.hearingImpaired = hearingImpaired
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.text(.id)
        url = try c.decode(String.self, forKey: .url)
        lang = c.text(.lang)
        let o = try? decoder.container(keyedBy: Other.self)
        let names = [c.text(.label), o?.text(.release), o?.text(.releaseName), o?.text(.filename), o?.text(.fileName),
                     o?.text(.file_name), o?.text(.name), o?.text(.title)]
        label = names.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        func yes(_ text: String?) -> Bool? {
            guard let t = text?.lowercased() else { return nil }
            return ["true", "1", "yes"].contains(t) ? true : ["false", "0", "no"].contains(t) ? false : nil
        }
        hearingImpaired = yes(c.text(.hearingImpaired)) ?? yes(o?.text(.hearing_impaired)) ?? yes(o?.text(.hi)) ?? yes(o?.text(.sdh))
    }
}

public struct StreamLink: Codable, Hashable, Sendable {
    public var url: String?
    public var ytId: String?
    public var infoHash: String?
    public var externalUrl: String?
    public var name: String?
    public var title: String?
    public var description: String?
    public var subtitles: [SubtitleRef]?
    public var bingeGroup: String?
    public var filename: String?
    public var videoSize: Double?
    public var videoHash: String?
    /// Headers the addon wants sent with every request for the stream. A source with these is
    /// proxied, since a redirect cannot carry them.
    public var requestHeaders: [String: String]?

    enum CodingKeys: String, CodingKey { case url, ytId, infoHash, externalUrl, name, title, description, subtitles, behaviorHints }
    enum HintKeys: String, CodingKey { case bingeGroup, filename, videoSize, videoHash, proxyHeaders }
    enum ProxyKeys: String, CodingKey { case request }

    public init(url: String?, name: String? = nil, title: String? = nil) {
        self.url = url
        self.name = name
        self.title = title
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = c.text(.url)
        ytId = c.text(.ytId)
        infoHash = c.text(.infoHash)
        externalUrl = c.text(.externalUrl)
        name = c.text(.name)
        title = c.text(.title)
        description = c.text(.description)
        subtitles = c.list(.subtitles)
        if let hints = try? c.nestedContainer(keyedBy: HintKeys.self, forKey: .behaviorHints) {
            bingeGroup = hints.text(.bingeGroup)
            filename = hints.text(.filename)
            videoSize = hints.text(.videoSize).flatMap(Double.init)
            videoHash = hints.text(.videoHash)
            if let proxy = try? hints.nestedContainer(keyedBy: ProxyKeys.self, forKey: .proxyHeaders) {
                requestHeaders = proxy.value(.request)
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(url, forKey: .url)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(subtitles, forKey: .subtitles)
        var hints = c.nestedContainer(keyedBy: HintKeys.self, forKey: .behaviorHints)
        try hints.encodeIfPresent(bingeGroup, forKey: .bingeGroup)
        try hints.encodeIfPresent(filename, forKey: .filename)
        try hints.encodeIfPresent(videoSize, forKey: .videoSize)
        try hints.encodeIfPresent(videoHash, forKey: .videoHash)
        if let requestHeaders {
            var proxy = hints.nestedContainer(keyedBy: ProxyKeys.self, forKey: .proxyHeaders)
            try proxy.encode(requestHeaders, forKey: .request)
        }
    }

    /// The address that can be played, if the stream is one Lander can hand over: a plain web
    /// link. Torrents, YouTube and website links are left out (no torrent engine, by design).
    public var playableURL: URL? {
        guard let url, let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return parsed
    }
}

/// A stream with the addon it came from.
public struct SourcedStream: Hashable, Sendable, Identifiable {
    public var stream: StreamLink
    public var addonId: String
    public var addonName: String
    /// Its place in its addon's list, which the addon chose.
    public var rank: Int
    /// The addon's home access: the one home or local address its files may be fetched from by
    /// Lander (`OutboundGuard`). Nil for an addon on a public address.
    public var addonHome: HomeAccess?

    public var id: String { "\(addonId)#\(rank)" }

    public init(stream: StreamLink, addonId: String, addonName: String, rank: Int, addonHome: HomeAccess? = nil) {
        self.stream = stream
        self.addonId = addonId
        self.addonName = addonName
        self.rank = rank
        self.addonHome = addonHome
    }
}

// MARK: - Ids

/// Content ids across addons: `tt0944947`, `tt0944947:1:2`, `tmdb:1399:1:2`, `kitsu:1:5`.
public enum ContentID {
    private static let namespaced: Set<String> = ["tmdb", "tvdb", "kitsu", "mal", "anilist", "anidb", "imdb", "trakt", "simkl", "tvmaze"]

    /// The title's id without its episode parts.
    public static func base(of id: String) -> String {
        let parts = id.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let take = parts.count > 1 && namespaced.contains(parts[0].lowercased()) ? 2 : 1
        let rest = parts.dropFirst(take)
        if !rest.isEmpty, rest.allSatisfy({ Int($0) != nil }) { return parts.prefix(take).joined(separator: ":") }
        return rest.isEmpty ? parts.prefix(take).joined(separator: ":") : id
    }

    public static func matches(_ id: String, prefixes: [String]?) -> Bool {
        guard let prefixes, !prefixes.isEmpty else { return true }
        return prefixes.contains { id.hasPrefix($0) }
    }

    public static func isIMDb(_ id: String) -> Bool {
        id.hasPrefix("tt") && id.count > 2 && id.dropFirst(2).allSatisfy(\.isNumber)
    }
}
