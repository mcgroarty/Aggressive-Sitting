// EpisodeAudioResourceLoader.swift
// Aggressive Sitting
//
// AVFoundation's URL-header option is undocumented, so episode audio uses
// AVAssetResourceLoader with an app-specific URL scheme instead. URLSession
// performs the HTTPS requests and streams the requested byte ranges back to
// AVFoundation, including when the player seeks.

import AVFoundation
import Foundation
import os
import UniformTypeIdentifiers

/// Pure request/response policy used by the delegate and unit tests.
///
/// Keeping HTTP parsing here is similar to separating a C++ protocol parser
/// from its socket callbacks: the delegate owns streaming, while these
/// functions decide what a request or response means.
enum EpisodeAudioResourceLoaderPolicy {
    struct ParsedContentRange: Equatable {
        let start: Int64
        let end: Int64
        let total: Int64?
    }

    struct RequestRange: Equatable {
        let offset: Int64
        let header: String
    }

    struct ResponseInformation: Equatable {
        let bytesToSkip: Int64
        let contentLength: Int64?
        let contentType: String?
        let supportsByteRanges: Bool
    }

    enum ResponseEvaluation: Equatable {
        case failure
        case success(ResponseInformation)
    }

    /// Builds the Range header without relying on AVFoundation objects,
    /// making bounded, open-ended, and probe requests straightforward to test.
    static func rangeHeader(offset: Int64, length: Int64?, requestsAllDataToEnd: Bool) -> String {
        let safeOffset = max(offset, 0)
        guard let length else {
            return "bytes=0-1"
        }
        guard !requestsAllDataToEnd, length > 0 else {
            return "bytes=\(safeOffset)-"
        }

        let (end, overflow) = safeOffset.addingReportingOverflow(length - 1)
        // An open-ended range is safer than accidentally omitting Range if a
        // pathological length overflows Int64.
        return overflow ? "bytes=\(safeOffset)-" : "bytes=\(safeOffset)-\(end)"
    }

    /// Matches AVFoundation's current-offset semantics and asks only for the
    /// bytes still outstanding in a bounded request after a partial response.
    static func requestRange(
        requestedOffset: Int64,
        currentOffset: Int64,
        requestedLength: Int64?,
        requestsAllDataToEnd: Bool
    ) -> RequestRange {
        let normalizedRequestedOffset = max(requestedOffset, 0)
        let offset = max(normalizedRequestedOffset, currentOffset)
        let length: Int64?
        if let requestedLength, requestedLength > 0, !requestsAllDataToEnd {
            let alreadyReceived = max(offset - normalizedRequestedOffset, 0)
            length = max(requestedLength - alreadyReceived, 0)
        } else {
            length = requestedLength
        }
        return RequestRange(
            offset: offset,
            header: rangeHeader(
                offset: offset,
                length: length,
                requestsAllDataToEnd: requestsAllDataToEnd
            )
        )
    }

    /// Parses RFC-style `bytes start-end/total` values, including an unknown
    /// total (`*`), and rejects malformed or internally inconsistent bounds.
    static func parseContentRange(_ value: String) -> ParsedContentRange? {
        let pieces = value.trimmingCharacters(in: .whitespacesAndNewlines).split(
            separator: " ",
            omittingEmptySubsequences: true
        )
        guard pieces.count == 2, pieces[0].lowercased() == "bytes" else { return nil }

        let boundsAndTotal = pieces[1].split(separator: "/", omittingEmptySubsequences: false)
        guard boundsAndTotal.count == 2 else { return nil }
        let bounds = boundsAndTotal[0].split(separator: "-", omittingEmptySubsequences: false)
        guard
            bounds.count == 2,
            let start = Int64(bounds[0]),
            let end = Int64(bounds[1]),
            start >= 0,
            end >= start
        else {
            return nil
        }

        let total: Int64?
        if boundsAndTotal[1] == "*" {
            total = nil
        } else if let parsedTotal = Int64(boundsAndTotal[1]), parsedTotal > end {
            total = parsedTotal
        } else {
            return nil
        }
        return ParsedContentRange(start: start, end: end, total: total)
    }

