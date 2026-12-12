import AppKit
import QuickLookThumbnailing
import SwiftUI
import TidyCore

/// The camera housing's outline, grown: flat along the screen's top edge, top corners flaring out
/// the way the housing's own do, round bottom corners.
struct NotchShape: Shape {
    var top: CGFloat
    var bottom: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(top, bottom) }
        set { top = newValue.first; bottom = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        let t = max(0, min(top, r.height / 2, r.width / 4))
        let b = max(0, min(bottom, r.height - t, r.width / 2 - t))
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t), control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + t + b, y: r.maxY), control: CGPoint(x: r.minX + t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - b), control: CGPoint(x: r.maxX - t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - t, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// Everything Tidy shows in the notch: one black shape that grows out of the camera housing, with
/// one thing inside it at a time.
struct IslandView: View {
    @Bindable var model: NotchModel

    /// One thing leaves before the next arrives, so two are never seen through each other.
    static let swap = AnyTransition.asymmetric(
        insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.16)),
        removal: .opacity.animation(.easeIn(duration: 0.09)))

    var body: some View {
        let size = Island.size(model)
        let header = Island.header(model)
        let open = model.mode != .closed
        let shape = NotchShape(top: open ? Island.flare : 6, bottom: open ? 22 : 10)
        ZStack(alignment: .top) {
            shape
                .fill(Color.black)
                .frame(width: size.width + 2 * Island.flare, height: size.height)
                .shadow(color: .black.opacity(open ? 0.3 : 0), radius: 12, y: 5)
            if open {
                // the arrow over the whole shape, whatever the app underneath was showing
                ArrowCursorArea()
                    .frame(width: size.width + 2 * Island.flare, height: size.height)
                    .allowsHitTesting(false)
            }
            content
                .frame(width: size.width, height: max(0, size.height - header), alignment: .top)
                .padding(.top, header)
                .frame(width: size.width + 2 * Island.flare, height: size.height, alignment: .top)
                .clipShape(shape)
            if model.mode == .peek {
                // the whole shape takes the drop
                DropCatcher()
                    .frame(width: size.width + 2 * Island.flare, height: size.height)
            }
        }
        .scaleEffect(model.targeted ? 1.05 : 1, anchor: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
        .animation(.spring(response: 0.4, dampingFraction: 0.82), value: model.card?.aspect)
        .animation(.spring(response: 0.4, dampingFraction: 0.82), value: model.card?.editing)
    }

    @ViewBuilder private var content: some View {
        switch model.mode {
        case .closed:
            Color.clear
        case .peek:
            line(mood: model.mood, symbol: "tray.and.arrow.down", title: "Drop to tidy", detail: "Named and put in its folder")
                .transition(Self.swap)
        case .working:
            line(mood: model.mood, symbol: "tray.and.arrow.down", title: model.workingText, detail: nil)
                .transition(Self.swap)
        case .note:
            NoteRow(model: model).transition(Self.swap)
        case .ask:
            AskView(model: model).transition(Self.swap)
        case .card:
            if let c = model.card {
                NotchCardView(card: c, showCharacter: model.showCharacter, freeze: model.freeze).transition(Self.swap)
            }
        case .recents:
            if model.recents.isEmpty {
                line(mood: .sleep, symbol: "checkmark", title: "All tidy", detail: "Nothing put away yet")
                    .transition(Self.swap)
            } else {
                RecentsRow(model: model).transition(Self.swap)
            }
        }
    }

    /// The character (or a symbol, with the character off) beside a line or two.
    private func line(mood: GuyMood, symbol: String, title: String, detail: String?) -> some View {
        HStack(spacing: 12) {
            Face(model: model, mood: mood, symbol: symbol, width: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                if let detail {
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                }
            }
            .fixedSize()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 4)
    }
}

/// Tidy's character, or the plain symbol when the character is switched off.
struct Face: View {
    let model: NotchModel
    var mood: GuyMood
    var symbol: String
    var width: CGFloat

    var body: some View {
        if model.showCharacter {
            TidyGuy(mood: mood, width: width, at: model.freeze)
        } else {
            Image(systemName: symbol)
                .font(.system(size: width * 0.5, weight: .semibold))
                .foregroundStyle(Brand.accent)
                .frame(width: width, height: width)
        }
    }
}

// MARK: - A note

struct NoteRow: View {
    @Bindable var model: NotchModel

