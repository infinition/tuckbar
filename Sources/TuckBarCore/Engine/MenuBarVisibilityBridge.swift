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

    public func listTrackedThirdPartyApps(excluding selfBundleID: String?) -> [TrackedAppSummary] {
        guard let array = try? readRawTrackedArray() else { return [] }
        let states = TrackedAppsCodec.allowedStates(in: array)
        var summaries: [TrackedAppSummary] = []

        for (bundleID, allowed) in states {
            if bundleID == selfBundleID { continue }
            if Self.systemIgnoredBundles.contains(bundleID) { continue }
            if bundleID.hasPrefix("com.apple.") { continue }
            let name = Self.displayName(for: bundleID)
            summaries.append(TrackedAppSummary(bundleID: bundleID, displayName: name, isAllowed: allowed))
        }

        return summaries.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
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
        let states = TrackedAppsCodec.allowedStates(in: rawArray)
        let trackedKeys = Set(states.keys)

        var resolvedDesired = Set<String>()
        for app in desiredApps {
            if app.bundleID == selfBundleID { continue }
            if excludedBundleIDs.contains(app.bundleID) { continue }
            if Self.systemIgnoredBundles.contains(app.bundleID) { continue }
            if let key = TrackedAppsCodec.resolveTrackedKey(
                bundleID: app.bundleID,
                parentBundleIDs: app.parentBundleIDs,
                trackedKeys: trackedKeys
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

        // Persist intended hidden apps BEFORE mutating Control Center so a crash never strands icons.
        let nextManaged = managed.union(transition.toHide)
        journal.save(nextManaged)

        if !transition.toHide.isEmpty || !transition.toRestore.isEmpty {
            let applied = TrackedAppsCodec.apply(
                hide: transition.toHide,
                restore: transition.toRestore,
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
              let barRef else {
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
              let posRef, let sizeRef else {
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
}
