import SwiftUI

/// What Tidy's mark is doing in the notch.
enum GuyMood: Equatable {
    /// resting: still, with the pop every few seconds
    case idle
    /// a file is being dragged nearby: the files tap, the lid bobs
    case ready
    /// the file is right over it: lid up, to take it
    case open
    /// putting a file away: the lid works up and down
    case eat
    /// done: one pop
    case happy
    /// nothing to do: still
    case sleep
    /// working out a name: the files ripple
    case think
    /// something it couldn't do: the lid shakes
    case unsure
}

/// Tidy's mark, alive: the blue lid over three files, exactly the logo, no face. Its one signature
/// move is the pop (the lid flips up on its left end and settles while the files hop one after the
/// other), the same move the mark makes on tidy.here's maker's site. Drawn on the mark's own
/// 640 x 544 grid; the lid swings up into the room above, which the layout doesn't count.
struct TidyGuy: View {
    var mood: GuyMood
    var width: CGFloat = 34
    /// A fixed moment, for stills; nil runs it live.
    var at: Double? = nil
    @State private var since = Date()

    /// room above the mark for the lid's swing, in grid units
    static let headroom: CGFloat = 280
    static let files = Color(red: 0.93, green: 0.92, blue: 0.90)
    static let popLength = 0.8

    var body: some View {
        let s = width / 640
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: at != nil)) { tl in
            let t = at ?? tl.date.timeIntervalSince(since)
            Canvas { ctx, size in Self.draw(&ctx, size: size, pose: Pose(mood, t)) }
        }
        .frame(width: width, height: ((544 + Self.headroom) * s).rounded())
        // the layout sees only the mark; the swing overflows upward
        .frame(width: width, height: (544 * s).rounded(), alignment: .bottom)
        .onChange(of: mood) { _, _ in since = Date() }
        .accessibilityHidden(true)
    }

    struct Pose {
        var lidLift: CGFloat = 0
        /// radians, about the lid's bottom left corner
        var lidTilt: CGFloat = 0
        /// each file: how far it's off the ground, and its height (1 = full), squashed from the ground
        var hop: [CGFloat] = [0, 0, 0]
        var squash: [CGFloat] = [1, 1, 1]

        /// A value along keyframes (time 0...1, value), eased between each pair.
        static func key(_ u: CGFloat, _ frames: [(CGFloat, CGFloat)]) -> CGFloat {
            guard let first = frames.first, u > first.0 else { return frames.first?.1 ?? 0 }
            for (a, b) in zip(frames, frames.dropFirst()) where u <= b.0 {
                let k = (u - a.0) / max(0.0001, b.0 - a.0)
                let e = k * k * (3 - 2 * k)
                return a.1 + (b.1 - a.1) * e
            }
            return frames.last?.1 ?? 0
        }

        /// The pop, `t` seconds in (0.8 s long): the lid flips up and settles, the files hop in turn.
        mutating func pop(_ t: CGFloat) {
            let u = t / CGFloat(TidyGuy.popLength)
            guard u >= 0, u < 1.15 else { return }
            lidLift = Self.key(u, [(0, 0), (0.30, 92), (0.58, -10), (0.72, 0)])
            lidTilt = Self.key(u, [(0, 0), (0.30, -0.28), (0.58, 0.018), (0.72, 0)])
            for i in 0..<3 {
                let v = (t - CGFloat(i) * 0.03) / CGFloat(TidyGuy.popLength)
                hop[i] = Self.key(v, [(0, 0), (0.24, 46), (0.50, 0)])
                squash[i] = Self.key(v, [(0.50, 1), (0.60, 0.9), (0.76, 1.03), (1, 1)])
            }
        }

        init(_ mood: GuyMood, _ t: Double) {
            let t = CGFloat(t)
            func tap(_ speed: CGFloat, _ gap: CGFloat, _ height: CGFloat) -> [CGFloat] {
                (0..<3).map { max(0, sin(t * speed - CGFloat($0) * gap)) * height }
            }
            switch mood {
            case .idle:
                // the pop as it appears, then every six seconds
                pop(t.truncatingRemainder(dividingBy: 6))
            case .ready:
                lidLift = 22 + sin(t * 5) * 10
                hop = tap(7, 2.1, 30)
            case .open:
                let k = min(1, t / 0.18), e = 1 - (1 - k) * (1 - k)
                lidLift = 70 * e
                lidTilt = -0.28 * e
            case .eat:
                lidLift = 50 + 46 * sin(t * 11)
                lidTilt = -0.12
                hop = tap(9, 1.6, 16)
            case .happy:
                pop(t)
            case .sleep:
                break
            case .think:
                hop = tap(6, 0.9, 34)
            case .unsure:
                lidTilt = sin(t * 14) * 0.05 * max(0, 1 - t / 0.9)
            }
        }
    }

    static func draw(_ ctx: inout GraphicsContext, size: CGSize, pose: Pose) {
        let s = size.width / 640
        let top = headroom
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> Path {
            Path(roundedRect: CGRect(x: x * s, y: y * s, width: w * s, height: h * s), cornerRadius: r * s, style: .continuous)
        }
        for i in 0..<3 {
            let h = 384 * pose.squash[i]
            ctx.fill(box(196 + CGFloat(i) * 88, top + 544 - h - pose.hop[i], 72, h, 24), with: .color(files))
        }
        var lid = ctx
        let hinge = CGPoint(x: 0, y: (top + 144 - pose.lidLift) * s)
        lid.translateBy(x: hinge.x, y: hinge.y)
        lid.rotate(by: .radians(Double(pose.lidTilt)))
        lid.translateBy(x: -hinge.x, y: -hinge.y)
        lid.fill(box(0, top - pose.lidLift, 640, 144, 48), with: .color(Brand.accent))
    }
}
