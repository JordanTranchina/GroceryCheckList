import Foundation
import Combine
import SwiftUI

nonisolated enum FetchStatus: Equatable, Sendable {
    case idle
    case loading
    case loaded(count: Int)
    case error(String)
    case authError(String)
}

class GroceryViewModel: ObservableObject {
    @Published var items: [GroceryItem] = []
    @Published var fetchStatus: FetchStatus = .idle

    // Project ID and API key loaded from GoogleService-Info.plist (with constant fallbacks)
    private let projectId: String
    private let collectionName = "groceries"
    private let apiKey: String
    private let urlSession: URLSession
    private let tokenProvider: any FirebaseTokenProviding

    private var isFetching = false

    // Offline support: the last fetched list and unsent changes stay on the watch.
    @Published var lastSynced: Date?
    @Published private(set) var pendingChanges: [PendingChange] = []
    /// The last change that the Undo banner can take back. Cleared after `undoDuration`.
    @Published private(set) var undoAction: UndoAction?
    static let undoDuration: TimeInterval = 4
    private let storeURL: URL?

    init(
        storeURL: URL? = GroceryViewModel.defaultStoreURL,
        autoFetch: Bool = true,
        urlSession: URLSession = .shared,
        tokenProvider: (any FirebaseTokenProviding)? = nil
    ) {
        let config = FirebaseConfig.load()
        self.projectId = config.projectId
        self.apiKey = config.apiKey
        self.urlSession = urlSession
        self.tokenProvider = tokenProvider ?? FirebaseAuthClient(apiKey: config.apiKey, session: urlSession)
        self.storeURL = storeURL
        loadCache()
        if autoFetch {
            fetchItems()
        }
    }

    static var defaultStoreURL: URL? {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        return dir?.appendingPathComponent("grocery-cache.json")
    }

    // MARK: - Local cache

    func loadCache() {
        guard let url = storeURL,
              let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(CacheSnapshot.self, from: data) else { return }
        items = snapshot.items
        lastSynced = snapshot.lastSynced
        pendingChanges = snapshot.pending
    }

