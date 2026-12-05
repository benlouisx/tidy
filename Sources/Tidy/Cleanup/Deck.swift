import AppKit
import SwiftUI
import TidyCore

/// Keep or trash, one card at a time. Left arrow trash, right arrow keep, delete undo, space preview.
/// Trashed cards crumple into a paper ball and arc into the Trash pile.
struct DeckView: View {
    @Bindable var session: CleanupSession
    @State private var drag: CGSize = .zero
    @State private var flights: [Flight] = []
    @State private var trashBump = false
    @State private var keepBump = false
    @State private var previewing = false
    @State private var pressed: String?

    struct Flight: Identifiable {
        let id = UUID()
        let item: FileItem
        let decision: Decision
        let start: Date
        let from: CGPoint
        let to: CGPoint
        let fromRotation: Double
    }

    static let cardSize = CGSize(width: 420, height: 500)

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let cardScale = min(1, (h - 170) / Self.cardSize.height, (w - 380) / Self.cardSize.width)
            let center = CGPoint(x: w / 2, y: (h - 90) / 2 + 10)
            let pileX = min(w / 2 - 20 - Self.cardSize.width * cardScale / 2 - 90, w / 2 - 260)
            let trashPoint = CGPoint(x: max(90, pileX), y: center.y)
            let keepPoint = CGPoint(x: min(w - 90, w - max(90, pileX)), y: center.y)

            let inFlight = Set(flights.map(\.item.id))
            let landedTrash = session.reviewedTrash.filter { !inFlight.contains($0.id) }
            let landedKeep = session.reviewedKeep.filter { !inFlight.contains($0.id) }
            let lidOpen = flights.contains { $0.decision == .trash } || drag.width < -50
            let canMouth = CGPoint(x: trashPoint.x, y: trashPoint.y + TrashCan.mouthY - TrashCan.size.height / 2)

