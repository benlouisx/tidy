import AppKit
import ApplicationServices
import SwiftUI
import TidyCore

// When Tidy needs your OK, a red badge would say nothing. Instead Tidy's Dock
// icon lifts a little and a glass tag grows out of it saying exactly what it wants to do, with the
// answer right there. After you answer, the tag shrinks back into the icon and the icon shows a check.
//
// Tidy only asks about things that are safe and undoable (sorting into folders; never trashing), at
// most once a day, and never while auto-sort is on or a cleanup window is open.

@MainActor @Observable
final class DockTagModel {
    enum Phase { case asking, working, done }
    var phase: Phase = .asking
    var title = "Needs your OK"
    var detail = ""
    var emphasis = ""
    var primary = "OK"
    var doneText = "Done"
    var shown = false
}

@MainActor
final class DockAgent {
    static let shared = DockAgent()

    private let model = DockTagModel()
    private var panel: FloatingPanel?
    private let tile = DockTileView()
    private var onPrimary: (() async -> String?)?
    private var onReview: (() -> Void)?
    private var lastSortable = 0
    private var timer: Timer?
    private let size = NSSize(width: 400, height: 210)

    func start() {
        tile.frame = NSRect(x: 0, y: 0, width: 128, height: 128)
        NSApp.dockTile.contentView = tile
        NSApp.dockTile.display()
        // look again every half hour; the summary itself is cached for five minutes
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { _ in
            Task { @MainActor in AppModel.shared.refreshSummary() }
        }
        if Dev.args.contains("--dock-ask") {
            Task { try? await Task.sleep(for: .seconds(1.5)); askToSort(count: 157, force: true) }
        }
    }

    /// Called whenever the Downloads summary refreshes.
    func consider(sortable: Int) {
        lastSortable = sortable
        let d = AppModel.shared.env.defaults
        guard sortable >= 10, !AppModel.shared.sortDownloads, !WindowManager.shared.hasCleanupWindow else { return }
        if let t = d.object(forKey: "dockAskedAt") as? Date, Date().timeIntervalSince(t) < 20 * 3600 { return }
        askToSort(count: sortable, force: false)
    }

    private func askToSort(count: Int, force: Bool) {
        guard panel?.isVisible != true else { return }
        AppModel.shared.env.defaults.set(Date(), forKey: "dockAskedAt")
        ask(detail: "Sort \(count) downloads into folders", emphasis: "Nothing is deleted",
            primary: "Sort \(count)", review: { AppModel.shared.openCleanup(AppModel.shared.env.downloads) }) {
            await DockAgent.sortDownloads()
        }
    }

    func ask(detail: String, emphasis: String, primary: String, review: (() -> Void)?, action: @escaping () async -> String?) {
        // with Tidy in the notch the question comes from there, not from the Dock
        if Notch.shared.ask(text: detail, detail: emphasis, primary: primary, action: action) { return }
        if panel == nil {
            let p = FloatingPanel(size: size)
            let host = NSHostingView(rootView: DockTagView(model: model,
                                                          primary: { [weak self] in self?.answer() },
                                                          later: { [weak self] in self?.close() },
                                                          review: { [weak self] in self?.reviewInstead() }))
            host.sizingOptions = []   // fixed size; never let content resize the panel
            host.frame = NSRect(origin: .zero, size: size)
            p.contentView = host
            panel = p
        }
        model.phase = .asking
        model.detail = detail
        model.emphasis = emphasis
        model.primary = primary
        onPrimary = action
        onReview = review
        place()
        panel?.orderFrontRegardless()
        tile.animate(lift: 1)
        withAnimation(.spring(response: 0.42, dampingFraction: 0.78)) { model.shown = true }
    }

    private func answer() {
        guard model.phase == .asking, let action = onPrimary else { return }
        withAnimation(.snappy) { model.phase = .working }
        Task {
            let text = await action()
            model.doneText = text ?? "Done"
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { model.phase = .done }
            try? await Task.sleep(for: .milliseconds(900))
            close(withCheck: true)
        }
    }

    private func reviewInstead() {
        let r = onReview
        close()
        r?()
    }

