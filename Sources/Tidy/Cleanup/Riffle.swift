import AppKit
import SwiftUI
import TidyCore

/// Riffle: Tidy's own way to look through files. They stand on end in a drawer like index cards,
/// each with a coloured tab for where it's going. Flipping tips the front file forward over the lip
/// and the next one rises up, big enough to read. ← → (or scroll) to riffle, space to look closer,
/// return to leave a file where it is.
struct RiffleView: View {
    @Bindable var session: CleanupSession
    let entries: [(category: Category, item: FileItem)]
    @State private var index = 0
    @State private var scrollCarry: CGFloat = 0
    @State private var previewing = false
    /// Files trashed from here, newest last, with the decision they had before (for Put Back).
    @State private var binned: [(item: FileItem, previous: Decision?)] = []
    @State private var binBump = false
    /// The file about to be trashed: only its card leaves toward the can, others just fade.
    @State private var binning: String?

    private var current: (category: Category, item: FileItem)? { entries.indices.contains(index) ? entries[index] : nil }

    var body: some View {
        HStack(spacing: 0) {
            GeometryReader { geo in drawer(geo.size) }
                .background(KeyCatcher(handler: key, onScroll: scroll))
            if let current { details(current).frame(width: 270) }
        }
        .overlay {
            if previewing, let current {
                PreviewOverlay(item: current.item) { previewing = false }
            }
        }
        .onChange(of: entries.map(\.item.id)) { _, ids in index = min(index, max(0, ids.count - 1)) }
    }

    // MARK: drawer

