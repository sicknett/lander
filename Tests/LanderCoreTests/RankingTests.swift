import XCTest
@testable import LanderCore

final class RankingTests: XCTestCase {
    private func source(_ addon: String, _ rank: Int, _ text: String, group: String? = nil, url: String? = nil) -> SourcedStream {
        var s = StreamLink(url: url ?? "https://example.test/\(addon)/\(rank).mkv", name: addon, title: text)
        s.bingeGroup = group
        return SourcedStream(stream: s, addonId: addon, addonName: addon, rank: rank)
    }

    func testDetailsAreReadFromTheSourcesText() {
        let d = SourceDetails.read("Film.2024.2160p.BluRay.REMUX.DV.HDR10.HEVC.TrueHD.Atmos.7.1\n💾 62.5 GB")
        XCTAssertEqual(d.resolution, .uhd)
        XCTAssertEqual(d.range, .dolbyVision)
        XCTAssertTrue(d.alsoHDR10)
        XCTAssertEqual(d.release, .remux)
        XCTAssertEqual(d.codec, "HEVC")
        XCTAssertEqual(d.audio, "TrueHD Atmos")
        XCTAssertEqual(d.channels, "7.1")
        XCTAssertEqual(d.sizeBytes ?? 0, 62.5e9, accuracy: 1)
        // A number of lines is believed over "4K" (a 1080p encode of a UHD disc).
        XCTAssertEqual(SourceDetails.read("Film 4K UHD remaster 1080p x264").resolution, .fullHD)
        XCTAssertNil(SourceDetails.read("Film WEB").resolution)
    }

    func testDefaultOrderIsProviderThenTheAddonsOwn() {
        let streams = [source("b", 0, "720p"), source("a", 1, "1080p"), source("a", 0, "480p"), source("b", 1, "2160p")]
        let ranked = SourceOrder.arrange(streams, ranking: ["a", "b"], prefs: OrderPrefs(), rules: PickRules())
        XCTAssertEqual(ranked.map(\.id), ["a#0", "a#1", "b#0", "b#1"])
    }

    func testOwnOrderByResolutionThenSize() {
        var prefs = OrderPrefs()
        prefs.customOrder = true
        prefs.sortRules = [.resolution, .sizeDesc]
        let streams = [source("a", 0, "720p 1 GB"), source("a", 1, "2160p 10 GB"), source("b", 0, "2160p 40 GB"), source("b", 1, "nothing said")]
        let ranked = SourceOrder.arrange(streams, ranking: ["a", "b"], prefs: prefs, rules: PickRules())
        XCTAssertEqual(ranked.map(\.id), ["b#0", "a#1", "a#0", "b#1"])
    }

    func testQualityLimitSetsSourcesAside() {
        var rules = PickRules()
        rules.maxResolution = .fullHD
        let streams = [source("a", 0, "2160p"), source("a", 1, "1080p"), source("a", 2, "720p")]
        let ranked = SourceOrder.arrange(streams, ranking: ["a"], prefs: OrderPrefs(), rules: rules)
        XCTAssertEqual(ranked.map(\.id), ["a#1", "a#2", "a#0"], "over the limit goes last")
    }

    func testFirstIsWhatPlayPicksForTheUser() {
        let found = [source("a", 0, "2160p", group: "x"), source("a", 1, "1080p", group: "y"), source("a", 2, "1080p HDR10", group: "z")]
        let resolved = found.map { ResolvedSource(id: $0.id, source: $0, details: SourceDetails.of($0.stream), subtitles: []) }
        // The release that played the last episode goes first.
        var pick = PickRules()
        pick.bingeGroup = "y"
        XCTAssertEqual(StreamResolver.personal(resolved, group: "y", pick: pick).first?.source.id, "a#1")
        // With HDR preferred, the first HDR source.
        var hdr = PickRules()
        hdr.preferHDR = true
        hdr.preferBingeGroup = false
        XCTAssertEqual(StreamResolver.personal(resolved, group: nil, pick: hdr).first?.source.id, "a#2", "the 2160p one carries no HDR mark")
        // Nothing to follow: the list as ranked.
        XCTAssertEqual(StreamResolver.personal(resolved, group: nil, pick: PickRules()).map(\.source.id), ["a#0", "a#1", "a#2"])
    }

    func testPlayDoesNotWaitForSlowerAddonsBelowTheTopPick() {
        let ranked = [source("a", 0, "1080p")]
        let decision = SourcePicker.decide(ordered: ranked, addonOrder: ["a", "b"], waiting: ["b"], graceOver: false, rules: PickRules())
        XCTAssertEqual(decision, .play(ranked[0]))
        let waits = SourcePicker.decide(ordered: [source("b", 0, "1080p")], addonOrder: ["a", "b"], waiting: ["a"], graceOver: false, rules: PickRules())
        XCTAssertEqual(waits, .wait, "a provider ranked higher is still to answer")
    }

    func testTorrentsAreNotPlayable() {
        var torrent = StreamLink(url: nil)
        torrent.infoHash = "0000"
        XCTAssertNil(torrent.playableURL)
        XCTAssertNotNil(StreamLink(url: "https://x.test/a.mkv").playableURL)
        XCTAssertNil(StreamLink(url: "magnet:?xt=urn:btih:0000").playableURL)
    }

    func testAddonLinks() {
        XCTAssertEqual(AddonClient.manifestURL(from: "stremio://addon.test/abc")?.absoluteString, "https://addon.test/abc/manifest.json")
        XCTAssertEqual(AddonClient.base(of: "https://addon.test/key=1/manifest.json?x=1"), "https://addon.test/key=1")
        let addon = InstalledAddon(url: "https://addon.test/secret-key/manifest.json",
                                   manifest: Manifest(id: "t", name: "T", types: ["movie"], resources: [.name("stream")], catalogs: []))
        XCTAssertFalse(addon.maskedURL.contains("secret"), "keys in links are never shown")
        XCTAssertEqual(AddonClient.resourceURL(addon, .stream, type: "series", id: "tt1:1:2")?.absoluteString,
                       "https://addon.test/secret-key/stream/series/tt1%3A1%3A2.json")
    }
}
