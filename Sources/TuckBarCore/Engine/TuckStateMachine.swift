import Foundation
import CoreGraphics

public enum TuckLayoutPolicy {
    public static let expandedToggleLength: CGFloat = 24
    public static let iconHitZoneWidth: CGFloat = 28
    /// Compensates for macOS status item padding (6 pt window chrome + 8 pt right margin)
    /// so the collapsed item stops flush at the notch edge without being evicted by WindowServer.
    public static let notchSafetyPadding: CGFloat = 14
    /// Safe left margin reserved for active application menus on non-notched displays.
    public static let nonNotchedMenuReserve: CGFloat = 380

    public static func leftBoundary(screenFrame: CGRect, auxiliaryTopRightArea: CGRect?) -> CGFloat {
        if let topRight = auxiliaryTopRightArea, topRight.width > 0 {
            return topRight.minX
        }
        return screenFrame.minX + nonNotchedMenuReserve
    }

    /// Computes the exact width for the single status item to fill from the notch (or left menu boundary)
    /// up to its own right edge, pushing every icon to its left out of the visible menu bar.
    public static func collapsedLength(
        itemMaxX: CGFloat,
        screenFrame: CGRect,
        auxiliaryTopRightArea: CGRect?
    ) -> CGFloat {
        let boundary = leftBoundary(screenFrame: screenFrame, auxiliaryTopRightArea: auxiliaryTopRightArea)
        let available = itemMaxX - boundary - notchSafetyPadding
        return max(expandedToggleLength, floor(available))
    }

    /// Computes an updated collapsed width if surrounding icons shifted the collapsed item's left edge.
    /// Returns `nil` when drift is within tolerance to avoid layout oscillation.
    public static func adjustedCollapsedLength(
        currentLength: CGFloat,
        currentMinX: CGFloat,
        screenFrame: CGRect,
        auxiliaryTopRightArea: CGRect?,
        tolerance: CGFloat = 4
    ) -> CGFloat? {
        let boundary = leftBoundary(screenFrame: screenFrame, auxiliaryTopRightArea: auxiliaryTopRightArea)
        let drift = currentMinX - boundary
        guard abs(drift) > tolerance else { return nil }
        let adjusted = max(expandedToggleLength, floor(currentLength + drift))
        guard abs(adjusted - currentLength) > 1 else { return nil }
        return adjusted
    }
}
