import AppKit
import ImageIO
import Observation
import QuickLookThumbnailing
import SwiftUI
import TidyCore

/// Borderless panel that floats above windows without taking focus (unless it needs typing).
final class FloatingPanel: NSPanel {
    var allowsKey = false
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isMovableByWindowBackground = false
        becomesKeyOnlyIfNeeded = true
    }
}

// MARK: - Toast

@MainActor @Observable
final class ToastModel {
    var symbol = "checkmark"
    var text = ""
    var undo: (() -> Void)?
    /// the button's word: "Undo" almost always, "Fix" when macOS's screenshot helper is stuck
    var actionLabel = "Undo"
    /// Clicking anywhere on the notice runs this (the merge notice: takes you to the merged window).
    var tap: (() -> Void)?
    var visible = false
    var hovering = false
}

/// TIDY_HOLD=<seconds> keeps the toast and polaroid up longer, for demos and stills.
let panelHold: Double = Double(Dev.env("TIDY_HOLD") ?? "") ?? 0

@MainActor
final class HUD {
    static let shared = HUD()
    private let model = ToastModel()
    private var panel: FloatingPanel?
    private var hideTask: Task<Void, Never>?
    private var hold: Double = 5

    func show(symbol: String, text: String, file: URL? = nil, undo: (() -> Void)?) {
        show(symbol: symbol, text: text, action: "Undo", hold: 5, run: undo, file: file)
    }

    /// `file`: the file the note is about; in the notch its picture sits in the note and drags out.
    func show(symbol: String, text: String, action: String, hold: Double, run: (() -> Void)?, tap: (() -> Void)? = nil, file: URL? = nil) {
        // out of the notch when Tidy lives there and it's free; otherwise top right, as before
        if Notch.shared.note(symbol: symbol, text: text, action: action, hold: hold, run: run, tap: tap, file: file) { return }
        self.hold = hold
        model.tap = tap
        if panel == nil {
            let p = FloatingPanel(size: NSSize(width: 520, height: 64))
            let host = NSHostingView(rootView: ToastView(model: model))
            host.sizingOptions = []   // fixed size; never let content resize the panel (see the card)
            host.frame = NSRect(x: 0, y: 0, width: 520, height: 64)
            p.contentView = host
            panel = p
        }
        guard let p = panel, let screen = NSScreen.main else { return }
        let vf = screen.visibleFrame
        p.setFrameOrigin(NSPoint(x: vf.maxX - 520 - 12, y: vf.maxY - 64 - 6))
        model.symbol = symbol
        model.text = text
        model.undo = run
        model.actionLabel = action
        p.orderFrontRegardless()
        withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { model.visible = true }
        scheduleHide()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(self?.hold ?? 5, panelHold)))
            guard let self, !Task.isCancelled else { return }
            if self.model.hovering { self.scheduleHide(); return }
            self.hide()
        }
    }

    func hide() {
        withAnimation(.easeIn(duration: 0.22)) { model.visible = false }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(260))
            if self?.model.visible == false { self?.panel?.orderOut(nil) }
        }
    }
}

struct ToastView: View {
    @Bindable var model: ToastModel

    var body: some View {
        HStack {
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Image(systemName: model.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Brand.accent)
                    .frame(width: 18)
                Text(model.text)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let undo = model.undo {
                    Button(model.actionLabel) {
                        undo()
                        HUD.shared.hide()
                    }
                    // system styles go grey in a panel that never becomes key, so it looked disabled
                    .buttonStyle(CaptionButtonStyle(prominent: model.actionLabel == "Fix"))
                    // the button keeps its size and its place inside the capsule's round end; a long
                    // name gives way and shortens in the middle instead, so Undo never sticks out
                    .fixedSize()
                    .layoutPriority(1)
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, model.undo == nil ? 16 : 8)
            .frame(height: 40)
            .glassBackground(in: .capsule)
            .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
            // a notice you can click: the whole capsule takes the click, and lifts a little under the pointer
            .scaleEffect(model.tap != nil && model.hovering ? 1.015 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: model.hovering)
            .contentShape(Capsule())
            .onTapGesture {
                guard let t = model.tap else { return }
                t()
                HUD.shared.hide()
            }
            .onHover { model.hovering = $0 }
            .offset(y: model.visible ? 0 : -14)
            .opacity(model.visible ? 1 : 0)
        }
        .padding(.horizontal, 8)
        .frame(width: 520, height: 64)
    }
}

