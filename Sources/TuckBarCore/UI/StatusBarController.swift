import AppKit
import SwiftUI

@MainActor
public final class StatusBarController: NSObject, NSMenuDelegate, NSPopoverDelegate {
    private static let toggleAutosaveName = "com.infinition.TuckBar.toggle"
    private static let separatorAutosaveName = "com.infinition.TuckBar.separator"

    private unowned let coordinator: TuckCoordinator
    private var toggleItem: NSStatusItem?
    private var separatorItem: NSStatusItem?
    private var guidePopover: NSPopover?

    public init(coordinator: TuckCoordinator) {
        self.coordinator = coordinator
        super.init()
    }

    public func install() {
        guard toggleItem == nil else { return }

        // Create toggle item FIRST, then separator SECOND.
        // macOS places newly created status items to the LEFT of existing ones,
        // so the separator naturally lands immediately to the left of the infinity icon.
        let toggle = NSStatusBar.system.statusItem(withLength: TuckLayoutPolicy.toggleItemLength)
        toggle.autosaveName = Self.toggleAutosaveName
        if let button = toggle.button {
            button.target = self
            button.action = #selector(handleToggleClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
        }

        let separator = NSStatusBar.system.statusItem(withLength: TuckLayoutPolicy.expandedDividerVisibleLength)
        separator.autosaveName = Self.separatorAutosaveName
        if let sepButton = separator.button {
            sepButton.imagePosition = .imageOnly
            sepButton.isEnabled = false
        }

        self.toggleItem = toggle
        self.separatorItem = separator
        applyState()
    }

    public func uninstall() {
        closeGuidePopover()
        if let separator = separatorItem {
            NSStatusBar.system.removeStatusItem(separator)
        }
        if let toggle = toggleItem {
            NSStatusBar.system.removeStatusItem(toggle)
        }
        separatorItem = nil
        toggleItem = nil
    }

    public func resetLayout() {
        uninstall()
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "NSStatusItem Preferred Position \(Self.toggleAutosaveName)")
        defaults.removeObject(forKey: "NSStatusItem Preferred Position \(Self.separatorAutosaveName)")
        install()
    }

    public func isSeparatorLeftOfToggle() -> Bool {
        let sepX = separatorItem?.button?.window?.frame.minX
        let togX = toggleItem?.button?.window?.frame.minX
        return TuckLayoutPolicy.canSafelyCollapse(separatorMinX: sepX, toggleMinX: togX)
    }

    public func applyState() {
        let l10n = L10n.shared
        let collapsed = coordinator.isCollapsed
        let settings = coordinator.settings

        if let toggle = toggleItem, let button = toggle.button {
            button.image = TuckBarGlyph.toggleImage(style: settings.iconStyle, isCollapsed: collapsed)
            button.alphaValue = collapsed ? 0.92 : 1.0
            if coordinator.isOrderInvalid {
                button.toolTip = l10n.t("tooltip.order_warning")
            } else {
                button.toolTip = collapsed ? l10n.t("tooltip.collapsed") : l10n.t("tooltip.expanded")
            }
        }

        if let separator = separatorItem {
            let targetLength = TuckLayoutPolicy.separatorLength(
                isCollapsed: collapsed,
                showDividerWhenExpanded: settings.showDividerWhenExpanded
            )
            separator.length = targetLength

            if let sepButton = separator.button {
                if collapsed {
                    sepButton.image = nil
                    sepButton.toolTip = nil
                } else {
                    sepButton.image = settings.showDividerWhenExpanded ? TuckBarGlyph.dividerImage() : nil
                    sepButton.toolTip = l10n.t("tooltip.separator")
                }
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
        // Release SwiftUI hosting tree immediately when guide closes so resting RAM stays minimal.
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

    // MARK: - Click & Native Context Menu

    @objc private func handleToggleClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            coordinator.toggle()
            return
        }
        let isRightClick = event.type == .rightMouseUp
            || (event.type == .leftMouseUp && event.modifierFlags.contains(.control))

        if isRightClick {
            closeGuidePopover()
            showContextMenu(anchor: sender)
        } else {
            coordinator.toggle()
        }
    }

    private func showContextMenu(anchor button: NSStatusBarButton) {
        let menu = buildContextMenu()
        menu.delegate = self
        coordinator.setMenuOrPopoverActive(true)
        toggleItem?.menu = menu
        button.performClick(nil)
        toggleItem?.menu = nil
    }

    public func menuDidClose(_ menu: NSMenu) {
        coordinator.setMenuOrPopoverActive(false)
    }

    private func buildContextMenu() -> NSMenu {
        let l10n = L10n.shared
        let settings = coordinator.settings
        let menu = NSMenu()

        let toggleTitle = coordinator.isCollapsed ? l10n.t("action.expand") : l10n.t("action.collapse")
        let toggleMenuItem = NSMenuItem(title: toggleTitle, action: #selector(menuToggle), keyEquivalent: "")
        toggleMenuItem.target = self
        menu.addItem(toggleMenuItem)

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

        // Show divider toggle
        let dividerItem = NSMenuItem(
            title: l10n.t("menu.show_divider"),
            action: #selector(menuToggleDivider),
            keyEquivalent: ""
        )
        dividerItem.target = self
        dividerItem.state = settings.showDividerWhenExpanded ? .on : .off
        menu.addItem(dividerItem)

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

        // Live self-footprint info row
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

    @objc private func menuToggle() {
        coordinator.toggle()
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

    @objc private func menuToggleDivider() {
        coordinator.updateSettings { $0.showDividerWhenExpanded.toggle() }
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
