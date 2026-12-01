import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// Decides which addresses Lander itself may fetch. Addresses come from addons (sources,
/// subtitles, redirects), so without this a hostile addon or a crafted source could make Lander
/// reach the machine it runs on, the home network, or a cloud metadata service. Only http and
/// https are fetched, and only from public addresses, checked after DNS and again on every
/// redirect. One exception: an addon the admin added at a home or local address may serve its
/// own files from that same host (that is how home setups work); no other private host is allowed.
public enum OutboundGuard {
    public struct Refused: Error, CustomStringConvertible {
        public let reason: String
        public var description: String { "refused to fetch: \(reason)" }
    }

    /// Throws unless Lander may fetch `url`. `allowedHost` is the host of the addon the address
    /// came from (compared without regard to case).
    public static func check(_ url: URL, allowedHost: String?) throws {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw Refused(reason: "only http and https addresses are fetched")
        }
        guard var host = url.host?.lowercased(), !host.isEmpty else { throw Refused(reason: "the address has no host") }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if let allowed = allowedHost?.lowercased(), Self.normalised(allowed) == host { return }
        let addresses = resolve(host)
        guard !addresses.isEmpty else { throw Refused(reason: "the host could not be found") }
        if let bad = addresses.first(where: isPrivate) {
            throw Refused(reason: "\(bad.description) is a local or private address")
        }
    }

    /// The same check, run away from the caller's thread (DNS can take a moment).
    public static func checkAsync(_ url: URL, allowedHost: String?) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            DispatchQueue.global().async {
                do {
                    try check(url, allowedHost: allowedHost)
                    c.resume()
                } catch {
                    c.resume(throwing: error)
                }
            }
        }
    }

    static func normalised(_ host: String) -> String {
        var h = host.lowercased()
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        return h
    }

    /// The host of an addon's manifest link, which its own files may share.
    public static func host(of link: String) -> String? {
        URL(string: link)?.host.map(normalised)
    }

    // MARK: Addresses

    public enum Address: Equatable, CustomStringConvertible {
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
    static func resolve(_ host: String) -> [Address] {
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
                        out.append(.v4(withUnsafeBytes(of: &addr) { Array($0) }))
                    }
                case AF_INET6:
                    sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { p in
                        var addr = p.pointee.sin6_addr
                        out.append(.v6(withUnsafeBytes(of: &addr) { Array($0) }))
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
