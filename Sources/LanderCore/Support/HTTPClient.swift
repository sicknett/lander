import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPStatusError: Error, CustomStringConvertible {
    public let code: Int
    public var description: String { "answered \(code)" }
}

/// An error in words safe to log: never the address asked (addon links and TMDB requests carry
/// keys), only what went wrong.
public enum SafeError {
    public static func describe(_ error: Error) -> String {
        if let status = error as? HTTPStatusError { return status.description }
        if let lander = error as? LanderError { return lander.message }
        if let refused = error as? OutboundGuard.Refused { return refused.description }
        if let large = error as? TooLarge { return large.description }
        if error is DecodingError { return "the answer could not be read" }
        if error is CancellationError { return "cancelled" }
        if let url = error as? URLError {
            switch url.code {
            case .timedOut: return "no answer in time"
            case .cannotConnectToHost: return "could not connect"
            case .cannotFindHost, .dnsLookupFailed: return "the address could not be found"
            case .notConnectedToInternet, .networkConnectionLost: return "the network went away"
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate: return "the secure connection failed"
            case .cancelled: return "cancelled"
            default: return "network error \(url.code.rawValue)"
            }
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain { return "network error \(ns.code)" }
        return "\(ns.domain) \(ns.code)"
    }
}

/// Where a request goes: a fixed service Lander trusts (TMDB), or an address that came from an
/// addon, which `OutboundGuard` checks before the request and on every redirect.
public enum Destination: Sendable {
    case trusted
    /// `home`: the addon's own home address, when it has one (`HomeAccess`).
    case outside(home: HomeAccess?)
}

/// Lander follows an outside address's redirects itself, one hop at a time, so each new address is
/// checked and connected to the same way as the first.
enum Hops {
    static let most = 5

    /// The request for one hop: to the checked address, with the name as `Host` for plain http.
    static func request(_ base: URLRequest, _ target: OutboundGuard.Target) -> URLRequest {
        var r = base
        r.url = target.url
        if let host = target.hostHeader { r.setValue(host, forHTTPHeaderField: "Host") }
        return r
    }

    /// Where a redirect answer points, read against the address asked (not the pinned one).
    static func next(_ response: HTTPURLResponse, from url: URL) -> URL? {
        guard (300..<400).contains(response.statusCode), response.statusCode != 304,
              let location = response.value(forHTTPHeaderField: "Location") else { return nil }
        return URL(string: location, relativeTo: url)?.absoluteURL
    }
}

/// An answer larger than the request allows.
public struct TooLarge: Error, CustomStringConvertible {
    public let limit: Int
    public var description: String { "the answer is larger than \(limit) bytes" }
}

/// Sizes Lander reads at most.
public enum Limits {
    /// Addon manifests, catalogues and meta answers, and TMDB's.
    public static let json = 10 << 20
    public static let subtitle = 5 << 20
}

/// A body read up to a limit, counted as it arrives: an answer that says it is too large is
/// refused before its body, and one that grows too large is stopped there.
struct CappedBody {
    enum Outcome { case more, full, over }

    let limit: Int
    /// Keep the first `limit` bytes instead of failing (reading the start of a file).
    let truncate: Bool
    var data = Data()

    func accepts(expectedLength: Int64) -> Bool {
        truncate || expectedLength < 0 || expectedLength <= Int64(limit)
    }

    mutating func append(_ chunk: Data) -> Outcome {
        data.append(chunk)
        if data.count < limit { return .more }
        if truncate {
            if data.count > limit { data = data.prefix(limit) }
            return .full
        }
        return data.count > limit ? .over : .more
    }
}

/// Outgoing requests (addons, TMDB, probes), the same on macOS and Linux. Bodies are read as they
/// arrive and never past their limit; redirects are checked one by one before they are followed.
public final class HTTPClient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    public static let shared = HTTPClient()

    public static let userAgent = "Lander/\(LanderVersion.version)"

    private var session: URLSession!
    private let lock = NSLock()
    private var collectors: [Int: Collector] = [:]

    private final class Collector: @unchecked Sendable {
        var body: CappedBody
        let destination: Destination
        let continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>
        var response: HTTPURLResponse?
        var failure: Error?
        var finishedEarly = false

        init(body: CappedBody, destination: Destination, continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>) {
            self.body = body
            self.destination = destination
            self.continuation = continuation
        }
    }

