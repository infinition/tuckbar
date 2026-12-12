import AppKit

@MainActor
public enum TuckBarGlyph {
    public static func toggleImage(style: ToggleIconStyle, state: TuckState) -> NSImage {
        let isCollapsed = state.isCollapsed
        let isPinned = state.isPinned

        switch style {
        case .infinity:
            let weight: NSFont.Weight = isPinned ? .heavy : (isCollapsed ? .regular : .medium)
            let size: CGFloat = isPinned ? 14.0 : 13.5
            let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
            if let img = NSImage(systemSymbolName: "infinity", accessibilityDescription: "TuckBar")?
                .withSymbolConfiguration(cfg) {
                img.isTemplate = true
                return img
            }
            return drawFallbackInfinity(isPinned: isPinned)

        case .chevron:
            let symbol = isCollapsed ? "chevron.left" : "chevron.right"
            let weight: NSFont.Weight = isPinned ? .heavy : .medium
            let cfg = NSImage.SymbolConfiguration(pointSize: 12.0, weight: weight)
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "TuckBar")?
                .withSymbolConfiguration(cfg) {
                img.isTemplate = true
                return img
            }
            return drawFallbackInfinity(isPinned: isPinned)

        case .dot:
            let symbol = isPinned ? "record.circle.fill" : (isCollapsed ? "circle.fill" : "circle")
            let cfg = NSImage.SymbolConfiguration(pointSize: isPinned ? 11.0 : 8.5, weight: .semibold)
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "TuckBar")?
                .withSymbolConfiguration(cfg) {
                img.isTemplate = true
                return img
            }
            return drawFallbackInfinity(isPinned: isPinned)
        }
    }

    private static func drawFallbackInfinity(isPinned: Bool) -> NSImage {
        let size = NSSize(width: 20, height: 16)
        let img = NSImage(size: size, flipped: false) { rect in
            let lineWidth: CGFloat = isPinned ? 2.4 : 1.6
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
