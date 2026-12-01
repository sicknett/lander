import XCTest
@testable import LanderCore

/// The Jellyfin API through `Lander.handle`, with no network: a fresh database in a temporary
/// folder, titles put in directly.
final class JellyfinAPITests: XCTestCase {
    private var folder: String!
    private var lander: Lander!

    override func setUp() async throws {
        folder = NSTemporaryDirectory() + "lander-test-\(UUID().uuidString)"
        var config = LanderConfig(dataDirectory: folder, port: 8096)
        config.passwordRounds = 1000
        config.refreshInBackground = false
        config.adminUser = "admin"
        config.adminPassword = "secret"
        // No network in these tests: the built-in Cinemeta stays off.
        config.builtInMeta = false
        lander = try Lander(config: config, log: LanderLog(level: .error))
        await lander.start()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(atPath: folder)
    }

    private let auth = #"MediaBrowser Client="Tests", Device="Mac", DeviceId="dev-1", Version="1.0""#

    private func json(_ r: APIResponse) -> [String: Any] {
        guard case .data(let d) = r.body else { return [:] }
        return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
    }

    private func array(_ r: APIResponse) -> [[String: Any]] {
        guard case .data(let d) = r.body else { return [] }
        return (try? JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
    }

    private func signIn(_ name: String = "admin", _ password: String = "secret") async -> (APIResponse, String?) {
        let body = try! JSONSerialization.data(withJSONObject: ["Username": name, "Pw": password])
        let r = await lander.handle(APIRequest(method: "POST", path: "/Users/AuthenticateByName", headers: ["Authorization": auth], body: body))
        return (r, json(r)["AccessToken"] as? String)
    }

    private func get(_ path: String, _ query: [String: String] = [:], token: String?) async -> APIResponse {
        var headers = ["Authorization": auth]
        if let token { headers["Authorization"] = auth + #", Token="\#(token)""# }
        return await lander.handle(APIRequest(method: "GET", path: path, query: query, headers: headers))
    }

    private func seed() async -> (movie: Title, show: Title, episode: Title) {
        var movie = Title(key: Title.movieKey("tt0111161"), kind: .movie, contentId: "tt0111161", name: "The Shawshank Redemption")
        movie.imdb = "tt0111161"
        movie.year = 1994
        movie.runtimeMinutes = 142
        movie.poster = "tmdb:/poster.jpg"
        movie.backdrop = "tmdb:/backdrop.jpg"
        movie.detailed = Date().timeIntervalSince1970
        var show = Title(key: Title.seriesKey("tt0944947"), kind: .series, contentId: "tt0944947", name: "Game of Thrones")
        show.imdb = "tt0944947"
        show.poster = "https://images.metahub.space/poster/small/tt0944947/img"
        show.detailed = Date().timeIntervalSince1970
        let videos = (1...3).map { Video(id: "tt0944947:1:\($0)", title: "Episode \($0)", released: "2011-04-1\($0)", season: 1, episode: $0) }
            + [Video(id: "tt0944947:9:1", title: "Not yet", released: "2999-01-01", season: 9, episode: 1)]
        let (seasons, episodes) = MetaReading.episodes(of: show, videos: videos)
        await lander.catalog.put([movie, show] + seasons + episodes)
        await lander.catalog.setChildren(show.id, seasons.map(\.id))
        for s in seasons { await lander.catalog.setChildren(s.id, episodes.filter { $0.seasonId == s.id }.map(\.id)) }
        return (movie, show, episodes[0])
    }

    func testPublicInfoNeedsNoSignIn() async {
        let r = await get("/System/Info/Public", token: nil)
        XCTAssertEqual(r.status, 200)
        let info = json(r)
        XCTAssertEqual(info["ProductName"] as? String, "Jellyfin Server")
        XCTAssertEqual(info["StartupWizardCompleted"] as? Bool, true)
        XCTAssertEqual((info["Id"] as? String)?.count, 32)
        for key in ["ServerName", "Version", "LocalAddress", "OperatingSystem"] { XCTAssertNotNil(info[key], key) }
        // Emby-style prefixes and any casing reach the same answer.
        let emby = await get("/emby/system/info/public", token: nil)
        XCTAssertEqual(emby.status, 200)
    }

    func testSignInAndTokens() async {
        let (refused, none) = await signIn("admin", "wrong")
        XCTAssertEqual(refused.status, 401)
        XCTAssertNil(none)
        let (ok, token) = await signIn()
        XCTAssertEqual(ok.status, 200)
        XCTAssertNotNil(token)
        let auth = json(ok)
        let user = auth["User"] as? [String: Any]
        XCTAssertEqual(user?["Name"] as? String, "admin")
        XCTAssertEqual((user?["Policy"] as? [String: Any])?["IsAdministrator"] as? Bool, true)
        XCTAssertNotNil((user?["Policy"] as? [String: Any])?["AuthenticationProviderId"])
        XCTAssertNotNil(auth["SessionInfo"])
        XCTAssertEqual(auth["ServerId"] as? String, lander.serverId)

        let anonymous = await get("/Items", token: nil)
        XCTAssertEqual(anonymous.status, 401)
        let me = await get("/Users/Me", token: token)
        XCTAssertEqual(json(me)["Name"] as? String, "admin")
        // Tokens are accepted the ways clients send them.
        let byKey = await lander.handle(APIRequest(method: "GET", path: "/Users/Me", query: ["api_key": token!]))
        XCTAssertEqual(byKey.status, 200)
        let byHeader = await lander.handle(APIRequest(method: "GET", path: "/Users/Me", headers: ["X-Emby-Token": token!]))
        XCTAssertEqual(byHeader.status, 200)
        // Signing out ends the token.
        _ = await lander.handle(APIRequest(method: "POST", path: "/Sessions/Logout", headers: ["X-Emby-Token": token!]))
        let after = await get("/Users/Me", token: token)
        XCTAssertEqual(after.status, 401)
    }

    func testItemShapes() async throws {
        let (_, token) = await signIn()
        let seeded = await seed()
        let r = await get("/Items/\(seeded.movie.id)", ["Fields": "ProviderIds"], token: token)
        XCTAssertEqual(r.status, 200)
        let item = json(r)
        XCTAssertEqual(item["Id"] as? String, seeded.movie.id)
        XCTAssertEqual(item["Type"] as? String, "Movie")
        XCTAssertEqual(item["MediaType"] as? String, "Video")
        XCTAssertEqual(item["IsFolder"] as? Bool, false)
        XCTAssertEqual(item["RunTimeTicks"] as? Int, 142 * 60 * 10_000_000)
        XCTAssertEqual((item["ProviderIds"] as? [String: String])?["Imdb"], "tt0111161")
        XCTAssertNotNil((item["ImageTags"] as? [String: String])?["Primary"])
        XCTAssertEqual((item["BackdropImageTags"] as? [String])?.count, 1)
        XCTAssertEqual(item["PremiereDate"] as? String, "1994-01-01T00:00:00.0000000Z")
        let userData = item["UserData"] as? [String: Any]
        for key in ["PlaybackPositionTicks", "PlayCount", "IsFavorite", "Played", "Key", "ItemId"] { XCTAssertNotNil(userData?[key], key) }
        // No addon gives sources here: the page still opens, with a stand-in Play resolves.
        let sources = item["MediaSources"] as? [[String: Any]]
        XCTAssertEqual(sources?.count, 1)

        // Ids are case- and dash-insensitive.
        let upper = await get("/Items/\(seeded.movie.id.uppercased())", token: token)
        XCTAssertEqual(upper.status, 200)

        let seasons = json(await get("/Shows/\(seeded.show.id)/Seasons", token: token))
        let seasonItems = seasons["Items"] as? [[String: Any]] ?? []
        XCTAssertEqual(seasonItems.count, 1, "the unaired season is left out")
        XCTAssertEqual(seasonItems.first?["Type"] as? String, "Season")
        XCTAssertEqual(seasonItems.first?["IndexNumber"] as? Int, 1)
        XCTAssertEqual(seasonItems.first?["SeriesId"] as? String, seeded.show.id)
        let episodes = json(await get("/Shows/\(seeded.show.id)/Episodes", ["SeasonId": seasonItems.first?["Id"] as? String ?? ""], token: token))
        let episodeItems = episodes["Items"] as? [[String: Any]] ?? []
        XCTAssertEqual(episodeItems.count, 3)
        XCTAssertEqual(episodeItems.first?["ParentIndexNumber"] as? Int, 1)
        XCTAssertEqual(episodeItems.first?["IndexNumber"] as? Int, 1)
        XCTAssertEqual(episodeItems.first?["SeriesName"] as? String, "Game of Thrones")
        XCTAssertNotNil(episodeItems.first?["SeriesPrimaryImageTag"])
        XCTAssertEqual(episodes["TotalRecordCount"] as? Int, 3)
    }

    func testPlayedMarksResumeAndNextUp() async throws {
        let (_, token) = await signIn()
        let seeded = await seed()
        let headers = ["X-Emby-Token": token!]
        func post(_ path: String, _ body: [String: Any]) async -> APIResponse {
            await lander.handle(APIRequest(method: "POST", path: path, headers: headers, body: try! JSONSerialization.data(withJSONObject: body)))
        }
        _ = await post("/Sessions/Playing", ["ItemId": seeded.episode.id, "PositionTicks": 0, "PlaySessionId": "s1"])
        _ = await post("/Sessions/Playing/Progress", ["ItemId": seeded.episode.id, "PositionTicks": 600_000_000, "PlaySessionId": "s1",
                                                     "RunTimeTicks": 3_000_000_000])
        let resume = json(await get("/UserItems/Resume", token: token))
        XCTAssertEqual((resume["Items"] as? [[String: Any]])?.first?["Id"] as? String, seeded.episode.id)
        // Stopped past 90%: played, and off Continue Watching.
        _ = await post("/Sessions/Playing/Stopped", ["PositionTicks": 2_900_000_000, "PlaySessionId": "s1"])
        let after = json(await get("/UserItems/Resume", token: token))
        XCTAssertEqual((after["Items"] as? [[String: Any]])?.count, 0)
        let next = json(await get("/Shows/NextUp", token: token))
        let nextItem = (next["Items"] as? [[String: Any]])?.first
        XCTAssertEqual(nextItem?["IndexNumber"] as? Int, 2)

        let fav = await post("/Users/x/FavoriteItems/\(seeded.movie.id)", [:])
        XCTAssertEqual(json(fav)["IsFavorite"] as? Bool, true)
        let favs = json(await get("/Items", ["Recursive": "true", "Filters": "IsFavorite"], token: token))
        XCTAssertEqual((favs["Items"] as? [[String: Any]])?.map { $0["Id"] as? String }, [seeded.movie.id])
        let played = await post("/UserPlayedItems/\(seeded.show.id)", [:])
        XCTAssertEqual(json(played)["Played"] as? Bool, true)
        XCTAssertEqual(json(played)["UnplayedItemCount"] as? Int, 0)
    }

    func testImagesRedirectToTheSizeAsked() async {
        let seeded = await seed()
        let poster = await get("/Items/\(seeded.movie.id)/Images/Primary", ["fillWidth": "300"], token: nil)
        XCTAssertEqual(poster.status, 302)
        XCTAssertEqual(poster.headers["Location"], "https://image.tmdb.org/t/p/w342/poster.jpg")
        let backdrop = await get("/Items/\(seeded.movie.id)/Images/Backdrop/0", ["maxWidth": "1920"], token: nil)
        XCTAssertEqual(backdrop.headers["Location"], "https://image.tmdb.org/t/p/original/backdrop.jpg")
        let small = await get("/Items/\(seeded.show.id)/Images/Primary", ["maxHeight": "1200"], token: nil)
        XCTAssertEqual(small.headers["Location"], "https://images.metahub.space/poster/large/tt0944947/img")
        let none = await get("/Items/\(seeded.movie.id)/Images/Banner", token: nil)
        XCTAssertEqual(none.status, 404)
    }

    func testTrailerIdsAreFoundWithoutAScanAndJunkIsTurnedAway() async {
        let seeded = await seed()
        let trailerId = Trailers.itemId(for: seeded.movie)
        let owner = await lander.catalog.title(trailerId: trailerId)
        XCTAssertEqual(owner?.id, seeded.movie.id)
        let random = await lander.catalog.title(trailerId: StableID.make("nothing at all"))
        XCTAssertNil(random)
        let malformed = await lander.catalog.title(trailerId: "../../etc")
        XCTAssertNil(malformed)
        // Pictures are open to anyone: a trailer's is its title's backdrop; junk is a plain 404.
        let picture = await get("/Items/\(trailerId)/Images/Primary", ["maxWidth": "780"], token: nil)
        XCTAssertEqual(picture.headers["Location"], "https://image.tmdb.org/t/p/w780/backdrop.jpg")
        for junk in ["abc", "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz", String(repeating: "a", count: 5000), StableID.make("unknown")] {
            let r = await get("/Items/\(junk)/Images/Primary", token: nil)
            XCTAssertEqual(r.status, 404, junk.prefix(20).description)
        }
        XCTAssertFalse(StableID.isValid("ABCDEF0123456789ABCDEF0123456789"), "ids are compared after lower-casing")
        XCTAssertTrue(StableID.isValid(StableID.normalise("ABCDEF01-2345-6789-ABCD-EF0123456789")))
    }

    func testMediaSourceShapeHasJellyfinsRequiredFields() throws {
        var stream = StreamLink(url: "https://cdn.test/Film.2160p.WEB-DL.HDR10.HEVC.DDP5.1.Atmos.mkv", name: "Addon\n4K", title: "Film 18.2 GB")
        stream.filename = "Film.2160p.WEB-DL.HDR10.HEVC.DDP5.1.Atmos.mkv"
        let sourced = SourcedStream(stream: stream, addonId: "a", addonName: "Addon", rank: 0)
        let resolved = ResolvedSource(id: StreamResolver.sourceId(titleKey: "movie:tt1", addonId: "a", url: stream.url!), source: sourced, details: SourceDetails.of(stream),
                                      subtitles: [SubtitleRef(url: "https://subs.test/1.srt", lang: "en")])
        let info = MediaSourceBuilder.info(resolved, probe: nil, itemId: "item", runtime: 72_000_000_000)
        let object = try JSONSerialization.jsonObject(with: JellyfinJSON.encode(info)) as! [String: Any]
        for key in ["Protocol", "Id", "Type", "IsRemote", "ReadAtNativeFramerate", "IgnoreDts", "IgnoreIndex", "GenPtsInput", "SupportsTranscoding",
                    "SupportsDirectStream", "SupportsDirectPlay", "IsInfiniteStream", "UseMostCompatibleTranscodingProfile", "RequiresOpening",
                    "RequiresClosing", "RequiresLooping", "SupportsProbing", "MediaStreams", "TranscodingSubProtocol", "HasSegments", "ETag"] {
            XCTAssertNotNil(object[key], key)
        }
        XCTAssertEqual(object["Container"] as? String, "mkv")
        XCTAssertEqual(object["SupportsTranscoding"] as? Bool, false, "nothing is ever converted")
        let streams = object["MediaStreams"] as! [[String: Any]]
        XCTAssertEqual(streams.map { $0["Type"] as? String }, ["Video", "Audio", "Subtitle"])
        for s in streams {
            for key in ["VideoRange", "VideoRangeType", "AudioSpatialFormat", "IsInterlaced", "IsDefault", "IsForced", "IsHearingImpaired",
                        "Type", "Index", "IsExternal", "IsTextSubtitleStream", "SupportsExternalStream"] {
                XCTAssertNotNil(s[key], key)
            }
        }
        XCTAssertEqual(streams[0]["Height"] as? Int, 2160)
        XCTAssertEqual(streams[0]["VideoRangeType"] as? String, "HDR10")
        XCTAssertEqual(streams[1]["Codec"] as? String, "eac3")
        XCTAssertEqual(streams[1]["AudioSpatialFormat"] as? String, "DolbyAtmos")
        XCTAssertEqual(streams[2]["Language"] as? String, "eng")
        XCTAssertEqual(streams[2]["DeliveryMethod"] as? String, "External")
    }

    func testSubtitlesAndStreamsNeedSignIn() async {
        let seeded = await seed()
        let sub = await get("/Videos/\(seeded.movie.id)/abc/Subtitles/2/0/Stream.srt", token: nil)
        XCTAssertEqual(sub.status, 401)
        let stream = await get("/Videos/\(seeded.movie.id)/stream", ["static": "true"], token: nil)
        XCTAssertEqual(stream.status, 401)
        let download = await get("/Items/\(seeded.movie.id)/Download", token: nil)
        XCTAssertEqual(download.status, 401)
        // Signed in, a source id the server never found for this title is not fetched.
        let (_, token) = await signIn()
        let unknown = await get("/Videos/\(seeded.movie.id)/0123456789abcdef0123456789abcdef/Subtitles/2/0/Stream.srt", token: token)
        XCTAssertEqual(unknown.status, 404)
    }

    func testProviderIdsAreReadInTheirCommonForms() {
        XCTAssertEqual(Catalog.ProviderRef("imdb.tt0111161")?.provider, .imdb)
        XCTAssertEqual(Catalog.ProviderRef("Imdb.tt0111161")?.value, "tt0111161")
        XCTAssertEqual(Catalog.ProviderRef("IMDB:tt0111161")?.provider, .imdb)
        XCTAssertEqual(Catalog.ProviderRef("tt0111161")?.provider, .imdb)
        XCTAssertEqual(Catalog.ProviderRef("Tmdb.278")?.provider, .tmdb)
        XCTAssertEqual(Catalog.ProviderRef("tvdb.81189")?.value, "81189")
        XCTAssertNil(Catalog.ProviderRef("imdb.278"))
        XCTAssertNil(Catalog.ProviderRef("tmdb.abc"))
        XCTAssertNil(Catalog.ProviderRef("trakt.1"))
    }

    func testLookupByProviderIdFindsKnownTitlesWhateverTheirLibrary() async {
        let (_, token) = await signIn()
        let seeded = await seed()
        for form in ["imdb.tt0111161", "Imdb.tt0111161", "IMDB.tt0111161"] {
            let r = json(await get("/Items", ["AnyProviderIdEquals": form, "Recursive": "true", "IncludeItemTypes": "Movie"], token: token))
            XCTAssertEqual((r["Items"] as? [[String: Any]])?.map { $0["Id"] as? String }, [seeded.movie.id], form)
        }
        let show = json(await get("/Items", ["AnyProviderIdEquals": "imdb.tt0944947", "IncludeItemTypes": "Series", "Recursive": "true"], token: token))
        XCTAssertEqual((show["Items"] as? [[String: Any]])?.first?["Id"] as? String, seeded.show.id)
        // The wrong kind, an id no addon can describe (there are none here), and a form not
        // understood: an empty answer, not the whole library.
        let wrongKind = json(await get("/Items", ["AnyProviderIdEquals": "imdb.tt0111161", "IncludeItemTypes": "Series"], token: token))
        XCTAssertEqual(wrongKind["TotalRecordCount"] as? Int, 0)
        // With no metadata source at all, an IMDb id is still a title the stream addons can play.
        let unknown = json(await get("/Items", ["AnyProviderIdEquals": "imdb.tt9999999", "IncludeItemTypes": "Movie"], token: token))
        XCTAssertEqual(unknown["TotalRecordCount"] as? Int, 1)
        XCTAssertEqual(((unknown["Items"] as? [[String: Any]])?.first?["ProviderIds"] as? [String: String])?["Imdb"], "tt9999999")
        let nonsense = json(await get("/Items", ["AnyProviderIdEquals": "trakt.1", "Recursive": "true"], token: token))
        XCTAssertEqual(nonsense["TotalRecordCount"] as? Int, 0)
    }

    func testClientHeaderParsing() {
        let r = APIRequest(method: "GET", path: "/", headers: ["X-Emby-Authorization":
            #"MediaBrowser Client="Infuse%20Direct", Device="Apple TV", DeviceId="abc", Version="8.0", Token="tok""#])
        let info = ClientInfo(r)
        XCTAssertEqual(info.client, "Infuse Direct")
        XCTAssertEqual(info.device, "Apple TV")
        XCTAssertEqual(info.deviceId, "abc")
        XCTAssertEqual(info.token, "tok")
    }

    func testPathsMatchWithoutRegardToCase() {
        XCTAssertEqual(Path("/Users/AB/Items/CD").match("users/*/items/*"), ["AB", "CD"])
        XCTAssertEqual(Path("/emby/Videos/x/stream.mkv").match("videos/*/stream.*"), ["x", "stream.mkv"])
        XCTAssertNil(Path("/Videos/x/streamer").match("videos/*/stream.*"))
    }
}

extension Catalog {
    func setChildren(_ id: String, _ list: [String]) { setChildrenForTests(id, list) }
}

final class LookupBudgetTests: XCTestCase {
    func testASlowAnswerIsNotWaitedForPastTheBudget() async {
        let slow = Task<String?, Never> {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            return "late"
        }
        let started = Date()
        let answer = await Catalog.value(of: slow, within: 0.2)
        XCTAssertNil(answer, "no answer within the budget")
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        let quick = Task<String?, Never> { "now" }
        let got = await Catalog.value(of: quick, within: 2)
        XCTAssertEqual(got, .some("now"))
        let none = Task<String?, Never> { nil }
        let missing = await Catalog.value(of: none, within: 2)
        XCTAssertEqual(missing, .some(nil), "a quick no is a no, not a timeout")
    }
}

final class StubTests: XCTestCase {
    func testIdOnlyTitlesAreNeverSavedAndGoWhenNobodyKnowsThem() async throws {
        let folder = NSTemporaryDirectory() + "lander-stub-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: folder) }
        var config = LanderConfig(dataDirectory: folder, port: 8096)
        config.refreshInBackground = false
        config.builtInMeta = false
        // A metadata source that cannot answer (nothing listens there): it knows no title.
        let first = try Lander(config: config, log: LanderLog(level: .error))
        try first.store.saveAddon(InstalledAddon(url: "http://127.0.0.1:9/manifest.json",
                                                 manifest: Manifest(id: "meta", name: "Meta", types: ["movie", "series"], resources: [.name("meta")], catalogs: [], idPrefixes: ["tt"]),
                                                 home: HomeAccess(addresses: ["127.0.0.1"], port: 9)))
        let lander = try Lander(config: config, log: LanderLog(level: .error))
        // No time at all for the addons: an IMDb id is answered from the id alone at once.
        await lander.catalog.setLookupBudget(0)
        let ref = try XCTUnwrap(Catalog.ProviderRef("imdb.tt0000001"))
        let answered = await lander.catalog.lookup([ref], kinds: [.movie])
        for t in answered {
            XCTAssertEqual(t.kind, .movie)
            XCTAssertNil(lander.store.title(id: t.id), "a stand-in is never written to the catalogue")
        }
        // With no addon to describe it, the read finds nothing: the stand-in goes.
        for _ in 0..<50 where await lander.catalog.stubCount() > 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        let left = await lander.catalog.stubCount()
        XCTAssertEqual(left, 0)
        let again = await lander.catalog.title(StableID.make(Title.movieKey("tt0000001")))
        XCTAssertNil(again)
        XCTAssertTrue(lander.store.titles().isEmpty)
        // Asked for both kinds, no stand-in is made at all (it would be a guess).
        let both = await lander.catalog.lookup([try XCTUnwrap(Catalog.ProviderRef("imdb.tt0000002"))], kinds: [.movie, .series])
        XCTAssertTrue(both.isEmpty)
    }
}
