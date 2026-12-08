import AppKit
import SwiftUI

/// Tidy mark: a lid laid across three upright files (drawn on a 768 grid).
struct TidyMark: View {
    var files: Color = Color(red: 0.93, green: 0.92, blue: 0.90)
    var lid: Color = Color(red: 0.04, green: 0.52, blue: 1.0)

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width / 640, size.height / 544)
            let ox = (size.width - 640 * s) / 2 - 64 * s
            let oy = (size.height - 544 * s) / 2 - 120 * s
            func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ rad: CGFloat) -> Path {
                Path(roundedRect: CGRect(x: ox + x * s, y: oy + y * s, width: w * s, height: h * s), cornerRadius: rad * s, style: .continuous)
            }
            for x in [260.0, 348.0, 436.0] { ctx.fill(r(x, 280, 72, 384, 24), with: .color(files)) }
            ctx.fill(r(64, 120, 640, 144, 48), with: .color(lid))
        }
        .aspectRatio(640.0 / 544.0, contentMode: .fit)
    }
}

enum Brand {
    static let accent = Color(red: 0.04, green: 0.52, blue: 1.0)

    /// Menu bar version, redrawn for 18 pt so the files don't blur into one block.
    static let menuBarImage: NSImage = {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: 1.5, y: 3, width: 15, height: 3.3), xRadius: 1.2, yRadius: 1.2).fill()
            for i in 0..<3 {
                let x = 4.9 + CGFloat(i) * 3.0
                NSBezierPath(roundedRect: NSRect(x: x, y: 7.4, width: 2.2, height: 8.1), xRadius: 0.9, yRadius: 0.9).fill()
            }
            return true
        }
        img.isTemplate = true
        return img
    }()

    static let flagColors: [String: Color] = [
        "installed": Color(red: 1.0, green: 0.62, blue: 0.04),
        "unzipped": Color(red: 1.0, green: 0.84, blue: 0.04),
        "duplicate": Color(red: 0.39, green: 0.82, blue: 1.0),
        "likelyDuplicate": Color(red: 0.55, green: 0.76, blue: 0.92),
        "partial": Color(red: 1.0, green: 0.27, blue: 0.23),
        "oldBig": Color(red: 0.6, green: 0.6, blue: 0.62),
    ]
}

import TidyCore
/// The Objective-C runtime also has a `Category`; this one is Tidy's folder kind.
typealias Category = TidyCore.Category

// MARK: - Folders

extension Category {
    /// Every folder is the blue of the Tidy lid; the pressed-in icon says what's inside.
    var tint: Color { Brand.accent }
}

/// Tidy's own icon set for folder kinds: one line weight, round caps, drawn on a 24-unit grid.
struct KindGlyph: Shape {
    let kind: Category

