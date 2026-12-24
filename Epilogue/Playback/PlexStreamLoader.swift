import AVFoundation
import UniformTypeIdentifiers
import ObjectiveC
import os

/// Feeds AVPlayer with a Plex file through URLSession, the same connection the rest of the app uses.
/// (AVPlayer's own networking can fail to reach a server that the app itself reaches fine.)
final class PlexStreamLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let scheme = "epilogue-stream"
    private static var associationKey = 0

    let realURL: URL
    private let contentType: String
    let queue = DispatchQueue(label: "epilogue.stream-loader")

    private struct Pending {
        let loading: AVAssetResourceLoadingRequest
        let infoOnly: Bool
        /// First byte asked for.
        let start: Int64
        /// How many times in a row this request was picked up again after the connection dropped.
        var attempt: Int
    }

    /// True once the server has answered. Before that a failure is reported at once, so the player can look for another address.
    private var hasDelivered = false
    private var pending: [Int: Pending] = [:]
    private var requestTask: [ObjectIdentifier: URLSessionDataTask] = [:]

    // Made on first use. Not a `lazy var`: `deinit` would create it for a file that was never read, which crashes.
    private var openSession: URLSession?
    private var session: URLSession {
        if let openSession { return openSession }
        let operations = OperationQueue()
        operations.maxConcurrentOperationCount = 1
        operations.underlyingQueue = queue
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let made = URLSession(configuration: config, delegate: Proxy(owner: self), delegateQueue: operations)
        openSession = made
        return made
    }

    private init(realURL: URL, contentType: String) {
        self.realURL = realURL
        self.contentType = contentType
    }

    // MARK: Creating assets

    /// An asset for `url`. With the "stream through app connection" setting on, remote files go through `PlexStreamLoader`.
    static let settingKey = "playback.proxyStreaming"
    static var proxyEnabled: Bool { UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true }

    static func makeAsset(url: URL, mime: String?) -> AVURLAsset {
        guard !url.isFileURL else { return AVURLAsset(url: url) }
        // Setting off: AVPlayer talks to the server itself (with Plex's identifying headers).
        guard proxyEnabled else {
            var options: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": PlexHTTP.mediaHeaders]
            if let mime { options[AVURLAssetOverrideMIMETypeKey] = mime }
            return AVURLAsset(url: url, options: options)
        }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return AVURLAsset(url: url)
        }
        components.scheme = scheme
        guard let custom = components.url else { return AVURLAsset(url: url) }
        let asset = AVURLAsset(url: custom)
        let loader = PlexStreamLoader(realURL: url, contentType: contentType(mime: mime, url: url))
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        objc_setAssociatedObject(asset, &associationKey, loader, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return asset
    }

    /// The real server URL behind an asset made by `makeAsset`.
    static func realURL(of asset: AVAsset) -> URL? {
        guard let asset = asset as? AVURLAsset else { return nil }
        if let loader = objc_getAssociatedObject(asset, &associationKey) as? PlexStreamLoader { return loader.realURL }
        return asset.url
    }

    private static func contentType(mime: String?, url: URL) -> String {
        let key = (mime ?? "").lowercased()
        let ext = url.pathExtension.lowercased()
        if key == "audio/mp4" || ["m4b", "m4a", "mp4", "alac"].contains(ext) { return AVFileType.m4a.rawValue }
        if key == "audio/mpeg" || ["mp3", "mpeg"].contains(ext) { return AVFileType.mp3.rawValue }
        if key == "audio/aac" || ext == "aac" { return "public.aac-audio" }
        if key == "audio/flac" || ext == "flac" { return "org.xiph.flac" }
        return UTType(filenameExtension: ext)?.identifier ?? "public.audio"
    }

    // MARK: The server moving to another address

    private static let moves = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    private static func text(_ base: URL) -> String {
        var text = base.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// The same server now answers somewhere else (left home, or came back): streams that are open carry on there.
    static func serverMoved(from old: URL, to new: URL) {
        let from = text(old), to = text(new)
        guard from != to else { return }
        moves.withLock { map in
            for (key, value) in map where value == from { map[key] = to }
            map[from] = to
            map[to] = nil
        }
    }

    private var currentURL: URL {
        let address = realURL.absoluteString
        let found = Self.moves.withLock { map in map.first { address.hasPrefix($0.key + "/") } }
        guard let found else { return realURL }
        return URL(string: found.value + address.dropFirst(found.key.count)) ?? realURL
    }

    // MARK: AVAssetResourceLoaderDelegate

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard loadingRequest.request.url?.scheme == Self.scheme else { return false }
        start(loadingRequest)
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        if let task = requestTask.removeValue(forKey: ObjectIdentifier(loadingRequest)) {
            pending[task.taskIdentifier] = nil
            task.cancel()
        }
    }

    private func start(_ loading: AVAssetResourceLoadingRequest, attempt: Int = 0) {
        var request = URLRequest(url: currentURL, timeoutInterval: attempt == 0 ? 30 : 8)
        for (key, value) in PlexHTTP.mediaHeaders { request.setValue(value, forHTTPHeaderField: key) }
        var infoOnly = true
        var start: Int64 = 0
        if let data = loading.dataRequest, data.requestedLength > 0 {
            infoOnly = false
            // After a dropped connection: carry on where the data stopped.
            start = attempt == 0 ? data.requestedOffset : data.currentOffset
            if data.requestsAllDataToEndOfResource {
                request.setValue("bytes=\(start)-", forHTTPHeaderField: "Range")
            } else {
                request.setValue("bytes=\(start)-\(data.requestedOffset + Int64(data.requestedLength) - 1)", forHTTPHeaderField: "Range")
            }
        } else {
            request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        }
        let task = session.dataTask(with: request)
        pending[task.taskIdentifier] = Pending(loading: loading, infoOnly: infoOnly, start: start, attempt: attempt)
        requestTask[ObjectIdentifier(loading)] = task
        task.resume()
    }

    deinit { openSession?.invalidateAndCancel() }

    /// Holds the loader weakly, so the URLSession doesn't keep it alive forever.
    private final class Proxy: NSObject, URLSessionDataDelegate {
        weak var owner: PlexStreamLoader?
        init(owner: PlexStreamLoader) { self.owner = owner }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let owner else { completionHandler(.cancel); return }
            owner.received(response, for: dataTask, completionHandler)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            owner?.received(data, for: dataTask)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            owner?.completed(task, error: error)
        }
    }

    // MARK: URLSession events (forwarded by Proxy, on `queue`)

    fileprivate func received(_ response: URLResponse, for dataTask: URLSessionDataTask,
                              _ completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let entry = pending[dataTask.taskIdentifier], let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        guard (200..<300).contains(http.statusCode) else {
            finish(dataTask, entry, error: PlexError.http(http.statusCode))
            completionHandler(.cancel)
            return
        }
        // The whole file instead of the part that was asked for: playing it from here would give the wrong audio.
        if !entry.infoOnly, http.statusCode == 200, entry.start > 0 {
            finish(dataTask, entry, error: PlexError.invalidResponse)
            completionHandler(.cancel)
            return
        }
        if let info = entry.loading.contentInformationRequest {
            var total = http.expectedContentLength
            if let range = http.value(forHTTPHeaderField: "Content-Range"), let size = range.split(separator: "/").last,
               let parsed = Int64(size) {
                total = parsed
            }
            info.contentType = contentType
            info.contentLength = max(total, 0)
            info.isByteRangeAccessSupported = http.statusCode == 206
        }
        if entry.infoOnly {
            finish(dataTask, entry, error: nil)
            completionHandler(.cancel)
        } else {
            completionHandler(.allow)
        }
    }

    fileprivate func received(_ data: Data, for dataTask: URLSessionDataTask) {
        hasDelivered = true
        pending[dataTask.taskIdentifier]?.attempt = 0
        pending[dataTask.taskIdentifier]?.loading.dataRequest?.respond(with: data)
    }

    fileprivate func completed(_ task: URLSessionTask, error: Error?) {
        guard let entry = pending[task.taskIdentifier], let dataTask = task as? URLSessionDataTask else { return }
        if let error = error as NSError?, error.code == NSURLErrorCancelled { return }
        if let error = error as NSError?, resume(dataTask, entry, after: error) { return }
        finish(dataTask, entry, error: error)
    }

    private static let dropped: Set<Int> = [
        NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet, NSURLErrorCannotConnectToHost,
        NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorTimedOut, NSURLErrorDataNotAllowed,
    ]

    /// A connection that drops halfway is picked up again where it stopped, while the player lives off what it has buffered.
    private func resume(_ task: URLSessionDataTask, _ entry: Pending, after error: NSError) -> Bool {
        guard hasDelivered, entry.attempt < 4, error.domain == NSURLErrorDomain, Self.dropped.contains(error.code) else { return false }
        if let data = entry.loading.dataRequest, !entry.infoOnly, !data.requestsAllDataToEndOfResource,
           data.currentOffset >= data.requestedOffset + Int64(data.requestedLength) { return false }
        pending[task.taskIdentifier] = nil
        requestTask[ObjectIdentifier(entry.loading)] = nil
        let loading = entry.loading, attempt = entry.attempt + 1
        queue.asyncAfter(deadline: .now() + .seconds(1 << entry.attempt)) { [weak self] in      // 1, 2, 4, 8 seconds
            guard let self, !loading.isCancelled, !loading.isFinished else { return }
            self.start(loading, attempt: attempt)
        }
        return true
    }

    private func finish(_ task: URLSessionDataTask, _ entry: Pending, error: Error?) {
        pending[task.taskIdentifier] = nil
        requestTask[ObjectIdentifier(entry.loading)] = nil
        if let error { entry.loading.finishLoading(with: error) } else { entry.loading.finishLoading() }
    }
}
