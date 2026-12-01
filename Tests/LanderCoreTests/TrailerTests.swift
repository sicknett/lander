import XCTest
@testable import LanderCore

final class TrailerTests: XCTestCase {
    private func answer(_ nodes: [[String: Any]]) -> Data {
        try! JSONSerialization.data(withJSONObject: ["data": ["title": ["primaryVideos": ["edges": nodes.map { ["node": $0] }]]]])
    }

    private func node(_ id: String, kind: String, name: String, runtime: Int, created: String, files: [(String, String)]) -> [String: Any] {
        ["id": id, "createdDate": created, "contentType": ["id": "amzn1.imdb.video.contenttype.\(kind)"], "name": ["value": name],
         "runtime": ["value": runtime],
         "playbackURLs": files.map { ["url": "https://imdb-video.media-imdb.com/\(id)/\($0.1).mp4?Expires=1796243822&Signature=x", "videoMimeType": $0.0, "videoDefinition": $0.1] }]
    }

    func testTheNewestHDStudioTrailerIsChosen() throws {
        let data = answer([
            node("vi1", kind: "trailer", name: "Trailer #1", runtime: 150, created: "2014-05-17T20:52:28Z", files: [("MP4", "DEF_SD"), ("MP4", "DEF_720p")]),
            node("vi2", kind: "trailer", name: "Trailer #2", runtime: 148, created: "2014-10-02T08:55:19Z", files: [("MP4", "DEF_1080p"), ("M3U8", "DEF_AUTO"), ("MP4", "DEF_480p")]),
            node("vi3", kind: "clip", name: "A clip", runtime: 90, created: "2020-01-01T00:00:00.000Z", files: [("MP4", "DEF_1080p")]),
            node("vi4", kind: "trailer", name: "Tickets on sale now", runtime: 30, created: "2021-01-01T00:00:00Z", files: [("MP4", "DEF_1080p")]),
            node("vi5", kind: "trailer", name: "4K trailer", runtime: 140, created: "2022-01-01T00:00:00Z", files: [("MP4", "DEF_2160p")]),
        ])
        let videos = try XCTUnwrap(Trailers.parse(data))
        XCTAssertEqual(videos.count, 5)
        let pick = try XCTUnwrap(Trailers.pick(videos))
        XCTAssertEqual(pick.videoId, "vi2", "newest of the HD trailers; clips, adverts and 4K-only files left out")
        XCTAssertEqual(pick.height, 1080)
        XCTAssertTrue(pick.url.contains("DEF_1080p"))
        XCTAssertEqual(pick.expiresAt, Date(timeIntervalSince1970: 1796243822))
    }

    func testNoTrailerAndErrors() {
        XCTAssertEqual(Trailers.parse(answer([])), [])
        XCTAssertNil(Trailers.pick(Trailers.parse(answer([node("vi9", kind: "clip", name: "c", runtime: 60, created: "2020-01-01T00:00:00Z", files: [("MP4", "DEF_720p")])]))!))
        XCTAssertNil(Trailers.parse(Data(#"{"errors":[{"message":"no"}],"data":null}"#.utf8)), "an error is not an answer")
        XCTAssertNil(Trailers.parse(Data("not json".utf8)))
    }

    func testDefinitions() {
        XCTAssertEqual(Trailers.height("DEF_1080p"), 1080)
        XCTAssertEqual(Trailers.height("DEF_SD"), 480)
        XCTAssertEqual(Trailers.height("DEF_AUTO"), 0)
    }

    func testTrailerItemsHaveTheirOwnStableIds() {
        let film = Title(key: Title.movieKey("tt0816692"), kind: .movie, contentId: "tt0816692", name: "Interstellar")
        XCTAssertEqual(Trailers.itemId(for: film), Trailers.itemId(for: film))
        XCTAssertNotEqual(Trailers.itemId(for: film), film.id)
        XCTAssertEqual(Trailers.itemId(for: film).count, 32)
    }

    func testTurnedOffMeansNoTrailer() async {
        let trailers = Trailers(log: LanderLog(level: .error), enabled: { false })
        let none = await trailers.trailer("tt0816692")
        XCTAssertNil(none)
        let known = await trailers.known("tt0816692")
        XCTAssertEqual(known, .some(nil))
    }
}
