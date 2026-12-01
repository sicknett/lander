import Foundation

/// SHA-256 written out in plain Swift, so the same code runs on macOS and Linux with no crypto
/// package. Used for stable ids, image tags and password hashing (through HMAC and PBKDF2).
public struct SHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    private static let initial: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]

    private var state: [UInt32]
    private var buffer: [UInt8] = []
    private var length: UInt64 = 0

    public init() {
        state = Self.initial
        buffer.reserveCapacity(64)
    }

    /// Starts from a state already fed whole blocks (HMAC's precomputed pads).
    init(state: [UInt32], length: UInt64) {
        self.state = state
        self.length = length
        buffer.reserveCapacity(64)
    }

    public mutating func update(_ bytes: [UInt8]) {
        length &+= UInt64(bytes.count)
        var i = 0
        if !buffer.isEmpty {
            let take = min(64 - buffer.count, bytes.count)
            buffer.append(contentsOf: bytes[0..<take])
            i = take
            if buffer.count == 64 {
                Self.compress(&state, buffer, 0)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        while bytes.count - i >= 64 {
            Self.compress(&state, bytes, i)
            i += 64
        }
        if i < bytes.count { buffer.append(contentsOf: bytes[i...]) }
    }

    public mutating func finish() -> [UInt8] {
        let bits = length &* 8
        var tail = buffer
        tail.append(0x80)
        while tail.count % 64 != 56 { tail.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) { tail.append(UInt8(truncatingIfNeeded: bits >> UInt64(shift))) }
        var at = 0
        while at < tail.count {
            Self.compress(&state, tail, at)
            at += 64
        }
        var out: [UInt8] = []
        out.reserveCapacity(32)
        for word in state {
            out.append(UInt8(truncatingIfNeeded: word >> 24))
            out.append(UInt8(truncatingIfNeeded: word >> 16))
            out.append(UInt8(truncatingIfNeeded: word >> 8))
            out.append(UInt8(truncatingIfNeeded: word))
        }
        return out
    }

    /// The state after whole blocks only; used to precompute HMAC's inner and outer pads.
    var blockState: (state: [UInt32], length: UInt64)? {
        buffer.isEmpty ? (state, length) : nil
    }

    public static func hash(_ bytes: [UInt8]) -> [UInt8] {
        var h = SHA256()
        h.update(bytes)
        return h.finish()
    }

    public static func hash(_ text: String) -> [UInt8] { hash(Array(text.utf8)) }

    public static func hex(_ text: String) -> String { Hex.encode(hash(text)) }

    @inline(__always)
    private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }

    private static func compress(_ h: inout [UInt32], _ block: [UInt8], _ offset: Int) {
        var w = [UInt32](repeating: 0, count: 64)
        block.withUnsafeBufferPointer { p in
            for t in 0..<16 {
                let i = offset + t * 4
                w[t] = UInt32(p[i]) << 24 | UInt32(p[i + 1]) << 16 | UInt32(p[i + 2]) << 8 | UInt32(p[i + 3])
            }
        }
        for t in 16..<64 {
            let s0 = rotr(w[t - 15], 7) ^ rotr(w[t - 15], 18) ^ (w[t - 15] >> 3)
            let s1 = rotr(w[t - 2], 17) ^ rotr(w[t - 2], 19) ^ (w[t - 2] >> 10)
            w[t] = w[t - 16] &+ s0 &+ w[t - 7] &+ s1
        }
        var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
        for t in 0..<64 {
            let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            let ch = (e & f) ^ (~e & g)
            let t1 = hh &+ s1 &+ ch &+ k[t] &+ w[t]
            let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let t2 = s0 &+ maj
            hh = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
        }
        h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d; h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
    }
}

public enum Hex {
    private static let digits = Array("0123456789abcdef".utf8)

