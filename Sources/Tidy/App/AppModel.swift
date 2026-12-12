import AppKit
import Observation
import ServiceManagement
import SwiftUI
import TidyCore

/// Paths and switches. Environment variables point Tidy at fake folders for tests and demos,
/// so a test run never touches the real Downloads, Desktop or Trash.
struct Env {
    let downloads: URL
    let desktop: URL
    let screenshots: URL
    let appDirs: [URL]?
    let trasher: Trasher
    let supportDir: URL
    let defaults: UserDefaults
    let isTest: Bool

    static func load() -> Env {
        let e = Dev.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        func path(_ key: String) -> URL? { e[key].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) } }
        let isTest = e["TIDY_SUPPORT"] != nil
        let shotsPref = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
        let shots = path("TIDY_SCREENSHOTS")
            ?? shotsPref.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
                .flatMap { (try? Safety.checkRoot($0)) != nil ? $0 : nil }
            ?? home.appendingPathComponent("Desktop", isDirectory: true)
        return Env(
            downloads: path("TIDY_DOWNLOADS") ?? home.appendingPathComponent("Downloads", isDirectory: true),
            desktop: path("TIDY_DESKTOP") ?? home.appendingPathComponent("Desktop", isDirectory: true),
            screenshots: shots,
            appDirs: path("TIDY_APPS").map { [$0] },
            trasher: path("TIDY_TRASH").map { FolderTrasher(dir: $0) } ?? SystemTrasher(),
            supportDir: path("TIDY_SUPPORT") ?? History.defaultDirectory(),
            defaults: isTest ? (UserDefaults(suiteName: "here.tidy.mac.test") ?? .standard) : .standard,
            isTest: isTest)
    }
}

enum MenuSummary: Equatable {
    case checking
    case ready(bytes: Int64, files: Int, sortable: Int)
    case unavailable(String)
}

