import Core
import SwiftUI

// Filled in by later milestones.
struct BoardView: View {
    var body: some View { ContentUnavailableView("Доска", systemImage: "rectangle.split.3x1") }
}

struct AgentTaskSection: View {
    let task: TaskItem
    var body: some View { EmptyView() }
}

struct AgentMenuItems: View {
    let ids: [String]
    var body: some View { EmptyView() }
}
