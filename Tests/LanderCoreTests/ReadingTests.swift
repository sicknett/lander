import XCTest
@testable import LanderCore

final class ReadingTests: XCTestCase {
    func testYearsMinutesAndDays() {
        XCTAssertEqual(MetaReading.years("2011–2019").start, 2011)
        XCTAssertEqual(MetaReading.years("2011–2019").end, 2019)
        XCTAssertEqual(MetaReading.years("1994").start, 1994)
        XCTAssertNil(MetaReading.years("N/A").start)
        XCTAssertEqual(MetaReading.minutes("142 min"), 142)
        XCTAssertEqual(MetaReading.minutes("2h 22min"), 142)
        XCTAssertEqual(MetaReading.minutes("45"), 45)
        XCTAssertNil(MetaReading.minutes(""))
        XCTAssertEqual(MetaReading.day("2014-11-05T00:00:00.000Z"), "2014-11-05")
        XCTAssertNil(MetaReading.day("soon"))
    }

    func testCatalogueEntriesFillGapsAndMetaAnswersWin() throws {
        let json = #"{"id":"tt0111161","type":"movie","name":"Shawshank","releaseInfo":"1994","imdbRating":"9.3","genres":["Drama"],"runtime":"142 min","poster":"https://p/1.jpg"}"#
        let meta = try JSONDecoder().decode(Meta.self, from: Data(json.utf8))
        var t = MetaReading.merge(meta, into: nil, full: false)
        XCTAssertEqual(t.id, StableID.make("movie:tt0111161"))
        XCTAssertEqual(t.imdb, "tt0111161")
        XCTAssertEqual(t.year, 1994)
        XCTAssertEqual(t.rating, 9.3)
        XCTAssertEqual(t.runtimeMinutes, 142)
        t.overview = "Kept"
        t.poster = "tmdb:/better.jpg"
        var shorter = meta
        shorter.description = nil
        shorter.poster = "https://p/2.jpg"
        let again = MetaReading.merge(shorter, into: t, full: true)
        XCTAssertEqual(again.overview, "Kept", "nothing said is not a blank")
        XCTAssertEqual(again.poster, "tmdb:/better.jpg", "TMDB's pictures stay")
    }

    func testAnAddonsOwnIdGivesWayToIMDb() throws {
        let json = #"{"id":"tmdb:603","imdb_id":"tt0133093","type":"movie","name":"The Matrix"}"#
        let meta = try JSONDecoder().decode(Meta.self, from: Data(json.utf8))
        XCTAssertEqual(MetaReading.merge(meta, into: nil, full: false).key, "movie:tt0133093")
    }

    func testAShowIsWhatHasSeasons() throws {
        let show = try JSONDecoder().decode(Meta.self, from: Data(#"{"id":"tt1","type":"movie","name":"S","videos":[{"id":"tt1:1:1","season":1,"episode":1}]}"#.utf8))
        let film = try JSONDecoder().decode(Meta.self, from: Data(#"{"id":"tt2","type":"movie","name":"F"}"#.utf8))
        XCTAssertTrue(Catalog.looksLikeSeries(show), "an addon may call a show a film; its seasons say otherwise")
        XCTAssertFalse(Catalog.looksLikeSeries(film))
    }

    func testMatroskaTracksAreRead() throws {
        let path = "/Users/hunter/Documents/rove/apple/Rove/build/work/media/test.mkv"
        guard let handle = FileHandle(forReadingAtPath: path) else { throw XCTSkip("the test video is not on this machine") }
        let head = handle.readData(ofLength: 768 * 1024)
        let probe = try XCTUnwrap(MatroskaProbe.read(head))
        XCTAssertEqual(probe.container, "mkv")
        XCTAssertEqual(probe.duration ?? 0, 300, accuracy: 1)
        XCTAssertEqual(probe.tracks.filter { $0.kind == .video }.count, 1)
        XCTAssertEqual(probe.tracks.filter { $0.kind == .audio }.map(\.language), ["eng", "spa"])
        XCTAssertEqual(probe.tracks.filter { $0.kind == .subtitle }.map(\.codec), ["subrip", "subrip"])
        XCTAssertEqual(probe.chapters.map(\.name), ["Opening", "Middle", "Episode", "End Credits"])
    }

    func testOtherFilesAreNotMistakenForMatroska() {
        XCTAssertNil(MatroskaProbe.read(Data("not a video at all".utf8)))
        XCTAssertNil(MatroskaProbe.read(Data([0x1A, 0x45, 0xDF, 0xA3, 0x80])))
    }
}
