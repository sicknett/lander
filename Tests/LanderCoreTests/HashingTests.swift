import XCTest
@testable import LanderCore

final class HashingTests: XCTestCase {
    func testSHA256KnownAnswers() {
        XCTAssertEqual(SHA256.hex(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256.hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        // Longer than one block, to cover the buffering.
        XCTAssertEqual(SHA256.hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        XCTAssertEqual(SHA256.hex(String(repeating: "a", count: 1000)), "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3")
    }

    func testPBKDF2KnownAnswers() {
        let one = PasswordHash.pbkdf2(password: Array("password".utf8), salt: Array("salt".utf8), rounds: 1)
        XCTAssertEqual(Hex.encode(one), "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b")
        let two = PasswordHash.pbkdf2(password: Array("password".utf8), salt: Array("salt".utf8), rounds: 2)
        XCTAssertEqual(Hex.encode(two), "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43")
        let many = PasswordHash.pbkdf2(password: Array("password".utf8), salt: Array("salt".utf8), rounds: 4096)
        XCTAssertEqual(Hex.encode(many), "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a")
    }

    func testPasswordsAreSaltedAndVerified() {
        let a = PasswordHash.make("open sesame", rounds: 1000)
        let b = PasswordHash.make("open sesame", rounds: 1000)
        XCTAssertNotEqual(a, b, "each hash has its own salt")
        XCTAssertTrue(a.hasPrefix("pbkdf2-sha256$1000$"))
        XCTAssertTrue(PasswordHash.verify("open sesame", against: a))
        XCTAssertFalse(PasswordHash.verify("open sesame!", against: a))
        XCTAssertFalse(PasswordHash.verify("", against: a))
        XCTAssertFalse(PasswordHash.verify("open sesame", against: "garbage"))
    }

    func testStableIdsAreGuidsAndStable() {
        let a = StableID.make("movie:tt0111161")
        XCTAssertEqual(a, StableID.make("movie:tt0111161"))
        XCTAssertNotEqual(a, StableID.make("series:tt0111161"))
        XCTAssertEqual(a.count, 32)
        XCTAssertTrue(a.allSatisfy { $0.isHexDigit })
        XCTAssertEqual(Array(a)[12], "5", "marked as a version 5 UUID")
        XCTAssertTrue("89ab".contains(Array(a)[16]), "RFC 4122 variant")
        let dashed = "\(a.prefix(8))-\(a.dropFirst(8).prefix(4))-\(a.dropFirst(12).prefix(4))-\(a.dropFirst(16).prefix(4))-\(a.dropFirst(20))"
        XCTAssertEqual(StableID.normalise(dashed.uppercased()), a)
    }

    func testRandomTokens() {
        let a = Random.hex(16), b = Random.hex(16)
        XCTAssertEqual(a.count, 32)
        XCTAssertNotEqual(a, b)
    }
}
