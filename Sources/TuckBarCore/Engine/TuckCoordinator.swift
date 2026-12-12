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
    @Published public private(set) var activeHiddenBundleIDs: Set<String> = []

    public let usesNativeHidingEngine: Bool

    private let settingsStore: SettingsStore
    private let bridge: MenuBarVisibilityBridge
    private let isDemoMode: Bool
    private var statusBarController: StatusBarController?
    private var autoCollapseWorkItem: DispatchWorkItem?
    private var collapseTask: Task<Void, Never>?
    private var signalSources: [DispatchSourceSignal] = []
    private var isStarted = false
    private var isMenuOrPopoverActive = false
    private var lastToggleTimestamp: TimeInterval = 0

    public init(
        settingsStore: SettingsStore = SettingsStore(),
        bridge: MenuBarVisibilityBridge = MenuBarVisibilityBridge(),
        usesNativeHidingEngine: Bool = MenuBarVisibilityBridge.isNativeHidingPlatform,
        isDemoMode: Bool = false
    ) {
        self.settingsStore = settingsStore
        self.bridge = bridge
        self.usesNativeHidingEngine = usesNativeHidingEngine
        self.isDemoMode = isDemoMode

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

        let controller = StatusBarController(coordinator: self)
        controller.install()
        self.statusBarController = controller

        if usesNativeHidingEngine {
            let orphaned = bridge.journal.load()
            if !orphaned.isEmpty {
                if settings.collapseAtLaunch && hasFullDiskAccess {
                    activeHiddenBundleIDs = orphaned
                    isCollapsed = true
                    controller.applyState()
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
        collapseTask?.cancel()
        collapseTask = nil
        if usesNativeHidingEngine && !isDemoMode {
            bridge.restoreAllManaged()
            activeHiddenBundleIDs = []
        }
        for source in signalSources {
            source.cancel()
        }
        signalSources.removeAll()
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

    public func trackedThirdPartyApps() -> [TrackedAppSummary] {
        guard usesNativeHidingEngine, !isDemoMode else { return [] }
        return bridge.listTrackedThirdPartyApps(excluding: Bundle.main.bundleIdentifier)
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
            collapse()
        }
    }

    public func isAppMarkedForTuck(_ bundleID: String) -> Bool {
        activeHiddenBundleIDs.contains(bundleID) || settings.pinnedHiddenBundleIDs.contains(bundleID)
    }

    public func toggle() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastToggleTimestamp >= 0.25 else {
            Self.logger.debug("Ignored rapid duplicate toggle")
            return
        }
        lastToggleTimestamp = now
        if isCollapsed {
            expand()
        } else {
            collapse()
        }
    }

    public func expand() {
        Self.logger.info("Expanding menu bar (autoCollapse=\(self.settings.autoCollapseSeconds, privacy: .public)s)")
        collapseTask?.cancel()
        collapseTask = nil
        if usesNativeHidingEngine && !isDemoMode {
            bridge.restoreAllManaged()
            activeHiddenBundleIDs = []
        }
        isCollapsed = false
        statusBarController?.applyState()
        scheduleAutoCollapseIfNeeded()
    }

    public func collapse() {
        Self.logger.info("Collapsing menu bar")
        cancelAutoCollapse()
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

        let boundary = statusBarController?.toggleBoundaryMetrics()
        let pinned = settings.pinnedHiddenBundleIDs
        let excluded = Set(settings.excludedBundleIDs)
        let previouslyHidden = isCollapsed ? activeHiddenBundleIDs : []
        let selfBundleID = Bundle.main.bundleIdentifier

        collapseTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var desired: [(bundleID: String, parentBundleIDs: [String])] = []

            if self.hasAccessibilityAccess, let boundary {
                let leftApps = await self.bridge.scanAppsLeftOf(
                    boundaryX: boundary.minX,
                    menuBarMaxY: boundary.menuBarMaxY
                )
                for app in leftApps where !excluded.contains(app.bundleID) {
                    desired.append((app.bundleID, app.parentBundleIDs))
                }
            }

            for bundleID in previouslyHidden where !excluded.contains(bundleID) {
                desired.append((bundleID, []))
            }

            for bundleID in pinned where !excluded.contains(bundleID) {
                desired.append((bundleID, []))
            }

            guard !Task.isCancelled else { return }

            if desired.isEmpty && !self.hasAccessibilityAccess {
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
        refreshPermissions()
        statusBarController?.showGuidePopover()
    }

    public func resetIconLayout() {
        cancelAutoCollapse()
        collapseTask?.cancel()
        if usesNativeHidingEngine && !isDemoMode {
            bridge.restoreAllManaged()
            activeHiddenBundleIDs = []
        }
        isCollapsed = false
        statusBarController?.resetLayout()
    }

    public func updateSettings(_ mutate: (inout TuckBarSettings) -> Void) {
        var next = settings
        mutate(&next)

        let languageChanged = next.language != settings.language
        let loginChanged = next.launchAtLogin != settings.launchAtLogin
        let autoChanged = next.autoCollapseSeconds != settings.autoCollapseSeconds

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

    // MARK: - One-shot Auto-Collapse (Zero Timers While Collapsed)

    private func scheduleAutoCollapseIfNeeded() {
        cancelAutoCollapse()
        guard !isDemoMode, !isCollapsed, !isMenuOrPopoverActive else { return }
        let delay = settings.autoCollapseSeconds
        guard delay > 0 else { return }

        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, !self.isCollapsed, !self.isMenuOrPopoverActive else { return }
                self.collapse()
            }
        }
        autoCollapseWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay), execute: work)
    }

    private func cancelAutoCollapse() {
        autoCollapseWorkItem?.cancel()
        autoCollapseWorkItem = nil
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
            showDividerWhenExpanded: true,
            launchAtLogin: true,
            language: .en,
            hasCompletedOnboarding: true
        )
        return coord
    }
}
