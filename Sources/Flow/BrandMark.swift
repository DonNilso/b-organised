import SwiftUI
import AppKit

/// B² mark: two Bs mirrored on a shared spine. With `bee`, it gets a head and antennae.
/// Drawn from the same paths as the BB logo canvas, in a 280 x 300 design space.
enum BBPath {
    /// Right half of the mark (one B); mirrored for the left.
    static func wing(mirrored: Bool) -> Path {
        var p = Path()
        let m: CGFloat = mirrored ? -1 : 1
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * m, y: y) }
        p.move(to: pt(0, 18))
        p.addCurve(to: pt(120, 48), control1: pt(38, -14), control2: pt(128, -8))
        p.addCurve(to: pt(0, 104), control1: pt(113, 94), control2: pt(52, 104))
        p.addCurve(to: pt(95, 160), control1: pt(52, 104), control2: pt(104, 116))
        p.addCurve(to: pt(0, 198), control1: pt(88, 198), control2: pt(38, 204))
        return p
    }
    static var spine: Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 10))
        p.addCurve(to: CGPoint(x: 0, y: 202), control1: CGPoint(x: -2, y: 70), control2: CGPoint(x: 2, y: 140))
        return p
    }
    static var antennae: Path {
        var p = Path()
        p.move(to: CGPoint(x: -6, y: -41)); p.addQuadCurve(to: CGPoint(x: -27, y: -67), control: CGPoint(x: -10, y: -60))
        p.move(to: CGPoint(x: 6, y: -41)); p.addQuadCurve(to: CGPoint(x: 27, y: -67), control: CGPoint(x: 10, y: -60))
        return p
    }

    /// Draws the mark centred at `center`, `height` points tall, rotated by `angle`.
    static func draw(_ ctx: inout GraphicsContext, center: CGPoint, height: CGFloat, angle: Angle = .zero,
                     bee: Bool, color: Color) {
        let top: CGFloat = bee ? -80 : -12
        let bottom: CGFloat = 214
        let s = height / (bottom - top)
        var c = ctx
        c.translateBy(x: center.x, y: center.y)
        c.rotate(by: angle)
        c.scaleBy(x: s, y: s)
        c.translateBy(x: 0, y: -(top + bottom) / 2)
        let style = StrokeStyle(lineWidth: 22, lineCap: .round, lineJoin: .round)
        c.stroke(wing(mirrored: false), with: .color(color), style: style)
        c.stroke(wing(mirrored: true), with: .color(color), style: style)
        c.stroke(spine, with: .color(color), style: style)
        if bee {
            c.fill(Path(ellipseIn: CGRect(x: -16, y: -43, width: 32, height: 32)), with: .color(color))
            c.stroke(antennae, with: .color(color), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            c.fill(Path(ellipseIn: CGRect(x: -33, y: -72, width: 10, height: 10)), with: .color(color))
            c.fill(Path(ellipseIn: CGRect(x: 23, y: -72, width: 10, height: 10)), with: .color(color))
        }
    }
}

/// The wordmark: a "b" with Brand.exponent as its exponent, in grey. Weight 600, like the b in b².
struct Wordmark: View {
    @Environment(\.theme) var th
    var size: CGFloat = 20

    var body: some View {
        // One Text, so the exponent sits on the b's baseline, raised: 0.42 of the size, up 1.05 of its own size.
        (Text("b").font(.system(size: size, weight: .semibold)).kerning(size * 0.005)
            .foregroundColor(th.text)
         + Text(Brand.exponent).font(.system(size: size * 0.42, weight: .medium)).tracking(-size * 0.004)
            .baselineOffset(size * 0.42 * 1.05)
            .foregroundColor(th.dark ? Color(hex: 0x8A877F) : Color(hex: 0x6B6F73)))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Brand.name)
    }
}

/// The app's name. Plain text (Dock, menus, Finder) can't do superscript, so it's "b·organised" with a middle dot;
/// the wordmark sets "organised" as the b's exponent. build-app.sh has the same name in NAME: change both together.
enum Brand {
    static let name = "b·organised"
    static let exponent = "organised"
    /// Show the b-superscript wordmark (sidebar, About) instead of the plain name and the B² bee.
    static let useWordmark = true
}

