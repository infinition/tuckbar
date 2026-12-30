import Foundation
import AppKit
import Combine
import Darwin
import os
import ServiceManagement

@MainActor
public final class TuckCoordinator: ObservableObject {
    public static let shared = TuckCoordinator()

    private static let logger = Logger(subsystem: "com.infinition.TuckBar", category: "state")

    @Published public var settings: TuckBarSettings
    @Published public private(set) var isCollapsed: Bool = false
    @Published public private(set) var hasFullDiskAccess: Bool = false
    @Published public private(set) var hasAccessibilityAccess: Bool = false
    @Published public internal(set) var activeHiddenBundleIDs: Set<String> = []
    @Published public private(set) var hiddenAppBadges: [String: String] = [:]
    @Published public private(set) var isPopupVisible: Bool = false

    public let usesNativeHidingEngine: Bool

    private let settingsStore: SettingsStore
    private let bridge: MenuBarVisibilityBridge
    private let runningBundleIDsProvider: (pid_t?) -> Set<String>
    private let isDemoMode: Bool
    private let activityMonitor = MenuBarActivityMonitor()
    private let tempRevealMonitor = MenuBarActivityMonitor()

    private var statusBarController: StatusBarController?
    private var collapseTask: Task<Void, Never>?
    private var tempRevealTask: Task<Void, Never>?
    private var badgeScanTask: Task<Void, Never>?
    private var badgeTimer: Timer?
    private var signalSources: [DispatchSourceSignal] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    internal var lastKnownAppOrder: [String] = []
    private var temporarilyRevealedBundleID: String?
    private var isStarted = false
    private var isMenuOrPopoverActive = false
    private var lastToggleTimestamp: TimeInterval = 0

    public init(
        settingsStore: SettingsStore = SettingsStore(),
        bridge: MenuBarVisibilityBridge = MenuBarVisibilityBridge(),
        usesNativeHidingEngine: Bool = MenuBarVisibilityBridge.isNativeHidingPlatform,
        isDemoMode: Bool = false,
        runningBundleIDsProvider: @escaping (pid_t?) -> Set<String> = { MenuBarVisibilityBridge.runningBundleIDs(excludingPID: $0) }
    ) {
        self.settingsStore = settingsStore
        self.bridge = bridge
        self.usesNativeHidingEngine = usesNativeHidingEngine
        self.isDemoMode = isDemoMode
        self.runningBundleIDsProvider = runningBundleIDsProvider

        let loaded = settingsStore.load()
        self.settings = loaded
        if !isDemoMode {
            L10n.shared.setLanguage(loaded.language)
        }
    }

