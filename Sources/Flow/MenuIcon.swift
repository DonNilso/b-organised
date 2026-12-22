import AppKit

/// Honeycomb outline for the menu bar: three hexagons, drawn as a template image (macOS tints it).
/// Same geometry as Resources/MenuIcon.svg (16-unit grid, shown at 18 pt), so it stays sharp at any scale.
enum MenuIcon {
    static let image: NSImage = {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            let s = rect.width / 16
            NSColor.black.setStroke()
            for c in [CGPoint(x: 4.3, y: 10.6), CGPoint(x: 11.7, y: 10.6), CGPoint(x: 8, y: 4.3)] {
                let p = NSBezierPath()
                for k in 0..<6 {
                    let a = Double(k) * .pi / 3 - .pi / 2
                    let pt = NSPoint(x: (c.x + 3 * cos(a)) * s, y: (c.y + 3 * sin(a)) * s)
                    k == 0 ? p.move(to: pt) : p.line(to: pt)
                }
                p.close()
                p.lineWidth = 1.2 * s
                p.lineJoinStyle = .round
                p.stroke()
            }
            return true
        }
        img.isTemplate = true
        return img
    }()
}
