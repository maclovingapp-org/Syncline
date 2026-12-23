import SwiftUI

/// Syncline's own glyphs, drawn on one 16-point grid with one 1.5-point stroke and round ends.
/// Used instead of SF Symbols in the app's windows. Decorative unless given a label by the control.
enum GlyphName: CaseIterable {
    case plus, minus, play, stop, eye, folder, disk, network, arrowRight, arrowLeft, arrowBoth, shield
    case clock, pulse, plug, gear, archive, filter, check, cross, warning, skip, reverse, chevronDown
    case chevronRight, search, pause, list, restore, finder, strata, edit, trash, bell
}

struct Glyph: View {
    let name: GlyphName
    var size: CGFloat = 16
    var weight: CGFloat = 1.5

    init(_ name: GlyphName, size: CGFloat = 16, weight: CGFloat = 1.5) {
        self.name = name
        self.size = size
        self.weight = weight
    }

    var body: some View {
        GlyphShape(name: name)
            .stroke(style: StrokeStyle(lineWidth: weight * 16 / size * (size / 16), lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct GlyphShape: Shape {
    let name: GlyphName

    func path(in rect: CGRect) -> Path {
        let s = rect.width / 16
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        func line(_ points: (CGFloat, CGFloat)...) {
            guard let first = points.first else { return }
            path.move(to: p(first.0, first.1))
            for point in points.dropFirst() { path.addLine(to: p(point.0, point.1)) }
        }
        func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
            path.addEllipse(in: CGRect(x: rect.minX + (x - r) * s, y: rect.minY + (y - r) * s, width: 2 * r * s, height: 2 * r * s))
        }
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat = 1.5) {
            path.addRoundedRect(in: CGRect(x: rect.minX + x * s, y: rect.minY + y * s, width: w * s, height: h * s),
                                cornerSize: CGSize(width: r * s, height: r * s))
        }
        func arc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ from: Double, _ to: Double, clockwise: Bool = false) {
            path.addArc(center: p(x, y), radius: r * s, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: clockwise)
        }

        switch name {
        case .plus: line((8, 3), (8, 13)); line((3, 8), (13, 8))
        case .minus: line((3, 8), (13, 8))
        case .play: line((5, 3), (12.5, 8), (5, 13), (5, 3))
        case .stop: box(4, 4, 8, 8, 1)
        case .pause: line((6, 3.5), (6, 12.5)); line((10, 3.5), (10, 12.5))
        case .eye:
            path.move(to: p(1.5, 8)); path.addQuadCurve(to: p(14.5, 8), control: p(8, 1.5))
            path.addQuadCurve(to: p(1.5, 8), control: p(8, 14.5)); circle(8, 8, 2)
        case .folder: line((1.5, 4), (6, 4), (7.5, 5.5), (14.5, 5.5), (14.5, 12.5), (1.5, 12.5), (1.5, 4))
        case .disk: box(1.5, 4.5, 13, 7, 1.5); line((4, 9.5), (4.01, 9.5)); line((8, 9.5), (12, 9.5))
        case .network: circle(8, 8, 6); line((2, 8), (14, 8)); path.move(to: p(8, 2)); path.addQuadCurve(to: p(8, 14), control: p(4, 8))
            path.move(to: p(8, 2)); path.addQuadCurve(to: p(8, 14), control: p(12, 8))
        case .arrowRight: line((2.5, 8), (13, 8)); line((9, 4), (13, 8), (9, 12))
        case .arrowLeft: line((13.5, 8), (3, 8)); line((7, 4), (3, 8), (7, 12))
        case .arrowBoth: line((2.5, 5.5), (13, 5.5)); line((10, 2.5), (13, 5.5), (10, 8.5))
            line((13.5, 10.5), (3, 10.5)); line((6, 7.5), (3, 10.5), (6, 13.5))
        case .shield: line((8, 1.5), (13.5, 3.5), (13.5, 8)); path.addQuadCurve(to: p(8, 14.5), control: p(13.5, 12.5))
            path.addQuadCurve(to: p(2.5, 8), control: p(2.5, 12.5)); line((2.5, 8), (2.5, 3.5), (8, 1.5))
        case .clock: circle(8, 8, 6); line((8, 4.5), (8, 8), (10.5, 9.5))
        case .pulse: line((1.5, 8), (4.5, 8), (6, 4), (9, 12), (10.5, 8), (14.5, 8))
        case .plug: line((6, 1.5), (6, 4.5)); line((10, 1.5), (10, 4.5)); box(3.5, 4.5, 9, 4, 1)
            line((5, 8.5), (5, 10)); path.addQuadCurve(to: p(11, 10), control: p(8, 13)); line((11, 10), (11, 8.5)); line((8, 11.5), (8, 14.5))
        case .gear: circle(8, 8, 2.5)
            for i in 0..<8 {
                let a = Double(i) * .pi / 4
                line((8 + 4.2 * CGFloat(cos(a)), 8 + 4.2 * CGFloat(sin(a))), (8 + 6 * CGFloat(cos(a)), 8 + 6 * CGFloat(sin(a))))
            }
            circle(8, 8, 4.2)
        case .archive: box(1.5, 2.5, 13, 3.5, 1); line((2.5, 6), (2.5, 13.5), (13.5, 13.5), (13.5, 6)); line((6, 9), (10, 9))
        case .filter: line((1.5, 4), (14.5, 4)); line((4, 8), (12, 8)); line((6.5, 12), (9.5, 12))
        case .check: line((3, 8.5), (6.5, 12), (13, 4.5))
        case .cross: line((4, 4), (12, 12)); line((12, 4), (4, 12))
        case .warning: line((8, 2), (14.5, 13.5), (1.5, 13.5), (8, 2)); line((8, 6.5), (8, 9.5)); line((8, 11.5), (8, 11.6))
        case .skip: circle(8, 8, 6); line((3.8, 12.2), (12.2, 3.8))
        case .reverse: line((3, 5), (12.5, 5)); line((10, 2.5), (12.5, 5), (10, 7.5)); line((13, 11), (3.5, 11)); line((6, 8.5), (3.5, 11), (6, 13.5))
        case .chevronDown: line((4, 6), (8, 10), (12, 6))
        case .chevronRight: line((6, 4), (10, 8), (6, 12))
        case .search: circle(7, 7, 4.5); line((10.3, 10.3), (14, 14))
        case .list: line((5.5, 4), (14, 4)); line((5.5, 8), (14, 8)); line((5.5, 12), (14, 12))
            line((2, 4), (2.01, 4)); line((2, 8), (2.01, 8)); line((2, 12), (2.01, 12))
        case .restore: arc(8, 8, 5.5, 200, 520 - 180, clockwise: false); line((2.3, 3.5), (2.6, 6.2), (5.3, 5.9)); line((8, 5), (8, 8), (10, 9.5))
        case .finder: box(2, 2, 12, 12, 2); line((8, 2), (7, 8), (8.5, 8), (8, 14)); line((5, 6), (5, 7)); line((11, 6), (11, 7))
        case .strata:
            path.move(to: p(1.5, 4)); path.addQuadCurve(to: p(14.5, 4), control: p(8, 8))
            path.move(to: p(1.5, 8)); path.addQuadCurve(to: p(14.5, 8), control: p(8, 12))
            path.move(to: p(1.5, 12)); path.addQuadCurve(to: p(14.5, 12), control: p(8, 16))
        case .edit: line((3, 13), (3.5, 10), (11, 2.5), (13.5, 5), (6, 12.5), (3, 13)); line((9.5, 4), (12, 6.5))
        case .trash: line((2, 4), (14, 4)); line((6, 4), (6.5, 2), (9.5, 2), (10, 4)); line((3.5, 4), (4.5, 14), (11.5, 14), (12.5, 4))
        case .bell: path.move(to: p(3, 11.5)); path.addLine(to: p(4, 10)); path.addLine(to: p(4, 7))
            path.addQuadCurve(to: p(12, 7), control: p(8, 1)); line((12, 7), (12, 10), (13, 11.5), (3, 11.5)); line((6.5, 13.5), (9.5, 13.5))
        }
        return path
    }
}

extension View {
    /// A glyph with a word beside it, used in buttons.
    func glyphLabel(_ name: GlyphName, _ title: String) -> some View {
        HStack(spacing: Space.s - 2) { Glyph(name, size: 14); Text(title) }
    }
}

/// Text plus a glyph, for buttons: `Button { } label: { GlyphText(.play, "Sync") }`.
struct GlyphText: View {
    let name: GlyphName
    let title: String