    /// Converts an HTTP response into the metadata AVFoundation needs.
    /// A 206 response must describe the requested start; a 200 response to a
    /// seek is accepted by streaming and discarding its prefix.
    static func evaluate(
        response: HTTPURLResponse,
        requestedOffset: Int64,
        requiresContentInformation: Bool = false,
        fallbackURL: URL? = nil,
        knownContentLength: Int64? = nil
    ) -> ResponseEvaluation {
        // Only 200 (full body, prefix skipped below) and 206 (the requested
        // slice) have offset handling. Other 2xx codes, such as 203, are
        // rejected rather than delivering misplaced bytes.
        guard response.statusCode == 200 || response.statusCode == 206 else {
            return .failure
        }

        let contentRange = response.value(forHTTPHeaderField: "Content-Range")
            .flatMap(parseContentRange)
        if response.statusCode == 206 {
            guard let contentRange, contentRange.start == requestedOffset else {
                return .failure
            }
        }

        let responseLength: Int64?
        if response.statusCode == 206 {
            // For 206, Content-Length describes only this response's slice.
            responseLength = contentRange?.total
        } else {
            responseLength = response.expectedContentLength >= 0 ? response.expectedContentLength : nil
        }
        let contentLength = resolvedContentLength(responseLength: responseLength, known: knownContentLength)
        // AVFoundation's contentLength is not optional: do not finish a
        // metadata request with its default zero when the total is unknown.
        guard !requiresContentInformation || contentLength != nil else {
            return .failure
        }
        let acceptsRanges = response.value(forHTTPHeaderField: "Accept-Ranges")?
            .split(separator: ",")
            .contains(where: { $0.trimmingCharacters(in: .whitespaces).lowercased() == "bytes" }) ?? false

        // AVFoundation asks about the loader's capabilities, not just the
        // server's: a known-length 200 can serve seeks by skipping its prefix.
        return .success(
            ResponseInformation(
                bytesToSkip: response.statusCode == 200 ? max(requestedOffset, 0) : 0,
                contentLength: contentLength,
                // A redirect can land on an extensionless CDN URL with a generic
                // MIME type; the original request URL still names the format.
                contentType: contentType(mimeType: response.mimeType, url: response.url)
                    ?? contentType(mimeType: nil, url: fallbackURL),
                supportsByteRanges: response.statusCode == 206 || acceptsRanges
                    || (response.statusCode == 200 && contentLength != nil)
            )
        )
    }

    /// AVFoundation requires a Uniform Type Identifier, not an arbitrary MIME
    /// string. If MIME mapping is generic or dynamic, try the resource extension;
    /// leaving it nil is safer than passing invalid type metadata.
    static func contentType(mimeType: String?, url: URL?) -> String? {
        if let mimeType, let type = UTType(mimeType: mimeType),
           !type.isDynamic, type.conforms(to: .audiovisualContent) {
            return type.identifier
        }
        if let fileExtension = url?.pathExtension,
           let type = UTType(filenameExtension: fileExtension),
           !type.isDynamic, type.conforms(to: .audiovisualContent) {
            return type.identifier
        }
        return nil
    }

    /// Called at network EOF, not after each chunk. An open-ended request
    /// must reach the known resource end, even if a 206 slice ended cleanly.
    /// Bounded requests may end early only at the resource's actual end.
    static func isCompleteAtEndOfStream(
        requestedOffset: Int64,
        requestedLength: Int64,
        currentOffset: Int64,
        requestsAllDataToEnd: Bool,
        contentLength: Int64?
    ) -> Bool {
        if requestsAllDataToEnd {
            return contentLength.map { currentOffset >= $0 } ?? true
        }
        return currentOffset - requestedOffset >= requestedLength
            || (contentLength.map { currentOffset >= $0 } ?? false)
    }

    /// Prefers this response's total but falls back to a total learned from an
    /// earlier request (such as the metadata probe) when a later 206 says `/*`.
    static func resolvedContentLength(responseLength: Int64?, known: Int64?) -> Int64? {
        responseLength ?? known
    }

