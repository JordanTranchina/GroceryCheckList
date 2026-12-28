import SwiftUI

/// The last change that the user can take back, and the short text the banner shows.
struct UndoAction: Equatable {
    enum Kind: Equatable {
        case toggle(previous: Bool)
        case move(previousOrder: Int)
    }
    let id = UUID()
    let itemId: String
    let kind: Kind
    let message: String
}

/// A small Undo pill. It sits at the bottom of the screen and stays in the bottom fourth,
/// also on the smallest watch.
struct UndoBanner: View {
    let message: String
    let onUndo: () -> Void

    var body: some View {
        Button(action: onUndo) {
            HStack(spacing: 6) {
                Text(message)
                    .foregroundStyle(.white)
                Text("Undo")
                    .fontWeight(.semibold)
                    // The app has no accent color set, so accentColor draws gray here. Green matches the check-off color.
                    .foregroundStyle(Color.green)
            }
            .font(.system(size: 13))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color(white: 0.24)))
            .overlay(Capsule().stroke(Color(white: 0.4), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .frame(maxHeight: 32)
        .padding(.bottom, 4)
        .accessibilityLabel("\(message). Undo")
    }
}
