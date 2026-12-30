import Foundation

/// Pure parser and transformer for macOS 27 Control Center's `trackedApplications` binary plist.
///
/// The preference stores a flat alternating array `[key, value, key, value, ...]`.
/// Keys encode `TrackedApplicationLocation`:
/// - `{"bundle": {"_0": "<bundleID>"}}`
/// - `{"adhocBinary": {"_0": {"relative": "file:///..."}}}` (or direct URL/path string)
/// Values are dictionaries containing `"isAllowed": Bool`, `"location"`, and `"menuItemLocations"`.
/// Only `"isAllowed"` is modified; every other key and value is preserved untouched.
public enum TrackedAppsCodec {
    public static let adhocPrefix = "adhoc:"

    public struct Entry: Equatable, Sendable {
        public let bundleID: String
        public let associatedIdentifiers: [String]
        public let isAllowed: Bool
        public let valueIndex: Int
        public let hasSelfInMenuItemLocations: Bool

        public init(
            bundleID: String,
            associatedIdentifiers: [String] = [],
            isAllowed: Bool,
            valueIndex: Int,
            hasSelfInMenuItemLocations: Bool = true
        ) {
            self.bundleID = bundleID
            self.associatedIdentifiers = associatedIdentifiers
            self.isAllowed = isAllowed
            self.valueIndex = valueIndex
            self.hasSelfInMenuItemLocations = hasSelfInMenuItemLocations
        }

        public var allIdentifiers: Set<String> {
            var set = Set(associatedIdentifiers)
            set.insert(bundleID)
            return set
        }
    }

    public struct VisibilityTransition: Equatable, Sendable {
        public let toHide: Set<String>
        public let toRestore: Set<String>
        public let untracked: Set<String>

        public init(toHide: Set<String>, toRestore: Set<String>, untracked: Set<String>) {
            self.toHide = toHide
            self.toRestore = toRestore
            self.untracked = untracked
        }
    }

