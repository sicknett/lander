import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// Jellyfin's local network discovery: apps send "Who is JellyfinServer?" to UDP port 7359 (often
/// as a broadcast) and every server answers with its address, id and name, so it appears in the
/// app without typing an address.
public enum Discovery {
    public static let defaultPort = 7359

    /// Whether to answer this sender at all. Discovery is for the home network, and an answer to a
    /// forged sender could be used to send traffic at someone else: only senders on one of this
    /// machine's own networks, or in the private, link-local, shared (CGNAT, Tailscale) and ULA
    /// ranges, or this machine itself, are answered.
    public static func mayAnswer(_ sender: String, interfaces: [HostAddresses.Interface] = HostAddresses.interfaces()) -> Bool {
        if let v4 = HostAddresses.parse(sender) {
            if interfaces.contains(where: { $0.contains(v4) }) { return true }
            switch (v4[0], v4[1]) {
            case (10, _), (127, _): return true
            case (172, 16...31), (192, 168), (169, 254), (100, 64...127): return true
            default: return false
            }
        }
        let lower = sender.lowercased()
        if lower == "::1" { return true }
        // IPv6: link-local (fe80::/10) and unique local (fc00::/7) only.
        guard let first = lower.split(separator: ":", omittingEmptySubsequences: false).first, let word = UInt16(first, radix: 16) else { return false }
        return word & 0xFFC0 == 0xFE80 || word & 0xFE00 == 0xFC00
    }

    /// Whether the address Lander listens on keeps it to this machine: then discovery stays off.
    public static func isLoopback(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return h == "localhost" || h == "::1" || h.hasPrefix("127.")
    }

    /// Whether a datagram is a discovery question.
    public static func isQuestion(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("who is jellyfinserver")
    }

    /// The answer to send back, or nil when there is nothing useful to say: the question was
    /// something else, or (in Docker, with no `LANDER_PUBLIC_URL`) the only address known is the
    /// container's own, which no app at home could reach.
    public static func answer(to text: String, from sender: String, publicURL: String?, port: Int, serverId: String, serverName: String,
                              interfaces: [HostAddresses.Interface] = HostAddresses.interfaces(),
                              inContainer: Bool = HostAddresses.inContainer) -> String? {
        guard isQuestion(text) else { return nil }
        let address: String
        if let url = publicURL?.trimmingCharacters(in: .whitespaces), !url.isEmpty {
            address = url.hasSuffix("/") ? String(url.dropLast()) : url
        } else if let local = localAddress(facing: sender, interfaces: interfaces, inContainer: inContainer) {
            address = "http://\(local):\(port)"
        } else {
            return nil
        }
        // Kept small: a name of a few dozen characters at most, an address of a few hundred.
        let object: [String: Any] = ["Address": String(address.prefix(200)), "Id": String(serverId.prefix(64)),
                                     "Name": String(serverName.prefix(64)), "EndpointAddress": NSNull()]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// The address of the interface the question came in on: the one on the asker's own network.
    /// Asked from this machine itself, any of its addresses will do.
    public static func localAddress(facing sender: String, interfaces: [HostAddresses.Interface], inContainer: Bool) -> String? {
        let usable = interfaces.filter { !inContainer || !HostAddresses.isDockerBridge($0.address) }
        guard let from = HostAddresses.parse(sender) else { return usable.first?.address }
        if let same = usable.first(where: { $0.contains(from) }) { return same.address }
        if from[0] == 127 { return usable.first?.address }
        // Another network (a routed or VPN client): the first home address is the best guess.
        return usable.first?.address
    }
}

extension HostAddresses {
    /// One IPv4 interface address with its network mask.
    public struct Interface: Sendable, Equatable {
        public var address: String
        public var mask: String

        public init(address: String, mask: String) {
            self.address = address
            self.mask = mask
        }

        /// Whether `other` is on this interface's network.
        public func contains(_ other: [UInt8]) -> Bool {
            guard let a = HostAddresses.parse(address), let m = HostAddresses.parse(mask) else { return false }
            return (0..<4).allSatisfy { a[$0] & m[$0] == other[$0] & m[$0] }
        }
    }

    static func parse(_ text: String) -> [UInt8]? {
        var t = text
        if t.hasPrefix("::ffff:") { t = String(t.dropFirst(7)) }
        let parts = t.split(separator: ".").compactMap { UInt8($0) }
        return parts.count == 4 ? parts : nil
    }

    /// This machine's IPv4 interfaces that are up, without loopback, with their masks.
    public static func interfaces() -> [Interface] {
        var out: [Interface] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(first) }
        func text(_ sa: UnsafeMutablePointer<sockaddr>?) -> String? {
            guard let sa, Int32(sa.pointee.sa_family) == AF_INET else { return nil }
            return sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { p in
                var addr = p.pointee.sin_addr
                return withUnsafeBytes(of: &addr) { Array($0) }.map(String.init).joined(separator: ".")
            }
        }
        var node: UnsafeMutablePointer<ifaddrs>? = first
        while let n = node {
            defer { node = n.pointee.ifa_next }
            let flags = Int32(n.pointee.ifa_flags)
            guard flags & Int32(IFF_UP) != 0, flags & Int32(IFF_LOOPBACK) == 0,
                  let address = text(n.pointee.ifa_addr), !address.hasPrefix("169.254.") else { continue }
            let mask = text(n.pointee.ifa_netmask) ?? "255.255.255.0"
            if !out.contains(where: { $0.address == address }) { out.append(Interface(address: address, mask: mask)) }
        }
        return out
    }
}

/// At most a few answers per sender in a short time, in a table of bounded size, so discovery
/// cannot be used to make Lander send a flood.
public final class DiscoveryLimiter: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String: [Date]] = [:]
    let perSender: Int
    let window: TimeInterval
    let mostSenders: Int

    public init(perSender: Int = 5, window: TimeInterval = 10, mostSenders: Int = 1024) {
        self.perSender = perSender
        self.window = window
        self.mostSenders = mostSenders
    }

    /// Whether `sender` may have an answer now (and counts it).
    public func allow(_ sender: String, now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if seen[sender] == nil, seen.count >= mostSenders {
            seen = seen.filter { $0.value.contains { now.timeIntervalSince($0) < window } }
            // Still full of senders seen just now: a newcomer waits.
            if seen.count >= mostSenders { return false }
        }
        var times = (seen[sender] ?? []).filter { now.timeIntervalSince($0) < window }
        guard times.count < perSender else {
            seen[sender] = times
            return false
        }
        times.append(now)
        seen[sender] = times
        return true
    }
}
