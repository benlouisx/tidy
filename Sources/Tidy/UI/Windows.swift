import AppKit
import SwiftUI
import TidyCore

/// Plain AppKit windows hosting SwiftUI, so Tidy can open them from the menu bar, a keyboard shortcut or launch flags.
@MainActor
final class WindowManager: NSObject, NSWindowDelegate {
    static let shared = WindowManager()
    private var cleanup: NSWindow?
    private(set) var session: CleanupSession?
    private var welcome: NSWindow?
    private var settings: NSWindow?
    private var notes: NSWindow?
    private var storage: NSWindow?
    private(set) var notesSession: NotesSession?

    func showCleanup(root: URL) {
        if let w = cleanup, let s = session, s.root.standardizedFileURL == root.standardizedFileURL {
            front(w); return
        }
        let s = CleanupSession(root: root)
        session = s
        let host = NSHostingController(rootView: CleanupWindow(session: s).environment(AppModel.shared))
        host.sceneBridgingOptions = [.all]
        // The window keeps its own size. Letting SwiftUI size it to the content (the default) put this
        // full-size-content window with a toolbar into a resize loop: each resize moved the safe area,
        // which re-ran the layout, until AppKit threw and Tidy quit.
        host.sizingOptions = []
        let w: NSWindow
        if let existing = cleanup {
            w = existing
            let frame = w.frame
            w.contentViewController = host
            w.setFrame(frame, display: true)
        } else {
            w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.toolbar = NSToolbar(identifier: "TidyCleanup")
            w.toolbarStyle = .unified
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.minSize = NSSize(width: 860, height: 600)
            w.setContentSize(NSSize(width: 1120, height: 760))
            w.center()
            w.setFrameAutosaveName("TidyCleanup")
            cleanup = w
        }
        front(w)
        s.scan()
    }

    func closeCleanup() { cleanup?.performClose(nil) }

    /// Tidy's window steps off the Desktop while the Desktop is being tidied, then comes back.
    /// Returns whether there was a window to move.
    @discardableResult func stepAside() -> Bool {
        guard let w = cleanup, w.isVisible else { return false }
        w.orderOut(nil)
        return true
    }
    func comeBack() { if let w = cleanup { front(w) } }

    var hasCleanupWindow: Bool { cleanup?.isVisible == true }