// MARK: - Rename card

/// The card that says what Tidy just named: the file itself (the screenshot, or a download's first
/// page) with its new name underneath. Rename to change it, X to close, drag the picture to use it.
@MainActor @Observable
final class PolaroidCard {
    /// restored: Undo brought it back (its old name, or out of the Trash), here to name or close.
    enum Phase { case naming, named, failed, restored }
    var image: NSImage?
    var aspect: CGFloat = 16.0 / 10.0
    var original: String
    var name: String?
    var phase: Phase = .naming
    var editing = false
    var draft = ""
    var hovering = false
    var shown = false
    var isDocument = false
    /// You named it yourself: Tidy's name never replaces yours.
    var userNamed = false
    /// Tidy's name, shown as a hint while you type.
    var suggestion: String?
    /// Tidy's name, held while you type; it lands if you close the box without saving.
    var pendingAuto: (() -> Void)?
    var url: URL
    /// Up the moment the shot was taken, before macOS has saved the file: no picture or file yet.
    var waiting = false
    /// When the card went up.
    var shownAt = Date()
    var onUndo: (() -> Void)?
    var onRename: ((String) -> Void)?
    /// Undo brought the file back to this place (set by RenameFlow, which resets itself for it).
    var onRestored: ((URL, String) -> Void)?
    /// What the card says after Undo: "Back to its old name", "Back from the Trash".
    var restoredLine = "Back to its old name"
    /// Its symbol: Undo's arrow, or another for a card that came back for another reason.
    var restoredSymbol = "arrow.uturn.backward.circle.fill"
    /// The card's Trash button: the file itself goes to the Trash (set by RenameFlow).
    var onTrash: (() -> Void)?
    /// Runs once when the card goes, however it goes.
    var onClose: (() -> Void)?
    weak var owner: Polaroid?

    init(url: URL, original: String) {
        self.url = url
        self.original = original
    }

    func finish(name: String?) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            self.name = name
            phase = name == nil ? .failed : .named
            editing = false
        }
        owner?.scheduleDismiss(self)
    }

    func dismiss() {
        // closing mid-typing: Tidy's name still lands, as if you'd never opened the box
        if let p = pendingAuto { pendingAuto = nil; editing = false; p() }
        owner?.dismiss(self)
    }

    /// Finish typing the way Finder does when you click away: what you typed is kept, and an empty
    /// box lets Tidy's name through.
    func resolveEditing() {
        guard editing else { return }
        if !draft.trimmingCharacters(in: .whitespaces).isEmpty, let r = onRename { r(draft) } else { cancelEditing() }
    }

    /// Esc, or Save with nothing typed: back to Tidy's name.
    func cancelEditing() {
        withAnimation(.easeOut(duration: 0.15)) { editing = false }
        if let p = pendingAuto { pendingAuto = nil; p() }
        else if phase != .naming { owner?.scheduleDismiss(self) }
    }

    /// How long the card stays once it has something to say. Short: it's a confirmation, not a window.
    /// Your own name needs no reading; Tidy's gets a moment so you can change it or undo it.
    var holdSeconds: Double {
        switch phase {
        case .naming: return 6
        case .failed: return 2.5
        // long enough to look at it and name it yourself; pointing at it holds it
        case .restored: return 6
        case .named: return userNamed ? 1.8 : (isDocument ? 5 : 4)
        }
    }

    /// The status under the name: what just happened, short enough to never need cutting.
    var doneLine: String {
        if isDocument { return "was \(original)" }
        // dragged straight out of macOS's thumbnail: Tidy kept the copy macOS wouldn't have
        let folder = url.deletingLastPathComponent().lastPathComponent
        if fromDrag { return "Copy kept on \(folder)" }
        // the name above; underneath, the folder the shot is in, by name
        return "Saved to \(folder)"
    }

    /// Saved by Tidy from a drag out of macOS's thumbnail.
    var fromDrag = false
    /// Bumped by each drag out of the card: the Name It Myself pill gives a small nudge.
    var drags = 0

    /// You dragged the picture somewhere. The card stays a moment longer, reminding you it can still
    /// get a name (or showing the one it got).
    func didDrag() {
        drags += 1
        if phase != .naming && !editing { owner?.scheduleDismiss(self) }
    }

    /// "boarding-pass-jfk 2026-11-28.png" (or an older "2026-11-28 boarding-pass-jfk.png")
    /// -> ("boarding-pass-jfk", "2026-11-28")
    var parts: (slug: String, date: String?) {
        guard let n = name else { return (Rules.splitExt(original).stem, nil) }
        let (words, date) = ScreenshotNames.split(stem: Rules.splitExt(n).stem)
        return (words, date)
    }
}

