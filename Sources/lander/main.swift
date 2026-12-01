import Foundation
import Hummingbird
import LanderCore
import NIOCore
import NIOPosix

// Lander's command line: where its data lives and which port it answers on. Everything can
// also come from the environment, which is how Docker sets it.
//
//   lander [--port 8096] [--host 0.0.0.0] [--data ./data]
//
//   lander reset-password <user> [new password]   sets a forgotten password (a random one is
//                                                  made and printed when none is given)
//   lander users                                   lists the users
//
// Environment: LANDER_PORT, LANDER_HOST, LANDER_DATA, LANDER_SERVER_NAME, LANDER_TMDB_KEY,
// LANDER_ADMIN_USER and LANDER_ADMIN_PASSWORD (an admin made at the first start),
// LANDER_RESET_ADMIN_PASSWORD and LANDER_RESET_ADMIN_USER (an admin's password set at start),
// LANDER_PUBLIC_URL (the address shown for apps), LANDER_TRAILERS ("off": no trailers from IMDb), LANDER_BUILTIN_METADATA ("off": no built-in
// Cinemeta), LANDER_DISCOVERY_PORT (UDP port for Jellyfin's
// local network discovery, default 7359; "off" turns it off), LANDER_REFRESH_HOURS,
// LANDER_LOG_LEVEL (debug, info, warning, error).

let environment = ProcessInfo.processInfo.environment
let arguments = Array(CommandLine.arguments.dropFirst())

func option(_ name: String, in arguments: [String] = arguments) -> String? {
    guard let at = arguments.firstIndex(of: name), at + 1 < arguments.count else { return nil }
    return arguments[at + 1]
}

/// Header names, reached through the fields type Hummingbird exports.
typealias FieldName = HTTPFields.Element.Name

if arguments.contains("--help") || arguments.contains("-h") {
    print("""
    lander: a media server that speaks the Jellyfin API and plays from addons.

      --port <n>     port to answer on (default 8096, or LANDER_PORT)
      --host <addr>  address to listen on (default 0.0.0.0, or LANDER_HOST)
      --data <dir>   where the database lives (default ./data, or LANDER_DATA)
      --discovery-port <n>
                     UDP port apps find Lander on (default 7359, or LANDER_DISCOVERY_PORT)
      --no-discovery do not answer apps looking for servers on the home network

    Open http://<host>:<port>/web/ to set it up.

      lander reset-password <user> [new password]
                     set a forgotten password; prints a new random one when none is given
      lander users   list the users

    In Docker: docker exec lander lander reset-password <user>
    """)
    exit(0)
}

// Maintenance from the machine itself: never reachable over the network.
if let command = arguments.first, ["reset-password", "users"].contains(command) {
    let folder = option("--data") ?? environment["LANDER_DATA"] ?? "./data"
    let path = Lander.databasePath(in: folder)
    guard FileManager.default.fileExists(atPath: path) else {
        FileHandle.standardError.write(Data("No Lander database in \(folder). Give its folder with --data.\n".utf8))
        exit(1)
    }
    Maintenance.becomeOwner(of: folder)
    do {
        let store = try Store(path: path)
        if command == "users" {
            for u in store.users() { print("\(u.name)\(u.isAdmin ? " (admin)" : "")") }
            exit(0)
        }
        let rest = arguments.dropFirst().filter { !$0.hasPrefix("--") && $0 != option("--data") }
        guard let name = rest.first else {
            FileHandle.standardError.write(Data("Which user? lander reset-password <user> [new password]\n".utf8))
            exit(2)
        }
        let given = rest.dropFirst().first
        let password = try Maintenance.resetPassword(store, user: name, to: given)
        print(given == nil ? "The password of \(name) is now: \(password)" : "The password of \(name) was changed.")
        print("Every device signed in as \(name) signs in again with it.")
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(SafeError.describe(error))\n".utf8))
        exit(1)
    }
}

let port = option("--port").flatMap(Int.init) ?? environment["LANDER_PORT"].flatMap(Int.init) ?? 8096
let host = option("--host") ?? environment["LANDER_HOST"] ?? "0.0.0.0"
let data = option("--data") ?? environment["LANDER_DATA"] ?? "./data"

var config = LanderConfig(dataDirectory: data, port: port)
config.serverName = environment["LANDER_SERVER_NAME"]
config.tmdbKey = environment["LANDER_TMDB_KEY"].flatMap { $0.isEmpty ? nil : $0 }
config.adminUser = environment["LANDER_ADMIN_USER"]
config.adminPassword = environment["LANDER_ADMIN_PASSWORD"]
config.resetAdminPassword = environment["LANDER_RESET_ADMIN_PASSWORD"]
config.resetAdminUser = environment["LANDER_RESET_ADMIN_USER"]
config.publicURL = environment["LANDER_PUBLIC_URL"].flatMap { $0.isEmpty ? nil : $0 }
config.trailers = !["off", "0", "false", "no"].contains((environment["LANDER_TRAILERS"] ?? "").lowercased())
config.builtInMeta = !["off", "0", "false", "no"].contains((environment["LANDER_BUILTIN_METADATA"] ?? "").lowercased())
if let hours = environment["LANDER_REFRESH_HOURS"].flatMap(Double.init) { config.refreshHours = hours }

let level: LanderLog.Level = switch environment["LANDER_LOG_LEVEL"]?.lowercased() {
case "debug": .debug
case "warning": .warning
case "error": .error
default: .info
}
let log = LanderLog(level: level)