    public func start() {
        guard !isStarted, !isDemoMode else { return }
        isStarted = true

        syncLaunchAtLoginStateFromSystem()
        refreshPermissions()
        installTerminationSignals()
        installWorkspaceObservers()

        let controller = StatusBarController(coordinator: self)
        controller.install()
        self.statusBarController = controller

        if usesNativeHidingEngine {
            let orphaned = bridge.currentlyHiddenManaged() ?? bridge.journal.load()
            if !orphaned.isEmpty {
                if settings.collapseAtLaunch && hasFullDiskAccess {
                    bridge.repairHiddenMenuItemLocationsIfNeeded(for: orphaned)
                    activeHiddenBundleIDs = orphaned
                    isCollapsed = true
                    controller.applyState()
                    updateBadgeMonitoring()
                    return
                } else {
                    bridge.restoreAllManaged()
                    activeHiddenBundleIDs = []
                }
            }
        }

        if !settings.hasCompletedOnboarding || (usesNativeHidingEngine && !hasFullDiskAccess) {
            isCollapsed = false
            controller.applyState()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.statusBarController?.showGuidePopover()
            }
        } else if settings.collapseAtLaunch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) { [weak self] in
                self?.collapse()
            }
        } else {
            isCollapsed = false
            controller.applyState()
        }
    }

    public func shutdown() {
        cancelAutoCollapse()
        cancelTemporaryReveal(rehide: false)
        stopBadgeMonitoring()
        collapseTask?.cancel()
        collapseTask = nil
        statusBarController?.dismissHiddenAppsPopup(notify: false)
        isPopupVisible = false
        if usesNativeHidingEngine && !isDemoMode {
            bridge.restoreAllManaged()
            activeHiddenBundleIDs = []
        }
        for source in signalSources {
            source.cancel()
        }
        signalSources.removeAll()
        removeWorkspaceObservers()
        statusBarController?.uninstall()
        statusBarController = nil
        isStarted = false
    }

    public func refreshPermissions() {
        guard !isDemoMode else { return }
        if usesNativeHidingEngine {
            hasFullDiskAccess = bridge.hasFullDiskAccess()
            hasAccessibilityAccess = bridge.hasAccessibilityAccess()
        } else {
            hasFullDiskAccess = true
            hasAccessibilityAccess = true
        }
    }

    public func requestContainerAccess() {
        let granted = bridge.requestContainerWriteAccess()
        hasFullDiskAccess = granted
        if !granted {
            bridge.openFullDiskAccessSettings()
        }
    }

    public func openFullDiskAccessSettings() {
        bridge.openFullDiskAccessSettings()
    }

    public func requestOrOpenAccessibilitySettings() {
        if !bridge.hasAccessibilityAccess() {
            bridge.requestAccessibilityAccess()
        }
        bridge.openAccessibilitySettings()
    }

    public func relaunchApplication() {
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else { return }
        if usesNativeHidingEngine && !isDemoMode {
            bridge.restoreAllManaged()
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { _, _ in
            Task { @MainActor in
                NSApp.terminate(nil)
            }
        }
    }

    public var runningHiddenBundleIDs: Set<String> {
        runningHiddenBundleIDs(excludingPID: nil)
    }

    private func runningHiddenBundleIDs(excludingPID: pid_t?) -> Set<String> {
        guard !activeHiddenBundleIDs.isEmpty else { return [] }
        let running = runningBundleIDsProvider(excludingPID)
        return activeHiddenBundleIDs.filter { running.contains($0) }
    }

    public func trackedThirdPartyApps() -> [TrackedAppSummary] {
        guard usesNativeHidingEngine, !isDemoMode else { return [] }
        return bridge.listTrackedThirdPartyApps(
            excluding: Bundle.main.bundleIdentifier,
            runningBundleIDs: runningBundleIDsProvider(nil)
        )
    }

    /// Deduplicates scanned app order while optionally preserving previously known positions.
    public static func mergedAppOrder(
        existing: [String],
        scanned: [String],
        preserveExisting: Bool
    ) -> [String] {
        var result: [String] = []
        var seen = Set<String>()

        let sources: [[String]] = preserveExisting ? [existing, scanned] : [scanned]
        for list in sources {
            for id in list where !id.isEmpty && seen.insert(id).inserted {
                result.append(id)
            }
        }
        return result
    }

    public func hiddenAppItems(for style: RevealStyle) -> [HiddenAppItem] {
        let ids = runningHiddenBundleIDs
        guard !ids.isEmpty else { return [] }

        let orderedIDs: [String]
        if style == .popupBar {
            let orderIndex = Dictionary(
                lastKnownAppOrder.enumerated().map { ($1, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            orderedIDs = ids.sorted { lhs, rhs in
                switch (orderIndex[lhs], orderIndex[rhs]) {
                case let (l?, r?):
                    return l < r
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return MenuBarVisibilityBridge.displayName(for: lhs)
                        .localizedCaseInsensitiveCompare(MenuBarVisibilityBridge.displayName(for: rhs)) == .orderedAscending
                }
            }
        } else {
            orderedIDs = ids.sorted { lhs, rhs in
                MenuBarVisibilityBridge.displayName(for: lhs)
                    .localizedCaseInsensitiveCompare(MenuBarVisibilityBridge.displayName(for: rhs)) == .orderedAscending
            }
        }

        return orderedIDs.map { bundleID in
            HiddenAppItem(
                bundleID: bundleID,
                displayName: MenuBarVisibilityBridge.displayName(for: bundleID),
                badgeLabel: settings.showNotificationBadge ? hiddenAppBadges[bundleID] : nil
            )
        }
    }

    public func toggleAppVisibilitySelection(_ bundleID: String) {
        let currentlyTucked = isAppMarkedForTuck(bundleID)
        updateSettings { s in
            if currentlyTucked {
                s.pinnedHiddenBundleIDs.removeAll { $0 == bundleID }
                if !s.excludedBundleIDs.contains(bundleID) {
                    s.excludedBundleIDs.append(bundleID)
                }
            } else {
                s.excludedBundleIDs.removeAll { $0 == bundleID }
                if !s.pinnedHiddenBundleIDs.contains(bundleID) {
                    s.pinnedHiddenBundleIDs.append(bundleID)
                }
            }
        }
        if isCollapsed && usesNativeHidingEngine {
            collapse(scanLeftApps: false)
        }
    }

    public func isAppMarkedForTuck(_ bundleID: String) -> Bool {
        if settings.excludedBundleIDs.contains(bundleID) {
            return false
        }
        return activeHiddenBundleIDs.contains(bundleID) || settings.pinnedHiddenBundleIDs.contains(bundleID)
    }

    public func toggle() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastToggleTimestamp >= 0.25 else {
            Self.logger.debug("Ignored rapid duplicate toggle")
            return
        }
        lastToggleTimestamp = now

        if settings.revealStyle == .inline {
            if isCollapsed {
                expand()
            } else {
                collapse()
            }
            return
        }

        // Popup Bar / Popup List mode: icons remain tucked in the main menu bar
        // while left-click toggles the floating popup.
        if isPopupVisible {
            dismissHiddenAppsPopup()
        } else if isCollapsed {
            showHiddenAppsPopup()
        } else {
            collapse()
        }
    }

    public func showHiddenAppsPopup() {
        guard settings.revealStyle != .inline else {
            expand()
            return
        }
        cancelTemporaryReveal(rehide: true)
        statusBarController?.closeGuidePopover()
        isPopupVisible = true
        statusBarController?.showHiddenAppsPopup(style: settings.revealStyle)

        if settings.showNotificationBadge && !activeHiddenBundleIDs.isEmpty {
            triggerImmediateBadgeScan(refreshPopupIfOpen: true)
        }
        absorbNewLeftAppsIfNeeded()
    }

    public func unhideAppFromPopup(_ bundleID: String) {
        Self.logger.notice("Unhiding app dragged out of popup: \(bundleID, privacy: .public)")
        if temporarilyRevealedBundleID == bundleID {
            cancelTemporaryReveal(rehide: false)
        }

        updateSettings { s in
            s.pinnedHiddenBundleIDs.removeAll { $0 == bundleID }
            if !s.excludedBundleIDs.contains(bundleID) {
                s.excludedBundleIDs.append(bundleID)
            }
        }

        if usesNativeHidingEngine && !isDemoMode {
            bridge.unhidePermanently(bundleID: bundleID)
        }

        activeHiddenBundleIDs.remove(bundleID)
        hiddenAppBadges.removeValue(forKey: bundleID)

        if activeHiddenBundleIDs.isEmpty {
            isCollapsed = false
            dismissHiddenAppsPopup()
        } else if runningHiddenBundleIDs.isEmpty {
            dismissHiddenAppsPopup()
        } else if isPopupVisible && settings.revealStyle != .inline {
            statusBarController?.showHiddenAppsPopup(style: settings.revealStyle)
        }

        statusBarController?.applyState()
        updateBadgeMonitoring()
    }

    private func absorbNewLeftAppsIfNeeded() {
        guard usesNativeHidingEngine,
              !isDemoMode,
              isCollapsed,
              hasFullDiskAccess,
              hasAccessibilityAccess,
              let boundary = statusBarController?.toggleBoundaryMetrics() else {
            return
        }

        let excluded = Set(settings.excludedBundleIDs)
        let currentHidden = activeHiddenBundleIDs
        let pinned = settings.pinnedHiddenBundleIDs
        let selfBundleID = Bundle.main.bundleIdentifier

        Task { @MainActor [weak self] in
            guard let self else { return }
            let leftApps = await self.bridge.scanAppsLeftOf(
                boundaryX: boundary.minX,
                menuBarMaxY: boundary.menuBarMaxY
            )
            let newCandidates = leftApps.filter { app in
                !excluded.contains(app.bundleID)
                    && !currentHidden.contains(app.bundleID)
                    && !app.parentBundleIDs.contains(where: { excluded.contains($0) || currentHidden.contains($0) })
            }
            guard !newCandidates.isEmpty, self.isCollapsed else { return }

            var desired: [(bundleID: String, parentBundleIDs: [String])] = newCandidates.map {
                ($0.bundleID, $0.parentBundleIDs)
            }
            for id in currentHidden where !excluded.contains(id) {
                desired.append((id, []))
            }
            for id in pinned where !excluded.contains(id) {
                desired.append((id, []))
            }

            if let updated = try? self.bridge.applyConcealment(
                desiredApps: desired,
                excludedBundleIDs: excluded,
                selfBundleID: selfBundleID
            ), updated != self.activeHiddenBundleIDs {
                self.activeHiddenBundleIDs = updated
                let appended = newCandidates.flatMap { [$0.bundleID] + $0.parentBundleIDs }
                self.lastKnownAppOrder = Self.mergedAppOrder(
                    existing: self.lastKnownAppOrder,
                    scanned: appended,
                    preserveExisting: true
                )
                self.statusBarController?.applyState()
                if self.isPopupVisible && self.settings.revealStyle != .inline {
                    self.statusBarController?.showHiddenAppsPopup(style: self.settings.revealStyle)
                }
                self.updateBadgeMonitoring()
            }
        }
    }

    public func dismissHiddenAppsPopup() {
        isPopupVisible = false
        statusBarController?.dismissHiddenAppsPopup(notify: false)
    }

    public func handlePopupDismissed() {
        isPopupVisible = false
    }

    public func triggerHiddenAppFromPopup(_ bundleID: String, isRightClick: Bool) {
        dismissHiddenAppsPopup()

        if !usesNativeHidingEngine {
            expand()
            return
        }

        guard !isDemoMode else { return }

        refreshPermissions()
        guard hasAccessibilityAccess else {
            Self.logger.warning("Popup click requires Accessibility access")
            statusBarController?.showGuidePopover()
            return
        }

        cancelTemporaryReveal(rehide: true)

        let targetPIDs = Set(MenuBarVisibilityBridge.matchingPIDs(for: bundleID))
        let baselineBeforeReveal = Set(MenuBarActivityMonitor.captureOnScreenWindows().map(\.windowID))
        guard bridge.temporarilyShow(bundleID: bundleID) else { return }

        temporarilyRevealedBundleID = bundleID
        let menuBarMaxY = statusBarController?.toggleBoundaryMetrics()?.menuBarMaxY ?? 54

        tempRevealTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let clicked = await self.bridge.triggerStatusItemClick(
                bundleID: bundleID,
                rightClick: isRightClick,
                menuBarMaxY: menuBarMaxY,
                baselineWindowIDs: baselineBeforeReveal
            )
            guard !Task.isCancelled, self.temporarilyRevealedBundleID == bundleID else { return }

            let idleDelay: TimeInterval = clicked ? 1.5 : 4.0

            self.tempRevealMonitor.start(
                idleTimeout: idleDelay,
                baselineWindowIDs: baselineBeforeReveal,
                trackedPIDs: targetPIDs,
                popupFrameProvider: { [weak self] in self?.statusBarController?.popupPanelFrame },
                isOwnUIActive: { [weak self] in self?.isMenuOrPopoverActive ?? false },
                onIdleTimeout: { [weak self] in
                    self?.finishTemporaryReveal(bundleID: bundleID)
                }
            )
        }
    }

    private func finishTemporaryReveal(bundleID: String) {
        guard temporarilyRevealedBundleID == bundleID else { return }
        temporarilyRevealedBundleID = nil
        tempRevealTask?.cancel()
        tempRevealTask = nil
        tempRevealMonitor.stop()

        guard isCollapsed, usesNativeHidingEngine, activeHiddenBundleIDs.contains(bundleID) else { return }
        bridge.rehideSingleApp(bundleID: bundleID)
        if settings.showNotificationBadge {
            triggerImmediateBadgeScan(refreshPopupIfOpen: false)
        }
    }

    private func cancelTemporaryReveal(rehide: Bool) {
        tempRevealTask?.cancel()
        tempRevealTask = nil
        tempRevealMonitor.stop()
        if let active = temporarilyRevealedBundleID {
            temporarilyRevealedBundleID = nil
            if rehide && usesNativeHidingEngine && activeHiddenBundleIDs.contains(active) {
                bridge.rehideSingleApp(bundleID: active)
            }
        }
    }

    public func expand() {
        Self.logger.info("Expanding menu bar (autoCollapse=\(self.settings.autoCollapseSeconds, privacy: .public)s)")
        dismissHiddenAppsPopup()
        cancelTemporaryReveal(rehide: false)
        stopBadgeMonitoring()
        collapseTask?.cancel()
        collapseTask = nil
        if usesNativeHidingEngine && !isDemoMode {
            bridge.restoreAllManaged()
            activeHiddenBundleIDs = []
        }
        hiddenAppBadges = [:]
        isCollapsed = false
        statusBarController?.applyState()
        scheduleAutoCollapseIfNeeded()
    }

    public func collapse(scanLeftApps: Bool = true) {
        Self.logger.info("Collapsing menu bar (scanLeftApps=\(scanLeftApps, privacy: .public))")
        dismissHiddenAppsPopup()
        cancelAutoCollapse()
        cancelTemporaryReveal(rehide: false)
        collapseTask?.cancel()

        if !usesNativeHidingEngine {
            isCollapsed = true
            statusBarController?.applyState()
            return
        }

        guard !isDemoMode else {
            isCollapsed = true
            return
        }

        refreshPermissions()
        guard hasFullDiskAccess else {
            isCollapsed = false
            statusBarController?.applyState()
            statusBarController?.showGuidePopover()
            return
        }

        let wasCollapsed = isCollapsed
        let boundary = scanLeftApps ? statusBarController?.toggleBoundaryMetrics() : nil
        let pinned = settings.pinnedHiddenBundleIDs
        let excluded = Set(settings.excludedBundleIDs)
        let previouslyHidden = wasCollapsed
            ? activeHiddenBundleIDs.union(bridge.journal.load())
            : Set<String>()
        let selfBundleID = Bundle.main.bundleIdentifier

        collapseTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var desired: [(bundleID: String, parentBundleIDs: [String])] = []
            var scannedOrder: [String] = []
            var seenScanned = Set<String>()

            if scanLeftApps, self.hasAccessibilityAccess, let boundary {
                let leftApps = await self.bridge.scanAppsLeftOf(
                    boundaryX: boundary.minX,
                    menuBarMaxY: boundary.menuBarMaxY
                )
                for app in leftApps where !excluded.contains(app.bundleID) {
                    desired.append((app.bundleID, app.parentBundleIDs))
                    if seenScanned.insert(app.bundleID).inserted {
                        scannedOrder.append(app.bundleID)
                    }
                    for parent in app.parentBundleIDs where seenScanned.insert(parent).inserted {
                        scannedOrder.append(parent)
                    }
                }
            }

            if !scannedOrder.isEmpty {
                self.lastKnownAppOrder = Self.mergedAppOrder(
                    existing: self.lastKnownAppOrder,
                    scanned: scannedOrder,
                    preserveExisting: wasCollapsed
                )
            }

            for bundleID in previouslyHidden where !excluded.contains(bundleID) {
                desired.append((bundleID, []))
            }

            for bundleID in pinned where !excluded.contains(bundleID) {
                desired.append((bundleID, []))
            }

            guard !Task.isCancelled else { return }

            if desired.isEmpty && !wasCollapsed && !self.hasAccessibilityAccess {
                self.isCollapsed = false
                self.statusBarController?.applyState()
                self.statusBarController?.showGuidePopover()
                return
            }

            do {
                let hidden = try self.bridge.applyConcealment(
                    desiredApps: desired,
                    excludedBundleIDs: excluded,
                    selfBundleID: selfBundleID
                )
                Self.logger.notice("Collapsed \(hidden.count, privacy: .public) apps: \(hidden.sorted().joined(separator: ", "), privacy: .public)")
                self.activeHiddenBundleIDs = hidden
                self.isCollapsed = !hidden.isEmpty
                self.statusBarController?.applyState()
                self.updateBadgeMonitoring()
            } catch {
                Self.logger.error("Collapse failed: \(String(describing: error), privacy: .public)")
                self.hasFullDiskAccess = self.bridge.hasFullDiskAccess()
                self.isCollapsed = false
                self.statusBarController?.applyState()
                self.statusBarController?.showGuidePopover()
            }
        }
    }

    public func completeOnboardingAndTuck() {
        updateSettings { $0.hasCompletedOnboarding = true }
        statusBarController?.closeGuidePopover()
        collapse()
    }

    public func setMenuOrPopoverActive(_ active: Bool) {
        isMenuOrPopoverActive = active
        if active {
            cancelAutoCollapse()
        } else if !isCollapsed {
            scheduleAutoCollapseIfNeeded()
        }
    }

    public func showGuide() {
        dismissHiddenAppsPopup()
        refreshPermissions()
        statusBarController?.showGuidePopover()
    }

    public func resetIconLayout() {
        dismissHiddenAppsPopup()
        cancelAutoCollapse()
        cancelTemporaryReveal(rehide: false)
        stopBadgeMonitoring()
        collapseTask?.cancel()
        if usesNativeHidingEngine && !isDemoMode {
            bridge.restoreAllManaged()
            activeHiddenBundleIDs = []
        }
        hiddenAppBadges = [:]
        isCollapsed = false
        statusBarController?.resetLayout()
    }

    public func updateSettings(_ mutate: (inout TuckBarSettings) -> Void) {
        var next = settings
        mutate(&next)
        next.popupIconSize = TuckBarSettings.clampedPopupIconSize(next.popupIconSize)

        let languageChanged = next.language != settings.language
        let loginChanged = next.launchAtLogin != settings.launchAtLogin
        let autoChanged = next.autoCollapseSeconds != settings.autoCollapseSeconds
        let revealStyleChanged = next.revealStyle != settings.revealStyle
        let popupIconSizeChanged = next.popupIconSize != settings.popupIconSize
        let glassChanged = next.useGlassEffect != settings.useGlassEffect
        let badgeChanged = next.showNotificationBadge != settings.showNotificationBadge

        settings = next
        settingsStore.save(next)

        if languageChanged {
            L10n.shared.setLanguage(next.language)
        }
        if loginChanged {
            applyLaunchAtLogin(next.launchAtLogin)
        }
        if autoChanged && !isCollapsed && !isMenuOrPopoverActive {
            scheduleAutoCollapseIfNeeded()
        }
        if badgeChanged {
            updateBadgeMonitoring()
        }
        if revealStyleChanged && next.revealStyle == .inline {
            dismissHiddenAppsPopup()
        } else if (revealStyleChanged || popupIconSizeChanged || glassChanged || badgeChanged) && isPopupVisible && next.revealStyle != .inline {
            statusBarController?.showHiddenAppsPopup(style: next.revealStyle)
        }

        statusBarController?.applyState()
    }

    public func selfPhysicalFootprintBytes() -> UInt64 {
        var rusage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &rusage) { ptr -> Int32 in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rusagePtr in
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, rusagePtr)
            }
        }
        return result == 0 ? rusage.ri_phys_footprint : 0
    }

    public func quitApplication() {
        NSApp.terminate(nil)
    }

    // MARK: - Smart Activity-Aware Auto-Collapse (Zero Timers While Collapsed)

    private func scheduleAutoCollapseIfNeeded() {
        cancelAutoCollapse()
        guard !isDemoMode, !isCollapsed, !isMenuOrPopoverActive else { return }
        let delay = settings.autoCollapseSeconds
        guard delay > 0 else { return }

        activityMonitor.start(
            idleTimeout: TimeInterval(delay),
            popupFrameProvider: { [weak self] in self?.statusBarController?.popupPanelFrame },
            isOwnUIActive: { [weak self] in self?.isMenuOrPopoverActive ?? false },
            onIdleTimeout: { [weak self] in
                guard let self, !self.isCollapsed, !self.isMenuOrPopoverActive else { return }
                self.collapse()
            }
        )
    }

    private func cancelAutoCollapse() {
        activityMonitor.stop()
    }

    // MARK: - Optional Notification Badge Monitoring (Active Only When Enabled & Collapsed)

    private func updateBadgeMonitoring() {
        stopBadgeMonitoring()
        guard !isDemoMode,
              settings.showNotificationBadge,
              isCollapsed,
              !runningHiddenBundleIDs.isEmpty else {
            if !hiddenAppBadges.isEmpty {
                hiddenAppBadges = [:]
                statusBarController?.applyState()
            }
            return
        }

        triggerImmediateBadgeScan(refreshPopupIfOpen: true)

        let timer = Timer(timeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.triggerImmediateBadgeScan(refreshPopupIfOpen: true)
            }
        }
        timer.tolerance = 1.5
        RunLoop.main.add(timer, forMode: .common)
        self.badgeTimer = timer
    }

    private func stopBadgeMonitoring() {
        badgeTimer?.invalidate()
        badgeTimer = nil
        badgeScanTask?.cancel()
        badgeScanTask = nil
    }

    private func triggerImmediateBadgeScan(refreshPopupIfOpen: Bool) {
        let targets = runningHiddenBundleIDs
        guard !isDemoMode, settings.showNotificationBadge, !targets.isEmpty else {
            if !hiddenAppBadges.isEmpty {
                hiddenAppBadges = [:]
                statusBarController?.applyState()
            }
            return
        }
        badgeScanTask?.cancel()
        badgeScanTask = Task { @MainActor [weak self] in
            let badges = await NotificationBadgeDetector.scanBadges(for: targets)
            guard let self, !Task.isCancelled else { return }
            if self.hiddenAppBadges != badges {
                self.hiddenAppBadges = badges
                self.statusBarController?.applyState()
                if refreshPopupIfOpen && self.isPopupVisible && self.settings.revealStyle != .inline {
                    self.statusBarController?.showHiddenAppsPopup(style: self.settings.revealStyle)
                }
            }
        }
    }

    // MARK: - Running App Lifecycle Observers (Zero Polling)

    private func installWorkspaceObservers() {
        removeWorkspaceObservers()
        let center = NSWorkspace.shared.notificationCenter

        let terminateObs = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            Task { @MainActor [weak self] in
                self?.handleWorkspaceAppTerminated(pid: pid)
            }
        }

        let launchObs = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleWorkspaceAppLaunched()
            }
        }

        workspaceObservers = [terminateObs, launchObs]
    }

    private func removeWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            center.removeObserver(obs)
        }
        workspaceObservers.removeAll()
    }

    private func handleWorkspaceAppTerminated(pid: pid_t?) {
        guard isCollapsed else { return }
        let running = runningHiddenBundleIDs(excludingPID: pid)
        let filteredBadges = hiddenAppBadges.filter { running.contains($0.key) }
        if filteredBadges != hiddenAppBadges {
            hiddenAppBadges = filteredBadges
        }
        statusBarController?.applyState()
        if isPopupVisible && settings.revealStyle != .inline {
            statusBarController?.showHiddenAppsPopup(style: settings.revealStyle)
        }
        if settings.showNotificationBadge {
            updateBadgeMonitoring()
        }
    }

    private func handleWorkspaceAppLaunched() {
        guard isCollapsed else { return }
        statusBarController?.applyState()
        if isPopupVisible && settings.revealStyle != .inline {
            statusBarController?.showHiddenAppsPopup(style: settings.revealStyle)
        }
        if settings.showNotificationBadge {
            updateBadgeMonitoring()
        }
    }

    // MARK: - Clean Signal Handling (Restore Icons on SIGTERM/SIGINT)

    private func installTerminationSignals() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                NSApp.terminate(nil)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: - Launch at Login

    private func syncLaunchAtLoginStateFromSystem() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let enabled = SMAppService.mainApp.status == .enabled
        if settings.launchAtLogin != enabled {
            settings.launchAtLogin = enabled
            settingsStore.save(settings)
        }
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            let actual = SMAppService.mainApp.status == .enabled
            if settings.launchAtLogin != actual {
                settings.launchAtLogin = actual
                settingsStore.save(settings)
            }
        }
    }

    public static func makeDemoCoordinator() -> TuckCoordinator {
        let suiteName = "com.infinition.TuckBar.demo.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        let store = SettingsStore(defaults: defaults, storageKey: "demo")
        let journal = HiddenAppsJournal(defaults: defaults, storageKey: "demoJournal")
        let coord = TuckCoordinator(
            settingsStore: store,
            bridge: MenuBarVisibilityBridge(journal: journal),
            usesNativeHidingEngine: true,
            isDemoMode: true
        )
        coord.hasFullDiskAccess = true
        coord.hasAccessibilityAccess = true
        coord.settings = TuckBarSettings(
            autoCollapseSeconds: 10,
            collapseAtLaunch: true,
            iconStyle: .infinity,
            revealStyle: .popupBar,
            useGlassEffect: true,
            showNotificationBadge: true,
            showDividerWhenExpanded: true,
            launchAtLogin: true,
            language: .en,
            hasCompletedOnboarding: true
        )
        return coord
    }
}
