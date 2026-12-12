import AppKit
import SwiftUI

@MainActor
public final class StatusBarController: NSObject, NSMenuDelegate, NSPopoverDelegate {
    private static let toggleAutosaveName = "com.infinition.TuckBar.toggle"
    private static let legacySeparatorAutosaveName = "com.infinition.TuckBar.separator"

    private unowned let coordinator: TuckCoordinator
    private var toggleItem: NSStatusItem?
    private var toggleView: TuckToggleView?
    private var guidePopover: NSPopover?
    private var windowObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var lastLengthAdjustmentTime: TimeInterval = 0

    public init(coordinator: TuckCoordinator) {
        self.coordinator = coordinator
        super.init()
    }

    public func install() {
        guard toggleItem == nil else { return }

        // Clean up any legacy separator preference from earlier builds.
        UserDefaults.standard.removeObject(
            forKey: "NSStatusItem Preferred Position \(Self.legacySeparatorAutosaveName)"
        )

        let item = NSStatusBar.system.statusItem(withLength: TuckLayoutPolicy.expandedToggleLength)
        item.autosaveName = Self.toggleAutosaveName

        let view = TuckToggleView()
        view.onLeftClick = { [weak self] in
            self?.coordinator.toggle()
        }
        view.onRightClick = { [weak self] event in
            self?.closeGuidePopover()
            self?.showContextMenu(with: event)
        }

        if let button = item.button {
            button.title = ""
            button.image = nil
            view.frame = button.bounds
            view.autoresizingMask = [.width, .height]
            button.addSubview(view)
        }

        self.toggleItem = item
        self.toggleView = view

        installGeometryObservers()
        applyState()
    }

    public func uninstall() {
        removeGeometryObservers()
        closeGuidePopover()
        if let item = toggleItem {
            NSStatusBar.system.removeStatusItem(item)
        }
        toggleItem = nil
        toggleView = nil
    }

