// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import CryptoKit
import Foundation

/// Update downloads over URLSession: the feed's rules on every request and
/// redirect, a hard size cap while streaming, SHA-256 on the way to disk.
///
/// What a request carries: GET, `Accept`, a fixed `User-Agent`
/// (`<App>-update-check`), `Accept-Language: en` (the same for everyone)
/// and `Accept-Encoding: identity`. No cookies, no credentials, no cache,
/// no body, nothing about the user or the Mac.
public struct URLSessionUpdateTransport: UpdateTransport {
    public static var userAgent: String { "\(Brand.appName)-update-check" }
    /// Seconds without data before a request gives up.
    public let requestTimeout: TimeInterval
    /// Seconds a whole download may take.
    public let resourceTimeout: TimeInterval

    public init(requestTimeout: TimeInterval = 15, resourceTimeout: TimeInterval = 1800) {
        self.requestTimeout = requestTimeout
        self.resourceTimeout = resourceTimeout
    }

    public func fetch(_ url: URL, limit: Int, feed: UpdateFeed) async throws -> Data {
        let sink = MemorySink()
        _ = try await transfer(url, limit: Int64(limit), feed: feed, accept: "application/json", sink: sink, progress: nil)
        return sink.data
    }

    public func download(
        _ url: URL, to file: URL, limit: Int64, feed: UpdateFeed, progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> DownloadedFile {
        guard feed.permits(url) else { throw UpdateFailure.insecureAddress }
        let sink = try FileSink(file)
        do {
            let bytes = try await transfer(
                url, limit: limit, feed: feed, accept: "application/octet-stream", sink: sink, progress: progress)
            try sink.finish()
            return DownloadedFile(bytes: bytes, sha256: sink.hex)
        } catch {
            sink.abandon()
            throw error
        }
    }

    func transfer(
        _ url: URL, limit: Int64, feed: UpdateFeed, accept: String, sink: any TransferSink,
        progress: (@Sendable (Int64) -> Void)?
    ) async throws -> Int64 {
        guard feed.permits(url) else { throw UpdateFailure.insecureAddress }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        config.waitsForConnectivity = false
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let delegate = TransferDelegate(feed: feed, limit: limit, sink: sink, progress: progress)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Int64, any Error>) in
                queue.addOperation {
                    delegate.continuation = c
                    task.resume()
                }
            }
        } onCancel: {
            task.cancel()
        }
    }

    static func failure(status: Int) -> UpdateFailure {
        switch status {
        case 404, 410: .notFound
        case 403, 429: .rateLimited
        default: .server
        }
    }

    static func failure(_ error: any Error) -> any Error {
        guard let url = error as? URLError else { return UpdateFailure.network }
        switch url.code {
        case .cancelled: return CancellationError()
        case .appTransportSecurityRequiresSecureConnection: return UpdateFailure.insecureAddress
        default: return UpdateFailure.network
        }
    }
}

/// Where received bytes go. Used on the transfer's serial delegate queue only.
protocol TransferSink: AnyObject, Sendable {
    func write(_ data: Data) throws
}

/// Collects a small answer in memory.
final class MemorySink: TransferSink, @unchecked Sendable {
    // Written on the delegate queue; read after the transfer finished.
    private(set) var data = Data()
    func write(_ data: Data) throws { self.data.append(data) }
}

/// Streams to a new file (0600, never an existing file or a link) and
/// hashes what it writes.
final class FileSink: TransferSink, @unchecked Sendable {
    // Written on the delegate queue; finished after the transfer ended.
    let url: URL
    private let handle: FileHandle
    private var hasher = SHA256()
    private(set) var hex = ""

    init(_ url: URL) throws {
        let fd = open(url.path(percentEncoded: false), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw UpdateFailure.installFailed }
        self.url = url
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func write(_ data: Data) throws {
        hasher.update(data: data)
        try handle.write(contentsOf: data)
    }

    func finish() throws {
        do { try handle.close() } catch { throw UpdateFailure.installFailed }
        hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func abandon() {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }
}

/// One request's delegate. Every method runs on the session's serial
/// delegate queue, which is the only place its state is touched.
final class TransferDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let feed: UpdateFeed
    let limit: Int64
    let sink: any TransferSink
    let progress: (@Sendable (Int64) -> Void)?
    var continuation: CheckedContinuation<Int64, any Error>?
    private var received: Int64 = 0
    private var failure: (any Error)?

    init(feed: UpdateFeed, limit: Int64, sink: any TransferSink, progress: (@Sendable (Int64) -> Void)?) {
        self.feed = feed
        self.limit = limit
        self.sink = sink
        self.progress = progress
    }

    private func fail(_ error: any Error, _ task: URLSessionTask) {
        if failure == nil { failure = error }
        task.cancel()
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let next = request.url, feed.permits(next) else {
            completionHandler(nil)
            fail(UpdateFailure.insecureAddress, task)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard failure == nil, let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            fail(UpdateFailure.server, dataTask)
            return
        }
        if let url = http.url, !feed.permits(url) {
            completionHandler(.cancel)
            fail(UpdateFailure.insecureAddress, dataTask)
        } else if http.statusCode != 200 {
            completionHandler(.cancel)
            fail(URLSessionUpdateTransport.failure(status: http.statusCode), dataTask)
        } else if http.expectedContentLength > limit {
            completionHandler(.cancel)
            fail(UpdateFailure.tooLarge, dataTask)
        } else {
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        received += Int64(data.count)
        guard received <= limit else {
            fail(UpdateFailure.tooLarge, dataTask)
            return
        }
        do {
            try sink.write(data)
        } catch {
            fail(UpdateFailure.installFailed, dataTask)
            return
        }
        progress?(received)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let continuation else { return }
        self.continuation = nil
        if let failure {
            continuation.resume(throwing: failure)
        } else if let error {
            continuation.resume(throwing: URLSessionUpdateTransport.failure(error))
        } else {
            continuation.resume(returning: received)
        }
    }
}
