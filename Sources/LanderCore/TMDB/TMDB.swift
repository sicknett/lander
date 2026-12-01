import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// TMDB's answers Lander reads: finding a title by IMDb id, a title's details with its art,
/// people and age ratings, and a season's episodes. Works with a v3 key or a v4 read token. The
/// key is never logged, and nothing is asked without one.
public actor TMDB {
    private static let api = "https://api.themoviedb.org/3"

    private struct Kept {
        let until: Date
        let data: Data
    }

    private var kept: [String: Kept] = [:]
    private var asking: [String: Task<Data?, Error>] = [:]
    private let key: @Sendable () -> String?
    private let http: HTTPClient
    public var language = "en-US"

    public init(key: @escaping @Sendable () -> String?, http: HTTPClient = .shared) {
        self.key = key
        self.http = http
    }

    public nonisolated var hasKey: Bool { key() != nil }

    public func setLanguage(_ language: String) { self.language = language }

    static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }

    /// The answer, nil when TMDB has no such thing or there is no key.
    func data(_ path: String, _ params: [String: String], keepFor ttl: TimeInterval) async throws -> Data? {
        guard let key = key(), !key.isEmpty else { return nil }
        var params = params
        if params["language"] == nil { params["language"] = language }
        let query = params.sorted { $0.key < $1.key }
        let cacheKey = path + "?" + query.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        if let hit = kept[cacheKey], hit.until > Date() { return hit.data }
        if let running = asking[cacheKey] { return try await running.value }

        guard var parts = URLComponents(string: Self.api + path) else { return nil }
        var items = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        let bearer = key.hasPrefix("eyJ")
        if !bearer { items.append(URLQueryItem(name: "api_key", value: key)) }
        parts.queryItems = items
        guard let url = parts.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if bearer { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let http = self.http
        let task = Task<Data?, Error> {
            var attempt = 0
            while true {
                let (data, response) = try await http.data(request)
                if response.statusCode == 404 { return nil }
                // TMDB asks clients to wait when they ask too fast.
                if response.statusCode == 429, attempt < 2 {
                    attempt += 1
                    try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
                    continue
                }
                guard (200..<300).contains(response.statusCode) else { throw HTTPStatusError(code: response.statusCode) }
                return data
            }
        }
        asking[cacheKey] = task
        defer { asking[cacheKey] = nil }
        let data = try await task.value
        if let data, ttl > 0 {
            kept[cacheKey] = Kept(until: Date().addingTimeInterval(ttl), data: data)
            if kept.count > 3000 { kept = kept.filter { $0.value.until > Date() } }
        }
        return data
    }

    func get<T: Decodable>(_ type: T.Type, _ path: String, _ params: [String: String] = [:], keepFor ttl: TimeInterval = 12 * 3600) async throws -> T? {
        guard let data = try await data(path, params, keepFor: ttl) else { return nil }
        return try Self.decoder.decode(T.self, from: data)
    }

    public func forgetAll() { kept = [:] }

    // MARK: Questions

    public enum Kind: String, Sendable { case movie, tv }

    private struct FindAnswer: Decodable {
        struct Hit: Decodable { var id: Int }
        var movieResults: [Hit]?
        var tvResults: [Hit]?
    }

    /// The TMDB id an IMDb id names.
    public func find(imdb: String, kind: Kind) async throws -> Int? {
        let answer = try await get(FindAnswer.self, "/find/\(imdb)", ["external_source": "imdb_id"], keepFor: 7 * 24 * 3600)
        return kind == .movie ? answer?.movieResults?.first?.id : answer?.tvResults?.first?.id
    }

    /// The TMDB id a TVDB id names.
    public func find(tvdb: Int, kind: Kind) async throws -> Int? {
        let answer = try await get(FindAnswer.self, "/find/\(tvdb)", ["external_source": "tvdb_id"], keepFor: 7 * 24 * 3600)
        return kind == .movie ? answer?.movieResults?.first?.id : answer?.tvResults?.first?.id
    }

    public func details(_ kind: Kind, _ id: Int) async throws -> TMDBDetails? {
        let lang = String(language.prefix(2))
        let extra = kind == .movie ? "release_dates" : "content_ratings"
        return try await get(TMDBDetails.self, "/\(kind.rawValue)/\(id)", [
            "append_to_response": "images,credits,external_ids,\(extra)",
            "include_image_language": lang == "en" ? "en,null" : "\(lang),en,null",
        ], keepFor: 12 * 3600)
    }

    public func season(_ tvId: Int, _ number: Int) async throws -> TMDBSeason? {
        try await get(TMDBSeason.self, "/tv/\(tvId)/season/\(number)", [:], keepFor: 6 * 3600)
    }

    /// Whether TMDB accepts `key`. False means it refused it; a throw means TMDB could not be asked.
    public static func check(_ key: String, http: HTTPClient = .shared) async throws -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: api + "/configuration") else { return false }
        var request: URLRequest
        if key.hasPrefix("eyJ") {
            request = URLRequest(url: parts.url!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        } else {
            parts.queryItems = [URLQueryItem(name: "api_key", value: key)]
            request = URLRequest(url: parts.url!)
        }
        request.timeoutInterval = 15
        let (_, response) = try await http.data(request)
        if [401, 403, 404].contains(response.statusCode) { return false }
        guard (200..<300).contains(response.statusCode) else { throw HTTPStatusError(code: response.statusCode) }
        return true
    }
}