@MainActor
final class Polaroid {
    static let shared = Polaroid()
    private var panel: FloatingPanel?
    private var card: PolaroidCard?
    private var dismissTask: Task<Void, Never>?
    private var resignToken: NSObjectProtocol?
    /// The card that's up is inside the notch (Notch draws it), not in a panel of its own.
    private var inNotch = false

    func present(image url: URL, original: String, preview: NSImage? = nil, isDocument: Bool = false) -> PolaroidCard {
        // a new card while you were typing on the old one: keep what you typed (or Tidy's name)
        if let old = card { old.resolveEditing(); dismiss(old, animated: false) }
        let c = PolaroidCard(url: url, original: original)
        c.owner = self
        c.isDocument = isDocument
        if let img = preview ?? NSImage(contentsOf: url), img.size.height > 0 {
            c.image = img
            c.aspect = max(0.6, min(2.4, img.size.width / img.size.height))
        }
        show(c)
        return c
    }

    // MARK: Undo brings it back

    /// The file Undo just brought back, if the card that's up is showing it (by any of the names it had):
    /// that card takes it back and stays. false: no such card.
    func restore(_ url: URL, line: String, ifShowing paths: Set<String>) -> Bool {
        guard let c = card, !c.waiting, let back = c.onRestored else { return false }
        let now = c.name.map { c.url.deletingLastPathComponent().appendingPathComponent($0).path } ?? c.url.path
        guard paths.contains(c.url.path) || paths.contains(now) else { return false }
        back(url, line)
        return true
    }