    private func drawer(_ size: CGSize) -> some View {
        // landscape, like a real index card, so screenshots fill it
        let cardW = min(480, size.width * 0.8, (size.height - 320) / 0.68)
        let cardH = cardW * 0.68
        let lipY = size.height - 92          // top edge of the drawer front
        let standY = lipY + 26               // where an upright card's bottom rests
        let lo = max(0, index - 2), hi = min(entries.count - 1, index + 4)

        return ZStack {
            if entries.isEmpty {
                Text("Nothing here").foregroundStyle(.secondary).position(x: size.width / 2, y: size.height / 2)
            } else {
                ForEach(Array(stride(from: hi, through: lo, by: -1)).map { (i: $0, e: entries[$0]) }, id: \.e.item.id) { pair in
                    let i = pair.i, k = i - index, e = pair.e
                    RiffleCard(item: e.item, category: e.category, tab: i % 2, width: cardW, height: cardH,
                               raised: k == 0, included: session.isIncluded(e.item), tags: session.tags.tags(e.item), depth: max(0, k))
                        .modifier(CardPose(k: k, cardH: cardH, standY: standY))
                        .position(x: size.width / 2, y: standY - cardH / 2)
                        .zIndex(k < 0 ? 40 + Double(k) : Double(-k))
                        .onTapGesture { if k != 0 { withAnimation(Self.flip) { index = i } } else { previewing = true } }
                        // drag a tag from the sidebar onto a card to tag that file
                        .dropDestination(for: String.self) { names, _ in
                            for n in names { session.tags.add(named: n, to: e.item) }
                            return !names.isEmpty
                        }
                        // a trashed card shrinks and drops into the can beside the drawer
                        .transition(e.item.id == binning
                            ? .asymmetric(insertion: .opacity, removal: .modifier(
                                active: Binned(dx: canX(size, cardW) - size.width / 2, dy: (lipY + 36) - (standY - cardH / 2 - 44)),
                                identity: Binned(dx: 0, dy: 0)))
                            : .opacity)
                }
            }

            // the can for files trashed from here
            TrashCan(layer: .back, open: binning != nil, balls: [], fill: binned.count, bump: binBump)
                .scaleEffect(0.42)
                .position(x: canX(size, cardW), y: lipY + 44)
                .zIndex(55)
                .allowsHitTesting(false)
            TrashCan(layer: .front, open: binning != nil, balls: [], bump: binBump)
                .scaleEffect(0.42)
                .position(x: canX(size, cardW), y: lipY + 44)
                .zIndex(60)
                .allowsHitTesting(false)
            if !binned.isEmpty {
                Text("\(binned.count)").font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(.secondary)
                    .position(x: canX(size, cardW) + 34, y: lipY + 58)
                    .zIndex(60)
            }

            // drawer front, with a label holder and a pull
            DrawerFront(label: current.map { $0.category.folderName } ?? "",
                        tint: current?.category.tint ?? .gray,
                        count: entries.isEmpty ? "" : "\(index + 1) of \(entries.count)",
                        width: cardW + 80)
                .position(x: size.width / 2, y: lipY + 46)
                .zIndex(50)
                .allowsHitTesting(false)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    static let flip = Animation.spring(response: 0.34, dampingFraction: 0.78)

    /// The can sits on the left end of the drawer front.
    private func canX(_ size: CGSize, _ cardW: CGFloat) -> CGFloat { size.width / 2 - (cardW + 80) / 2 + 44 }

    // MARK: details

    private func details(_ e: (category: Category, item: FileItem)) -> some View {
        let it = e.item
        return VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 8) {
                Text(it.name)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(3)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Menu {
                    Button("Quick Look") { previewing = true }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([it.url]) }
                } label: { Image(systemName: "ellipsis.circle").font(.system(size: 15)) }
                    .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
                    .help("More")
            }
            Text([Fmt.bytes(it.bytes), it.arrived.map { "arrived \(Fmt.day($0))" }].compactMap { $0 }.joined(separator: " \u{00B7} "))
                .font(.system(size: 12)).foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                Text("Where it goes").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Picker("Where it goes", selection: Binding(get: { session.isIncluded(it) }, set: { session.setIncluded(it, $0) })) {
                    Text(e.category.folderName).tag(true)
                    Text("Leave here").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            tagRow(it)

            VStack(alignment: .leading, spacing: 6) {
                Button(role: .destructive) { trashCurrent() } label: { Label("Move to Trash", systemImage: "trash") }
                    .controlSize(.small)
                if let last = binned.last {
                    Button { putBack() } label: {
                        Text("Put back \u{201C}\(last.item.name)\u{201D}").lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                } else {
                    Text("Goes when you press Tidy").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            HStack(spacing: 14) {
                HStack(spacing: 5) { RiffleKey(text: "\u{2190} \u{2192}"); Text("flip").foregroundStyle(.secondary) }
                HStack(spacing: 5) { RiffleKey(text: "space"); Text("preview").foregroundStyle(.secondary) }
                HStack(spacing: 5) { RiffleKey(text: "\u{232B}"); Text("trash").foregroundStyle(.secondary) }
            }
            .font(.system(size: 11))
            .lineLimit(1)
            .fixedSize()
        }
        .padding(.vertical, 26)
        .padding(.trailing, 24)
        .padding(.leading, 6)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func tagRow(_ it: FileItem) -> some View {
        let on = session.tags.tags(it)
        let others = session.tags.known.filter { t in !on.contains { $0.name == t.name } }
        return FlowRow(spacing: 6) {
            ForEach(on) { t in TagChip(tag: t) { session.tags.remove(t, from: it) } }
            Menu {
                ForEach(others) { t in
                    Button { session.tags.add(t, to: it) } label: { Label(t.name, systemImage: "circle.fill") }
                }
                if !others.isEmpty { Divider() }
                Button("New Tag\u{2026}") { session.tags.createFor = it; session.tags.creating = true }
            } label: {
                Label(on.isEmpty ? "Add Tag" : "Tag", systemImage: "plus").font(.system(size: 12))
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .fixedSize()
        }
    }

    private func fact(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(k).foregroundStyle(.tertiary).frame(width: 54, alignment: .leading)
            Text(v).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: 12))
    }

    // MARK: input

    private func key(_ k: KeyCatcher.Key) -> Bool {
        switch k {
        case .right, .down: step(1)
        case .left, .up: step(-1)
        case .space: previewing.toggle()
        case .escape:
            guard previewing else { return false }
            previewing = false
        case .enter:
            guard let c = current else { return false }
            session.setIncluded(c.item, !session.isIncluded(c.item))
        case .delete:
            guard current != nil else { return false }
            trashCurrent()
        default: return false
        }
        return true
    }

    private func scroll(_ d: CGFloat) {
        scrollCarry += d
        let stepSize: CGFloat = 38
        while abs(scrollCarry) >= stepSize {
            step(scrollCarry > 0 ? 1 : -1)
            scrollCarry -= scrollCarry > 0 ? stepSize : -stepSize
        }
    }

    private func trashCurrent() {
        guard let c = current else { return }
        binned.append((c.item, session.plan?.decision(c.item)))
        binning = c.item.id   // render once with the can transition attached, then remove the card
        Task { @MainActor in
            withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) { session.setDecision(c.item, .trash) }
            try? await Task.sleep(for: .milliseconds(380))
            binBump.toggle()
            if binning == c.item.id { binning = nil }
        }
    }

    private func putBack() {
        guard let last = binned.popLast() else { return }
        withAnimation(Self.flip) { session.setDecision(last.item, last.previous) }
        Task { @MainActor in
            if let i = entries.firstIndex(where: { $0.item.id == last.item.id }) { withAnimation(Self.flip) { index = i } }
        }
    }

    private func step(_ d: Int) {
        let n = max(0, min(entries.count - 1, index + d))
        guard n != index else { return }
        withAnimation(Self.flip) { index = n }
    }
}

/// Where a card sits relative to the one being read (k = 0). Cards behind stand on end, each a step
/// higher and a little smaller, so their tabs make a staircase. Cards already flipped tip forward over
/// the drawer's lip and lie almost flat.
struct CardPose: ViewModifier {
    let k: Int
    let cardH: CGFloat
    let standY: CGFloat

    func body(content: Content) -> some View {
        let behind = CGFloat(max(0, k)), flipped = CGFloat(max(0, -k))
        content
            .scaleEffect(1 - behind * 0.04, anchor: .bottom)
            .rotation3DEffect(.degrees(k > 0 ? -4 : k < 0 ? 80 + Double(flipped) * 3 : 0),
                              axis: (x: 1, y: 0, z: 0), anchor: .bottom, perspective: 0.45)
            // the card being read rises out of the drawer; flipped ones lean on the front wall, inside it
            .offset(y: k > 0 ? -44 - behind * 24 : k < 0 ? 6 + flipped * 6 : -44)
            .opacity(k >= 4 ? 0.45 : k < -1 ? 0.7 : 1)
            .shadow(color: .black.opacity(k == 0 ? 0.32 : 0.1), radius: k == 0 ? 18 : 2, y: k == 0 ? 10 : 1)
    }
}

/// One file standing in the drawer: the preview on a sheet, with an index tab in its folder's colour.
struct RiffleCard: View {
    let item: FileItem
    let category: Category
    let tab: Int
    let width: CGFloat
    let height: CGFloat
    let raised: Bool
    let included: Bool
    var tags: [FinderTag] = []
    var depth: Int = 0

    static let paperColor = Color(red: 0.95, green: 0.94, blue: 0.92)

    var body: some View {
        let tabW = width * 0.2
        // cards further back sit in the drawer's shadow, a shade darker each
        let paper = Self.paperColor.blend(with: .black, by: min(0.3, Double(depth) * 0.07))
        ZStack(alignment: .topLeading) {
            // paper index tab, staggered like real dividers; the front card's tab is Tidy blue
            UnevenRoundedRectangle(topLeadingRadius: 7, topTrailingRadius: 7, style: .continuous)
                .fill(raised ? Brand.accent : paper)
                .frame(width: tabW, height: 22)
                .overlay(alignment: .top) {
                    PressedGlyph(kind: category, tint: category.tint, size: 13,
                                 ink: raised ? .white : Color.black.opacity(included ? 0.38 : 0.2))
                        .padding(.top, 4)
                }
                .offset(x: 16 + CGFloat(tab) * (tabW + 8), y: -16)
            // Finder tags as index tabs along the right of the top edge
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(tags.prefix(3)) { t in
                    TagTab(tag: t, height: 22)
                        .opacity(depth > 0 ? 0.85 : 1)
                        .transition(.asymmetric(insertion: .offset(y: 12).combined(with: .opacity), removal: .opacity))
                }
            }
            .frame(width: width - 16, alignment: .trailing)
            .offset(y: -16)
            // the sheet is the warm white of the files in the Tidy mark
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(paper)
                .overlay(
                    ThumbnailView(item: item, size: raised ? 720 : 280)
                        .shadow(color: .black.opacity(raised ? 0.12 : 0), radius: 3, y: 1)
                        .padding(raised ? 16 : 20)
                        .opacity(included ? 1 : 0.45)
                )
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.black.opacity(0.07)))
                .frame(width: width, height: height)
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }
}