            ZStack {
                TrashCan(layer: .back, open: lidOpen, balls: landedTrash.suffix(3).map(\.id), fill: landedTrash.count, bump: trashBump)
                    .position(trashPoint)
                PileCaption(text: landedTrash.isEmpty ? "Empty" : "\(landedTrash.count) \u{00B7} \(Fmt.bytes(landedTrash.reduce(0) { $0 + $1.bytes }))")
                    .position(x: trashPoint.x, y: trashPoint.y + TrashCan.size.height / 2 + 22)
                KeepStack(items: Array(landedKeep.suffix(3)), leaning: drag.width > 50, bump: keepBump)
                    .position(keepPoint)
                PileCaption(text: landedKeep.isEmpty ? "Nothing kept" : "\(landedKeep.count) kept")
                    .position(x: keepPoint.x, y: keepPoint.y + TrashCan.size.height / 2 + 22)

                if session.currentCard == nil && flights.isEmpty {
                    finished.position(center)
                } else {
                    stack(scale: cardScale).position(center)
                }

                TimelineView(.animation) { tl in
                    ZStack {
                        ForEach(flights) { f in
                            FlightView(flight: f, now: tl.date, cardScale: cardScale)
                        }
                    }
                    .frame(width: w, height: h)
                }
                .allowsHitTesting(false)

                // the can's front is drawn over the flying ball, so the ball drops inside it
                TrashCan(layer: .front, open: lidOpen, balls: [], bump: trashBump)
                    .position(trashPoint)
                    .allowsHitTesting(false)

                keycaps.position(x: w / 2, y: h - 46)
                    .opacity(previewing ? 0 : 1)

                if previewing, let card = session.currentCard {
                    PreviewOverlay(item: card) { previewing = false }
                        .frame(width: w, height: h)
                        .position(x: w / 2, y: h / 2)
                }
            }
            .onChange(of: session.lastDecision?.id) { _, id in
                guard let id, let d = session.lastDecision?.decision, let item = session.cards.first(where: { $0.id == id }) else { return }
                let from = CGPoint(x: center.x + drag.width, y: center.y + drag.height)
                flights.append(Flight(item: item, decision: d, start: Date(), from: from, to: d == .trash ? canMouth : keepPoint,
                                      fromRotation: Double(drag.width / 18)))
                drag = .zero
                let fid = flights.last!.id
                Task {
                    try? await Task.sleep(for: .milliseconds(d == .trash ? Int(FlightView.trashDuration * 1000) + 20 : 430))
                    flights.removeAll { $0.id == fid }
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.45)) { if d == .trash { trashBump.toggle() } else { keepBump.toggle() } }
                }
            }
        }
        // Keys are caught at the window, not through SwiftUI focus: arriving from the sidebar or the
        // Review button left focus there, so the arrows did nothing until the card was clicked.
        .background(KeyCatcher { key in
            switch key {
            case .left: press("trash"); session.decide(.trash)
            case .right: press("keep"); session.decide(.keep)
            case .delete: press("undo"); session.undoDecision()
            case .space: press("space"); previewing.toggle()
            case .escape:
                guard previewing else { return false }
                previewing = false
            default: return false
            }
            return true
        })
    }

    private func press(_ key: String) {
        pressed = key
        Task {
            try? await Task.sleep(for: .milliseconds(140))
            if pressed == key { pressed = nil }
        }
    }

    @ViewBuilder private func stack(scale: CGFloat) -> some View {
        let cards = session.cards
        let i = session.deckIndex
        ZStack {
            ForEach(Array((i..<min(i + 3, cards.count)).reversed()), id: \.self) { j in
                let depth = j - i
                DeckCard(item: cards[j], dragX: depth == 0 ? drag.width : 0)
                    .scaleEffect(1 - CGFloat(depth) * 0.045)
                    .offset(x: CGFloat(depth) * 22, y: CGFloat(depth) * -10)
                    .rotationEffect(.degrees(depth == 0 ? Double(drag.width / 18) : Double(depth) * 2.5))
                    .offset(depth == 0 ? drag : .zero)
                    .opacity(depth == 0 ? 1 : 0.9 - Double(depth) * 0.25)
                    .zIndex(Double(-depth))
                    .gesture(dragGesture, including: depth == 0 ? .all : .subviews)
                    .animation(.spring(response: 0.35, dampingFraction: 0.8), value: i)
            }
        }
        .frame(width: Self.cardSize.width, height: Self.cardSize.height)
        .scaleEffect(scale)
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { v in drag = CGSize(width: v.translation.width, height: v.translation.height * 0.25) }
            .onEnded { v in
                let dx = v.translation.width + v.predictedEndTranslation.width * 0.2
                if dx < -140 { session.decide(.trash) } else if dx > 140 { session.decide(.keep) } else {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.62)) { drag = .zero }
                }
            }
    }

    private var finished: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(Brand.accent)
            Text(session.cards.isEmpty ? "Nothing to review" : "All \(session.cards.count) reviewed")
                .font(.system(size: 22, weight: .semibold))
            if let plan = session.plan, !plan.toTrash.isEmpty {
                Text("\(Fmt.trashCount(plan.toTrash.count, duplicates: plan.toTrash.filter { $0.flag?.isDuplicate == true }.count)) go to the Trash (\(Fmt.bytes(plan.trashBytes))) when you press Tidy.")
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                if !session.cards.isEmpty { Button("Start Over") { while session.deckIndex > 0 { session.undoDecision() } }.buttonStyle(.glass) }
                Button("Back to Tidy \(session.title)") { session.pane = .overview }.buttonStyle(.glassProminent)
            }
            .controlSize(.large)
            .padding(.top, 4)
        }
    }

    private var keycaps: some View {
        HStack(spacing: 22) {
            Keycap(symbol: "arrow.left", label: "Trash", lit: pressed == "trash", prominent: false) { press("trash"); session.decide(.trash) }
            Keycap(symbol: "arrow.right", label: "Keep", lit: pressed == "keep", prominent: false) { press("keep"); session.decide(.keep) }
            Divider().frame(height: 24)
            Keycap(symbol: "arrow.uturn.backward", label: "Undo", lit: pressed == "undo", prominent: false) { press("undo"); session.undoDecision() }
            Keycap(text: "space", label: "Preview", lit: pressed == "space", prominent: false) { press("space"); previewing.toggle() }
        }
        .disabled(session.currentCard == nil && session.deckIndex == 0)
    }
}