    private func close(withCheck: Bool = false) {
        withAnimation(.easeIn(duration: 0.26)) { model.shown = false }
        tile.animate(lift: 0, check: withCheck)
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            if !model.shown { panel?.orderOut(nil) }
        }
    }

    /// Puts the tag's tail on Tidy's Dock icon. The icon's frame comes from the Dock through
    /// Accessibility when Tidy has it; otherwise the tag sits centred above the Dock.
    private func place() {
        guard let p = panel, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let vf = screen.visibleFrame
        var tipX = vf.midX
        var tipY = vf.minY + 4
        if let icon = Self.dockIconFrame(), let primary = NSScreen.screens.first {
            // Accessibility frames are top-left based on the primary screen
            tipX = icon.midX
            tipY = primary.frame.maxY - icon.minY + 2
        }
        p.setFrameOrigin(NSPoint(x: tipX - size.width / 2, y: tipY))
    }

    static func dockIconFrame() -> CGRect? {
        guard AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
        }
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Tidy"
        for list in (attr(app, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            for item in (attr(list, kAXChildrenAttribute) as? [AXUIElement]) ?? [] where (attr(item, kAXTitleAttribute) as? String) == name {
                var pos = CGPoint.zero, sz = CGSize.zero
                if let pv = attr(item, kAXPositionAttribute), CFGetTypeID(pv) == AXValueGetTypeID() { AXValueGetValue(pv as! AXValue, .cgPoint, &pos) }
                if let sv = attr(item, kAXSizeAttribute), CFGetTypeID(sv) == AXValueGetTypeID() { AXValueGetValue(sv as! AXValue, .cgSize, &sz) }
                if sz.width > 0 { return CGRect(origin: pos, size: sz) }
            }
        }
        return nil
    }

    /// The answer to "Sort N downloads": the same moves as a cleanup, with every trash suggestion kept.
    static func sortDownloads() async -> String? {
        let env = AppModel.shared.env
        let root = env.downloads, apps = env.appDirs
        let mover = Mover(root: root, trasher: env.trasher)
        let done: (run: Run, moved: Int)? = await Task.detached(priority: .userInitiated) {
            guard let scan = try? Scanner(appDirs: apps).scan(root) else { return nil }
            var plan = CleanupPlan(scan: scan)
            // only the files the ask counted: trash suggestions stay exactly where they are
            for it in scan.items where it.flag != nil { plan.excluded.insert(it.id) }
            for k in plan.decisions.keys { plan.decisions[k] = .keep }
            let result = Cleanup.apply(plan, mover: mover)
            return (Run(kind: .cleanup, title: "Sorted Downloads \u{00B7} \(result.moved) into \(result.folders.count) folders", root: root.path, ops: result.ops), result.moved)
        }.value
        guard let done, !done.run.ops.isEmpty else { return "Already tidy" }
        let run = done.run
        AppModel.shared.record(run)
        AppModel.shared.refreshSummary(force: true)
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            HUD.shared.show(symbol: "tray.and.arrow.down", text: run.title) { AppModel.shared.undo(run) }
        }
        return "Sorted \(done.moved)"
    }
}

// MARK: - The tag

struct DockTagView: View {
    @Bindable var model: DockTagModel
    let primary: () -> Void
    let later: () -> Void
    let review: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text(model.title).font(.system(size: 17, weight: .bold))
                    Spacer()
                    Button("Review", action: review)
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Brand.accent)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.detail).font(.system(size: 14)).foregroundStyle(.primary.opacity(0.85))
                    Text(model.emphasis).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Button(action: later) { Text("Not now").frame(maxWidth: .infinity) }
                        .buttonStyle(TagButtonStyle(prominent: false))
                        .disabled(model.phase != .asking)
                    Button(action: primary) {
                        ZStack {
                            switch model.phase {
                            case .asking: Text(model.primary)
                            case .working: ProgressView().controlSize(.small).tint(.white)
                            case .done: Label(model.doneText, systemImage: "checkmark").labelStyle(.titleAndIcon)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(TagButtonStyle(prominent: true))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 18 + TagShape.tail)
            .glassBackground(in: TagShape())
            .shadow(color: .black.opacity(0.22), radius: 16, y: 6)
        }
        .padding(.horizontal, 12)
        .frame(width: 400, height: 210, alignment: .bottom)
        // grows out of the icon and shrinks back into it, about the tail's tip
        .scaleEffect(model.shown ? 1 : 0.74, anchor: .bottom)
        .opacity(model.shown ? 1 : 0)
        .offset(y: model.shown ? 0 : 6)
    }
}

