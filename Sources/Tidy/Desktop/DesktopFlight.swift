import AppKit
import QuartzCore
import QuickLookThumbnailing
import TidyCore

/// Tidy Desktop, played on the Desktop itself.
///
/// When you press Tidy for the Desktop and the Desktop is in view, a clear layer just above Finder's
/// icons draws a copy of every file exactly where Finder shows it. Other apps are never hidden (hiding
/// them all looks like the Mac froze and quit everything); when their windows cover the Desktop,
/// Tidy sorts without the show.
/// The files really move underneath, the folders line up top right, and the copies fly into their
/// folders in waves, Tidy's order: screenshots first. Each folder gives a small gulp and a Tidy-blue
/// count ticks up beside it. Then everything comes back and Tidy shows what it did, with Undo.
///
/// Only for the real Desktop (positions mean nothing in a demo folder), never with Reduce Motion,
/// and if Finder won't say where the icons are, Tidy simply sorts and lines up without the show.
@MainActor
enum DesktopFlight {
    static var wanted: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Sorts the Desktop with the show. Returns what apply did, and where the icons were before
    /// (so Undo can put them back).
    static func run(plan: CleanupPlan, desktop: URL,
                    apply: @escaping @Sendable () -> CleanupResult) async -> (CleanupResult, [DesktopLayout.Icon]) {
        let read = await Task.detached { DesktopLayout.icons() }.value
        guard case .success(let before) = read, let screen = NSScreen.screens.first else {
            let r = await Task.detached { apply() }.value
            _ = await Task.detached { DesktopLayout.lineUp(desktop: desktop) }.value
            return (r, [])
        }
        let at = Dictionary(before.map { ($0.name, $0.point) }, uniquingKeysWith: { a, _ in a })
        let size = finderIconSize()
        // only files on the Desktop itself have an icon to fly from (duplicates inside folders just go)
        let deskTop = desktop.standardizedFileURL.path
        let items = (plan.toTrash + plan.toMove).filter {
            $0.url.deletingLastPathComponent().standardizedFileURL.path == deskTop && at[$0.name] != nil
        }
        // other apps' windows over the Desktop: no show (never hide anyone's apps), just the work
        if coveredFraction(items.compactMap { at[$0.name] }) > 0.2 {
            let r = await Task.detached { apply() }.value
            _ = await Task.detached { DesktopLayout.lineUp(desktop: desktop) }.value
            return (r, before)
        }
        let pics = await pictures(for: items, size: size)

        // only Tidy's own window steps aside
        WindowManager.shared.stepAside()
        try? await Task.sleep(for: .milliseconds(380))

        let stage = FlightStage(screen: screen, iconSize: size)
        var layers: [String: CALayer] = [:]
        for it in items { layers[it.url.path] = stage.copy(of: pics[it.id] ?? icon(it.url), at: at[it.name]!) }
        stage.show()
        stage.lift(Array(layers.values))

        // the real work, while the copies are lifted: files move (their icons vanish under the copies),
        // then the folders line up and say where they are
        let result = await Task.detached { apply() }.value
        let lined = await Task.detached { DesktopLayout.lineUp(desktop: desktop) }.value
        var slots: [String: CGPoint] = [:]
        if case .success(let icons) = lined { for i in icons { slots[i.name] = i.point } }
        if slots.isEmpty, case .success(let icons) = await Task.detached(operation: { DesktopLayout.icons() }).value {
            for i in icons { slots[i.name] = i.point }
        }

        // what really happened to each file (a likely duplicate that turned out different was put away)
        var trashed = Set<String>()
        var movedInto: [String: String] = [:]
        for op in result.ops {
            switch op.op {
            case .trash: trashed.insert(op.from)
            case .move: if let to = op.to { movedInto[op.from] = URL(fileURLWithPath: to).deletingLastPathComponent().lastPathComponent }
            default: break
            }
        }
        let deskPath = desktop.standardizedFileURL.path
        var moves: [Move] = []
        var crumples: [CALayer] = []
        for it in items {
            guard let layer = layers[it.url.path], let from = at[it.name] else { continue }
            if trashed.contains(it.url.path) {
                // a duplicate merges into the copy that stays: the one beside it, or its folder
                if it.flag?.isDuplicate == true, let o = it.flag?.original {
                    let ou = URL(fileURLWithPath: o)
                    let parent = ou.deletingLastPathComponent().standardizedFileURL.path
                    if parent == deskPath, let p = at[ou.lastPathComponent] {
                        moves.append(Move(layer: layer, from: from, to: p, kind: .merge, folder: nil, onto: layers[ou.path]))
                        continue
                    }
                    let folder = ou.deletingLastPathComponent().lastPathComponent
                    if ou.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path == deskPath, let p = slots[folder] {
                        moves.append(Move(layer: layer, from: from, to: p, kind: .merge, folder: folder, onto: nil))
                        continue
                    }
                }
                crumples.append(layer)
            } else if let folder = movedInto[it.url.path], let p = slots[folder] {
                moves.append(Move(layer: layer, from: from, to: p, kind: .file, folder: folder, onto: nil))
            } else if let p = slots[it.name] {
                // left where it was (changed since the scan): settles into its lined-up place
                moves.append(Move(layer: layer, from: from, to: p, kind: .settle, folder: nil, onto: nil))
            } else {
                crumples.append(layer)
            }
        }
        let folderIcons = Dictionary(uniqueKeysWithValues: Set(moves.compactMap(\.folder)).map { ($0, icon(desktop.appendingPathComponent($0))) })
        await stage.play(moves: moves, crumples: crumples, folderIcons: folderIcons)

        stage.close()
        WindowManager.shared.comeBack()
        return (result, before)
    }