/// The honeycomb icon in the About window, drawn like the app icon: 7 flat hexagon outlines.
struct CombMark: View {
    @Environment(\.theme) var th
    var body: some View {
        Canvas { ctx, size in
            let s = size.width / 100
            let centres: [CGPoint] = [(50, 50), (30.1, 50), (69.9, 50), (40.05, 32.75), (59.95, 32.75),
                                      (40.05, 67.25), (59.95, 67.25)].map { CGPoint(x: $0.0, y: $0.1) }
            for c in centres {
                var p = Path()
                for k in 0..<6 {
                    let a = Double(k) * .pi / 3 - .pi / 2
                    let pt = CGPoint(x: (c.x + 7.9 * cos(a)) * s, y: (c.y + 7.9 * sin(a)) * s)
                    k == 0 ? p.move(to: pt) : p.addLine(to: pt)
                }
                p.closeSubpath()
                ctx.stroke(p, with: .color(th.text), style: StrokeStyle(lineWidth: 2.6 * s, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

/// About window: the comb, the wordmark (or the plain name), the version and the credit. Opened from the app menu.
struct AboutView: View {
    @EnvironmentObject var store: TaskStore
    var body: some View {
        let th = Theme(dark: store.dark, areaColors: store.areaColors)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        VStack(spacing: 18) {
            CombMark().frame(width: 72, height: 72)
            if Brand.useWordmark {
                Wordmark(size: 44)
            } else {
                Text(Brand.name).font(.system(size: 34, weight: .semibold)).foregroundStyle(th.text)
            }
            Text(version.isEmpty ? "by b²" : "Version \(version) · by b²")
                .font(.system(size: 12)).foregroundStyle(th.muted)
        }
        .padding(.horizontal, 56).padding(.top, 36).padding(.bottom, 32)
        .frame(minWidth: 300)
        .background(th.bg)
        .environment(\.theme, th)
    }
}

/// Sidebar footer (simplify pass): only the B² bee, flying in on a dotted loop. No
/// wordmark, no "made with" line. The bee is my art (Resources/BeeMark.png) as a template image;
/// the trail is drawn (same curve as the mockup) so it stays sharp. Falls back to the drawn mark.
struct BeeFlight: View {
    @Environment(\.theme) var th
    private static let bee: NSImage? = {
        guard let url = Bundle.main.url(forResource: "BeeMark", withExtension: "png"),
              let img = NSImage(contentsOf: url) else { return nil }
        img.isTemplate = true
        return img
    }()

    var body: some View {
        ZStack(alignment: .topLeading) {
            BeeTrailShape()
                .stroke(th.muted, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, dash: [0, 6.5]))
                .frame(width: 150, height: 52)
                .offset(y: 2)
            Group {
                if let bee = Self.bee {
                    Image(nsImage: bee).renderingMode(.template).resizable().interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .foregroundStyle(th.text)
                } else {
                    Canvas { ctx, size in
                        BBPath.draw(&ctx, center: CGPoint(x: size.width / 2, y: size.height / 2 + 4),
                                    height: size.height * 0.75, bee: true, color: th.text)
                    }
                }
            }
            .frame(width: 34, height: 31)
            .offset(x: 140, y: 2)
        }
        .frame(width: 180, height: 56, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("b squared bee")
    }
}

/// The bee's dotted path: in from the left, one loop, out to the right (in a 150 × 52 box).
struct BeeTrailShape: Shape {
    func path(in r: CGRect) -> Path {
        let sx = r.width / 150, sy = r.height / 52
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * sx, y: r.minY + y * sy) }
        var p = Path()
        p.move(to: pt(4, 46))
        p.addCurve(to: pt(60, 36), control1: pt(26, 46), control2: pt(44, 44))
        p.addCurve(to: pt(78, 11), control1: pt(74, 29), control2: pt(80, 20))
        p.addCurve(to: pt(59, 9), control1: pt(76, 3), control2: pt(64, 2))
        p.addCurve(to: pt(72, 32), control1: pt(54, 17), control2: pt(60, 28))
        p.addCurve(to: pt(146, 24), control1: pt(90, 38), control2: pt(118, 36))
        return p
    }
}