    public static func encode(_ bytes: [UInt8]) -> String {
        var out = [UInt8]()
        out.reserveCapacity(bytes.count * 2)
        for b in bytes {
            out.append(digits[Int(b >> 4)])
            out.append(digits[Int(b & 0x0f)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    public static func decode(_ text: String) -> [UInt8]? {
        let chars = Array(text.utf8)
        guard chars.count % 2 == 0 else { return nil }
        func value(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 97...102: return c - 87
            case 65...70: return c - 55
            default: return nil
            }
        }
        var out = [UInt8]()
        out.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = value(chars[i]), let lo = value(chars[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
            i += 2
        }
        return out
    }
}

/// HMAC-SHA256 with the key's pads hashed once, so PBKDF2's many rounds cost two blocks each.
struct HMACSHA256 {
    private let inner: (state: [UInt32], length: UInt64)
    private let outer: (state: [UInt32], length: UInt64)

    init(key: [UInt8]) {
        var k = key.count > 64 ? SHA256.hash(key) : key
        k += [UInt8](repeating: 0, count: 64 - k.count)
        var i = SHA256()
        i.update(k.map { $0 ^ 0x36 })
        var o = SHA256()
        o.update(k.map { $0 ^ 0x5c })
        inner = i.blockState!
        outer = o.blockState!
    }

    func mac(_ message: [UInt8]) -> [UInt8] {
        var i = SHA256(state: inner.state, length: inner.length)
        i.update(message)
        var o = SHA256(state: outer.state, length: outer.length)
        o.update(i.finish())
        return o.finish()
    }
}

/// Passwords are kept as PBKDF2-HMAC-SHA256 with a random salt, in one text field:
/// `pbkdf2-sha256$<rounds>$<salt hex>$<hash hex>`.
public enum PasswordHash {
    public static let defaultRounds = 120_000

    static func pbkdf2(password: [UInt8], salt: [UInt8], rounds: Int, length: Int = 32) -> [UInt8] {
        let prf = HMACSHA256(key: password)
        var out: [UInt8] = []
        var block: UInt32 = 1
        while out.count < length {
            var u = prf.mac(salt + [UInt8(block >> 24), UInt8(truncatingIfNeeded: block >> 16), UInt8(truncatingIfNeeded: block >> 8), UInt8(truncatingIfNeeded: block)])
            var t = u
            if rounds > 1 {
                for _ in 1..<rounds {
                    u = prf.mac(u)
                    for j in 0..<t.count { t[j] ^= u[j] }
                }
            }
            out += t
            block += 1
        }
        return Array(out.prefix(length))
    }

    public static func make(_ password: String, rounds: Int = defaultRounds) -> String {
        let salt = Random.bytes(16)
        let hash = pbkdf2(password: Array(password.utf8), salt: salt, rounds: rounds)
        return "pbkdf2-sha256$\(rounds)$\(Hex.encode(salt))$\(Hex.encode(hash))"
    }

    public static func verify(_ password: String, against stored: String) -> Bool {
        let parts = stored.split(separator: "$").map(String.init)
        guard parts.count == 4, parts[0] == "pbkdf2-sha256", let rounds = Int(parts[1]), rounds > 0,
              let salt = Hex.decode(parts[2]), let expected = Hex.decode(parts[3]) else { return false }
        let made = pbkdf2(password: Array(password.utf8), salt: salt, rounds: rounds, length: expected.count)
        // Compared in full every time, so the time taken says nothing about where they differ.
        var difference: UInt8 = 0
        for (a, b) in zip(made, expected) { difference |= a ^ b }
        return difference == 0 && made.count == expected.count
    }
}

public enum Random {
    /// Bytes from the system's secure generator.
    public static func bytes(_ count: Int) -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }

    public static func hex(_ count: Int) -> String { Hex.encode(bytes(count)) }
}

/// Jellyfin ids are GUIDs written as 32 hex digits. Lander makes them from a stable key (an
/// IMDb or TMDB id, a season or episode number, a catalogue), so the same title has the same id
/// on every start and every install, and a client's saved state stays valid.
public enum StableID {
    public static func make(_ key: String) -> String {
        var bytes = Array(SHA256.hash("lander:" + key).prefix(16))
        // Marked as a name-based UUID (version 5, RFC 4122 variant), as clients that parse GUIDs expect.
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return Hex.encode(bytes)
    }

    /// Accepts both the 32-digit form and the dashed form clients sometimes send back.
    public static func normalise(_ id: String) -> String {
        id.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// Whether an id (normalised) has the form Lander's ids have: 32 hex digits.
    public static func isValid(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// A short tag for an image address, so clients cache a picture until it changes.
    public static func tag(_ text: String) -> String {
        Hex.encode(Array(SHA256.hash(text).prefix(8)))
    }
}