    /// A card for a file Undo brought back after its card had gone.
    func showRestored(_ c: PolaroidCard, line: String) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            c.restoredLine = line
            c.phase = .restored
        }
        scheduleDismiss(c)
    }

    // MARK: the card before the file

    private var waitTask: Task<Void, Never>?

    /// Up the moment a screenshot is taken (CaptureSignal), seconds before macOS saves it: a glass
    /// tile in the shot's shape, already "Naming…". The file fills it in when it lands (adoptWaiting).
    func presentWaiting(folder: URL, aspect: CGFloat?) {
        // With macOS's thumbnail off the file can land before the capture is heard: that card is
        // already this shot, picture and all, so it stays.
        if let c = card, !c.waiting, Date().timeIntervalSince(c.shownAt) < 2,
           let taken = ScreenshotNames.captureDate(from: c.original), Date().timeIntervalSince(taken) < 4 { return }
        if let old = card { old.resolveEditing(); dismiss(old, animated: false) }
        let c = PolaroidCard(url: folder.appendingPathComponent("Screenshot"), original: "Screenshot")
        c.owner = self
        c.waiting = true
        if let a = aspect { c.aspect = max(0.6, min(2.4, a)) }
        show(c)
        // nothing landed: a shot copied to the clipboard, or dragged into Finder somewhere else
        expireWaiting(c, after: 9)
    }

    /// The picture, as soon as Tidy has it (a drag out of macOS's thumbnail hands it over early).
    func fillWaiting(with data: Data, name: String) {
        guard let c = card, c.waiting, let img = NSImage(data: data), img.size.height > 0 else { return }
        c.original = name
        withAnimation(.easeOut(duration: 0.25)) {
            c.image = img
            c.aspect = max(0.6, min(2.4, img.size.width / img.size.height))
        }
        fit(c)
        // a drag can take a while; what happens at the drop decides
        expireWaiting(c, after: 60)
    }

    /// The picture for the card, decoded small (the card is at most 264 x 196): a full-screen Retina
    /// PNG decoded whole took a noticeable moment on the main thread. Call it off the main thread.
    nonisolated static func previewImage(_ url: URL) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 900,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary), cg.height > 0 else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// The saved screenshot takes over the card that went up at the capture. nil: no card waiting.
    func adoptWaiting(url: URL, original: String, preview: NSImage? = nil) -> PolaroidCard? {
        guard let c = card, c.waiting else { return nil }
        // a picture from a drag belongs to that shot only
        if c.image != nil, c.original != "Screenshot", c.original != original { return nil }
        waitTask?.cancel()
        c.url = url
        c.original = original
        let img = c.image ?? preview ?? NSImage(contentsOf: url)
        withAnimation(.easeOut(duration: 0.25)) {
            if let img, img.size.height > 0 {
                c.image = img
                c.aspect = max(0.6, min(2.4, img.size.width / img.size.height))
            }
            c.waiting = false
        }
        fit(c)
        return c
    }

    /// The waiting card goes if no file has come for it in time.
    func expireWaiting(after seconds: Double) {
        guard let c = card, c.waiting else { return }
        expireWaiting(c, after: seconds)
    }

    private func expireWaiting(_ c: PolaroidCard, after seconds: Double) {
        waitTask?.cancel()
        waitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.card === c, c.waiting else { return }
            self.dismiss(c)
        }
    }

    /// Panel size follows the picture's shape, pinned at its top-right corner. The panel is never
    /// resized: a fresh one at the new size takes its place. Resizing a SwiftUI window while its
    /// content animated (the picture arriving mid screenshot-drag) looped AppKit's layout until it
    /// threw and Tidy quit, leaving macOS's drag stuck as well.
    private func fit(_ c: PolaroidCard) {
        // in the notch the shape follows the picture by itself, inside a panel that never changes size
        guard !inNotch, let old = panel, card === c, !c.editing else { return }
        let size = RenameCardView.panelSize(aspect: c.aspect)
        let f = old.frame
        guard abs(f.width - size.width) > 0.5 || abs(f.height - size.height) > 0.5 else { return }
        // after this turn's SwiftUI update, never inside it
        DispatchQueue.main.async { [weak self] in
            guard let self, self.card === c, self.panel === old else { return }
            let p = self.makePanel(for: c, size: size)
            p.setFrameOrigin(NSPoint(x: old.frame.maxX - size.width, y: old.frame.maxY - size.height))
            p.orderFrontRegardless()
            old.orderOut(nil)
            self.panel = p
            self.watchResign(p, c)
        }
    }

    /// A card panel at a fixed size: nothing inside it may resize it.
    private func makePanel(for c: PolaroidCard, size: NSSize) -> FloatingPanel {
        let p = FloatingPanel(size: size)
        p.allowsKey = true
        // Below macOS's screenshot thumbnail (which sits at menu level), so even if the two ever
        // meet, the thumbnail stays on top and can be dragged.
        p.level = .floating
        let host = NSHostingView(rootView: RenameCardView(card: c))
        // The panel keeps the size Tidy gives it. Left to SwiftUI, the card's changing content
        // (Naming… -> the name, one line -> two) resized the panel in a loop until AppKit threw and
        // Tidy quit mid screenshot-drag, which also left macOS's drag stuck.
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        p.contentView = host
        return p
    }

    private func watchResign(_ p: NSWindow, _ c: PolaroidCard) {
        // clicking into another app while typing finishes the name instead of leaving it hanging
        if let t = resignToken { NotificationCenter.default.removeObserver(t) }
        resignToken = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: p, queue: .main) { [weak c] _ in
            MainActor.assumeIsolated { c?.resolveEditing() }
        }
    }

    private func show(_ c: PolaroidCard) {
        card = c
        c.shownAt = Date()
        if Notch.shared.enabled {
            panel?.orderOut(nil)
            panel = nil
            inNotch = true
            Notch.shared.showCard(c)
            if let w = Notch.shared.window { watchResign(w, c) }
            c.shown = true
            return
        }
        inNotch = false
        let size = RenameCardView.panelSize(aspect: c.aspect)
        let p = makePanel(for: c, size: size)
        if let screen = NSScreen.main {
            // Top right, under the menu bar, where notifications go. The bottom-right corner belongs
            // to the system thumbnail.
            let vf = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: vf.maxX - size.width - 4, y: vf.maxY - size.height + 6))
        }
        panel?.orderOut(nil)
        panel = p
        watchResign(p, c)
        p.orderFrontRegardless()
        withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) { c.shown = true }
    }

    /// Shows the result for a moment, then goes. Pointing at the card holds it; once the pointer
    /// leaves it goes a beat later, so it never vanishes from under your hand.
    func scheduleDismiss(_ c: PolaroidCard) {
        dismissTask?.cancel()
        let hold = max(c.holdSeconds, panelHold)
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(hold))
            while let self, !Task.isCancelled, self.card === c {
                if self.isHeld(c) {
                    try? await Task.sleep(for: .milliseconds(400))
                    if !self.isHeld(c) { try? await Task.sleep(for: .milliseconds(900)) }
                    continue
                }
                self.dismiss(c)
                return
            }
        }
    }

    /// Typing, or the pointer really on the card. SwiftUI's hover flag alone can stick (and counts the
    /// clear margin around the card), so the pointer's position decides.
    private func isHeld(_ c: PolaroidCard) -> Bool {
        if c.editing { return true }
        if inNotch { return Notch.shared.pointerOnIsland }
        guard c.hovering, let p = panel else { return false }
        let inset = RenameCardView.pad - 10
        return p.frame.insetBy(dx: inset, dy: inset).contains(NSEvent.mouseLocation)
    }

    func dismiss(_ c: PolaroidCard, animated: Bool = true) {
        guard card === c else { return }
        c.onClose?()
        c.onClose = nil
        if let t = resignToken { NotificationCenter.default.removeObserver(t); resignToken = nil }
        let p = panel
        card = nil
        panel = nil
        if inNotch {
            inNotch = false
            // the notch closes it (or the next card takes its place there)
            if animated { Notch.shared.closeCard(c) }
            return
        }
        guard animated else { p?.orderOut(nil); return }
        withAnimation(.easeIn(duration: 0.22)) { c.shown = false }
        Task {
            try? await Task.sleep(for: .milliseconds(260))
            p?.orderOut(nil)
        }
    }

    func beginEditing(_ c: PolaroidCard) {
        // the whole current name, so what you see in the box is exactly the file's name
        c.draft = c.name.map { Rules.splitExt($0).stem } ?? ""
        withAnimation(.easeOut(duration: 0.15)) { c.editing = true }
        if inNotch { Notch.shared.focusForTyping(); return }
        panel?.makeKey()
        NSApp.activate()
    }
}

