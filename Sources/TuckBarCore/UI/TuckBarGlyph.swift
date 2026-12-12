import AppKit

@MainActor
public enum TuckBarGlyph {
    public static func toggleImage(style: ToggleIconStyle, isCollapsed: Bool) -> NSImage {
        switch style {
        case .infinity:
            let weight: NSFont.Weight = isCollapsed ? .medium : .bold
            let cfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: weight)
            if let img = NSImage(systemSymbolName: "infinity", accessibilityDescription: "TuckBar")?
                .withSymbolConfiguration(cfg) {
                img.isTemplate = true
                return img
            }
            return drawFallbackInfinity(isCollapsed: isCollapsed)

        case .chevron:
            let symbol = isCollapsed ? "chevron.left" : "chevron.right"
            let cfg = NSImage.SymbolConfiguration(pointSize: 12.0, weight: .semibold)
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "TuckBar")?
                .withSymbolConfiguration(cfg) {
                img.isTemplate = true
                return img
            }
            return drawFallbackInfinity(isCollapsed: isCollapsed)

        case .dot:
            let symbol = isCollapsed ? "circle.fill" : "circle"
            let cfg = NSImage.SymbolConfiguration(pointSize: 8.5, weight: .medium)
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "TuckBar")?
                .withSymbolConfiguration(cfg) {
                img.isTemplate = true
                return img
            }
            return drawFallbackInfinity(isCollapsed: isCollapsed)
        }
    }

    public static func dividerImage() -> NSImage {
        let size = NSSize(width: 10, height: 18)
        let img = NSImage(size: size, flipped: false) { rect in
            let pill = NSRect(x: rect.midX - 1.0, y: rect.midY - 6.0, width: 2.0, height: 12.0)
            NSColor.labelColor.withAlphaComponent(0.42).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 1.0, yRadius: 1.0).fill()
            return true
        }
        img.isTemplate = true
        return img
    }

    private static func drawFallbackInfinity(isCollapsed: Bool) -> NSImage {
        let size = NSSize(width: 20, height: 16)
        let img = NSImage(size: size, flipped: false) { rect in
            let lineWidth: CGFloat = isCollapsed ? 1.6 : 2.1
            NSColor.labelColor.setStroke()
            let r: CGFloat = 3.5
            let left = NSBezierPath(ovalIn: NSRect(x: rect.midX - r * 2 - 0.5, y: rect.midY - r, width: r * 2, height: r * 2))
            let right = NSBezierPath(ovalIn: NSRect(x: rect.midX + 0.5, y: rect.midY - r, width: r * 2, height: r * 2))
            left.lineWidth = lineWidth
            right.lineWidth = lineWidth
            left.stroke()
            right.stroke()
            return true
        }
        img.isTemplate = true
        return img
    }
}
