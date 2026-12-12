import AppKit
import Observation
import SwiftUI
import TidyCore

// Tidy's place in the notch. Nothing shows there until something happens: a screenshot's card, a
// note with Undo, a file dragged up to be put away, a question, or the pointer resting on the notch
// (the files Tidy handled last). On a screen without a camera housing the same things drop from
// the top edge, in the middle.
//
// One panel of a fixed size sits over the top middle of the screen while something is showing; the
// black shape inside it grows out of the notch and back. The panel itself is never resized (resizing
// a SwiftUI window while its content animates loops AppKit's layout; see the card's notes).

@MainActor @Observable
final class NotchModel {
    enum Mode: Equatable { case closed, peek, working, note, ask, card, recents }
    var mode: Mode = .closed
    /// The camera housing on the screen in use; no height on a screen without one.
    var notch = CGSize(width: 160, height: 0)
    var hasNotch = false
    /// A dragged file is right over the drop target.
    var targeted = false
    var showCharacter = true
    var mood: GuyMood = .idle
    var hovering = false
    /// A fixed moment for the character, for stills.
    var freeze: Double?

    var workingText = "Putting away\u{2026}"

    var noteSymbol = "checkmark"
    var noteText = ""
    var noteAction = "Undo"
    var noteRun: (() -> Void)?
    var noteTap: (() -> Void)?
    /// The file the note is about: its picture sits in the note and drags out as the file.
    var noteFile: URL?

    var askText = ""
    var askDetail = ""
    var askPrimary = "OK"
    var askRun: (() -> Void)?
    var askLater: (() -> Void)?

    var card: PolaroidCard?
    var recents: [URL] = []
    /// The folders Tidy has used most, under the recent files.
    var folders: [URL] = []
}

/// Sizes of the black shape for each thing it shows. Measured in code so no line is ever cut short
/// or runs into its button.
@MainActor
enum Island {
    static let stage = NSSize(width: 600, height: 420)
    /// The shape's top corners flare out this far on each side, like the housing's own.
    static let flare: CGFloat = 8
    static let noteFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let actionFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    static let tile: CGFloat = 94
    /// This many recent files show at once; the rest scroll sideways.
    static let tilesShown = 5
    static let chip = CGSize(width: 128, height: 36)
    static let chipGap: CGFloat = 6

    /// The width of the recent files that show: whole tiles, plus the edge of the next one when
    /// there are more to scroll to.
    static func recentsWindow(_ count: Int) -> CGFloat {
        count > tilesShown ? CGFloat(tilesShown) * tile + 22 : CGFloat(count) * tile
    }

    static func foldersWidth(_ count: Int) -> CGFloat {
        count == 0 ? 0 : CGFloat(count) * chip.width + CGFloat(count - 1) * chipGap
    }
    /// The room beside the camera housing where the mark rests.
    static let wing: CGFloat = 34

    /// Content starts under the camera housing; without one, a little below the screen's edge.
    static func header(_ m: NotchModel) -> CGFloat { m.hasNotch ? m.notch.height : 6 }

    static func textWidth(_ s: String, _ font: NSFont) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: font]).width)
    }

    /// The card's picture keeps the file's shape: up to 280 wide and 176 tall.
    static func cardPhoto(aspect: CGFloat) -> CGSize {
        let maxW: CGFloat = 280, maxH: CGFloat = 176
        return aspect >= maxW / maxH ? CGSize(width: maxW, height: (maxW / aspect).rounded())
                                     : CGSize(width: (maxH * aspect).rounded(), height: maxH)
    }

    static func noteHasAction(_ m: NotchModel) -> Bool { m.noteRun != nil && !m.noteAction.isEmpty }

    static func noteWidth(_ m: NotchModel) -> CGFloat {
        var w: CGFloat = 14 + 30 + 10
        if m.noteFile != nil { w += 28 + 9 }
        w += textWidth(m.noteText, noteFont) + 2
        w += noteHasAction(m) ? 12 + textWidth(m.noteAction, actionFont) + 22 + 9 : 18
        return min(max(w, max(m.notch.width + 100, 230)), 470)
    }

    /// The body's width (the flares come on top of it) and the whole height, housing included.
    static func size(_ m: NotchModel) -> CGSize {
        let h = header(m)
        let small = CGSize(width: max(m.notch.width + 100, 272), height: h + 68)
        switch m.mode {
        case .closed: return m.hasNotch ? m.notch : CGSize(width: 160, height: 0)
        case .peek, .working: return small
        case .note: return CGSize(width: noteWidth(m), height: h + 50)
        case .ask: return CGSize(width: max(m.notch.width + 120, 340), height: h + 98)
        case .card:
            let p = cardPhoto(aspect: m.card?.aspect ?? 1.6)
            return CGSize(width: max(m.notch.width + 100, 304), height: h + 6 + p.height + 6 + 52 + 6)
        case .recents:
            if m.recents.isEmpty { return small }
            let w = recentsWindow(m.recents.count) + 32 + (m.showCharacter ? 44 : 0)
            let f = foldersWidth(m.folders.count) + 32
            return CGSize(width: max(m.notch.width + 100, w, f), height: h + 112 + (m.folders.isEmpty ? 0 : chip.height + 14))
        }
    }
}

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    // it sits over the menu bar, where AppKit wouldn't let a window go
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        // above the menu bar, below menus
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isMovableByWindowBackground = false
        becomesKeyOnlyIfNeeded = true
    }
}