struct DeckCard: View {
    let item: FileItem
    var dragX: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.28))
                ThumbnailView(item: item, size: 512)
                    .padding(36)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: 300)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                Text(item.name)
                    .font(.system(size: 21, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(meta).font(.system(size: 14)).foregroundStyle(.secondary).lineLimit(1)
                if let f = item.flag {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(Brand.flagColors[f.kind.rawValue]!).frame(width: 9, height: 9).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.kind.label).font(.system(size: 14, weight: .semibold))
                            Text(f.detail).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .padding(.top, 8)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: DeckView.cardSize.width, height: DeckView.cardSize.height)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color.primary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .overlay { verdict }
        .shadow(color: .black.opacity(0.32), radius: 24, y: 12)
    }

    private var meta: String {
        var s = Fmt.bytes(item.bytes)
        if let d = item.arrived { s += " \u{00B7} Downloaded \(Fmt.day(d))" }
        if let w = item.whereFrom { s += " \u{00B7} \(w)" }
        return s
    }

    /// While dragging, the edge takes the colour of where the card is headed (the can or the keep stack
    /// reacts too), instead of a stamp across the file.
    @ViewBuilder private var verdict: some View {
        let t = min(1, abs(dragX) / 140)
        if t > 0.02 {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(dragX < 0 ? Color.red : Color.green, lineWidth: 3)
                .opacity(t * 0.9)
        }
    }
}

/// A trashed card crumples into a paper ball and arcs into the Trash; a kept card slides onto Keep.
struct FlightView: View {
    let flight: DeckView.Flight
    let now: Date
    let cardScale: CGFloat

    var body: some View {
        let t = now.timeIntervalSince(flight.start)
        if flight.decision == .trash { trash(t) } else { keep(t) }
    }

    static let trashDuration = 0.86

    @ViewBuilder private func trash(_ t: Double) -> some View {
        let crumpleEnd = 0.22, arcEnd = 0.7, total = Self.trashDuration
        let seed = abs(flight.item.id.hashValue % 997)
        let endScale = TrashCan.ballSize / 250   // PaperBall's ball is about 250 pt across in its 300 frame
        if t < crumpleEnd {
            // squash and shrink into a ball
            let p = ease(t / crumpleEnd)
            ZStack {
                DeckCard(item: flight.item)
                    .opacity(1 - p)
                PaperBall(seed: seed)
                    .frame(width: 300, height: 300)
                    .opacity(p)
            }
            .scaleEffect(x: cardScale * (1 - 0.68 * p) * (1 - 0.12 * sin(.pi * p)), y: cardScale * (1 - 0.72 * p))
            .rotationEffect(.degrees(flight.fromRotation * (1 - p) - 30 * p))
            .position(flight.from)
        } else if t < arcEnd {
            // jump shot: up and over to just above the open lid
            let p = (t - crumpleEnd) / (arcEnd - crumpleEnd)
            let q = p * p * (3 - 2 * p) * 0.35 + p * 0.65
            let to = CGPoint(x: flight.to.x, y: flight.to.y - 26)
            let peak = CGPoint(x: (flight.from.x + to.x) / 2, y: min(flight.from.y, to.y) - 230 * cardScale)
            let x = (1 - q) * (1 - q) * flight.from.x + 2 * (1 - q) * q * peak.x + q * q * to.x
            let y = (1 - q) * (1 - q) * flight.from.y + 2 * (1 - q) * q * peak.y + q * q * to.y
            let start = cardScale * 0.32
            PaperBall(seed: seed)
                .frame(width: 300, height: 300)
                .scaleEffect(start + (endScale - start) * p)
                .rotationEffect(.degrees(-30 - 540 * p))
                .position(x: x, y: y)
        } else {
            // drop: straight down through the mouth, behind the can's front
            let p = min(1, (t - arcEnd) / (total - arcEnd))
            PaperBall(seed: seed)
                .frame(width: 300, height: 300)
                .scaleEffect(endScale)
                .rotationEffect(.degrees(-570 - 60 * p))
                .position(x: flight.to.x, y: flight.to.y - 26 + 70 * p * p)
        }
    }

