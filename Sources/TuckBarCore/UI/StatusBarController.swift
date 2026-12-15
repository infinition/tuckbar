import AppKit
import SwiftUI

public struct ToggleBoundaryMetrics: Sendable {
    public let minX: CGFloat
    public let menuBarMaxY: CGFloat
}

@MainActor
public final class StatusBarController: NSObject, NSMenuDelegate, NSPopoverDelegate {
    private static let toggleAutosaveName = "com.infinition.TuckBar.toggle"
    private static let legacySeparatorAutosaveName = "com.infinition.TuckBar.separator"

    private unowned let coordinator: TuckCoordinator
    private let popupController = HiddenAppsPopupController()
    private var toggleItem: NSStatusItem?
    private var guidePopover: NSPopover?
    private var badgeDotLayer: CALayer?
    private weak var menuIconSizeValueLabel: NSTextField?

    public init(coordinator: TuckCoordinator) {
        self.coordinator = coordinator
        super.init()
    }

    public var popupPanelFrame: CGRect? {
        popupController.panelFrame
    }

    public func install() {
        guard toggleItem == nil else { return }

        // Remove any legacy separator key from early builds.
        UserDefaults.standard.removeObject(
            forKey: "NSStatusItem Preferred Position \(Self.legacySeparatorAutosaveName)"
        )

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = Self.toggleAutosaveName

        if let button = item.button {
            button.title = ""
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(handleStatusBarClick)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("TuckBar")
            installBadgeDotLayer(on: button)
        }

        self.toggleItem = item
        applyState()
    }

    public func uninstall() {
        dismissHiddenAppsPopup(notify: false)
        closeGuidePopover()
        badgeDotLayer?.removeFromSuperlayer()
        badgeDotLayer = nil
        if let item = toggleItem {
            NSStatusBar.system.removeStatusItem(item)
        }
        toggleItem = nil
    }