@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    let env = Env.load()
    let history: History
    let finderWindows = FinderWindowsModel()
    var recent: [Run] = []
    var summary: MenuSummary = .checking
    var lastSummaryAt: Date?
    var lastFrontApp: String?

    var sortDownloads: Bool {
        didSet { env.defaults.set(sortDownloads, forKey: "sortDownloads"); applySwitches() }
    }
    var nameScreenshots: Bool {
        didSet { env.defaults.set(nameScreenshots, forKey: "nameScreenshots"); applySwitches() }
    }
    /// Screenshots and recordings that have sat on the Desktop a day go into folders there.
    var tidyDesktop: Bool {
        didSet { env.defaults.set(tidyDesktop, forKey: "tidyDesktop"); applySwitches() }
    }
    /// Gives new downloads with names that say nothing (IMG_2775, document (3)) a real one.
    var renameDownloads: Bool {
        didSet { env.defaults.set(renameDownloads, forKey: "renameDownloads"); applySwitches() }
    }
    /// The card after something is renamed (screenshot or download). Off: names quietly, with an Undo toast up top.
    var showNamingCard: Bool {
        didSet { env.defaults.set(showNamingCard, forKey: "showNamingCard"); applyThumbnail() }
    }
    /// macOS's own corner thumbnail holds each screenshot about 5 s before saving it, so the card
    /// waited on a grey tile. On (the default): Tidy turns that thumbnail off while the card is in use,
    /// and the card shows the shot at once.
    var showShotsRightAway: Bool {
        didSet {
            env.defaults.set(showShotsRightAway, forKey: "showShotsRightAway")
            // a deliberate flip in Settings: on means off for macOS's thumbnail, even if it was turned back on by hand
            if showShotsRightAway { env.defaults.set(false, forKey: "thumbnailOffByTidy") }
            applyThumbnail()
        }
    }
    /// Cards, notes and questions come out of the notch (or the top middle of a screen without one),
    /// and a file dragged up there is put away. Off: they show top right, as before.
    var showInNotch: Bool {
        didSet { env.defaults.set(showInNotch, forKey: "showInNotch"); Notch.shared.apply() }
    }
    /// Tidy's character in the notch. Off: plain symbols.
    var notchCharacter: Bool {
        didSet { env.defaults.set(notchCharacter, forKey: "notchCharacter"); Notch.shared.apply() }
    }
    /// Tidy's mark rests beside the notch all the time.
    var notchRest: Bool {
        didSet { env.defaults.set(notchRest, forKey: "notchRest"); Notch.shared.apply() }
    }
    /// Resting the pointer on the notch shows the files Tidy handled last.
    var notchRecents: Bool {
        didSet { env.defaults.set(notchRecents, forKey: "notchRecents"); Notch.shared.apply() }
    }
    var sortDelay: Double {
        didSet { env.defaults.set(sortDelay, forKey: "sortDelay"); sorter?.delay = sortDelay }
    }
    var hasOnboarded: Bool {
        didSet { env.defaults.set(hasOnboarded, forKey: "hasOnboarded") }
    }

    private var sorter: DownloadSorter?
    private var shots: ScreenshotNamer?
    private var docNamer: DownloadNamer?
    private var keeper: DesktopKeeper?

    private init() {
        history = History(directory: env.supportDir)
        let d = env.defaults
        sortDownloads = d.bool(forKey: "sortDownloads")
        nameScreenshots = d.bool(forKey: "nameScreenshots")
        // off until you turn it on: the first sweep moves everything that's been piling up
        tidyDesktop = d.bool(forKey: "tidyDesktop")
        showNamingCard = d.object(forKey: "showNamingCard") as? Bool ?? true
        showShotsRightAway = d.object(forKey: "showShotsRightAway") as? Bool ?? true
        renameDownloads = d.object(forKey: "renameDownloads") as? Bool ?? true
        showInNotch = d.object(forKey: "showInNotch") as? Bool ?? true
        notchCharacter = d.object(forKey: "notchCharacter") as? Bool ?? true
        notchRecents = d.object(forKey: "notchRecents") as? Bool ?? true
        notchRest = d.object(forKey: "notchRest") as? Bool ?? true
        sortDelay = d.object(forKey: "sortDelay") as? Double ?? 30
        hasOnboarded = d.bool(forKey: "hasOnboarded")
        recent = Array(history.runs.prefix(30))
    }

    /// Drags out of the card leave a temp folder each (a clone, no extra space); clear them after an hour
    /// (the app it was dropped into has its own copy by then). Older builds left hard links here.
    nonisolated static func clearOldDragFolders() {
        Task.detached(priority: .background) {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory
            guard let items = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: [.creationDateKey]) else { return }
            for u in items where u.lastPathComponent.hasPrefix("TidyDrag-") {
                let made = (try? u.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                if Date().timeIntervalSince(made) > 3600 { try? fm.removeItem(at: u) }
            }
        }
    }

    func start() {
        Self.clearOldDragFolders()
        // the system's own error behind every "left alone" line, for when one needs explaining
        let logURL = env.supportDir.appendingPathComponent("problems.log")
        FileProblem.log = { line in
            LocalLog.trim(logURL)
            let text = "\(ISO8601DateFormatter().string(from: Date())) \(line)\n"
            if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
            else { try? text.write(to: logURL, atomically: true, encoding: .utf8) }
        }
        trackFrontApp()
        Notch.shared.apply()
        applySwitches()
        DockAgent.shared.start()
        refreshSummary()
        reopenCardAfterRelaunch()

        let args = Dev.args
        if args.contains("--open-cleanup") { openCleanup(env.downloads) }
        if args.contains("--welcome") || !hasOnboarded { WindowManager.shared.showWelcome() }
        if let i = args.firstIndex(of: "--demo-polaroid"), i + 1 < args.count {
            shots?.demo(URL(fileURLWithPath: args[i + 1]))
        }
        // --demo-waiting <image>: the card that goes up at capture, then the picture arriving in a
        // different shape (what a drag out of macOS's thumbnail does): the path behind the panel-resize crash
        if let i = args.firstIndex(of: "--demo-waiting"), i + 1 < args.count {
            let url = URL(fileURLWithPath: args[i + 1])
            Polaroid.shared.presentWaiting(folder: env.screenshots, aspect: 0.8)
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                if let d = try? Data(contentsOf: url) { Polaroid.shared.fillWaiting(with: d, name: url.lastPathComponent) }
            }
        }
        if let i = args.firstIndex(of: "--preview-panels"), i + 1 < args.count {
            PanelPreview.show(image: URL(fileURLWithPath: args[i + 1]))
        }
        if args.contains("--demo-hud") {
            // TIDY_DEMO_HUD_TEXT: any line, to check how the toast holds a long name
            let text = Dev.env("TIDY_DEMO_HUD_TEXT") ?? "lease-renewal.pdf \u{2192} Documents"
            HUD.shared.show(symbol: "tray.and.arrow.down", text: text, undo: {})
        }
        // the notice Tidy shows when macOS's screenshot helper is stuck (Fix restarts nothing in a demo)
        if args.contains("--demo-stuck") { ScreenshotHelper.offerFix(demo: true) }
        #if TIDY_DEV
        // --demo-notch <note|peek|open|recents|ask>: that state of the notch, with no drag or pointer
        if let i = args.firstIndex(of: "--demo-notch"), i + 1 < args.count {
            let what = args[i + 1]
            Task { try? await Task.sleep(for: .seconds(1)); Notch.shared.demo(what) }
        }
        #endif
    }

    private func applyThumbnail() {
        let wanted = nameScreenshots && showNamingCard && showShotsRightAway
        if !SystemThumbnail.manage(wanted: wanted, defaults: env.defaults), showShotsRightAway { showShotsRightAway = false }
    }

    /// Tidy is quitting (or being replaced by an update): macOS's own screenshot thumbnail comes back,
    /// since the card that replaced it is gone. The next launch turns it off again.
    /// Set by Relaunch: Tidy is back in a moment, so macOS's thumbnail stays as it is.
    var relaunching = false

    func willTerminate() {
        // the screenshot listener is a process of its own; it would outlive Tidy
        CaptureSignal.shared.stop()
        if relaunching { return }
        if !SystemThumbnail.manage(wanted: false, defaults: env.defaults), showShotsRightAway { showShotsRightAway = false }
    }

    private func applySwitches() {
        applyThumbnail()
        if sortDownloads, sorter == nil {
            let s = DownloadSorter(root: env.downloads, delay: sortDelay, mover: Mover(root: env.downloads, trasher: env.trasher))
            s.onSorted = { [weak self] run, category in self?.didSort(run, category) }
            s.isBusy = { [weak self] name in
                guard let self else { return false }
                return (self.docNamer?.busy.contains(name) ?? false) || RenameFlow.inUse.contains(self.env.downloads.appendingPathComponent(name).path)
            }
            s.start()
            sorter = s
        } else if !sortDownloads, let s = sorter {
            s.stop(); sorter = nil
        }
        if renameDownloads, docNamer == nil {
            let n = DownloadNamer(root: env.downloads, mover: Mover(root: env.downloads, trasher: env.trasher))
            n.onNamed = { [weak self] run in self?.record(run) }
            n.onUndo = { [weak self] run in self?.undo(run, quiet: true) }
            n.showCard = { [weak self] in self?.showNamingCard ?? true }
            n.start()
            docNamer = n
        } else if !renameDownloads, let n = docNamer {
            n.stop(); docNamer = nil
        }
        if nameScreenshots, shots == nil {
            let s = ScreenshotNamer(root: env.screenshots, mover: Mover(root: env.screenshots, trasher: env.trasher))
            s.frontApp = { [weak self] in self?.lastFrontApp }
            s.onNamed = { [weak self] run in self?.record(run) }
            s.onUndo = { [weak self] run in self?.undo(run, quiet: true) }
            s.showCard = { [weak self] in self?.showNamingCard ?? true }
            s.start()
            shots = s
        } else if !nameScreenshots, let s = shots {
            s.stop(); shots = nil
        }
        if tidyDesktop, keeper == nil {
            let k = DesktopKeeper(root: env.desktop, mover: Mover(root: env.desktop, trasher: env.trasher), defaults: env.defaults)
            k.onRun = { [weak self] run in self?.record(run) }
            k.onUndo = { [weak self] run in self?.undo(run) }
            k.start()
            keeper = k
        } else if !tidyDesktop, let k = keeper {
            k.stop(); keeper = nil
        }
    }

    // MARK: history

    func record(_ run: Run) {
        history.add(run)
        recent = Array(history.runs.prefix(30))
        if run.kind != .screenshotName { lastSummaryAt = nil }
    }

    private func didSort(_ run: Run, _ category: Category) {
        record(run)
        let name = run.ops.last.map { URL(fileURLWithPath: $0.from).lastPathComponent } ?? ""
        let landed = run.ops.last?.to.map { URL(fileURLWithPath: $0) }
        HUD.shared.show(symbol: category.symbol, text: "\(name) \u{2192} \(category.folderName)", file: landed) { [weak self] in
            self?.undo(run)
        }
    }

    @discardableResult
    func undo(_ run: Run, quiet: Bool = false) -> UndoReport {
        let rep = Undo.reverse(run.ops, root: run.root, trasher: env.trasher)
        history.markUndone(run.id)
        recent = Array(history.runs.prefix(30))
        for op in run.ops where op.op == .move { sorter?.ignore(URL(fileURLWithPath: op.from).lastPathComponent) }
        // put back on the Desktop on purpose: the Desktop keeper leaves them there from now on
        if run.root == env.desktop.path {
            keeper?.ignore(run.ops.filter { $0.op == .move }.map { URL(fileURLWithPath: $0.from).lastPathComponent })
        }
        lastSummaryAt = nil
        // a screenshot's name or trip to the Trash undone: the shot comes back into view on its card
        if run.kind == .screenshotName, bringBack(run) { return rep }
        if !quiet {
            var text = rep.restored == 1 ? "Put back" : "Put back \(rep.restored) items"
            if !rep.putBackByHand.isEmpty { text += " \u{00B7} \(rep.putBackByHand.count) in the Trash, use Put Back" }
            HUD.shared.show(symbol: "arrow.uturn.backward", text: text, undo: nil)
        }
        return rep
    }

    /// Shows the screenshot Undo just put back (its old name, or out of the Trash) on the naming card:
    /// the card that's up for it if there is one, otherwise a new one with Name It Myself ready.
    /// false when there's nothing to show (no such file now, or the card is switched off).
    @discardableResult
    private func bringBack(_ run: Run) -> Bool {
        guard let first = run.ops.first, first.op == .rename || first.op == .trash else { return false }
        let url = URL(fileURLWithPath: first.from)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let line = first.op == .trash ? "Back from the Trash" : "Back to its old name"
        let paths = Set(run.ops.flatMap { [$0.from, $0.to].compactMap { $0 } })
        if Polaroid.shared.restore(url, line: line, ifShowing: paths) { return true }
        guard showNamingCard else { return false }
        Polaroid.shared.showRestored(cardWithFlow(for: url), line: line)
        return true
    }

    /// A card for a screenshot that's already in place, with everything a card does: drag, rename,
    /// Trash, Undo. Its file is renamed only by you from here.
    private func cardWithFlow(for url: URL) -> PolaroidCard {
        let root = url.deletingLastPathComponent()
        let card = Polaroid.shared.present(image: url, original: url.lastPathComponent)
        let flow = RenameFlow(card: card, file: url, root: root, mover: Mover(root: root, trasher: env.trasher),
                              kind: .screenshotName, toastSymbol: "camera.viewfinder")
        flow.onNamed = { [weak self] r in self?.record(r) }
        flow.onUndo = { [weak self] r in self?.undo(r, quiet: true) }
        return card
    }

    /// Tidy restarted to clear a lost drag (Relaunch): the card that was up comes back, ready to drag.
    private func reopenCardAfterRelaunch() {
        let d = env.defaults
        guard let path = d.string(forKey: "reopenCard") else { return }
        d.removeObject(forKey: "reopenCard")
        guard let at = d.object(forKey: "relaunchedAt") as? Date, Date().timeIntervalSince(at) < 30,
              showNamingCard, FileManager.default.fileExists(atPath: path) else { return }
        // only a file in a folder Tidy names screenshots in: the setting is a file any app could edit
        let url = URL(fileURLWithPath: path)
        guard [env.screenshots, env.desktop, env.downloads].contains(where: { Safety.isWithin($0, url) }) else { return }
        let card = cardWithFlow(for: URL(fileURLWithPath: path))
        card.restoredSymbol = "hand.draw.fill"
        Polaroid.shared.showRestored(card, line: "Ready to drag")
    }

    // MARK: menu summary

    func refreshSummary(force: Bool = false) {
        if !force, let t = lastSummaryAt, Date().timeIntervalSince(t) < 300 { return }
        lastSummaryAt = Date()
        if summary == .checking || force { summary = .checking }
        let root = env.downloads
        let apps = env.appDirs
        Task.detached(priority: .utility) {
            let result: MenuSummary
            do {
                let scan = try Scanner(appDirs: apps).scan(root)
                let plan = CleanupPlan(scan: scan)
                result = .ready(bytes: plan.trashBytes, files: plan.toTrash.count, sortable: plan.toMove.count)
            } catch {
                result = .unavailable(error.localizedDescription)
            }
            await MainActor.run {
                AppModel.shared.summary = result
                if case .ready(_, _, let sortable) = result { DockAgent.shared.consider(sortable: sortable) }
            }
        }
    }

    // MARK: actions

    func openCleanup(_ root: URL) {
        WindowManager.shared.showCleanup(root: root)
    }

    /// The Desktop Finder shows icons for (never a TIDY_DESKTOP demo folder): only there do icon
    /// positions mean anything.
    func isRealDesktop(_ url: URL) -> Bool {
        let real = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true).standardizedFileURL.path
        return url.standardizedFileURL.path == real && env.desktop.standardizedFileURL.path == real
    }

    /// Part of Tidy Desktop (no menu item of its own): every Desktop icon into neat columns
    /// from the top right, Tidy's folders first. Without Finder access it says so and does nothing.
    func lineUpDesktop(announce: Bool = true) {
        let desk = env.desktop
        guard isRealDesktop(desk) else { return }
        Task.detached(priority: .userInitiated) {
            let r = DesktopLayout.lineUp(desktop: desk)
            await MainActor.run {
                guard announce else { return }
                switch r {
                case .success(let icons):
                    HUD.shared.show(symbol: "square.grid.3x3", text: "Lined up \(Fmt.count(icons.count, "icon")) on the Desktop", action: "", hold: 2.5, run: nil)
                case .failure(let e):
                    HUD.shared.show(symbol: "exclamationmark.triangle",
                                    text: e.denied ? "Tidy needs to control Finder to line up icons" : "Finder didn't line up the icons",
                                    action: "", hold: 4, run: nil)
                }
            }
        }
    }

    /// Tidy Desktop from the menu bar icon or the Dock: no review window. Files go into their folders
    /// and duplicates to the Trash (likely ones only after the byte check), with the show on the
    /// Desktop, the icons lined up and an Undo note. Other Trash suggestions wait for the review window.
    private(set) var tidyingDesktop = false

    func tidyDesktopNow() {
        let desk = env.desktop
        // a demo folder has no Desktop icons to fly: the review window instead
        guard isRealDesktop(desk) else { openCleanup(desk); return }
        guard !tidyingDesktop else { return }
        tidyingDesktop = true
        let apps = env.appDirs
        let trasher = env.trasher
        Task { @MainActor in
            defer { self.tidyingDesktop = false }
            let scanned = await Task.detached(priority: .userInitiated) { try? Scanner(appDirs: apps).scan(desk) }.value
            guard let scan = scanned else {
                HUD.shared.show(symbol: "exclamationmark.triangle", text: "Tidy couldn\u{2019}t read the Desktop", action: "", hold: 4, run: nil)
                return
            }
            let plan = CleanupPlan.quick(scan)
            if plan.toMove.isEmpty && plan.toTrash.isEmpty {
                // nothing to sort: Tidy Desktop still lines the icons up, and says so
                self.lineUpDesktop()
                return
            }
            let mover = Mover(root: desk, trasher: trasher)
            let result: CleanupResult
            var before: [DesktopLayout.Icon] = []
            if DesktopFlight.wanted {
                (result, before) = await DesktopFlight.run(plan: plan, desktop: desk) {
                    Cleanup.apply(plan, mover: mover, confirm: DuplicateCheck.confirm)
                }
            } else {
                // Reduce Motion: the same tidy without the show
                if case .success(let icons) = await Task.detached(operation: { DesktopLayout.icons() }).value { before = icons }
                result = await Task.detached(priority: .userInitiated) { Cleanup.apply(plan, mover: mover, confirm: DuplicateCheck.confirm) }.value
                _ = await Task.detached { DesktopLayout.lineUp(desktop: desk) }.value
            }
            var parts: [String] = []
            if result.moved > 0 { parts.append("\(Fmt.count(result.moved, "file")) into folders") }
            if result.trashed > 0 { parts.append("\(Fmt.trashCount(result.trashed, duplicates: result.duplicates)) to the Trash") }
            var title = "Tidied Desktop"
            if result.moved > 0 { title += " \u{00B7} \(result.moved) sorted" }
            if result.trashed > 0 { title += " \u{00B7} \(Fmt.trashCount(result.trashed, duplicates: result.duplicates)) to the Trash" }
            let run = Run(kind: .cleanup, title: title, root: desk.path, ops: result.ops)
            guard !run.ops.isEmpty else { return }
            self.record(run)
            self.refreshSummary(force: true)
            HUD.shared.show(symbol: "sparkles", text: parts.joined(separator: " \u{00B7} "), action: "Undo", hold: 8) { [weak self] in
                self?.undo(run)
                // and the icons back where they were, once Finder has seen the files return
                guard !before.isEmpty else { return }
                Task.detached(priority: .userInitiated) {
                    try? await Task.sleep(for: .milliseconds(700))
                    _ = DesktopLayout.setPositions(before)
                }
            }
        }
    }

    func chooseFolderAndClean() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.prompt = "Tidy"
        p.message = "Choose a folder for Tidy to sort. Nothing moves until you press Apply."
        NSApp.activate()
        if p.runModal() == .OK, let u = p.url { openCleanup(u) }
    }

    /// ⌘T, the Dock menu and the menu bar: merge Finder windows into one, then say what happened.
    /// The first time, macOS asks to let Tidy control Finder. If a permission is missing, Tidy opens
    /// its Finder Windows screen, which says exactly which one and has the button for it.
    func tidyWindows() {
        let fw = finderWindows
        Task {
            let access = await Task.detached(priority: .userInitiated) { FinderAccess.check(ask: true) }.value
            fw.access = access
            guard access == .allowed || access == .finderClosed,
                  case .success(let list) = await Task.detached(priority: .userInitiated, operation: { FinderWindowsModel.read() }).value else {
                fw.state = .needsPermission
                showFinderWindows()
                return
            }
            fw.windows = FinderWindowsModel.mark(list)
            fw.state = .ready
            let needsAX = fw.windowCount > 1 && fw.folders.count > 1 && !AXIsProcessTrusted()
            fw.merge()
            if needsAX { showFinderWindows() } else {
                // click the notice (or Show) to go to the merged window
                HUD.shared.show(symbol: "macwindow.on.rectangle", text: fw.result ?? "Done", action: "Show", hold: 5,
                                run: { FinderWindowsModel.bringFinderForward() },
                                tap: { FinderWindowsModel.bringFinderForward() })
            }
        }
    }

    func showFinderWindows() {
        if let s = WindowManager.shared.session { s.pane = .windows; openCleanup(s.root) }
        else { openCleanup(env.downloads); WindowManager.shared.session?.pane = .windows }
        NSApp.activate()
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {
                HUD.shared.show(symbol: "exclamationmark.triangle", text: "Couldn't change Open at Login: \(error.localizedDescription)", undo: nil)
            }
        }
    }

    private func trackFrontApp() {
        let skip: Set<String> = ["com.apple.screencaptureui", "com.apple.Screenshot", Bundle.main.bundleIdentifier ?? ""]
        if let a = NSWorkspace.shared.frontmostApplication, !skip.contains(a.bundleIdentifier ?? "") { lastFrontApp = a.localizedName }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, !skip.contains(app.bundleIdentifier ?? "") else { return }
            let name = app.localizedName
            Task { @MainActor in AppModel.shared.lastFrontApp = name }
        }
    }
}
