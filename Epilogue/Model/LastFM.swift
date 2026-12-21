import CryptoKit
import Foundation
import Observation

/// Scrobbles to Last.fm using your own Last.fm API account (create one free at last.fm/api/account/create).
@MainActor @Observable
final class LastFMClient {
    struct Pending: Codable {
        var artist: String
        var track: String
        var album: String
        var duration: Int
        var timestamp: Int
    }

    enum LastFMError: LocalizedError {
        case missingKeys
        case api(String)
        /// Last.fm is busy or the sign-in expired: worth trying again later.
        case temporary(String)

        var errorDescription: String? {
            switch self {
            case .missingKeys: return "Enter your Last.fm API key and shared secret first."
            case .api(let message), .temporary(let message): return message
            }
        }
    }

    private(set) var username: String?
    private(set) var pending: [Pending]
    var isConnected: Bool { sessionKey != nil }

    @ObservationIgnored private var sessionKey: String?
    @ObservationIgnored private var isFlushing = false
    @ObservationIgnored private let endpoint = URL(string: "https://ws.audioscrobbler.com/2.0/")!

    init() {
        username = UserDefaults.standard.string(forKey: "lastfm.username")
        sessionKey = Keychain.get("lastfm.session")
        pending = AppFiles.load([Pending].self, from: "lastfm-pending.json") ?? []
    }

    var apiKey: String { UserDefaults.standard.string(forKey: "lastfm.apiKey") ?? "" }
    private var secret: String { Keychain.get("lastfm.secret") ?? "" }

    func saveKeys(apiKey: String, secret: String) {
        UserDefaults.standard.set(apiKey.trimmingCharacters(in: .whitespaces), forKey: "lastfm.apiKey")
        Keychain.set(secret.trimmingCharacters(in: .whitespaces), for: "lastfm.secret")
    }

    var hasKeys: Bool { !apiKey.isEmpty && !secret.isEmpty }

    func connect(username: String, password: String) async throws {
        guard hasKeys else { throw LastFMError.missingKeys }
        let json = try await call("auth.getMobileSession", ["username": username, "password": password], signed: true, authenticated: false)
        guard let session = json["session"] as? [String: Any], let key = session["key"] as? String else {
            throw LastFMError.api("Last.fm didn't return a session.")
        }
        sessionKey = key
        self.username = (session["name"] as? String) ?? username
        Keychain.set(key, for: "lastfm.session")
        UserDefaults.standard.set(self.username, forKey: "lastfm.username")
        await flush()
    }

    func disconnect() {
        sessionKey = nil
        username = nil
        Keychain.set(nil, for: "lastfm.session")
        UserDefaults.standard.removeObject(forKey: "lastfm.username")
    }

    func nowPlaying(_ track: MusicTrack) {
        guard isConnected else { return }
        Task {
            _ = try? await call("track.updateNowPlaying", [
                "artist": track.artist, "track": track.title, "album": track.album,
                "duration": String(Int(track.duration)),
            ], signed: true)
        }
    }

    func scrobble(_ track: MusicTrack, startedAt: Date) {
        guard isConnected else { return }
        pending.append(Pending(
            artist: track.artist, track: track.title, album: track.album,
            duration: Int(track.duration), timestamp: Int(startedAt.timeIntervalSince1970)
        ))
        AppFiles.save(pending, to: "lastfm-pending.json")
        Task { await flush() }
    }

    /// Sends queued scrobbles; anything that fails (offline) stays queued for next time.
    func flush() async {
        // One at a time: two runs together would send the same song twice.
        guard isConnected, !isFlushing else { return }
        isFlushing = true
        defer { isFlushing = false }
        while isConnected, let item = pending.first {
            do {
                _ = try await call("track.scrobble", [
                    "artist": item.artist, "track": item.track, "album": item.album,
                    "duration": String(item.duration), "timestamp": String(item.timestamp),
                ], signed: true)
            } catch LastFMError.api {
                // Rejected by Last.fm (for example an ignored track): drop it.
            } catch {
                return
            }
            if !pending.isEmpty { pending.removeFirst() }
            AppFiles.save(pending, to: "lastfm-pending.json")
        }
    }

    // MARK: Requests

    private func signature(_ params: [String: String]) -> String {
        let base = params.filter { $0.key != "format" && $0.key != "callback" }
            .sorted { $0.key < $1.key }
            .map { $0.key + $0.value }
            .joined() + secret
        return Insecure.MD5.hash(data: Data(base.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func call(
        _ method: String, _ extra: [String: String], signed: Bool, authenticated: Bool = true
    ) async throws -> [String: Any] {
        guard hasKeys else { throw LastFMError.missingKeys }
        var params = extra
        params["method"] = method
        params["api_key"] = apiKey
        if authenticated, let sessionKey { params["sk"] = sessionKey }
        if signed { params["api_sig"] = signature(params) }
        params["format"] = "json"

        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(params.map { "\(PlexHTTP.encode($0.key))=\(PlexHTTP.encode($0.value))" }.joined(separator: "&").utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, status >= 500 { throw URLError(.badServerResponse) }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let message = json["message"] as? String, let code = json["error"] as? Int {
            // 8, 11, 16: temporary trouble; 9: signed out; 29: too many requests.
            throw [8, 9, 11, 16, 29].contains(code) ? LastFMError.temporary(message) : LastFMError.api(message)
        }
        return json
    }
}
