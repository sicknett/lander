import XCTest
@testable import LanderCore

/// What Lander will and will not fetch itself, how it connects, and how much it reads.
final class OutboundTests: XCTestCase {
    private func allowed(_ link: String, home: HomeAccess? = nil, resolver: OutboundGuard.Resolver? = nil) -> Bool {
        if let resolver { return (try? OutboundGuard.check(URL(string: link)!, home: home, resolver: resolver)) != nil }
        return (try? OutboundGuard.check(URL(string: link)!, home: home)) != nil
    }

    private static func v4(_ text: String) -> OutboundGuard.Address { .v4(text.split(separator: ".").map { UInt8($0)! }) }

    /// A DNS that answers from a table, so names can be made to point anywhere.
    private static func table(_ answers: [String: [String]]) -> OutboundGuard.Resolver {
        { host in (answers[host] ?? []).map(v4) }
    }

    func testOnlyPublicWebAddressesAreFetched() {
        XCTAssertTrue(allowed("https://93.184.216.34/file.mkv"))
        XCTAssertTrue(allowed("http://[2606:2800:220:1:248:1893:25c8:1946]/a.srt"))
        for link in ["http://127.0.0.1/", "http://127.8.9.10:8080/", "http://localhost/", "http://10.0.0.5/", "http://172.16.0.1/",
                     "http://172.31.255.255/", "http://192.168.1.10/", "http://169.254.169.254/latest/meta-data/", "http://0.0.0.0/",
                     "http://100.64.0.1/", "http://224.0.0.1/", "http://[::1]/", "http://[::]/", "http://[fd00::1]/", "http://[fe80::1]/",
                     "http://[::ffff:127.0.0.1]/", "http://[::ffff:169.254.169.254]/"] {
            XCTAssertFalse(allowed(link), link)
        }
        for link in ["file:///etc/passwd", "ftp://93.184.216.34/x", "gopher://93.184.216.34/"] {
            XCTAssertFalse(allowed(link), link)
        }
        XCTAssertTrue(allowed("http://172.32.0.1/"), "just outside 172.16/12")
    }

    func testAPublicNameThatLaterPointsHomeIsRefused() {
        // Added while public: no home access at all.
        let added = Self.table(["addon.example.com": ["93.184.216.34"]])
        XCTAssertNil(OutboundGuard.homeAccess(for: "https://addon.example.com/manifest.json", resolver: added))
        // Its name now answers 127.0.0.1: refused, for its own address as for any other.
        let rebound = Self.table(["addon.example.com": ["127.0.0.1"]])
        XCTAssertFalse(allowed("http://addon.example.com/stream.mkv", home: nil, resolver: rebound))
        XCTAssertFalse(allowed("https://addon.example.com/stream.mkv", home: nil, resolver: rebound))
        // A name answering both a public and a private address is refused too.
        XCTAssertFalse(allowed("http://mixed.example.com/", resolver: Self.table(["mixed.example.com": ["93.184.216.34", "10.0.0.1"]])))
    }

    func testAHomeAddonServesItsOwnAddressAndPortOnly() throws {
        let home = try XCTUnwrap(OutboundGuard.homeAccess(for: "http://192.168.1.20:7000/manifest.json"))
        XCTAssertEqual(home, HomeAccess(addresses: ["192.168.1.20"], port: 7000))
        XCTAssertTrue(allowed("http://192.168.1.20:7000/video.mkv", home: home))
        XCTAssertFalse(allowed("http://192.168.1.20:7001/video.mkv", home: home), "another port on the same address")
        XCTAssertFalse(allowed("http://192.168.1.20/video.mkv", home: home), "port 80 is another port")
        XCTAssertFalse(allowed("http://192.168.1.21:7000/video.mkv", home: home), "another home address")
        XCTAssertFalse(allowed("http://169.254.169.254:7000/", home: home))
        XCTAssertFalse(allowed("file:///etc/passwd", home: home))
        // A name that resolved only to home addresses when added is kept to those addresses.
        let nas = Self.table(["nas.local": ["192.168.1.30"]])
        let byName = try XCTUnwrap(OutboundGuard.homeAccess(for: "http://nas.local:7000/manifest.json", resolver: nas))
        XCTAssertTrue(allowed("http://nas.local:7000/a.mkv", home: byName, resolver: nas))
        XCTAssertFalse(allowed("http://nas.local:7000/a.mkv", home: byName, resolver: Self.table(["nas.local": ["192.168.1.31"]])))
        XCTAssertNil(OutboundGuard.homeAccess(for: "http://mixed:7000/manifest.json", resolver: Self.table(["mixed": ["192.168.1.30", "93.184.216.34"]])))
    }

