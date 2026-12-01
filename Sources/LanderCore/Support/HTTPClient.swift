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

/// Outgoing requests (addons, TMDB, probes), the same on macOS and Linux. Built on completion
/// handlers rather than the async conveniences, which Linux's Foundation does not all have.
public final class HTTPClient: @unchecked Sendable {
    public static let shared = HTTPClient()

    public static let userAgent = "Lander/\(LanderVersion.version)"

    let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 8
        configuration.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        session = URLSession(configuration: configuration)
    }

    /// The body and status of a request. Cancelling the calling task cancels the request.
    public func data(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let box = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>) in
                let task = session.dataTask(with: request) { data, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let http = response as? HTTPURLResponse {
                        continuation.resume(returning: (data ?? Data(), http))
                    } else {
                        continuation.resume(throwing: URLError(.badServerResponse))
                    }
                }
                box.set(task)
                task.resume()
            }
        } onCancel: {
            box.cancel()
        }
    }

    /// A GET with a time limit; anything but a 2xx answer is an error.
    public func get(_ url: URL, timeout: TimeInterval, headers: [String: String] = [:]) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await data(request)
        guard (200..<300).contains(response.statusCode) else { throw HTTPStatusError(code: response.statusCode) }
        return data
    }

    /// The first bytes of a file, for reading its track list.
    public func head(of url: URL, bytes: Int, headers: [String: String] = [:], timeout: TimeInterval = 8) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("bytes=0-\(bytes - 1)", forHTTPHeaderField: "Range")
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await data(request)
        guard (200..<300).contains(response.statusCode) else { throw HTTPStatusError(code: response.statusCode) }
        return data.count > bytes ? data.prefix(bytes) : data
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

    private static let high = 8 << 20
    private static let low = 2 << 20

    /// Opens the source with the client's range and the source's own headers, and waits for its
    /// answer's head.
    public static func open(_ url: URL, headers: [String: String], range: String?) async throws -> (Head, ProxyStream) {
        let stream = ProxyStream()
        var request = URLRequest(url: url)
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

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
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
        failure = error
        let waiter = self.waiter
        self.waiter = nil
        let headWaiter = self.headWaiter
        self.headWaiter = nil
        lock.unlock()
        if let error {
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