    /// Re-evaluates authorization for every redirect destination. The
    /// CredentialPolicy also removes any copied Authorization header first.
    static func redirectedRequest(
        _ request: URLRequest,
        feedURL: URL,
        credentials: FeedCredentials?
    ) -> URLRequest? {
        guard let destination = request.url, CredentialPolicy.isHTTPSURL(destination) else {
            return nil
        }
        var request = request
        request.httpShouldHandleCookies = false
        guard CredentialPolicy.applyAuthorization(
            to: &request,
            feedURL: feedURL,
            credentials: credentials
        ) else {
            return nil
        }
        return request
    }
}

/// A small task-ID map, kept internal so cancellation/removal bookkeeping can
/// be tested without constructing AVFoundation loading-request objects.
struct EpisodeAudioRequestRegistry<Value> {
    private var values: [Int: Value] = [:]

    var count: Int { values.count }

    subscript(taskIdentifier: Int) -> Value? {
        values[taskIdentifier]
    }

    mutating func insert(_ value: Value, for taskIdentifier: Int) {
        values[taskIdentifier] = value
    }

    @discardableResult
    mutating func removeValue(for taskIdentifier: Int) -> Value? {
        values.removeValue(forKey: taskIdentifier)
    }

    @discardableResult
    mutating func removeFirst(where predicate: (Value) -> Bool) -> Value? {
        guard let entry = values.first(where: { predicate($0.value) }) else { return nil }
        return values.removeValue(forKey: entry.key)
    }

    mutating func removeAll() -> [Value] {
        let removed = Array(values.values)
        values.removeAll()
        return removed
    }
}

/// Loads HTTPS episode audio for an `AVPlayerItem` without relying on
/// undocumented AVFoundation options.
final class EpisodeAudioResourceLoader: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, URLSessionTaskDelegate {
    static let customScheme = "aggressivesitting-audio"

    /// `os.Logger` is Apple's unified logging API (roughly a structured,
    /// level-filtered printf). Errors appear in Xcode's console and Console.app.
    private static let logger = Logger(
        subsystem: "me.mcgroarty.aggressive-sitting",
        category: "EpisodeAudioResourceLoader"
    )

    /// AVFoundation invokes resource-loader methods on this queue. URLSession
    /// callbacks synchronize through it as well, so each loading request has
    /// one serialized owner instead of needing locks around AVFoundation.
    private let resourceLoaderQueue = DispatchQueue(label: "me.mcgroarty.aggressive-sitting.audio-resource-loader")

    private final class LoadingContext {
        let loadingRequest: AVAssetResourceLoadingRequest
        let feedURL: URL
        let credentials: FeedCredentials?
        let requestedOffset: Int64
        let requestsAllDataToEnd: Bool
        var bytesToSkip: Int64 = 0
        var contentLength: Int64?
        var task: URLSessionDataTask?

        init(
            loadingRequest: AVAssetResourceLoadingRequest,
            feedURL: URL,
            credentials: FeedCredentials?,
            requestedOffset: Int64,
            requestsAllDataToEnd: Bool
        ) {
            self.loadingRequest = loadingRequest
            self.feedURL = feedURL
            self.credentials = credentials
            self.requestedOffset = requestedOffset
            self.requestsAllDataToEnd = requestsAllDataToEnd
        }
    }

