import AppKit
import SwiftUI

private final class NonActivatingPopupPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class DragPreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class TooltipPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Manages the floating Thaw-style popup bar and vertical popup list panel beneath TuckBar,
/// including hover tooltips and drag-out-to-unhide preview tracking.
@MainActor
public final class HiddenAppsPopupController {
    private var panel: NonActivatingPopupPanel?
    private var dragPreviewPanel: DragPreviewPanel?
    private var tooltipPanel: TooltipPanel?
    private var hoveredBundleID: String?
    private var dragPreviewItem: HiddenAppItem?
    private var dragPreviewOutsideState: Bool = false
    private var currentUseGlass: Bool = true
    private var currentIconSize: CGFloat = CGFloat(TuckBarSettings.defaultPopupIconSize)
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var spaceObserver: NSObjectProtocol?
    private var anchorWindow: NSWindow?
    private var onDismiss: (() -> Void)?
    private var onDragOutApp: ((String) -> Void)?

    public init() {}

    public var isShown: Bool {
        panel?.isVisible == true
    }

    public var panelFrame: CGRect? {
        guard let panel, panel.isVisible else { return nil }
        return panel.frame
    }

    public func show(
        style: RevealStyle,
        items: [HiddenAppItem],
        iconSize: CGFloat = CGFloat(TuckBarSettings.defaultPopupIconSize),
        useGlass: Bool,
        showBadges: Bool,
        anchorButton: NSStatusBarButton,
        onSelectApp: @escaping (_ bundleID: String, _ isRightClick: Bool) -> Void,
        onDragOutApp: @escaping (_ bundleID: String) -> Void,
        onExpandInline: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        guard style == .popupBar || style == .popupList else {
            dismiss()
            return
        }

        dismiss(notify: false)

        guard let buttonWindow = anchorButton.window else { return }
        let screen = buttonWindow.screen ?? NSScreen.main ?? NSScreen.screens.first
        let effectiveIconSize = CGFloat(TuckBarSettings.clampedPopupIconSize(Int(iconSize.rounded())))
        let preferredMaxBarWidth = max(560, (effectiveIconSize + 13) * 14 + 32)
        let maxBarWidth = max(240, min((screen?.visibleFrame.width ?? 800) - 48, preferredMaxBarWidth))
        self.currentUseGlass = useGlass
        self.currentIconSize = effectiveIconSize
        self.onDragOutApp = onDragOutApp

        let dragHandler: (PopupDragEvent) -> Void = { [weak self] event in
            self?.handleDragEvent(event)
        }
        let hoverHandler: (PopupHoverEvent) -> Void = { [weak self] event in
            self?.handleHoverEvent(event)
        }

        let rootView: AnyView
        let cornerRadius: CGFloat
        let minWidth: CGFloat
        let minHeight: CGFloat
        if style == .popupBar {
            let barHeight = effectiveIconSize + 18
            cornerRadius = min(18, max(12, round(barHeight * 0.36)))
            minWidth = max(68, effectiveIconSize + 48)
            minHeight = barHeight
            rootView = AnyView(
                HiddenAppsPopupBarView(
                    items: items,
                    iconSize: effectiveIconSize,
                    showBadges: showBadges,
                    maxBarWidth: maxBarWidth,
                    onSelectApp: onSelectApp,
                    onExpandInline: onExpandInline,
                    onDragEvent: dragHandler,
                    onHoverEvent: hoverHandler
                )
            )
        } else {
            cornerRadius = 13
            minWidth = max(248, 228 + effectiveIconSize)
            minHeight = 64
            rootView = AnyView(
                HiddenAppsPopupListView(
                    items: items,
                    iconSize: effectiveIconSize,
                    showBadges: showBadges,
                    onSelectApp: onSelectApp,
                    onExpandInline: onExpandInline,
                    onDragEvent: dragHandler
                )
            )
        }

        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        let fitting = hosting.fittingSize
        let contentSize = NSSize(
            width: max(fitting.width, minWidth),
            height: max(fitting.height, minHeight)
        )

        let container = GlassEffectSupport.makePanelContainer(
            contentView: hosting,
            useGlass: useGlass,
            cornerRadius: cornerRadius
        )
        container.frame = NSRect(origin: .zero, size: contentSize)

        let origin = Self.computePanelOrigin(
            anchorFrame: buttonWindow.frame,
            panelSize: contentSize,
            screenVisibleFrame: screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        )

        let panel = NonActivatingPopupPanel(
            contentRect: NSRect(origin: origin, size: contentSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.contentView = container
        panel.alphaValue = 0

        self.panel = panel
        self.anchorWindow = buttonWindow
        self.onDismiss = onDismiss

        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.11
            panel.animator().alphaValue = 1
        }

        installDismissMonitors()
    }

    public func dismiss(notify: Bool = true) {
        teardownTooltip()
        teardownDragPreview()
        removeMonitors()
        if let panel {
            panel.orderOut(nil)
            panel.close()
        }
        panel = nil
        anchorWindow = nil
        onDragOutApp = nil
        let callback = onDismiss
        onDismiss = nil
        if notify {
            callback?()
        }
    }

    // MARK: - Bar Hover Tooltip Panel

    private func handleHoverEvent(_ event: PopupHoverEvent) {
        switch event {
        case let .entered(bundleID, label, anchorRect):
            guard dragPreviewPanel == nil, let panel, panel.isVisible else { return }
            hoveredBundleID = bundleID
            showOrUpdateTooltip(text: label, anchorRect: anchorRect, panelFrame: panel.frame)

        case let .exited(bundleID):
            guard hoveredBundleID == bundleID else { return }
            teardownTooltip()
        }
    }

    private func showOrUpdateTooltip(text: String, anchorRect: CGRect, panelFrame: CGRect) {
        let hosting = NSHostingView(rootView: PopupBarTooltipView(text: text))
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        let size = hosting.fittingSize
        let contentSize = NSSize(width: max(size.width, 32), height: max(size.height, 24))

        let container = GlassEffectSupport.makePanelContainer(
            contentView: hosting,
            useGlass: currentUseGlass,
            cornerRadius: 8
        )
        container.frame = NSRect(origin: .zero, size: contentSize)

        let screen = panel?.screen ?? anchorWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = Self.computeTooltipOrigin(
            anchorRect: anchorRect,
            panelFrame: panelFrame,
            tooltipSize: contentSize,
            screenVisibleFrame: visibleFrame
        )

        if let existing = tooltipPanel {
            existing.contentView = container
            existing.setFrame(NSRect(origin: origin, size: contentSize), display: true)
            existing.orderFrontRegardless()
        } else {
            let tip = TooltipPanel(
                contentRect: NSRect(origin: origin, size: contentSize),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            tip.isFloatingPanel = true
            tip.level = .popUpMenu
            tip.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            tip.ignoresMouseEvents = true
            tip.hidesOnDeactivate = false
            tip.isMovable = false
            tip.isOpaque = false
            tip.backgroundColor = .clear
            tip.hasShadow = true
            tip.contentView = container
            tip.alphaValue = 0
            tooltipPanel = tip
            tip.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.08
                tip.animator().alphaValue = 1
            }
        }
    }

    private func teardownTooltip() {
        hoveredBundleID = nil
        if let tip = tooltipPanel {
            tip.orderOut(nil)
            tip.close()
        }
        tooltipPanel = nil
    }

    /// Computes a clamped floating tooltip origin directly beneath the popup bar,
    /// centered horizontally on the hovered icon cell.
    public static func computeTooltipOrigin(
        anchorRect: CGRect,
        panelFrame: CGRect,
        tooltipSize: CGSize,
        screenVisibleFrame: CGRect,
        verticalGap: CGFloat = 6,
        horizontalMargin: CGFloat = 10
    ) -> CGPoint {
        let centeredX = anchorRect.midX - tooltipSize.width / 2
        let minX = screenVisibleFrame.minX + horizontalMargin
        let maxX = max(minX, screenVisibleFrame.maxX - tooltipSize.width - horizontalMargin)
        let clampedX = min(max(centeredX, minX), maxX)
        let belowY = panelFrame.minY - tooltipSize.height - verticalGap
        let y = belowY >= screenVisibleFrame.minY + 4
            ? belowY
            : panelFrame.maxY + verticalGap
        return CGPoint(x: floor(clampedX), y: floor(y))
    }

    // MARK: - Drag-Out Preview Panel

    private func handleDragEvent(_ event: PopupDragEvent) {
        switch event {
        case let .started(item, screenPoint):
            teardownTooltip()
            dragPreviewItem = item
            dragPreviewOutsideState = false
            showOrUpdateDragPreview(item: item, screenPoint: screenPoint, isOutsidePopup: false)

        case let .moved(screenPoint, isOutsidePopup):
            guard let item = dragPreviewItem else { return }
            let stateChanged = isOutsidePopup != dragPreviewOutsideState
            dragPreviewOutsideState = isOutsidePopup
            if stateChanged || dragPreviewPanel == nil {
                showOrUpdateDragPreview(item: item, screenPoint: screenPoint, isOutsidePopup: isOutsidePopup)
            } else {
                positionDragPreview(at: screenPoint)
            }

        case let .ended(item, isOutsidePopup):
            teardownDragPreview()
            if isOutsidePopup {
                onDragOutApp?(item.bundleID)
            }
        }
    }

    private func showOrUpdateDragPreview(item: HiddenAppItem, screenPoint: CGPoint, isOutsidePopup: Bool) {
        let hosting = NSHostingView(
            rootView: PopupDragPreviewView(
                item: item,
                iconSize: currentIconSize,
                isOutsidePopup: isOutsidePopup
            )
        )
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        let size = hosting.fittingSize
        let contentSize = NSSize(
            width: max(size.width, currentIconSize + 14),
            height: max(size.height, currentIconSize + 12)
        )

        let container = GlassEffectSupport.makePanelContainer(
            contentView: hosting,
            useGlass: currentUseGlass,
            cornerRadius: 11
        )
        container.frame = NSRect(origin: .zero, size: contentSize)

        let preview: DragPreviewPanel
        if let existing = dragPreviewPanel {
            preview = existing
            preview.contentView = container
            preview.setContentSize(contentSize)
        } else {
            preview = DragPreviewPanel(
                contentRect: NSRect(origin: .zero, size: contentSize),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            preview.isFloatingPanel = true
            preview.level = .popUpMenu
            preview.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            preview.ignoresMouseEvents = true
            preview.isOpaque = false
            preview.backgroundColor = .clear
            preview.hasShadow = true
            preview.contentView = container
            dragPreviewPanel = preview
        }

        positionDragPreview(at: screenPoint)
        preview.orderFrontRegardless()
    }

    private func positionDragPreview(at screenPoint: CGPoint) {
        guard let preview = dragPreviewPanel else { return }
        let size = preview.frame.size
        let origin = CGPoint(
            x: floor(screenPoint.x - 17),
            y: floor(screenPoint.y - size.height / 2)
        )
        preview.setFrameOrigin(origin)
    }

    private func teardownDragPreview() {
        if let preview = dragPreviewPanel {
            preview.orderOut(nil)
            preview.close()
        }
        dragPreviewPanel = nil
        dragPreviewItem = nil
        dragPreviewOutsideState = false
    }

    /// Computes a clamped top-edge origin directly beneath the TuckBar status item.
    public static func computePanelOrigin(
        anchorFrame: CGRect,
        panelSize: CGSize,
        screenVisibleFrame: CGRect,
        verticalGap: CGFloat = 6,
        horizontalMargin: CGFloat = 10
    ) -> CGPoint {
        let centeredX = anchorFrame.midX - panelSize.width / 2
        let minX = screenVisibleFrame.minX + horizontalMargin
        let maxX = max(minX, screenVisibleFrame.maxX - panelSize.width - horizontalMargin)
        let clampedX = min(max(centeredX, minX), maxX)
        let y = anchorFrame.minY - panelSize.height - verticalGap
        return CGPoint(x: floor(clampedX), y: floor(y))
    }

    private func installDismissMonitors() {
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleOutsideClick(mouseLocation: NSEvent.mouseLocation)
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self else { return event }
            let loc = NSEvent.mouseLocation
            if self.isPointInsidePanelOrAnchor(loc) {
                return event
            }
            self.dismiss()
            return event
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                self?.dismiss()
                return nil
            }
            return event
        }

        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dismiss()
            }
        }
    }

    private func handleOutsideClick(mouseLocation: CGPoint) {
        guard !isPointInsidePanelOrAnchor(mouseLocation) else { return }
        dismiss()
    }

    private func isPointInsidePanelOrAnchor(_ point: CGPoint) -> Bool {
        if let panelFrame = panel?.frame, panelFrame.contains(point) {
            return true
        }
        if let anchorFrame = anchorWindow?.frame, anchorFrame.insetBy(dx: -2, dy: -2).contains(point) {
            return true
        }
        return false
    }

    private func removeMonitors() {
        if let m = globalMouseMonitor {
            NSEvent.removeMonitor(m)
            globalMouseMonitor = nil
        }
        if let m = localMouseMonitor {
            NSEvent.removeMonitor(m)
            localMouseMonitor = nil
        }
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            localKeyMonitor = nil
        }
        if let obs = spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            spaceObserver = nil
        }
    }
}