/// A rounded tag with a short tail at the bottom centre that points at the Dock icon.
struct TagShape: Shape {
    static let tail: CGFloat = 11

    func path(in r: CGRect) -> Path {
        let body = CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height - Self.tail)
        var p = Path(roundedRect: body, cornerRadius: 26, style: .continuous)
        var t = Path()
        t.move(to: CGPoint(x: r.midX - 13, y: body.maxY - 0.5))
        t.addQuadCurve(to: CGPoint(x: r.midX, y: r.maxY), control: CGPoint(x: r.midX - 4, y: body.maxY + 2))
        t.addQuadCurve(to: CGPoint(x: r.midX + 13, y: body.maxY - 0.5), control: CGPoint(x: r.midX + 4, y: body.maxY + 2))
        t.closeSubpath()
        p.addPath(t)
        return p
    }
}

// MARK: - The Dock tile

/// Tidy's Dock icon, drawn by Tidy so it can lift when asking and show a check when done.
final class DockTileView: NSView {
    private var lift: CGFloat = 0
    private var check: CGFloat = 0
    private var timer: Timer?

    func animate(lift target: CGFloat, check showCheck: Bool = false) {
        timer?.invalidate()
        let start = lift, startCheck = check
        let t0 = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] tm in
            guard let self else { tm.invalidate(); return }
            let t = min(1, Date().timeIntervalSince(t0) / 0.45)
            // soft spring: a little overshoot on the way up, none on the way down
            let e = target > start ? 1 - pow(1 - t, 3) * cos(t * 2.2) : 1 - pow(1 - t, 3)
            self.lift = start + (target - start) * CGFloat(e)
            self.check = showCheck ? CGFloat(min(1, t * 1.6)) : startCheck * CGFloat(1 - t)
            NSApp.dockTile.display()
            if t >= 1 {
                tm.invalidate()
                if showCheck {
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(2.4))
                        self.animate(lift: 0)
                    }
                }
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let b = bounds
        let icon = NSApp.applicationIconImage ?? NSImage()
        let rise = b.height * 0.07 * lift
        icon.draw(in: b.offsetBy(dx: 0, dy: rise), from: .zero, operation: .sourceOver, fraction: 1)
        guard check > 0.01 else { return }
        // a blue check badge, bottom right, drawn in as it appears
        let d = b.width * 0.36
        let badge = NSRect(x: b.maxX - d - b.width * 0.03, y: b.minY + b.height * 0.06 + rise, width: d, height: d)
        NSColor(red: 0.04, green: 0.52, blue: 1.0, alpha: check).setFill()
        NSBezierPath(ovalIn: badge).fill()
        NSColor.white.withAlphaComponent(check).setStroke()
        let path = NSBezierPath()
        path.lineWidth = d * 0.12
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: NSPoint(x: badge.minX + d * 0.28, y: badge.minY + d * 0.52))
        path.line(to: NSPoint(x: badge.minX + d * 0.44, y: badge.minY + d * 0.36))
        path.line(to: NSPoint(x: badge.minX + d * 0.74, y: badge.minY + d * 0.66))
        path.stroke()
    }
}


/// The tag's buttons draw their own fill: the tag lives in a panel that is never the active window,
/// and system button styles turn grey there.
struct TagButtonStyle: ButtonStyle {
    let prominent: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .frame(height: 36)
            .background(Capsule().fill(prominent ? Brand.accent : Color.primary.opacity(0.1)))
            .brightness(configuration.isPressed ? (prominent ? 0.12 : -0.05) : 0)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.18, dampingFraction: 0.7), value: configuration.isPressed)
    }
}