// MARK: - Shapes

public struct TMDBDetails: Decodable, Sendable {
    public struct Genre: Decodable, Sendable { public var name: String? }
    public struct Picture: Decodable, Sendable {
        public var filePath: String
        public var iso6391: String?
        public var voteAverage: Double?
    }
    public struct Images: Decodable, Sendable {
        public var logos: [Picture]?
        public var posters: [Picture]?
        public var backdrops: [Picture]?
    }
    public struct Person: Decodable, Sendable {
        public var name: String?
        public var character: String?
        public var job: String?
        public var order: Int?
    }
    public struct Credits: Decodable, Sendable {
        public var cast: [Person]?
        public var crew: [Person]?
    }
    public struct ExternalIds: Decodable, Sendable {
        public var imdbId: String?
        public var tvdbId: Int?
    }
    public struct SeasonRef: Decodable, Sendable {
        public var seasonNumber: Int
        public var posterPath: String?
        public var episodeCount: Int?
    }
    public struct Wrapped<T: Decodable & Sendable>: Decodable, Sendable { public var results: [T]? }
    public struct ReleaseCountry: Decodable, Sendable {
        public struct Release: Decodable, Sendable { public var certification: String? }
        public var iso31661: String
        public var releaseDates: [Release]?
    }
    public struct ContentRating: Decodable, Sendable {
        public var iso31661: String
        public var rating: String?
    }

    public var id: Int
    public var title: String?
    public var name: String?
    public var overview: String?
    public var tagline: String?
    public var status: String?
    public var releaseDate: String?
    public var firstAirDate: String?
    public var lastAirDate: String?
    public var runtime: Int?
    public var episodeRunTime: [Int]?
    public var voteAverage: Double?
    public var genres: [Genre]?
    public var posterPath: String?
    public var backdropPath: String?
    public var imdbId: String?
    public var images: Images?
    public var credits: Credits?
    public var externalIds: ExternalIds?
    public var seasons: [SeasonRef]?
    public var releaseDates: Wrapped<ReleaseCountry>?
    public var contentRatings: Wrapped<ContentRating>?

    /// The age rating in the US, else the first given.
    public var certification: String? {
        if let countries = releaseDates?.results {
            let pick = countries.first { $0.iso31661 == "US" } ?? countries.first
            return pick?.releaseDates?.compactMap(\.certification).first { !$0.isEmpty }
        }
        if let ratings = contentRatings?.results {
            return (ratings.first { $0.iso31661 == "US" } ?? ratings.first)?.rating.flatMap { $0.isEmpty ? nil : $0 }
        }
        return nil
    }

    /// The best logo in the wanted language, else English, else any.
    public func logo(language: String) -> String? {
        let logos = images?.logos ?? []
        let lang = String(language.prefix(2))
        let pick = logos.first { $0.iso6391 == lang } ?? logos.first { $0.iso6391 == "en" } ?? logos.first
        return pick?.filePath
    }
}

public struct TMDBSeason: Decodable, Sendable {
    public struct Episode: Decodable, Sendable {
        public var episodeNumber: Int
        public var name: String?
        public var overview: String?
        public var airDate: String?
        public var stillPath: String?
        public var runtime: Int?
        public var voteAverage: Double?
    }
    public var seasonNumber: Int?
    public var name: String?
    public var posterPath: String?
    public var episodes: [Episode]?
}