    public func resetLayout() {
        uninstall()
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "NSStatusItem Preferred Position \(Self.toggleAutosaveName)")
        defaults.removeObject(forKey: "NSStatusItem Preferred Position \(Self.legacySeparatorAutosaveName)")
        install()
    }

    public func toggleBoundaryMetrics() -> ToggleBoundaryMetrics? {
        guard let win = toggleItem?.button?.window else { return nil }
        let screen = win.screen ?? NSScreen.main
        let barHeight = screen?.auxiliaryTopRightArea?.height ?? NSStatusBar.system.thickness
        return ToggleBoundaryMetrics(
            minX: win.frame.minX,
            menuBarMaxY: max(48, barHeight + 16)
        )
    }

    public func applyState() {
        guard let item = toggleItem, let button = item.button else { return }
        let l10n = L10n.shared
        let collapsed = coordinator.isCollapsed
        let settings = coordinator.settings
        let activeBadges = settings.showNotificationBadge && collapsed ? coordinator.hiddenAppBadges : [:]

        button.image = TuckBarGlyph.toggleImage(style: settings.iconStyle, isCollapsed: collapsed)
        button.alphaValue = collapsed ? 0.90 : 1.0

        if !activeBadges.isEmpty {
            let names = activeBadges.keys
                .map { MenuBarVisibilityBridge.displayName(for: $0) }
                .sorted()
                .joined(separator: ", ")
            button.toolTip = l10n.t("tooltip.collapsed_with_badges", [
                "count": "\(activeBadges.count)",
                "apps": names
            ])
        } else {
            button.toolTip = collapsed ? l10n.t("tooltip.collapsed") : l10n.t("tooltip.expanded")
        }

        if coordinator.usesNativeHidingEngine {
            // Keep a crisp single-icon width on macOS 27+ so the system never creates
            // an empty gap or triggers the native overflow chevron.
            item.length = NSStatusItem.squareLength
        } else if collapsed, let win = button.window, let screen = win.screen ?? NSScreen.main {
            item.length = TuckLayoutPolicy.collapsedLength(
                itemMaxX: win.frame.maxX,
                screenFrame: screen.frame,
                auxiliaryTopRightArea: screen.auxiliaryTopRightArea
            )
        } else {
            item.length = NSStatusItem.squareLength
        }

        updateBadgeDot(on: button, visible: !activeBadges.isEmpty)
    }

    // MARK: - Hidden Apps Floating Popup (Bar / List)

    public func showHiddenAppsPopup(style: RevealStyle) {
        guard let button = toggleItem?.button else { return }
        let items = coordinator.hiddenAppItems(for: style)
        let settings = coordinator.settings

        popupController.show(
            style: style,
            items: items,
            iconSize: CGFloat(settings.popupIconSize),
            useGlass: settings.useGlassEffect,
            showBadges: settings.showNotificationBadge,
            anchorButton: button,
            onSelectApp: { [weak self] bundleID, isRightClick in
                self?.coordinator.triggerHiddenAppFromPopup(bundleID, isRightClick: isRightClick)
            },
            onDragOutApp: { [weak self] bundleID in
                self?.coordinator.unhideAppFromPopup(bundleID)
            },
            onExpandInline: { [weak self] in
                self?.coordinator.expand()
            },
            onDismiss: { [weak self] in
                self?.coordinator.handlePopupDismissed()
            }
        )
    }

    public func dismissHiddenAppsPopup(notify: Bool = true) {
        popupController.dismiss(notify: notify)
    }

    // MARK: - Badge Dot Layer on Status Bar Button

    private func installBadgeDotLayer(on button: NSStatusBarButton) {
        button.wantsLayer = true
        let dot = CALayer()
        dot.backgroundColor = NSColor.systemRed.cgColor
        dot.borderColor = NSColor.black.withAlphaComponent(0.28).cgColor
        dot.borderWidth = 0.5
        dot.cornerRadius = 2.75
        dot.isHidden = true
        dot.zPosition = 10
        button.layer?.addSublayer(dot)
        self.badgeDotLayer = dot
    }

    private func updateBadgeDot(on button: NSStatusBarButton, visible: Bool) {
        if badgeDotLayer == nil {
            installBadgeDotLayer(on: button)
        }
        guard let dot = badgeDotLayer else { return }
        let dotSize: CGFloat = 5.5
        let bounds = button.bounds
        let x = max(0, bounds.width - dotSize - 2.5)
        let y = button.isFlipped ? 2.5 : max(0, bounds.height - dotSize - 2.5)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.frame = CGRect(x: x, y: y, width: dotSize, height: dotSize)
        dot.isHidden = !visible
        CATransaction.commit()
    }

    // MARK: - Native Button Click Handling (macOS 27 NSSceneStatusItem compatible)

    @objc private func handleStatusBarClick() {
        let event = NSApp.currentEvent
        let isSecondary = event?.type == .rightMouseUp
            || event?.modifierFlags.contains(.control) == true
            || event?.modifierFlags.contains(.option) == true

        if isSecondary {
            dismissHiddenAppsPopup()
            closeGuidePopover()
            showContextMenu()
        } else {
            coordinator.toggle()
        }
    }

    // MARK: - Guide & Permissions Popover

    public func showGuidePopover() {
        guard let button = toggleItem?.button else { return }
        dismissHiddenAppsPopup()
        coordinator.refreshPermissions()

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
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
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

    // MARK: - Native Context Menu

    private func showContextMenu() {
        guard let item = toggleItem, let button = item.button else { return }
        coordinator.refreshPermissions()
        let menu = buildContextMenu()
        menu.delegate = self
        coordinator.setMenuOrPopoverActive(true)
        item.menu = menu
        button.performClick(nil)
        item.menu = nil
    }

    public func menuDidClose(_ menu: NSMenu) {
        toggleItem?.menu = nil
        coordinator.setMenuOrPopoverActive(false)
    }

    private func buildContextMenu() -> NSMenu {
        let l10n = L10n.shared
        let settings = coordinator.settings
        let menu = NSMenu()

        let toggleTitle = coordinator.isCollapsed ? l10n.t("action.expand") : l10n.t("action.collapse")
        let toggleMenuItem = NSMenuItem(title: toggleTitle, action: #selector(menuToggleInline), keyEquivalent: "")
        toggleMenuItem.target = self
        menu.addItem(toggleMenuItem)

        if coordinator.usesNativeHidingEngine {
            if !coordinator.hasFullDiskAccess {
                let permItem = NSMenuItem(
                    title: l10n.t("menu.permissions_required"),
                    action: #selector(menuShowGuide),
                    keyEquivalent: ""
                )
                permItem.target = self
                menu.addItem(permItem)
            } else {
                let apps = coordinator.trackedThirdPartyApps()
                let appsMenu = NSMenu()
                if apps.isEmpty {
                    let empty = NSMenuItem(title: l10n.t("menu.tucked_apps.empty"), action: nil, keyEquivalent: "")
                    empty.isEnabled = false
                    appsMenu.addItem(empty)
                } else {
                    for app in apps {
                        let item = NSMenuItem(
                            title: app.displayName,
                            action: #selector(menuToggleApp(_:)),
                            keyEquivalent: ""
                        )
                        item.target = self
                        item.representedObject = app.bundleID
                        item.state = coordinator.isAppMarkedForTuck(app.bundleID) ? .on : .off
                        appsMenu.addItem(item)
                    }
                }
                let count = coordinator.runningHiddenBundleIDs.count
                let rootTitle = count > 0
                    ? l10n.t("menu.tucked_apps.count", ["count": "\(count)"])
                    : l10n.t("menu.tucked_apps")
                let appsRoot = NSMenuItem(title: rootTitle, action: nil, keyEquivalent: "")
                appsRoot.submenu = appsMenu
                menu.addItem(appsRoot)
            }
        }

        menu.addItem(.separator())

        // Display mode submenu (Menu bar inline / Thaw-style popup bar / Vertical popup list)
        let revealMenu = NSMenu()
        for style in RevealStyle.allCases {
            let item = NSMenuItem(
                title: l10n.t("menu.reveal_style.\(style.rawValue)"),
                action: #selector(menuSelectRevealStyle(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = style.rawValue
            item.state = (settings.revealStyle == style) ? .on : .off
            revealMenu.addItem(item)
        }
        let revealRoot = NSMenuItem(title: l10n.t("menu.reveal_style"), action: nil, keyEquivalent: "")
        revealRoot.submenu = revealMenu
        menu.addItem(revealRoot)

        // Popup icon size slider submenu (applies to both popup bar and popup list)
        let iconSizeMenu = NSMenu()
        iconSizeMenu.addItem(makeIconSizeSliderMenuItem(currentSize: settings.popupIconSize))
        let iconSizeRoot = NSMenuItem(title: l10n.t("menu.popup_icon_size"), action: nil, keyEquivalent: "")
        iconSizeRoot.submenu = iconSizeMenu
        menu.addItem(iconSizeRoot)

        // macOS Liquid Glass toggle (when available on macOS 26+)
        if GlassEffectSupport.isAvailable {
            let glassItem = NSMenuItem(
                title: l10n.t("menu.glass_effect"),
                action: #selector(menuToggleGlassEffect),
                keyEquivalent: ""
            )
            glassItem.target = self
            glassItem.state = settings.useGlassEffect ? .on : .off
            menu.addItem(glassItem)
        }

        // Notification badge toggle
        let badgeItem = NSMenuItem(
            title: l10n.t("menu.notification_badge"),
            action: #selector(menuToggleNotificationBadge),
            keyEquivalent: ""
        )
        badgeItem.target = self
        badgeItem.state = settings.showNotificationBadge ? .on : .off
        menu.addItem(badgeItem)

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

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.3.1"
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

    @objc private func menuToggleInline() {
        if coordinator.isCollapsed {
            coordinator.expand()
        } else {
            coordinator.collapse()
        }
    }

    @objc private func menuToggleApp(_ sender: NSMenuItem) {
        guard let bundleID = sender.representedObject as? String else { return }
        coordinator.toggleAppVisibilitySelection(bundleID)
    }

    private func makeIconSizeSliderMenuItem(currentSize: Int) -> NSMenuItem {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 214, height: 30))

        let slider = NSSlider(
            value: Double(currentSize),
            minValue: Double(TuckBarSettings.minPopupIconSize),
            maxValue: Double(TuckBarSettings.maxPopupIconSize),
            target: self,
            action: #selector(menuIconSizeSliderChanged(_:))
        )
        slider.isContinuous = true
        slider.controlSize = .small
        slider.translatesAutoresizingMaskIntoConstraints = false

        let valueLabel = NSTextField(
            labelWithString: L10n.shared.t("unit.pt", ["value": "\(currentSize)"])
        )
        valueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        valueLabel.textColor = .secondaryLabelColor
        valueLabel.alignment = .right
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        self.menuIconSizeValueLabel = valueLabel

        container.addSubview(slider)
        container.addSubview(valueLabel)
        NSLayoutConstraint.activate([
            slider.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            slider.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            slider.trailingAnchor.constraint(equalTo: valueLabel.leadingAnchor, constant: -8),
            valueLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            valueLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            valueLabel.widthAnchor.constraint(equalToConstant: 38)
        ])

        let item = NSMenuItem()
        item.view = container
        return item
    }

    @objc private func menuIconSizeSliderChanged(_ sender: NSSlider) {
        let newSize = TuckBarSettings.clampedPopupIconSize(Int(sender.doubleValue.rounded()))
        menuIconSizeValueLabel?.stringValue = L10n.shared.t("unit.pt", ["value": "\(newSize)"])
        if newSize != coordinator.settings.popupIconSize {
            coordinator.updateSettings { $0.popupIconSize = newSize }
        }
    }

    @objc private func menuSelectRevealStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let style = RevealStyle(rawValue: raw) else { return }
        coordinator.updateSettings { $0.revealStyle = style }
    }

    @objc private func menuToggleGlassEffect() {
        coordinator.updateSettings { $0.useGlassEffect.toggle() }
    }

    @objc private func menuToggleNotificationBadge() {
        coordinator.updateSettings { $0.showNotificationBadge.toggle() }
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