struct RenameCardView: View {
    @Bindable var card: PolaroidCard
    @FocusState private var fieldFocused: Bool

    static let captionWidth: CGFloat = 264
    static let captionHeight: CGFloat = 70
    static let pad: CGFloat = 20

    /// The picture keeps the file's shape: up to 264 wide and 196 tall.
    static func photoSize(aspect: CGFloat) -> CGSize {
        let maxW: CGFloat = 264, maxH: CGFloat = 196
        return aspect >= maxW / maxH ? CGSize(width: maxW, height: (maxW / aspect).rounded())
                                     : CGSize(width: (maxH * aspect).rounded(), height: maxH)
    }

    static func panelSize(aspect: CGFloat) -> NSSize {
        let p = photoSize(aspect: aspect)
        return NSSize(width: max(p.width, captionWidth) + pad * 2, height: p.height + 8 + captionHeight + pad * 2)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            photo
            caption
        }
        .padding(Self.pad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .offset(x: card.shown ? 0 : 36)
        .opacity(card.shown ? 1 : 0)
        .onHover { card.hovering = $0 }
    }

    private var size: CGSize { Self.photoSize(aspect: card.aspect) }

    private var currentURL: URL {
        card.name.map { card.url.deletingLastPathComponent().appendingPathComponent($0) } ?? card.url
    }

