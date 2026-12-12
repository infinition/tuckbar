import XCTest
@testable import TuckBarCore

final class TuckBarCoreTests: XCTestCase {
    func testThreeStateCycleWithAndWithoutAutoCollapse() {
        // With auto-collapse enabled: collapsed -> expandedTemporary -> expandedPinned -> collapsed
        XCTAssertEqual(TuckState.collapsed.nextState(autoCollapseEnabled: true), .expandedTemporary)
        XCTAssertEqual(TuckState.expandedTemporary.nextState(autoCollapseEnabled: true), .expandedPinned)
        XCTAssertEqual(TuckState.expandedPinned.nextState(autoCollapseEnabled: true), .collapsed)

        // With auto-collapse disabled: direct 2-state toggle collapsed <-> expandedPinned
        XCTAssertEqual(TuckState.collapsed.nextState(autoCollapseEnabled: false), .expandedPinned)
        XCTAssertEqual(TuckState.expandedPinned.nextState(autoCollapseEnabled: false), .collapsed)
    }

    func testCollapsedLengthOnNotchedDisplay() {
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        let auxTopRight = CGRect(x: 1010, y: 1131, width: 790, height: 38)

        // Icon right edge at 1350 -> available 340 - 14 = 326
        let len = TuckLayoutPolicy.collapsedLength(
            itemMaxX: 1350,
            screenFrame: screen,
            auxiliaryTopRightArea: auxTopRight
        )
        XCTAssertEqual(len, 326)

        // Never shrinks below expandedToggleLength even if very close to notch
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
        // 2100 - (0 + 380) - 14 = 1706
        XCTAssertEqual(len, 1706)
    }

    func testAdjustedCollapsedLengthCompensatesDrift() {
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        let auxTopRight = CGRect(x: 1010, y: 1131, width: 790, height: 38)

        // Small jitter inside tolerance -> nil (no layout churn)
        XCTAssertNil(
            TuckLayoutPolicy.adjustedCollapsedLength(
                currentLength: 300,
                currentMinX: 1012,
                screenFrame: screen,
                auxiliaryTopRightArea: auxTopRight
            )
        )

        // Adjacent icon shrank so minX drifted +20 pt right -> widen by 20 pt back to notch edge
        XCTAssertEqual(
            TuckLayoutPolicy.adjustedCollapsedLength(
                currentLength: 300,
                currentMinX: 1030,
                screenFrame: screen,
                auxiliaryTopRightArea: auxTopRight
            ),
            320
        )

        // Adjacent icon grew so minX drifted -18 pt into notch -> narrow by 18 pt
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

    func testSettingsStoreRoundTripAndClamping() {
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
            hasCompletedOnboarding: true
        )
        store.save(custom)
        XCTAssertEqual(store.load(), custom)

        let clamped = TuckBarSettings(autoCollapseSeconds: 999)
        XCTAssertEqual(clamped.autoCollapseSeconds, 10)
    }
}
