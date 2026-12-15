import AppKit
import SwiftUI

private final class NonActivatingPopupPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Manages the floating Thaw-style popup bar and vertical popup list panel beneath TuckBar.
@MainActor
public final class HiddenAppsPopupController {
    private var panel: NonActivatingPopupPanel?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var spaceObserver: NSObjectProtocol?
    private var anchorWindow: NSWindow?
    private var onDismiss: (() -> Void)?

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
        useGlass: Bool,
        showBadges: Bool,
        anchorButton: NSStatusBarButton,
        onSelectApp: @escaping (_ bundleID: String, _ isRightClick: Bool) -> Void,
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
        let maxBarWidth = max(240, min((screen?.visibleFrame.width ?? 800) - 48, 560))

        let rootView: AnyView
        let cornerRadius: CGFloat
        if style == .popupBar {
            cornerRadius = 14
            rootView = AnyView(
                HiddenAppsPopupBarView(
                    items: items,
                    showBadges: showBadges,
                    maxBarWidth: maxBarWidth,
                    onSelectApp: onSelectApp,
                    onExpandInline: onExpandInline
                )
            )
        } else {
            cornerRadius = 13
            rootView = AnyView(
                HiddenAppsPopupListView(
                    items: items,
                    showBadges: showBadges,
                    onSelectApp: onSelectApp,
                    onExpandInline: onExpandInline
                )
            )
        }

        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        let fitting = hosting.fittingSize
        let contentSize = NSSize(
            width: max(fitting.width, style == .popupBar ? 68 : 248),
            height: max(fitting.height, style == .popupBar ? 38 : 64)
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
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isFloatingPanel = true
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
        removeMonitors()
        if let panel {
            panel.orderOut(nil)
            panel.close()
        }
        panel = nil
        anchorWindow = nil
        let callback = onDismiss
        onDismiss = nil
        if notify {
            callback?()
        }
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