    private var photo: some View {
        ZStack {
            if let img = card.image {
                Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else if card.waiting {
                // the shot is taken, macOS hasn't saved it yet: a glass tile in its shape
                Color.clear
                    .glassBackground(in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        Image(systemName: "camera.viewfinder")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(.secondary)
                            .modifier(Shimmer())
                    }
            } else {
                Color.gray.opacity(0.25)
            }
        }
        .frame(width: size.width, height: size.height)
        .background(card.isDocument ? Color.white : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.5), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.3), radius: 12, y: 5)
        // the picture is the file: drag it into Messages, Slack, a folder, anywhere, named or not.
        // A real file drag, like Finder's (SwiftUI's handed over a promise called "PNG image.png").
        .overlay {
            // nothing to drag until macOS has saved the file
            if !card.waiting {
                FileDrag(url: { currentURL }, image: card.image,
                         onClick: { NSWorkspace.shared.activateFileViewerSelecting([currentURL]) },
                         onDragEnded: { card.didDrag() })
            }
        }
        .overlay(alignment: .topLeading) {
            HStack(spacing: 6) {
                Button { card.dismiss() } label: { CircleGlyph(symbol: "xmark") }
                    .buttonStyle(PressStyle())
                    .help("Close")
                // once you've named it yourself there's nothing left to ask
                if !card.editing && !card.userNamed && !card.waiting {
                    Button { Polaroid.shared.beginEditing(card) } label: { PillGlyph(symbol: "pencil", text: "Name It Myself") }
                        // after a drag: a small hop, the reminder that it can still get your name
                        .keyframeAnimator(initialValue: 1.0, trigger: card.drags) { v, scale in v.scaleEffect(scale, anchor: .leading) } keyframes: { _ in
                            SpringKeyframe(1.12, duration: 0.16)
                            SpringKeyframe(1.0, duration: 0.34, spring: .bouncy)
                        }
                        .buttonStyle(PressStyle())
                        .help(card.phase == .naming ? "Type your own name now. Tidy won't rename it." : "Type your own name for it")
                        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .leading)))
                }
            }
            .offset(x: -10, y: -10)
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 6) {
                if card.phase == .named && card.hovering && !card.editing {
                    Button { card.onUndo?() } label: { CircleGlyph(symbol: "arrow.uturn.backward") }
                        .buttonStyle(PressStyle())
                        .help("Put the old name back")
                        .transition(.opacity)
                }
                // opposite the X: the shot itself to the Trash, right after taking it or once it's been
                // dragged where it was going (the copy already there stays). Undo brings it back.
                if !card.waiting && !card.editing && card.onTrash != nil {
                    Button { card.onTrash?() } label: { CircleGlyph(symbol: "trash") }
                        .buttonStyle(PressStyle())
                        .help("Move to Trash")
                }
            }
            .offset(x: 10, y: -10)
        }
    }

    private var caption: some View {
        HStack(spacing: 10) {
            if card.editing {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        TextField(card.suggestion ?? "Type a name", text: $card.draft)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, weight: .semibold))
                            .focused($fieldFocused)
                            .onAppear { fieldFocused = true }
                            .onSubmit { card.onRename?(card.draft) }
                            .onExitCommand { card.cancelEditing() }
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.08)))
                        Button("Save") { card.onRename?(card.draft) }
                            .buttonStyle(CaptionButtonStyle(prominent: true))
                            .disabled(card.draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    Text(card.phase == .naming && !card.userNamed ? "Return saves \u{00B7} Esc lets Tidy name it" : "Return saves \u{00B7} Esc keeps this name")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else {
                switch card.phase {
                case .naming:
                    ProgressView().controlSize(.small)
                    Text("Naming\u{2026}")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .modifier(Shimmer())
                    Spacer(minLength: 0)
                case .restored:
                    // Undo: the shot is back, under the name macOS gave it, ready to name yourself
                    Image(systemName: card.restoredSymbol)
                        .font(.system(size: 20))
                        .foregroundStyle(.white, Brand.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.restoredLine).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(card.original).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                case .failed:
                    Image(systemName: "checkmark.circle").font(.system(size: 15)).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Kept its name").font(.system(size: 13, weight: .semibold))
                        Text(card.original).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                case .named:
                    // done: a tick, the name, and what happened, then the card goes by itself
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.white, Brand.accent)
                        .symbolEffect(.bounce, value: card.name)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.parts.slug)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentTransition(.opacity)
                        Text(card.doneLine)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(width: Self.captionWidth, height: Self.captionHeight)
        .glassBackground(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
    }
}