    func saveCache() {
        guard let url = storeURL else { return }
        let snapshot = CacheSnapshot(items: items, lastSynced: lastSynced, pending: pendingChanges)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
        } catch {
            print("Cache save error: \(error)")
        }
    }

    // MARK: - Authenticated Firestore requests

    private enum RequestFailure: Error {
        case network(Error)
        case auth(String)
    }

    private func acquireToken(forceRefresh: Bool) async -> Result<String, RequestFailure> {
        do {
            let token = try await tokenProvider.validIDToken(forceRefresh: forceRefresh)
            return .success(token)
        } catch let authError as FirebaseAuthError {
            switch authError {
            case .network(let underlying):
                return .failure(.network(underlying))
            case .authFailed(let message), .invalidResponse(let message):
                return .failure(.auth(message))
            }
        } catch {
            return .failure(.network(error))
        }
    }

    private func executeRequest(_ request: URLRequest, bearerToken: String) async -> Result<(Data, HTTPURLResponse), RequestFailure> {
        var authorizedRequest = request
        authorizedRequest.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")

        do {
            let (data, response) = try await urlSession.data(for: authorizedRequest)
            guard let httpResponse = response as? HTTPURLResponse else {
                return .failure(.network(URLError(.badServerResponse)))
            }
            return .success((data, httpResponse))
        } catch {
            return .failure(.network(error))
        }
    }

    private func performAuthenticatedRequest(_ request: URLRequest) async -> Result<(Data, HTTPURLResponse), RequestFailure> {
        let initialToken: String
        switch await acquireToken(forceRefresh: false) {
        case .success(let token):
            initialToken = token
        case .failure(let failure):
            return .failure(failure)
        }

        let firstResult = await executeRequest(request, bearerToken: initialToken)
        guard case .success((_, let firstResponse)) = firstResult,
              firstResponse.statusCode == 401 || firstResponse.statusCode == 403 else {
            return firstResult
        }

        // Force one token refresh and retry the request once on HTTP 401/403.
        let refreshedToken: String
        switch await acquireToken(forceRefresh: true) {
        case .success(let token):
            refreshedToken = token
        case .failure(let failure):
            return .failure(failure)
        }

        let retryResult = await executeRequest(request, bearerToken: refreshedToken)
        if case .success((let retryData, let retryResponse)) = retryResult,
           retryResponse.statusCode == 401 || retryResponse.statusCode == 403 {
            let body = String(data: retryData, encoding: .utf8) ?? ""
            let suffix = body.isEmpty ? "" : ": \(body.prefix(120))"
            return .failure(.auth("HTTP \(retryResponse.statusCode)\(suffix)"))
        }
        return retryResult
    }

    // MARK: - Pending change queue

    func enqueue(_ change: PendingChange) {
        // Keep only the newest change for each item and field.
        pendingChanges.removeAll { $0.itemId == change.itemId && $0.field == change.field }
        pendingChanges.append(change)
        saveCache()
        flushPending()
    }

    /// Applies unsent changes on top of a fresh server list, so offline edits are not lost.
    func applyPending(to fetched: [GroceryItem]) -> [GroceryItem] {
        var result = fetched
        for change in pendingChanges {
            guard let i = result.firstIndex(where: { $0.id == change.itemId }) else { continue }
            switch change.field {
            case .isCompleted: result[i].isCompleted = change.boolValue ?? result[i].isCompleted
            case .order: result[i].order = change.intValue ?? result[i].order
            }
        }
        return result
    }

    func flushPending() {
        guard !pendingChanges.isEmpty else { return }
        Task {
            await flushPendingAndWait()
        }
    }

    func flushPendingAndWait() async {
        let changes = pendingChanges
        guard !changes.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for change in changes {
                group.addTask { @MainActor in
                    await self.send(change)
                }
            }
        }
    }

    private func send(_ change: PendingChange) async {
        let field = change.field.rawValue
        let urlString = "https://firestore.googleapis.com/v1/projects/\(projectId)/databases/(default)/documents/\(collectionName)/\(change.itemId)?updateMask.fieldPaths=\(field)&key=\(apiKey)"
        guard let url = URL(string: urlString) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let value: [String: Any]
        switch change.field {
        case .isCompleted: value = ["booleanValue": change.boolValue ?? false]
        case .order: value = ["integerValue": "\(change.intValue ?? 0)"]
        }
        guard let body = try? JSONSerialization.data(withJSONObject: ["fields": [field: value]]) else {
            return
        }
        request.httpBody = body

        switch await performAuthenticatedRequest(request) {
        case .success((_, let response)):
            if (200..<300).contains(response.statusCode) {
                pendingChanges.removeAll { $0 == change }
                saveCache()
            } else {
                print("Sync error: HTTP \(response.statusCode)")
            }
        case .failure(.auth(let message)):
            print("Sync auth error: \(message)")
            fetchStatus = .authError(message)
        case .failure(.network(let error)):
            print("Sync error: \(error)")
        }
    }

    func fetchItems() {
        guard !isFetching else { return }
        isFetching = true
        fetchStatus = .loading
        Task {
            await runFetch()
        }
    }

    func fetchItemsAndWait() async {
        guard !isFetching else { return }
        isFetching = true
        fetchStatus = .loading
        await runFetch()
    }

    private func runFetch() async {
        defer { isFetching = false }
        flushPending()

        let urlString = "https://firestore.googleapis.com/v1/projects/\(projectId)/databases/(default)/documents/\(collectionName)?key=\(apiKey)"
        guard let url = URL(string: urlString) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        switch await performAuthenticatedRequest(request) {
        case .failure(.network(let error)):
            let msg = error.localizedDescription
            print("Network error: \(msg)")
            fetchStatus = .error("Network: \(msg)")
        case .failure(.auth(let message)):
            print("Auth error: \(message)")
            fetchStatus = .authError(message)
        case .success((let data, let httpResponse)):
            let httpStatus = httpResponse.statusCode
            guard httpStatus == 200 else {
                let body = String(data: data, encoding: .utf8) ?? "(no body)"
                let msg = "HTTP \(httpStatus): \(body.prefix(120))"
                print("Bad response: \(msg)")
                // Don't show confusing 429 parsing errors if it still happens, just show rate limit message
                let errorMsg = httpStatus == 429 ? "Rate limit reached. Trying again soon." : msg
                fetchStatus = .error(errorMsg)
                return
            }

            do {
                let result = try JSONDecoder().decode(FirestoreResponse.self, from: data)
                let decoded = (result.documents ?? []).compactMap { $0.toGroceryItem() }
                items = applyPending(to: decoded)
                lastSynced = Date()
                fetchStatus = .loaded(count: decoded.count)
                saveCache()
            } catch {
                let msg = "Decode: \(error)"
                print(msg)
                fetchStatus = .error(msg)
            }
        }
    }
    
    var activeItems: [GroceryItem] {
        items.filter { !$0.isCompleted }.sorted { $0.order < $1.order }
    }
    
    var completedItems: [GroceryItem] {
        items.filter { $0.isCompleted }.sorted { $0.order < $1.order }
    }
    
    func toggleCompletion(item: GroceryItem) {
        guard let id = item.id else { return }
        
        // Optimistic update
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].isCompleted.toggle()
        }
        
        enqueue(PendingChange(itemId: id, field: .isCompleted, boolValue: !item.isCompleted))
        offerUndo(UndoAction(itemId: id, kind: .toggle(previous: item.isCompleted),
                             message: item.isCompleted ? "Unchecked" : "Checked"))
    }
    
    func offerUndo(_ action: UndoAction) {
        undoAction = action
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.undoDuration) { [weak self] in
            if self?.undoAction?.id == action.id { self?.undoAction = nil }
        }
    }

    /// Takes back the last change. The reverse change goes through the same offline queue.
    func undo() {
        guard let action = undoAction,
              let index = items.firstIndex(where: { $0.id == action.itemId }) else { return }
        undoAction = nil
        switch action.kind {
        case .toggle(let previous):
            items[index].isCompleted = previous
            enqueue(PendingChange(itemId: action.itemId, field: .isCompleted, boolValue: previous))
        case .move(let previousOrder):
            items[index].order = previousOrder
            enqueue(PendingChange(itemId: action.itemId, field: .order, intValue: previousOrder))
        }
    }

    func moveItem(from source: IndexSet, to destination: Int) {
        print("Reordering via REST not implemented yet")
    }
    
    func moveToBottom(item: GroceryItem) {
        // 1. Calculate new max order
        let currentMaxOrder = items.map { $0.order }.max() ?? 0
        let newOrder = currentMaxOrder + 1
        
        guard let id = item.id, let index = items.firstIndex(where: { $0.id == id }) else { return }
        
        let previousOrder = items[index].order

        // 2. Optimistic update
        items[index].order = newOrder
        offerUndo(UndoAction(itemId: id, kind: .move(previousOrder: previousOrder), message: "Moved"))
        
        // 3. Save on the watch and send to Firestore (queued while offline)
        enqueue(PendingChange(itemId: id, field: .order, intValue: newOrder))
    }
}