    func showWelcome() {
        if let w = welcome { front(w); return }
        let host = NSHostingController(rootView: WelcomeView().environment(AppModel.shared).tidyPointer())
        host.sizingOptions = [.preferredContentSize]   // sized once to fit, never re-measured into a loop
        let w = NSWindow(contentViewController: host)
        w.styleMask = [.titled, .closable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        welcome = w
        front(w)
    }

    func closeWelcome() { welcome?.performClose(nil) }

    func showNotes() {
        if let w = notes { front(w); return }
        let s = NotesSession()
        notesSession = s
        let host = NSHostingController(rootView: NotesWindow(session: s))
        host.sceneBridgingOptions = [.all]
        host.sizingOptions = []   // same loop risk as the cleanup window; it keeps its own size
        let w = NSWindow(contentViewController: host)
        w.title = "Notes"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.toolbar = NSToolbar(identifier: "TidyNotes")
        w.toolbarStyle = .unified
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.minSize = NSSize(width: 860, height: 600)
        w.setContentSize(NSSize(width: 1060, height: 720))
        w.center()
        w.setFrameAutosaveName("TidyNotes")
        notes = w
        front(w)
    }

    func closeNotes() { notes?.performClose(nil) }

    /// Tidy Storage: what Tidy can clear safely, sent to the Trash in one go.
    func showStorage() {
        if let w = storage { front(w); return }
        let host = NSHostingController(rootView: StorageView(session: StorageSession()).environment(AppModel.shared).tidyPointer())
        host.sizingOptions = []   // a fixed window; content never resizes it (sizing to content can loop AppKit's layout)
        let w = NSWindow(contentViewController: host)
        w.title = "Tidy Storage"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.setContentSize(NSSize(width: 660, height: 700))
        w.minSize = NSSize(width: 600, height: 560)
        w.center()
        storage = w
        front(w)
    }

    func closeStorage() { storage?.performClose(nil) }

    func showSettings() {
        if let w = settings { front(w); return }
        let host = NSHostingController(rootView: SettingsView().environment(AppModel.shared).tidyPointer())
        host.sizingOptions = [.preferredContentSize]   // sized once to fit, never re-measured into a loop
        let w = NSWindow(contentViewController: host)
        w.title = "Tidy Settings"
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        settings = w
        front(w)
    }

    private func front(_ w: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ n: Notification) {
        guard let w = n.object as? NSWindow else { return }
        if w === cleanup {
            session = nil; cleanup = nil
            // closed without sorting: look again, and ask from the Dock if a lot is waiting (once a day)
            Task { try? await Task.sleep(for: .seconds(2)); AppModel.shared.refreshSummary(force: true) }
        }
        if w === welcome { welcome = nil; AppModel.shared.hasOnboarded = true }
        if w === settings { settings = nil }
        if w === storage { storage = nil }
        if w === notes { notes = nil; notesSession = nil }
    }
}

// MARK: - Welcome

struct WelcomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                AppIconView().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Welcome to Tidy").font(.system(size: 26, weight: .bold))
                    Text("Keeps your Mac in order on its own, and clears what's piled up in one click.")
                        .font(.system(size: 14)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("On its own").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                VStack(spacing: 0) {
                    WelcomeRow(symbol: "camera.viewfinder", title: "Name screenshots",
                               detail: "\u{201C}Screenshot at 9.41.12\u{201D} becomes \u{201C}boarding-pass-jfk\u{201D}, from what's in it.") {
                        Toggle("Name screenshots", isOn: $model.nameScreenshots).toggleStyle(.switch).labelsHidden()
                    }
                    Divider().padding(.leading, 52)
                    WelcomeRow(symbol: "doc.text.magnifyingglass", title: "Rename downloads",
                               detail: "\u{201C}IMG_2775\u{201D} or \u{201C}document (3)\u{201D} get real names. Good names are left alone.") {
                        Toggle("Rename downloads", isOn: $model.renameDownloads).toggleStyle(.switch).labelsHidden()
                    }
                    Divider().padding(.leading, 52)
                    WelcomeRow(symbol: "tray.and.arrow.down", title: "Sort new downloads",
                               detail: "New downloads go into folders by kind.") {
                        Toggle("Sort new downloads", isOn: $model.sortDownloads).toggleStyle(.switch).labelsHidden()
                    }
                    Divider().padding(.leading, 52)
                    WelcomeRow(symbol: "menubar.dock.rectangle", title: "Tidy Desktop",
                               detail: "Screenshots and recordings go into folders after a day on the Desktop.") {
                        Toggle("Tidy Desktop", isOn: $model.tidyDesktop).toggleStyle(.switch).labelsHidden()
                    }
                }
                .padding(.horizontal, 16)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.045)))
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("When you want").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                VStack(spacing: 0) {
                    WelcomeRow(symbol: "sparkles", title: "Tidy a folder",
                               detail: "One button clears what you don't need and puts the rest into folders.") {
                        EmptyView()
                    }
                    Divider().padding(.leading, 52)
                    WelcomeRow(symbol: "macwindow.on.rectangle", title: "Merge Finder windows",
                               detail: "All your Finder windows become one, with a tab per folder.") {
                        Text("\u{2318}T").font(.system(size: 13).monospaced()).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.07)))
                    }
                }
                .padding(.horizontal, 16)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.045)))
            }

            HStack(spacing: 8) {
                Image(systemName: "lock.shield").foregroundStyle(.secondary)
                Text("Everything runs on this Mac. Nothing is deleted, and everything can be undone.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }

            HStack {
                Button("Not Now") { WindowManager.shared.closeWelcome() }
                    .glassButton()
                    .controlSize(.large)
                Spacer()
                Button("Tidy Downloads") {
                    WindowManager.shared.closeWelcome()
                    model.openCleanup(model.env.downloads)
                }
                .glassProminentButton()
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 560)
    }
}

struct WelcomeRow<Accessory: View>: View {
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Brand.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            accessory()
        }
        .padding(.vertical, 13)
    }
}

struct AppIconView: View {
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage ?? NSImage())
            .resizable()
            .interpolation(.high)
    }
}