    @ViewBuilder private func keep(_ t: Double) -> some View {
        let p = ease(min(1, t / 0.42))
        DeckCard(item: flight.item)
            .scaleEffect(cardScale * (1 - 0.72 * p))
            .rotationEffect(.degrees(flight.fromRotation * (1 - p) + 8 * p))
            .opacity(p > 0.8 ? (1 - p) / 0.2 : 1)
            .position(x: flight.from.x + (flight.to.x - flight.from.x) * p, y: flight.from.y + (flight.to.y - flight.from.y) * p)
    }

    private func ease(_ x: Double) -> Double { 1 - pow(1 - max(0, min(1, x)), 3) }
}

/// Crumpled paper drawn in code: an irregular ball with facets and crease lines.
struct PaperBall: View {
    let seed: Int

    var body: some View {
        Canvas { ctx, size in
            var rng = SeededRandom(seed: UInt64(seed + 11))
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let r = min(size.width, size.height) * 0.42
            var outline: [CGPoint] = []
            let n = 16
            for i in 0..<n {
                let a = Double(i) / Double(n) * 2 * .pi
                let rr = r * (0.86 + 0.16 * rng.next())
                outline.append(CGPoint(x: c.x + rr * cos(a), y: c.y + rr * sin(a)))
            }
            var path = Path()
            path.addLines(outline)
            path.closeSubpath()
            ctx.fill(path, with: .radialGradient(Gradient(colors: [Color(white: 0.99), Color(white: 0.86), Color(white: 0.7)]),
                                                 center: CGPoint(x: c.x - r * 0.3, y: c.y - r * 0.35), startRadius: 0, endRadius: r * 1.5))
            // facets: shade triangles from a few inner points
            let inner = (0..<5).map { _ in CGPoint(x: c.x + (rng.next() - 0.5) * r * 0.9, y: c.y + (rng.next() - 0.5) * r * 0.9) }
            for (i, p) in outline.enumerated() {
                let q = outline[(i + 1) % n]
                let k = inner[i % inner.count]
                var tri = Path()
                tri.move(to: p); tri.addLine(to: q); tri.addLine(to: k); tri.closeSubpath()
                let shade = rng.next()
                ctx.fill(tri, with: .color(shade > 0.5 ? Color.white.opacity(0.18 * shade) : Color.black.opacity(0.09 * (1 - shade))))
            }
            // creases
            for _ in 0..<9 {
                let a = inner[Int(rng.next() * Double(inner.count)) % inner.count]
                let b = outline[Int(rng.next() * Double(n)) % n]
                var l = Path()
                l.move(to: a)
                l.addLine(to: CGPoint(x: (a.x + b.x) / 2 + (rng.next() - 0.5) * 18, y: (a.y + b.y) / 2 + (rng.next() - 0.5) * 18))
                l.addLine(to: b)
                ctx.stroke(l, with: .color(Color.black.opacity(0.16)), lineWidth: 1.6)
            }
            ctx.stroke(path, with: .color(Color.black.opacity(0.2)), lineWidth: 1.5)
        }
        .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
    }
}

struct SeededRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double((state >> 33) % 1_000_000) / 1_000_000
    }
}

/// The Trash, drawn as a can. Two layers so a paper ball can drop between them: `.back` is the lid,
/// the dark inside and the balls already in it; `.front` is the body, drawn over anything flying.
struct TrashCan: View {
    enum Layer { case back, front }
    let layer: Layer
    let open: Bool
    let balls: [String]
    var fill: Int = 0
    let bump: Bool

    static let size = CGSize(width: 116, height: 136)
    /// Top of the body (the rim), from the top of the frame.
    static let mouthY: CGFloat = 38
    static let ballSize: CGFloat = 40

