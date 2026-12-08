import Foundation
import Profiles
import os

/// Updates one subscription: downloads it, checks that the composer can use it, and only
/// then replaces its stored text.
public struct SubscriptionUpdater: SubscriptionUpdating, Sendable {
    /// Far above a large real subscription, which runs to a few megabytes.
    public static let sizeLimit = 20 * 1_024 * 1_024

    private let store: ProfileStore
    private let userAgent: String
    private let now: @Sendable () -> Date
    private let configuration: @Sendable () -> URLSessionConfiguration

    /// `userAgent` decides what servers send: `clash.meta/<core version>` asks for a mihomo
    /// configuration. `configuration` is the base for every download's session.
    public init(
        store: ProfileStore, userAgent: String, now: @escaping @Sendable () -> Date = { Date() },
        configuration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }
    ) {
        self.store = store
        self.userAgent = userAgent
        self.now = now
        self.configuration = configuration
    }

    /// Returns the record after this attempt. A failed download or a text the composer
    /// rejects is recorded in the record and leaves the stored text as it was; only a failure
    /// to store throws. Cancelled, it returns the record unchanged.
    @concurrent
    public func update(_ subscription: Subscription) async throws(ProfileStoreError) -> Subscription {
        var updated = subscription
        let download: Download
        do throws(SubscriptionError) {
            download = try await fetch(subscription.url)
            _ = try Self.validate(download.text, id: subscription.id)
        } catch {
            if Task.isCancelled { return subscription }
            updated.lastFailure = SubscriptionFailure(date: now(), reason: error)
            updated.consecutiveFailures += 1
            return updated
        }
        if Task.isCancelled { return subscription }
        try store.saveSubscriptionText(download.text, id: subscription.id)
        if updated.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let serverName = download.headers.serverName
        {
            updated.name = serverName
        }
        updated.lastUpdated = now()
        updated.usage = download.headers.usage
        updated.serverUpdateInterval = download.headers.updateInterval
        updated.lastFailure = nil
        updated.consecutiveFailures = 0
        return updated
    }

    private static func validate(_ text: Data, id: String) throws(SubscriptionError) -> RuntimeConfig {
        do {
            return try ProfileComposer.compose(
                subscription: text, profileID: id,
                settings: ComposerSettings(mixedPort: 7890, controllerPort: 9090, mode: .rule))
        } catch {
            throw .invalidProfile(error)
        }
    }

    private func fetch(_ url: URL) async throws(SubscriptionError) -> Download {
        guard url.scheme?.lowercased() == "https", url.host()?.isEmpty == false else { throw .notHTTPS }
        let configuration = configuration()
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        let delegate = DownloadDelegate(limit: Self.sizeLimit)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        // The session holds its delegate until it is invalidated.
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let task = session.dataTask(with: request)
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                delegate.start(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        return try result.get()
    }
}

struct Download: Sendable {
    let text: Data
    let headers: SubscriptionHeaders
}

/// Follows redirects to HTTPS only, and counts the body as it arrives so an oversized one
/// stops at the limit, or before its first byte when `Content-Length` already says so.
private final class DownloadDelegate: NSObject, URLSessionDataDelegate, Sendable {
    private struct State {
        var text = Data()
        var headers = SubscriptionHeaders([:])
        var failure: SubscriptionError?
        var continuation: CheckedContinuation<Result<Download, SubscriptionError>, Never>?
    }

    private let limit: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(limit: Int) {
        self.limit = limit
    }

    func start(_ continuation: CheckedContinuation<Result<Download, SubscriptionError>, Never>) {
        state.withLock { $0.continuation = continuation }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard request.url?.scheme?.lowercased() == "https" else {
            fail(.redirectedToNonHTTPS, task)
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let response = response as? HTTPURLResponse else {
            fail(.unreachable(code: URLError.badServerResponse.rawValue, problem: "not an HTTP response"), dataTask)
            return completionHandler(.cancel)
        }
        let failure: SubscriptionError? =
            if !(200..<300).contains(response.statusCode) {
                .httpStatus(response.statusCode)
            } else if response.expectedContentLength > limit {
                .tooLarge(limit: limit)
            } else {
                nil
            }
        if let failure {
            fail(failure, dataTask)
            return completionHandler(.cancel)
        }
        var headers: [String: String] = [:]
        for case (let name as String, let value as String) in response.allHeaderFields {
            headers[name] = value
        }
        let parsed = SubscriptionHeaders(headers)
        state.withLock { $0.headers = parsed }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let tooLarge = state.withLock { state in
            guard state.failure == nil else { return false }
            guard state.text.count + data.count <= limit else { return true }
            state.text.append(data)
            return false
        }
        if tooLarge { fail(.tooLarge(limit: limit), dataTask) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, result) = state.withLock { state in
            let result: Result<Download, SubscriptionError> =
                if let failure = state.failure {
                    .failure(failure)
                } else if let error {
                    .failure(Self.reason(error))
                } else {
                    .success(Download(text: state.text, headers: state.headers))
                }
            defer { state.continuation = nil }
            return (state.continuation, result)
        }
        continuation?.resume(returning: result)
    }

    /// Keeps the first failure; the cancelled task's own error says less.
    private func fail(_ failure: SubscriptionError, _ task: URLSessionTask) {
        state.withLock { state in
            if state.failure == nil { state.failure = failure }
        }
        task.cancel()
    }

    private static func reason(_ error: any Error) -> SubscriptionError {
        let error = error as NSError
        if error.domain == NSURLErrorDomain, error.code == URLError.timedOut.rawValue { return .timedOut }
        return .unreachable(code: error.code, problem: error.localizedDescription)
    }
}