    func path(in r: CGRect) -> Path {
        let u = min(r.width, r.height) / 24
        let ox = r.midX - 12 * u, oy = r.midY - 12 * u
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * u, y: oy + y * u) }
        var p = Path()
        func line(_ pts: [(CGFloat, CGFloat)], close: Bool = false) {
            p.move(to: pt(pts[0].0, pts[0].1))
            for q in pts.dropFirst() { p.addLine(to: pt(q.0, q.1)) }
            if close { p.closeSubpath() }
        }
        func box(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ rad: CGFloat) {
            p.addRoundedRect(in: CGRect(origin: pt(x0, y0), size: CGSize(width: (x1 - x0) * u, height: (y1 - y0) * u)),
                             cornerSize: CGSize(width: rad * u, height: rad * u), style: .continuous)
        }
        func dot(_ x: CGFloat, _ y: CGFloat, _ rad: CGFloat) {
            p.addEllipse(in: CGRect(x: ox + (x - rad) * u, y: oy + (y - rad) * u, width: 2 * rad * u, height: 2 * rad * u))
        }
        switch kind {
        case .screenshots:      // viewfinder around a little window
            line([(3, 8), (3, 3), (8, 3)]); line([(16, 3), (21, 3), (21, 8)])
            line([(21, 16), (21, 21), (16, 21)]); line([(8, 21), (3, 21), (3, 16)])
            box(8, 8.5, 16, 15.5, 1.6); line([(8, 11), (16, 11)])
        case .screenRecordings: // the viewfinder again, around a record button
            line([(3, 8), (3, 3), (8, 3)]); line([(16, 3), (21, 3), (21, 8)])
            line([(21, 16), (21, 21), (16, 21)]); line([(8, 21), (3, 21), (3, 16)])
            p.addEllipse(in: CGRect(x: ox + 8 * u, y: oy + 8 * u, width: 8 * u, height: 8 * u))
            dot(12, 12, 1.4)
        case .images:           // a frame with hills and a sun
            box(3, 4.5, 21, 19.5, 3)
            line([(3.6, 17), (9, 11.5), (13, 15.4), (15.5, 13), (20.4, 17.4)])
            dot(16, 9, 1.5)
        case .documents:        // page, folded corner, two lines
            line([(6, 3), (14, 3), (19, 8), (19, 21), (6, 21)], close: true)
            line([(14, 3), (14, 8), (19, 8)])
            line([(9.5, 12.5), (15.5, 12.5)]); line([(9.5, 16.5), (13.5, 16.5)])
        case .spreadsheets:     // a sheet with a header row and column
            box(3, 4, 21, 20, 3)
            line([(3, 9.5), (21, 9.5)]); line([(3, 14.75), (21, 14.75)]); line([(9.5, 4), (9.5, 20)])
        case .presentations:    // a screen on a stand, three bars on it
            box(3, 3.5, 21, 15, 2.5)
            line([(12, 15), (12, 18.5)]); line([(8, 21), (12, 18.5), (16, 21)])
            line([(8, 11.5), (8, 10)]); line([(12, 11.5), (12, 7.5)]); line([(16, 11.5), (16, 9)])
        case .video:            // a play button
            box(3, 5, 21, 19, 3.5)
            line([(10, 9), (10, 15), (15.4, 12)], close: true)
        case .audio:            // a waveform
            for (x, hgt) in [(4.5, 5.0), (8.25, 11.0), (12, 16.0), (15.75, 9.0), (19.5, 4.0)] as [(CGFloat, CGFloat)] {
                line([(x, 12 - hgt / 2), (x, 12 + hgt / 2)])
            }
        case .archives:         // a storage box with a handle
            box(3, 4, 21, 8.5, 1.5); box(4.5, 8.5, 19.5, 20, 2)
            line([(10, 12.5), (14, 12.5)])
        case .installers:       // arrow down into a tray
            line([(12, 3), (12, 13.5)]); line([(8, 9.7), (12, 13.7), (16, 9.7)])
            line([(4, 14), (4, 20), (20, 20), (20, 14)])
        case .code:             // </>
            line([(8, 6.5), (2.8, 12), (8, 17.5)]); line([(16, 6.5), (21.2, 12), (16, 17.5)])
            line([(13.6, 5), (10.4, 19)])
        case .fonts:            // Aa
            line([(2.5, 19.5), (7.5, 4.5), (12.5, 19.5)]); line([(4.6, 14), (10.4, 14)])
            p.addEllipse(in: CGRect(x: ox + 13.8 * u, y: oy + 12.2 * u, width: 6.6 * u, height: 7.3 * u))
            line([(20.6, 11.8), (20.6, 19.6)])
        case .other:            // three dots
            dot(5.5, 12, 0.5); dot(12, 12, 0.5); dot(18.5, 12, 0.5)
        }
        return p
    }
}

/// A kind's icon pressed into a surface of `tint`, or drawn flat in `ink` when given.
struct PressedGlyph: View {
    let kind: Category
    let tint: Color
    var size: CGFloat
    var ink: Color? = nil

    var body: some View { PressedShape(shape: AnyShape(KindGlyph(kind: kind)), tint: tint, size: size, ink: ink) }
}

/// Any 24-grid line icon, pressed into a surface: a dark line with a light edge just below it.
struct PressedShape: View {
    let shape: AnyShape
    let tint: Color
    var size: CGFloat
    var ink: Color? = nil