nonisolated struct PendingChange: Codable, Equatable, Sendable {
    enum Field: String, Codable, Sendable { case isCompleted, order }
    let itemId: String
    let field: Field
    var boolValue: Bool? = nil
    var intValue: Int? = nil
}

nonisolated struct CacheSnapshot: Codable, Sendable {
    let items: [GroceryItem]
    let lastSynced: Date?
    let pending: [PendingChange]
}

// REST API Helper Models
nonisolated struct FirestoreResponse: Decodable {
    let documents: [FirestoreDocument]?
}

nonisolated struct FirestoreDocument: Decodable {
    let name: String // Full path: projects/.../databases/.../documents/groceries/ID
    let fields: FirestoreFields
    
    func toGroceryItem() -> GroceryItem? {
        // Extract ID from the full path name
        let id = name.components(separatedBy: "/").last
        
        // Parse fields
        // Note: Firestore REST returns types like { "stringValue": "Milk" }
        let nameValue = fields.name.stringValue
        let isCompletedValue = fields.isCompleted.booleanValue
        let orderValue = Int(fields.order.integerValue ?? "0") ?? 0
        
        // Use current date for simplicity if createdAt is missing or complex to parse
        return GroceryItem(id: id, name: nameValue, isCompleted: isCompletedValue, order: orderValue, createdAt: Date())
    }
}

nonisolated struct FirestoreFields: Decodable {
    let name: StringValue
    let isCompleted: BooleanValue
    let order: IntegerValue
    
    struct StringValue: Decodable { let stringValue: String }
    struct BooleanValue: Decodable { let booleanValue: Bool }
    struct IntegerValue: Decodable { let integerValue: String? } // Firestore integers are strings in JSON
}