/// A small pill button face, beside the X.
struct PillGlyph: View {
    let symbol: String
    let text: String
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold))
            Text(text).font(.system(size: 11.5, weight: .semibold))
        }
        .foregroundStyle(Color.black.opacity(0.72))
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(Capsule().fill(Color(white: 0.96)))
        .overlay(Capsule().strokeBorder(Color.black.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
        .contentShape(Capsule().inset(by: -4))
    }
}

/// A small round button face: the X and Undo on the card.
struct CircleGlyph: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(Color.black.opacity(0.62))
            .frame(width: 24, height: 24)
            .background(Circle().fill(Color(white: 0.96)))
            .overlay(Circle().strokeBorder(Color.black.opacity(0.1), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
            .contentShape(Circle().inset(by: -6))
    }
}

/// Text buttons on the card, drawn by hand so they stay coloured in a panel that never becomes key.
struct CaptionButtonStyle: ButtonStyle {
    var prominent: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(prominent ? Color.white : Brand.accent)
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background(Capsule().fill(prominent ? Brand.accent : Brand.accent.opacity(0.14)))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

/// Plain press feedback; system button styles go grey in a panel that never becomes key.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .brightness(configuration.isPressed ? -0.08 : 0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct Shimmer: ViewModifier {
    @State private var phase: CGFloat = -1
    func body(content: Content) -> some View {
        content
            .overlay {
                GeometryReader { geo in
                    LinearGradient(colors: [.clear, .white.opacity(0.85), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width * 0.6)
                        .offset(x: phase * geo.size.width * 1.6)
                }
                .mask(content)
            }
            .onAppear {
                withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) { phase = 1 }
            }
    }
}

// MARK: - Thumbnails

actor Thumbnails {
    static let shared = Thumbnails()
    private var cache: [String: NSImage] = [:]

    func image(for item: FileItem, size: CGFloat) async -> NSImage {
        let key = "\(item.id)@\(Int(size))"
        if let hit = cache[key] { return hit }
        var img: NSImage
        if item.isDataless {
            img = await MainActor.run { NSWorkspace.shared.icon(forFile: item.url.path) }
        } else {
            let req = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: size, height: size), scale: 2, representationTypes: .all)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) {
                img = rep.nsImage
            } else {
                img = await MainActor.run { NSWorkspace.shared.icon(forFile: item.url.path) }
            }
        }
        cache[key] = img
        return img
    }
}

struct ThumbnailView: View {
    let item: FileItem
    var size: CGFloat = 128
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path)).resizable().aspectRatio(contentMode: .fit).opacity(0.5)
            }
        }
        .task(id: item.id) { image = await Thumbnails.shared.image(for: item, size: size) }
    }
}


