import Foundation
import SwiftUI
import XCTest
@testable import GroceryWatch_Watch_App

private final class InMemoryTokenStore: AuthTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storedSession: AuthSession?
    private(set) var clearCount = 0
    private(set) var saveCount = 0

    init(initial: AuthSession? = nil) {
        self.storedSession = initial
    }

    func load() -> AuthSession? {
        lock.lock()
        defer { lock.unlock() }
        return storedSession
    }

    func save(_ session: AuthSession) {
        lock.lock()
        defer { lock.unlock() }
        storedSession = session
        saveCount += 1
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        storedSession = nil
        clearCount += 1
    }
}

private final class MockURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    private static var requests: [URLRequest] = []

    static func configure(_ handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.lock()
        defer { lock.unlock() }
        self.handler = handler
        self.requests = []
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        self.handler = nil
        self.requests = []
    }

    static var recordedRequests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let currentHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
        Self.lock.lock()
        Self.requests.append(request)
        currentHandler = Self.handler
        Self.lock.unlock()

        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }

        do {
            let (response, data) = try currentHandler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class GroceryViewModelTests: XCTestCase {
    
    var viewModel: GroceryViewModel!
    
    override func setUpWithError() throws {
        MockURLProtocol.reset()
        viewModel = GroceryViewModel(storeURL: nil, autoFetch: false)
        // Initialize with some mock data if needed
        viewModel.items = [
            GroceryItem(id: "1", name: "Apple", isCompleted: false, order: 1),
            GroceryItem(id: "2", name: "Banana", isCompleted: true, order: 2),
            GroceryItem(id: "3", name: "Carrot", isCompleted: false, order: 3)
        ]
    }
    
    override func tearDownWithError() throws {
        MockURLProtocol.reset()
        viewModel = nil
    }
    
    func testToggleCompletion() {
        // Given
        let item = viewModel.items[0] // Apple (not completed)
        XCTAssertFalse(item.isCompleted)
        
        // When
        viewModel.toggleCompletion(item: item)
        
        // Then (Optimistic Update)
        XCTAssertTrue(viewModel.items[0].isCompleted)
        
        // Toggle back
        viewModel.toggleCompletion(item: viewModel.items[0])
        XCTAssertFalse(viewModel.items[0].isCompleted)
    }
    
    func testMoveToBottom() {
        // Given
        let itemToMove = viewModel.items[0] // Apple (Order 1)
        let originalMaxOrder = viewModel.items.map { $0.order }.max() ?? 0
        XCTAssertEqual(originalMaxOrder, 3) 
        
        // When
        viewModel.moveToBottom(item: itemToMove)
        
        // Then (Optimistic Update)
        // The item should now have order = originalMaxOrder + 1 = 4
        if let movedItem = viewModel.items.first(where: { $0.id == "1" }) {
            XCTAssertEqual(movedItem.order, 4)
        } else {
            XCTFail("Item not found after move")
        }
    }
    
    func testActiveItemsFilter() {
        // Given: Apple (false), Banana (true), Carrot (false)
        
        // When
        let active = viewModel.activeItems
        
        // Then
        XCTAssertEqual(active.count, 2)
        XCTAssertEqual(active.first?.name, "Apple")
        XCTAssertEqual(active.last?.name, "Carrot")
    }
    
    func testCompletedItemsFilter() {
        // Given: Apple (false), Banana (true), Carrot (false)
        
        // When
        let completed = viewModel.completedItems
        
        // Then
        XCTAssertEqual(completed.count, 1)
        XCTAssertEqual(completed.first?.name, "Banana")
    }

    func testCacheRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cache-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }

        let first = GroceryViewModel(storeURL: url, autoFetch: false)
        first.items = viewModel.items
        first.lastSynced = Date()
        first.toggleCompletion(item: first.items[0])

        let second = GroceryViewModel(storeURL: url, autoFetch: false)
        XCTAssertEqual(second.items.count, 3)
        XCTAssertTrue(second.items[0].isCompleted)
        XCTAssertNotNil(second.lastSynced)
    }

    func testPendingChangesOverrideFetchedList() {
        viewModel.toggleCompletion(item: viewModel.items[0])
        viewModel.moveToBottom(item: viewModel.items[2])

        let fetched = [
            GroceryItem(id: "1", name: "Apple", isCompleted: false, order: 1),
            GroceryItem(id: "3", name: "Carrot", isCompleted: false, order: 3)
        ]
        let merged = viewModel.applyPending(to: fetched)
        XCTAssertTrue(merged[0].isCompleted)
        XCTAssertEqual(merged[1].order, 4)
    }

    func testQueueKeepsNewestChangePerField() {
        viewModel.toggleCompletion(item: viewModel.items[0])
        viewModel.toggleCompletion(item: viewModel.items[0])
        let toggles = viewModel.pendingChanges.filter { $0.itemId == "1" && $0.field == .isCompleted }
        XCTAssertLessThanOrEqual(toggles.count, 1)
    }

    func testUndoToggle() {
        let item = viewModel.items[0]
        viewModel.toggleCompletion(item: item)
        XCTAssertNotNil(viewModel.undoAction)
        viewModel.undo()
        XCTAssertFalse(viewModel.items[0].isCompleted)
        XCTAssertNil(viewModel.undoAction)
    }

    func testUndoMoveToBottom() {
        let item = viewModel.items[0]
        viewModel.moveToBottom(item: item)
        viewModel.undo()
        XCTAssertEqual(viewModel.items[0].order, 1)
    }

    // MARK: - Firebase Auth & Authenticated Sync Tests

    private static func makeHTTPResponse(url: URL, statusCode: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
    }

    private static func sampleFirestoreListData() -> Data {
        let json = """
        {
          "documents": [
            {
              "name": "projects/stable-dogfish-459214-c5/databases/(default)/documents/groceries/item-1",
              "fields": {
                "name": { "stringValue": "Milk" },
                "isCompleted": { "booleanValue": false },
                "order": { "integerValue": "1" }
              }
            }
          ]
        }
        """
        return Data(json.utf8)
    }

    @MainActor
    func testFreshLaunchSignsInAnonymouslyAttachesBearerAndCachesList() async throws {
        let cacheURL = FileManager.default.temporaryDirectory.appendingPathComponent("fresh-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: cacheURL) }

        let tokenStore = InMemoryTokenStore()
        let session = MockURLProtocol.makeSession()
        let authClient = FirebaseAuthClient(apiKey: "test-key", session: session, store: tokenStore)

        MockURLProtocol.configure { request in
            let url = request.url!
            if url.host == "identitytoolkit.googleapis.com" {
                let body = #"{"idToken":"anon-id-1","refreshToken":"anon-refresh-1","expiresIn":"3600"}"#
                return (Self.makeHTTPResponse(url: url, statusCode: 200), Data(body.utf8))
            }
            if url.host == "firestore.googleapis.com" {
                return (Self.makeHTTPResponse(url: url, statusCode: 200), Self.sampleFirestoreListData())
            }
            throw URLError(.badURL)
        }

        let vm = GroceryViewModel(storeURL: cacheURL, autoFetch: false, urlSession: session, tokenProvider: authClient)
        await vm.fetchItemsAndWait()

        XCTAssertEqual(vm.items.count, 1)
        XCTAssertEqual(vm.items.first?.name, "Milk")
        XCTAssertEqual(vm.fetchStatus, .loaded(count: 1))
        XCTAssertNotNil(vm.lastSynced)
        XCTAssertEqual(tokenStore.load()?.refreshToken, "anon-refresh-1")
        XCTAssertEqual(tokenStore.load()?.idToken, "anon-id-1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheURL.path))

        let firestoreRequests = MockURLProtocol.recordedRequests.filter { $0.url?.host == "firestore.googleapis.com" }
        XCTAssertEqual(firestoreRequests.count, 1)
        XCTAssertEqual(firestoreRequests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer anon-id-1")
    }

    @MainActor
    func testRelaunchReusesPersistedRefreshTokenWithoutAnonymousSignUp() async throws {
        let expiredSession = AuthSession(
            idToken: "old-id-token",
            refreshToken: "persisted-refresh-token",
            expiresAt: Date().addingTimeInterval(-60)
        )
        let tokenStore = InMemoryTokenStore(initial: expiredSession)
        let session = MockURLProtocol.makeSession()
        let authClient = FirebaseAuthClient(apiKey: "test-key", session: session, store: tokenStore)

        MockURLProtocol.configure { request in
            let url = request.url!
            if url.host == "securetoken.googleapis.com" {
                let body = #"{"id_token":"refreshed-id-2","refresh_token":"persisted-refresh-token-2","expires_in":"3600"}"#
                return (Self.makeHTTPResponse(url: url, statusCode: 200), Data(body.utf8))
            }
            if url.host == "firestore.googleapis.com" {
                return (Self.makeHTTPResponse(url: url, statusCode: 200), Self.sampleFirestoreListData())
            }
            XCTFail("Unexpected host \(url.host ?? "nil") — anonymous sign-up should not be called")
            throw URLError(.badURL)
        }

        let vm = GroceryViewModel(storeURL: nil, autoFetch: false, urlSession: session, tokenProvider: authClient)
        await vm.fetchItemsAndWait()

        let signUpCalls = MockURLProtocol.recordedRequests.filter { $0.url?.host == "identitytoolkit.googleapis.com" }
        let refreshCalls = MockURLProtocol.recordedRequests.filter { $0.url?.host == "securetoken.googleapis.com" }
        let firestoreCalls = MockURLProtocol.recordedRequests.filter { $0.url?.host == "firestore.googleapis.com" }

        XCTAssertEqual(signUpCalls.count, 0)
        XCTAssertEqual(refreshCalls.count, 1)
        XCTAssertEqual(firestoreCalls.first?.value(forHTTPHeaderField: "Authorization"), "Bearer refreshed-id-2")
        XCTAssertEqual(tokenStore.load()?.refreshToken, "persisted-refresh-token-2")
    }

    @MainActor
    func testOfflineEditsFlushWithBearerTokenWhenOnline() async throws {
        let validSession = AuthSession(
            idToken: "valid-id-token",
            refreshToken: "refresh-token",
            expiresAt: Date().addingTimeInterval(3600)
        )
        let tokenStore = InMemoryTokenStore(initial: validSession)
        let session = MockURLProtocol.makeSession()
        let authClient = FirebaseAuthClient(apiKey: "test-key", session: session, store: tokenStore)

        // Start offline: all requests fail with notConnectedToInternet
        MockURLProtocol.configure { _ in
            throw URLError(.notConnectedToInternet)
        }

        let vm = GroceryViewModel(storeURL: nil, autoFetch: false, urlSession: session, tokenProvider: authClient)
        vm.items = [GroceryItem(id: "item-1", name: "Milk", isCompleted: false, order: 1)]
        vm.lastSynced = Date()

        vm.toggleCompletion(item: vm.items[0])
        vm.moveToBottom(item: vm.items[0])
        await vm.flushPendingAndWait()
        // Allow fire-and-forget flush tasks from enqueue() to settle while still offline
        try await Task.sleep(nanoseconds: 50_000_000)

        // Edits remain queued while offline and do not trigger authError
        XCTAssertEqual(vm.pendingChanges.count, 2)
        if case .authError = vm.fetchStatus {
            XCTFail("Offline edits should not trigger authError")
        }

        // Reconnect online
        MockURLProtocol.configure { request in
            let url = request.url!
            return (Self.makeHTTPResponse(url: url, statusCode: 200), Data("{}".utf8))
        }

        await vm.flushPendingAndWait()

        XCTAssertTrue(vm.pendingChanges.isEmpty)
        let patchRequests = MockURLProtocol.recordedRequests.filter { $0.httpMethod == "PATCH" }
        XCTAssertEqual(patchRequests.count, 2)
        for req in patchRequests {
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer valid-id-token")
        }
    }

    @MainActor
    func testConcurrentFetchAndFlushCoalesceTokenRefresh() async throws {
        let expiredSession = AuthSession(
            idToken: "expired-id",
            refreshToken: "refresh-token",
            expiresAt: Date().addingTimeInterval(-30)
        )
        let tokenStore = InMemoryTokenStore(initial: expiredSession)
        let session = MockURLProtocol.makeSession()
        let authClient = FirebaseAuthClient(apiKey: "test-key", session: session, store: tokenStore)

        let lock = NSLock()
        var refreshCount = 0

        MockURLProtocol.configure { request in
            let url = request.url!
            if url.host == "securetoken.googleapis.com" {
                // Small delay so concurrent callers hit the in-flight refresh task
                Thread.sleep(forTimeInterval: 0.05)
                lock.lock()
                refreshCount += 1
                lock.unlock()
                let body = #"{"id_token":"coalesced-token","refresh_token":"refresh-token","expires_in":"3600"}"#
                return (Self.makeHTTPResponse(url: url, statusCode: 200), Data(body.utf8))
            }
            if url.host == "firestore.googleapis.com" {
                if request.httpMethod == "PATCH" {
                    return (Self.makeHTTPResponse(url: url, statusCode: 200), Data("{}".utf8))
                }
                return (Self.makeHTTPResponse(url: url, statusCode: 200), Self.sampleFirestoreListData())
            }
            throw URLError(.badURL)
        }

        let vm = GroceryViewModel(storeURL: nil, autoFetch: false, urlSession: session, tokenProvider: authClient)
        vm.items = [GroceryItem(id: "item-1", name: "Milk", isCompleted: false, order: 1)]

        // Seed a pending change directly via cache round-trip so enqueue() doesn't pre-trigger flush
        let cacheURL = FileManager.default.temporaryDirectory.appendingPathComponent("coalesce-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: cacheURL) }
        let snapshot = CacheSnapshot(
            items: vm.items,
            lastSynced: Date(),
            pending: [PendingChange(itemId: "item-1", field: .isCompleted, boolValue: true)]
        )
        try JSONEncoder().encode(snapshot).write(to: cacheURL)

        let vmWithPending = GroceryViewModel(storeURL: cacheURL, autoFetch: false, urlSession: session, tokenProvider: authClient)
        XCTAssertEqual(vmWithPending.pendingChanges.count, 1)

        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                await vmWithPending.fetchItemsAndWait()
            }
            group.addTask { @MainActor in
                await vmWithPending.flushPendingAndWait()
            }
        }

        XCTAssertEqual(refreshCount, 1)
        XCTAssertTrue(vmWithPending.pendingChanges.isEmpty)
        XCTAssertEqual(vmWithPending.fetchStatus, .loaded(count: 1))
    }

    @MainActor
    func testHTTP401TriggersSingleForcedRefreshAndRetry() async throws {
        let validSession = AuthSession(
            idToken: "stale-token",
            refreshToken: "refresh-token",
            expiresAt: Date().addingTimeInterval(3600)
        )
        let tokenStore = InMemoryTokenStore(initial: validSession)
        let session = MockURLProtocol.makeSession()
        let authClient = FirebaseAuthClient(apiKey: "test-key", session: session, store: tokenStore)

        let lock = NSLock()
        var firestoreAttempts = 0

        MockURLProtocol.configure { request in
            let url = request.url!
            if url.host == "securetoken.googleapis.com" {
                let body = #"{"id_token":"fresh-token","refresh_token":"refresh-token","expires_in":"3600"}"#
                return (Self.makeHTTPResponse(url: url, statusCode: 200), Data(body.utf8))
            }
            if url.host == "firestore.googleapis.com" {
                lock.lock()
                firestoreAttempts += 1
                let attempt = firestoreAttempts
                lock.unlock()
                if attempt == 1 {
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer stale-token")
                    return (Self.makeHTTPResponse(url: url, statusCode: 401), Data("Unauthorized".utf8))
                }
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fresh-token")
                return (Self.makeHTTPResponse(url: url, statusCode: 200), Self.sampleFirestoreListData())
            }
            throw URLError(.badURL)
        }

        let vm = GroceryViewModel(storeURL: nil, autoFetch: false, urlSession: session, tokenProvider: authClient)
        await vm.fetchItemsAndWait()

        XCTAssertEqual(firestoreAttempts, 2)
        let refreshCalls = MockURLProtocol.recordedRequests.filter { $0.url?.host == "securetoken.googleapis.com" }
        XCTAssertEqual(refreshCalls.count, 1)
        XCTAssertEqual(vm.fetchStatus, .loaded(count: 1))
    }

    @MainActor
    func testHTTP403TriggersSingleForcedRefreshAndSurfacesAuthErrorOnRepeatedFailure() async throws {
        let validSession = AuthSession(
            idToken: "token-1",
            refreshToken: "refresh-token",
            expiresAt: Date().addingTimeInterval(3600)
        )
        let tokenStore = InMemoryTokenStore(initial: validSession)
        let session = MockURLProtocol.makeSession()
        let authClient = FirebaseAuthClient(apiKey: "test-key", session: session, store: tokenStore)

        let lock = NSLock()
        var firestoreAttempts = 0

        MockURLProtocol.configure { request in
            let url = request.url!
            if url.host == "securetoken.googleapis.com" {
                let body = #"{"id_token":"token-2","refresh_token":"refresh-token","expires_in":"3600"}"#
                return (Self.makeHTTPResponse(url: url, statusCode: 200), Data(body.utf8))
            }
            if url.host == "firestore.googleapis.com" {
                lock.lock()
                firestoreAttempts += 1
                lock.unlock()
                return (Self.makeHTTPResponse(url: url, statusCode: 403), Data("PERMISSION_DENIED".utf8))
            }
            throw URLError(.badURL)
        }

        let vm = GroceryViewModel(storeURL: nil, autoFetch: false, urlSession: session, tokenProvider: authClient)
        vm.lastSynced = Date()
        await vm.fetchItemsAndWait()

        XCTAssertEqual(firestoreAttempts, 2)
        let refreshCalls = MockURLProtocol.recordedRequests.filter { $0.url?.host == "securetoken.googleapis.com" }
        XCTAssertEqual(refreshCalls.count, 1)

        guard case .authError(let msg) = vm.fetchStatus else {
            return XCTFail("Expected .authError, got \(vm.fetchStatus)")
        }
        XCTAssertTrue(msg.contains("403"))

        let presentation = SyncStatusPresentation(fetchStatus: vm.fetchStatus, lastSynced: vm.lastSynced)
        XCTAssertEqual(presentation.icon, "exclamationmark.triangle.fill")
        XCTAssertNotEqual(presentation.icon, "wifi.slash")
        XCTAssertTrue(presentation.text.contains("Sign-in error"))
    }

    @MainActor
    func testRevokedRefreshTokenClearsStoreAndSignsInAnonymouslyOnce() async throws {
        let expiredSession = AuthSession(
            idToken: "expired-id",
            refreshToken: "revoked-refresh-token",
            expiresAt: Date().addingTimeInterval(-60)
        )
        let tokenStore = InMemoryTokenStore(initial: expiredSession)
        let session = MockURLProtocol.makeSession()
        let authClient = FirebaseAuthClient(apiKey: "test-key", session: session, store: tokenStore)

        MockURLProtocol.configure { request in
            let url = request.url!
            if url.host == "securetoken.googleapis.com" {
                let errBody = #"{"error":{"code":400,"message":"TOKEN_EXPIRED"}}"#
                return (Self.makeHTTPResponse(url: url, statusCode: 400), Data(errBody.utf8))
            }
            if url.host == "identitytoolkit.googleapis.com" {
                let body = #"{"idToken":"fresh-anon-id","refreshToken":"fresh-anon-refresh","expiresIn":"3600"}"#
                return (Self.makeHTTPResponse(url: url, statusCode: 200), Data(body.utf8))
            }
            throw URLError(.badURL)
        }

        let token = try await authClient.validIDToken(forceRefresh: false)

        XCTAssertEqual(token, "fresh-anon-id")
        XCTAssertEqual(tokenStore.clearCount, 1)
        XCTAssertEqual(tokenStore.load()?.refreshToken, "fresh-anon-refresh")
        let signUpCalls = MockURLProtocol.recordedRequests.filter { $0.url?.host == "identitytoolkit.googleapis.com" }
        XCTAssertEqual(signUpCalls.count, 1)
    }

    @MainActor
    func testOfflineCacheStartupWithoutNetworkAccess() async throws {
        let cacheURL = FileManager.default.temporaryDirectory.appendingPathComponent("offline-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: cacheURL) }

        let syncedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let cachedItems = [
            GroceryItem(id: "1", name: "Bread", isCompleted: false, order: 1),
            GroceryItem(id: "2", name: "Eggs", isCompleted: true, order: 2)
        ]
        let snapshot = CacheSnapshot(items: cachedItems, lastSynced: syncedAt, pending: [])
        try JSONEncoder().encode(snapshot).write(to: cacheURL)

        let tokenStore = InMemoryTokenStore()
        let session = MockURLProtocol.makeSession()
        let authClient = FirebaseAuthClient(apiKey: "test-key", session: session, store: tokenStore)

        MockURLProtocol.configure { _ in
            throw URLError(.notConnectedToInternet)
        }

        let vm = GroceryViewModel(storeURL: cacheURL, autoFetch: false, urlSession: session, tokenProvider: authClient)
        // Cache loads synchronously without network access
        XCTAssertEqual(vm.items.count, 2)
        XCTAssertEqual(vm.items.first?.name, "Bread")
        XCTAssertEqual(vm.lastSynced, syncedAt)
        XCTAssertTrue(MockURLProtocol.recordedRequests.isEmpty)

        // Attempting to sync offline results in offline .error (not .authError) and preserves cached items
        await vm.fetchItemsAndWait()
        XCTAssertEqual(vm.items.count, 2)
        guard case .error = vm.fetchStatus else {
            return XCTFail("Expected network .error while offline, got \(vm.fetchStatus)")
        }

        let presentation = SyncStatusPresentation(fetchStatus: vm.fetchStatus, lastSynced: vm.lastSynced)
        XCTAssertEqual(presentation.icon, "wifi.slash")
        XCTAssertTrue(presentation.text.hasPrefix("Offline"))
    }
}
