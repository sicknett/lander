import XCTest
@testable import LanderCore

final class MaintenanceTests: XCTestCase {
    private var folder: String!
    private var store: Store!

    override func setUpWithError() throws {
        folder = NSTemporaryDirectory() + "lander-maint-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        store = try Store(path: Lander.databasePath(in: folder))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: folder)
    }

    func testResetKeepsEverythingButThePassword() throws {
        let admin = try store.addUser(name: "Admin", password: "forgotten", isAdmin: true, rounds: 1000)
        try store.saveUserData(admin.id, "item", { var d = UserItemData(); d.favorite = true; return d }())
        try store.addSession(Session(token: "t1", userId: admin.id, deviceId: "tv", deviceName: "TV", client: "ROVE", version: "1", created: 0, lastSeen: 0))
        let made = try Maintenance.resetPassword(store, user: "admin", rounds: 1000)
        XCTAssertEqual(made.count, 16)
        let after = try XCTUnwrap(store.user(named: "Admin"))
        XCTAssertTrue(PasswordHash.verify(made, against: after.passwordHash))
        XCTAssertFalse(PasswordHash.verify("forgotten", against: after.passwordHash))
        XCTAssertNil(store.session(token: "t1"), "devices sign in again")
        XCTAssertEqual(store.userData(admin.id, "item").favorite, true, "nothing else is lost")
        XCTAssertTrue(after.isAdmin)
        _ = try Maintenance.resetPassword(store, user: "Admin", to: "chosen one", rounds: 1000)
        XCTAssertTrue(PasswordHash.verify("chosen one", against: store.user(named: "Admin")!.passwordHash))
        XCTAssertThrowsError(try Maintenance.resetPassword(store, user: "nobody", rounds: 1000))
        XCTAssertThrowsError(try Maintenance.resetPassword(store, user: "Admin", to: "abc", rounds: 1000), "too short")
    }

    func testResetFromTheEnvironmentHappensOnce() throws {
        try store.addUser(name: "kid", password: "x1234", isAdmin: false, rounds: 1000)
        try store.addUser(name: "owner", password: "old-one", isAdmin: true, rounds: 1000)
        XCTAssertEqual(try Maintenance.resetFromEnvironment(store, password: "new-secret", user: nil, rounds: 1000), "owner", "the first admin")
        XCTAssertNil(try Maintenance.resetFromEnvironment(store, password: "new-secret", user: nil, rounds: 1000), "already that password: nothing to do")
        XCTAssertTrue(PasswordHash.verify("new-secret", against: store.user(named: "owner")!.passwordHash))
        XCTAssertThrowsError(try Maintenance.resetFromEnvironment(store, password: "y12345", user: "ghost", rounds: 1000))
    }

    func testAddressesShownForApps() {
        let found = ["192.168.1.20", "172.17.0.2", "10.0.0.4"]
        XCTAssertEqual(HostAddresses.shareable(inContainer: true, addresses: found), ["192.168.1.20", "10.0.0.4"], "Docker's own network is left out")
        XCTAssertEqual(HostAddresses.shareable(inContainer: true, addresses: ["172.18.0.3"]), [])
        XCTAssertEqual(HostAddresses.shareable(inContainer: false, addresses: found), found)
        XCTAssertFalse(HostAddresses.ipv4().contains("127.0.0.1"))
    }

    func testTheSetAddressComesFirst() async throws {
        var config = LanderConfig(dataDirectory: folder + "/server", port: 8096)
        config.passwordRounds = 1000
        config.refreshInBackground = false
        config.adminUser = "admin"
        config.adminPassword = "secret"
        config.publicURL = "https://lander.example.com/"
        let lander = try Lander(config: config, log: LanderLog(level: .error))
        let body = try JSONSerialization.data(withJSONObject: ["Username": "admin", "Pw": "secret"])
        let auth = await lander.handle(APIRequest(method: "POST", path: "/Users/AuthenticateByName", body: body))
        guard case .data(let d) = auth.body, let token = (try JSONSerialization.jsonObject(with: d) as? [String: Any])?["AccessToken"] as? String else {
            return XCTFail("no sign-in")
        }
        let state = await lander.handle(APIRequest(method: "GET", path: "/lander/api/state", headers: ["X-Emby-Token": token]))
        guard case .data(let s) = state.body, let object = try JSONSerialization.jsonObject(with: s) as? [String: Any],
              let connect = object["connect"] as? [String: Any], let addresses = connect["addresses"] as? [String] else { return XCTFail("no state") }
        XCTAssertEqual(addresses.first, "https://lander.example.com")
        XCTAssertEqual(connect["port"] as? Int, 8096)
        let info = await lander.handle(APIRequest(method: "GET", path: "/System/Info/Public"))
        guard case .data(let i) = info.body else { return XCTFail() }
        XCTAssertEqual((try JSONSerialization.jsonObject(with: i) as? [String: Any])?["LocalAddress"] as? String, "https://lander.example.com")
    }
}
