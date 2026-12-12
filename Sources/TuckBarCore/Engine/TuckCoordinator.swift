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

    private let settingsStore: SettingsStore
    private let isDemoMode: Bool
    private var statusBarController: StatusBarController?
    private var autoCollapseWorkItem: DispatchWorkItem?
    private var isStarted = false
    private var isMenuOrPopoverActive = false
    private var lastToggleTimestamp: TimeInterval = 0

    public init(settingsStore: SettingsStore = SettingsStore(), isDemoMode: Bool = false) {
        self.settingsStore = settingsStore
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

        let controller = StatusBarController(coordinator: self)
        controller.install()
        self.statusBarController = controller

        if !settings.hasCompletedOnboarding {
            isCollapsed = false
            controller.applyState()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.statusBarController?.showGuidePopover()
            }
        } else if settings.collapseAtLaunch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.collapse()
            }
        } else {
            isCollapsed = false
            controller.applyState()
        }
    }

    public func shutdown() {
        cancelAutoCollapse()
        statusBarController?.uninstall()
        statusBarController = nil
        isStarted = false
    }

    public func toggle() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastToggleTimestamp >= 0.30 else {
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
        isCollapsed = false
        statusBarController?.applyState()
        scheduleAutoCollapseIfNeeded()
    }

    public func collapse() {
        Self.logger.info("Collapsing menu bar")
        cancelAutoCollapse()
        isCollapsed = true
        statusBarController?.applyState()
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
        if isCollapsed {
            expand()
        }
        statusBarController?.showGuidePopover()
    }

    public func resetIconLayout() {
        cancelAutoCollapse()
        isCollapsed = false
        statusBarController?.resetLayout()
        scheduleAutoCollapseIfNeeded()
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
        let coord = TuckCoordinator(settingsStore: store, isDemoMode: true)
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