    private let body1 = Color(white: 0.40), rib = Color(white: 0.33), rim = Color(white: 0.50), lidColor = Color(white: 0.52)

    var body: some View {
        let s = Self.size, m = Self.mouthY
        ZStack(alignment: .topLeading) {
            switch layer {
            case .back:
                // inside of the can, seen over the rim
                Capsule().fill(Color(white: 0.10))
                    .frame(width: s.width - 10, height: 16)
                    .offset(x: 5, y: m - 6)
                ForEach(Array(balls.enumerated()), id: \.element) { i, id in
                    PaperBall(seed: abs(id.hashValue % 997))
                        .frame(width: 300, height: 300)
                        .scaleEffect(Self.ballSize / 250)
                        .rotationEffect(.degrees(Double(i) * 70))
                        .frame(width: Self.ballSize, height: Self.ballSize)
                        .offset(x: s.width / 2 - Self.ballSize / 2 + [-24, 22, 0][i % 3], y: m - Self.ballSize / 2 + [2, 4, -4][i % 3])
                }
                lid
                    .rotationEffect(.degrees(open ? -34 : -min(Double(fill), 8) * 1.4), anchor: UnitPoint(x: 0.04, y: 1))
                    .offset(y: m - 20)
                    .animation(.spring(response: 0.28, dampingFraction: open ? 0.62 : 0.5), value: open)
            case .front:
                canBody
                    .offset(y: m - 2)
            }
        }
        .frame(width: s.width, height: s.height, alignment: .topLeading)
        .phaseAnimator([false, true], trigger: bump) { v, squash in
            v.scaleEffect(x: squash ? 1.04 : 1, y: squash ? 0.95 : 1, anchor: .bottom)
        } animation: { _ in .spring(response: 0.16, dampingFraction: 0.5) }
    }

    private var lid: some View {
        let w = Self.size.width
        return ZStack(alignment: .top) {
            Capsule().fill(lidColor).frame(width: 34, height: 12).offset(y: -7)
            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(lidColor).frame(width: w, height: 16)
            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white.opacity(0.14)).frame(width: w - 8, height: 2).offset(y: 2)
        }
        .frame(width: w, height: 20, alignment: .bottom)
    }

    private var canBody: some View {
        let w = Self.size.width, h = Self.size.height - Self.mouthY + 2
        return ZStack(alignment: .top) {
            TaperedBody().fill(body1).frame(width: w - 6, height: h)
            // ribs
            HStack(spacing: 18) {
                ForEach(0..<4, id: \.self) { _ in Capsule().fill(rib).frame(width: 6, height: h - 34) }
            }
            .offset(y: 20)
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(rim).frame(width: w - 2, height: 9)
        }
        .frame(width: w)
    }
}

/// Wider at the top, rounded at the bottom.
struct TaperedBody: Shape {
    func path(in r: CGRect) -> Path {
        let inset = r.width * 0.09, rad: CGFloat = 12
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - inset, y: r.maxY - rad))
        p.addQuadCurve(to: CGPoint(x: r.maxX - inset - rad, y: r.maxY), control: CGPoint(x: r.maxX - inset, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + inset + rad, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX + inset, y: r.maxY - rad), control: CGPoint(x: r.minX + inset, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// Kept files land face up on a small stack, the newest on top.
struct KeepStack: View {
    let items: [FileItem]
    let leaning: Bool
    let bump: Bool

    var body: some View {
        ZStack {
            if items.isEmpty {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.16), style: StrokeStyle(lineWidth: 1.5, dash: [5, 5]))
                    .frame(width: 92, height: 112)
            }
            ForEach(Array(items.enumerated()), id: \.element.id) { i, it in
                let depth = items.count - 1 - i
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor))
                    .overlay(ThumbnailView(item: it, size: 160).padding(12))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
                    .frame(width: 92, height: 112)
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
                    .rotationEffect(.degrees([0, -7, 6][depth % 3]))
                    .offset(x: CGFloat(depth) * -3, y: CGFloat(depth) * 3)
            }
            Image(systemName: "checkmark")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color.green))
                .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 3))
                .offset(x: 42, y: 52)
        }
        .frame(width: TrashCan.size.width, height: TrashCan.size.height)
        .scaleEffect(leaning ? 1.06 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: leaning)
        .phaseAnimator([false, true], trigger: bump) { v, up in v.scaleEffect(up ? 1.07 : 1) } animation: { _ in .spring(response: 0.18, dampingFraction: 0.5) }
    }
}

