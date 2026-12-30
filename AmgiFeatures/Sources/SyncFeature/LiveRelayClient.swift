//
//  LiveRelayClient.swift
//  SyncFeature
//
//  Talks to the live sync relay (relay/ in this repository).
//

import AnkiSync
import AppCore
import Foundation

/// The relay's address and key, kept in the keychain for each profile.
package struct LiveSyncConfig: Sendable, Equatable {
    package static let minimumKeyLength = 16

    package let address: String
    package let key: String

    package static func load() -> LiveSyncConfig? {
        KeychainHelper.loadLiveSync().map { LiveSyncConfig(address: $0.address, key: $0.key) }
    }

    func request(_ path: String, webSocket: Bool = false) throws -> URLRequest {
        guard let base = URL(string: address),
              var parts = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false)
        else { throw URLError(.badURL) }
        if webSocket { parts.scheme = parts.scheme == "http" ? "ws" : "wss" }
        guard let url = parts.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return request
    }
}

enum LiveRelayError: LocalizedError, Equatable {
    case wrongKey
    case keyNotSet
    case refused(Int)

    var errorDescription: String? {
        switch self {
        case .wrongKey: "The relay didn't accept this key. It must be the same as SYNC_KEY in Cloudflare."
        case .keyNotSet: "The relay has no key yet. Set SYNC_KEY in Cloudflare, 16 characters or longer."
        case .refused(let status): "This address didn't answer like the relay (error \(status)). Check the address."
        }
    }
}

enum LiveRelayClient {
    struct Answer: Decodable, Sendable {
        var seq: Int
        var items: [LiveItem]
    }

    private struct Question: Encodable {
        var since: Int
        var items: [LiveItem]
    }

    /// Sends `items` and fetches everything new after `since`.
    static func sync(_ config: LiveSyncConfig, since: Int, items: [LiveItem]) async throws -> Answer {
        var request = try config.request("sync")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Question(since: since, items: items))
        let (data, response) = try await URLSession.shared.data(for: request)
        try check(response)
        return try JSONDecoder().decode(Answer.self, from: data)
    }

    static func check(_ response: URLResponse?) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode else { return }
        switch status {
        case 101, 200: return
        case 401: throw LiveRelayError.wrongKey
        case 503: throw LiveRelayError.keyNotSet
        default: throw LiveRelayError.refused(status)
        }
    }
}
