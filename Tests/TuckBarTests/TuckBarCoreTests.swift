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
            revealStyle: .popupList,
            popupIconSize: 28,
            useGlassEffect: false,
            showNotificationBadge: true,
            showDividerWhenExpanded: false,
            launchAtLogin: true,
            language: .fr,
            hasCompletedOnboarding: true,
            pinnedHiddenBundleIDs: ["com.example.App"],
            excludedBundleIDs: ["com.example.Keep"]
        )
        store.save(custom)
        XCTAssertEqual(store.load(), custom)

        // Legacy v1.0 JSON without pinned/excluded/popup/glass/badge/iconSize fields must decode cleanly
        let legacyJSON = """
        {"autoCollapseSeconds":5,"collapseAtLaunch":true,"iconStyle":"dot","showDividerWhenExpanded":true,"launchAtLogin":true,"language":"system","hasCompletedOnboarding":true}
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(TuckBarSettings.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.autoCollapseSeconds, 5)
        XCTAssertEqual(decodedLegacy.iconStyle, .dot)
        XCTAssertEqual(decodedLegacy.revealStyle, .inline)
        XCTAssertEqual(decodedLegacy.popupIconSize, TuckBarSettings.defaultPopupIconSize)
        XCTAssertEqual(decodedLegacy.useGlassEffect, true)
        XCTAssertEqual(decodedLegacy.showNotificationBadge, false)
        XCTAssertTrue(decodedLegacy.pinnedHiddenBundleIDs.isEmpty)
        XCTAssertTrue(decodedLegacy.excludedBundleIDs.isEmpty)

        let clamped = TuckBarSettings(autoCollapseSeconds: 999, popupIconSize: 99)
        XCTAssertEqual(clamped.autoCollapseSeconds, 10)
        XCTAssertEqual(clamped.popupIconSize, TuckBarSettings.maxPopupIconSize)

        let clampedLow = TuckBarSettings(popupIconSize: 4)
        XCTAssertEqual(clampedLow.popupIconSize, TuckBarSettings.minPopupIconSize)
    }

    func testMenuBarHoverDetectionMultiMonitor() {
        let primary = ScreenMenuBarGeometry(
            frame: CGRect(x: 0, y: 0, width: 1800, height: 1169),
            menuBarHeight: 38
        )
        let external = ScreenMenuBarGeometry(
            frame: CGRect(x: 1800, y: 0, width: 2560, height: 1440),
            menuBarHeight: 25
        )
        let screens = [primary, external]

        // Inside primary menu bar
        XCTAssertTrue(MenuBarActivityPolicy.isPointInMenuBar(CGPoint(x: 1200, y: 1150), screens: screens))
        // Within vertical forgiveness margin just below primary menu bar
        XCTAssertTrue(MenuBarActivityPolicy.isPointInMenuBar(CGPoint(x: 1200, y: 1128), screens: screens))
        // Well below primary menu bar
        XCTAssertFalse(MenuBarActivityPolicy.isPointInMenuBar(CGPoint(x: 1200, y: 900), screens: screens))
        // Inside external monitor menu bar
        XCTAssertTrue(MenuBarActivityPolicy.isPointInMenuBar(CGPoint(x: 3200, y: 1425), screens: screens))
        // Below external monitor menu bar
        XCTAssertFalse(MenuBarActivityPolicy.isPointInMenuBar(CGPoint(x: 3200, y: 1200), screens: screens))
    }

    func testExternalMenuAndPopoverDetectionIgnoresPersistentOverlays() {
        let selfPID: pid_t = 1000
        let baseline: Set<CGWindowID> = [10, 11, 12]

        // Persistent overlays already present before expand must NOT block auto-collapse
        let persistentWindows = [
            OnScreenWindowSnapshot(windowID: 10, ownerPID: 804, ownerName: "TheBoringNotch", layer: 27, bounds: CGRect(x: 580, y: 0, width: 640, height: 210), alpha: 1),
            OnScreenWindowSnapshot(windowID: 11, ownerPID: 765, ownerName: "Nook", layer: 26, bounds: CGRect(x: 1786, y: 1155, width: 14, height: 14), alpha: 1),
            OnScreenWindowSnapshot(windowID: 12, ownerPID: 405, ownerName: "Window Server", layer: 24, bounds: CGRect(x: 0, y: 0, width: 1800, height: 39), alpha: 1)
        ]

        XCTAssertFalse(
            MenuBarActivityPolicy.hasActiveExternalMenuOrPopover(
                windows: persistentWindows,
                baselineWindowIDs: baseline,
                selfPID: selfPID,
                cursorCGPoint: CGPoint(x: 900, y: 600),
                menuBarBottomCGY: 38
            )
        )

        // Newly opened NSMenu (layer 101) blocks auto-collapse even when cursor is elsewhere
        let withContextMenu = persistentWindows + [
            OnScreenWindowSnapshot(windowID: 500, ownerPID: 2020, ownerName: "Tailscale", layer: 101, bounds: CGRect(x: 1300, y: 38, width: 220, height: 280), alpha: 1)
        ]
        XCTAssertTrue(
            MenuBarActivityPolicy.hasActiveExternalMenuOrPopover(
                windows: withContextMenu,
                baselineWindowIDs: baseline,
                selfPID: selfPID,
                cursorCGPoint: CGPoint(x: 500, y: 500),
                menuBarBottomCGY: 38
            )
        )

        // Newly opened menu bar NSPopover (layer 25 near top edge) blocks auto-collapse
        let withPopover = persistentWindows + [
            OnScreenWindowSnapshot(windowID: 501, ownerPID: 3030, ownerName: "Docker", layer: 25, bounds: CGRect(x: 1100, y: 42, width: 320, height: 420), alpha: 1)
        ]
        XCTAssertTrue(
            MenuBarActivityPolicy.hasActiveExternalMenuOrPopover(
                windows: withPopover,
                baselineWindowIDs: baseline,
                selfPID: selfPID,
                cursorCGPoint: CGPoint(x: 200, y: 500),
                menuBarBottomCGY: 38
            )
        )

        // Newly opened layer-0 menu bar popover (e.g. Google Drive / Electron) blocks auto-collapse even when cursor is elsewhere
        let withLayerZeroPopover = persistentWindows + [
            OnScreenWindowSnapshot(windowID: 503, ownerPID: 848, ownerName: "Google Drive", layer: 0, bounds: CGRect(x: 1050, y: 40, width: 380, height: 520), alpha: 1)
        ]
        XCTAssertTrue(
            MenuBarActivityPolicy.hasActiveExternalMenuOrPopover(
                windows: withLayerZeroPopover,
                baselineWindowIDs: baseline,
                selfPID: selfPID,
                cursorCGPoint: CGPoint(x: 200, y: 500),
                menuBarBottomCGY: 38,
                trackedPIDs: [848]
            )
        )

        // TuckBar's own windows are ignored here
        let ownWindow = persistentWindows + [
            OnScreenWindowSnapshot(windowID: 502, ownerPID: selfPID, ownerName: "TuckBar", layer: 101, bounds: CGRect(x: 1300, y: 38, width: 200, height: 200), alpha: 1)
        ]
        XCTAssertFalse(
            MenuBarActivityPolicy.hasActiveExternalMenuOrPopover(
                windows: ownWindow,
                baselineWindowIDs: baseline,
                selfPID: selfPID,
                cursorCGPoint: CGPoint(x: 200, y: 500),
                menuBarBottomCGY: 38
            )
        )
    }

    @MainActor
    func testPopupPanelOriginClamping() {
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 835)
        let panelSize = CGSize(width: 248, height: 200)

        // Centered cleanly beneath TuckBar icon
        let centered = HiddenAppsPopupController.computePanelOrigin(
            anchorFrame: CGRect(x: 1000, y: 875, width: 24, height: 25),
            panelSize: panelSize,
            screenVisibleFrame: visible
        )
        XCTAssertEqual(centered.x, 888)
        XCTAssertEqual(centered.y, 669)

        // Clamped near right screen edge
        let rightEdge = HiddenAppsPopupController.computePanelOrigin(
            anchorFrame: CGRect(x: 1400, y: 875, width: 24, height: 25),
            panelSize: panelSize,
            screenVisibleFrame: visible
        )
        XCTAssertEqual(rightEdge.x, 1182)

        // Clamped near left screen edge
        let leftEdge = HiddenAppsPopupController.computePanelOrigin(
            anchorFrame: CGRect(x: 20, y: 875, width: 24, height: 25),
            panelSize: panelSize,
            screenVisibleFrame: visible
        )
        XCTAssertEqual(leftEdge.x, 10)
    }

    @MainActor
    func testPopupBarTooltipOriginClamping() {
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 835)
        let panelFrame = CGRect(x: 900, y: 830, width: 240, height: 38)
        let tooltipSize = CGSize(width: 100, height: 26)

        // Centered beneath hovered icon cell and below the popup bar
        let centered = HiddenAppsPopupController.computeTooltipOrigin(
            anchorRect: CGRect(x: 960, y: 835, width: 30, height: 28),
            panelFrame: panelFrame,
            tooltipSize: tooltipSize,
            screenVisibleFrame: visible
        )
        XCTAssertEqual(centered.x, 925)
        XCTAssertEqual(centered.y, 798)

        // Clamped near right screen edge
        let rightEdge = HiddenAppsPopupController.computeTooltipOrigin(
            anchorRect: CGRect(x: 1410, y: 835, width: 30, height: 28),
            panelFrame: CGRect(x: 1200, y: 830, width: 230, height: 38),
            tooltipSize: tooltipSize,
            screenVisibleFrame: visible
        )
        XCTAssertEqual(rightEdge.x, 1330)

        // Clamped near left screen edge
        let leftEdge = HiddenAppsPopupController.computeTooltipOrigin(
            anchorRect: CGRect(x: 10, y: 835, width: 30, height: 28),
            panelFrame: CGRect(x: 10, y: 830, width: 230, height: 38),
            tooltipSize: tooltipSize,
            screenVisibleFrame: visible
        )
        XCTAssertEqual(leftEdge.x, 10)

        // Falls back above panel when there is no space below
        let nearBottom = HiddenAppsPopupController.computeTooltipOrigin(
            anchorRect: CGRect(x: 500, y: 46, width: 30, height: 28),
            panelFrame: CGRect(x: 420, y: 44, width: 200, height: 38),
            tooltipSize: tooltipSize,
            screenVisibleFrame: visible
        )
        XCTAssertEqual(nearBottom.y, 88)
    }

    func testNotificationBadgeMatching() {
        let hidden: Set<String> = ["com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.example.Quiet"]
        let byBundle = [
            "com.tinyspeck.slackmacgap": "3",
            "com.apple.mail": "9"
        ]
        let byTitle = [
            "discord": "•",
            "messages": "1"
        ]
        let names = [
            "com.tinyspeck.slackmacgap": "Slack",
            "com.hnc.Discord": "Discord",
            "com.example.Quiet": "Quiet"
        ]

        let matched = NotificationBadgeDetector.matchHiddenBadges(
            hiddenBundleIDs: hidden,
            dockBadgesByBundleID: byBundle,
            dockBadgesByTitle: byTitle,
            appDisplayNames: names
        )

        XCTAssertEqual(matched, [
            "com.tinyspeck.slackmacgap": "3",
            "com.hnc.Discord": "•"
        ])
    }

    @MainActor
    func testFilterTrackedThirdPartyAppsExcludesNonRunningAndSystemApps() {
        let states: [String: Bool] = [
            "com.example.RunningHidden": false,
            "com.example.RunningVisible": true,
            "com.example.NotLaunched": false,
            "com.example.AlsoStopped": true,
            "com.infinition.TuckBar": true,
            "com.apple.controlcenter": true,
            "com.apple.Safari": true
        ]
        let running: Set<String> = [
            "com.example.RunningHidden",
            "com.example.RunningVisible",
            "com.infinition.TuckBar",
            "com.apple.Safari"
        ]

        let filtered = MenuBarVisibilityBridge.filterTrackedThirdPartyApps(
            states: states,
            runningBundleIDs: running,
            excluding: "com.infinition.TuckBar",
            displayNameResolver: { $0.split(separator: ".").last.map(String.init) ?? $0 }
        )

        XCTAssertEqual(
            filtered.map(\.bundleID),
            ["com.example.RunningHidden", "com.example.RunningVisible"]
        )
    }

    @MainActor
    func testHiddenAppItemsOnlyReturnsRunningApps() {
        let suiteName = "com.infinition.TuckBar.runningFilterTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var currentlyRunning: Set<String> = ["com.example.Alpha", "com.example.Beta"]
        let coord = TuckCoordinator(
            settingsStore: SettingsStore(defaults: defaults, storageKey: "settings"),
            bridge: MenuBarVisibilityBridge(journal: HiddenAppsJournal(defaults: defaults, storageKey: "journal")),
            usesNativeHidingEngine: true,
            isDemoMode: true,
            runningBundleIDsProvider: { _ in currentlyRunning }
        )
        coord.activeHiddenBundleIDs = ["com.example.Alpha", "com.example.Beta", "com.example.Closed"]

        XCTAssertEqual(
            Set(coord.hiddenAppItems(for: .popupBar).map(\.bundleID)),
            ["com.example.Alpha", "com.example.Beta"]
        )
        XCTAssertEqual(
            Set(coord.hiddenAppItems(for: .popupList).map(\.bundleID)),
            ["com.example.Alpha", "com.example.Beta"]
        )

        // Simulate quitting Beta: it must disappear immediately from both bar and list
        currentlyRunning.remove("com.example.Beta")
        XCTAssertEqual(coord.runningHiddenBundleIDs, ["com.example.Alpha"])
        XCTAssertEqual(coord.hiddenAppItems(for: .popupBar).map(\.bundleID), ["com.example.Alpha"])
        XCTAssertEqual(coord.hiddenAppItems(for: .popupList).map(\.bundleID), ["com.example.Alpha"])
    }

    @MainActor
    func testHiddenAppItemsDoesNotCrashOnDuplicateOrderKeys() {
        let suiteName = "com.infinition.TuckBar.dupOrderTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let running: Set<String> = ["com.openai.codex", "com.openai.sky.CUAService", "com.example.Other"]
        let coord = TuckCoordinator(
            settingsStore: SettingsStore(defaults: defaults, storageKey: "settings"),
            bridge: MenuBarVisibilityBridge(journal: HiddenAppsJournal(defaults: defaults, storageKey: "journal")),
            usesNativeHidingEngine: true,
            isDemoMode: true,
            runningBundleIDsProvider: { _ in running }
        )
        coord.activeHiddenBundleIDs = running
        coord.lastKnownAppOrder = [
            "com.openai.sky.app",
            "com.openai.codex",
            "com.openai.codex",
            "com.openai.sky.CUAService",
            "com.openai.sky.CUAService"
        ]

        let items = coord.hiddenAppItems(for: .popupBar)
        XCTAssertEqual(
            items.map(\.bundleID),
            ["com.openai.codex", "com.openai.sky.CUAService", "com.example.Other"]
        )
    }

    @MainActor
    func testMergedAppOrderDeduplicatesAndPreservesOrder() {
        let fresh = TuckCoordinator.mergedAppOrder(
            existing: ["com.example.Old"],
            scanned: ["com.openai.sky.app", "com.openai.codex", "com.openai.codex", "com.example.A"],
            preserveExisting: false
        )
        XCTAssertEqual(fresh, ["com.openai.sky.app", "com.openai.codex", "com.example.A"])

        let preserved = TuckCoordinator.mergedAppOrder(
            existing: ["com.example.First", "com.example.Second", "com.example.First"],
            scanned: ["com.example.Second", "com.example.Third", "com.example.Third"],
            preserveExisting: true
        )
        XCTAssertEqual(preserved, ["com.example.First", "com.example.Second", "com.example.Third"])
    }

    func testTrackedAppsCodecSupportsAdhocBinaryAndMenuItemLocations() throws {
        let cuaURL = "file:///Users/test/.codex/computer-use/Codex%20Computer%20Use.app/Contents/MacOS/SkyComputerUseService"
        let rawToolURL = "file:///usr/local/bin/my-agent"

        let resolver: (URL) -> String? = { url in
            if url.path.contains("Codex Computer Use.app") {
                return "com.openai.sky.CUAService"
            }
            return nil
        }

        let raw: [Any] = [
            ["bundle": ["_0": "com.openai.sky.CUAService"]],
            ["isAllowed": true],
            ["adhocBinary": ["_0": ["relative": cuaURL]]],
            ["isAllowed": true],
            ["adhocBinary": ["_0": ["relative": rawToolURL]]],
            ["isAllowed": true],
            ["bundle": ["_0": "com.openai.codex"]],
            [
                "isAllowed": true,
                "menuItemLocations": [
                    ["bundle": ["_0": "com.openai.sky.app"]]
                ]
            ]
        ]

        let entries = TrackedAppsCodec.entries(in: raw, adhocResolver: resolver)
        XCTAssertEqual(entries.count, 4)

        let states = TrackedAppsCodec.allowedStates(in: raw, adhocResolver: resolver)
        XCTAssertEqual(states["com.openai.sky.CUAService"], true)
        XCTAssertEqual(states["adhoc:/usr/local/bin/my-agent"], true)
        XCTAssertEqual(states["com.openai.codex"], true)

        // Child bundle referenced in menuItemLocations resolves to parent tracked entry
        XCTAssertEqual(
            TrackedAppsCodec.resolveTrackedKey(
                bundleID: "com.openai.sky.app",
                parentBundleIDs: [],
                entries: entries
            ),
            "com.openai.codex"
        )

        // Hiding com.openai.sky.CUAService flips BOTH bundle and adhocBinary entries
        let hidden = TrackedAppsCodec.apply(
            hide: ["com.openai.sky.CUAService", "adhoc:/usr/local/bin/my-agent"],
            restore: [],
            to: raw,
            adhocResolver: resolver
        )
        let afterHide = TrackedAppsCodec.allowedStates(in: hidden.updated, adhocResolver: resolver)
        XCTAssertEqual(afterHide["com.openai.sky.CUAService"], false)
        XCTAssertEqual(afterHide["adhoc:/usr/local/bin/my-agent"], false)
        XCTAssertEqual((hidden.updated[1] as? [String: Any])?["isAllowed"] as? Bool, false)
        XCTAssertEqual((hidden.updated[3] as? [String: Any])?["isAllowed"] as? Bool, false)

        // Restoring flips both entries back to true
        let restored = TrackedAppsCodec.apply(
            hide: [],
            restore: ["com.openai.sky.CUAService"],
            to: hidden.updated,
            adhocResolver: resolver
        )
        let afterRestore = TrackedAppsCodec.allowedStates(in: restored.updated, adhocResolver: resolver)
        XCTAssertEqual(afterRestore["com.openai.sky.CUAService"], true)
        XCTAssertEqual((restored.updated[1] as? [String: Any])?["isAllowed"] as? Bool, true)
        XCTAssertEqual((restored.updated[3] as? [String: Any])?["isAllowed"] as? Bool, true)
    }

    @MainActor
    func testToggleAppVisibilitySelectionKeepsPinnedAndExcludedDisjoint() {
        let suiteName = "com.infinition.TuckBar.toggleSelectionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coord = TuckCoordinator(
            settingsStore: SettingsStore(defaults: defaults, storageKey: "settings"),
            bridge: MenuBarVisibilityBridge(journal: HiddenAppsJournal(defaults: defaults, storageKey: "journal")),
            usesNativeHidingEngine: true,
            isDemoMode: true
        )

        coord.toggleAppVisibilitySelection("com.openai.sky.CUAService")
        XCTAssertTrue(coord.settings.pinnedHiddenBundleIDs.contains("com.openai.sky.CUAService"))
        XCTAssertFalse(coord.settings.excludedBundleIDs.contains("com.openai.sky.CUAService"))
        XCTAssertTrue(coord.isAppMarkedForTuck("com.openai.sky.CUAService"))

        coord.toggleAppVisibilitySelection("com.openai.sky.CUAService")
        XCTAssertFalse(coord.settings.pinnedHiddenBundleIDs.contains("com.openai.sky.CUAService"))
        XCTAssertTrue(coord.settings.excludedBundleIDs.contains("com.openai.sky.CUAService"))
        XCTAssertFalse(coord.isAppMarkedForTuck("com.openai.sky.CUAService"))
    }

    func testTrackedAppsCodecRepairsMissingSelfInMenuItemLocations() throws {
        // Real macOS 27 case: com.openai.codex isAllowed=false, but menuItemLocations only lists com.openai.sky.app
        let raw: [Any] = [
            ["bundle": ["_0": "com.openai.codex"]],
            [
                "isAllowed": false,
                "location": ["bundle": ["_0": "com.openai.codex"]],
                "menuItemLocations": [
                    ["bundle": ["_0": "com.openai.sky.app"]]
                ]
            ]
        ]

        let beforeEntries = TrackedAppsCodec.entries(in: raw)
        XCTAssertEqual(beforeEntries.count, 1)
        XCTAssertFalse(beforeEntries[0].hasSelfInMenuItemLocations)

        let repaired = TrackedAppsCodec.apply(
            hide: [],
            restore: [],
            repairMenuItemLocations: ["com.openai.codex"],
            to: raw
        )
        XCTAssertEqual(repaired.hiddenNow, ["com.openai.codex"])

        let afterEntries = TrackedAppsCodec.entries(in: repaired.updated)
        XCTAssertEqual(afterEntries.count, 1)
        XCTAssertTrue(afterEntries[0].hasSelfInMenuItemLocations)
        XCTAssertEqual(afterEntries[0].associatedIdentifiers, ["com.openai.sky.app"])
        XCTAssertEqual(afterEntries[0].isAllowed, false)

        let valDict = try XCTUnwrap(repaired.updated[1] as? [String: Any])
        let menuLocs = try XCTUnwrap(valDict["menuItemLocations"] as? [Any])
        XCTAssertEqual(menuLocs.count, 2)
    }
}