let lander: Lander
do {
    lander = try Lander(config: config, log: log)
} catch {
    log.error("Lander could not start: \(error)")
    exit(1)
}
await lander.start()

/// Turns Hummingbird's requests into Lander's and back. Request lines are logged without their
/// query strings, which can carry tokens.
let responder = CallbackResponder<BasicRequestContext> { request, context in
    let started = Date()
    var query: [String: String] = [:]
    for (k, v) in request.uri.queryParameters {
        let key = String(k).lowercased()
        if query[key] == nil { query[key] = String(v).removingPercentEncoding ?? String(v) }
    }
    var headers: [String: String] = [:]
    for field in request.headers { headers[field.name.canonicalName] = field.value }
    // HTTP/1.1's Host header arrives as the request's authority.
    if headers["host"] == nil, let authority = request.head.authority { headers["host"] = authority }
    var body = Data()
    if request.method == .post || request.method == .put || request.method == .delete {
        let buffer = try await request.body.collect(upTo: 4 << 20)
        body = Data(buffer.readableBytesView)
    }
    let api = APIRequest(method: request.method.rawValue, path: request.uri.path, query: query, headers: headers, body: body)
    let answer = await lander.handle(api)

    var fields = HTTPFields()
    for (k, v) in answer.headers {
        if let name = FieldName(k) { fields[name] = v }
    }
    let status = HTTPResponse.Status(code: answer.status)
    let ms = Int(Date().timeIntervalSince(started) * 1000)
    if !request.uri.path.lowercased().contains("/images/") || answer.status >= 400 {
        log.debug("\(request.method.rawValue) \(request.uri.path) \(answer.status) \(ms) ms")
    }
    let isHead = request.method == .head
    switch answer.body {
    case .empty:
        return Response(status: status, headers: fields)
    case .data(let data):
        if fields[.contentLength] == nil { fields[.contentLength] = String(data.count) }
        return Response(status: status, headers: fields, body: isHead ? ResponseBody() : ResponseBody(byteBuffer: ByteBuffer(bytes: data)))
    case .proxy(let stream):
        let body = ResponseBody { writer in
            do {
                while let chunk = try await stream.next() {
                    try await writer.write(ByteBuffer(bytes: chunk))
                }
                try await writer.finish(nil)
            } catch {
                // The player went away (it seeks by closing and asking again): stop fetching.
                stream.cancel()
                throw error
            }
        }
        return Response(status: status, headers: fields, body: body)
    }
}

// Jellyfin's local network discovery: apps ask on UDP 7359 and Lander says where it is.
let discoverySetting = (option("--discovery-port") ?? environment["LANDER_DISCOVERY_PORT"] ?? String(Discovery.defaultPort)).lowercased()
if Discovery.isLoopback(host) {
    // Listening on this machine only: nothing at home could connect, so nothing is announced.
    log.info("Jellyfin discovery is off: Lander only listens on \(host)")
} else if !arguments.contains("--no-discovery"), !["off", "0", "false", "no"].contains(discoverySetting),
   let discoveryPort = Int(discoverySetting) {
    let serverId = lander.serverId
    let publicURL = config.publicURL
    let limiter = DiscoveryLimiter()
    let answer: @Sendable (String, String) -> String? = { text, sender in
        // Only home-network senders, a few times each: anything else is dropped without a word.
        guard Discovery.isQuestion(text), Discovery.mayAnswer(sender), limiter.allow(sender) else { return nil }
        return Discovery.answer(to: text, from: sender, publicURL: publicURL, port: port, serverId: serverId, serverName: lander.serverName)
    }
    // Every address when Lander listens on every address; else only the one it listens on.
    let everywhere = ["0.0.0.0", "::", "[::]", ""].contains(host)
    do {
        _ = try await DatagramBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .channelOption(.socketOption(.so_reuseaddr), value: 1)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(DiscoveryHandler(answer: answer, log: log))
                }
            }
            .bind(host: everywhere ? (host.contains(":") ? "::" : "0.0.0.0") : host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), port: discoveryPort)
            .get()
        log.info("answering Jellyfin discovery on UDP \(discoveryPort)")
    } catch {
        log.warning("Jellyfin discovery is off: UDP \(discoveryPort) could not be opened (\(error))")
    }
}

let app = Application(
    responder: responder,
    configuration: .init(address: .hostname(host, port: port), serverName: "Lander")
)
log.info("Lander \(LanderVersion.version) answering on \(host):\(port), data in \(data)")
try await app.runService()

/// Answers "Who is JellyfinServer?" datagrams with where Lander is.
final class DiscoveryHandler: ChannelInboundHandler, Sendable {
    typealias InboundIn = AddressedEnvelope<ByteBuffer>
    typealias OutboundOut = AddressedEnvelope<ByteBuffer>

    let answer: @Sendable (String, String) -> String?
    let log: LanderLog

    init(answer: @escaping @Sendable (String, String) -> String?, log: LanderLog) {
        self.answer = answer
        self.log = log
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let envelope = unwrapInboundIn(data)
        // Questions are a few dozen bytes: anything long is not one.
        guard envelope.data.readableBytes <= 512, let sender = envelope.remoteAddress.ipAddress else { return }
        let text = String(buffer: envelope.data)
        guard let reply = answer(text, sender) else { return }
        let buffer = context.channel.allocator.buffer(string: reply)
        context.writeAndFlush(wrapOutboundOut(AddressedEnvelope(remoteAddress: envelope.remoteAddress, data: buffer)), promise: nil)
        log.debug("answered discovery from \(sender)")
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        // A failed reply (the asker went away) is not a reason to stop listening.
    }
}