    public static func decode(_ data: Data) -> [Any]? {
        try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Any]
    }

    public static func encode(_ array: [Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: array, format: .binary, options: 0)
    }

    public static func adhocBinaryURL(fromKey key: Any) -> URL? {
        guard let dict = key as? [String: Any],
              dict.count == 1,
              let adhocDict = dict["adhocBinary"] as? [String: Any],
              let payload = adhocDict["_0"] else {
            return nil
        }
        return decodeURL(from: payload)
    }

    private static func decodeURL(from payload: Any) -> URL? {
        if let url = payload as? URL {
            return url
        }
        if let str = payload as? String, !str.isEmpty {
            if let url = URL(string: str), url.scheme != nil {
                return url
            }
            return URL(fileURLWithPath: str)
        }
        if let urlDict = payload as? [String: Any],
           let relative = urlDict["relative"] as? String,
           !relative.isEmpty {
            let baseURL: URL?
            if let basePayload = urlDict["base"] {
                baseURL = decodeURL(from: basePayload)
            } else {
                baseURL = nil
            }
            if let baseURL, let resolved = URL(string: relative, relativeTo: baseURL)?.absoluteURL {
                return resolved
            }
            if let url = URL(string: relative), url.scheme != nil {
                return url
            }
            return URL(fileURLWithPath: relative)
        }
        return nil
    }

    /// Resolves an ad-hoc binary URL to the enclosing `.app` bundle identifier when possible.
    public static func enclosingAppBundleIdentifier(for binaryURL: URL) -> String? {
        var current = binaryURL.standardizedFileURL
        while current.pathComponents.count > 1 {
            if current.pathExtension == "app",
               let bundleID = Bundle(url: current)?.bundleIdentifier,
               !bundleID.isEmpty {
                return bundleID
            }
            current.deleteLastPathComponent()
        }
        return nil
    }

    public static func bundleIdentifier(
        fromKey key: Any,
        adhocResolver: (URL) -> String? = enclosingAppBundleIdentifier(for:)
    ) -> String? {
        guard let dict = key as? [String: Any], dict.count == 1 else {
            return nil
        }
        if let bundleDict = dict["bundle"] as? [String: Any],
           let id = bundleDict["_0"] as? String,
           !id.isEmpty {
            return id
        }
        if let binaryURL = adhocBinaryURL(fromKey: key) {
            if let resolved = adhocResolver(binaryURL), !resolved.isEmpty {
                return resolved
            }
            let path = binaryURL.standardizedFileURL.path
            return path.isEmpty ? nil : "\(adhocPrefix)\(path)"
        }
        return nil
    }

    public static func entries(
        in array: [Any],
        adhocResolver: (URL) -> String? = enclosingAppBundleIdentifier(for:)
    ) -> [Entry] {
        var result: [Entry] = []
        var idx = 0
        while idx + 1 < array.count {
            if let bundleID = bundleIdentifier(fromKey: array[idx], adhocResolver: adhocResolver),
               let valueDict = array[idx + 1] as? [String: Any],
               let allowed = valueDict["isAllowed"] as? Bool {
                var associated: [String] = []
                var hasSelfInMenuLocs = false
                if let loc = valueDict["location"],
                   let locID = bundleIdentifier(fromKey: loc, adhocResolver: adhocResolver),
                   locID != bundleID {
                    associated.append(locID)
                }
                if let menuLocs = valueDict["menuItemLocations"] as? [Any] {
                    for loc in menuLocs {
                        if let locID = bundleIdentifier(fromKey: loc, adhocResolver: adhocResolver) {
                            if locID == bundleID {
                                hasSelfInMenuLocs = true
                            } else if !associated.contains(locID) {
                                associated.append(locID)
                            }
                        }
                    }
                }
                result.append(
                    Entry(
                        bundleID: bundleID,
                        associatedIdentifiers: associated,
                        isAllowed: allowed,
                        valueIndex: idx + 1,
                        hasSelfInMenuItemLocations: hasSelfInMenuLocs
                    )
                )
            }
            idx += 2
        }
        return result
    }

    /// Maps each tracked bundle identifier to its current allowed state.
    /// If duplicate keys exist (e.g. both `bundle` and `adhocBinary` entries for the same app),
    /// the bundle is considered allowed if any entry is allowed.
    public static func allowedStates(
        in array: [Any],
        adhocResolver: (URL) -> String? = enclosingAppBundleIdentifier(for:)
    ) -> [String: Bool] {
        var states: [String: Bool] = [:]
        for entry in entries(in: array, adhocResolver: adhocResolver) {
            states[entry.bundleID] = (states[entry.bundleID] ?? false) || entry.isAllowed
        }
        return states
    }

    /// Builds a human-readable diagnostic list of every entry in `trackedApplications`.
    public static func debugSummary(
        in array: [Any],
        adhocResolver: (URL) -> String? = enclosingAppBundleIdentifier(for:)
    ) -> [String] {
        var lines: [String] = []
        var idx = 0
        while idx + 1 < array.count {
            let rawKey = array[idx]
            let rawVal = array[idx + 1]
            let resolved = bundleIdentifier(fromKey: rawKey, adhocResolver: adhocResolver) ?? "<unparsed>"
            let keyKind: String
            if let d = rawKey as? [String: Any], let first = d.keys.first {
                keyKind = first
            } else {
                keyKind = String(describing: type(of: rawKey))
            }
            let allowedStr: String
            var menuLocsSummary = ""
            if let v = rawVal as? [String: Any] {
                if let a = v["isAllowed"] as? Bool {
                    allowedStr = a ? "true" : "false"
                } else {
                    allowedStr = "nil"
                }
                if let locs = v["menuItemLocations"] as? [Any], !locs.isEmpty {
                    let locIDs = locs.compactMap { bundleIdentifier(fromKey: $0, adhocResolver: adhocResolver) }
                    menuLocsSummary = " menuItemLocations=[\(locIDs.joined(separator: ", "))]"
                }
            } else {
                allowedStr = "non-dict"
            }
            lines.append("[\(idx)] kind=\(keyKind) id=\(resolved) isAllowed=\(allowedStr)\(menuLocsSummary) rawKey=\(rawKey)")
            idx += 2
        }
        return lines
    }

    /// Resolves which tracked key controls a running status item process.
    /// Helper apps embedded inside a parent bundle (e.g. `Main.app/Contents/Helpers/Helper.app`)
    /// are tracked by macOS under their enclosing app's bundle identifier.
    public static func resolveTrackedKey(
        bundleID: String,
        parentBundleIDs: [String],
        trackedKeys: Set<String>
    ) -> String? {
        if trackedKeys.contains(bundleID) {
            return bundleID
        }
        for parent in parentBundleIDs where trackedKeys.contains(parent) {
            return parent
        }
        return nil
    }

    /// Resolves the tracked key matching a running process, including entries whose
    /// `menuItemLocations` reference the process's bundle ID.
    public static func resolveTrackedKey(
        bundleID: String,
        parentBundleIDs: [String],
        entries: [Entry]
    ) -> String? {
        let trackedKeys = Set(entries.map(\.bundleID))
        if let direct = resolveTrackedKey(bundleID: bundleID, parentBundleIDs: parentBundleIDs, trackedKeys: trackedKeys) {
            return direct
        }
        if let byMenuLoc = entries.first(where: { $0.associatedIdentifiers.contains(bundleID) }) {
            return byMenuLoc.bundleID
        }
        for parent in parentBundleIDs {
            if let byMenuLoc = entries.first(where: { $0.associatedIdentifiers.contains(parent) }) {
                return byMenuLoc.bundleID
            }
        }
        return nil
    }

    /// Computes minimal state changes without ever overriding apps the user disabled manually.
    public static func computeTransition(
        desiredHidden: Set<String>,
        currentStates: [String: Bool],
        managedHidden: Set<String>
    ) -> VisibilityTransition {
        let toHide = Set(desiredHidden.filter { currentStates[$0] == true })
        let toRestore = Set(managedHidden.subtracting(desiredHidden).filter { currentStates[$0] == false })
        let untracked = Set(desiredHidden.filter { currentStates[$0] == nil })
        return VisibilityTransition(toHide: toHide, toRestore: toRestore, untracked: untracked)
    }

    /// Applies hide/restore mutations to a copy of the plist array, preserving all unrelated keys.
    /// When hiding (or repairing via `repairMenuItemLocations`), ensures the entry's own key is present
    /// in `menuItemLocations` so macOS 27's `MenuBarAgent` actually hides the primary app's status item
    /// even when Control Center only recorded a helper/embedded bundle in `menuItemLocations`.
    public static func apply(
        hide: Set<String>,
        restore: Set<String>,
        repairMenuItemLocations: Set<String> = [],
        to array: [Any],
        adhocResolver: (URL) -> String? = enclosingAppBundleIdentifier(for:)
    ) -> (updated: [Any], hiddenNow: Set<String>, restoredNow: Set<String>) {
        guard !hide.isEmpty || !restore.isEmpty || !repairMenuItemLocations.isEmpty else {
            return (array, [], [])
        }
        var copy = array
        var hiddenNow = Set<String>()
        var restoredNow = Set<String>()

        for entry in entries(in: array, adhocResolver: adhocResolver) {
            let matchesHide = hide.contains(entry.bundleID)
            let matchesRestore = restore.contains(entry.bundleID)
            let needsMenuLocationRepair = (matchesHide || repairMenuItemLocations.contains(entry.bundleID))
                && !matchesRestore
                && !entry.hasSelfInMenuItemLocations

            let targetAllowed: Bool?
            if matchesHide && !matchesRestore && entry.isAllowed {
                targetAllowed = false
            } else if matchesRestore && !entry.isAllowed {
                targetAllowed = true
            } else {
                targetAllowed = nil
            }

            guard targetAllowed != nil || needsMenuLocationRepair,
                  entry.valueIndex > 0,
                  var valueDict = copy[entry.valueIndex] as? [String: Any] else {
                continue
            }

            if let newAllowed = targetAllowed {
                valueDict["isAllowed"] = newAllowed
            }

            if needsMenuLocationRepair {
                let rawKey = array[entry.valueIndex - 1]
                var menuLocs = valueDict["menuItemLocations"] as? [Any] ?? []
                menuLocs.append(rawKey)
                valueDict["menuItemLocations"] = menuLocs
            }

            copy[entry.valueIndex] = valueDict
            if targetAllowed == true {
                restoredNow.insert(entry.bundleID)
            } else {
                hiddenNow.insert(entry.bundleID)
            }
        }

        return (copy, hiddenNow, restoredNow)
    }
}

/// Crash-safe journal recording which bundle identifiers TuckBar has switched off,
/// ensuring clean restoration on expand, quit, or relaunch after an unexpected exit.
public final class HiddenAppsJournal: @unchecked Sendable {
    private let defaults: UserDefaults
    private let storageKey: String

    public init(defaults: UserDefaults = .standard, storageKey: String = "com.infinition.TuckBar.hiddenJournal.v1") {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    public func load() -> Set<String> {
        guard let list = defaults.stringArray(forKey: storageKey) else { return [] }
        return Set(list)
    }

    public func save(_ bundleIDs: Set<String>) {
        if bundleIDs.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else {
            defaults.set(Array(bundleIDs).sorted(), forKey: storageKey)
        }
    }

    public func clear() {
        defaults.removeObject(forKey: storageKey)
    }
}
