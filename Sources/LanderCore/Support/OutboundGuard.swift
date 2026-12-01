import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// The one home or local address an addon may serve its own files from: decided when the admin
/// adds the addon, from its link. Only an addon whose host was then a private or loopback address
/// (written as one, or a name that resolved only to such addresses) gets it, and only for those
/// addresses and that port. An addon on a public name never does, whatever its name points at later.
public struct HomeAccess: Codable, Sendable, Equatable, Hashable {
    public var addresses: [String]
    public var port: Int

    public init(addresses: [String], port: Int) {
        self.addresses = addresses
        self.port = port
    }
}

/// Decides which addresses Lander itself may fetch, and how it connects to them. Addresses come
/// from addons (sources, subtitles, redirects), so without this a hostile addon or a crafted
/// source could make Lander reach the machine it runs on, the home network, or a cloud metadata
/// service. Only http and https are fetched, and only from public addresses (or an addon's own
/// `HomeAccess`), checked after DNS and again on every redirect. The answer checked is the one
/// connected to: plain http connects to the checked address itself; https keeps its certificate
/// check (a rebound name cannot show a valid certificate) and must resolve the same way twice.
public enum OutboundGuard {
    public struct Refused: Error, CustomStringConvertible {
        public let reason: String
        public var description: String { "refused to fetch: \(reason)" }
    }

    /// What to connect to: the address to ask (for http, the checked IP itself), and the name to
    /// send as `Host` when it was replaced.
    public struct Target: Sendable, Equatable {
        public var url: URL
        public var hostHeader: String?
    }

    public typealias Resolver = @Sendable (String) -> [Address]

    static func defaultPort(_ scheme: String) -> Int { scheme == "https" ? 443 : 80 }

