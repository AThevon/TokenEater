import Foundation

enum WatcherDisplayMode: String, CaseIterable {
    case branchPriority
    case projectAndBranch
    case sessionTitle

    var label: String {
        switch self {
        case .branchPriority: return String(localized: "settings.watchers.display.branchPriority")
        case .projectAndBranch: return String(localized: "settings.watchers.display.projectAndBranch")
        case .sessionTitle: return String(localized: "settings.watchers.display.sessionTitle")
        }
    }
}
