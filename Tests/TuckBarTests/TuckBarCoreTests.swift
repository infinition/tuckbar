import XCTest
@testable import TuckBarCore

final class TuckBarCoreTests: XCTestCase {
    func testCollapsedLengthOnNotchedDisplay() {
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        let auxTopRight = CGRect(x: 1010, y: 1131, width: 790, height: 38)

        let len = TuckLayoutPolicy.collapsedLength(
            itemMaxX: 1350,
            screenFrame: screen,
            auxiliaryTopRightArea: auxTopRight
        )
        XCTAssertEqual(len, 326)

        let clamped = TuckLayoutPolicy.collapsedLength(
            itemMaxX: 1020,
            screenFrame: screen,
            auxiliaryTopRightArea: auxTopRight
        )
        XCTAssertEqual(clamped, TuckLayoutPolicy.expandedToggleLength)
    }

    func testCollapsedLengthOnNonNotchedExternalDisplay() {
        let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let len = TuckLayoutPolicy.collapsedLength(
            itemMaxX: 2100,
            screenFrame: screen,
            auxiliaryTopRightArea: nil
        )
        XCTAssertEqual(len, 1706)
    }

    func testAdjustedCollapsedLengthCompensatesDrift() {
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        let auxTopRight = CGRect(x: 1010, y: 1131, width: 790, height: 38)

        XCTAssertNil(
            TuckLayoutPolicy.adjustedCollapsedLength(
                currentLength: 300,
                currentMinX: 1012,
                screenFrame: screen,
                auxiliaryTopRightArea: auxTopRight
            )
        )

        XCTAssertEqual(
            TuckLayoutPolicy.adjustedCollapsedLength(
                currentLength: 300,
                currentMinX: 1030,
                screenFrame: screen,
                auxiliaryTopRightArea: auxTopRight
            ),
            320
        )

        XCTAssertEqual(
            TuckLayoutPolicy.adjustedCollapsedLength(
                currentLength: 300,
                currentMinX: 992,
                screenFrame: screen,
                auxiliaryTopRightArea: auxTopRight
            ),
            282
        )
    }

    func testTrackedAppsCodecRoundTripAndPreservation() throws {
        let raw: [Any] = [
            ["bundle": ["_0": "com.example.Alpha"]],
            ["isAllowed": true, "location": 42, "custom": "keep"],
            ["bundle": ["_0": "com.example.Beta"]],
            ["isAllowed": false, "location": 12],
            ["system": ["_0": "clock"]],
            ["isAllowed": true]
        ]

        let encoded = try TrackedAppsCodec.encode(raw)
        let decoded = try XCTUnwrap(TrackedAppsCodec.decode(encoded))
        let states = TrackedAppsCodec.allowedStates(in: decoded)

        XCTAssertEqual(states["com.example.Alpha"], true)
        XCTAssertEqual(states["com.example.Beta"], false)
        XCTAssertNil(states["clock"])

        // Transition never touches Beta (user-disabled, not in managedHidden)
        let transition = TrackedAppsCodec.computeTransition(
            desiredHidden: ["com.example.Alpha", "com.example.Beta", "com.example.Unknown"],
            currentStates: states,
            managedHidden: []
        )
        XCTAssertEqual(transition.toHide, ["com.example.Alpha"])
        XCTAssertTrue(transition.toRestore.isEmpty)
        XCTAssertEqual(transition.untracked, ["com.example.Unknown"])

        // Apply hide to Alpha and verify unrelated fields stay intact
        let applied = TrackedAppsCodec.apply(hide: ["com.example.Alpha"], restore: [], to: decoded)
        XCTAssertEqual(applied.hiddenNow, ["com.example.Alpha"])
        XCTAssertTrue(applied.restoredNow.isEmpty)

        let alphaVal = try XCTUnwrap(applied.updated[1] as? [String: Any])
        XCTAssertEqual(alphaVal["isAllowed"] as? Bool, false)
        XCTAssertEqual(alphaVal["location"] as? Int, 42)
        XCTAssertEqual(alphaVal["custom"] as? String, "keep")

        // Restore Alpha only
        let restored = TrackedAppsCodec.apply(hide: [], restore: ["com.example.Alpha"], to: applied.updated)
        XCTAssertEqual(restored.restoredNow, ["com.example.Alpha"])
        let finalStates = TrackedAppsCodec.allowedStates(in: restored.updated)
        XCTAssertEqual(finalStates["com.example.Alpha"], true)
        XCTAssertEqual(finalStates["com.example.Beta"], false)
    }

    func testResolveTrackedKeyPrefersDirectThenParentBundle() {
        let tracked: Set<String> = ["com.google.GoogleDrive", "com.infinition.Nook"]
        XCTAssertEqual(
            TrackedAppsCodec.resolveTrackedKey(
                bundleID: "com.infinition.Nook",
                parentBundleIDs: [],
                trackedKeys: tracked
            ),
            "com.infinition.Nook"
        )
        XCTAssertEqual(
            TrackedAppsCodec.resolveTrackedKey(
                bundleID: "com.google.GoogleDrive.Helper",
                parentBundleIDs: ["com.google.GoogleDrive"],
                trackedKeys: tracked
            ),
            "com.google.GoogleDrive"
        )
        XCTAssertNil(
            TrackedAppsCodec.resolveTrackedKey(
                bundleID: "com.unknown.App",
                parentBundleIDs: [],
                trackedKeys: tracked
            )
        )
    }

    func testHiddenAppsJournalPersistence() {
        let suiteName = "com.infinition.TuckBar.journalTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let journal = HiddenAppsJournal(defaults: defaults, storageKey: "journal")
        XCTAssertTrue(journal.load().isEmpty)

        journal.save(["com.example.B", "com.example.A"])
        XCTAssertEqual(journal.load(), ["com.example.A", "com.example.B"])

        journal.clear()
        XCTAssertTrue(journal.load().isEmpty)
    }

    func testSettingsStoreRoundTripLegacyDecodingAndClamping() throws {
        let suiteName = "com.infinition.TuckBar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults, storageKey: "settings")
        let custom = TuckBarSettings(
            autoCollapseSeconds: 15,
            collapseAtLaunch: false,
            iconStyle: .chevron,
            showDividerWhenExpanded: false,
            launchAtLogin: true,
            language: .fr,
            hasCompletedOnboarding: true,
            pinnedHiddenBundleIDs: ["com.example.App"],
            excludedBundleIDs: ["com.example.Keep"]
        )
        store.save(custom)
        XCTAssertEqual(store.load(), custom)

        // Legacy v1.0 JSON without pinned/excluded arrays must decode cleanly
        let legacyJSON = """
        {"autoCollapseSeconds":5,"collapseAtLaunch":true,"iconStyle":"dot","showDividerWhenExpanded":true,"launchAtLogin":true,"language":"system","hasCompletedOnboarding":true}
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(TuckBarSettings.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.autoCollapseSeconds, 5)
        XCTAssertEqual(decodedLegacy.iconStyle, .dot)
        XCTAssertTrue(decodedLegacy.pinnedHiddenBundleIDs.isEmpty)
        XCTAssertTrue(decodedLegacy.excludedBundleIDs.isEmpty)

        let clamped = TuckBarSettings(autoCollapseSeconds: 999)
        XCTAssertEqual(clamped.autoCollapseSeconds, 10)
    }
}
