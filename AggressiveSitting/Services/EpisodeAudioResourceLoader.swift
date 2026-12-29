// EpisodeAudioResourceLoader.swift
// Aggressive Sitting
//
// AVFoundation's URL-header option is undocumented, so episode audio uses
// AVAssetResourceLoader with an app-specific URL scheme instead. URLSession
// performs the HTTPS requests and streams the requested byte ranges back to
// AVFoundation, including when the player seeks.

import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Loads HTTPS episode audio for an `AVPlayerItem` without relying on
/// undocumented AVFoundation options.
final class EpisodeAudioResourceLoader: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, URLSessionTaskDelegate {
    static let customScheme = "aggressivesitting-audio"

    /// AVFoundation invokes resource-loader methods on this queue. URLSession
    /// callbacks synchronize through it as well, so each loading request has
    /// one serialized owner instead of needing locks around AVFoundation.
    let resourceLoaderQueue = DispatchQueue(label: "me.mcgroarty.aggressive-sitting.audio-resource-loader")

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
    private var loadingContexts: [Int: LoadingContext] = [:]
    private var isInvalidated = false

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
            let contexts = Array(self.loadingContexts.values)
            self.loadingContexts.removeAll()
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
        let requestedOffset = dataRequest.map { max($0.requestedOffset, $0.currentOffset) } ?? 0
        let context = LoadingContext(
            loadingRequest: loadingRequest,
            feedURL: feedURL,
            credentials: credentials,
            requestedOffset: requestedOffset,
            requestsAllDataToEnd: dataRequest?.requestsAllDataToEndOfResource ?? false
        )
        var request = URLRequest(url: originalURL)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("AggressiveSitting/1.0", forHTTPHeaderField: "User-Agent")
        addRangeHeader(to: &request, dataRequest: dataRequest, offset: requestedOffset)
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
        loadingContexts[task.taskIdentifier] = context
        task.resume()
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        guard let entry = loadingContexts.first(where: { $0.value.loadingRequest === loadingRequest }) else {
            return
        }
        loadingContexts.removeValue(forKey: entry.key)?.task?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        resourceLoaderQueue.sync {
            guard
                let context = loadingContexts[task.taskIdentifier],
                let destination = newRequest.url,
                CredentialPolicy.isHTTPSURL(destination)
            else {
                if let context = loadingContexts[task.taskIdentifier] {
                    fail(context, with: loaderError(code: -1003, description: "An audio redirect was not allowed."))
                }
                completionHandler(nil)
                return
            }

            // URLSession may copy Authorization from the previous request.
            // Remove it first, then decide afresh for the redirect target.
            var redirectedRequest = newRequest
            redirectedRequest.httpShouldHandleCookies = false
            guard CredentialPolicy.applyAuthorization(
                to: &redirectedRequest,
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
            guard
                let context = loadingContexts[dataTask.taskIdentifier],
                let response = response as? HTTPURLResponse,
                (200...299).contains(response.statusCode)
            else {
                if let context = loadingContexts[dataTask.taskIdentifier] {
                    fail(context, with: loaderError(code: -1011, description: "The audio server returned an error."))
                }
                completionHandler(.cancel)
                return
            }

            if response.statusCode == 206 {
                guard
                    let contentRange = response.value(forHTTPHeaderField: "Content-Range"),
                    contentRangeStart(contentRange) == context.requestedOffset
                else {
                    fail(context, with: loaderError(code: -1011, description: "The audio range response was invalid."))
                    completionHandler(.cancel)
                    return
                }
            } else if context.requestedOffset > 0 {
                // Some servers ignore Range and return the whole resource.
                // Discard its prefix as it streams rather than buffering the
                // entire file in memory before honoring a seek.
                context.bytesToSkip = context.requestedOffset
            }

            let rangeTotal = response.value(forHTTPHeaderField: "Content-Range").flatMap(contentRangeTotal)
            let length: Int64?
            if response.statusCode == 206 {
                // `expectedContentLength` is only the current range's length,
                // not the complete resource length.
                length = rangeTotal
            } else {
                length = response.expectedContentLength >= 0 ? response.expectedContentLength : nil
            }
            context.contentLength = length
            if let information = context.loadingRequest.contentInformationRequest {
                if let mimeType = response.mimeType {
                    information.contentType = UTType(mimeType: mimeType)?.identifier ?? mimeType
                }
                if let length {
                    information.contentLength = length
                }
                information.isByteRangeAccessSupported =
                    response.statusCode == 206 ||
                    response.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() == "bytes"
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
            } else if let dataRequest = context.loadingRequest.dataRequest,
                      !context.requestsAllDataToEnd {
                let targetOffset = dataRequest.requestedOffset + Int64(dataRequest.requestedLength)
                if dataRequest.currentOffset < targetOffset,
                   context.contentLength.map({ dataRequest.currentOffset < $0 }) ?? true {
                    fail(context, with: loaderError(code: -1009, description: "The audio stream ended unexpectedly."))
                    return
                }
                finish(context)
            } else {
                finish(context)
            }
        }
    }

    private func addRangeHeader(
        to request: inout URLRequest,
        dataRequest: AVAssetResourceLoadingDataRequest?,
        offset: Int64
    ) {
        guard let dataRequest else {
            request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
            return
        }
        let allData = dataRequest.requestsAllDataToEndOfResource
        let length = Int64(dataRequest.requestedLength)
        if allData || length <= 0 {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        } else {
            let end = offset.addingReportingOverflow(length - 1)
            guard !end.overflow else { return }
            request.setValue("bytes=\(offset)-\(end.partialValue)", forHTTPHeaderField: "Range")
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

    private func contentRangeStart(_ value: String) -> Int64? {
        guard
            let range = value.split(separator: " ").last,
            let bounds = range.split(separator: "/").first,
            let start = bounds.split(separator: "-").first
        else {
            return nil
        }
        return Int64(start)
    }

    private func contentRangeTotal(_ value: String) -> Int64? {
        guard let total = value.split(separator: "/").last else { return nil }
        return Int64(total)
    }

    private func finish(_ context: LoadingContext) {
        guard let entry = loadingContexts.first(where: { $0.value === context }) else { return }
        loadingContexts.removeValue(forKey: entry.key)
        context.loadingRequest.finishLoading()
        context.task?.cancel()
    }

    private func fail(_ context: LoadingContext, with error: Error) {
        guard let entry = loadingContexts.first(where: { $0.value === context }) else { return }
        loadingContexts.removeValue(forKey: entry.key)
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