    /// Checks `url` and says how to connect to it. Throws when Lander must not fetch it.
    public static func prepare(_ url: URL, home: HomeAccess?, resolver: Resolver = OutboundGuard.resolve) throws -> Target {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw Refused(reason: "only http and https addresses are fetched")
        }
        guard let rawHost = url.host, !rawHost.isEmpty else { throw Refused(reason: "the address has no host") }
        let host = normalised(rawHost)
        let port = url.port ?? defaultPort(scheme)
        let addresses = resolver(host)
        guard !addresses.isEmpty else { throw Refused(reason: "the host could not be found") }
        for a in addresses where isPrivate(a) {
            guard let home, home.port == port, home.addresses.contains(a.description) else {
                throw Refused(reason: "\(a.description) is a local or private address")
            }
        }
        if scheme == "https" {
            // The certificate check stops a rebound name; a second, different answer is refused too.
            let again = resolver(host)
            guard Set(again) == Set(addresses) else { throw Refused(reason: "the host's address changed while it was checked") }
            return Target(url: url, hostHeader: nil)
        }
        // Plain http: connect to the address just checked, so the connection cannot go elsewhere.
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw Refused(reason: "the address could not be read") }
        // IPv4 first: a home server is far more often reachable on it.
        let chosen = addresses.first { if case .v4 = $0 { return true } else { return false } } ?? addresses[0]
        switch chosen {
        case .v4: parts.host = chosen.description
        case .v6: parts.percentEncodedHost = "[\(chosen.description)]"
        }
        guard let pinned = parts.url else { throw Refused(reason: "the address could not be read") }
        let header = rawHost.contains(":") && !rawHost.hasPrefix("[") ? "[\(rawHost)]" : rawHost
        return Target(url: pinned, hostHeader: url.port.map { "\(header):\($0)" } ?? header)
    }

    /// The same, run away from the caller's thread (DNS can take a moment).
    public static func prepareAsync(_ url: URL, home: HomeAccess?) async throws -> Target {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Target, Error>) in
            DispatchQueue.global().async {
                do { c.resume(returning: try prepare(url, home: home)) } catch { c.resume(throwing: error) }
            }
        }
    }

    /// Whether Lander may fetch `url` (the check alone).
    public static func check(_ url: URL, home: HomeAccess?, resolver: Resolver = OutboundGuard.resolve) throws {
        _ = try prepare(url, home: home, resolver: resolver)
    }

    /// The home access an addon's link earns: its host is a private or loopback address, or a name
    /// that resolves only to such addresses. Nil for an addon on a public address.
    public static func homeAccess(for link: String, resolver: Resolver = OutboundGuard.resolve) -> HomeAccess? {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host.map(normalised), !host.isEmpty else { return nil }
        let addresses = resolver(host)
        guard !addresses.isEmpty, addresses.allSatisfy(isPrivate) else { return nil }
        return HomeAccess(addresses: addresses.map(\.description), port: url.port ?? defaultPort(scheme))
    }

    static func normalised(_ host: String) -> String {
        var h = host.lowercased()
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        return h
    }

    // MARK: Addresses

    public enum Address: Hashable, Sendable, CustomStringConvertible {
        case v4([UInt8])
        case v6([UInt8])

        public var description: String {
            switch self {
            case .v4(let b): return b.map(String.init).joined(separator: ".")
            case .v6(let b):
                return stride(from: 0, to: 16, by: 2).map { String(UInt16(b[$0]) << 8 | UInt16(b[$0 + 1]), radix: 16) }.joined(separator: ":")
            }
        }
    }

    /// Every address the host resolves to (a literal address resolves to itself).
    public static func resolve(_ host: String) -> [Address] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        #if canImport(Glibc) || canImport(Musl)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = SOCK_STREAM
        #endif
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return [] }
        defer { freeaddrinfo(first) }
        var out: [Address] = []
        var node: UnsafeMutablePointer<addrinfo>? = first
        while let n = node {
            if let sa = n.pointee.ai_addr {
                switch Int32(sa.pointee.sa_family) {
                case AF_INET:
                    sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { p in
                        var addr = p.pointee.sin_addr
                        let a = Address.v4(withUnsafeBytes(of: &addr) { Array($0) })
                        if !out.contains(a) { out.append(a) }
                    }
                case AF_INET6:
                    sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { p in
                        var addr = p.pointee.sin6_addr
                        let a = Address.v6(withUnsafeBytes(of: &addr) { Array($0) })
                        if !out.contains(a) { out.append(a) }
                    }
                default:
                    break
                }
            }
            node = n.pointee.ai_next
        }
        return out
    }

    /// Loopback, private, link-local (cloud metadata lives at 169.254.169.254), shared, multicast,
    /// reserved and unspecified addresses.
    public static func isPrivate(_ a: Address) -> Bool {
        switch a {
        case .v4(let b):
            guard b.count == 4 else { return true }
            switch (b[0], b[1]) {
            case (0, _), (10, _), (127, _): return true
            case (169, 254): return true
            case (172, 16...31): return true
            case (192, 168): return true
            case (100, 64...127): return true
            case (192, 0) where b[2] == 0: return true
            case (198, 18...19): return true
            default: return b[0] >= 224
            }
        case .v6(let b):
            guard b.count == 16 else { return true }
            if b.allSatisfy({ $0 == 0 }) { return true }                                  // ::
            if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }            // ::1
            if b[0] & 0xFE == 0xFC { return true }                                        // fc00::/7
            if b[0] == 0xFE && b[1] & 0xC0 == 0x80 { return true }                        // fe80::/10
            if b[0] == 0xFF { return true }                                               // multicast
            // An IPv4 address written as IPv6 (::ffff:a.b.c.d, ::a.b.c.d, 64:ff9b::a.b.c.d).
            let mapped = b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xFF && b[11] == 0xFF
            let compat = b[0..<12].allSatisfy({ $0 == 0 })
            let nat64 = b[0] == 0 && b[1] == 0x64 && b[2] == 0xFF && b[3] == 0x9B && b[4..<12].allSatisfy({ $0 == 0 })
            if mapped || compat || nat64 { return isPrivate(.v4(Array(b[12..<16]))) }
            return false
        }
    }
}