    init(_ name: GlyphName, _ title: String) {
        self.name = name
        self.title = title
    }

    var body: some View {
        HStack(spacing: Space.s - 2) {
            Glyph(name, size: 13)
            Text(title)
        }
    }
}

/// The menu bar icon: three sagging strata split by a seam, drawn as a template image.
enum MenuBarIcon {
    static func image(highlight: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 16), flipped: true) { rect in
            NSColor.black.setStroke()
            for (index, y) in [3.5, 7.5, 11.5].enumerated() {
                let path = NSBezierPath()
                path.lineWidth = index == 1 ? 2 : 1.6
                path.lineCapStyle = .round
                path.move(to: NSPoint(x: 1.5, y: y))
                path.curve(to: NSPoint(x: 7.6, y: y + 2.6), controlPoint1: NSPoint(x: 3.5, y: y + 1.8), controlPoint2: NSPoint(x: 6, y: y + 2.6))
                path.move(to: NSPoint(x: 10.4, y: y + 2.6))
                path.curve(to: NSPoint(x: 16.5, y: y), controlPoint1: NSPoint(x: 12, y: y + 2.6), controlPoint2: NSPoint(x: 14.5, y: y + 1.8))
                path.stroke()
            }
            _ = rect
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Syncline"
        return image
    }
}