    var body: some View {
        HStack(spacing: 0) {
            Face(model: model, mood: model.mood, symbol: model.noteSymbol, width: 30)
                .frame(width: 30)
                .padding(.trailing, 10)
            if let file = model.noteFile {
                // the file itself: drag it straight out, click to see it in Finder
                FileThumb(url: file, size: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay {
                        FileDrag(url: { file }, image: nil,
                                 onClick: { NSWorkspace.shared.activateFileViewerSelecting([file]) }, onDragEnded: {})
                    }
                    .help("Drag it anywhere, or click to see it in Finder")
                    .padding(.trailing, 9)
            }
            Text(model.noteText)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if Island.noteHasAction(model), let run = model.noteRun {
                Button(model.noteAction) {
                    // the note goes first: what the button does may bring up a note of its own
                    Notch.shared.closeNote()
                    run()
                }
                .buttonStyle(IslandButtonStyle(prominent: true))
                .fixedSize()
                .padding(.leading, 12)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, Island.noteHasAction(model) ? 9 : 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 5)
        .contentShape(Rectangle())
        .onTapGesture {
            guard let t = model.noteTap else { return }
            Notch.shared.closeNote()
            t()
        }
    }
}

// MARK: - A question

struct AskView: View {
    @Bindable var model: NotchModel

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Face(model: model, mood: model.mood, symbol: "tray.and.arrow.down", width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.askText).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(model.askDetail).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Not Now") { model.askLater?() }.buttonStyle(IslandButtonStyle(prominent: false))
                Button(model.askPrimary) { model.askRun?() }.buttonStyle(IslandButtonStyle(prominent: true))
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 6)
    }
}

/// Buttons on black, drawn by hand so they keep their colour in a panel that never becomes key.
struct IslandButtonStyle: ButtonStyle {
    var prominent: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(Capsule().fill(prominent ? Brand.accent : Color.white.opacity(0.16)))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

// MARK: - Recent files

struct RecentsRow: View {
    @Bindable var model: NotchModel

    private var more: Bool { model.recents.count > Island.tilesShown }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                if model.showCharacter {
                    TidyGuy(mood: model.mood, width: 30, at: model.freeze)
                        .frame(width: 44, height: 56)
                }
                if more {
                    // more than fit: the row scrolls sideways, and fades out where it carries on
                    ScrollView(.horizontal, showsIndicators: false) { tiles }
                        .frame(width: Island.recentsWindow(model.recents.count), height: 96, alignment: .topLeading)
                        .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.88), .init(color: .clear, location: 0.99)],
                                             startPoint: .leading, endPoint: .trailing))
                } else {
                    tiles
                }
            }
            .frame(height: 96, alignment: .top)
            if !model.folders.isEmpty {
                HStack(spacing: Island.chipGap) {
                    ForEach(model.folders, id: \.path) { NotchFolder(url: $0) }
                }
                .padding(.top, 4)
            }
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var tiles: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(model.recents, id: \.path) { url in
                VStack(spacing: 6) {
                    FileThumb(url: url, size: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay {
                            FileDrag(url: { url }, image: nil,
                                     onClick: { NSWorkspace.shared.activateFileViewerSelecting([url]) }, onDragEnded: {})
                        }
                    // a long name breaks before its extension, never inside it
                    Text(url.pathExtension.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent + "\u{200B}." + url.pathExtension)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .frame(width: Island.tile - 10, height: 28, alignment: .top)
                }
                .frame(width: Island.tile)
                .help(url.lastPathComponent)
            }
        }
    }
}

/// One of the folders Tidy uses most: its name and where it is. A click opens it in Finder.
struct NotchFolder: View {
    let url: URL
    @State private var over = false

    var body: some View {
        Button {
            NSWorkspace.shared.open(url)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: Category.fromFolderName(url.lastPathComponent)?.symbol ?? "folder")
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 0) {
                    Text(url.lastPathComponent)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(url.deletingLastPathComponent().lastPathComponent)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 9)
            .padding(.trailing, 7)
            .frame(width: Island.chip.width, height: Island.chip.height)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(over ? 0.2 : 0.12)))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .onHover { over = $0 }
        .help("Open \(url.lastPathComponent) in Finder")
    }
}

/// A mouse wheel only turns up and down, and the recent files run sideways: over the notch its
/// turn is passed on as a sideways one. A trackpad already scrolls both ways and is left alone.
@MainActor
enum WheelTurn {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
            guard e.window is NotchPanel, !e.hasPreciseScrollingDeltas, e.scrollingDeltaX == 0, e.scrollingDeltaY != 0,
                  let c = e.cgEvent?.copy() else { return e }
            for (v, h) in [(CGEventField.scrollWheelEventDeltaAxis1, CGEventField.scrollWheelEventDeltaAxis2),
                           (.scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2)] {
                c.setIntegerValueField(h, value: c.getIntegerValueField(v))
                c.setIntegerValueField(v, value: 0)
            }
            c.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: c.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1))
            c.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
            return NSEvent(cgEvent: c) ?? e
        }
    }
}

