import XCTest
@testable import LanderCore

/// Signing in on a Lander with nothing set up, tokens, and what Lander says it is missing.
final class SetupTests: XCTestCase {
    private var folder: String!

    override func setUp() {
        folder = NSTemporaryDirectory() + "lander-setup-\(UUID().uuidString)"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: folder)
    }

    private func make(admin: Bool = false, builtInMeta: Bool = true) throws -> Lander {
        var config = LanderConfig(dataDirectory: folder, port: 8096)
        config.passwordRounds = 1000
        config.refreshInBackground = false
        config.builtInMeta = builtInMeta
        if admin {
            config.adminUser = "admin"
            config.adminPassword = "secret"
        }
        return try Lander(config: config, log: LanderLog(level: .error))
    }

    private func signIn(_ lander: Lander, _ name: String, _ password: String) async -> (Int, String?) {
        let body = try! JSONSerialization.data(withJSONObject: ["Username": name, "Pw": password])
        let r = await lander.handle(APIRequest(method: "POST", path: "/Users/AuthenticateByName",
                                               headers: ["Authorization": #"MediaBrowser Client="T", Device="D", DeviceId="d1", Version="1""#], body: body))
        guard case .data(let d) = r.body else { return (r.status, nil) }
        return (r.status, (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["AccessToken"] as? String)
    }

    private func json(_ r: APIResponse) -> [String: Any] {
        guard case .data(let d) = r.body else { return [:] }
        return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
    }

    func testWithNoUsersNobodySignsIn() async throws {
        let lander = try make()
        for (name, password) in [("admin", "admin"), ("", ""), ("root", "password"), ("Admin", "")] {
            let (status, token) = await signIn(lander, name, password)
            XCTAssertEqual(status, 401, "\(name)/\(password)")
            XCTAssertNil(token)
        }
        XCTAssertTrue(try lander.store.db.query("SELECT * FROM sessions").isEmpty, "no session was made")
        // The first admin is made only through the admin page's own setup, once.
        let status = json(await lander.handle(APIRequest(method: "GET", path: "/lander/api/status")))
        XCTAssertEqual(status["needsSetup"] as? Bool, true)
        let setup = try JSONSerialization.data(withJSONObject: ["name": "owner", "password": "first-one"])
        let made = await lander.handle(APIRequest(method: "POST", path: "/lander/api/setup", body: setup))
        XCTAssertEqual(made.status, 200)
        let again = await lander.handle(APIRequest(method: "POST", path: "/lander/api/setup", body: setup))
        XCTAssertEqual(again.status, 403, "setup works only while there are no users")
    }

    func testWrongPasswordsAndUnknownUsersMakeNoSession() async throws {
        let lander = try make(admin: true)
        let (wrong, t1) = await signIn(lander, "admin", "nope")
        let (unknown, t2) = await signIn(lander, "ghost", "secret")
        XCTAssertEqual(wrong, 401)
        XCTAssertEqual(unknown, 401)
        XCTAssertNil(t1)
        XCTAssertNil(t2)
        XCTAssertTrue(try lander.store.db.query("SELECT * FROM sessions").isEmpty)
    }

    func testTokensEndWithTheirUserOrPassword() async throws {
        let lander = try make(admin: true)
        let kid = try lander.store.addUser(name: "kid", password: "kid-pass", isAdmin: false, rounds: 1000)
        let (_, kidToken) = await signIn(lander, "kid", "kid-pass")
        let (_, adminToken) = await signIn(lander, "admin", "secret")
        func me(_ token: String) async -> Int { await lander.handle(APIRequest(method: "GET", path: "/Users/Me", headers: ["X-Emby-Token": token])).status }
        let kidBefore = await me(kidToken!)
        XCTAssertEqual(kidBefore, 200)
        try lander.store.deleteUser(kid.id)
        let kidAfter = await me(kidToken!)
        XCTAssertEqual(kidAfter, 401, "a deleted user's token ends")
        _ = try Maintenance.resetPassword(lander.store, user: "admin", to: "new-secret", rounds: 1000)
        let adminAfter = await me(adminToken!)
        XCTAssertEqual(adminAfter, 401, "a reset password ends every token")
    }

    func testNoUserRouteWorksWithoutARealToken() async throws {
        let lander = try make(admin: true)
        for token in ["", "0", "nope", String(repeating: "a", count: 32), "null"] {
            for path in ["/Users/Me", "/Items", "/UserViews", "/System/Info", "/Shows/NextUp", "/UserItems/Resume", "/lander/api/state",
                         "/Items/\(StableID.make("x"))/PlaybackInfo", "/Videos/\(StableID.make("x"))/stream"] {
                let r = await lander.handle(APIRequest(method: "GET", path: path, query: ["api_key": token], headers: ["X-Emby-Token": token]))
                XCTAssertEqual(r.status, 401, "\(path) with \"\(token)\"")
            }
        }
    }

    func testStatusSaysWhatIsMissing() async throws {
        let lander = try make(admin: true, builtInMeta: false)
        await lander.start()
        let (_, token) = await signIn(lander, "admin", "secret")
        let info = json(await lander.handle(APIRequest(method: "GET", path: "/System/Info", headers: ["X-Emby-Token": token!])))
        let status = try XCTUnwrap(info["LanderStatus"] as? [String: Any])
        XCTAssertEqual(status["ReadyToPlay"] as? Bool, false)
        XCTAssertEqual(status["HasAddons"] as? Bool, false)
        XCTAssertEqual(status["HasLibraries"] as? Bool, false)
        XCTAssertEqual(status["HasMetadata"] as? Bool, false)
        XCTAssertTrue((status["Message"] as? String ?? "").contains("nothing to play"))
        // Signing in still works, as on Jellyfin; the views are simply empty.
        let views = json(await lander.handle(APIRequest(method: "GET", path: "/UserViews", headers: ["X-Emby-Token": token!])))
        XCTAssertEqual(views["TotalRecordCount"] as? Int, 0)
    }

    func testOnlyStreamAddonsStillPlayByImdbId() async throws {
        // No metadata source at all (built-in Cinemeta off, no TMDB key), only a stream addon.
        let lander = try make(admin: true, builtInMeta: false)
        await lander.start()
        let streamOnly = Manifest(id: "debrid", name: "Debrid", types: ["movie", "series"],
                                  resources: [.detailed(name: "stream", types: ["movie", "series"], idPrefixes: ["tt"]),
                                              .detailed(name: "meta", types: ["movie"], idPrefixes: ["aiostreams::"])],
                                  catalogs: [])
        try lander.store.saveAddon(InstalledAddon(url: "https://debrid.example.com/manifest.json", manifest: streamOnly))
        let fresh = try make(admin: false, builtInMeta: false)
        await fresh.start()
        let catalog = fresh.catalog
        let hasMeta = await catalog.hasMetadataSource()
        XCTAssertFalse(hasMeta, "a meta resource for its own ids only does not describe IMDb titles")
        let found = await catalog.lookup([try XCTUnwrap(Catalog.ProviderRef("imdb.tt0133093"))], kinds: [.movie])
        XCTAssertEqual(found.first?.contentId, "tt0133093")
        XCTAssertEqual(found.first?.kind, .movie)
        let streams = await catalog.streamAddons(for: try XCTUnwrap(found.first))
        XCTAssertEqual(streams.map(\.id), ["debrid"], "its sources are asked of the stream addon by the IMDb id")
        XCTAssertNil(fresh.store.title(id: found.first!.id), "kept in memory only")
    }
}