    func testPlainHttpConnectsToTheAddressChecked() throws {
        let dns = Self.table(["cdn.example.com": ["93.184.216.34"]])
        let target = try OutboundGuard.prepare(URL(string: "http://cdn.example.com:8080/a/b.mkv?x=1")!, home: nil, resolver: dns)
        XCTAssertEqual(target.url.absoluteString, "http://93.184.216.34:8080/a/b.mkv?x=1")
        XCTAssertEqual(target.hostHeader, "cdn.example.com:8080")
        let plain = try OutboundGuard.prepare(URL(string: "http://cdn.example.com/a.mkv")!, home: nil, resolver: dns)
        XCTAssertEqual(plain.hostHeader, "cdn.example.com")
    }

    func testHttpsKeepsItsNameButMustResolveTheSameTwice() throws {
        let steady = Self.table(["cdn.example.com": ["93.184.216.34"]])
        let target = try OutboundGuard.prepare(URL(string: "https://cdn.example.com/a.mkv")!, home: nil, resolver: steady)
        XCTAssertEqual(target.url.host, "cdn.example.com", "the certificate is checked against the name")
        XCTAssertNil(target.hostHeader)
        // A name whose answer changes between two looks is refused.
        final class Flip: @unchecked Sendable {
            var calls = 0
            let lock = NSLock()
            func answer(_ host: String) -> [OutboundGuard.Address] {
                lock.lock(); defer { lock.unlock() }
                calls += 1
                return [OutboundTests.v4(calls == 1 ? "93.184.216.34" : "93.184.216.35")]
            }
        }
        let flip = Flip()
        XCTAssertFalse(allowed("https://cdn.example.com/a.mkv", resolver: { flip.answer($0) }))
    }

    func testBodiesAreCappedWhileTheyArrive() {
        var body = CappedBody(limit: 10, truncate: false)
        XCTAssertFalse(body.accepts(expectedLength: 11), "a declared length over the limit is refused before the body")
        XCTAssertTrue(body.accepts(expectedLength: -1))
        XCTAssertEqual(body.append(Data(count: 6)), .more)
        XCTAssertEqual(body.append(Data(count: 4)), .more)
        XCTAssertEqual(body.append(Data(count: 1)), .over)

        var head = CappedBody(limit: 10, truncate: true)
        XCTAssertTrue(head.accepts(expectedLength: 1_000_000), "reading a file's start takes any length")
        XCTAssertEqual(head.append(Data(count: 6)), .more)
        XCTAssertEqual(head.append(Data(count: 6)), .full)
        XCTAssertEqual(head.data.count, 10)
    }

    func testRedirectsAreReadAgainstTheAddressAsked() {
        let r = HTTPURLResponse(url: URL(string: "http://93.184.216.34/a")!, statusCode: 302, httpVersion: nil, headerFields: ["Location": "/b?c=1"])!
        XCTAssertEqual(Hops.next(r, from: URL(string: "http://cdn.example.com/a")!)?.absoluteString, "http://cdn.example.com/b?c=1")
        let ok = HTTPURLResponse(url: URL(string: "http://x/")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        XCTAssertNil(Hops.next(ok, from: URL(string: "http://x/")!))
    }

    func testRefusalsAreLoggedWithoutTheAddress() {
        let text = SafeError.describe(OutboundGuard.Refused(reason: "10.0.0.1 is a local or private address"))
        XCTAssertFalse(text.contains("http"))
    }
}