/// A file's picture: its Quick Look thumbnail, or its icon until that's ready (and for files that
/// live only in iCloud, which a thumbnail would download).
struct FileThumb: View {
    let url: URL
    var size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            guard !TidyCore.Scanner.isDataless(url) else { return }
            let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: 2, representationTypes: .all)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { image = rep.nsImage }
        }
    }
}

// MARK: - The card

/// The naming card inside the notch: the file itself with its new name underneath. The same card
/// as the one that sat top right (same model, same buttons), drawn on black.
struct NotchCardView: View {
    @Bindable var card: PolaroidCard
    var showCharacter: Bool
    var freeze: Double?
    @FocusState private var fieldFocused: Bool

    private var photoSize: CGSize { Island.cardPhoto(aspect: card.aspect) }

    private var currentURL: URL {
        card.name.map { card.url.deletingLastPathComponent().appendingPathComponent($0) } ?? card.url
    }

    var body: some View {
        VStack(spacing: 6) {
            photo
            caption
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onHover { card.hovering = $0 }
    }

    private var photo: some View {
        ZStack {
            if let img = card.image {
                Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else if card.waiting {
                // the shot is taken, macOS hasn't saved it yet: a tile in its shape
                Color.white.opacity(0.09)
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(.white.opacity(0.5))
                    .modifier(Shimmer())
            } else {
                Color.white.opacity(0.09)
            }
        }
        .frame(width: photoSize.width, height: photoSize.height)
        .background(card.isDocument ? Color.white : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
        // the picture is the file: drag it anywhere, named or not; a click shows it in Finder
        .overlay {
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
                if !card.editing && !card.userNamed && !card.waiting {
                    Button { Polaroid.shared.beginEditing(card) } label: {
                        // a tall, narrow picture has no room for the words
                        if photoSize.width >= 220 { PillGlyph(symbol: "pencil", text: "Name It Myself") } else { CircleGlyph(symbol: "pencil") }
                    }
                        .keyframeAnimator(initialValue: 1.0, trigger: card.drags) { v, scale in v.scaleEffect(scale, anchor: .leading) } keyframes: { _ in
                            SpringKeyframe(1.12, duration: 0.16)
                            SpringKeyframe(1.0, duration: 0.34, spring: .bouncy)
                        }
                        .buttonStyle(PressStyle())
                        .help(card.phase == .naming ? "Type your own name now. Tidy won't rename it." : "Type your own name for it")
                        .transition(.opacity)
                }
            }
            .padding(7)
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 6) {
                if card.phase == .named && card.hovering && !card.editing {
                    Button { card.onUndo?() } label: { CircleGlyph(symbol: "arrow.uturn.backward") }
                        .buttonStyle(PressStyle())
                        .help("Put the old name back")
                        .transition(.opacity)
                }
                if !card.waiting && !card.editing && card.onTrash != nil {
                    Button { card.onTrash?() } label: { CircleGlyph(symbol: "trash") }
                        .buttonStyle(PressStyle())
                        .help("Move to Trash")
                }
            }
            .padding(7)
        }
    }

    private var mood: GuyMood {
        switch card.phase {
        case .naming: return .think
        case .named: return .happy
        case .failed, .restored: return .idle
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
                            .foregroundStyle(.white)
                            .focused($fieldFocused)
                            .onAppear { fieldFocused = true }
                            .onSubmit { card.onRename?(card.draft) }
                            .onExitCommand { card.cancelEditing() }
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.14)))
                        Button("Save") { card.onRename?(card.draft) }
                            .buttonStyle(IslandButtonStyle(prominent: true))
                            .disabled(card.draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    Text(card.phase == .naming && !card.userNamed ? "Return saves \u{00B7} Esc lets Tidy name it" : "Return saves \u{00B7} Esc keeps this name")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            } else {
                if showCharacter {
                    TidyGuy(mood: mood, width: 30, at: freeze).frame(width: 30)
                } else {
                    switch card.phase {
                    case .naming: ProgressView().controlSize(.small).frame(width: 30)
                    case .named: Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(.white, Brand.accent).frame(width: 30)
                    case .failed: Image(systemName: "checkmark.circle").font(.system(size: 17)).foregroundStyle(.white.opacity(0.6)).frame(width: 30)
                    case .restored: Image(systemName: card.restoredSymbol).font(.system(size: 20)).foregroundStyle(.white, Brand.accent).frame(width: 30)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    switch card.phase {
                    case .naming:
                        Text("Naming\u{2026}").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.7)).modifier(Shimmer())
                    case .restored:
                        Text(card.restoredLine).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                        second(card.original)
                    case .failed:
                        Text("Kept its name").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                        second(card.original)
                    case .named:
                        Text(card.parts.slug)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentTransition(.opacity)
                        second(card.doneLine)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 4)
        .frame(width: 280, height: 52)
    }