/// The card's picture as a real file drag, the way Finder hands files over: a file URL with the
/// file's own name, at once. It's a hard link in a temp folder (no copying, and renaming the original
/// a moment later can't pull it out from under the drop). A click without a drag shows it in Finder.
struct FileDrag: NSViewRepresentable {
    let url: () -> URL
    let image: NSImage?
    var onClick: () -> Void
    var onDragEnded: () -> Void

    func makeNSView(context: Context) -> DragView { let v = DragView(); configure(v); return v }
    func updateNSView(_ v: DragView, context: Context) { configure(v) }
    private func configure(_ v: DragView) {
        v.url = url; v.image = image; v.onClick = onClick; v.onDragEnded = onDragEnded
    }

    final class DragView: NSView, NSDraggingSource {
        var url: (() -> URL)?
        var image: NSImage?
        var onClick: (() -> Void)?
        var onDragEnded: (() -> Void)?
        private var downAt: NSPoint?
        private var dragging = false

        /// When the last drag Tidy started began, until macOS says it ended. macOS can lose a drag
        /// midway ("SendDragIPCMessage failed", and the end never comes); AppKit then refuses every
        /// new drag from Tidy ("A previous drag has not finished") until Tidy quits. A press on a
        /// card while one is still open can only mean that: no drag can be running under the mouse.
        static var openSince: Date?

        /// true: the last drag was lost, so Tidy restarts and brings this file's card back, ready
        /// to drag. Only once a minute (Relaunch), so a Mac that keeps losing drags can't loop.
        @discardableResult
        static func recoverIfStuck(file: URL?) -> Bool {
            guard let s = openSince, Date().timeIntervalSince(s) > 0.5 else { return false }
            openSince = nil
            NSLog("Tidy: the last drag never ended; restarting so the next one can start")
            return Relaunch.now(showingCardFor: file)
        }

        // the card's panel never takes focus; the first click still counts
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        // the plain arrow over the picture, not a hand
        override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

        override func mouseDown(with e: NSEvent) {
            if Self.recoverIfStuck(file: url?()) { return }
            downAt = e.locationInWindow; dragging = false
        }

        override func mouseDragged(with e: NSEvent) {
            guard !dragging, let d = downAt, let src = url?() else { return }
            let p = e.locationInWindow
            guard hypot(p.x - d.x, p.y - d.y) > 3 else { return }
            dragging = true
            let item = NSDraggingItem(pasteboardWriter: Self.handOff(src) as NSURL)
            item.setDraggingFrame(bounds, contents: image ?? NSWorkspace.shared.icon(forFile: src.path))
            let session = beginDraggingSession(with: [item], event: e, source: self)
            session.animatesToStartingPositionsOnCancelOrFail = true
            Self.openSince = Date()
        }

        override func mouseUp(with e: NSEvent) {
            if !dragging, downAt != nil { onClick?() }
            downAt = nil
        }

        func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation {
            c == .outsideApplication ? [.copy] : []
        }

        func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) {
            Self.openSince = nil
            dragging = false
            downAt = nil
            onDragEnded?()
        }

        /// The file under a temp folder with the same name: an APFS clone (instant, no extra space, and
        /// the original stays a file of its own), else a copy. Not a hard link: that left the screenshot
        /// on the Desktop with a second link for a day, and Tidy then couldn't move it.
        static func handOff(_ src: URL) -> URL {
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("TidyDrag-\(UUID().uuidString)", isDirectory: true)
            let dst = dir.appendingPathComponent(src.lastPathComponent)
            guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return src }
            if clonefile(src.path, dst.path, 0) == 0 { return dst }
            return (try? fm.copyItem(at: src, to: dst)) != nil ? dst : src
        }
    }
}

#if TIDY_DEV
// For DevChecks: the card that's up, and the note's button as if clicked.
extension Polaroid {
    var cardForCheck: PolaroidCard? { card }
}

extension HUD {
    func clickActionForCheck() {
        // the note may be in the notch
        if Notch.shared.model.mode == .note, let run = Notch.shared.model.noteRun {
            Notch.shared.closeNote()
            run()
            return
        }
        guard let run = model.undo else { return }
        run()
        hide()
    }
}
#endif