// MARK: - Settings

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var openAtLogin = false
    @State private var autoUpdates = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Name screenshots", isOn: $model.nameScreenshots)
                Toggle("Rename downloads", isOn: $model.renameDownloads)
                Toggle("Sort new downloads", isOn: $model.sortDownloads)
                Toggle("Tidy Desktop", isOn: $model.tidyDesktop)
                if model.sortDownloads {
                    Picker("Sort after", selection: $model.sortDelay) {
                        Text("10 seconds").tag(10.0)
                        Text("30 seconds").tag(30.0)
                        Text("1 minute").tag(60.0)
                        Text("5 minutes").tag(300.0)
                    }
                }
            } header: {
                Text("Automatically")
            } footer: {
                Text("Names come from what's in each file, read on this Mac. Only names that say nothing (IMG_2775, document (3)) are replaced. \(Namer.modelStatus).")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Show a card when something is renamed", isOn: $model.showNamingCard)
                    .disabled(!model.nameScreenshots && !model.renameDownloads)
            } header: {
                Text("Notifications")
            } footer: {
                Text("The card shows the file with its new name: Name It Myself to change it, X to close. Off: a small notice with Undo.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Show Tidy in the notch", isOn: $model.showInNotch)
                Toggle("Keep the Tidy logo beside the notch", isOn: $model.notchRest)
                    .disabled(!model.showInNotch)
                Toggle("Show the moving logo in cards and notices", isOn: $model.notchCharacter)
                    .disabled(!model.showInNotch)
                Toggle("Show recent files and folders when I point at the notch", isOn: $model.notchRecents)
                    .disabled(!model.showInNotch)
            } header: {
                Text("Notch")
            } footer: {
                Text("Cards and notices come out of the notch, or the top middle of a screen without one. Drag a file from the Desktop or Downloads up to it and Tidy names it and puts it in its folder. Off: cards and notices show top right.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Show screenshots right away", isOn: $model.showShotsRightAway)
                    .disabled(!model.nameScreenshots || !model.showNamingCard)
            } header: {
                Text("Screenshots")
            } footer: {
                Text("The card shows each screenshot the moment you take it, in place of macOS's thumbnail in the corner (which holds a shot about 5 seconds before saving it). Drag the picture anywhere, click it to see the file. Off: macOS's thumbnail comes back.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Section("Folders") {
                LabeledContent("Downloads", value: Self.short(model.env.downloads))
                LabeledContent("Screenshots", value: Self.short(model.env.screenshots))
            }
            Section {
                LabeledContent("Merge Finder windows", value: "\u{2318}T")
                LabeledContent("Accessibility") {
                    if AXIsProcessTrusted() {
                        Text("Allowed").foregroundStyle(.secondary)
                    } else {
                        Button("Allow\u{2026}") { model.finderWindows.askForAccessibility() }
                    }
                }
            } header: {
                Text("Finder windows")
            } footer: {
                Text("Merging presses Finder's own Window \u{203A} Merge All Windows, so Tidy needs Accessibility once.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Open at login", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { _, v in if v != model.launchAtLogin { model.launchAtLogin = v } }
                Button("Show Undo History in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([model.history.file])
                }
            }
            if Updates.shared.available {
                Section {
                    Toggle("Check for updates automatically", isOn: $autoUpdates)
                        .onChange(of: autoUpdates) { _, v in if v != Updates.shared.automatic { Updates.shared.automatic = v } }
                } header: {
                    Text("Updates")
                } footer: {
                    Text("Once a day Tidy asks tidy.here whether there's a new version, sending only its version number. Updates download from GitHub and are checked against Tidy's signature before they install.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { openAtLogin = model.launchAtLogin; autoUpdates = Updates.shared.automatic }
    }

    /// "/Users/you/Downloads" -> "~/Downloads"
    static func short(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let p = url.path(percentEncoded: false)
        return p.hasPrefix(home) ? "~" + p.dropFirst(home.count) : p
    }
}

// MARK: - Debug: panels in a normal window

/// `--preview-panels <image>` shows the menu, the toast and a named polaroid side by side in an ordinary
/// window, so they can be checked and captured like any window (floating panels can't always be).
@MainActor
enum PanelPreview {
    static var window: NSWindow?

    static func show(image: URL) {
        let toast = ToastModel()
        toast.symbol = "doc.text"
        toast.text = "lease-signed.pdf \u{2192} Documents"
        toast.undo = {}
        toast.visible = true
        let card = PolaroidCard(url: image, original: "Screenshot 2026-11-28 at 2.01.44 AM.png")
        if let img = NSImage(contentsOf: image), img.size.height > 0 {
            card.image = img
            card.aspect = max(0.6, min(2.4, img.size.width / img.size.height))
        }
        card.name = "2026-11-28 weekly-sync-summary.png"
        card.phase = .named
        card.shown = true
        card.hovering = true
        let naming = PolaroidCard(url: image, original: "Screenshot 2026-11-28 at 2.03.10 AM.png")
        naming.image = card.image
        naming.aspect = card.aspect
        naming.shown = true
        let doc = PolaroidCard(url: image, original: "download (2).pdf")
        doc.isDocument = true
        doc.image = card.image
        doc.aspect = card.aspect
        doc.name = "stripe-invoice-1043-nov-2026.pdf"
        doc.phase = .named
        doc.shown = true
        let typing = PolaroidCard(url: image, original: "Screenshot 2026-11-28 at 2.05.51 AM.png")
        typing.image = card.image
        typing.aspect = card.aspect
        typing.shown = true
        typing.editing = true
        typing.suggestion = "weekly-sync-summary"
        func sized(_ c: PolaroidCard) -> some View {
            let s = RenameCardView.panelSize(aspect: c.aspect)
            return RenameCardView(card: c).frame(width: s.width, height: s.height)
        }

        let root = HStack(alignment: .top, spacing: 28) {
            MenuContent()
                .background(RoundedRectangle(cornerRadius: 16).fill(.regularMaterial))
            VStack(alignment: .leading, spacing: 24) {
                ToastView(model: toast)
                HStack(alignment: .top, spacing: 0) {
                    sized(naming)
                    sized(typing)
                    sized(card)
                    sized(doc)
                }
            }
        }
        .padding(30)
        .environment(AppModel.shared)

        let host = NSHostingController(rootView: root)
        let w = NSWindow(contentViewController: host)
        w.title = "Tidy panels"
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.center()
        window = w
        NSApp.setActivationPolicy(.regular)
        w.makeKeyAndOrderFront(nil)
        let args = Dev.args
        if let i = args.firstIndex(of: "--save"), i + 1 < args.count {
            let out = URL(fileURLWithPath: args[i + 1])
            Task {
                try? await Task.sleep(for: .seconds(2))
                save(w, to: out)
            }
        }
    }

    /// Writes what the window's content draws to a PNG (materials render flat).
    static func save(_ w: NSWindow, to url: URL) {
        guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