    // MARK: pieces

    /// One copy's trip. `.merge`: a duplicate sliding into the copy that stays (`onto`, a copy beside
    /// it) or into the folder that already has it. `.file`: into its folder, counted on the badge.
    /// `.settle`: a file that stayed, gliding to its lined-up place.
    struct Move {
        enum Kind { case merge, file, settle }
        let layer: CALayer
        let from: CGPoint
        let to: CGPoint
        let kind: Kind
        let folder: String?
        let onto: CALayer?
    }

    /// Finder's Desktop icon size (View Options), 64 if never set.
    static func finderIconSize() -> CGFloat {
        CFPreferencesAppSynchronize("com.apple.finder" as CFString)
        if let d = CFPreferencesCopyAppValue("DesktopViewSettings" as CFString, "com.apple.finder" as CFString) as? [String: Any],
           let ivs = d["IconViewSettings"] as? [String: Any],
           let s = (ivs["iconSize"] as? NSNumber)?.doubleValue, s >= 16 { return CGFloat(s) }
        return 64
    }

    static func icon(_ url: URL) -> NSImage { NSWorkspace.shared.icon(forFile: url.path) }

    /// The pictures Finder shows: previews for what's on this Mac, the plain icon for files still in
    /// iCloud. Whatever isn't ready in a second gets its icon, so the show never waits on Quick Look.
    static func pictures(for items: [FileItem], size: CGFloat) async -> [String: NSImage] {
        let box = PictureBox()
        for it in items {
            Task.detached(priority: .userInitiated) {
                let img = await Thumbnails.shared.image(for: it, size: size)
                await MainActor.run { box.images[it.id] = img }
            }
        }
        for _ in 0..<20 {
            if box.images.count >= items.count { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return box.images
    }

    final class PictureBox { var images: [String: NSImage] = [:] }

    /// The share of these Desktop points (Finder's, from the top left) under another app's window.
    /// Tidy's own window doesn't count: it steps aside for the show.
    static func coveredFraction(_ points: [CGPoint]) -> Double {
        guard !points.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return 0 }
        let me = ProcessInfo.processInfo.processIdentifier
        let rects: [CGRect] = list.compactMap { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.1,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.width > 60, r.height > 60 else { return nil }
            return r
        }
        let covered = points.filter { p in rects.contains { $0.contains(p) } }.count
        return Double(covered) / Double(points.count)
    }

    // MARK: checks (launch flags; nothing moves, nothing is hidden)

    /// --desktop-rings <seconds>: a blue ring where Tidy thinks each Desktop icon is, to check the
    /// layer lines up with Finder's icons.
    static func rings(seconds: Double) async {
        guard case .success(let icons) = await Task.detached(operation: { DesktopLayout.icons() }).value,
              let screen = NSScreen.screens.first else { return }
        let stage = FlightStage(screen: screen, iconSize: finderIconSize())
        for i in icons { stage.ring(at: i.point) }
        stage.show()
        try? await Task.sleep(for: .seconds(seconds))
        stage.close()
    }

    /// --desktop-flight-demo: the show with stand-ins. Pictures from the Desktop's Tidy folders start
    /// in a pile left of the folders, a few of them as duplicates that merge first; real files stay put.
    static func demo() async {
        guard case .success(let icons) = await Task.detached(operation: { DesktopLayout.icons() }).value,
              let screen = NSScreen.screens.first else { return }
        let desk = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
        let size = finderIconSize()
        var slots: [String: CGPoint] = [:]
        for i in icons where Category(rawValue: i.name) != nil { slots[i.name] = i.point }
        let stage = FlightStage(screen: screen, iconSize: size)
        var moves: [Move] = []
        var rng = SystemRandomNumberGenerator()
        let w = screen.frame.width, h = screen.frame.height
        for c in Category.allCases {
            guard let to = slots[c.folderName] else { continue }
            let files = ((try? FileManager.default.contentsOfDirectory(at: desk.appendingPathComponent(c.folderName),
                                                                      includingPropertiesForKeys: nil)) ?? [])
                .filter { !$0.lastPathComponent.hasPrefix(".") }.prefix(c == .screenshots ? 40 : 10)
            for (k, f) in files.enumerated() {
                let from = CGPoint(x: CGFloat.random(in: w * 0.25...w * 0.72, using: &rng), y: CGFloat.random(in: h * 0.12...h * 0.88, using: &rng))
                let img = await demoPicture(f, size: size)
                let layer = stage.copy(of: img, at: from)
                moves.append(Move(layer: layer, from: from, to: to, kind: .file, folder: c.folderName, onto: nil))
                // every eighth screenshot has a duplicate lying near it
                if c == .screenshots && k % 8 == 0 {
                    let near = CGPoint(x: from.x + CGFloat.random(in: -140...140, using: &rng), y: from.y + CGFloat.random(in: -110...110, using: &rng))
                    moves.append(Move(layer: stage.copy(of: img, at: near), from: near, to: from, kind: .merge, folder: nil, onto: layer))
                }
            }
        }
        let folderIcons = Dictionary(uniqueKeysWithValues: Set(moves.compactMap(\.folder)).map { ($0, icon(desk.appendingPathComponent($0))) })
        stage.show()
        stage.lift(moves.map(\.layer))
        try? await Task.sleep(for: .milliseconds(700))
        // TIDY_FLIGHT_FREEZE=<s>: stop the show that far in and hold it 20 s, for a still
        if let f = Double(Dev.env("TIDY_FLIGHT_FREEZE") ?? "") {
            Task { await stage.play(moves: moves, crumples: [], folderIcons: folderIcons) }
            try? await Task.sleep(for: .seconds(f))
            stage.freeze()
            try? await Task.sleep(for: .seconds(20))
            stage.close()
            return
        }
        await stage.play(moves: moves, crumples: [], folderIcons: folderIcons)
        stage.close()
    }

    private static func demoPicture(_ url: URL, size: CGFloat) async -> NSImage {
        // still in iCloud: its icon (a preview would download it)
        if TidyCore.Scanner.isDataless(url) { return icon(url) }
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: 2, representationTypes: .all)
        if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { return rep.nsImage }
        return icon(url)
    }
}

