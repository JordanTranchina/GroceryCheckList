import SwiftUI
import WatchKit

/// Swipe distances for the watch row. Change them here to tune the feel.
enum SwipeTuning {
    /// The finger must move this far before the row moves, so a scroll never starts a swipe.
    static let startDistance: CGFloat = 12
    /// Release past this distance to commit. The color shows only once the row is past it.
    static let commitPoint: CGFloat = 60
    /// How much the row follows the finger past the commit point (rubber band).
    static let overshoot: CGFloat = 0.35
}

struct GroceryItemRow: View {
    let item: GroceryItem
    let onToggle: (GroceryItem) -> Void
    let onMoveToBottom: (GroceryItem) -> Void
    
    @State private var offset: CGFloat = 0
    @State private var isCompleting = false
    /// nil until the drag picks a direction; false means a vertical move, which the row ignores.
    @State private var isHorizontal: Bool?

    static let iconWidth: CGFloat = 24
    static let cornerRadius: CGFloat = 12
    // Opaque row color, close to the system list platter. The row must be opaque so the
    // action color shows only in the strip the row uncovers, not through the text.
    static let rowColor = Color(red: 0.13, green: 0.13, blue: 0.14)

    private var isPastCommit: Bool { abs(offset) >= SwipeTuning.commitPoint }
    
