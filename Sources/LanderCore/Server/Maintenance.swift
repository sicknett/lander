import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// Jobs run from the machine itself, never over the network: resetting a forgotten password and
/// listing users (`lander reset-password`, `lander users`). Whoever can run commands on the
/// machine or in the container already holds the database, so this gives nothing away.
public enum Maintenance {
    /// A password that is easy to type: no 0/O or 1/l/I to mix up.
    public static func makePassword(length: Int = 16) -> String {
        let alphabet = Array("abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &generator)] })
    }

    /// Sets a user's password, keeping everything else. Every device signed in as that user signs
    /// in again. Returns the password set.
    @discardableResult
    public static func resetPassword(_ store: Store, user name: String, to password: String? = nil,
                                     rounds: Int = PasswordHash.defaultRounds) throws -> String {
        guard let user = store.user(named: name) else {
            let names = store.users().map(\.name).joined(separator: ", ")
            throw LanderError("There is no user called \(name). Users: \(names.isEmpty ? "none yet" : names).", status: 404)
        }
        let new = password ?? makePassword()
        guard new.count >= 4 else { throw LanderError("A password needs at least four characters.") }
        try store.setPassword(userId: user.id, password: new, rounds: rounds)
        return new
    }

    /// `LANDER_RESET_ADMIN_PASSWORD` at start: sets that password on the admin named by
    /// `LANDER_RESET_ADMIN_USER` (or the first admin). Done only when it differs from the current
    /// one, so leaving the variable set does not sign everyone out at every start. Returns the
    /// user's name when it reset it.
    public static func resetFromEnvironment(_ store: Store, password: String, user: String?, rounds: Int) throws -> String? {
        let target: User?
        if let user, !user.isEmpty { target = store.user(named: user) } else { target = store.users().first { $0.isAdmin } }
        guard let target else { throw LanderError("LANDER_RESET_ADMIN_PASSWORD is set, but there is no such admin.") }
        if PasswordHash.verify(password, against: target.passwordHash) { return nil }
        try resetPassword(store, user: target.name, to: password, rounds: rounds)
        if !target.isAdmin { try store.setAdmin(userId: target.id, true) }
        return target.name
    }

    /// Run as root (as `docker exec` does), a maintenance command first becomes the owner of the
    /// data folder, so the database files it touches stay writable by the server.
    public static func becomeOwner(of path: String) {
        guard getuid() == 0 else { return }
        var info = stat()
        guard stat(path, &info) == 0, info.st_uid != 0 else { return }
        _ = setgroups(0, nil)
        _ = setgid(info.st_gid)
        _ = setuid(info.st_uid)
    }
}

/// The addresses other devices at home can use to reach this machine.
public enum HostAddresses {
    /// This machine's own IPv4 addresses, without loopback.
    public static func ipv4() -> [String] {
        var out: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(first) }
        var node: UnsafeMutablePointer<ifaddrs>? = first
        while let n = node {
            defer { node = n.pointee.ifa_next }
            let flags = Int32(n.pointee.ifa_flags)
            guard let sa = n.pointee.ifa_addr, Int32(sa.pointee.sa_family) == AF_INET,
                  flags & Int32(IFF_UP) != 0, flags & Int32(IFF_LOOPBACK) == 0 else { continue }
            var bytes: [UInt8] = []
            sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { p in
                var addr = p.pointee.sin_addr
                bytes = withUnsafeBytes(of: &addr) { Array($0) }
            }
            guard bytes.count == 4, bytes[0] != 169 || bytes[1] != 254 else { continue }
            let text = bytes.map(String.init).joined(separator: ".")
            if !out.contains(text) { out.append(text) }
        }
        return out
    }

    /// Running in a container: its addresses are the container's, not the machine's.
    public static var inContainer: Bool {
        FileManager.default.fileExists(atPath: "/.dockerenv") || FileManager.default.fileExists(atPath: "/run/.containerenv")
    }

    /// Docker's own networks (172.16.0.0/12): a container's address there means nothing to a TV.
    public static func isDockerBridge(_ address: String) -> Bool {
        let parts = address.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 172 && (16...31).contains(parts[1])
    }

    /// Addresses worth showing: in a container only those that are not on Docker's own network
    /// (with host networking the container sees the machine's real addresses).
    public static func shareable(inContainer: Bool = HostAddresses.inContainer, addresses: [String] = HostAddresses.ipv4()) -> [String] {
        inContainer ? addresses.filter { !isDockerBridge($0) } : addresses
    }
}
