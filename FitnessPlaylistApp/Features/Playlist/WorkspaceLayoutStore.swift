import SwiftUI
import Combine

@MainActor
final class WorkspaceLayoutStore: ObservableObject {
    static let defaultSidebarWidth: CGFloat = 300
    static let sidebarWidthRange: ClosedRange<CGFloat> = 200...520
    static let sidebarWidthKey = "workspace.sidebarWidth"

    static let defaultTopBandHeight: CGFloat = 120
    static let topBandHeightRange: ClosedRange<CGFloat> = 104...280
    static let topBandHeightKey = "workspace.topBandHeight"

    private let defaults: UserDefaults

    @Published var sidebarWidth: CGFloat {
        didSet {
            let clamped = Self.clampSidebarWidth(sidebarWidth)
            if clamped != sidebarWidth {
                sidebarWidth = clamped
            } else {
                defaults.set(Double(sidebarWidth), forKey: Self.sidebarWidthKey)
            }
        }
    }

    @Published var topBandHeight: CGFloat {
        didSet {
            let clamped = Self.clampTopBandHeight(topBandHeight)
            if clamped != topBandHeight {
                topBandHeight = clamped
            } else {
                defaults.set(Double(topBandHeight), forKey: Self.topBandHeightKey)
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let storedSidebar = (defaults.object(forKey: Self.sidebarWidthKey) as? Double)
            .map { CGFloat($0) } ?? Self.defaultSidebarWidth
        let storedTop = (defaults.object(forKey: Self.topBandHeightKey) as? Double)
            .map { CGFloat($0) } ?? Self.defaultTopBandHeight
        self.sidebarWidth = Self.clampSidebarWidth(storedSidebar)
        self.topBandHeight = Self.clampTopBandHeight(storedTop)
    }

    static func clampSidebarWidth(_ width: CGFloat) -> CGFloat {
        guard width.isFinite else { return defaultSidebarWidth }
        return min(max(width, sidebarWidthRange.lowerBound), sidebarWidthRange.upperBound)
    }

    static func clampTopBandHeight(_ height: CGFloat) -> CGFloat {
        guard height.isFinite else { return defaultTopBandHeight }
        return min(max(height, topBandHeightRange.lowerBound), topBandHeightRange.upperBound)
    }
}
