import XCTest
@testable import LanderCore

/// A show's episode list kept from before a new episode came out, and lookups that failed only
/// because a source was slow: neither may make a present episode or title look missing for long.
final class FreshEpisodesTests: XCTestCase {
    private var folder: String!
    private var lander: Lander!

    override func setUp() async throws {
        folder = NSTemporaryDirectory() + "lander-fresh-\(UUID().uuidString)"
        var config = LanderConfig(dataDirectory: folder, port: 8096)
        config.passwordRounds = 1000
        config.refreshInBackground = false
        config.adminUser = "admin"
        config.adminPassword = "secret"
        config.builtInMeta = false
        lander = try Lander(config: config, log: LanderLog(level: .error))
        await lander.start()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(atPath: folder)
    }

    /// A show read 13 hours ago (stale) with episodes 1 to 3 of season 1; returns it and the
    /// fourth episode, which the list does not hold yet.
    private func staleShow() async -> (show: Title, fourth: Title, season: Title) {
        var show = Title(key: Title.seriesKey("tt7777777"), kind: .series, contentId: "tt7777777", name: "Lupin")
        show.imdb = "tt7777777"
        show.detailed = Date().timeIntervalSince1970 - 13 * 3600
        let videos = (1...4).map { Video(id: "tt7777777:1:\($0)", title: "Chapter \($0)", released: "2021-01-0\($0)", season: 1, episode: $0) }
        let (seasons, episodes) = MetaReading.episodes(of: show, videos: videos)
        await lander.catalog.put([show] + seasons + episodes)
        await lander.catalog.setChildren(show.id, seasons.map(\.id))
        let season = seasons[0]
        await lander.catalog.setChildren(season.id, episodes.prefix(3).map(\.id))
        return (show, episodes[3], season)
    }

    func testStaleListLackingTheEpisodeWaitsForTheRefresh() async throws {
        let (show, fourth, season) = await staleShow()
        let catalog = lander.catalog
        // The refresh: it finds the fourth episode after half a second.
        let all = await catalog.children(of: season.id).map(\.id) + [fourth.id]
        await catalog.setDetailingForTests(show.id, Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            await catalog.setChildren(season.id, all)
        })
        let started = Date()
        let list = await catalog.episodes(of: show.id, season: 1, episode: 4)
        XCTAssertTrue(list.contains { $0.episode == 4 }, "the refreshed list is answered from")
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.4)
    }

    func testStaleListHoldingTheEpisodeAnswersAtOnce() async throws {
        let (show, _, _) = await staleShow()
        let catalog = lander.catalog
        await catalog.setDetailingForTests(show.id, Task { try? await Task.sleep(nanoseconds: 3_000_000_000) })
        let started = Date()
        let list = await catalog.episodes(of: show.id, season: 1, episode: 2)
        XCTAssertTrue(list.contains { $0.episode == 2 })
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5)
    }

    func testStaleWaitIsCapped() async throws {
        let (show, _, _) = await staleShow()
        let catalog = lander.catalog
        await catalog.setStaleWaitForTests(0.3)
        await catalog.setDetailingForTests(show.id, Task { try? await Task.sleep(nanoseconds: 5_000_000_000) })
        let started = Date()
        let list = await catalog.episodes(of: show.id, season: 1, episode: 4)
        XCTAssertFalse(list.contains { $0.episode == 4 })
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testItemsByEpisodeNumberListsOnlyThatEpisode() async throws {
        let (show, _, _) = await staleShow()
        // Fresh, so nothing is waited for.
        let held = await lander.catalog.title(show.id)
        var fresh = try XCTUnwrap(held)
        fresh.detailed = Date().timeIntervalSince1970
        await lander.catalog.put([fresh])
        let body = try JSONSerialization.data(withJSONObject: ["Username": "admin", "Pw": "secret"])
        let auth = #"MediaBrowser Client="Tests", Device="Mac", DeviceId="dev-1", Version="1.0""#
        let signIn = await lander.handle(APIRequest(method: "POST", path: "/Users/AuthenticateByName", headers: ["Authorization": auth], body: body))
        guard case .data(let d) = signIn.body, let token = (try JSONSerialization.jsonObject(with: d) as? [String: Any])?["AccessToken"] as? String else {
            return XCTFail("no sign-in")
        }
        let r = await lander.handle(APIRequest(method: "GET", path: "/Items", query: [
            "parentid": show.id, "recursive": "true", "includeitemtypes": "Episode", "parentindexnumber": "1", "indexnumber": "2",
        ], headers: ["Authorization": auth + #", Token="\#(token)""#]))
        XCTAssertEqual(r.status, 200)
        guard case .data(let items) = r.body else { return XCTFail("no body") }
        let list = (try JSONSerialization.jsonObject(with: items) as? [String: Any])?["Items"] as? [[String: Any]] ?? []
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list.first?["IndexNumber"] as? Int, 2)
    }

    func testOnDemandShowsAreRefreshedWithTheLibraries() async throws {
        let (show, _, _) = await staleShow()
        let due = await lander.catalog.onDemandShowsDue(now: Date().timeIntervalSince1970, except: [])
        XCTAssertEqual(due, [show.id])
        // Never read before (a stand-in, or only looked up): not read in the background.
        var never = Title(key: Title.seriesKey("tt8888888"), kind: .series, contentId: "tt8888888", name: "Other")
        never.detailed = nil
        await lander.catalog.put([never])
        let again = await lander.catalog.onDemandShowsDue(now: Date().timeIntervalSince1970, except: [])
        XCTAssertEqual(again, [show.id])
    }
}

final class LookupMemoryTests: XCTestCase {
    func testATimedOutLookupIsAskedAgainSoon() async throws {
        let folder = NSTemporaryDirectory() + "lander-miss-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: folder) }
        var config = LanderConfig(dataDirectory: folder, port: 8096)
        config.refreshInBackground = false
        config.builtInMeta = false
        // A metadata source that cannot be reached: asking it fails (it does not say "unknown").
        let first = try Lander(config: config, log: LanderLog(level: .error))
        try first.store.saveAddon(InstalledAddon(url: "http://127.0.0.1:9/manifest.json",
                                                 manifest: Manifest(id: "meta", name: "Meta", types: ["movie", "series"], resources: [.name("meta")], catalogs: [], idPrefixes: ["tt"]),
                                                 home: HomeAccess(addresses: ["127.0.0.1"], port: 9)))
        let lander = try Lander(config: config, log: LanderLog(level: .error))
        await lander.catalog.setLookupBudget(5)
        let ref = try XCTUnwrap(Catalog.ProviderRef("imdb.tt0000003"))
        _ = await lander.catalog.lookup([ref], kinds: [.series])
        let key = "series:imdb:tt0000003"
        for _ in 0..<100 where await lander.catalog.missRemembered(key) == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        let remembered = await lander.catalog.missRemembered(key)
        let left = try XCTUnwrap(remembered)
        XCTAssertLessThanOrEqual(left, 60, "a failed asking is not remembered for ten minutes")

        // A real "nobody knows it" is still remembered for ten minutes.
        await lander.catalog.lookupDone("movie:imdb:tt0000004", nil, failed: false)
        let rememberedLong = await lander.catalog.missRemembered("movie:imdb:tt0000004")
        let long = try XCTUnwrap(rememberedLong)
        XCTAssertGreaterThan(long, Catalog.missFor - 5)
    }
}

extension Catalog {
    func setStaleWaitForTests(_ seconds: TimeInterval) { staleWait = seconds }
}
