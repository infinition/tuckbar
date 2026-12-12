import Foundation

/// Pure parser and transformer for macOS 27 Control Center's `trackedApplications` binary plist.
///
/// The preference stores a flat alternating array `[key, value, key, value, ...]`.
/// Bundle keys have the shape `{"bundle": {"_0": "<bundleID>"}}`, and values are dictionaries
/// containing `"isAllowed": Bool` alongside system layout metadata.
/// Only `"isAllowed"` is modified; every other key and value is preserved untouched.
public enum TrackedAppsCodec {
    public struct Entry: Equatable, Sendable {
        public let bundleID: String
        public let isAllowed: Bool
        public let valueIndex: Int

        public init(bundleID: String, isAllowed: Bool, valueIndex: Int) {
            self.bundleID = bundleID
            self.isAllowed = isAllowed
            self.valueIndex = valueIndex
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

    public static func bundleIdentifier(fromKey key: Any) -> String? {
        guard let dict = key as? [String: Any],
              dict.count == 1,
              let bundleDict = dict["bundle"] as? [String: Any],
              let id = bundleDict["_0"] as? String,
              !id.isEmpty else {
            return nil
        }
        return id
    }

    public static func entries(in array: [Any]) -> [Entry] {
        var result: [Entry] = []
        var idx = 0
        while idx + 1 < array.count {
            if let bundleID = bundleIdentifier(fromKey: array[idx]),
               let valueDict = array[idx + 1] as? [String: Any],
               let allowed = valueDict["isAllowed"] as? Bool {
                result.append(Entry(bundleID: bundleID, isAllowed: allowed, valueIndex: idx + 1))
            }
            idx += 2
        }
        return result
    }

    /// Maps each tracked bundle identifier to its current allowed state.
    /// If duplicate keys exist, the bundle is considered allowed if any entry is allowed.
    public static func allowedStates(in array: [Any]) -> [String: Bool] {
        var states: [String: Bool] = [:]
        for entry in entries(in: array) {
            states[entry.bundleID] = (states[entry.bundleID] ?? false) || entry.isAllowed
        }
        return states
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
    public static func apply(
        hide: Set<String>,
        restore: Set<String>,
        to array: [Any]
    ) -> (updated: [Any], hiddenNow: Set<String>, restoredNow: Set<String>) {
        guard !hide.isEmpty || !restore.isEmpty else {
            return (array, [], [])
        }
        var copy = array
        var hiddenNow = Set<String>()
        var restoredNow = Set<String>()

        for entry in entries(in: array) {
            let targetAllowed: Bool?
            if hide.contains(entry.bundleID) && entry.isAllowed {
                targetAllowed = false
            } else if restore.contains(entry.bundleID) && !entry.isAllowed {
                targetAllowed = true
            } else {
                targetAllowed = nil
            }

            guard let newAllowed = targetAllowed,
                  var valueDict = copy[entry.valueIndex] as? [String: Any] else {
                continue
            }
            valueDict["isAllowed"] = newAllowed
            copy[entry.valueIndex] = valueDict
            if newAllowed {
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
