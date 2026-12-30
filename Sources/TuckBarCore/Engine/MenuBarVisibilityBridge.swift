import AppKit
import ApplicationServices
import Darwin
import Foundation
import os

public struct DiscoveredMenuBarApp: Equatable, Sendable {
    public let bundleID: String
    public let parentBundleIDs: [String]
    public let displayName: String
    public let midX: CGFloat

    public init(bundleID: String, parentBundleIDs: [String], displayName: String, midX: CGFloat) {
        self.bundleID = bundleID
        self.parentBundleIDs = parentBundleIDs
        self.displayName = displayName
        self.midX = midX
    }
}

public struct TrackedAppSummary: Equatable, Sendable, Identifiable {
    public var id: String { bundleID }
    public let bundleID: String
    public let displayName: String
    public let isAllowed: Bool

    public init(bundleID: String, displayName: String, isAllowed: Bool) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.isAllowed = isAllowed
    }
}

public enum MenuBarBridgeError: Error, Sendable {
    case apiUnavailable
    case fullDiskAccessRequired
    case syncFailed
}

/// Native macOS 27 menu bar visibility controller and on-demand Accessibility scanner.
/// Zero background timers or polling; scans run strictly when the user collapses or inspects apps.
@MainActor
public final class MenuBarVisibilityBridge {
    private static let logger = Logger(subsystem: "com.infinition.TuckBar", category: "bridge")
    private static let controlCenterAppID = "group.com.apple.controlcenter" as CFString
    private static let trackedAppsKey = "trackedApplications" as CFString
    private static let axScanQueue = DispatchQueue(label: "com.infinition.TuckBar.axScan", qos: .userInitiated)
    nonisolated private static let axTimeoutSeconds: Float = 0.25

    private static let systemIgnoredBundles: Set<String> = [
        "com.apple.MenuBarAgent",
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
        "com.apple.Spotlight",
        "com.apple.Siri",
        "com.apple.WindowManager",
        "com.apple.dock"
    ]

    private typealias PrefCopyFn = @convention(c) (CFString, CFString, CFString, CFString, CFString) -> Unmanaged<CFPropertyList>?
    private typealias PrefSetFn = @convention(c) (CFString, CFPropertyList?, CFString, CFString, CFString, CFString) -> Void
    private typealias PrefSyncFn = @convention(c) (CFString, CFString, CFString, CFString) -> Bool

