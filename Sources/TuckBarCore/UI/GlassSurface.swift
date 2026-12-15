import AppKit
import SwiftUI

public enum GlassEffectSupport {
    /// True on macOS 26+ where native Liquid Glass (`NSGlassEffectView`) is present in AppKit.
    public static var isAvailable: Bool {
        if #available(macOS 26.0, *) {
            return NSClassFromString("NSGlassEffectView") != nil
        }
        return false
    }

    /// Creates a panel background container view: native macOS Liquid Glass when enabled and supported,
    /// or classic frosted `NSVisualEffectView` otherwise.
    @MainActor
    public static func makePanelContainer(
        contentView: NSView,
        useGlass: Bool,
        cornerRadius: CGFloat
    ) -> NSView {
        if useGlass, isAvailable {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView()
                glass.style = .regular
                glass.cornerRadius = cornerRadius
                glass.contentView = contentView
                return glass
            }
            #endif
            if let glassClass = NSClassFromString("NSGlassEffectView") as? NSView.Type {
                let glass = glassClass.init(frame: .zero)
                glass.setValue(cornerRadius, forKey: "cornerRadius")
                glass.setValue(contentView, forKey: "contentView")
                return glass
            }
        }

        let visual = NSVisualEffectView()
        visual.material = .popover
        visual.blendingMode = .behindWindow
        visual.state = .active
        visual.wantsLayer = true
        visual.layer?.cornerRadius = cornerRadius
        visual.layer?.masksToBounds = true
        visual.layer?.borderWidth = 0.75
        visual.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor

        contentView.translatesAutoresizingMaskIntoConstraints = false
        visual.addSubview(contentView)
        NSLayoutConstraint.activate([
            contentView.leadingAnchor.constraint(equalTo: visual.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: visual.trailingAnchor),
            contentView.topAnchor.constraint(equalTo: visual.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: visual.bottomAnchor)
        ])
        return visual
    }
}

public struct TuckGlassCardModifier: ViewModifier {
    let enabled: Bool
    let cornerRadius: CGFloat

    public init(enabled: Bool, cornerRadius: CGFloat = 9) {
        self.enabled = enabled
        self.cornerRadius = cornerRadius
    }

    public func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if enabled, #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius))
        } else {
            fallbackCard(content)
        }
        #else
        fallbackCard(content)
        #endif
    }

    private func fallbackCard(_ content: Content) -> some View {
        content
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
    }
}

public extension View {
    func tuckGlassCard(enabled: Bool, cornerRadius: CGFloat = 9) -> some View {
        modifier(TuckGlassCardModifier(enabled: enabled, cornerRadius: cornerRadius))
    }
}
