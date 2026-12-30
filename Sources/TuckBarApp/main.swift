import AppKit
import SwiftUI
import Foundation
import TuckBarCore

@MainActor
final class TuckBarAppDelegate: NSObject, NSApplicationDelegate {
    private var didStartCoordinator = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--dump-tracked") {
            let bridge = MenuBarVisibilityBridge()
            for line in bridge.debugDumpTrackedApplications() {
                print(line)
            }
            NSApp.terminate(nil)
            return
        }

        if let idx = CommandLine.arguments.firstIndex(of: "--render-screenshots"),
           idx + 1 < CommandLine.arguments.count {
            let outDir = URL(fileURLWithPath: CommandLine.arguments[idx + 1], isDirectory: true)
            renderScreenshots(to: outDir)
            NSApp.terminate(nil)
            return
        }

        if let bundleID = Bundle.main.bundleIdentifier {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            if running.count > 1 {
                NSApp.terminate(nil)
                return
            }
        }

        didStartCoordinator = true
        TuckCoordinator.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if didStartCoordinator {
            TuckCoordinator.shared.shutdown()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private func renderScreenshots(to outDir: URL) {
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        L10n.shared.setLanguage(.en)

        let coord = TuckCoordinator.makeDemoCoordinator()

        capture(
            view: MenuBarComparisonPreview()
                .frame(width: 680, height: 180)
                .background(Color(red: 0.09, green: 0.10, blue: 0.13))
                .environment(\.colorScheme, .dark),
            size: NSSize(width: 680, height: 180),
            to: outDir.appendingPathComponent("menubar_comparison.png")
        )

        capture(
            view: GuidePopoverView(coordinator: coord, onDoneTuck: {}, onClose: {})
                .frame(width: 372, height: 500)
                .background(Color(red: 0.11, green: 0.12, blue: 0.15))
                .environment(\.colorScheme, .dark),
            size: NSSize(width: 372, height: 500),
            to: outDir.appendingPathComponent("guide_popover.png")
        )
    }

    private func capture<V: View>(view: V, size: NSSize, to url: URL) {
        let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.wantsLayer = true

        let win = NSWindow(
            contentRect: NSRect(x: -2400, y: -2400, width: size.width, height: size.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.appearance = NSAppearance(named: .darkAqua)
        win.backgroundColor = NSColor(red: 0.09, green: 0.10, blue: 0.13, alpha: 1.0)
        win.contentView = hosting
        win.orderFront(nil)

        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        hosting.layoutSubtreeIfNeeded()

        let scale: CGFloat = 2.0
        let pw = Int(hosting.bounds.width * scale)
        let ph = Int(hosting.bounds.height * scale)
        if let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pw,
            pixelsHigh: ph,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) {
            rep.size = hosting.bounds.size
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: url)
            }
        }
        win.orderOut(nil)
        win.close()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = TuckBarAppDelegate()
app.delegate = delegate
app.run()