/// The clear layer just above Finder's Desktop icons (and below every window), with the copies on it.
@MainActor
final class FlightStage {
    let window: NSWindow
    let root: CALayer
    let height: CGFloat
    let scale: CGFloat
    let iconSize: CGFloat

    static let blue = NSColor(red: 0.04, green: 0.52, blue: 1.0, alpha: 1)

    init(screen: NSScreen, iconSize: CGFloat) {
        let f = screen.frame
        window = NSWindow(contentRect: f, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        let v = NSView(frame: NSRect(origin: .zero, size: f.size))
        v.wantsLayer = true
        window.contentView = v
        window.setFrame(f, display: false)
        // a layer of its own (a view's layer won't animate implicitly), so the end can fade
        root = CALayer()
        root.frame = CGRect(origin: .zero, size: f.size)
        v.layer!.addSublayer(root)
        height = f.height
        scale = screen.backingScaleFactor
        self.iconSize = iconSize
    }

    /// Finder's points (from the top left) to the layer's (from the bottom left).
    func p(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x, y: height - q.y) }

    func show() { window.orderFrontRegardless() }

    func close() { window.orderOut(nil) }

    /// Holds every animation where it is (TIDY_FLIGHT_FREEZE, for stills).
    func freeze() {
        let t = root.convertTime(CACurrentMediaTime(), from: nil)
        root.speed = 0
        root.timeOffset = t
    }

