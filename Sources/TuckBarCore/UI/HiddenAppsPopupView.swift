import AppKit
import SwiftUI

public struct HiddenAppItem: Identifiable, Equatable, Sendable {
    public var id: String { bundleID }
    public let bundleID: String
    public let displayName: String
    public let badgeLabel: String?

    public init(bundleID: String, displayName: String, badgeLabel: String? = nil) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.badgeLabel = badgeLabel
    }
}

public enum PopupDragEvent {
    case started(item: HiddenAppItem, screenPoint: CGPoint)
    case moved(screenPoint: CGPoint, isOutsidePopup: Bool)
    case ended(item: HiddenAppItem, isOutsidePopup: Bool)
}

/// AppKit hit view layered over a SwiftUI item to cleanly support left-click, right-click,
/// native tooltips, and drag-out-to-unhide gestures inside a non-activating panel.
private struct DualClickSurface: NSViewRepresentable {
    let item: HiddenAppItem
    let tooltip: String
    let onHoverChange: (Bool) -> Void
    let onDraggingChange: (Bool) -> Void
    let onClick: (_ isRightClick: Bool) -> Void
    let onDragEvent: (PopupDragEvent) -> Void

    func makeNSView(context: Context) -> DualClickNSView {
        let view = DualClickNSView()
        view.item = item
        view.toolTip = tooltip
        view.onHoverChange = onHoverChange
        view.onDraggingChange = onDraggingChange
        view.onClick = onClick
        view.onDragEvent = onDragEvent
        return view
    }

    func updateNSView(_ nsView: DualClickNSView, context: Context) {
        nsView.item = item
        nsView.toolTip = tooltip
        nsView.onHoverChange = onHoverChange
        nsView.onDraggingChange = onDraggingChange
        nsView.onClick = onClick
        nsView.onDragEvent = onDragEvent
    }
}

private final class DualClickNSView: NSView {
    private static let dragThreshold: CGFloat = 10

    var item: HiddenAppItem?
    var onHoverChange: ((Bool) -> Void)?
    var onDraggingChange: ((Bool) -> Void)?
    var onClick: ((Bool) -> Void)?
    var onDragEvent: ((PopupDragEvent) -> Void)?

    private var trackingArea: NSTrackingArea?
    private var isLeftPressed = false
    private var isDragging = false
    private var mouseDownScreenPoint: CGPoint = .zero

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        nil
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChange?(false)
    }

    override func mouseDown(with event: NSEvent) {
        isLeftPressed = true
        isDragging = false
        mouseDownScreenPoint = NSEvent.mouseLocation
    }

    override func mouseDragged(with event: NSEvent) {
        guard isLeftPressed, let item else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - mouseDownScreenPoint.x
        let dy = current.y - mouseDownScreenPoint.y
        let distance = hypot(dx, dy)

        if !isDragging && distance >= Self.dragThreshold {
            isDragging = true
            onDraggingChange?(true)
            onDragEvent?(.started(item: item, screenPoint: current))
        }

        if isDragging {
            let outside = isScreenPointOutsidePopup(current)
            onDragEvent?(.moved(screenPoint: current, isOutsidePopup: outside))
        }
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isLeftPressed
        let wasDragging = isDragging
        isLeftPressed = false
        isDragging = false
        guard wasPressed else { return }

        if wasDragging {
            onDraggingChange?(false)
            if let item {
                let current = NSEvent.mouseLocation
                let outside = isScreenPointOutsidePopup(current)
                onDragEvent?(.ended(item: item, isOutsidePopup: outside))
            }
            return
        }

        let local = convert(event.locationInWindow, from: nil)
        guard bounds.contains(local) else { return }
        let isRight = event.modifierFlags.contains(.control)
        onClick?(isRight)
    }

    override func rightMouseDown(with event: NSEvent) {
        onClick?(true)
    }

    override func rightMouseUp(with event: NSEvent) {
        // Triggered on rightMouseDown so context menus open immediately.
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    private func isScreenPointOutsidePopup(_ point: CGPoint) -> Bool {
        guard let panelFrame = window?.frame else { return false }
        return !panelFrame.insetBy(dx: -8, dy: -8).contains(point)
    }
}

