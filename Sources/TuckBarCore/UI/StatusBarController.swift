import AppKit
import SwiftUI
import os

@MainActor
public final class StatusBarController: NSObject, NSMenuDelegate, NSPopoverDelegate {
    private static let toggleAutosaveName = "com.infinition.TuckBar.toggle"
    private static let legacySeparatorAutosaveName = "com.infinition.TuckBar.separator"
    private static let logger = Logger(subsystem: "com.infinition.TuckBar", category: "ui")

    private unowned let coordinator: TuckCoordinator
    private var toggleItem: NSStatusItem?
    private var glyphView: TuckGlyphView?
    private var guidePopover: NSPopover?
    private var screenObserver: NSObjectProtocol?

    public init(coordinator: TuckCoordinator) {
        self.coordinator = coordinator
        super.init()
    }

    public func install() {
        guard toggleItem == nil else { return }

        UserDefaults.standard.removeObject(
            forKey: "NSStatusItem Preferred Position \(Self.legacySeparatorAutosaveName)"
        )

        let item = NSStatusBar.system.statusItem(withLength: TuckLayoutPolicy.expandedToggleLength)
        item.autosaveName = Self.toggleAutosaveName

        let view = TuckGlyphView()

        if let button = item.button {
            button.title = ""
            button.image = nil
            button.target = self
            button.action = #selector(handleStatusButtonClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            // Disable full-width button highlight so collapsing to a wide transparent spacer
            // never flashes a wide highlight bar across the menu bar.
            if let cell = button.cell as? NSButtonCell {
                cell.highlightsBy = []
            }
            view.frame = button.bounds
            view.autoresizingMask = [.width, .height]
            button.addSubview(view)
        }

        self.toggleItem = item
        self.glyphView = view

        installScreenObserver()
        applyState()
    }

    public func uninstall() {
        removeObservers()
        closeGuidePopover()
        if let item = toggleItem {
            NSStatusBar.system.removeStatusItem(item)
        }
        toggleItem = nil
        glyphView = nil
    }

    public func resetLayout() {
        uninstall()
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "NSStatusItem Preferred Position \(Self.toggleAutosaveName)")
        defaults.removeObject(forKey: "NSStatusItem Preferred Position \(Self.legacySeparatorAutosaveName)")
        install()
    }

    public func applyState() {
        guard let item = toggleItem, let view = glyphView else { return }

        let l10n = L10n.shared
        let state = coordinator.state
        let collapsed = state.isCollapsed
        let settings = coordinator.settings

        view.update(style: settings.iconStyle, state: state)

        if collapsed {
            if let win = item.button?.window, let screen = win.screen ?? NSScreen.main, win.frame.maxX > 0 {
                // Only compute from the compact (24 pt) anchor frame; if already collapsed, keep current length
                // so settings edits (like changing icon style) never shrink or corrupt the spacer.
                if item.length <= TuckLayoutPolicy.expandedToggleLength + 2 {
                    let target = TuckLayoutPolicy.collapsedLength(
                        itemMaxX: win.frame.maxX,
                        screenFrame: screen.frame,
                        auxiliaryTopRightArea: screen.auxiliaryTopRightArea
                    )
                    item.length = target
                    Self.logger.notice(
                        "applyState collapsed: len=\(Int(target), privacy: .public) anchorMaxX=\(Int(win.frame.maxX), privacy: .public) notchRight=\(Int(screen.auxiliaryTopRightArea?.minX ?? -1), privacy: .public)"
                    )
                }
            } else {
                item.length = TuckLayoutPolicy.expandedToggleLength
                Self.logger.notice("applyState collapsed deferred (window frame not ready yet)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    guard let self, self.coordinator.state.isCollapsed else { return }
                    self.applyState()
                }
            }
        } else {
            item.length = TuckLayoutPolicy.expandedToggleLength
            let winMaxX = Int(item.button?.window?.frame.maxX ?? 0)
            Self.logger.notice(
                "applyState \(state.rawValue, privacy: .public): len=\(Int(TuckLayoutPolicy.expandedToggleLength), privacy: .public) winMaxX=\(winMaxX, privacy: .public)"
            )
        }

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

    // MARK: - Native NSStatusBarButton Click Handling

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            Self.logger.notice("Click without currentEvent -> toggle")
            DispatchQueue.main.async { [weak self] in
                self?.coordinator.toggle()
            }
            return
        }

        let isRightClick = event.type == .rightMouseUp
            || (event.type == .leftMouseUp && event.modifierFlags.contains(.control))

        Self.logger.notice(
            "Click received: right=\(isRightClick, privacy: .public) state=\(self.coordinator.state.rawValue, privacy: .public)"
        )

        if isRightClick {
            closeGuidePopover()
            showContextMenu(with: event, for: sender)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.coordinator.toggle()
            }
        }
    }

    // MARK: - Screen Change Re-Collapse

    private func installScreenObserver() {
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.recalculateAfterScreenChange()
            }
        }
    }

    private func removeObservers() {
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
            screenObserver = nil
        }
    }

    private func recalculateAfterScreenChange() {
        guard coordinator.isCollapsed, let item = toggleItem else { return }
        item.length = TuckLayoutPolicy.expandedToggleLength
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.coordinator.isCollapsed else { return }
            self.applyState()
        }
    }

    // MARK: - Native Context Menu

    private func showContextMenu(with event: NSEvent, for button: NSStatusBarButton) {
        let menu = buildContextMenu()
        menu.delegate = self
        coordinator.setMenuOrPopoverActive(true)
        NSMenu.popUpContextMenu(menu, with: event, for: button)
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

        let launchCollapse = NSMenuItem(
            title: l10n.t("menu.collapse_at_launch"),
            action: #selector(menuToggleCollapseAtLaunch),
            keyEquivalent: ""
        )
        launchCollapse.target = self
        launchCollapse.state = settings.collapseAtLaunch ? .on : .off
        menu.addItem(launchCollapse)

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

        let loginItem = NSMenuItem(
            title: l10n.t("menu.launch_at_login"),
            action: #selector(menuToggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = settings.launchAtLogin ? .on : .off
        menu.addItem(loginItem)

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

/// Non-interactive right-aligned drawing view inside NSStatusBarButton.
/// Returns `nil` from `hitTest` so native NSStatusBarButton action routing works reliably
/// across macOS NSSceneStatusItem hosts even when TuckBar is not the active app.
@MainActor
private final class TuckGlyphView: NSView {
    private var iconStyle: ToggleIconStyle = .infinity
    private var state: TuckState = .collapsed

    func update(style: ToggleIconStyle, state: TuckState) {
        self.iconStyle = style
        self.state = state
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    private var iconSlotRect: NSRect {
        let slotW = min(TuckLayoutPolicy.expandedToggleLength, bounds.width)
        return NSRect(x: bounds.maxX - slotW, y: 0, width: slotW, height: bounds.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let img = TuckBarGlyph.toggleImage(style: iconStyle, state: state)
        let slot = iconSlotRect
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        if state.isPinned {
            let pillRect = slot.insetBy(dx: 0.5, dy: 2.5)
            let pillColor = NSColor(calibratedRed: 0.24, green: 0.76, blue: 0.96, alpha: isDark ? 0.28 : 0.20)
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