    /// A copy of a file's picture sitting exactly on its Finder icon.
    func copy(of image: NSImage, at q: CGPoint) -> CALayer {
        let l = CALayer()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        l.bounds = CGRect(x: 0, y: 0, width: iconSize, height: iconSize)
        l.position = p(q)
        l.contents = image.layerContents(forContentsScale: scale)
        l.contentsScale = image.recommendedLayerContentsScale(scale)
        l.contentsGravity = .resizeAspect
        l.shadowColor = NSColor.black.cgColor
        l.shadowOpacity = 0
        l.shadowRadius = max(3, iconSize * 0.12)
        l.shadowOffset = CGSize(width: 0, height: -max(1.5, iconSize * 0.05))
        root.addSublayer(l)
        CATransaction.commit()
        return l
    }

    /// Picked up: every copy rises a hair with a soft shadow, rippling in from the top right.
    func lift(_ layers: [CALayer]) {
        let now = CACurrentMediaTime()
        let w = root.bounds.width
        for l in layers {
            // top right first, like the eye reads the Desktop
            let d = Double((w - l.position.x) + (height - l.position.y)) / Double(w + height)
            let a = CABasicAnimation(keyPath: "transform.scale")
            a.fromValue = 1.0; a.toValue = 1.06
            let s = CABasicAnimation(keyPath: "shadowOpacity")
            s.fromValue = 0; s.toValue = 0.28
            let g = CAAnimationGroup()
            g.animations = [a, s]
            g.duration = 0.22
            g.beginTime = now + d * 0.35
            g.timingFunction = CAMediaTimingFunction(name: .easeOut)
            g.fillMode = .backwards
            CATransaction.begin(); CATransaction.setDisableActions(true)
            l.transform = CATransform3DMakeScale(1.06, 1.06, 1)
            l.shadowOpacity = 0.28
            CATransaction.commit()
            l.add(g, forKey: "lift")
        }
    }