    var body: some View {
        let style = StrokeStyle(lineWidth: max(1.2, size / 24 * 2.1), lineCap: .round, lineJoin: .round)
        ZStack {
            if let ink {
                shape.stroke(ink, style: style)
            } else {
                shape.stroke(Color.white.opacity(0.32), style: style).offset(y: max(0.6, size / 34))
                shape.stroke(tint.blend(with: .black, by: 0.45), style: style)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Tidy's folder, in the shape of a macOS Tahoe folder and a touch more minimal: flat and two-tone, a
/// slightly darker back with a tab, a front panel in `tint`. No highlight edge. A `mark` (Notes folders)
/// or a kind's glyph is drawn flat on the front, one shade darker. Whatever `contents` draws sits
/// between the back and the front, so files can peek out of the top.
struct FolderArt<Contents: View>: View {
    let tint: Color
    var kind: Category? = nil
    var width: CGFloat = 108
    /// A custom icon for the front (Notes folders); `kind` draws the file-kind icon instead.
    var mark: AnyShape? = nil
    @ViewBuilder var contents: () -> Contents

    var body: some View {
        let h = width * 0.76
        let r = width * 0.075
        let tabH = h * 0.11
        let frontTop = h * 0.22
        let back = tint.blend(with: .black, by: 0.16)
        ZStack(alignment: .topLeading) {
            UnevenRoundedRectangle(topLeadingRadius: r * 0.9, topTrailingRadius: r * 0.9, style: .continuous)
                .fill(back)
                .frame(width: width * 0.4, height: tabH + r)
            RoundedRectangle(cornerRadius: r, style: .continuous)
                .fill(back)
                .frame(width: width, height: h - tabH)
                .offset(y: tabH)
            contents()
                .frame(width: width, height: h)
            RoundedRectangle(cornerRadius: r, style: .continuous)
                .fill(tint)
                .overlay {
                    if let m = mark ?? kind.map({ AnyShape(KindGlyph(kind: $0)) }) {
                        PressedShape(shape: m, tint: tint, size: width * 0.27, ink: tint.blend(with: .black, by: 0.3))
                            .offset(y: width * 0.01)
                    }
                }
                .frame(width: width, height: h - frontTop)
                .offset(y: frontTop)
        }
        .frame(width: width, height: h, alignment: .topLeading)
    }
}

extension FolderArt where Contents == EmptyView {
    init(tint: Color, kind: Category? = nil, width: CGFloat = 108, mark: AnyShape? = nil) {
        self.init(tint: tint, kind: kind, width: width, mark: mark) { EmptyView() }
    }
}

// MARK: - Cursor

extension Brand {
    /// Tidy's pointer: the classic arrow in the lid's blue, a crisp white edge and a soft blue glow.
    static let cursorImage: NSImage = {
        NSImage(size: NSSize(width: 32, height: 32), flipped: true) { _ in
            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: 6, y: 4))
            arrow.line(to: NSPoint(x: 6, y: 22))
            arrow.line(to: NSPoint(x: 10.4, y: 17.8))
            arrow.line(to: NSPoint(x: 13.3, y: 24.4))
            arrow.line(to: NSPoint(x: 16.2, y: 23.1))
            arrow.line(to: NSPoint(x: 13.3, y: 16.7))
            arrow.line(to: NSPoint(x: 19.2, y: 16.7))
            arrow.close()
            arrow.lineJoinStyle = .round
            let blue = NSColor(red: 0.04, green: 0.52, blue: 1.0, alpha: 1)
            NSGraphicsContext.saveGraphicsState()
            let glow = NSShadow()
            glow.shadowColor = blue.withAlphaComponent(0.55)
            glow.shadowBlurRadius = 5
            glow.shadowOffset = .zero
            glow.set()
            blue.setFill()
            arrow.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGraphicsContext.saveGraphicsState()
            let drop = NSShadow()
            drop.shadowColor = NSColor.black.withAlphaComponent(0.35)
            drop.shadowBlurRadius = 1.5
            drop.shadowOffset = NSSize(width: 0, height: -1)
            drop.set()
            blue.setFill()
            arrow.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSColor.white.setStroke()
            arrow.lineWidth = 1.6
            arrow.stroke()
            return true
        }
    }()

    @available(macOS 15.0, *)
    static var pointer: PointerStyle { PointerStyle.image(Image(nsImage: cursorImage), hotSpot: UnitPoint(x: 6.0 / 32, y: 4.0 / 32)) }
}
