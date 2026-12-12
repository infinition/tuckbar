import Foundation
import CoreGraphics

public enum TuckLayoutPolicy {
    public static let collapsedSeparatorLength: CGFloat = 10_000
    public static let expandedDividerVisibleLength: CGFloat = 16
    public static let expandedDividerMinimalLength: CGFloat = 10
    public static let toggleItemLength: CGFloat = 24

    public static func separatorLength(isCollapsed: Bool, showDividerWhenExpanded: Bool) -> CGFloat {
        if isCollapsed {
            return collapsedSeparatorLength
        }
        return showDividerWhenExpanded ? expandedDividerVisibleLength : expandedDividerMinimalLength
    }

    /// Prevents self-lockout if the user accidentally Command-dragged the separator
    /// to the right of the main toggle icon.
    public static func canSafelyCollapse(separatorMinX: CGFloat?, toggleMinX: CGFloat?) -> Bool {
        guard let sepX = separatorMinX, let togX = toggleMinX else {
            return true
        }
        // When both items are visible on screen, separator must sit strictly to the left of toggle.
        return sepX < togX
    }
}
