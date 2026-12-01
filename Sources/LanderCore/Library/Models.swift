import Foundation

public enum ItemKind: String, Codable, Sendable {
    case movie, series, season, episode

    /// Jellyfin's name for it.
    public var jellyfinType: String {
        switch self {
        case .movie: return "Movie"
        case .series: return "Series"
        case .season: return "Season"
        case .episode: return "Episode"
        }
    }

    public var isFolder: Bool { self == .series || self == .season }
    public var isPlayable: Bool { self == .movie || self == .episode }
}

/// A film, show, season or episode as Lander keeps it: what clients are shown, with the ids that
/// tie it to addons and TMDB. Pictures are either full addresses or `tmdb:/path.jpg`, which the
/// image endpoint turns into TMDB addresses at the size a client asks for.
public struct Title: Codable, Sendable, Equatable {
    public var id: String
    /// The stable key the id is made from: `movie:tt0111161`, `series:tt0944947`,
    /// `season:tt0944947:1`, `episode:tt0944947:1:2`.
    public var key: String
    public var kind: ItemKind
    /// The id addons know: the title's id, or for an episode the video id (`tt0944947:1:2`).
    public var contentId: String
    public var name: String
    public var overview: String?
    public var tagline: String?
    public var year: Int?
    public var endYear: Int?
    /// `yyyy-mm-dd`.
    public var premiere: String?
    public var rating: Double?
    public var officialRating: String?
    public var genres: [String] = []
    public var runtimeMinutes: Int?
    public var cast: [String] = []
    public var directors: [String] = []
    public var writers: [String] = []
    public var poster: String?
    public var backdrop: String?
    public var logo: String?
    /// An episode's still.
    public var thumb: String?
    public var imdb: String?
    public var tmdb: Int?
    public var tvdb: Int?
    /// A show's status: Continuing or Ended.
    public var status: String?
    public var seriesId: String?
    public var seriesName: String?
    public var seasonId: String?
    public var season: Int?
    public var episode: Int?
    /// Seconds since 1970 when Lander first saw it.
    public var added: Double
    /// When its full details were last read (a show's episodes, TMDB's extras); nil for a title
    /// known only from a catalogue.
    public var detailed: Double?
    /// When TMDB's details were last merged in.
    public var enriched: Double?
    /// The addon whose catalogue listed it: asked for its details and sources even when its id
    /// is one only that addon knows.
    public var origin: String?

    public init(key: String, kind: ItemKind, contentId: String, name: String, added: Double = Date().timeIntervalSince1970) {
        self.id = StableID.make(key)
        self.key = key
        self.kind = kind
        self.contentId = contentId
        self.name = name
        self.added = added
    }

    public var sortName: String {
        let lower = name.lowercased()
        for article in ["the ", "a ", "an "] where lower.hasPrefix(article) {
            return String(lower.dropFirst(article.count))
        }
        return lower
    }

    /// The type addons use.
    public var addonType: String { kind == .movie ? "movie" : "series" }

    public static func movieKey(_ contentId: String) -> String { "movie:\(contentId)" }
    public static func seriesKey(_ contentId: String) -> String { "series:\(contentId)" }
    public static func seasonKey(_ seriesContentId: String, _ season: Int) -> String { "season:\(seriesContentId):\(season)" }
    public static func episodeKey(_ seriesContentId: String, _ season: Int, _ episode: Int) -> String {
        "episode:\(seriesContentId):\(season):\(episode)"
    }
}

/// A catalogue the admin turned into a library.
public struct LibraryInfo: Codable, Sendable, Equatable {
    public var id: String
    public var addonId: String
    public var type: String
    public var catalogId: String
    public var name: String
    public var position: Int
    /// How many titles to keep from the catalogue (pages are read until this many).
    public var limit: Int
    public var refreshed: Double?

    public static func key(addonId: String, type: String, catalogId: String) -> String {
        "library:\(addonId):\(type):\(catalogId)"
    }

    public init(addonId: String, type: String, catalogId: String, name: String, position: Int, limit: Int = 200) {
        self.id = StableID.make(Self.key(addonId: addonId, type: type, catalogId: catalogId))
        self.addonId = addonId
        self.type = type
        self.catalogId = catalogId
        self.name = name
        self.position = position
        self.limit = limit
    }

    /// Jellyfin's collection type for it.
    public var collectionType: String { type == "series" ? "tvshows" : "movies" }
}

public struct User: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var passwordHash: String
    public var isAdmin: Bool
    public var created: Double
    public var lastLogin: Double?
    public var lastActivity: Double?
}

public struct Session: Sendable, Equatable {
    public var token: String
    public var userId: String
    public var deviceId: String
    public var deviceName: String
    public var client: String
    public var version: String
    public var created: Double
    public var lastSeen: Double
}

/// One user's state for one item.
public struct UserItemData: Codable, Sendable, Equatable {
    public var positionTicks: Int64 = 0
    public var playCount: Int = 0
    public var played = false
    public var favorite = false
    public var lastPlayed: Double?
    /// The file's own length, when a player reported it (it can differ from the title's runtime).
    public var runtimeTicks: Int64?

    public init() {}
}
