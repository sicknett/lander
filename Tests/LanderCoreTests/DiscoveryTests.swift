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
}
