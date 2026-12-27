import Foundation
import Security

nonisolated struct FirebaseConfig: Sendable {
    let projectId: String
    let apiKey: String

    static let defaultProjectId = "stable-dogfish-459214-c5"
    static let defaultAPIKey = "AIzaSyDoGCMFzr4IwOP0pfF_VSnccm1nt-Vmees"

    static func load(bundle: Bundle = .main) -> FirebaseConfig {
        guard let url = bundle.url(forResource: "GoogleService-Info", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return FirebaseConfig(projectId: defaultProjectId, apiKey: defaultAPIKey)
        }

        let projectId = (plist["PROJECT_ID"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? defaultProjectId
        let apiKey = (plist["API_KEY"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? defaultAPIKey
        return FirebaseConfig(projectId: projectId, apiKey: apiKey)
    }
}

nonisolated struct AuthSession: Codable, Equatable, Sendable {
    let idToken: String
    let refreshToken: String
    let expiresAt: Date
}

nonisolated enum FirebaseAuthError: Error, LocalizedError {
    case network(Error)
    case authFailed(String)
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case .network(let error):
            return error.localizedDescription
        case .authFailed(let message), .invalidResponse(let message):
            return message
        }
    }
}

protocol AuthTokenStore: Sendable {
    nonisolated func load() -> AuthSession?
    nonisolated func save(_ session: AuthSession)
    nonisolated func clear()
}

nonisolated final class KeychainTokenStore: AuthTokenStore {
    private let service: String
    private let account: String

    init(
        service: String = "JordanTranchina.GroceryWatch.firebaseAuth",
        account: String = "anonymousSession"
    ) {
        self.service = service
        self.account = account
    }

    func load() -> AuthSession? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let session = try? JSONDecoder().decode(AuthSession.self, from: data) else {
            return nil
        }
        return session
    }

    func save(_ session: AuthSession) {
        guard let data = try? JSONEncoder().encode(session) else { return }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            _ = SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        _ = SecItemDelete(query as CFDictionary)
    }
}

protocol FirebaseTokenProviding: Sendable {
    func validIDToken(forceRefresh: Bool) async throws -> String
}

actor FirebaseAuthClient: FirebaseTokenProviding {
    private let apiKey: String
    private let session: URLSession
    private let store: any AuthTokenStore
    private let now: @Sendable () -> Date
    private let refreshLeadTime: TimeInterval

    private var cachedSession: AuthSession?
    private var hasLoadedStore = false
    private var inFlightTask: Task<AuthSession, Error>?

    init(
        apiKey: String = FirebaseConfig.load().apiKey,
        session: URLSession = .shared,
        store: any AuthTokenStore = KeychainTokenStore(),
        now: @escaping @Sendable () -> Date = { Date() },
        refreshLeadTime: TimeInterval = 300
    ) {
        self.apiKey = apiKey
        self.session = session
        self.store = store
        self.now = now
        self.refreshLeadTime = refreshLeadTime
    }

    func validIDToken(forceRefresh: Bool = false) async throws -> String {
        if !hasLoadedStore {
            cachedSession = store.load()
            hasLoadedStore = true
        }

        if !forceRefresh,
           let current = cachedSession,
           current.expiresAt > now().addingTimeInterval(refreshLeadTime) {
            return current.idToken
        }

        if let existingTask = inFlightTask {
            return try await existingTask.value.idToken
        }

        let refreshToken = cachedSession?.refreshToken
        let task = Task<AuthSession, Error> {
            let newSession = try await self.acquireSession(refreshToken: refreshToken)
            self.cachedSession = newSession
            self.store.save(newSession)
            return newSession
        }
        inFlightTask = task
        defer { inFlightTask = nil }

        return try await task.value.idToken
    }

    private func acquireSession(refreshToken: String?) async throws -> AuthSession {
        guard let refreshToken, !refreshToken.isEmpty else {
            return try await signInAnonymously()
        }

        do {
            return try await refreshIDToken(using: refreshToken)
        } catch let error as RefreshRejectionError {
            // Stored refresh token is revoked or invalid: clear Keychain and sign in fresh once.
            _ = error
            cachedSession = nil
            store.clear()
            return try await signInAnonymously()
        }
    }

    private func signInAnonymously() async throws -> AuthSession {
        guard let url = URL(string: "https://identitytoolkit.googleapis.com/v1/accounts:signUp?key=\(apiKey)") else {
            throw FirebaseAuthError.invalidResponse("Invalid Firebase Auth URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["returnSecureToken": true])

        let (data, httpResponse) = try await execute(request)
        guard httpResponse.statusCode == 200 else {
            throw FirebaseAuthError.authFailed(Self.formatAuthError(statusCode: httpResponse.statusCode, data: data))
        }

        let decoded: SignUpResponse
        do {
            decoded = try JSONDecoder().decode(SignUpResponse.self, from: data)
        } catch {
            throw FirebaseAuthError.invalidResponse("Failed to decode sign-in response")
        }

        guard let expiresIn = TimeInterval(decoded.expiresIn), expiresIn > 0 else {
            throw FirebaseAuthError.invalidResponse("Invalid token expiration in sign-in response")
        }

        return AuthSession(
            idToken: decoded.idToken,
            refreshToken: decoded.refreshToken,
            expiresAt: now().addingTimeInterval(expiresIn)
        )
    }

    private func refreshIDToken(using refreshToken: String) async throws -> AuthSession {
        guard let url = URL(string: "https://securetoken.googleapis.com/v1/token?key=\(apiKey)") else {
            throw FirebaseAuthError.invalidResponse("Invalid Firebase Secure Token URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let encodedToken = Self.formURLEncode(refreshToken)
        request.httpBody = Data("grant_type=refresh_token&refresh_token=\(encodedToken)".utf8)

        let (data, httpResponse) = try await execute(request)
        if (400...403).contains(httpResponse.statusCode) {
            throw RefreshRejectionError(
                message: Self.formatAuthError(statusCode: httpResponse.statusCode, data: data)
            )
        }

        guard httpResponse.statusCode == 200 else {
            throw FirebaseAuthError.authFailed(Self.formatAuthError(statusCode: httpResponse.statusCode, data: data))
        }

        let decoded: RefreshTokenResponse
        do {
            decoded = try JSONDecoder().decode(RefreshTokenResponse.self, from: data)
        } catch {
            throw FirebaseAuthError.invalidResponse("Failed to decode token refresh response")
        }

        guard let expiresIn = TimeInterval(decoded.expiresIn), expiresIn > 0 else {
            throw FirebaseAuthError.invalidResponse("Invalid token expiration in refresh response")
        }

        return AuthSession(
            idToken: decoded.idToken,
            refreshToken: decoded.refreshToken,
            expiresAt: now().addingTimeInterval(expiresIn)
        )
    }

    private func execute(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw FirebaseAuthError.network(error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw FirebaseAuthError.invalidResponse("Non-HTTP response from Firebase Auth")
        }
        return (data, httpResponse)
    }

    private static func formURLEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func formatAuthError(statusCode: Int, data: Data) -> String {
        if let envelope = try? JSONDecoder().decode(FirebaseErrorEnvelope.self, from: data),
           let message = envelope.error?.message, !message.isEmpty {
            return "HTTP \(statusCode): \(message)"
        }
        return "HTTP \(statusCode)"
    }
}

nonisolated private struct RefreshRejectionError: Error {
    let message: String
}

nonisolated private struct SignUpResponse: Decodable {
    let idToken: String
    let refreshToken: String
    let expiresIn: String
}

nonisolated private struct RefreshTokenResponse: Decodable {
    let idToken: String
    let refreshToken: String
    let expiresIn: String

    enum CodingKeys: String, CodingKey {
        case idToken = "id_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }
}

nonisolated private struct FirebaseErrorEnvelope: Decodable {
    struct Detail: Decodable {
        let message: String?
    }
    let error: Detail?
}