    var body: some View {
        ZStack {
            // Background layer: gray while the swipe is short, the action color once release will commit.
            if offset != 0 {
                ZStack(alignment: offset > 0 ? .leading : .trailing) {
                    isPastCommit ? (offset > 0 ? Color.green : Color.blue) : Color(white: 0.35)
                    Image(systemName: offset > 0 ? "checkmark" : "arrow.down.to.line")
                        .font(.title3)
                        .foregroundColor(.white)
                        .frame(width: Self.iconWidth)
                        .scaleEffect(isPastCommit ? 1.1 : 0.75)
                        .padding(.horizontal, 12)
                }
                .animation(.easeOut(duration: 0.12), value: isPastCommit)
            }

            // Content Layer
            HStack {
                Image(systemName: item.isCompleted ? "checkmark.square.fill" : "square")
                    .foregroundStyle(item.isCompleted ? .gray : Color.accentColor)

                Text(item.name)
                    .strikethrough(item.isCompleted)
                    .foregroundStyle(item.isCompleted ? .gray : .primary)
                Spacer()
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            // Fill the full row height so the action color never shows above or below the row.
            .frame(maxHeight: .infinity)
            .background(isCompleting ? Color.green : Self.rowColor)
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
            .contentShape(Rectangle())
            // A tap anywhere on the row, checkbox included, still checks the item off.
            .onTapGesture {
                if !item.isCompleted {
                    withAnimation {
                        isCompleting = true
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        onToggle(item)
                        isCompleting = false
                    }
                } else {
                     onToggle(item)
                }
            }
            .offset(x: offset)
            .gesture(
                DragGesture(minimumDistance: SwipeTuning.startDistance)
                    .onChanged { gesture in
                        let dx = gesture.translation.width
                        let dy = gesture.translation.height
                        if isHorizontal == nil {
                            isHorizontal = abs(dx) > abs(dy) * 1.5
                        }
                        guard isHorizontal == true else { return }

                        // Measure from where the swipe started, so the row does not jump by startDistance.
                        let travel = max(0, abs(dx) - SwipeTuning.startDistance)
                        let commit = SwipeTuning.commitPoint
                        let distance = travel > commit ? commit + (travel - commit) * SwipeTuning.overshoot : travel
                        let newOffset = dx < 0 ? -distance : distance

                        if (abs(offset) >= commit) != (abs(newOffset) >= commit) {
                            WKInterfaceDevice.current().play(.click)
                        }
                        offset = newOffset
                    }
                    .onEnded { _ in
                        defer { isHorizontal = nil }
                        guard isPastCommit else {
                            withAnimation(.spring()) { offset = 0 }
                            return
                        }
                        // Slide the row off, then do the action, so the row does not spring back first.
                        let toRight = offset > 0
                        withAnimation(.easeIn(duration: 0.18)) { offset = toRight ? 220 : -220 }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                            if toRight { onToggle(item) } else { onMoveToBottom(item) }
                            offset = 0
                        }
                    }
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
        // The row draws its own background, so the list platter must not show behind it.
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
    }
}

nonisolated struct SyncStatusPresentation {
    let fetchStatus: FetchStatus
    let lastSynced: Date?

    var icon: String {
        switch fetchStatus {
        case .idle:            return "clock"
        case .loading:         return "arrow.trianglehead.clockwise"
        case .loaded:          return "checkmark.circle.fill"
        case .authError:       return "exclamationmark.triangle.fill"
        case .error:           return lastSynced == nil ? "exclamationmark.triangle.fill" : "wifi.slash"
        }
    }

    var color: Color {
        switch fetchStatus {
        case .idle, .loading:  return .gray
        case .loaded:          return .green
        case .authError:       return .red
        case .error:           return lastSynced == nil ? .red : .orange
        }
    }

    var text: String {
        switch fetchStatus {
        case .idle:            return "Not started"
        case .loading:         return "Loading…"
        case .loaded(let n):   return "✓ \(n) items loaded — tap to refresh"
        case .authError(let msg):
            return "Sign-in error: \(msg)"
        case .error(let msg):
            guard let synced = lastSynced else { return msg }
            return "Offline — showing list from \(synced.formatted(date: .omitted, time: .shortened))"
        }
    }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var viewModel = GroceryViewModel()
    
    var body: some View {
        Group {
            if #available(watchOS 9.0, *) {
                NavigationStack {
                    contentList
                        .navigationTitle("Groceries")
                }
            } else {
                NavigationView {
                    contentList
                        .navigationTitle("Groceries")
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let action = viewModel.undoAction {
                UndoBanner(message: action.message, onUndo: viewModel.undo)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    // Sit in the bottom corner area, below the safe area, so the banner stays low on the screen.
                    .ignoresSafeArea(edges: .bottom)
            }
        }
        .animation(.easeOut(duration: 0.2), value: viewModel.undoAction)
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                viewModel.fetchItems()
            }
        }
    }
    
    private var statusPresentation: SyncStatusPresentation {
        SyncStatusPresentation(fetchStatus: viewModel.fetchStatus, lastSynced: viewModel.lastSynced)
    }

    var statusIcon: String { statusPresentation.icon }
    var statusColor: Color { statusPresentation.color }
    var statusText: String { statusPresentation.text }

    var pendingText: String? {
        let n = viewModel.pendingChanges.count
        return n == 0 ? nil : "\(n) change\(n == 1 ? "" : "s") waiting to sync"
    }
    
    @ViewBuilder
    var contentList: some View {
        List {
            Section(header: Text("To Buy")) {
                ForEach(viewModel.activeItems) { item in
                    GroceryItemRow(
                        item: item,
                        onToggle: viewModel.toggleCompletion,
                        onMoveToBottom: viewModel.moveToBottom
                    )
                }
                .onMove(perform: viewModel.moveItem)
            }

            // Debug status row — shows loading/error/count on the Watch screen
            Section {
                Button(action: { viewModel.fetchItems() }) {
                    VStack(alignment: .leading) {
                    HStack {
                        Image(systemName: statusIcon)
                            .foregroundColor(statusColor)
                        Text(statusText)
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(3)
                    }
                    if let pendingText = pendingText {
                        Text(pendingText)
                            .font(.system(size: 10))
                            .foregroundColor(.orange)
                    }
                    }
                }
            }
            
            if !viewModel.completedItems.isEmpty {
                Section(header: Text("Completed")) {
                    ForEach(viewModel.completedItems) { item in
                        GroceryItemRow(
                            item: item,
                            onToggle: viewModel.toggleCompletion,
                            onMoveToBottom: viewModel.moveToBottom
                        )
                    }
                }
            }
        }
        .toolbar {
             // ToolbarItem(placement: .primaryAction) {
             //    EditButton()
             // }
        }
    }
}

#Preview {
    ContentView()
}