struct PileCaption: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 13).monospacedDigit()).foregroundStyle(.secondary)
    }
}

struct Keycap: View {
    var symbol: String? = nil
    var text: String? = nil
    let label: String
    let lit: Bool
    let prominent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Group {
                    if let symbol { Image(systemName: symbol).font(.system(size: 14, weight: .bold)) }
                    if let text { Text(text).font(.system(size: 12, weight: .semibold)) }
                }
                .foregroundStyle(prominent ? .white : .primary)
                .frame(minWidth: 34, minHeight: 30)
                .padding(.horizontal, text == nil ? 0 : 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(prominent ? Brand.accent : Color.primary.opacity(lit ? 0.22 : 0.09)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
                .scaleEffect(lit ? 0.92 : 1)
                .brightness(lit && prominent ? 0.15 : 0)
                Text(label).font(.system(size: 15)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.15, dampingFraction: 0.6), value: lit)
    }
}

struct PreviewOverlay: View {
    let item: FileItem
    let close: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.72).onTapGesture(perform: close)
            VStack(spacing: 14) {
                ThumbnailView(item: item, size: 1200)
                    .frame(maxWidth: 820, maxHeight: 520)
                    .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
                Text(item.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                Text("\(Fmt.bytes(item.bytes)) \u{00B7} press space to close").font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
            }
            .padding(40)
        }
        .transition(.opacity)
    }
}

/// Delivers the deck's keys (← → delete space escape) while its window is key, wherever focus sits
/// in that window. Leaves keys alone when a text field is editing, a sheet is up, or ⌘/⌃/⌥ is held.
struct KeyCatcher: NSViewRepresentable {
    enum Key { case left, right, up, down, delete, space, escape, enter }
    /// Return true when the key was used.
    let handler: (Key) -> Bool
    /// Scroll over this view's area, in points (positive = forward). Optional.
    var onScroll: ((CGFloat) -> Void)? = nil

    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.handler = handler
        v.onScroll = onScroll
        return v
    }

    func updateNSView(_ v: CatcherView, context: Context) { v.handler = handler; v.onScroll = onScroll }

    static func dismantleNSView(_ v: CatcherView, coordinator: ()) { v.stop() }

    final class CatcherView: NSView {
        var handler: ((Key) -> Bool)?
        var onScroll: ((CGFloat) -> Void)?
        private var monitor: Any?
        private var scrollMonitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, let w = self.window, e.window === w, w.isKeyWindow, w.attachedSheet == nil,
                      !(w.firstResponder is NSText),
                      e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return e }
                let key: Key
                switch e.keyCode {
                case 123: key = .left
                case 124: key = .right
                case 126: key = .up
                case 125: key = .down
                case 36, 76: key = .enter
                case 51, 117: key = .delete
                case 49: key = .space
                case 53: key = .escape
                default: return e
                }
                if e.isARepeat && ![.left, .right, .up, .down].contains(key) { return nil }
                return (self.handler?(key) ?? false) ? nil : e
            }
            guard onScroll != nil else { return }
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                guard let self, let w = self.window, e.window === w, let onScroll = self.onScroll else { return e }
                let p = self.convert(e.locationInWindow, from: nil)
                guard self.bounds.contains(p) else { return e }
                let dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
                var d = abs(dx) > abs(dy) ? -dx : -dy
                if !e.hasPreciseScrollingDeltas { d *= 12 }
                onScroll(d)
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
            monitor = nil
            scrollMonitor = nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