    private static let containerPrefs: (copy: PrefCopyFn, set: PrefSetFn, sync: PrefSyncFn)? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", RTLD_LAZY),
              let copySym = dlsym(handle, "_CFPreferencesCopyValueWithContainer"),
              let setSym = dlsym(handle, "_CFPreferencesSetValueWithContainer"),
              let syncSym = dlsym(handle, "_CFPreferencesSynchronizeWithContainer") else {
            return nil
        }
        return (
            unsafeBitCast(copySym, to: PrefCopyFn.self),
            unsafeBitCast(setSym, to: PrefSetFn.self),
            unsafeBitCast(syncSym, to: PrefSyncFn.self)
        )
    }()

    private static var controlCenterContainerPath: CFString {
        (NSHomeDirectory() + "/Library/Group Containers/group.com.apple.controlcenter") as CFString
    }

    private static var controlCenterPlistPath: String {
        NSHomeDirectory() + "/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter.plist"
    }

    public static var isNativeHidingPlatform: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }

    public let journal: HiddenAppsJournal

    public init(journal: HiddenAppsJournal = HiddenAppsJournal()) {
        self.journal = journal
    }

    // MARK: - Permissions

    /// Verifies actual write access to Control Center's preference container.
    /// Reading via cfprefsd alone can succeed without write access, while writing requires
    /// opening the container plist so CoreFoundation can issue a file-write-data sandbox extension.
    public func hasFullDiskAccess() -> Bool {
        let fd = Darwin.open(Self.controlCenterPlistPath, O_RDWR)
        if fd >= 0 {
            Darwin.close(fd)
            return true
        }
        return false
    }

    /// Triggers macOS's native "access data from other apps" prompt by opening the container plist.
    /// Returns true immediately if the user grants access.
    @discardableResult
    public func requestContainerWriteAccess() -> Bool {
        let fd = Darwin.open(Self.controlCenterPlistPath, O_RDWR)
        if fd >= 0 {
            Darwin.close(fd)
            return true
        }
        // Fallback read attempt in case the plist needs read-first prompt triggering
        _ = try? Data(contentsOf: URL(fileURLWithPath: Self.controlCenterPlistPath))
        let retryFd = Darwin.open(Self.controlCenterPlistPath, O_RDWR)
        if retryFd >= 0 {
            Darwin.close(retryFd)
            return true
        }
        return false
    }

    public func hasAccessibilityAccess() -> Bool {
        AXIsProcessTrusted()
    }

    public func requestAccessibilityAccess() {
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    public func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Tracked Applications Listing

    public func listTrackedThirdPartyApps(
        excluding selfBundleID: String?,
        runningBundleIDs: Set<String>? = nil
    ) -> [TrackedAppSummary] {
        guard let array = try? readRawTrackedArray() else { return [] }
        let states = TrackedAppsCodec.allowedStates(in: array)
        let running = runningBundleIDs ?? Self.runningBundleIDs()
        return Self.filterTrackedThirdPartyApps(
            states: states,
            runningBundleIDs: running,
            excluding: selfBundleID
        )
    }

    public static func filterTrackedThirdPartyApps(
        states: [String: Bool],
        runningBundleIDs: Set<String>,
        excluding selfBundleID: String?,
        displayNameResolver: (String) -> String = { displayName(for: $0) }
    ) -> [TrackedAppSummary] {
        var summaries: [TrackedAppSummary] = []

        for (bundleID, allowed) in states {
            if bundleID == selfBundleID { continue }
            if Self.systemIgnoredBundles.contains(bundleID) { continue }
            if bundleID.hasPrefix("com.apple.") { continue }
            if !runningBundleIDs.contains(bundleID) { continue }
            let name = displayNameResolver(bundleID)
            summaries.append(TrackedAppSummary(bundleID: bundleID, displayName: name, isAllowed: allowed))
        }

        return summaries.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    public func debugDumpTrackedApplications() -> [String] {
        guard let array = try? readRawTrackedArray() else {
            return ["Unable to read trackedApplications (Full Disk Access required)"]
        }
        return TrackedAppsCodec.debugSummary(in: array)
    }

    /// Returns the subset of managed journal bundle IDs that are currently hidden in Control Center.
    /// Returns `nil` if Control Center preferences could not be read.
    public func currentlyHiddenManaged() -> Set<String>? {
        let managed = journal.load()
        guard !managed.isEmpty else { return [] }
        guard let rawArray = try? readRawTrackedArray() else { return nil }
        let states = TrackedAppsCodec.allowedStates(in: rawArray)
        let active = managed.filter { states[$0] == false }
        if active != managed {
            journal.save(active)
        }
        return active
    }

    /// Ensures already-hidden managed apps include their own key in `menuItemLocations`
    /// so `MenuBarAgent` hides the primary app status item as well as any embedded helper.
    public func repairHiddenMenuItemLocationsIfNeeded(for bundleIDs: Set<String>) {
        guard !bundleIDs.isEmpty else { return }
        do {
            let rawArray = try readRawTrackedArray()
            let entries = TrackedAppsCodec.entries(in: rawArray)
            let toRepair = Set(entries.compactMap { entry -> String? in
                guard bundleIDs.contains(entry.bundleID),
                      !entry.isAllowed,
                      !entry.hasSelfInMenuItemLocations else {
                    return nil
                }
                return entry.bundleID
            })
            guard !toRepair.isEmpty else { return }
            let applied = TrackedAppsCodec.apply(
                hide: [],
                restore: [],
                repairMenuItemLocations: toRepair,
                to: rawArray
            )
            if !applied.hiddenNow.isEmpty {
                try writeRawTrackedArray(applied.updated)
                Self.logger.notice("Repaired menuItemLocations for \(applied.hiddenNow.sorted().joined(separator: ", "), privacy: .public)")
            }
        } catch {
            Self.logger.error("Failed to repair menuItemLocations: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Native Concealment & Restoration

    /// Applies the exact set of desired hidden bundle identifiers (raw app or helper IDs).
    /// Returns the resolved tracked bundle IDs that are currently hidden under TuckBar's control.
    @discardableResult
    public func applyConcealment(
        desiredApps: [(bundleID: String, parentBundleIDs: [String])],
        excludedBundleIDs: Set<String> = [],
        selfBundleID: String?
    ) throws -> Set<String> {
        let rawArray = try readRawTrackedArray()
        let parsedEntries = TrackedAppsCodec.entries(in: rawArray)
        let states = TrackedAppsCodec.allowedStates(in: rawArray)

        var resolvedDesired = Set<String>()
        for app in desiredApps {
            if app.bundleID == selfBundleID { continue }
            if excludedBundleIDs.contains(app.bundleID) { continue }
            if Self.systemIgnoredBundles.contains(app.bundleID) { continue }
            if let key = TrackedAppsCodec.resolveTrackedKey(
                bundleID: app.bundleID,
                parentBundleIDs: app.parentBundleIDs,
                entries: parsedEntries
            ) {
                if key != selfBundleID && !excludedBundleIDs.contains(key) {
                    resolvedDesired.insert(key)
                }
            }
        }

        let managed = journal.load()
        let transition = TrackedAppsCodec.computeTransition(
            desiredHidden: resolvedDesired,
            currentStates: states,
            managedHidden: managed
        )
        let repairTargets = Set(parsedEntries.compactMap { entry -> String? in
            guard resolvedDesired.contains(entry.bundleID),
                  !entry.hasSelfInMenuItemLocations else {
                return nil
            }
            return entry.bundleID
        })

        // Persist intended hidden apps BEFORE mutating Control Center so a crash never strands icons.
        let nextManaged = managed.union(transition.toHide)
        journal.save(nextManaged)

        if !transition.toHide.isEmpty || !transition.toRestore.isEmpty || !repairTargets.isEmpty {
            let applied = TrackedAppsCodec.apply(
                hide: transition.toHide,
                restore: transition.toRestore,
                repairMenuItemLocations: repairTargets,
                to: rawArray
            )
            if !applied.hiddenNow.isEmpty || !applied.restoredNow.isEmpty {
                do {
                    try writeRawTrackedArray(applied.updated)
                } catch {
                    // Roll back journal if cfprefsd rejected the write.
                    journal.save(managed)
                    throw error
                }
                Self.logger.notice("Native visibility updated: hidden=\(applied.hiddenNow.count, privacy: .public), restored=\(applied.restoredNow.count, privacy: .public)")
            }
            let finalStates = TrackedAppsCodec.allowedStates(in: applied.updated)
            let actuallyHidden = nextManaged.subtracting(transition.toRestore).filter { finalStates[$0] == false }
            journal.save(actuallyHidden)
            return actuallyHidden
        }

        let stillHidden = managed.filter { states[$0] == false }
        journal.save(stillHidden)
        return stillHidden
    }

    /// Restores every bundle identifier that TuckBar previously hid.
    public func restoreAllManaged() {
        let managed = journal.load()
        guard !managed.isEmpty else { return }
        do {
            let rawArray = try readRawTrackedArray()
            let applied = TrackedAppsCodec.apply(hide: [], restore: managed, to: rawArray)
            if !applied.restoredNow.isEmpty {
                try writeRawTrackedArray(applied.updated)
                Self.logger.notice("Restored \(applied.restoredNow.count, privacy: .public) menu bar apps")
            }
            journal.clear()
        } catch {
            Self.logger.error("Failed to restore managed apps: \(String(describing: error), privacy: .public)")
        }
    }

    /// Temporarily reveals a single hidden app in the menu bar without disturbing other tucked apps.
    @discardableResult
    public func temporarilyShow(bundleID: String) -> Bool {
        do {
            let rawArray = try readRawTrackedArray()
            let applied = TrackedAppsCodec.apply(hide: [], restore: [bundleID], to: rawArray)
            if !applied.restoredNow.isEmpty {
                try writeRawTrackedArray(applied.updated)
                Self.logger.notice("Temporarily revealed app: \(bundleID, privacy: .public)")
            }
            return true
        } catch {
            Self.logger.error("Failed to temporarily reveal \(bundleID, privacy: .public): \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// Re-hides a single app that was temporarily revealed from the popup bar or list.
    @discardableResult
    public func rehideSingleApp(bundleID: String) -> Bool {
        do {
            let rawArray = try readRawTrackedArray()
            let applied = TrackedAppsCodec.apply(
                hide: [bundleID],
                restore: [],
                repairMenuItemLocations: [bundleID],
                to: rawArray
            )
            if !applied.hiddenNow.isEmpty {
                try writeRawTrackedArray(applied.updated)
                Self.logger.notice("Re-hid temporarily revealed app: \(bundleID, privacy: .public)")
            }
            return true
        } catch {
            Self.logger.error("Failed to re-hide \(bundleID, privacy: .public): \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// Permanently restores a single app to visible in the menu bar and removes it from the hidden journal.
    @discardableResult
    public func unhidePermanently(bundleID: String) -> Bool {
        do {
            let rawArray = try readRawTrackedArray()
            let applied = TrackedAppsCodec.apply(hide: [], restore: [bundleID], to: rawArray)
            if !applied.restoredNow.isEmpty {
                try writeRawTrackedArray(applied.updated)
                Self.logger.notice("Permanently unhid app: \(bundleID, privacy: .public)")
            }
            var managed = journal.load()
            managed.remove(bundleID)
            journal.save(managed)
            return true
        } catch {
            Self.logger.error("Failed to unhide \(bundleID, privacy: .public): \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// Waits for Control Center to render the revealed app's status item into the visible menu bar,
    /// verifies its frame has stabilized, then clicks it via synthetic CGEvent (with AX fallback).
    public func triggerStatusItemClick(
        bundleID: String,
        rightClick: Bool,
        menuBarMaxY: CGFloat,
        baselineWindowIDs: Set<CGWindowID>
    ) async -> Bool {
        guard hasAccessibilityAccess() else {
            Self.logger.warning("Cannot click status item for \(bundleID, privacy: .public): Accessibility access missing")
            return false
        }

        let matchingPIDs = Self.matchingPIDs(for: bundleID)
        let pidSet = Set(matchingPIDs)
        guard !matchingPIDs.isEmpty else {
            Self.logger.warning("No running process found for \(bundleID, privacy: .public)")
            return false
        }

        // Wait for Control Center / MenuBarAgent to process cfprefsd and map the icon back into the bar.
        try? await Task.sleep(nanoseconds: 240_000_000)

        guard let hit = await waitForStabilizedStatusItem(pids: matchingPIDs, maxY: menuBarMaxY) else {
            Self.logger.warning("Timed out waiting for stabilized status item of \(bundleID, privacy: .public)")
            return false
        }

        Self.logger.notice("Clicking status item \(bundleID, privacy: .public) rightClick=\(rightClick, privacy: .public) at (\(Int(hit.frame.midX), privacy: .public), \(Int(hit.frame.midY), privacy: .public))")

        // 1. Real synthetic CGEvent click first (works for NSStatusBarButton custom actions,
        // SwiftUI MenuBarExtra, Electron apps, and right-click context menus on macOS 27).
        let posted = await postSyntheticClick(at: CGPoint(x: hit.frame.midX, y: hit.frame.midY), rightClick: rightClick)
        if posted {
            // Give Electron/AppKit apps enough time to present their popover/menu before checking.
            try? await Task.sleep(nanoseconds: 240_000_000)
            if Self.didExternalMenuOrPopoverOpen(
                baselineWindowIDs: baselineWindowIDs,
                trackedPIDs: pidSet,
                menuBarMaxY: menuBarMaxY
            ) || Self.isAnyPIDFrontmost(pidSet) {
                return true
            }
        }

        // 2. Fallback: Accessibility action (AXPress / AXShowMenu) only if the click produced
        // neither a new window/menu nor app activation, preventing double-click toggle-close.
        let axSucceeded = await performAXAction(hit: hit, rightClick: rightClick)
        if axSucceeded {
            try? await Task.sleep(nanoseconds: 160_000_000)
            if Self.didExternalMenuOrPopoverOpen(
                baselineWindowIDs: baselineWindowIDs,
                trackedPIDs: pidSet,
                menuBarMaxY: menuBarMaxY
            ) || Self.isAnyPIDFrontmost(pidSet) {
                return true
            }
        }

        // 3. Final retry if the icon shifted during animation right as we clicked.
        if let refreshed = await findFirstStatusItem(pids: matchingPIDs, maxY: menuBarMaxY),
           abs(refreshed.frame.midX - hit.frame.midX) > 3 {
            _ = await postSyntheticClick(at: CGPoint(x: refreshed.frame.midX, y: refreshed.frame.midY), rightClick: rightClick)
            return true
        }

        return posted || axSucceeded
    }

    private struct StatusItemHit: @unchecked Sendable {
        let element: AXUIElement
        let frame: CGRect
    }

    private func waitForStabilizedStatusItem(pids: [pid_t], maxY: CGFloat) async -> StatusItemHit? {
        var previousFrame: CGRect?
        let maxAttempts = 18

        for _ in 0..<maxAttempts {
            if let hit = await findFirstStatusItem(pids: pids, maxY: maxY),
               hit.frame.width >= 6,
               hit.frame.height >= 6,
               hit.frame.minX >= 0,
               hit.frame.minY >= 0 {
                if let prev = previousFrame,
                   abs(prev.midX - hit.frame.midX) <= 2,
                   abs(prev.midY - hit.frame.midY) <= 2 {
                    return hit
                }
                previousFrame = hit.frame
            } else {
                previousFrame = nil
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        return await findFirstStatusItem(pids: pids, maxY: maxY)
    }

    private func findFirstStatusItem(pids: [pid_t], maxY: CGFloat) async -> StatusItemHit? {
        await withCheckedContinuation { continuation in
            Self.axScanQueue.async {
                for pid in pids {
                    let appElement = AXUIElementCreateApplication(pid)
                    AXUIElementSetMessagingTimeout(appElement, Self.axTimeoutSeconds)

                    var barRef: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(appElement, "AXExtrasMenuBar" as CFString, &barRef) == .success,
                          let barRef,
                          CFGetTypeID(barRef) == AXUIElementGetTypeID() else {
                        continue
                    }
                    let barElement = barRef as! AXUIElement

                    var childrenRef: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(barElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                          let children = childrenRef as? [AXUIElement] else {
                        continue
                    }

                    for child in children {
                        if let frame = Self.axFrame(of: child),
                           frame.width > 1,
                           frame.height > 1,
                           frame.minY <= maxY {
                            continuation.resume(returning: StatusItemHit(element: child, frame: frame))
                            return
                        }
                    }
                }
                continuation.resume(returning: nil)
            }
        }
    }

    private func postSyntheticClick(at center: CGPoint, rightClick: Bool) async -> Bool {
        let downType: CGEventType = rightClick ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = rightClick ? .rightMouseUp : .leftMouseUp
        let button: CGMouseButton = rightClick ? .right : .left
        let savedCursor = CGEvent(source: nil)?.location

        guard let source = CGEventSource(stateID: .privateState) else {
            return false
        }
        // Disable Quartz's default 0.25s post-warp event suppression so down/up are never dropped.
        source.localEventsSuppressionInterval = 0.0

        guard let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: center, mouseButton: button),
              let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: center, mouseButton: button),
              let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: center, mouseButton: button) else {
            return false
        }

        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)

        move.post(tap: .cghidEventTap)
        try? await Task.sleep(nanoseconds: 35_000_000)
        down.post(tap: .cghidEventTap)
        try? await Task.sleep(nanoseconds: 45_000_000)
        up.post(tap: .cghidEventTap)
        try? await Task.sleep(nanoseconds: 35_000_000)

        if let savedCursor,
           let restoreMove = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: savedCursor, mouseButton: .left) {
            restoreMove.post(tap: .cghidEventTap)
        }
        return true
    }

    private func performAXAction(hit: StatusItemHit, rightClick: Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            Self.axScanQueue.async {
                let axAction: CFString = rightClick ? (kAXShowMenuAction as CFString) : (kAXPressAction as CFString)
                let err = AXUIElementPerformAction(hit.element, axAction)
                continuation.resume(returning: err == .success)
            }
        }
    }

    private static func didExternalMenuOrPopoverOpen(
        baselineWindowIDs: Set<CGWindowID>,
        trackedPIDs: Set<pid_t>,
        menuBarMaxY: CGFloat
    ) -> Bool {
        let windows = MenuBarActivityMonitor.captureOnScreenWindows()
        return MenuBarActivityPolicy.hasActiveExternalMenuOrPopover(
            windows: windows,
            baselineWindowIDs: baselineWindowIDs,
            selfPID: getpid(),
            cursorCGPoint: nil,
            menuBarBottomCGY: menuBarMaxY,
            trackedPIDs: trackedPIDs
        )
    }

    private static func isAnyPIDFrontmost(_ pids: Set<pid_t>) -> Bool {
        guard let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            return false
        }
        return pids.contains(frontPID)
    }

    public static func matchingPIDs(for bundleID: String) -> [pid_t] {
        var pids: [pid_t] = []
        let adhocPath: String? = bundleID.hasPrefix(TrackedAppsCodec.adhocPrefix)
            ? String(bundleID.dropFirst(TrackedAppsCodec.adhocPrefix.count))
            : nil
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            if let adhocPath {
                if app.executableURL?.standardizedFileURL.path == adhocPath {
                    pids.insert(app.processIdentifier, at: 0)
                }
                continue
            }
            guard let appBundleID = app.bundleIdentifier else { continue }
            if appBundleID == bundleID {
                pids.insert(app.processIdentifier, at: 0)
            } else if enclosingBundleIDs(for: app.bundleURL).contains(bundleID) {
                pids.append(app.processIdentifier)
            }
        }
        return pids
    }

    public static func runningBundleIDs(excludingPID: pid_t? = nil) -> Set<String> {
        var ids = Set<String>()
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            if let excludingPID, app.processIdentifier == excludingPID {
                continue
            }
            if let appBundleID = app.bundleIdentifier {
                ids.insert(appBundleID)
            }
            if let execPath = app.executableURL?.standardizedFileURL.path, !execPath.isEmpty {
                ids.insert("\(TrackedAppsCodec.adhocPrefix)\(execPath)")
            }
            for parent in enclosingBundleIDs(for: app.bundleURL) {
                ids.insert(parent)
            }
        }
        return ids
    }

    // MARK: - On-Demand Accessibility Scan (Left of TuckBar)

    public func scanAppsLeftOf(
        boundaryX: CGFloat,
        menuBarMaxY: CGFloat,
        selfPID: pid_t = getpid()
    ) async -> [DiscoveredMenuBarApp] {
        guard hasAccessibilityAccess() else { return [] }

        let candidates: [(pid: pid_t, bundleID: String, parents: [String], name: String)] =
            NSWorkspace.shared.runningApplications.compactMap { app in
                guard app.processIdentifier != selfPID,
                      let bid = app.bundleIdentifier,
                      !Self.systemIgnoredBundles.contains(bid) else {
                    return nil
                }
                let parents = Self.enclosingBundleIDs(for: app.bundleURL)
                let name = app.localizedName ?? Self.displayName(for: bid)
                return (app.processIdentifier, bid, parents, name)
            }

        final class ScanCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [DiscoveredMenuBarApp] = []

            func append(_ item: DiscoveredMenuBarApp) {
                lock.withLock { items.append(item) }
            }

            func sortedResult() -> [DiscoveredMenuBarApp] {
                lock.withLock { items.sorted { $0.midX < $1.midX } }
            }
        }

        let collector = ScanCollector()
        return await withCheckedContinuation { continuation in
            Self.axScanQueue.async {
                DispatchQueue.concurrentPerform(iterations: candidates.count) { index in
                    let candidate = candidates[index]
                    let xs = Self.queryExtraMenuBarMidXs(
                        pid: candidate.pid,
                        maxY: menuBarMaxY,
                        timeout: Self.axTimeoutSeconds
                    )
                    guard let leftmostX = xs.min(), leftmostX < boundaryX else { return }
                    let discovered = DiscoveredMenuBarApp(
                        bundleID: candidate.bundleID,
                        parentBundleIDs: candidate.parents,
                        displayName: candidate.name,
                        midX: leftmostX
                    )
                    collector.append(discovered)
                }

                continuation.resume(returning: collector.sortedResult())
            }
        }
    }

    nonisolated private static func queryExtraMenuBarMidXs(pid: pid_t, maxY: CGFloat, timeout: Float) -> [CGFloat] {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, timeout)

        var barRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, "AXExtrasMenuBar" as CFString, &barRef) == .success,
              let barRef,
              CFGetTypeID(barRef) == AXUIElementGetTypeID() else {
            return []
        }
        let barElement = barRef as! AXUIElement

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(barElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return []
        }

        var midXs: [CGFloat] = []
        for child in children {
            guard let frame = axFrame(of: child),
                  frame.width > 1,
                  frame.height > 1,
                  frame.minY <= maxY else {
                continue
            }
            midXs.append(frame.midX)
        }
        return midXs
    }

    nonisolated private static func axFrame(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    // MARK: - Container Preferences I/O

    private func readRawTrackedArray() throws -> [Any] {
        guard let prefs = Self.containerPrefs else {
            throw MenuBarBridgeError.apiUnavailable
        }
        guard let raw = prefs.copy(
            Self.trackedAppsKey,
            Self.controlCenterAppID,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost,
            Self.controlCenterContainerPath
        )?.takeRetainedValue(),
              let data = raw as? Data,
              let array = TrackedAppsCodec.decode(data) else {
            throw MenuBarBridgeError.fullDiskAccessRequired
        }
        return array
    }

    private func writeRawTrackedArray(_ array: [Any]) throws {
        guard let prefs = Self.containerPrefs else {
            throw MenuBarBridgeError.apiUnavailable
        }
        let encoded = try TrackedAppsCodec.encode(array) as CFData
        prefs.set(
            Self.trackedAppsKey,
            encoded,
            Self.controlCenterAppID,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost,
            Self.controlCenterContainerPath
        )
        guard prefs.sync(
            Self.controlCenterAppID,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost,
            Self.controlCenterContainerPath
        ) else {
            throw MenuBarBridgeError.syncFailed
        }
    }

    // MARK: - Helpers

    public static func enclosingBundleIDs(for bundleURL: URL?) -> [String] {
        guard var url = bundleURL else { return [] }
        var result: [String] = []
        while url.pathComponents.count > 1 {
            url.deleteLastPathComponent()
            if url.pathExtension == "app",
               let id = Bundle(url: url)?.bundleIdentifier {
                result.append(id)
            }
        }
        return result
    }

    public static func displayName(for bundleID: String) -> String {
        if bundleID.hasPrefix(TrackedAppsCodec.adhocPrefix) {
            let path = String(bundleID.dropFirst(TrackedAppsCodec.adhocPrefix.count))
            let url = URL(fileURLWithPath: path)
            return url.lastPathComponent
        }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
           let name = running.localizedName, !name.isEmpty {
            return name
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let name = FileManager.default.displayName(atPath: url.path)
            if name.hasSuffix(".app") {
                return String(name.dropLast(4))
            }
            return name
        }
        return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }

    public static func appIcon(for bundleID: String) -> NSImage {
        if bundleID.hasPrefix(TrackedAppsCodec.adhocPrefix) {
            let path = String(bundleID.dropFirst(TrackedAppsCodec.adhocPrefix.count))
            return NSWorkspace.shared.icon(forFile: path)
        }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
           let icon = running.icon {
            return icon
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "app.dashed", accessibilityDescription: bundleID)
            ?? NSImage(size: NSSize(width: 20, height: 20))
    }
}
