import XCTest
@testable import LanderCore

final class DiscoveryTests: XCTestCase {
    private let home = [HostAddresses.Interface(address: "10.1.10.3", mask: "255.255.255.0"),
                        HostAddresses.Interface(address: "192.168.1.20", mask: "255.255.255.0")]

    private func answer(_ text: String, from sender: String, publicURL: String? = nil, interfaces: [HostAddresses.Interface]? = nil,
                        inContainer: Bool = false) -> [String: Any]? {
        guard let reply = Discovery.answer(to: text, from: sender, publicURL: publicURL, port: 8096, serverId: "abc", serverName: "Lander",
                                           interfaces: interfaces ?? home, inContainer: inContainer) else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any]
    }

    func testAnswersWithTheAddressOnTheAskersNetwork() throws {
        let a = try XCTUnwrap(answer("Who is JellyfinServer?", from: "192.168.1.57"))
        XCTAssertEqual(a["Address"] as? String, "http://192.168.1.20:8096")
        XCTAssertEqual(a["Id"] as? String, "abc")
        XCTAssertEqual(a["Name"] as? String, "Lander")
        XCTAssertTrue(a["EndpointAddress"] is NSNull, "present, as null")
        XCTAssertEqual(answer("who is jellyfinserver?\n", from: "10.1.10.9")?["Address"] as? String, "http://10.1.10.3:8096")
    }

    func testTheSetAddressWins() {
        XCTAssertEqual(answer("WHO IS JELLYFINSERVER?", from: "192.168.1.57", publicURL: "https://lander.example.com/")?["Address"] as? String,
                       "https://lander.example.com")
    }

    func testOtherDatagramsAreIgnored() {
        XCTAssertNil(answer("hello", from: "192.168.1.57"))
        XCTAssertNil(answer("Who is EmbyServer?", from: "192.168.1.57"))
    }

    func testInDockerOnlyAnAddressAppsCanReachIsGiven() {
        let bridge = [HostAddresses.Interface(address: "172.17.0.2", mask: "255.255.0.0")]
        XCTAssertNil(answer("Who is JellyfinServer?", from: "192.168.1.57", interfaces: bridge, inContainer: true))
        XCTAssertEqual(answer("Who is JellyfinServer?", from: "192.168.1.57", publicURL: "http://192.168.1.20:8096", interfaces: bridge,
                              inContainer: true)?["Address"] as? String, "http://192.168.1.20:8096")
    }

    func testOnlyHomeNetworkSendersAreAnswered() {
        let own = [HostAddresses.Interface(address: "203.0.113.5", mask: "255.255.255.0")]
        for ok in ["192.168.1.57", "10.2.3.4", "172.20.0.9", "169.254.3.4", "100.101.102.103", "127.0.0.1", "fe80::1c2b:3a", "fd12:3456::9", "::1",
                   "203.0.113.77", "::ffff:192.168.1.9"] {
            XCTAssertTrue(Discovery.mayAnswer(ok, interfaces: own), ok)
        }
        for refused in ["8.8.8.8", "203.0.114.1", "172.32.0.1", "100.128.0.1", "2001:4860:4860::8888", "::ffff:8.8.8.8", "garbage"] {
            XCTAssertFalse(Discovery.mayAnswer(refused, interfaces: own), refused)
        }
    }

    func testLoopbackHostsTurnDiscoveryOff() {
        XCTAssertTrue(Discovery.isLoopback("127.0.0.1"))
        XCTAssertTrue(Discovery.isLoopback("localhost"))
        XCTAssertTrue(Discovery.isLoopback("[::1]"))
        XCTAssertFalse(Discovery.isLoopback("0.0.0.0"))
        XCTAssertFalse(Discovery.isLoopback("192.168.1.20"))
    }

    func testAFewAnswersPerSenderThenSilence() {
        let limiter = DiscoveryLimiter(perSender: 5, window: 10, mostSenders: 3)
        let start = Date()
        for _ in 0..<5 { XCTAssertTrue(limiter.allow("192.168.1.5", now: start)) }
        XCTAssertFalse(limiter.allow("192.168.1.5", now: start.addingTimeInterval(1)))
        XCTAssertTrue(limiter.allow("192.168.1.5", now: start.addingTimeInterval(11)), "a new window")
        XCTAssertTrue(limiter.allow("192.168.1.6", now: start))
        XCTAssertTrue(limiter.allow("192.168.1.7", now: start))
        XCTAssertFalse(limiter.allow("192.168.1.8", now: start.addingTimeInterval(2)), "the table is full of current senders")
        XCTAssertTrue(limiter.allow("192.168.1.8", now: start.addingTimeInterval(30)), "old senders make room")
    }

    func testTheAnswerStaysSmall() throws {
        let long = String(repeating: "x", count: 5000)
        let reply = try XCTUnwrap(Discovery.answer(to: "Who is JellyfinServer?", from: "192.168.1.57", publicURL: nil, port: 8096, serverId: "abc",
                                                   serverName: long, interfaces: home, inContainer: false))
        XCTAssertLessThan(reply.utf8.count, 400)
    }
}