    public override init() {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 8
        configuration.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    private func collector(_ task: URLSessionTask) -> Collector? {
        lock.lock()
        defer { lock.unlock() }
        return collectors[task.taskIdentifier]
    }

    /// The body and status of a request, read up to `limit` bytes. Addresses from outside are
    /// checked first, and each redirect before it is followed. Cancelling the calling task
    /// cancels the request.
    public func data(_ request: URLRequest, limit: Int = Limits.json, truncate: Bool = false,
                     destination: Destination = .trusted) async throws -> (Data, HTTPURLResponse) {
        guard case .outside(let home) = destination else { return try await hop(request, limit: limit, truncate: truncate, destination: destination) }
        guard var url = request.url else { throw URLError(.badURL) }
        for _ in 0...Hops.most {
            let target = try await OutboundGuard.prepareAsync(url, home: home)
            let (data, response) = try await hop(Hops.request(request, target), limit: limit, truncate: truncate, destination: destination)
            guard let next = Hops.next(response, from: url) else { return (data, response) }
            url = next
        }
        throw OutboundGuard.Refused(reason: "too many redirects")
    }

    /// One request. Outside addresses' redirects come back as answers, for `data` to check.
    private func hop(_ request: URLRequest, limit: Int, truncate: Bool, destination: Destination) async throws -> (Data, HTTPURLResponse) {
        let box = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>) in
                let task = session.dataTask(with: request)
                let c = Collector(body: CappedBody(limit: limit, truncate: truncate), destination: destination, continuation: continuation)
                lock.lock()
                collectors[task.taskIdentifier] = c
                lock.unlock()
                box.set(task)
                task.resume()
            }
        } onCancel: {
            box.cancel()
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // Outside addresses: never followed here; the redirect comes back as the answer and
        // `data` checks the next address before asking it.
        if let c = collector(task), case .outside = c.destination { return completionHandler(nil) }
        completionHandler(request)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let c = collector(dataTask) else { return completionHandler(.allow) }
        c.response = response as? HTTPURLResponse
        if !c.body.accepts(expectedLength: response.expectedContentLength) {
            c.failure = TooLarge(limit: c.body.limit)
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let c = collector(dataTask), c.failure == nil, !c.finishedEarly else { return }
        switch c.body.append(data) {
        case .more:
            break
        case .full:
            c.finishedEarly = true
            dataTask.cancel()
        case .over:
            c.failure = TooLarge(limit: c.body.limit)
            dataTask.cancel()
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let c = collectors.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let c else { return }
        if let failure = c.failure {
            c.continuation.resume(throwing: failure)
        } else if c.finishedEarly, let response = c.response {
            c.continuation.resume(returning: (c.body.data, response))
        } else if let error {
            c.continuation.resume(throwing: error)
        } else if let response = c.response ?? task.response as? HTTPURLResponse {
            c.continuation.resume(returning: (c.body.data, response))
        } else {
            c.continuation.resume(throwing: URLError(.badServerResponse))
        }
    }

    /// A GET with a time limit and a size limit; anything but a 2xx answer is an error.
    public func get(_ url: URL, timeout: TimeInterval, limit: Int = Limits.json, destination: Destination,
                    headers: [String: String] = [:]) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await data(request, limit: limit, destination: destination)
        guard (200..<300).contains(response.statusCode) else { throw HTTPStatusError(code: response.statusCode) }
        return data
    }

    /// The first bytes of a file, for reading its track list. A server that ignores the range is
    /// cut off at the limit.
    public func head(of url: URL, bytes: Int, headers: [String: String] = [:], timeout: TimeInterval = 8,
                     destination: Destination) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("bytes=0-\(bytes - 1)", forHTTPHeaderField: "Range")
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await data(request, limit: bytes, truncate: true, destination: destination)
        guard (200..<300).contains(response.statusCode) else { throw HTTPStatusError(code: response.statusCode) }
        return data
    }
}

/// Holds a task so a cancellation handler can reach it.
final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var cancelled = false

    func set(_ task: URLSessionTask) {
        lock.lock()
        self.task = task
        let cancel = cancelled
        lock.unlock()
        if cancel { task.cancel() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }
}

// MARK: - Passing a stream through

