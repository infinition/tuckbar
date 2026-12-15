import AppKit
import CoreGraphics
import Foundation

public struct ScreenMenuBarGeometry: Equatable, Sendable {
    public let frame: CGRect
    public let menuBarHeight: CGFloat

    public init(frame: CGRect, menuBarHeight: CGFloat) {
        self.frame = frame
        self.menuBarHeight = menuBarHeight
    }
}

public struct OnScreenWindowSnapshot: Equatable, Sendable {
    public let windowID: CGWindowID
    public let ownerPID: pid_t
    public let ownerName: String
    public let layer: Int
    public let bounds: CGRect
    public let alpha: Double

    public init(
        windowID: CGWindowID,
        ownerPID: pid_t,
        ownerName: String,
        layer: Int,
        bounds: CGRect,
        alpha: Double
    ) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.layer = layer
        self.bounds = bounds
        self.alpha = alpha
    }
}

public enum MenuBarActivityPolicy {
    private static let ignoredOwners: Set<String> = [
        "Window Server",
        "Dock"
    ]

    /// Returns true if an AppKit-coordinate point (origin bottom-left) lies inside any screen's menu bar band.
    public static func isPointInMenuBar(
        _ point: CGPoint,
        screens: [ScreenMenuBarGeometry],
        verticalMargin: CGFloat = 6
    ) -> Bool {
        for screen in screens {
            let minX = screen.frame.minX
            let maxX = screen.frame.maxX
            let barBottom = screen.frame.maxY - max(screen.menuBarHeight, 24) - verticalMargin
            let barTop = screen.frame.maxY + 2
            if point.x >= minX && point.x <= maxX && point.y >= barBottom && point.y <= barTop {
                return true
            }
        }
        return false
    }

    public static func isPointInRect(_ point: CGPoint, rect: CGRect?, margin: CGFloat = 6) -> Bool {
        guard let rect else { return false }
        return rect.insetBy(dx: -margin, dy: -margin).contains(point)
    }

    /// Detects whether any external menu bar context menu (`NSMenu`) or newly opened popover/panel is visible.
    /// Baseline window IDs filter out persistent floating widgets (notch utilities, HUDs, etc.).
    /// When `trackedPIDs` is non-empty (e.g. an app just clicked from the popup), any newly opened
    /// menu-bar-anchored popover window of that app (including `layer == 0` Electron/AppKit panels)
    /// keeps the app visible until dismissed.
    public static func hasActiveExternalMenuOrPopover(
        windows: [OnScreenWindowSnapshot],
        baselineWindowIDs: Set<CGWindowID>,
        selfPID: pid_t,
        cursorCGPoint: CGPoint?,
        menuBarBottomCGY: CGFloat,
        trackedPIDs: Set<pid_t> = []
    ) -> Bool {
        let popupMenuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))

        for window in windows {
            if window.ownerPID == selfPID { continue }
            if ignoredOwners.contains(window.ownerName) { continue }
            if window.alpha <= 0.01 { continue }
            if window.bounds.width < 16 || window.bounds.height < 16 { continue }

            let isNewWindow = !baselineWindowIDs.contains(window.windowID)

            // 1. Standard context / pull-down menus (NSMenu / Carbon menu at popUpMenuWindow level ~101)
            if window.layer >= popupMenuLevel - 1 {
                if isNewWindow {
                    return true
                }
                if let cursor = cursorCGPoint, window.bounds.insetBy(dx: -8, dy: -8).contains(cursor) {
                    return true
                }
                continue
            }

            // 2. Newly opened menu bar popovers / MenuBarExtra(.window) / NSPanel (floating / status / modal layers)
            if isNewWindow && window.layer >= 3 {
                guard window.bounds.width >= 36 && window.bounds.height >= 28 else { continue }
                if trackedPIDs.contains(window.ownerPID) {
                    return true
                }
                if window.bounds.minY <= menuBarBottomCGY + 90 {
                    return true
                }
                if let cursor = cursorCGPoint, window.bounds.insetBy(dx: -8, dy: -8).contains(cursor) {
                    return true
                }
                continue
            }

            // 3. Newly opened normal-level (layer 0) menu bar popovers (e.g. Google Drive, Electron, custom AppKit panels)
            if isNewWindow && window.layer >= 0 {
                let isPopoverSized = window.bounds.width >= 60 && window.bounds.width <= 900 &&
                    window.bounds.height >= 40 && window.bounds.height <= 950
                let isNearMenuBar = window.bounds.minY <= menuBarBottomCGY + 90

                if trackedPIDs.contains(window.ownerPID) && isPopoverSized && isNearMenuBar {
                    return true
                }
                if isPopoverSized && window.bounds.minY <= menuBarBottomCGY + 56 && window.bounds.width <= 760 {
                    return true
                }
                if isPopoverSized && isNearMenuBar,
                   let cursor = cursorCGPoint,
                   window.bounds.insetBy(dx: -6, dy: -6).contains(cursor) {
                    return true
                }
            }
        }
        return false
    }
}