/// Thaw-style horizontal floating popup bar displaying tucked app icons.
public struct HiddenAppsPopupBarView: View {
    let items: [HiddenAppItem]
    let showBadges: Bool
    let maxBarWidth: CGFloat
    let onSelectApp: (_ bundleID: String, _ isRightClick: Bool) -> Void
    let onExpandInline: () -> Void
    let onDragEvent: (PopupDragEvent) -> Void
    @ObservedObject var l10n: L10n = .shared

    public init(
        items: [HiddenAppItem],
        showBadges: Bool,
        maxBarWidth: CGFloat = 540,
        onSelectApp: @escaping (_ bundleID: String, _ isRightClick: Bool) -> Void,
        onExpandInline: @escaping () -> Void,
        onDragEvent: @escaping (PopupDragEvent) -> Void = { _ in }
    ) {
        self.items = items
        self.showBadges = showBadges
        self.maxBarWidth = maxBarWidth
        self.onSelectApp = onSelectApp
        self.onExpandInline = onExpandInline
        self.onDragEvent = onDragEvent
    }

    public var body: some View {
        HStack(spacing: 4) {
            if items.isEmpty {
                Text(l10n.t("popup.empty"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
            } else {
                let rowContent = HStack(spacing: 3) {
                    ForEach(items) { item in
                        PopupBarIconCell(
                            item: item,
                            showBadge: showBadges,
                            tooltip: tooltipText(for: item),
                            onSelect: { isRight in
                                onSelectApp(item.bundleID, isRight)
                            },
                            onDragEvent: onDragEvent
                        )
                    }
                }

                if estimatedContentWidth > maxBarWidth {
                    ScrollView(.horizontal, showsIndicators: false) {
                        rowContent
                    }
                    .frame(maxWidth: maxBarWidth)
                } else {
                    rowContent
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(height: 38)
    }

    private var estimatedContentWidth: CGFloat {
        CGFloat(items.count) * 33 + 16
    }

    private func tooltipText(for item: HiddenAppItem) -> String {
        if showBadges, let badge = item.badgeLabel, !badge.isEmpty {
            return l10n.t("popup.badge_tooltip", ["app": item.displayName, "badge": badge])
        }
        return item.displayName
    }
}

private struct PopupBarIconCell: View {
    let item: HiddenAppItem
    let showBadge: Bool
    let tooltip: String
    let onSelect: (_ isRightClick: Bool) -> Void
    let onDragEvent: (PopupDragEvent) -> Void

    @State private var isHovered = false
    @State private var isBeingDragged = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Image(nsImage: MenuBarVisibilityBridge.appIcon(for: item.bundleID))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 20, height: 20)
                .frame(width: 30, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(isHovered ? Color.primary.opacity(0.14) : Color.clear)
                )

            if showBadge, let badge = item.badgeLabel, !badge.isEmpty {
                NotificationBadgePill(label: badge, compact: true)
                    .offset(x: 1, y: 1)
            }
        }
        .opacity(isBeingDragged ? 0.30 : 1.0)
        .overlay(
            DualClickSurface(
                item: item,
                tooltip: tooltip,
                onHoverChange: { hovered in
                    withAnimation(.easeOut(duration: 0.10)) {
                        isHovered = hovered
                    }
                },
                onDraggingChange: { dragging in
                    withAnimation(.easeOut(duration: 0.12)) {
                        isBeingDragged = dragging
                    }
                },
                onClick: onSelect,
                onDragEvent: onDragEvent
            )
        )
        .accessibilityLabel(tooltip)
    }
}

/// Vertical floating popup list displaying each tucked app with its icon, name, and optional badge.
public struct HiddenAppsPopupListView: View {
    let items: [HiddenAppItem]
    let showBadges: Bool
    let onSelectApp: (_ bundleID: String, _ isRightClick: Bool) -> Void
    let onExpandInline: () -> Void
    let onDragEvent: (PopupDragEvent) -> Void
    @ObservedObject var l10n: L10n = .shared

    public init(
        items: [HiddenAppItem],
        showBadges: Bool,
        onSelectApp: @escaping (_ bundleID: String, _ isRightClick: Bool) -> Void,
        onExpandInline: @escaping () -> Void,
        onDragEvent: @escaping (PopupDragEvent) -> Void = { _ in }
    ) {
        self.items = items
        self.showBadges = showBadges
        self.onSelectApp = onSelectApp
        self.onExpandInline = onExpandInline
        self.onDragEvent = onDragEvent
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(l10n.t("popup.title"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                if !items.isEmpty {
                    Text("\(items.count)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }

                Spacer()

                Button(action: onExpandInline) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(l10n.t("popup.expand_in_bar"))
            }
            .padding(.horizontal, 6)
            .padding(.top, 2)

            if items.isEmpty {
                Text(l10n.t("popup.empty"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 14)
            } else {
                let listContent = VStack(spacing: 2) {
                    ForEach(items) { item in
                        PopupListRowCell(
                            item: item,
                            showBadge: showBadges,
                            tooltip: tooltipText(for: item),
                            onSelect: { isRight in
                                onSelectApp(item.bundleID, isRight)
                            },
                            onDragEvent: onDragEvent
                        )
                    }
                }

                if items.count > 9 {
                    ScrollView(.vertical, showsIndicators: true) {
                        listContent
                    }
                    .frame(maxHeight: 300)
                } else {
                    listContent
                }
            }
        }
        .padding(8)
        .frame(width: 248)
    }

    private func tooltipText(for item: HiddenAppItem) -> String {
        if showBadges, let badge = item.badgeLabel, !badge.isEmpty {
            return l10n.t("popup.badge_tooltip", ["app": item.displayName, "badge": badge])
        }
        return item.displayName
    }
}

private struct PopupListRowCell: View {
    let item: HiddenAppItem
    let showBadge: Bool
    let tooltip: String
    let onSelect: (_ isRightClick: Bool) -> Void
    let onDragEvent: (PopupDragEvent) -> Void

    @State private var isHovered = false
    @State private var isBeingDragged = false

    var body: some View {
        HStack(spacing: 9) {
            Image(nsImage: MenuBarVisibilityBridge.appIcon(for: item.bundleID))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 19, height: 19)

            Text(item.displayName)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(.primary)

            Spacer(minLength: 6)

            if showBadge, let badge = item.badgeLabel, !badge.isEmpty {
                NotificationBadgePill(label: badge, compact: false)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(isHovered ? Color.primary.opacity(0.11) : Color.clear)
        )
        .opacity(isBeingDragged ? 0.30 : 1.0)
        .overlay(
            DualClickSurface(
                item: item,
                tooltip: tooltip,
                onHoverChange: { hovered in
                    withAnimation(.easeOut(duration: 0.10)) {
                        isHovered = hovered
                    }
                },
                onDraggingChange: { dragging in
                    withAnimation(.easeOut(duration: 0.12)) {
                        isBeingDragged = dragging
                    }
                },
                onClick: onSelect,
                onDragEvent: onDragEvent
            )
        )
        .accessibilityLabel(tooltip)
    }
}

/// Floating drag ghost shown under the cursor when pulling an app out of the popup.
struct PopupDragPreviewView: View {
    let item: HiddenAppItem
    let isOutsidePopup: Bool
    @ObservedObject var l10n: L10n = .shared

    var body: some View {
        HStack(spacing: 7) {
            Image(nsImage: MenuBarVisibilityBridge.appIcon(for: item.bundleID))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 20, height: 20)

            if isOutsidePopup {
                Image(systemName: "arrow.up.right.circle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.25, green: 0.78, blue: 0.92))

                Text(l10n.t("popup.drag_release_unhide"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, isOutsidePopup ? 10 : 7)
        .padding(.vertical, 6)
    }
}

private struct NotificationBadgePill: View {
    let label: String
    let compact: Bool

    var body: some View {
        if compact {
            if label.count <= 2 && label != "•" {
                Text(label)
                    .font(.system(size: 8.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, label.count == 1 ? 3.5 : 4)
                    .frame(minWidth: 12, minHeight: 12)
                    .background(Color(nsColor: .systemRed), in: Capsule())
            } else {
                Circle()
                    .fill(Color(nsColor: .systemRed))
                    .frame(width: 7.5, height: 7.5)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.25), lineWidth: 0.5))
            }
        } else {
            Text(label)
                .font(.system(size: 10, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(Color(nsColor: .systemRed), in: Capsule())
        }
    }
}
