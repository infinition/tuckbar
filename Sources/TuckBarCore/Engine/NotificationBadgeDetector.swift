import AppKit
import ApplicationServices
import Foundation

/// Reads macOS Dock Accessibility status labels (`AXStatusLabel`) on demand to detect
/// active notification badges belonging to tucked menu bar apps.
public enum NotificationBadgeDetector {
    private static let scanQueue = DispatchQueue(label: "com.infinition.TuckBar.badgeScan", qos: .utility)

    /// Pure matching logic for unit tests and runtime resolution.
    public static func matchHiddenBadges(
        hiddenBundleIDs: Set<String>,
        dockBadgesByBundleID: [String: String],
        dockBadgesByTitle: [String: String],
        appDisplayNames: [String: String]
    ) -> [String: String] {
        var matched: [String: String] = [:]
        for bundleID in hiddenBundleIDs {
            if let direct = dockBadgesByBundleID[bundleID], !direct.isEmpty {
                matched[bundleID] = direct
                continue
            }
            if let name = appDisplayNames[bundleID]?.lowercased(),
               let byTitle = dockBadgesByTitle[name], !byTitle.isEmpty {
                matched[bundleID] = byTitle
            }
        }
        return matched
    }

    @MainActor
    public static func scanBadges(for hiddenBundleIDs: Set<String>) async -> [String: String] {
        guard !hiddenBundleIDs.isEmpty, AXIsProcessTrusted() else { return [:] }
        guard let dockPID = NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.apple.dock"
        ).first?.processIdentifier else {
            return [:]
        }

        var displayNames: [String: String] = [:]
        for bundleID in hiddenBundleIDs {
            displayNames[bundleID] = MenuBarVisibilityBridge.displayName(for: bundleID)
        }

        let targetIDs = hiddenBundleIDs
        let namesSnapshot = displayNames

        return await withCheckedContinuation { continuation in
            scanQueue.async {
                let (byBundle, byTitle) = readDockBadges(dockPID: dockPID)
                let matched = matchHiddenBadges(
                    hiddenBundleIDs: targetIDs,
                    dockBadgesByBundleID: byBundle,
                    dockBadgesByTitle: byTitle,
                    appDisplayNames: namesSnapshot
                )
                continuation.resume(returning: matched)
            }
        }
    }

    private static func readDockBadges(dockPID: pid_t) -> (byBundleID: [String: String], byTitle: [String: String]) {
        let dockApp = AXUIElementCreateApplication(dockPID)
        AXUIElementSetMessagingTimeout(dockApp, 0.35)

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(dockApp, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let topChildren = childrenRef as? [AXUIElement] else {
            return ([:], [:])
        }

        var byBundleID: [String: String] = [:]
        var byTitle: [String: String] = [:]

        for container in topChildren {
            var itemsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(container, kAXChildrenAttribute as CFString, &itemsRef) == .success,
                  let items = itemsRef as? [AXUIElement] else {
                continue
            }

            for item in items {
                var statusRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(item, "AXStatusLabel" as CFString, &statusRef) == .success,
                      let rawLabel = statusRef as? String else {
                    continue
                }
                let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !label.isEmpty else { continue }

                var urlRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(item, kAXURLAttribute as CFString, &urlRef) == .success,
                   let url = urlRef as? URL,
                   let bundleID = Bundle(url: url)?.bundleIdentifier {
                    byBundleID[bundleID] = label
                }

                var titleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &titleRef) == .success,
                   let title = titleRef as? String, !title.isEmpty {
                    byTitle[title.lowercased()] = label
                }
            }
        }

        return (byBundleID, byTitle)
    }
}
