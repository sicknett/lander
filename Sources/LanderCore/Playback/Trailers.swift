import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A title's trailer: the studio's own, as IMDb keeps it, in one MP4 file of at most 1080p.
public struct Trailer: Sendable, Equatable {
    public var videoId: String
    public var name: String
    /// Seconds.
    public var runtime: Int?
    public var url: String
    public var height: Int
    /// When the signed address stops working.
    public var expiresAt: Date?
}

/// One video IMDb lists under a title.
struct IMDbVideo: Sendable, Equatable {
    struct File: Sendable, Equatable {
        var url: String
        var height: Int
        var expiresAt: Date?
    }

    var id: String
    var isTrailer: Bool
    var name: String
    var runtime: Int?
    var created: Date?
    /// MP4 files, largest first.
    var files: [File]
}

/// Trailers from IMDb's public GraphQL service: one POST per title, no key and no cookies. Its
/// answer lists the title's main videos with their kind (trailer, clip), name, length, date and
/// files; the MP4 addresses are signed and stop working about a day later, and play with no
/// header or cookie, so apps are sent straight to them. Asked only when a title is opened, and
/// kept a few hours (never past its files' expiry); a title with none is not asked again for half
/// a day, and if IMDb turns Lander away it is left alone for a quarter of an hour.
public actor Trailers {
    static let endpoint = URL(string: "https://api.graphql.imdb.com/")!
    static let query = "query TitleTrailers($id: ID!) { title(id: $id) { primaryVideos(first: 8) { edges { node { id createdDate contentType { id } name { value } runtime { value } playbackURLs { url videoMimeType videoDefinition } } } } } }"

    private struct Kept {
        var videos: [IMDbVideo]?
        var until: Date
    }

    private var kept: [String: Kept] = [:]
    private var asking: [String: Task<[IMDbVideo]?, Never>] = [:]
    private var restUntil = Date.distantPast
    private let http: HTTPClient
    private let log: LanderLog
    private let enabled: @Sendable () -> Bool

    static let keepFor: TimeInterval = 6 * 3600
    static let expiryMargin: TimeInterval = 30 * 60
    static let noneFor: TimeInterval = 12 * 3600
    static let failedFor: TimeInterval = 120
    static let restFor: TimeInterval = 15 * 60
    static let mostKept = 1000

    public init(http: HTTPClient = .shared, log: LanderLog, enabled: @escaping @Sendable () -> Bool) {
        self.http = http
        self.log = log
        self.enabled = enabled
    }

    public nonisolated var isEnabled: Bool { enabled() }

    /// The trailer as far as it is known now, without asking: `.some(nil)` when there is none,
    /// nil when IMDb has not been asked yet.
    public func known(_ imdb: String) -> Trailer?? {
        guard enabled() else { return .some(nil) }
        guard let k = kept[imdb], k.until > Date() else { return nil }
        return .some(k.videos.flatMap(Self.pick))
    }

    /// The title's trailer, asking IMDb when it is not known. `fresh` asks again (its file expired).
    public func trailer(_ imdb: String, fresh: Bool = false) async -> Trailer? {
        guard enabled(), ContentID.isIMDb(imdb) else { return nil }
        if fresh { kept[imdb] = nil }
        if let k = kept[imdb], k.until > Date() { return k.videos.flatMap(Self.pick) }
        if Date() < restUntil { return nil }
        let task = asking[imdb] ?? Task { await self.ask(imdb) }
        asking[imdb] = task
        let videos = await task.value
        asking[imdb] = nil
        keep(imdb, videos)
        return videos.flatMap(Self.pick)
    }

    private func keep(_ imdb: String, _ videos: [IMDbVideo]?) {
        let now = Date()
        var until: Date
        if let videos {
            if let pick = Self.pick(videos) {
                until = now.addingTimeInterval(Self.keepFor)
                if let expiry = pick.expiresAt { until = min(until, expiry.addingTimeInterval(-Self.expiryMargin)) }
                until = max(until, now.addingTimeInterval(Self.failedFor))
            } else {
                until = now.addingTimeInterval(Self.noneFor)
            }
        } else {
            until = now.addingTimeInterval(Self.failedFor)
        }
        kept[imdb] = Kept(videos: videos, until: until)
        if kept.count > Self.mostKept { kept = kept.filter { $0.value.until > now } }
    }

    private func ask(_ imdb: String) async -> [IMDbVideo]? {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("lander", forHTTPHeaderField: "x-imdb-client-name")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["query": Self.query, "variables": ["id": imdb]])
        do {
            let (data, response) = try await http.data(request, limit: 2 << 20, destination: .outside(home: nil))
            guard (200..<300).contains(response.statusCode), let videos = Self.parse(data) else {
                restUntil = Date().addingTimeInterval(Self.restFor)
                log.warning("IMDb did not answer for trailers (\(response.statusCode)); not asked again for a while")
                return nil
            }
            return videos
        } catch {
            log.debug("trailer for \(imdb) could not be asked: \(SafeError.describe(error))")
            return nil
        }
    }

    // MARK: Reading the answer

    /// "DEF_1080p" → 1080, "DEF_SD" → 480; 0 for what cannot be told.
    static func height(_ definition: String?) -> Int {
        var d = (definition ?? "").uppercased()
        if d.hasPrefix("DEF_") { d = String(d.dropFirst(4)) }
        switch d {
        case "SD": return 480
        case "HD": return 720
        case "FHD": return 1080
        case "4K", "UHD": return 2160
        default:
            if d.hasSuffix("P") { d = String(d.dropLast()) }
            return Int(d).flatMap { (240...4320).contains($0) ? $0 : nil } ?? 0
        }
    }

    /// When a signed address stops working (`Expires=` in seconds).
    static func expiry(_ url: String) -> Date? {
        guard let items = URLComponents(string: url)?.queryItems,
              let value = items.first(where: { $0.name.lowercased() == "expires" })?.value, let n = Double(value) else { return nil }
        return Date(timeIntervalSince1970: n > 1e11 ? n / 1000 : n)
    }

    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: text)
    }

    /// The videos in IMDb's answer; nil when it is not an answer (IMDb said what went wrong).
    static func parse(_ data: Data) -> [IMDbVideo]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let errors = root["errors"] as? [Any], !errors.isEmpty { return nil }
        guard let dataObject = root["data"] as? [String: Any] else { return nil }
        let title = dataObject["title"] as? [String: Any]
        let edges = ((title?["primaryVideos"] as? [String: Any])?["edges"] as? [[String: Any]]) ?? []
        var out: [IMDbVideo] = []
        for edge in edges {
            guard let node = edge["node"] as? [String: Any], let id = node["id"] as? String, id.hasPrefix("vi") else { continue }
            var files: [IMDbVideo.File] = []
            for p in node["playbackURLs"] as? [[String: Any]] ?? [] {
                guard let url = p["url"] as? String, url.hasPrefix("https://"), (p["videoMimeType"] as? String)?.uppercased() == "MP4" else { continue }
                let h = height(p["videoDefinition"] as? String)
                guard h > 0, !files.contains(where: { $0.height == h }) else { continue }
                files.append(.init(url: url, height: h, expiresAt: expiry(url)))
            }
            files.sort { $0.height > $1.height }
            let kind = (node["contentType"] as? [String: Any])?["id"] as? String ?? ""
            let runtime = ((node["runtime"] as? [String: Any])?["value"] as? NSNumber)?.intValue ?? (node["runtime"] as? [String: Any])?["value"] as? Int
            out.append(IMDbVideo(id: id, isTrailer: kind.lowercased().hasSuffix(".trailer"), name: ((node["name"] as? [String: Any])?["value"] as? String) ?? "",
                                 runtime: runtime.flatMap { $0 > 0 ? $0 : nil }, created: date(node["createdDate"] as? String), files: files))
        }
        return out
    }

    /// Trailers that advertise the release (tickets, a date, "watch now") rather than show the title.
    static let promo = try! NSRegularExpression(pattern: #"\b(tickets?|date announcement|announcement|watch (it )?now|now (playing|streaming)|streaming now|in theaters|tv spot|spot|featurette|sneak peek|recap|behind the scenes)\b"#, options: [.caseInsensitive])

    static func isPromo(_ name: String) -> Bool {
        promo.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    /// The file to play: the largest at most 1080p, and at least 360p.
    static func file(_ files: [IMDbVideo.File]) -> IMDbVideo.File? {
        files.filter { $0.height <= 1080 && $0.height >= 360 }.max { $0.height < $1.height }
    }

    /// The trailer to play: only what IMDb calls a trailer; among them one that is not an advert
    /// for the release, then one in HD (720p or more), then one longer than half a minute, then
    /// the newest.
    static func pick(_ videos: [IMDbVideo]) -> Trailer? {
        func rank(_ v: IMDbVideo, _ f: IMDbVideo.File) -> Int {
            (isPromo(v.name) ? 4 : 0) + (f.height >= 720 ? 0 : 2) + ((v.runtime ?? 60) < 30 ? 1 : 0)
        }
        var best: (IMDbVideo, IMDbVideo.File)?
        for v in videos where v.isTrailer {
            guard let f = file(v.files) else { continue }
            if let (bv, bf) = best {
                let a = rank(v, f), b = rank(bv, bf)
                if a > b || (a == b && (v.created ?? .distantPast) <= (bv.created ?? .distantPast)) { continue }
            }
            best = (v, f)
        }
        guard let (v, f) = best else { return nil }
        return Trailer(videoId: v.id, name: v.name.isEmpty ? "Trailer" : v.name, runtime: v.runtime, url: f.url, height: f.height, expiresAt: f.expiresAt)
    }

    /// The trailer's own id in Lander: stable, made from the title it belongs to.
    public static func itemId(for title: Title) -> String { StableID.make("trailer:\(title.key)") }
}
