import XCTest
@testable import LanderCore

/// What Lander will and will not fetch itself, and how much.
final class OutboundTests: XCTestCase {
    private func allowed(_ link: String, host: String? = nil) -> Bool {
        (try? OutboundGuard.check(URL(string: link)!, allowedHost: host)) != nil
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

    func testAnAddonAtAHomeAddressMayServeItsOwnHostOnly() {
        XCTAssertTrue(allowed("http://192.168.1.20:8080/video.mkv", host: "192.168.1.20"))
        XCTAssertTrue(allowed("http://127.0.0.1:8791/test.mkv", host: OutboundGuard.host(of: "http://127.0.0.1:8792/manifest.json")))
        XCTAssertFalse(allowed("http://192.168.1.21/video.mkv", host: "192.168.1.20"), "another home host")
        XCTAssertFalse(allowed("http://169.254.169.254/", host: "192.168.1.20"))
        XCTAssertFalse(allowed("file:///etc/passwd", host: "192.168.1.20"))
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

    func testRefusalsAreLoggedWithoutTheAddress() {
        let text = SafeError.describe(OutboundGuard.Refused(reason: "10.0.0.1 is a local or private address"))
        XCTAssertFalse(text.contains("http"))
    }
}