    /// The show: duplicates merge first, other trash crumples, then the files go to their folders in
    /// waves. Returns when the last file is in and the counts have had a moment.
    func play(moves: [DesktopFlight.Move], crumples: [CALayer], folderIcons: [String: NSImage]) async {
        let now = CACurrentMediaTime()
        var arrivals: [String: [Double]] = [:]   // folder -> when a file lands (counted)
        var gulps: [String: [Double]] = [:]      // folder -> when anything lands (pulse)

        // 1. duplicates slide onto the copy that stays and melt into it
        let merges = moves.filter { $0.kind == .merge }
        let mergeGap = merges.count > 1 ? min(0.06, 0.8 / Double(merges.count - 1)) : 0
        let mergeDuration = 0.5
        for (i, m) in merges.enumerated() {
            let t = Double(i) * mergeGap
            merge(m, at: now + t, duration: mergeDuration)
            if let onto = m.onto { absorb(onto, at: now + t + mergeDuration * 0.85) }
            if let f = m.folder { gulps[f, default: []].append(t + mergeDuration) }
        }
        let afterMerges = merges.isEmpty ? 0.0 : Double(max(merges.count - 1, 0)) * mergeGap + mergeDuration + 0.12

        // 2. other trash: a quick crumple in place
        let crumpleStart = merges.isEmpty ? 0.0 : afterMerges * 0.6
        for (i, l) in crumples.enumerated() { crumple(l, at: now + crumpleStart + Double(i) * 0.04) }
        var lead = afterMerges
        if !crumples.isEmpty { lead = max(lead, crumpleStart + min(0.3, Double(crumples.count) * 0.04) + 0.1) }

        // 3. waves in Tidy's order; inside a wave, nearest the folder first so the stream reads as one
        let order = Category.allCases.map(\.folderName)
        func rank(_ f: String?) -> Int { f.flatMap { order.firstIndex(of: $0) } ?? order.count }
        let files = moves.filter { $0.kind == .file }.sorted { a, b in
            let ra = rank(a.folder), rb = rank(b.folder)
            if ra != rb { return ra < rb }
            return hypot(a.from.x - a.to.x, a.from.y - a.to.y) < hypot(b.from.x - b.to.x, b.from.y - b.to.y)
        }
        let n = files.count
        // about 3 s at most, however many files: a quick stream for a big pile, an easy pace for a few
        let duration = n > 120 ? 0.62 : 0.78
        let spread = min(2.4, 0.075 * Double(max(n - 1, 0)))
        let gap = n > 1 ? spread / Double(n - 1) : 0
        let wavePause = n > 100 ? 0.05 : 0.14
        var t = lead
        var last: String?
        for f in files {
            if let l = last, l != f.folder { t += wavePause }
            last = f.folder
            fly(f, at: now + t, duration: duration)
            if let folder = f.folder {
                arrivals[folder, default: []].append(t + duration)
                gulps[folder, default: []].append(t + duration)
            }
            t += gap
        }
        // files that stayed glide to their new places with the first wave
        for s in moves where s.kind == .settle { fly(s, at: now + lead, duration: 0.55) }

        // folders: a gulp as things land, and a count beside each
        var badges: [Badge] = []
        for (folder, times) in gulps {
            guard let to = (moves.first { $0.folder == folder })?.to else { continue }
            if let img = folderIcons[folder] { pulse(img, at: to, times: times, start: now) }
            if let counted = arrivals[folder] { badges.append(Badge(stage: self, at: to, times: counted.sorted())) }
        }
        let end = max((gulps.values.flatMap { $0 }.max() ?? lead), lead + 0.55) + 0.25
        let started = Date()
        while true {
            let e = Date().timeIntervalSince(started)
            for b in badges { b.update(elapsed: e) }
            if e >= end { break }
            try? await Task.sleep(for: .milliseconds(33))
        }
        for b in badges { b.update(elapsed: end + 1) }
        try? await Task.sleep(for: .milliseconds(badges.isEmpty ? 250 : 750))
        // everything fades together, the real folders are left as they are
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.32)
        root.opacity = 0
        CATransaction.commit()
        try? await Task.sleep(for: .milliseconds(340))
    }

    /// A duplicate onto the copy that stays: a short low arc, shrinking a little, melting in at the end.
    private func merge(_ m: DesktopFlight.Move, at begin: CFTimeInterval, duration: Double) {
        let a = p(m.from), b = p(m.to)
        let dist = hypot(b.x - a.x, b.y - a.y)
        let control = CGPoint(x: (a.x + b.x) / 2, y: max(a.y, b.y) + min(40, dist * 0.18))
        let path = CGMutablePath()
        path.move(to: a)
        path.addQuadCurve(to: b, control: control)
        let move = CAKeyframeAnimation(keyPath: "position")
        move.path = path
        move.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
        let size = CAKeyframeAnimation(keyPath: "transform.scale")
        size.values = [1.06, 1.0, 0.7]
        size.keyTimes = [0, 0.75, 1]
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.7, 1]
        let g = CAAnimationGroup()
        g.animations = [move, size, fade]
        g.duration = duration
        g.beginTime = begin
        g.fillMode = .backwards
        CATransaction.begin(); CATransaction.setDisableActions(true)
        m.layer.position = b
        m.layer.opacity = 0
        CATransaction.commit()
        m.layer.add(g, forKey: "merge")
    }

    /// The copy that stays takes the duplicate in: a small swell.
    private func absorb(_ l: CALayer, at begin: CFTimeInterval) {
        let s = CAKeyframeAnimation(keyPath: "transform.scale")
        s.values = [1.06, 1.18, 1.06]
        s.keyTimes = [0, 0.4, 1]
        s.duration = 0.24
        s.beginTime = begin
        s.timingFunction = CAMediaTimingFunction(name: .easeOut)
        l.add(s, forKey: "absorb\(begin)")
    }

    private func fly(_ f: DesktopFlight.Move, at begin: CFTimeInterval, duration: Double) {
        let a = p(f.from), b = p(f.to)
        let dist = hypot(b.x - a.x, b.y - a.y)
        // an arc that rises above the straight line, more for longer trips
        let control = CGPoint(x: (a.x + b.x) / 2, y: max(a.y, b.y) + min(150, dist * 0.32) + 12)
        let path = CGMutablePath()
        path.move(to: a)
        path.addQuadCurve(to: b, control: control)
        let move = CAKeyframeAnimation(keyPath: "position")
        move.path = path
        move.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.25, 1)
        let size = CAKeyframeAnimation(keyPath: "transform.scale")
        size.values = [1.06, 1.12, 0.9, 0.32]
        size.keyTimes = [0, 0.18, 0.7, 1]
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.82, 1]
        let shadow = CAKeyframeAnimation(keyPath: "shadowOpacity")
        shadow.values = [0.28, 0.34, 0]
        shadow.keyTimes = [0, 0.3, 1]
        let g = CAAnimationGroup()
        g.animations = [move, size, fade, shadow]
        g.duration = duration
        g.beginTime = begin
        g.fillMode = .backwards
        CATransaction.begin(); CATransaction.setDisableActions(true)
        f.layer.position = b
        f.layer.opacity = 0
        CATransaction.commit()
        f.layer.add(g, forKey: "fly")
    }

    private func crumple(_ l: CALayer, at begin: CFTimeInterval) {
        let s = CABasicAnimation(keyPath: "transform.scale")
        s.fromValue = 1.06; s.toValue = 0.2
        let r = CABasicAnimation(keyPath: "transform.rotation.z")
        r.fromValue = 0; r.toValue = 0.55
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = 1; o.toValue = 0
        let g = CAAnimationGroup()
        g.animations = [s, r, o]
        g.duration = 0.32
        g.beginTime = begin
        g.timingFunction = CAMediaTimingFunction(name: .easeIn)
        g.fillMode = .backwards
        CATransaction.begin(); CATransaction.setDisableActions(true)
        l.opacity = 0
        CATransaction.commit()
        l.add(g, forKey: "crumple")
    }

    /// A copy of the folder over the real one, pumped a little as files land (never faster than it reads).
    private func pulse(_ img: NSImage, at q: CGPoint, times: [Double], start: CFTimeInterval) {
        let l = copy(of: img, at: q)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        l.opacity = 0
        CATransaction.commit()
        var lastAt = -1.0
        for (i, t) in times.sorted().enumerated() where t - lastAt >= 0.2 {
            lastAt = t
            let s = CAKeyframeAnimation(keyPath: "transform.scale")
            s.values = [1, 1.14, 1]
            s.keyTimes = [0, 0.35, 1]
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 1; o.toValue = 1
            let g = CAAnimationGroup()
            g.animations = [s, o]
            g.duration = 0.2
            g.beginTime = start + t - 0.02
            g.timingFunction = CAMediaTimingFunction(name: .easeOut)
            l.add(g, forKey: "pulse\(i)")
        }
    }

    /// --desktop-rings: where Tidy thinks an icon is.
    func ring(at q: CGPoint) {
        let l = CAShapeLayer()
        let r = iconSize / 2 + 3
        l.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2), transform: nil)
        l.position = p(q)
        l.fillColor = nil
        l.strokeColor = Self.blue.cgColor
        l.lineWidth = 2
        let dot = CAShapeLayer()
        dot.path = CGPath(ellipseIn: CGRect(x: -2, y: -2, width: 4, height: 4), transform: nil)
        dot.fillColor = Self.blue.cgColor
        l.addSublayer(dot)
        root.addSublayer(l)
    }
}