    private func second(_ s: String) -> some View {
        Text(s).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1).truncationMode(.middle)
    }
}

// MARK: - Taking a drop

/// The drop target over the shape while a file is dragged near: file URLs from Finder, and file
/// promises from apps (a picture out of a browser, an attachment out of Mail).
struct DropCatcher: NSViewRepresentable {
    func makeNSView(context: Context) -> CatchView { CatchView() }
    func updateNSView(_ v: CatchView, context: Context) {}

    final class CatchView: NSView {
        override init(frame: NSRect) {
            super.init(frame: frame)
            registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        }
        required init?(coder: NSCoder) { fatalError() }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            Notch.shared.dropTargeted(true)
            NSCursor.arrow.set()
            return sender.draggingSourceOperationMask.contains(.generic) ? .generic : .copy
        }
        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            NSCursor.arrow.set()
            return sender.draggingSourceOperationMask.contains(.generic) ? .generic : .copy
        }
        override func draggingExited(_ sender: NSDraggingInfo?) { Notch.shared.dropTargeted(false) }
        override func draggingEnded(_ sender: NSDraggingInfo) { Notch.shared.dropTargeted(false) }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { Notch.shared.drop(sender) }
    }
}

// MARK: - The pointer

/// The notch panel never takes focus, so macOS leaves the pointer as the app underneath last set it:
/// over a text box that's the I-beam, and it stayed an I-beam over Tidy's buttons and pictures.
/// This keeps it the arrow anywhere on the shape, and while something is dragged over it.
struct ArrowCursorArea: NSViewRepresentable {
    func makeNSView(context: Context) -> ArrowView { ArrowView() }
    func updateNSView(_ v: ArrowView, context: Context) {}

    final class ArrowView: NSView {
        private var area: NSTrackingArea?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let a = area { removeTrackingArea(a) }
            let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self)
            addTrackingArea(a)
            area = a
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            BackgroundCursor.allow()
            // already under the pointer when the shape opened
            if let w = window, bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil)) { NSCursor.arrow.set() }
        }

        override func mouseEntered(with event: NSEvent) { NSCursor.arrow.set() }
        override func mouseMoved(with event: NSEvent) { NSCursor.arrow.set() }
        override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
    }
}

/// An app that isn't in front can't normally change the pointer. macOS has a per-app switch for
/// panels like this one; it has no public name, so it's looked up at run time and skipped if a
/// future macOS drops it (the pointer then stays as the app underneath set it, as before).
enum BackgroundCursor {
    private static let once: Void = {
        typealias Connection = @convention(c) () -> Int32
        typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        guard let handle = dlopen(nil, RTLD_NOW),
              let conn = dlsym(handle, "_CGSDefaultConnection"),
              let set = dlsym(handle, "CGSSetConnectionProperty") else { return }
        let c = unsafeBitCast(conn, to: Connection.self)()
        _ = unsafeBitCast(set, to: SetProperty.self)(c, c, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }()

    static func allow() { _ = once }
}

// MARK: - Resting beside the notch

/// Tidy's mark beside the camera housing, there all the time: the housing's black, a little wider
/// on the left, with the mark in the extra room. It's still except for its pop, which it does every
/// so often and when you point at it; the drawing only runs for that moment.
struct RestView: View {
    let notch: CGSize
    @State private var popping = false
    @State private var round = 0

    var body: some View {
        ZStack(alignment: .leading) {
            NotchShape(top: 6, bottom: 10)
                .fill(Color.black)
            TidyGuy(mood: .happy, width: 17, at: popping ? nil : 5)
                .id(round)
                .frame(width: Island.wing - 6, height: notch.height)
                .offset(x: 9, y: 1)
            ArrowCursorArea()
        }
        .frame(width: notch.width + Island.wing + 6, height: notch.height)
        .onHover { if $0 { pop() } }
        .task {
            // a first pop as it arrives, then one every so often
            try? await Task.sleep(for: .seconds(0.6))
            while !Task.isCancelled {
                pop()
                try? await Task.sleep(for: .seconds(11))
            }
        }
    }

    private func pop() {
        guard !popping else { return }
        round += 1
        popping = true
        Task {
            try? await Task.sleep(for: .seconds(TidyGuy.popLength + 0.15))
            popping = false
        }
    }
}