    private let feedURL: URL
    private let credentials: FeedCredentials?
    private let sessionQueue = OperationQueue()
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: self, delegateQueue: sessionQueue)
    }()
    private var loadingContexts = EpisodeAudioRequestRegistry<LoadingContext>()
    private var isInvalidated = false
    /// Whole-resource length learned by any request; AVFoundation's metadata
    /// probe and later data requests are separate loading contexts.
    private var knownContentLength: Int64?

    init(feedURL: URL, credentials: FeedCredentials?) {
        self.feedURL = feedURL
        self.credentials = credentials
        sessionQueue.maxConcurrentOperationCount = 1
        sessionQueue.name = "me.mcgroarty.aggressive-sitting.audio-url-session"
        super.init()
    }

    func install(on asset: AVURLAsset) {
        // Initialize the lazy URLSession only after `super.init()`; it then
        // safely retains this object as the delegate for its full lifetime.
        _ = session
        asset.resourceLoader.setDelegate(self, queue: resourceLoaderQueue)
    }

    /// Ends active requests when the player replaces or clears this asset.
    func invalidate() {
        resourceLoaderQueue.async {
            guard !self.isInvalidated else { return }
            self.isInvalidated = true
            let contexts = self.loadingContexts.removeAll()
            let error = self.loaderError(code: -999, description: "Audio loading was cancelled.")
            for context in contexts {
                context.task?.cancel()
                context.loadingRequest.finishLoading(with: error)
            }
            self.session.invalidateAndCancel()
        }
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard
            !isInvalidated,
            let originalURL = originalHTTPSURL(from: loadingRequest.request.url),
            CredentialPolicy.isAllowedFeedURL(feedURL),
            CredentialPolicy.isHTTPSURL(originalURL)
        else {
            loadingRequest.finishLoading(with: loaderError(code: -1003, description: "The audio URL is not allowed."))
            return true
        }

        let dataRequest = loadingRequest.dataRequest
        let range = EpisodeAudioResourceLoaderPolicy.requestRange(
            requestedOffset: dataRequest?.requestedOffset ?? 0,
            currentOffset: dataRequest?.currentOffset ?? 0,
            requestedLength: dataRequest.map { Int64($0.requestedLength) },
            requestsAllDataToEnd: dataRequest?.requestsAllDataToEndOfResource ?? false
        )
        let context = LoadingContext(
            loadingRequest: loadingRequest,
            feedURL: feedURL,
            credentials: credentials,
            requestedOffset: range.offset,
            requestsAllDataToEnd: dataRequest?.requestsAllDataToEndOfResource ?? false
        )
        var request = URLRequest(url: originalURL)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("AggressiveSitting/1.0", forHTTPHeaderField: "User-Agent")
        // URLSession may transparently decompress. Range offsets and lengths
        // must describe the bytes handed to AVFoundation, so ask for none.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(range.header, forHTTPHeaderField: "Range")
        guard CredentialPolicy.applyAuthorization(
            to: &request,
            feedURL: feedURL,
            credentials: credentials
        ) else {
            loadingRequest.finishLoading(with: loaderError(code: -1003, description: "The audio URL is not allowed."))
            return true
        }

        let task = session.dataTask(with: request)
        context.task = task
        loadingContexts.insert(context, for: task.taskIdentifier)
        task.resume()
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        guard let context = loadingContexts.removeFirst(where: { $0.loadingRequest === loadingRequest }) else {
            return
        }
        context.task?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        resourceLoaderQueue.sync {
            guard let context = loadingContexts[task.taskIdentifier] else {
                completionHandler(nil)
                return
            }
            guard let redirectedRequest = EpisodeAudioResourceLoaderPolicy.redirectedRequest(
                newRequest,
                feedURL: context.feedURL,
                credentials: context.credentials
            ) else {
                fail(context, with: loaderError(code: -1003, description: "An audio redirect was not allowed."))
                completionHandler(nil)
                return
            }
            completionHandler(redirectedRequest)
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        resourceLoaderQueue.sync {
            guard let context = loadingContexts[dataTask.taskIdentifier] else {
                completionHandler(.cancel)
                return
            }
            guard let response = response as? HTTPURLResponse else {
                fail(context, with: loaderError(code: -1011, description: "The audio server returned an error."))
                completionHandler(.cancel)
                return
            }
            let evaluation = EpisodeAudioResourceLoaderPolicy.evaluate(
                response: response,
                requestedOffset: context.requestedOffset,
                requiresContentInformation: context.loadingRequest.contentInformationRequest != nil,
                fallbackURL: context.loadingRequest.request.url,
                knownContentLength: knownContentLength
            )
            guard case let .success(responseInfo) = evaluation else {
                fail(context, with: loaderError(code: -1011, description: "The audio server returned an error."))
                completionHandler(.cancel)
                return
            }
            context.bytesToSkip = responseInfo.bytesToSkip
            if responseInfo.bytesToSkip > 0 {
                // The server ignored Range, so this read re-downloads and
                // discards the prefix. Log it (visible in Console / Xcode)
                // to show whether a shared-stream design is ever needed.
                // Only the offset is logged: URLs may identify a private feed.
                Self.logger.error("Server ignored Range; discarding \(responseInfo.bytesToSkip) prefix bytes.")
            }
            context.contentLength = responseInfo.contentLength
            if let length = responseInfo.contentLength { knownContentLength = length }
            if let contentInformation = context.loadingRequest.contentInformationRequest {
                if let contentType = responseInfo.contentType {
                    contentInformation.contentType = contentType
                }
                if let contentLength = responseInfo.contentLength {
                    contentInformation.contentLength = contentLength
                }
                contentInformation.isByteRangeAccessSupported = responseInfo.supportsByteRanges
            }

            if context.loadingRequest.dataRequest == nil {
                finish(context)
                completionHandler(.cancel)
            } else {
                completionHandler(.allow)
            }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        resourceLoaderQueue.sync {
            guard
                let context = loadingContexts[dataTask.taskIdentifier],
                let dataRequest = context.loadingRequest.dataRequest
            else {
                return
            }

            var chunk = data
            if context.bytesToSkip > 0 {
                let count = min(context.bytesToSkip, Int64(chunk.count))
                chunk = Data(chunk.dropFirst(Int(count)))
                context.bytesToSkip -= count
            }
            guard !chunk.isEmpty else { return }

            if !context.requestsAllDataToEnd {
                let targetOffset = dataRequest.requestedOffset + Int64(dataRequest.requestedLength)
                let remaining = targetOffset - dataRequest.currentOffset
                guard remaining > 0 else {
                    finish(context)
                    return
                }
                if Int64(chunk.count) > remaining {
                    chunk = Data(chunk.prefix(Int(remaining)))
                }
            }

            dataRequest.respond(with: chunk)
            if !context.requestsAllDataToEnd {
                let targetOffset = dataRequest.requestedOffset + Int64(dataRequest.requestedLength)
                if dataRequest.currentOffset >= targetOffset {
                    finish(context)
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        resourceLoaderQueue.sync {
            guard let context = loadingContexts[task.taskIdentifier] else { return }
            if let error {
                fail(context, with: error)
            } else if let dataRequest = context.loadingRequest.dataRequest {
                if !EpisodeAudioResourceLoaderPolicy.isCompleteAtEndOfStream(
                    requestedOffset: dataRequest.requestedOffset,
                    requestedLength: Int64(dataRequest.requestedLength),
                    currentOffset: dataRequest.currentOffset,
                    requestsAllDataToEnd: context.requestsAllDataToEnd,
                    contentLength: context.contentLength
                ) {
                    fail(context, with: loaderError(code: -1009, description: "The audio stream ended unexpectedly."))
                    return
                }
                finish(context)
            } else {
                finish(context)
            }
        }
    }

    private func originalHTTPSURL(from customURL: URL?) -> URL? {
        guard
            let customURL,
            customURL.scheme == Self.customScheme,
            var components = URLComponents(url: customURL, resolvingAgainstBaseURL: false)
        else {
            return nil
        }
        components.scheme = "https"
        return components.url
    }

    private func finish(_ context: LoadingContext) {
        guard loadingContexts.removeFirst(where: { $0 === context }) != nil else { return }
        context.loadingRequest.finishLoading()
        context.task?.cancel()
    }

    private func fail(_ context: LoadingContext, with error: Error) {
        guard loadingContexts.removeFirst(where: { $0 === context }) != nil else { return }
        context.loadingRequest.finishLoading(with: error)
        context.task?.cancel()
    }

    private func loaderError(code: Int, description: String) -> NSError {
        NSError(
            domain: "AggressiveSitting.EpisodeAudioResourceLoader",
            code: code,
            userInfo: [NSLocalizedDescriptionKey: description]
        )
    }
}