/// The Tidy-blue count by a folder, like a Dock badge: it appears with the first file in and ticks up.
@MainActor
final class Badge {
    private let pill = CALayer()
    private let text = CATextLayer()
    private let times: [Double]
    private var shown = -1
    private let font = NSFont.systemFont(ofSize: 11, weight: .semibold)

    init(stage: FlightStage, at q: CGPoint, times: [Double]) {
        self.times = times
        let c = stage.p(q)
        let off = stage.iconSize * 0.42
        CATransaction.begin(); CATransaction.setDisableActions(true)
        pill.backgroundColor = FlightStage.blue.cgColor
        pill.position = CGPoint(x: c.x + off, y: c.y + off)
        pill.opacity = 0
        pill.shadowColor = NSColor.black.cgColor
        pill.shadowOpacity = 0.22
        pill.shadowRadius = 3
        pill.shadowOffset = CGSize(width: 0, height: -1)
        text.font = font
        text.fontSize = 11
        text.foregroundColor = NSColor.white.cgColor
        text.alignmentMode = .center
        text.contentsScale = stage.scale
        pill.addSublayer(text)
        stage.root.addSublayer(pill)
        CATransaction.commit()
    }

    func update(elapsed: Double) {
        let n = times.prefix { $0 <= elapsed }.count
        guard n != shown else { return }
        let first = shown <= 0 && n > 0
        shown = n
        guard n > 0 else { return }
        let s = "\(n)"
        // measured, so the number never touches the pill's edge
        let w = ceil((s as NSString).size(withAttributes: [.font: font]).width)
        let h: CGFloat = 17
        CATransaction.begin(); CATransaction.setDisableActions(true)
        pill.bounds = CGRect(x: 0, y: 0, width: max(h, w + 11), height: h)
        pill.cornerRadius = h / 2
        text.string = s
        text.frame = CGRect(x: 0, y: (h - 14) / 2, width: pill.bounds.width, height: 14)
        CATransaction.commit()
        if first {
            let pop = CAKeyframeAnimation(keyPath: "transform.scale")
            pop.values = [0.5, 1.12, 1]
            pop.keyTimes = [0, 0.6, 1]
            pop.duration = 0.24
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 0; o.toValue = 1; o.duration = 0.12
            CATransaction.begin(); CATransaction.setDisableActions(true)
            pill.opacity = 1
            CATransaction.commit()
            pill.add(pop, forKey: "pop")
            pill.add(o, forKey: "in")
        }
    }
}
