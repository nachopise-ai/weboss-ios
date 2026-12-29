/*
 * WeBoss Project (C) 2026
 * Licensed under GPL-3.0 | See git history for contributors
 */

import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

@MainActor
final class WeBossFriendsAPI: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = WeBossFriendsAPI()

    struct Track: Decodable {
        let title: String
        let artist: String
    }

    struct Profile: Decodable, Identifiable {
        let id: String
        let name: String
        let online: Bool
        let track: Track?
        let wrappedVisible: Bool
        let avatarRevision: String?
        private let wrappedSavedValue: Bool?
        let liveTrackVisible: Bool?
        var wrappedSaved: Bool { wrappedSavedValue ?? false }

        enum CodingKeys: String, CodingKey {
            case id, name, online, track, wrappedVisible, avatarRevision, liveTrackVisible
            case wrappedSavedValue = "wrappedSaved"
        }
    }

    struct RoomInvite: Decodable, Identifiable {
        let id: String
        let from: Profile
        let roomCode: String
        let serverUrl: String
        let expiresAt: String
    }

    struct Overview: Decodable {
        let me: Profile?
        let friends: [Profile]
        let incoming: [Profile]
        let outgoing: [Profile]
        let roomInvites: [RoomInvite]
        let policy: String?
    }

    struct Access: Decodable {
        let state: String
    }

    struct Wrapped: Codable {
        let year: Int
        let minutes: Int
        let artists: [String]
        let tracks: [String]
    }

    struct Failure: LocalizedError {
        let reason: String
        let status: Int

        init(_ reason: String, status: Int = 0) {
            self.reason = reason
            self.status = status
        }

        var errorDescription: String? {
            switch reason {
            case "friends_unconfigured": return "Amigos aún no está configurado en esta compilación."
            case "login_required": return "Inicia sesión de nuevo para continuar."
            case "login_cancelled": return "Inicio de sesión cancelado."
            case "login_in_progress": return "El inicio de sesión está en curso."
            case "keychain_unavailable": return "No se ha podido acceder al llavero del iPhone."
            case "invalid_code", "code_invalid": return "El código no es válido o ha caducado."
            case "access_required", "friends_access_required": return "Necesitas activar el acceso a Amigos."
            case "login_failed": return "No se pudo completar el inicio de sesión con Google."
            default: return "No se pudo completar la solicitud de Amigos."
            }
        }
    }

    private struct Session: Codable, Sendable {
        struct User: Codable, Sendable { let id: String }
        let accessToken: String
        let refreshToken: String
        let expiresIn: TimeInterval
        var expiresAt: TimeInterval?
        let user: User

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresIn = "expires_in"
            case expiresAt = "expires_at"
            case user
        }

        var expiring: Bool {
            (expiresAt ?? 0) <= Date().timeIntervalSince1970 + 45
        }
    }

    private struct Configuration {
        let endpoint: String
        let publishableKey: String

        init?() {
            guard let value = Bundle.main.object(forInfoDictionaryKey: "WeBossFriendsURL") as? String,
                  let url = URLComponents(string: value),
                  url.scheme == "https", url.host?.isEmpty == false,
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                  url.path.isEmpty || url.path == "/",
                  let key = Bundle.main.object(forInfoDictionaryKey: "WeBossFriendsPublishableKey") as? String,
                  key.hasPrefix("sb_publishable_") || WeBossFriendsAPI.jwtClaims(key)?["role"] as? String == "anon"
            else { return nil }
            endpoint = value.hasSuffix("/") ? String(value.dropLast()) : value
            publishableKey = key
        }
    }

    private final class BlockRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static let callback = "weboss://auth/callback"
    private let configuration = Configuration()
    private let http: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration, delegate: BlockRedirects(), delegateQueue: nil)
    }()
    private var session: Session?
    private var hasRestored = false
    private var generation = 0
    private var refresh: Task<Session, Error>?
    private var browser: ASWebAuthenticationSession?
    private var signingIn = false
    private let deviceID: String = {
        let key = "WeBossFriendsDeviceID"
        if let existing = UserDefaults.standard.string(forKey: key) { return existing }
        let id = UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()

    var configured: Bool { configuration != nil }

    func restore() throws -> String? {
        guard configured else { return nil }
        if !hasRestored {
            var query = keychainQuery
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecSuccess, let data = result as? Data {
                do {
                    session = try JSONDecoder().decode(Session.self, from: data)
                } catch {
                    try writeVault(nil)
                }
            } else if status != errSecItemNotFound {
                throw Failure("keychain_unavailable")
            }
            hasRestored = true
        }
        return session?.user.id
    }

    func signIn() async throws -> String {
        guard let configuration else { throw Failure("friends_unconfigured") }
        guard !signingIn else { throw Failure("login_in_progress") }
        _ = try restore()
        if let session { return session.user.id }

        signingIn = true
        defer { signingIn = false }
        let epoch = generation
        var random = [UInt8](repeating: 0, count: 32)
        let result = SecRandomCopyBytes(kSecRandomDefault, random.count, &random)
        guard result == errSecSuccess else { throw Failure("login_failed") }

        let verifier = Self.base64URL(Data(random))
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        var authorize = URLComponents(string: configuration.endpoint + "/auth/v1/authorize")
        authorize?.queryItems = [
            URLQueryItem(name: "provider", value: "google"),
            URLQueryItem(name: "redirect_to", value: Self.callback),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "s256"),
        ]
        guard let url = authorize?.url else { throw Failure("login_failed") }

        let callbackURL = try await authenticate(url)
        guard generation == epoch else { throw Failure("login_cancelled") }
        guard let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
              components.scheme == "weboss", components.host == "auth", components.path == "/callback",
              components.port == nil, components.user == nil, components.password == nil,
              components.fragment == nil,
              components.queryItems?.contains(where: { $0.name == "error" || $0.name == "error_code" }) != true
        else { throw Failure("login_failed") }
        let codes = components.queryItems?.filter { $0.name == "code" } ?? []
        guard codes.count == 1, let code = codes.first?.value, !code.isEmpty else {
            throw Failure("login_failed")
        }

        let newSession = try await exchange("pkce", ["auth_code": code, "code_verifier": verifier])
        guard generation == epoch else { throw Failure("login_cancelled") }
        try writeVault(newSession)
        session = newSession
        return newSession.user.id
    }

    private var presenceAccount: String?
    private var shareTrack = false

    func setPresence(account: String?, share: Bool) {
        presenceAccount = account
        shareTrack = share
    }

    func updatePresence(active: Bool) async {
        guard let account = presenceAccount, account == session?.user.id else { return }
        var body: [String: Any] = ["online": active, "track": NSNull()]
        if active && shareTrack, let track = try? await WeBossMedia.request("presence", [:]),
           shareTrack, track["title"] != nil {
            body["track"] = track
        }
        guard !Task.isCancelled, account == session?.user.id, account == presenceAccount else { return }
        try? await mutate("presence", payload: body)
    }

    func signOut() async throws {
        setPresence(account: nil, share: false)
        _ = try restore()
        generation += 1
        browser?.cancel()
        refresh?.cancel()
        refresh = nil
        let token = session?.accessToken
        session = nil
        try writeVault(nil)

        // Legacy tokens without a session ID cannot revoke just this login.
        guard let token, let sessionID = Self.jwtClaims(token)?["session_id"] as? String,
              let id = UUID(uuidString: sessionID),
              id.uuidString != "00000000-0000-0000-0000-000000000000" else { return }
        _ = try? await post("/auth/v1/logout?scope=local", body: nil, token: token)
    }

    func action<T: Decodable>(
        _ action: String,
        payload: [String: Any] = [:],
        as type: T.Type
    ) async throws -> T {
        let data = try await perform(action, payload: payload)
        return try JSONDecoder().decode(type, from: data)
    }

    func mutate(_ action: String, payload: [String: Any] = [:]) async throws {
        _ = try await perform(action, payload: payload)
    }

    private func perform(_ action: String, payload: [String: Any]) async throws -> Data {
        var arguments = payload
        if action == "presence" { arguments["deviceId"] = deviceID }
        let body = try JSONSerialization.data(withJSONObject: ["action": action, "payload": arguments])
        let epoch = generation
        let token = try await authorizedSession().accessToken
        guard generation == epoch else { throw Failure("login_required") }
        let path = "/rest/v1/rpc/friends_action"
        let data: Data
        do {
            data = try await post(path, body: body, token: token)
        } catch let failure as Failure where failure.status == 401 {
            guard generation == epoch else { throw Failure("login_required") }
            let renewed = try await authorizedSession(rejectedToken: token)
            guard generation == epoch else { throw Failure("login_required") }
            data = try await post(path, body: body, token: renewed.accessToken)
        }
        guard generation == epoch else { throw Failure("login_required") }
        return data
    }

    private func authorizedSession(rejectedToken: String? = nil) async throws -> Session {
        _ = try restore()
        guard let active = session else { throw Failure("login_required") }
        if !active.expiring && active.accessToken != rejectedToken { return active }
        if let refresh { return try await refresh.value }

        let epoch = generation
        let pending = Task { @MainActor in
            defer { if self.generation == epoch { self.refresh = nil } }
            let renewed: Session
            do {
                renewed = try await self.exchange("refresh_token", ["refresh_token": active.refreshToken])
            } catch let failure as Failure where [400, 401, 403].contains(failure.status) {
                if self.generation == epoch {
                    self.session = nil
                    try self.writeVault(nil)
                }
                throw failure
            }
            guard self.generation == epoch, renewed.user.id == active.user.id else {
                throw Failure("login_required")
            }
            try self.writeVault(renewed)
            self.session = renewed
            return renewed
        }
        refresh = pending
        return try await pending.value
    }

    private func exchange(_ grantType: String, _ arguments: [String: String]) async throws -> Session {
        let body = try JSONEncoder().encode(arguments)
        let data = try await post("/auth/v1/token?grant_type=" + grantType, body: body)
        var result = try JSONDecoder().decode(Session.self, from: data)
        if (result.expiresAt ?? 0) <= 0 {
            result.expiresAt = Date().timeIntervalSince1970 + result.expiresIn
        }
        return result
    }

    private func post(_ path: String, body: Data?, token: String? = nil) async throws -> Data {
        guard let configuration,
              let url = URL(string: configuration.endpoint + path) else {
            throw Failure("friends_unconfigured")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(configuration.publishableKey, forHTTPHeaderField: "apikey")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await http.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw Failure("friends_request_failed") }
        guard (200..<300).contains(response.statusCode) else {
            let error = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let message = error?["message"] as? String
            let reason = message.flatMap { $0.range(of: "^[a-z_]{3,48}$", options: .regularExpression) == nil ? nil : $0 }
            throw Failure(reason ?? "friends_request_failed", status: response.statusCode)
        }
        return data
    }

    private func authenticate(_ url: URL) async throws -> URL {
        defer { browser = nil }
        let outcomes = AsyncThrowingStream<URL, Error>.makeStream()
        let web = ASWebAuthenticationSession(url: url, callbackURLScheme: "weboss") { callbackURL, error in
            if let callbackURL {
                outcomes.continuation.yield(callbackURL)
                outcomes.continuation.finish()
            } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                outcomes.continuation.finish(throwing: Failure("login_cancelled"))
            } else {
                outcomes.continuation.finish(throwing: Failure("login_failed"))
            }
        }
        web.presentationContextProvider = self
        browser = web
        guard web.start() else {
            outcomes.continuation.finish()
            throw Failure("login_failed")
        }
        for try await callback in outcomes.stream { return callback }
        web.cancel()
        throw Failure("login_cancelled")
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive })?.keyWindow
            ?? scenes.compactMap { $0.keyWindow }.first
            ?? ASPresentationAnchor()
    }

    private var keychainQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "com.nachopise.weboss") + ".friends",
            kSecAttrAccount as String: configuration?.endpoint ?? "",
        ]
    }

    private func writeVault(_ session: Session?) throws {
        let query = keychainQuery
        let status: OSStatus
        if let session {
            let values: [String: Any] = [
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                kSecValueData as String: try JSONEncoder().encode(session),
            ]
            let updated = SecItemUpdate(query as CFDictionary, values as CFDictionary)
            status = updated == errSecItemNotFound
                ? SecItemAdd(query.merging(values, uniquingKeysWith: { _, new in new }) as CFDictionary, nil)
                : updated
        } else {
            let deleted = SecItemDelete(query as CFDictionary)
            status = deleted == errSecItemNotFound ? errSecSuccess : deleted
        }
        guard status == errSecSuccess else { throw Failure("keychain_unavailable") }
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private nonisolated static func jwtClaims(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        let base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padding = String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64 + padding) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

@MainActor
enum WeBossMedia {
    static var send: ((String, String, @escaping (String) -> Void) -> Void)?

    static func request(_ action: String, _ payload: [String: String]) async throws -> [String: Any] {
        let data = try JSONEncoder().encode(payload)
        guard let send, let body = String(data: data, encoding: .utf8) else {
            throw WeBossFriendsAPI.Failure("unavailable")
        }
        let result: String = await withCheckedContinuation { continuation in
            send(action, body) { continuation.resume(returning: $0) }
        }
        guard let object = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any] else {
            throw WeBossFriendsAPI.Failure("unavailable")
        }
        return object
    }
}