@MainActor
final class Notch {
    static let shared = Notch()
    let model = NotchModel()

    private var panel: NotchPanel?
    private var screenFrame = CGRect.zero
    private var outTask: Task<Void, Never>?
    private var holdTask: Task<Void, Never>?
    private var hoverTask: Task<Void, Never>?
    private var pointerTimer: Timer?
    private var awaySince: Date?
    private var monitors: [Any] = []
    private var screenToken: NSObjectProtocol?
    private var zones: [(screen: CGRect, hot: CGRect, hasNotch: Bool)] = []
    private var downCount = 0
    private var checkedCount = 0
    private var dragHasFiles = false
    private var dropping = false

    var enabled: Bool { AppModel.shared.showInNotch }
    var window: NSWindow? { panel }

    // MARK: settings

    /// Follows the switches in Settings. The monitors only watch the mouse (never keys), and only
    /// while Tidy is in the notch.
    func apply() {
        let app = AppModel.shared
        model.showCharacter = app.notchCharacter
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = []
        hoverTask?.cancel(); hoverTask = nil
        if screenToken == nil {
            screenToken = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.readScreens() }
            }
        }
        guard app.showInNotch else {
            // a card that's up stays until it's done; anything else goes back in
            if model.mode != .closed && model.mode != .card { set(.closed) }
            placeRest()
            return
        }
        readScreens()
        func watch(_ mask: NSEvent.EventTypeMask, _ run: @escaping (Notch) -> Void) {
            if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
                MainActor.assumeIsolated { if let self { run(self) } }
            }) { monitors.append(m) }
        }
        watch(.leftMouseDown) { $0.mouseDown() }
        watch(.leftMouseDragged) { $0.mouseDragged() }
        watch(.leftMouseUp) { $0.mouseUp() }
        if app.notchRecents { watch(.mouseMoved) { $0.mouseMoved() } }
    }

    private static func notchRect(_ s: NSScreen) -> CGRect? {
        NotchLayout.notch(screen: s.frame, safeTop: s.safeAreaInsets.top, left: s.auxiliaryTopLeftArea, right: s.auxiliaryTopRightArea)
    }

    private func readScreens() {
        let rest = AppModel.shared.showInNotch && AppModel.shared.notchRest
        zones = NSScreen.screens.map { s in
            let n = Self.notchRect(s)
            var hot = NotchLayout.hotZone(screen: s.frame, notch: n)
            // the logo beside the housing is part of what you point at
            if n != nil, rest { hot = CGRect(x: hot.minX - Island.wing, y: hot.minY, width: hot.width + Island.wing, height: hot.height) }
            return (s.frame, hot, n != nil)
        }
        placeRest()
    }

    // MARK: the logo beside the notch

    private var restPanels: [NSPanel] = []

    /// The mark resting beside the camera housing, always there: a small black panel exactly the size
    /// of the housing plus a wing on its left, on every screen that has one. It's opaque edge to
    /// edge and no bigger than what it draws, so it never sits over anything else. The big panel
    /// opens over it and covers it while something is showing.
    private func placeRest() {
        for p in restPanels { p.orderOut(nil) }
        restPanels = []
        let app = AppModel.shared
        guard app.showInNotch, app.notchRest else { return }
        for s in NSScreen.screens {
            guard let n = Self.notchRect(s) else { continue }
            let size = NSSize(width: n.width + Island.wing + 6, height: n.height)
            let p = NotchPanel(size: size)
            // just under the big panel
            p.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
            let host = NSHostingView(rootView: RestView(notch: n.size))
            host.sizingOptions = []
            host.frame = NSRect(origin: .zero, size: size)
            p.contentView = host
            p.setFrameOrigin(NSPoint(x: n.minX - Island.wing - 6, y: n.minY))
            p.orderFrontRegardless()
            restPanels.append(p)
        }
    }

    // MARK: the panel

    /// Puts the panel on the screen the pointer is on, with that screen's notch. Only while nothing
    /// is showing: an open shape never jumps screens. true: the panel was made just now.
    @discardableResult
    private func place() -> Bool {
        let p = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.insetBy(dx: 0, dy: -2).contains(p) }) ?? NSScreen.main else { return false }
        screenFrame = screen.frame
        if let n = Self.notchRect(screen) {
            model.notch = n.size
            model.hasNotch = true
        } else {
            model.notch = CGSize(width: 160, height: 0)
            model.hasNotch = false
        }
        var made = false
        if panel == nil {
            let p = NotchPanel(size: Island.stage)
            let host = NSHostingView(rootView: IslandView(model: model))
            host.sizingOptions = []   // the panel keeps its size; nothing inside may resize it
            host.frame = NSRect(origin: .zero, size: Island.stage)
            host.autoresizingMask = [.width, .height]
            p.contentView = host
            panel = p
            made = true
        }
        panel?.setFrameOrigin(NSPoint(x: screenFrame.midX - Island.stage.width / 2, y: screenFrame.maxY - Island.stage.height))
        panel?.orderFrontRegardless()
        return made
    }

    /// The one way the shape changes. `changes` (the new text, the new card) land in the same animation.
    private func set(_ mode: NotchModel.Mode, _ changes: @escaping () -> Void = {}) {
        outTask?.cancel()
        var fresh = false
        if mode != .closed {
            if model.mode == .closed { fresh = place() } else { panel?.orderFrontRegardless() }
        }
        let go = { [model] in
            withAnimation(.spring(response: 0.4, dampingFraction: 0.82)) {
                changes()
                model.mode = mode
                if mode != .peek { model.targeted = false }
            }
        }
        // a panel made this instant draws the closed shape first, so the first opening animates too
        if fresh { DispatchQueue.main.async { go() } } else { go() }
        if mode == .closed {
            holdTask?.cancel()
            pointerTimer?.invalidate(); pointerTimer = nil
            if model.hovering { model.hovering = false }
            outTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(560))
                guard let self, !Task.isCancelled, self.model.mode == .closed else { return }
                self.panel?.orderOut(nil)
                if self.model.card != nil { self.model.card = nil }
            }
        } else if pointerTimer == nil {
            awaySince = nil
            let t = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pointerTick() }
            }
            RunLoop.main.add(t, forMode: .common)
            pointerTimer = t
        }
    }

    /// The black shape, in screen coordinates.
    var islandFrame: CGRect {
        let s = Island.size(model)
        return CGRect(x: screenFrame.midX - s.width / 2 - Island.flare, y: screenFrame.maxY - s.height,
                      width: s.width + 2 * Island.flare, height: s.height + 2)
    }

    /// The pointer is really on the shape (SwiftUI's hover flag can stick).
    var pointerOnIsland: Bool {
        model.mode != .closed && islandFrame.insetBy(dx: -12, dy: -12).contains(NSEvent.mouseLocation)
    }

    private func pointerTick() {
        let on = pointerOnIsland
        if model.hovering != on { model.hovering = on }
        guard model.mode == .recents else { return }
        // the recent files go back in a moment after the pointer leaves, never mid-drag
        if on || NSEvent.pressedMouseButtons != 0 { awaySince = nil; return }
        if let a = awaySince {
            if Date().timeIntervalSince(a) > 0.35 { set(.closed) }
        } else { awaySince = Date() }
    }

    /// Goes back in after `seconds`, but never from under the pointer.
    private func hold(_ mode: NotchModel.Mode, seconds: Double) {
        holdTask?.cancel()
        holdTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(seconds, panelHold)))
            while let self, !Task.isCancelled, self.model.mode == mode {
                if self.pointerOnIsland {
                    try? await Task.sleep(for: .milliseconds(400))
                    if !self.pointerOnIsland { try? await Task.sleep(for: .milliseconds(700)) }
                    continue
                }
                self.set(.closed)
                return
            }
        }
    }

    // MARK: notes

    /// A note with its button, out of the notch. false: the notch can't take it now (it's off, or a
    /// card, a question or a drag has it), and the note shows top right as before.
    @discardableResult
    func note(symbol: String, text: String, action: String, hold seconds: Double, run: (() -> Void)?,
              tap: (() -> Void)? = nil, file: URL? = nil, mood: GuyMood? = nil) -> Bool {
        guard enabled, [.closed, .note, .recents, .working].contains(model.mode) else { return false }
        let m = model
        let face = mood ?? (symbol.contains("exclamationmark") ? .unsure : (symbol.contains("uturn") ? .idle : .happy))
        set(.note) {
            m.noteSymbol = symbol
            m.noteText = text
            m.noteAction = action
            m.noteRun = run
            m.noteTap = tap
            m.noteFile = file
            m.mood = face
        }
        hold(.note, seconds: seconds)
        return true
    }

    func closeNote() {
        if model.mode == .note { set(.closed) }
    }

    // MARK: questions

    /// Tidy asking before it does something ("Sort 157 downloads into folders"). false: not now.
    func ask(text: String, detail: String, primary: String, action: @escaping () async -> String?) -> Bool {
        guard enabled, [.closed, .note, .recents].contains(model.mode) else { return false }
        let m = model
        set(.ask) { [weak self] in
            m.askText = text
            m.askDetail = detail
            m.askPrimary = primary
            m.mood = .ready
            m.askLater = { [weak self] in self?.set(.closed) }
            m.askRun = { [weak self] in
                guard let self, self.model.mode == .ask else { return }
                self.set(.working) { m.workingText = "Sorting\u{2026}"; m.mood = .eat }
                Task {
                    let said = await action()
                    // the action usually leaves its own note with Undo; if not, say it's done
                    if self.model.mode == .working {
                        self.note(symbol: "checkmark", text: said ?? "Done", action: "", hold: 2.5, run: nil)
                    }
                }
            }
        }
        hold(.ask, seconds: 20)
        return true
    }

    // MARK: the card

    func showCard(_ c: PolaroidCard) {
        holdTask?.cancel()
        let m = model
        set(.card) { m.card = c }
    }

    func closeCard(_ c: PolaroidCard) {
        guard model.card === c, model.mode == .card else { return }
        set(.closed)
    }

    /// Typing a name: the panel takes the keys.
    func focusForTyping() {
        panel?.makeKey()
        NSApp.activate()
    }

    // MARK: recent files

    private func openRecents() {
        guard enabled, AppModel.shared.notchRecents, model.mode == .closed else { return }
        let runs = AppModel.shared.history.runs
        let files = Recents.files(in: runs, limit: 15)
        let folders = files.isEmpty ? [] : Recents.folders(in: runs)
        let m = model
        awaySince = nil
        WheelTurn.install()
        set(.recents) {
            m.recents = files
            m.folders = folders
            m.mood = files.isEmpty ? .sleep : .idle
        }
    }

    private func mouseMoved() {
        guard model.mode == .closed else { return }
        let p = NSEvent.mouseLocation
        guard let z = zones.first(where: { $0.hot.contains(p) }) else {
            hoverTask?.cancel(); hoverTask = nil
            return
        }
        guard hoverTask == nil, NSEvent.pressedMouseButtons == 0 else { return }
        // resting there, not passing through; longer on a plain top edge, which the pointer hits often
        let wait = z.hasNotch ? 0.18 : 0.4
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.hoverTask = nil
            if z.hot.contains(NSEvent.mouseLocation), NSEvent.pressedMouseButtons == 0 { self.openRecents() }
        }
    }

    // MARK: files dragged to the notch

    private static let promiseTypes = Set(NSFilePromiseReceiver.readableDraggedTypes)

    private static func carriesFiles(_ pb: NSPasteboard) -> Bool {
        guard let types = pb.types else { return false }
        return types.contains(.fileURL) || types.contains { promiseTypes.contains($0.rawValue) }
    }

    private func mouseDown() {
        downCount = NSPasteboard(name: .drag).changeCount
        checkedCount = downCount
        dragHasFiles = false
    }

    /// A drag is under way when the drag pasteboard has changed since the button went down. Only a
    /// drag of files brings the drop target out, and only near the top middle of the screen.
    private func mouseDragged() {
        let pb = NSPasteboard(name: .drag)
        let count = pb.changeCount
        guard count != downCount else { return }
        if count != checkedCount {
            checkedCount = count
            dragHasFiles = Self.carriesFiles(pb)
        }
        guard dragHasFiles else { return }
        let p = NSEvent.mouseLocation
        if model.mode == .peek {
            if !model.targeted, !NotchLayout.isNear(p, screen: screenFrame, leaving: true) { set(.closed) }
        } else if model.mode == .closed {
            if zones.contains(where: { NotchLayout.isNear(p, screen: $0.screen) }) { openPeek() }
        } else if model.mode == .note || model.mode == .recents {
            if NotchLayout.isNear(p, screen: screenFrame) { openPeek() }
        }
    }

    private func openPeek() {
        let m = model
        set(.peek) { m.mood = .ready }
    }

    private func mouseUp() {
        guard model.mode == .peek else { return }
        // a drop on the target arrives around the same moment; give it that moment
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard let self, self.model.mode == .peek, !self.dropping else { return }
            self.set(.closed)
        }
    }

    func dropTargeted(_ on: Bool) {
        guard model.mode == .peek else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.7)) {
            model.targeted = on
            model.mood = on ? .open : .ready
        }
    }

    /// The drop itself. Files in Finder come as file URLs; a picture out of a browser or an
    /// attachment out of Mail comes as a promise, which is written to a temp folder first.
    func drop(_ info: NSDraggingInfo) -> Bool {
        guard model.mode == .peek else { return false }
        let pb = info.draggingPasteboard
        let urls = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let receivers = urls.isEmpty ? ((pb.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver]) ?? []) : []
        guard !urls.isEmpty || !receivers.isEmpty else { return false }
        dropping = true
        let m = model
        set(.working) { m.workingText = "Putting away\u{2026}"; m.mood = .eat }
        Task {
            var outcome: NotchDrop.Outcome
            if !urls.isEmpty {
                outcome = await NotchDrop.file(urls)
            } else {
                let landed = await NotchDrop.receive(receivers)
                outcome = await NotchDrop.file(promised: landed)
            }
            self.dropping = false
            self.finish(outcome)
        }
        return true
    }

    private func finish(_ o: NotchDrop.Outcome) {
        guard model.mode == .working else { return }
        let runs = o.runs
        if o.filed == 1, let last = o.last {
            note(symbol: last.symbol, text: "\(last.name) \u{2192} \(last.folder)", action: "Undo", hold: 6,
                 run: { for r in runs { AppModel.shared.undo(r) } }, file: last.url)
        } else if o.filed > 1 {
            note(symbol: "sparkles", text: "\(Fmt.count(o.filed, "file")) put away", action: "Undo", hold: 6, run: {
                var n = 0
                for r in runs { n += AppModel.shared.undo(r, quiet: true).restored }
                HUD.shared.show(symbol: "arrow.uturn.backward", text: n == 1 ? "Put back" : "Put back \(n) items", undo: nil)
            })
        } else if o.screenshots > 0 {
            // a shot dragged straight from macOS's thumbnail: Tidy keeps it and its card comes next
            set(.closed)
        } else if let folder = o.already {
            note(symbol: "checkmark", text: "Already in \(folder)", action: "", hold: 2.5, run: nil, mood: .idle)
        } else if o.folders > 0 {
            note(symbol: "folder", text: "Folders stay where they are", action: "", hold: 3, run: nil, mood: .unsure)
        } else if o.outside > 0 {
            note(symbol: "exclamationmark.triangle", text: "Tidy puts away files from the Desktop and Downloads", action: "", hold: 4, run: nil)
        } else {
            note(symbol: "exclamationmark.triangle", text: "That couldn\u{2019}t be put away", action: "", hold: 3, run: nil)
        }
    }

    #if TIDY_DEV
    /// For checks and demos: the states, without a drag or a pointer.
    func demo(_ what: String) {
        switch what {
        case "peek": openPeek()
        case "open": openPeek(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.dropTargeted(true) }
        case "recents":
            let was = AppModel.shared.notchRecents
            AppModel.shared.notchRecents = true
            openRecents()
            AppModel.shared.notchRecents = was
        case "ask":
            _ = ask(text: "Sort 157 downloads into folders", detail: "Nothing is deleted", primary: "Sort 157") {
                try? await Task.sleep(for: .seconds(1.5)); return "157 files into folders"
            }
        default:
            note(symbol: "doc.text", text: "lease-renewal.pdf \u{2192} Documents", action: "Undo", hold: 5, run: {})
        }
    }
    #endif
}