/// Lightweight activity guard that runs strictly while TuckBar is expanded or temporarily revealing an app.
/// Stops completely once collapsed so idle CPU stays at zero.
@MainActor
public final class MenuBarActivityMonitor {
    private var timer: Timer?
    private var baselineWindowIDs: Set<CGWindowID> = []
    private var trackedPIDs: Set<pid_t> = []
    private var lastActiveUptime: TimeInterval = 0
    private var idleTimeout: TimeInterval = 10
    private var popupFrameProvider: (() -> CGRect?)?
    private var isOwnUIActive: (() -> Bool)?
    private var onIdleTimeout: (() -> Void)?

    public init() {}

    public var isRunning: Bool {
        timer != nil
    }

    public func start(
        idleTimeout: TimeInterval,
        baselineWindowIDs: Set<CGWindowID>? = nil,
        trackedPIDs: Set<pid_t> = [],
        popupFrameProvider: @escaping () -> CGRect?,
        isOwnUIActive: @escaping () -> Bool,
        onIdleTimeout: @escaping () -> Void
    ) {
        stop()
        guard idleTimeout > 0 else { return }

        self.idleTimeout = idleTimeout
        self.trackedPIDs = trackedPIDs
        self.popupFrameProvider = popupFrameProvider
        self.isOwnUIActive = isOwnUIActive
        self.onIdleTimeout = onIdleTimeout
        self.baselineWindowIDs = baselineWindowIDs ?? Set(Self.captureOnScreenWindows().map(\.windowID))
        self.lastActiveUptime = ProcessInfo.processInfo.systemUptime

        let newTimer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        newTimer.tolerance = 0.08
        RunLoop.main.add(newTimer, forMode: .common)
        self.timer = newTimer
    }

    public func refreshBaseline() {
        baselineWindowIDs = Set(Self.captureOnScreenWindows().map(\.windowID))
    }

    public func touchActivity() {
        lastActiveUptime = ProcessInfo.processInfo.systemUptime
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        popupFrameProvider = nil
        isOwnUIActive = nil
        onIdleTimeout = nil
        baselineWindowIDs.removeAll()
        trackedPIDs.removeAll()
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        if isUserActivelyInteracting() {
            lastActiveUptime = now
            return
        }

        if now - lastActiveUptime >= idleTimeout {
            let callback = onIdleTimeout
            stop()
            callback?()
        }
    }

    public func isUserActivelyInteracting() -> Bool {
        if isOwnUIActive?() == true {
            return true
        }

        if NSEvent.pressedMouseButtons != 0 {
            return true
        }

        let mouse = NSEvent.mouseLocation
        let screens = Self.currentScreenGeometries()
        if MenuBarActivityPolicy.isPointInMenuBar(mouse, screens: screens) {
            return true
        }

        if MenuBarActivityPolicy.isPointInRect(mouse, rect: popupFrameProvider?()) {
            return true
        }

        let cursorCG = Self.appKitToCGPoint(mouse)
        let maxBarHeight = screens.map(\.menuBarHeight).max() ?? NSStatusBar.system.thickness
        let windows = Self.captureOnScreenWindows()

        if MenuBarActivityPolicy.hasActiveExternalMenuOrPopover(
            windows: windows,
            baselineWindowIDs: baselineWindowIDs,
            selfPID: getpid(),
            cursorCGPoint: cursorCG,
            menuBarBottomCGY: max(38, maxBarHeight),
            trackedPIDs: trackedPIDs
        ) {
            return true
        }

        return false
    }

    private static func currentScreenGeometries() -> [ScreenMenuBarGeometry] {
        NSScreen.screens.map { screen in
            let auxHeight = screen.auxiliaryTopRightArea?.height ?? 0
            let visibleDelta = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
            let barHeight = max(auxHeight, visibleDelta, NSStatusBar.system.thickness, 24)
            return ScreenMenuBarGeometry(frame: screen.frame, menuBarHeight: barHeight)
        }
    }

    private static func appKitToCGPoint(_ point: CGPoint) -> CGPoint? {
        guard let primary = NSScreen.screens.first else { return nil }
        return CGPoint(x: point.x, y: primary.frame.maxY - point.y)
    }

    public static func captureOnScreenWindows() -> [OnScreenWindowSnapshot] {
        guard let rawList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        var result: [OnScreenWindowSnapshot] = []
        result.reserveCapacity(rawList.count)

        for dict in rawList {
            guard let idNum = dict[kCGWindowNumber as String] as? NSNumber,
                  let pidNum = dict[kCGWindowOwnerPID as String] as? NSNumber,
                  let layerNum = dict[kCGWindowLayer as String] as? NSNumber,
                  let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }
            let ownerName = dict[kCGWindowOwnerName as String] as? String ?? ""
            let alpha = (dict[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            result.append(
                OnScreenWindowSnapshot(
                    windowID: CGWindowID(idNum.uint32Value),
                    ownerPID: pid_t(pidNum.int32Value),
                    ownerName: ownerName,
                    layer: layerNum.intValue,
                    bounds: bounds,
                    alpha: alpha
                )
            )
        }
        return result
    }
}
