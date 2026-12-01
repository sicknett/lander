import Foundation

/// A request as the HTTP layer hands it over: query and header names in lower case, since
/// Jellyfin clients spell them every way.
public struct APIRequest: Sendable {
    public var method: String
    public var path: String
    public var query: [String: String]
    public var headers: [String: String]
    public var body: Data

    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data()) {
        self.method = method.uppercased()
        self.path = path
        self.query = Dictionary(query.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        self.body = body
    }

    public func q(_ name: String) -> String? {
        guard let v = query[name.lowercased()], !v.isEmpty else { return nil }
        return v
    }

    public func list(_ name: String) -> [String] {
        (q(name) ?? "").split(whereSeparator: { $0 == "," || $0 == "|" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    public func int(_ name: String) -> Int? { q(name).flatMap { Int($0) } }

    public func bool(_ name: String) -> Bool? {
        guard let v = q(name)?.lowercased() else { return nil }
        return v == "true" || v == "1"
    }

    /// A number from a JSON body, whichever way the platform's JSON reader gives it.
    public static func number(_ value: Any?) -> Double? {
        switch value {
        case let v as Int: return Double(v)
        case let v as Int64: return Double(v)
        case let v as Double: return v
        case let v as NSNumber: return v.doubleValue
        case let v as String: return Double(v)
        default: return nil
        }
    }

    /// The JSON body as sent.
    public var rawJSON: [String: Any] {
        (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
    }

    /// The JSON body, with its keys in lower case.
    public var json: [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return [:] }
        return Dictionary(object.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
    }
}

public enum APIBody: Sendable {
    case empty
    case data(Data)
    case proxy(ProxyStream)
}

public struct APIResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: APIBody

    public init(status: Int, headers: [String: String] = [:], body: APIBody = .empty) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func json<T: Encodable>(_ value: T, status: Int = 200) -> APIResponse {
        APIResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8"], body: .data(JellyfinJSON.encode(value)))
    }

    /// Plain JSON (the dashboard's own answers, and shapes not worth a type).
    public static func object(_ value: Any, status: Int = 200) -> APIResponse {
        let data = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return APIResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8"], body: .data(data))
    }

    public static func redirect(_ url: String, cache: Bool = false) -> APIResponse {
        var headers = ["Location": url]
        headers["Cache-Control"] = cache ? "public, max-age=86400" : "no-store"
        return APIResponse(status: 302, headers: headers)
    }

    public static func empty(_ status: Int = 204) -> APIResponse { APIResponse(status: status) }

    public static func error(_ status: Int, _ message: String) -> APIResponse {
        APIResponse(status: status, headers: ["Content-Type": "text/plain; charset=utf-8"], body: .data(Data(message.utf8)))
    }

    public static func html(_ text: String) -> APIResponse {
        APIResponse(status: 200, headers: ["Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store"], body: .data(Data(text.utf8)))
    }

    public static func text(_ text: String, type: String = "text/plain; charset=utf-8") -> APIResponse {
        APIResponse(status: 200, headers: ["Content-Type": type], body: .data(Data(text.utf8)))
    }
}

/// How Lander was started: from its command line and environment.
public struct LanderConfig: Sendable {
    public var dataDirectory: String
    public var port: Int
    public var serverName: String?
    /// A TMDB key from the environment; one set in the dashboard is used before it.
    public var tmdbKey: String?
    public var refreshHours: Double = 6
    /// An admin made at the first start, when there are no users yet.
    public var adminUser: String?
    public var adminPassword: String?
    public var passwordRounds = PasswordHash.defaultRounds
    /// The address apps should use, when the admin sets one (`LANDER_PUBLIC_URL`).
    public var publicURL: String?
    /// `LANDER_RESET_ADMIN_PASSWORD` and `LANDER_RESET_ADMIN_USER`: a forgotten admin password
    /// set again at start, from the machine itself.
    public var resetAdminPassword: String?
    public var resetAdminUser: String?
    public var refreshInBackground = true
    /// Trailers from IMDb (`LANDER_TRAILERS=off` turns them off; the dashboard can too).
    public var trailers = true
    /// Cinemeta built in as the metadata source of last resort (`LANDER_BUILTIN_METADATA=off`).
    public var builtInMeta = true

    public init(dataDirectory: String, port: Int) {
        self.dataDirectory = dataDirectory
        self.port = port
    }
}

/// Settings read on every request, kept in memory and written through to the database.
final class LiveSettings: @unchecked Sendable {
    private let lock = NSLock()
    private var _tmdbKey: String?
    private var _rules = SourceRules()
    private var _serverName = "Lander"
    private var _trailers = true

    var trailers: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _trailers }
        set { lock.lock(); _trailers = newValue; lock.unlock() }
    }

    func read<T>(_ body: (LiveSettings) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(self)
    }

    var tmdbKey: String? {
        get { lock.lock(); defer { lock.unlock() }; return _tmdbKey }
        set { lock.lock(); _tmdbKey = newValue; lock.unlock() }
    }

    var rules: SourceRules {
        get { lock.lock(); defer { lock.unlock() }; return _rules }
        set { lock.lock(); _rules = newValue; lock.unlock() }
    }

    var serverName: String {
        get { lock.lock(); defer { lock.unlock() }; return _serverName }
        set { lock.lock(); _serverName = newValue; lock.unlock() }
    }
}

/// The server: its database, catalogue, source finder and track reader, and the Jellyfin API
/// and dashboard on top of them. The HTTP layer only turns requests into `APIRequest`s and
/// writes back `APIResponse`s.
public final class Lander: Sendable {
    public let config: LanderConfig
    public let store: Store
    public let catalog: Catalog
    public let resolver: StreamResolver
    public let probes: ProbeCache
    public let tmdb: TMDB
    public let trailers: Trailers
    public let log: LanderLog
    public let serverId: String
    let settings: LiveSettings
    /// Plays reported, by play session, so progress and stop reports find their source.
    let playing = PlayingSessions()

    public static let jellyfinVersion = "10.11.0"

    public init(config: LanderConfig, log: LanderLog = LanderLog()) throws {
        self.config = config
        self.log = log
        try FileManager.default.createDirectory(atPath: config.dataDirectory, withIntermediateDirectories: true)
        let store = try Store(path: Self.databasePath(in: config.dataDirectory))
        self.store = store
        if let id = store.setting("server_id") {
            serverId = id
        } else {
            serverId = Random.hex(16)
            try store.setSetting("server_id", serverId)
        }
        let settings = LiveSettings()
        settings.tmdbKey = store.setting("tmdb_key") ?? config.tmdbKey
        settings.rules = store.codable(SourceRules.self, "source_rules") ?? SourceRules()
        settings.serverName = store.setting("server_name") ?? config.serverName ?? "Lander"
        settings.trailers = config.trailers && store.setting("trailers") != "off"
        self.settings = settings
        self.trailers = Trailers(log: log, enabled: { settings.trailers })
        let tmdb = TMDB(key: { settings.tmdbKey })
        self.tmdb = tmdb
        let catalog = Catalog(store: store, tmdb: tmdb, log: log)
        self.catalog = catalog
        self.resolver = StreamResolver(catalog: catalog, rules: { settings.rules }, log: log)
        self.probes = ProbeCache(store: store, log: log)

        if store.users().isEmpty, let name = config.adminUser, let password = config.adminPassword, !name.isEmpty, !password.isEmpty {
            try store.addUser(name: name, password: password, isAdmin: true, rounds: config.passwordRounds)
            log.info("admin user created from the environment")
        }
        if let password = config.resetAdminPassword, !password.isEmpty {
            // The password itself is never logged.
            if let name = try Maintenance.resetFromEnvironment(store, password: password, user: config.resetAdminUser, rounds: config.passwordRounds) {
                log.warning("the password of \(name) was reset from LANDER_RESET_ADMIN_PASSWORD; remove that setting now")
            }
        }
    }

    public static func databasePath(in folder: String) -> String {
        (folder as NSString).appendingPathComponent("lander.sqlite")
    }

    /// Starts the background work: reading libraries now and then.
    public func start() async {
        await catalog.setRefreshEvery(config.refreshHours * 3600)
        await catalog.setUseBuiltInMeta(config.builtInMeta && store.setting("builtin_meta") != "off")
        if let wait = store.setting("wait_seconds").flatMap(Double.init) { await resolver.configure(waitBudget: wait) }
        if let keep = store.setting("cache_minutes").flatMap(Double.init) { await resolver.configure(keepFor: keep * 60) }
        if let language = store.setting("language") { await tmdb.setLanguage(language) }
        guard config.refreshInBackground else { return }
        let catalog = self.catalog
        Task.detached(priority: .background) { await catalog.runBackgroundRefresh() }
    }

    public var serverName: String { settings.serverName }

    /// Answers one request. Never throws: failures become error answers.
    public func handle(_ request: APIRequest) async -> APIResponse {
        var response: APIResponse
        do {
            response = try await route(request)
        } catch let e as LanderError {
            response = e.status == 401 ? .error(401, "Unauthorized") : .error(e.status, e.message)
        } catch {
            log.error("\(request.method) \(request.path) failed: \(SafeError.describe(error))")
            response = .error(500, "Something went wrong.")
        }
        if response.headers["Access-Control-Allow-Origin"] == nil { response.headers["Access-Control-Allow-Origin"] = "*" }
        return response
    }
}

extension Catalog {
    func setRefreshEvery(_ seconds: TimeInterval) { refreshEvery = max(600, seconds) }
}

/// What each play session is playing, so the progress and stop reports (which may name only the
/// session) reach the right item and source.
actor PlayingSessions {
    struct Play {
        var userId: String
        var itemId: String
        var sourceId: String?
        var lastReport: Date
    }

    private var plays: [String: Play] = [:]

    func start(_ session: String, _ play: Play) {
        plays[session] = play
        if plays.count > 500 {
            let cutoff = Date().addingTimeInterval(-12 * 3600)
            plays = plays.filter { $0.value.lastReport > cutoff }
        }
    }

    func get(_ session: String) -> Play? { plays[session] }

    func end(_ session: String) { plays[session] = nil }
}