    public func resetLayout() {
        uninstall()
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "NSStatusItem Preferred Position \(Self.toggleAutosaveName)")
        defaults.removeObject(forKey: "NSStatusItem Preferred Position \(Self.legacySeparatorAutosaveName)")
        install()
    }

    public func applyState() {
        guard let item = toggleItem, let view = toggleView else { return }
        let l10n = L10n.shared
        let state = coordinator.state
        let collapsed = state.isCollapsed
        let settings = coordinator.settings

        view.update(style: settings.iconStyle, state: state)

        lastLengthAdjustmentTime = ProcessInfo.processInfo.systemUptime
        if collapsed {
            if let win = item.button?.window, let screen = win.screen ?? NSScreen.main {
                let target = TuckLayoutPolicy.collapsedLength(
                    itemMaxX: win.frame.maxX,
                    screenFrame: screen.frame,
                    auxiliaryTopRightArea: screen.auxiliaryTopRightArea
                )
                item.length = target
            } else {
                item.length = TuckLayoutPolicy.expandedToggleLength
            }
        } else {
            item.length = TuckLayoutPolicy.expandedToggleLength
        }
        lastLengthAdjustmentTime = ProcessInfo.processInfo.systemUptime

        if let button = item.button {
            view.frame = button.bounds
            switch state {
            case .collapsed:
                button.toolTip = l10n.t("tooltip.collapsed")
            case .expandedTemporary:
                button.toolTip = l10n.t("tooltip.expanded")
            case .expandedPinned:
                button.toolTip = l10n.t("tooltip.pinned")
            }
        }
    }

    public func showGuidePopover() {
        guard let button = toggleItem?.button else { return }
        let pop = guidePopover ?? makeGuidePopover()
        if pop.contentViewController == nil {
            let hosting = NSHostingController(
                rootView: GuidePopoverView(
                    coordinator: coordinator,
                    onDoneTuck: { [weak self] in
                        self?.coordinator.completeOnboardingAndTuck()
                    },
                    onClose: { [weak self] in
                        self?.closeGuidePopover()
                    }
                )
            )
            hosting.sizingOptions = [.preferredContentSize]
            pop.contentViewController = hosting
        }

        coordinator.setMenuOrPopoverActive(true)
        let anchorRect = NSRect(
            x: max(0, button.bounds.maxX - TuckLayoutPolicy.expandedToggleLength),
            y: button.bounds.minY,
            width: min(TuckLayoutPolicy.expandedToggleLength, button.bounds.width),
            height: button.bounds.height
        )
        pop.show(relativeTo: anchorRect, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func closeGuidePopover() {
        if let pop = guidePopover, pop.isShown {
            pop.performClose(nil)
        } else {
            teardownGuidePopover()
        }
    }

    public func popoverDidClose(_ notification: Notification) {
        teardownGuidePopover()
    }

    private func teardownGuidePopover() {
        coordinator.setMenuOrPopoverActive(false)
        guidePopover?.contentViewController = nil
    }

    private func makeGuidePopover() -> NSPopover {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        self.guidePopover = pop
        return pop
    }

    // MARK: - Dynamic Geometry Sync (Notch / Screen / Adjacent Icon Changes)

    private func installGeometryObservers() {
        removeGeometryObservers()

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reconcileCollapsedWidthIfNeeded()
            }
        }

        // Observe window movement of the status item so changes to adjacent icons or display layout
        // keep the collapsed spacer flush with the notch edge.
        DispatchQueue.main.async { [weak self] in
            guard let self, let win = self.toggleItem?.button?.window else { return }
            self.windowObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didMoveNotification,
                object: win,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.reconcileCollapsedWidthIfNeeded()
                }
            }
        }
    }

    private func removeGeometryObservers() {
        if let obs = windowObserver {
            NotificationCenter.default.removeObserver(obs)
            windowObserver = nil
        }
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
            screenObserver = nil
        }
    }

    private func reconcileCollapsedWidthIfNeeded() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastLengthAdjustmentTime >= 0.35,
              coordinator.isCollapsed,
              let item = toggleItem,
              let win = item.button?.window,
              let screen = win.screen ?? NSScreen.main else {
            return
        }

        if let nextLength = TuckLayoutPolicy.adjustedCollapsedLength(
            currentLength: item.length,
            currentMinX: win.frame.minX,
            screenFrame: screen.frame,
            auxiliaryTopRightArea: screen.auxiliaryTopRightArea
        ) {
            lastLengthAdjustmentTime = now
            item.length = nextLength
            if let button = item.button {
                toggleView?.frame = button.bounds
            }
            lastLengthAdjustmentTime = ProcessInfo.processInfo.systemUptime
        }
    }

    // MARK: - Native Context Menu

    private func showContextMenu(with event: NSEvent) {
        guard let view = toggleView else { return }
        let menu = buildContextMenu()
        menu.delegate = self
        coordinator.setMenuOrPopoverActive(true)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    public func menuDidClose(_ menu: NSMenu) {
        coordinator.setMenuOrPopoverActive(false)
    }

    private func buildContextMenu() -> NSMenu {
        let l10n = L10n.shared
        let settings = coordinator.settings
        let menu = NSMenu()

        switch coordinator.state {
        case .collapsed:
            let expandItem = NSMenuItem(title: l10n.t("action.expand"), action: #selector(menuExpand), keyEquivalent: "")
            expandItem.target = self
            menu.addItem(expandItem)
        case .expandedTemporary:
            let pinItem = NSMenuItem(title: l10n.t("action.pin_open"), action: #selector(menuPinOpen), keyEquivalent: "")
            pinItem.target = self
            menu.addItem(pinItem)
            let collapseItem = NSMenuItem(title: l10n.t("action.collapse"), action: #selector(menuCollapse), keyEquivalent: "")
            collapseItem.target = self
            menu.addItem(collapseItem)
        case .expandedPinned:
            let collapseItem = NSMenuItem(title: l10n.t("action.collapse"), action: #selector(menuCollapse), keyEquivalent: "")
            collapseItem.target = self
            menu.addItem(collapseItem)
        }

        menu.addItem(.separator())

        // Auto-collapse submenu
        let autoMenu = NSMenu()
        for seconds in TuckBarSettings.allowedAutoCollapseSeconds {
            let title = seconds == 0
                ? l10n.t("menu.auto_collapse.off")
                : l10n.t("menu.auto_collapse.seconds", ["seconds": "\(seconds)"])
            let item = NSMenuItem(title: title, action: #selector(menuSelectAutoCollapse(_:)), keyEquivalent: "")
            item.target = self
            item.tag = seconds
            item.state = (settings.autoCollapseSeconds == seconds) ? .on : .off
            autoMenu.addItem(item)
        }
        let autoRoot = NSMenuItem(title: l10n.t("menu.auto_collapse"), action: nil, keyEquivalent: "")
        autoRoot.submenu = autoMenu
        menu.addItem(autoRoot)

        // Collapse at launch
        let launchCollapse = NSMenuItem(
            title: l10n.t("menu.collapse_at_launch"),
            action: #selector(menuToggleCollapseAtLaunch),
            keyEquivalent: ""
        )
        launchCollapse.target = self
        launchCollapse.state = settings.collapseAtLaunch ? .on : .off
        menu.addItem(launchCollapse)

        // Icon style submenu
        let iconMenu = NSMenu()
        for style in ToggleIconStyle.allCases {
            let item = NSMenuItem(
                title: l10n.t("menu.icon_style.\(style.rawValue)"),
                action: #selector(menuSelectIconStyle(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = style.rawValue
            item.state = (settings.iconStyle == style) ? .on : .off
            iconMenu.addItem(item)
        }
        let iconRoot = NSMenuItem(title: l10n.t("menu.icon_style"), action: nil, keyEquivalent: "")
        iconRoot.submenu = iconMenu
        menu.addItem(iconRoot)

        menu.addItem(.separator())

        // Launch at login
        let loginItem = NSMenuItem(
            title: l10n.t("menu.launch_at_login"),
            action: #selector(menuToggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = settings.launchAtLogin ? .on : .off
        menu.addItem(loginItem)

        // Language submenu
        let langMenu = NSMenu()
        for lang in AppLanguage.allCases {
            let item = NSMenuItem(
                title: l10n.t("menu.language.\(lang.rawValue)"),
                action: #selector(menuSelectLanguage(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = lang.rawValue
            item.state = (settings.language == lang) ? .on : .off
            langMenu.addItem(item)
        }
        let langRoot = NSMenuItem(title: l10n.t("menu.language"), action: nil, keyEquivalent: "")
        langRoot.submenu = langMenu
        menu.addItem(langRoot)

        menu.addItem(.separator())

        let guideItem = NSMenuItem(title: l10n.t("menu.guide"), action: #selector(menuShowGuide), keyEquivalent: "")
        guideItem.target = self
        menu.addItem(guideItem)

        let resetItem = NSMenuItem(title: l10n.t("menu.reset_positions"), action: #selector(menuResetLayout), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)

        menu.addItem(.separator())

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let memStr = l10n.formatMB(coordinator.selfPhysicalFootprintBytes())
        let infoItem = NSMenuItem(
            title: l10n.t("app.footprint", ["version": version, "memory": memStr]),
            action: nil,
            keyEquivalent: ""
        )
        infoItem.isEnabled = false
        menu.addItem(infoItem)

        let quitItem = NSMenuItem(title: l10n.t("app.quit"), action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    @objc private func menuExpand() {
        coordinator.expandTemporary()
    }

    @objc private func menuPinOpen() {
        coordinator.pinOpen()
    }

    @objc private func menuCollapse() {
        coordinator.collapse()
    }

    @objc private func menuSelectAutoCollapse(_ sender: NSMenuItem) {
        coordinator.updateSettings { $0.autoCollapseSeconds = sender.tag }
    }

    @objc private func menuToggleCollapseAtLaunch() {
        coordinator.updateSettings { $0.collapseAtLaunch.toggle() }
    }

    @objc private func menuSelectIconStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let style = ToggleIconStyle(rawValue: raw) else { return }
        coordinator.updateSettings { $0.iconStyle = style }
    }

    @objc private func menuToggleLaunchAtLogin() {
        coordinator.updateSettings { $0.launchAtLogin.toggle() }
    }

    @objc private func menuSelectLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let lang = AppLanguage(rawValue: raw) else { return }
        coordinator.updateSettings { $0.language = lang }
    }

    @objc private func menuShowGuide() {
        coordinator.showGuide()
    }

    @objc private func menuResetLayout() {
        coordinator.resetIconLayout()
    }

    @objc private func menuQuit() {
        coordinator.quitApplication()
    }
}

/// Custom right-aligned menu bar view that keeps the toggle glyph anchored at the right edge
/// even when the status item expands leftward to cover and hide icons on its left.
@MainActor
private final class TuckToggleView: NSView {
    var onLeftClick: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?

    private var iconStyle: ToggleIconStyle = .infinity
    private var state: TuckState = .collapsed
    private var isPressingIcon: Bool = false

    func update(style: ToggleIconStyle, state: TuckState) {
        self.iconStyle = style
        self.state = state
        needsDisplay = true
    }

    private var iconSlotRect: NSRect {
        let slotW = min(TuckLayoutPolicy.expandedToggleLength, bounds.width)
        return NSRect(x: bounds.maxX - slotW, y: 0, width: slotW, height: bounds.height)
    }

    private func isPointInIconZone(_ localPoint: NSPoint) -> Bool {
        if !state.isCollapsed {
            return bounds.contains(localPoint)
        }
        let zoneW = min(TuckLayoutPolicy.iconHitZoneWidth + 6, bounds.width)
        return localPoint.x >= bounds.maxX - zoneW
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local), isPointInIconZone(local) else { return nil }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard isPointInIconZone(local) else { return }
        if event.modifierFlags.contains(.command) {
            super.mouseDown(with: event)
            return
        }
        if event.modifierFlags.contains(.control) {
            onRightClick?(event)
            return
        }
        isPressingIcon = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressing = isPressingIcon
        isPressingIcon = false
        needsDisplay = true
        guard wasPressing else { return }
        let local = convert(event.locationInWindow, from: nil)
        guard isPointInIconZone(local) else { return }
        // Defer length mutation to next run loop turn so AppKit finishes mouseUp tracking cleanly.
        DispatchQueue.main.async { [weak self] in
            self?.onLeftClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard isPointInIconZone(local) else { return }
        onRightClick?(event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let img = TuckBarGlyph.toggleImage(style: iconStyle, state: state)
        let slot = iconSlotRect

        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        if isPressingIcon || state.isPinned {
            let pillRect = slot.insetBy(dx: 0.5, dy: 2.5)
            let pillColor: NSColor
            if state.isPinned {
                pillColor = NSColor(calibratedRed: 0.24, green: 0.76, blue: 0.96, alpha: isDark ? 0.28 : 0.20)
            } else {
                pillColor = (isDark ? NSColor.white : NSColor.labelColor).withAlphaComponent(0.20)
            }
            pillColor.setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: 5, yRadius: 5).fill()
        }

        let imgSize = img.size
        let drawRect = NSRect(
            x: round(slot.midX - imgSize.width / 2.0),
            y: round(slot.midY - imgSize.height / 2.0),
            width: imgSize.width,
            height: imgSize.height
        )

        let tint: NSColor
        if state.isPinned {
            tint = isDark
                ? NSColor(calibratedRed: 0.42, green: 0.88, blue: 1.0, alpha: 1.0)
                : NSColor(calibratedRed: 0.05, green: 0.48, blue: 0.78, alpha: 1.0)
        } else {
            let opacity: CGFloat = state.isCollapsed ? 0.78 : 1.0
            tint = (isDark ? NSColor.white : NSColor.labelColor).withAlphaComponent(opacity)
        }

        let tinted = img.copy() as? NSImage ?? img
        tinted.isTemplate = false
        tinted.lockFocus()
        tint.set()
        NSRect(origin: .zero, size: tinted.size).fill(using: .sourceAtop)
        tinted.unlockFocus()

        tinted.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    }
}