/// A file fetched from its source and handed on as it arrives, for sources that need headers a
/// redirect cannot carry. The source is paused while the client is behind, so memory stays flat
/// whatever the file's size.
public final class ProxyStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    public struct Head: Sendable {
        public var status: Int
        public var headers: [String: String]
    }

    private let lock = NSLock()
    private var chunks: [Data] = []
    private var buffered = 0
    private var finished = false
    private var failure: Error?
    private var waiter: CheckedContinuation<Data?, Error>?
    private var headWaiter: CheckedContinuation<Head, Error>?
    private var head: Head?
    private var paused = false
    private var task: URLSessionDataTask?
    private var session: URLSession?
    private var refusal: Error?

    private static let high = 8 << 20
    private static let low = 2 << 20

    /// Opens the source with the client's range and the source's own headers, and waits for its
    /// answer's head.
    public static func open(_ url: URL, headers: [String: String], range: String?, home: HomeAccess?) async throws -> (Head, ProxyStream) {
        var url = url
        for _ in 0...Hops.most {
            let target = try await OutboundGuard.prepareAsync(url, home: home)
            let (head, stream) = try await openHop(url, target, headers: headers, range: range)
            guard (300..<400).contains(head.status), head.status != 304, let location = head.headers.first(where: { $0.key.lowercased() == "location" })?.value,
                  let next = URL(string: location, relativeTo: url)?.absoluteURL else { return (head, stream) }
            stream.cancel()
            url = next
        }
        throw OutboundGuard.Refused(reason: "too many redirects")
    }

    private static func openHop(_ url: URL, _ target: OutboundGuard.Target, headers: [String: String], range: String?) async throws -> (Head, ProxyStream) {
        let stream = ProxyStream()
        var request = URLRequest(url: target.url)
        if let host = target.hostHeader { request.setValue(host, forHTTPHeaderField: "Host") }
        request.timeoutInterval = 30
        request.setValue(HTTPClient.userAgent, forHTTPHeaderField: "User-Agent")
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        if let range { request.setValue(range, forHTTPHeaderField: "Range") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration, delegate: stream, delegateQueue: nil)
        let task = session.dataTask(with: request)
        stream.session = session
        stream.task = task
        let head = try await withCheckedThrowingContinuation { (c: CheckedContinuation<Head, Error>) in
            stream.lock.lock()
            stream.headWaiter = c
            stream.lock.unlock()
            task.resume()
        }
        return (head, stream)
    }

    /// Redirects are never followed here: they come back as the answer, and `open` checks the
    /// next address before asking it.
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        let refused = refusal != nil
        lock.unlock()
        if refused {
            completionHandler(.cancel)
            return
        }
        var headers: [String: String] = [:]
        let http = response as? HTTPURLResponse
        for (k, v) in http?.allHeaderFields ?? [:] {
            if let k = k as? String, let v = v as? String { headers[k] = v }
        }
        let head = Head(status: http?.statusCode ?? 200, headers: headers)
        lock.lock()
        self.head = head
        let waiter = headWaiter
        headWaiter = nil
        lock.unlock()
        waiter?.resume(returning: head)
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if let waiter {
            self.waiter = nil
            lock.unlock()
            waiter.resume(returning: data)
            return
        }
        chunks.append(data)
        buffered += data.count
        let pause = buffered > Self.high && !paused
        if pause { paused = true }
        lock.unlock()
        if pause { dataTask.suspend() }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        finished = true
        let ending = refusal ?? error
        failure = ending
        let waiter = self.waiter
        self.waiter = nil
        let headWaiter = self.headWaiter
        self.headWaiter = nil
        lock.unlock()
        if let error = ending {
            waiter?.resume(throwing: error)
            headWaiter?.resume(throwing: error)
        } else {
            waiter?.resume(returning: nil)
            headWaiter?.resume(throwing: URLError(.badServerResponse))
        }
        session.finishTasksAndInvalidate()
    }

    /// The next piece of the file, or nil at its end.
    public func next() async throws -> Data? {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data?, Error>) in
            lock.lock()
            if !chunks.isEmpty {
                let data = chunks.removeFirst()
                buffered -= data.count
                let resume = paused && buffered < Self.low
                if resume { paused = false }
                lock.unlock()
                if resume { task?.resume() }
                c.resume(returning: data)
                return
            }
            if finished {
                let failure = self.failure
                lock.unlock()
                if let failure { c.resume(throwing: failure) } else { c.resume(returning: nil) }
                return
            }
            waiter = c
            let resume = paused
            paused = false
            lock.unlock()
            if resume { task?.resume() }
        }
    }

    /// The client went away: stop fetching.
    public func cancel() {
        task?.cancel()
        session?.invalidateAndCancel()
    }
}
