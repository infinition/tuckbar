import XCTest
@testable import TuckBarCore

final class TuckBarCoreTests: XCTestCase {
    func testSeparatorLengthPolicy() {
        XCTAssertEqual(
            TuckLayoutPolicy.separatorLength(isCollapsed: true, showDividerWhenExpanded: true),
            TuckLayoutPolicy.collapsedSeparatorLength
        )
        XCTAssertEqual(
            TuckLayoutPolicy.separatorLength(isCollapsed: true, showDividerWhenExpanded: false),
            TuckLayoutPolicy.collapsedSeparatorLength
        )
        XCTAssertEqual(
            TuckLayoutPolicy.separatorLength(isCollapsed: false, showDividerWhenExpanded: true),
            TuckLayoutPolicy.expandedDividerVisibleLength
        )
        XCTAssertEqual(
            TuckLayoutPolicy.separatorLength(isCollapsed: false, showDividerWhenExpanded: false),
            TuckLayoutPolicy.expandedDividerMinimalLength
        )
    }

    func testSelfLockoutOrderGuard() {
        // Separator strictly left of toggle -> safe to collapse
        XCTAssertTrue(TuckLayoutPolicy.canSafelyCollapse(separatorMinX: 980, toggleMinX: 1000))
        // Separator dragged right of toggle -> refuse collapse so user cannot hide toggle itself
        XCTAssertFalse(TuckLayoutPolicy.canSafelyCollapse(separatorMinX: 1024, toggleMinX: 1000))
        // Identical X -> refuse
        XCTAssertFalse(TuckLayoutPolicy.canSafelyCollapse(separatorMinX: 1000, toggleMinX: 1000))
        // Unknown window coordinates (e.g. offscreen at boot) -> allow collapse
        XCTAssertTrue(TuckLayoutPolicy.canSafelyCollapse(separatorMinX: nil, toggleMinX: nil))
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

        // Unsupported auto-collapse value clamps safely to default 10s
        let clamped = TuckBarSettings(autoCollapseSeconds: 999)
        XCTAssertEqual(clamped.autoCollapseSeconds, 10)
    }
}
