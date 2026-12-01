import Foundation

/// The path split into parts, matched against patterns like `users/*/items/*` without regard to
/// case (Jellyfin's routes are case-insensitive and clients spell them differently).
struct Path {
    let parts: [String]
    let lower: [String]

    init(_ raw: String) {
        var parts = raw.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        // Emby-style clients put everything under /emby.
        if let first = parts.first?.lowercased(), first == "emby" || first == "mediabrowser" { parts.removeFirst() }
        self.parts = parts
        lower = parts.map { $0.lowercased() }
    }

    /// The parts matched by `*`, or nil when the path does not match. A last pattern part like
    /// `stream.*` matches `stream.mkv`.
    func match(_ pattern: String) -> [String]? {
        let p = pattern.split(separator: "/").map(String.init)
        guard p.count == lower.count else { return nil }
        var captured: [String] = []
        for (i, part) in p.enumerated() {
            if part == "*" {
                captured.append(parts[i])
            } else if part.hasSuffix(".*") {
                let stem = String(part.dropLast(2))
                guard lower[i] == stem || lower[i].hasPrefix(stem + ".") else { return nil }
                captured.append(parts[i])
            } else if part != lower[i] {
                return nil
            }
        }
        return captured
    }

    var isEmpty: Bool { parts.isEmpty }
}

/// Who is asking: the signed-in user and the device.
struct Caller: Sendable {
    var user: User
    var session: Session
}

/// The client's own description of itself, from the Authorization header.
struct ClientInfo: Sendable {
    var client = "Unknown"
    var device = "Unknown"
    var deviceId = ""
    var version = "0"
    var token: String?

    /// `MediaBrowser Client="Swiftfin", Device="iPhone", DeviceId="…", Version="1.0", Token="…"`.
    init(_ request: APIRequest) {
        let header = request.headers["authorization"] ?? request.headers["x-emby-authorization"] ?? ""
        var rest = Substring(header)
        if let space = rest.firstIndex(of: " "), !rest[..<space].contains("=") { rest = rest[rest.index(after: space)...] }
        for pair in rest.split(separator: ",") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let key = kv[0].trimmingCharacters(in: .whitespaces).lowercased()
            var value = kv[1].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 { value = String(value.dropFirst().dropLast()) }
            value = value.removingPercentEncoding ?? value
            switch key {
            case "client": client = value
            case "device": device = value
            case "deviceid": deviceId = value
            case "version": version = value
            case "token": token = value
            default: break
            }
        }
        token = request.q("api_key") ?? request.q("apikey") ?? request.headers["x-emby-token"] ?? request.headers["x-mediabrowser-token"]
            ?? token
        if token?.isEmpty == true { token = nil }
        // Some clients send the token as a bearer.
        if token == nil, header.lowercased().hasPrefix("bearer ") { token = String(header.dropFirst(7)) }
    }
}