/// The drawer's front panel: a label holder showing which folder you're in, and a pull.
struct DrawerFront: View {
    let label: String
    let tint: Color
    let count: String
    let width: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(nsColor: .windowBackgroundColor))
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.primary.opacity(0.05))
            // a single hairline of light along the lip
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09))
            VStack(spacing: 8) {
                // label holder
                HStack(spacing: 6) {
                    Text(label).font(.system(size: 12, weight: .semibold))
                    Text(count).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .animation(.snappy, value: count)
                }
                .padding(.horizontal, 12)
                .frame(height: 24)
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.14)))
                // pull
                Capsule().fill(Color.primary.opacity(0.12)).frame(width: 46, height: 5)
            }
            .offset(y: -6)
        }
        .frame(width: width, height: 92)
        .shadow(color: .black.opacity(0.18), radius: 8, y: -1)
    }
}

struct RiffleKey: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.09)))
    }
}


/// Shrinks a card toward the can as it leaves the drawer.
struct Binned: ViewModifier {
    let dx: CGFloat
    let dy: CGFloat
    func body(content: Content) -> some View {
        let on = dx != 0 || dy != 0
        content
            .scaleEffect(on ? 0.08 : 1)
            .rotationEffect(.degrees(on ? -40 : 0))
            .offset(x: dx, y: dy)
            .opacity(on ? 0 : 1)
    }
}


/// Lays children out left to right, wrapping onto new lines.
struct FlowRow: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxW { y += rowH + spacing; x = 0; rowH = 0 }
            x += s.width + spacing; rowH = max(rowH, s.height); widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, maxW), height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { y += rowH + spacing; x = bounds.minX; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
    }
}
