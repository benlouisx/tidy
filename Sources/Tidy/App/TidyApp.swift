import AppKit
import SwiftUI
import TidyCore

@main
struct TidyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel

    init() {
        #if !TIDY_DEV
        // settings come from Tidy's own Settings, never from "-key value" launch arguments
        UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        #endif
        _model = State(initialValue: AppModel.shared)
    }

    var body: some Scene {
        // the menu bar icon is a status item of its own (StatusItem.swift): click for the panel,
        // right-click for the menu. This scene only carries the app's commands.
        Settings { EmptyView() }
        .commands {
            // Tidy lives in the Dock, so these work whenever Tidy is the app in front.
            // ⌘T is an app shortcut, not a system-wide one: a global ⌘T would take New Tab away from every other app.
            CommandGroup(replacing: .newItem) {
                Button("Tidy Finder Windows") { model.tidyWindows() }
                    .keyboardShortcut("t", modifiers: .command)
                Button("Tidy Downloads") { model.openCleanup(model.env.downloads) }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                Button("Tidy Desktop") { model.openCleanup(model.env.desktop) }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                Button("Tidy a Folder\u{2026}") { model.chooseFolderAndClean() }
                    .keyboardShortcut("o", modifiers: .command)
                Button("Tidy Storage") { WindowManager.shared.showStorage() }
                Divider()
                Button("Tidy Notes") { WindowManager.shared.showNotes() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            // updates for the direct download (Sparkle); greyed out in a build without an update feed
            CommandGroup(after: .appInfo) {
                Button("Check for Updates\u{2026}") { Updates.shared.checkNow() }
                    .disabled(!Updates.shared.available)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings\u{2026}") { WindowManager.shared.showSettings() }
                    .keyboardShortcut(",", modifiers: .command)
            }
            // when macOS's screenshot thumbnail won't drag (its helper is stuck); Tidy also offers this on its own
            CommandGroup(after: .help) {
                Button("Fix Screenshot Dragging") { Task { await ScreenshotHelper.fix() } }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = Dev.args
        #if TIDY_DEV
        if let i = args.firstIndex(of: "--preview-notch"), i + 1 < args.count {
            // every state of the notch drawn into a picture, off screen; nothing else starts
            NotchPreview.run(image: URL(fileURLWithPath: args[i + 1]))
            return
        }
        #endif
        if let i = args.firstIndex(of: "--name-test") {
            // names each file given, prints timings, quits (renames nothing)
            let files = args[(i + 1)...].map { URL(fileURLWithPath: $0) }
            Task {
                await Namer.prewarm()
                for f in files {
                    print(f.lastPathComponent)
                    _ = await Namer().slug(for: f, appName: Dev.env("TIDY_TEST_APP"), log: true)
                }
                exit(0)
            }
            return
        }
        if let i = args.firstIndex(of: "--permissions-report"), i + 1 < args.count {
            // where Tidy stands with Finder and Accessibility, as macOS sees Tidy itself (launch with open)
            var line = "finder=\(FinderAccess.check(ask: false)) accessibility=\(AXIsProcessTrusted())\n"
            switch FinderWindowsModel.read() {
            case .success(let w): line += "read ok: \(w.count) windows\n"
            case .failure(let e): line += "read failed: \(e.message)\n"
            }
            try? line.write(toFile: args[i + 1], atomically: true, encoding: .utf8)
            exit(0)
        }
        if let i = args.firstIndex(of: "--desktop-report"), i + 1 < args.count {
            // where Finder shows each Desktop icon, and the screens (read only; launch with open)
            var out = ""
            for s in NSScreen.screens { out += "screen \(s.localizedName) frame \(s.frame) visible \(s.visibleFrame) scale \(s.backingScaleFactor)\n" }
            switch DesktopLayout.icons() {
            case .success(let icons):
                out += "\(icons.count) icons\n"
                for ic in icons { out += "\(Int(ic.point.x)),\(Int(ic.point.y))\t\(ic.name)\n" }
                out += "line-up order (not applied):\n"
                for ic in DesktopLayout.assign(icons.map { DesktopLayout.Icon(name: $0.name, point: $0.point) }, desktop: AppModel.shared.env.desktop) {
                    out += "  \(Int(ic.point.x)),\(Int(ic.point.y))\t\(ic.name)\n"
                }
            case .failure(let e): out += "read failed: \(e.message)\n"
            }
            try? out.write(toFile: args[i + 1], atomically: true, encoding: .utf8)
            exit(0)
        }
        if let i = args.firstIndex(of: "--capture-signal-test"), i + 1 < args.count {
            // feeds saved screencaptureui log lines to CaptureSignal and prints when it calls a capture
            let lines = ((try? String(contentsOfFile: args[i + 1], encoding: .utf8)) ?? "").split(separator: "\n")
            var current = ""
            CaptureSignal.shared.onCapture = { print("capture at \(current.prefix(23))") }
            for l in lines { current = String(l); CaptureSignal.shared.handle(current) }
            exit(0)
        }
        if let i = args.firstIndex(of: "--desktop-rings") {
            // a blue ring where Tidy thinks each Desktop icon is (nothing moves; launch with open)
            let secs = i + 1 < args.count ? Double(args[i + 1]) ?? 8 : 8
            Task { await DesktopFlight.rings(seconds: secs); exit(0) }
            return
        }
        if args.contains("--desktop-flight-demo") {
            // the Tidy Desktop show with stand-ins: nothing moves, no app is hidden (launch with open)
            Task { await DesktopFlight.demo(); exit(0) }
            return
        }
        if args.contains("--tidy-downloads-now") {
            // one-click Tidy Downloads on TIDY_DOWNLOADS, prints what it did and quits (pair with TIDY_HIDE=1)
            Task { @MainActor in
                let (run, line) = await DownloadsNow.perform()
                print(line)
                for op in run?.ops ?? [] { print("  \(op.op.rawValue): \((op.from as NSString).lastPathComponent) -> \(op.to.map { ($0 as NSString).lastPathComponent } ?? "-")") }
                exit(0)
            }
            return
        }
        if args.contains("--undo-last") {
            // undoes the newest line in Tidy's history (TIDY_SUPPORT for a test copy) and quits
            MainActor.assumeIsolated {
                if let run = AppModel.shared.history.runs.first(where: { !$0.undone }) {
                    let rep = AppModel.shared.undo(run, quiet: true)
                    print("undid: \(run.title) | problems: \(rep.problems.count) | by hand: \(rep.putBackByHand.count)")
                } else { print("nothing to undo") }
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--storage-report"), i + 1 < args.count {
            // what Tidy Storage would offer on the Desktop and in Downloads (reads only; launch with open)
            MainActor.assumeIsolated {
                let env = AppModel.shared.env
                let scans = [env.desktop, env.downloads].compactMap { try? TidyCore.Scanner(appDirs: env.appDirs).scan($0) }
                let items = TidyStorage.items(scans)
                let ticked = TidyStorage.defaultChoice(items)
                var out = "ticked: \(ticked.count) files, \(Fmt.bytes(items.filter { ticked.contains($0.id) }.reduce(0) { $0 + $1.localBytes })) on this Mac\n"
                for k in TidyStorage.Kind.allCases {
                    let its = items.filter { $0.kind == k }
                    guard !its.isEmpty else { continue }
                    out += "\(k.title)\(k.onByDefault ? "" : " (not ticked)"): \(its.count), \(Fmt.bytes(its.reduce(0) { $0 + $1.localBytes })) here, \(its.filter(\.file.isDataless).count) only in iCloud\n"
                    for it in its.sorted(by: { $0.localBytes > $1.localBytes }) {
                        out += "  \(it.file.url.deletingLastPathComponent().lastPathComponent)/\(it.file.name)  \(it.localBytes > 0 ? Fmt.bytes(it.localBytes) : "iCloud")  [\(it.file.flag?.detail ?? "")]\n"
                    }
                }
                try? out.write(toFile: args[i + 1], atomically: true, encoding: .utf8)
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--fs-test"), i + 3 < args.count {
            // --fs-test <out> move|trash <file> [folder]: one move or trash through Tidy's own Mover, as Tidy,
            // with the full error written down (for "couldn't be moved" problems). Launch with open.
            let out = args[i + 1], op = args[i + 2], file = URL(fileURLWithPath: args[i + 3])
            let folder = i + 4 < args.count ? args[i + 4] : "Screenshots"
            var st = stat(); lstat(file.path, &st)
            var line = "\(op) \(file.lastPathComponent) links=\(st.st_nlink)\n"
            let mover = Mover(root: file.deletingLastPathComponent(), trasher: SystemTrasher())
            if op == "rename-into" {
                // a plain rename(2) of the file into another folder, to see the raw errno
                let dst = URL(fileURLWithPath: folder).appendingPathComponent(file.lastPathComponent)
                if Darwin.rename(file.path, dst.path) == 0 { line += "ok -> \(dst.path)\n" }
                else { let e = errno; line += "rename errno \(e) \(String(cString: strerror(e)))\n" }
                try? line.write(toFile: out, atomically: true, encoding: .utf8)
                exit(0)
            }
            if op == "list" {
                // can Tidy look inside this folder (e.g. iCloud Drive)? macOS may ask the first time
                do { let n = try FileManager.default.contentsOfDirectory(atPath: file.path).count; line += "ok, \(n) items\n" }
                catch { line += FileProblem.describe(error) + "\n" }
                try? line.write(toFile: out, atomically: true, encoding: .utf8)
                exit(0)
            }
            if op == "recycle" {
                // the Finder way: NSWorkspace asks the system to move it to the Trash for Tidy
                NSWorkspace.shared.recycle([file]) { moved, error in
                    if let error { line += FileProblem.describe(error) + "\n" } else { line += "ok -> \(moved[file]?.path ?? "?")\n" }
                    try? line.write(toFile: out, atomically: true, encoding: .utf8)
                    exit(0)
                }
                return
            }
            do {
                if op == "trash" { _ = try mover.trash(file) } else { _ = try mover.move(file, into: folder) }
                line += "ok\n"
            } catch {
                line += FileProblem.describe(error) + "\n"
            }
            try? line.write(toFile: out, atomically: true, encoding: .utf8)
            exit(0)
        }
        if args.contains("--line-up-desktop") {
            // lines up the real Desktop's icons once and quits (launch with open)
            if case .failure(let e) = DesktopLayout.lineUp(desktop: AppModel.shared.env.desktop) { NSLog("Tidy: line up failed: %@", e.message) }
            exit(0)
        }
        if let i = args.firstIndex(of: "--plan-report"), i + 2 < args.count {
            // what Tidy would do to a folder: counts per folder, the Trash pile with reasons, what's
            // skipped. Moves nothing (launch with open so folder access is Tidy's own).
            let root = URL(fileURLWithPath: args[i + 1])
            var out = ""
            do {
                let plan = CleanupPlan(scan: try Scanner().scan(root))
                out += "\(root.path): \(plan.scan.totalItems) items, \(plan.scan.existing.count) folders left as they are\n"
                out += "to the Trash: \(plan.toTrash.count) (\(Fmt.bytes(plan.trashBytes)))\n"
                for it in plan.toTrash { out += "  \(it.name)  [\(it.flag?.detail ?? "")]\n" }
                out += "into folders: \(plan.toMove.count)\n"
                for (cat, items) in plan.movesByCategory { out += "  \(cat.folderName): \(items.count)\n" }
                out += "kept, not trashed: \(plan.scan.flagged.filter { plan.decision($0) == .keep }.count)\n"
                out += "skipped: \(plan.scan.skipped.count)\n"
                for (n, why) in plan.scan.skipped { out += "  \(n)  [\(why)]\n" }
                out += "cloud-only files (moved without downloading): \(plan.scan.items.filter(\.isDataless).count)\n"
            } catch { out += "can't scan: \(error)\n" }
            try? out.write(toFile: args[i + 2], atomically: true, encoding: .utf8)
            exit(0)
        }
        if let i = args.firstIndex(of: "--doc-name-test") {
            // names each download given the way Tidy would, prints why, quits (renames nothing)
            let files = args[(i + 1)...].map { URL(fileURLWithPath: $0) }
            Task {
                await Namer.prewarm()
                for f in files {
                    let name = f.lastPathComponent
                    guard NameRules.needsName(name) else { print("\(name): good name, kept"); continue }
                    guard DocReader.canRead(name), let c = await DocReader.read(f) else { print("\(name): can't read, kept"); continue }
                    print("\(name): \(c.kind), \(c.wordCount) words, site \(c.site ?? "-"), title \(c.title ?? "-")")
                    let slug = await DocNamer.name(c, original: name, log: true)
                    print("  -> \(slug.map { NameRules.fileName(slug: $0, original: name) } ?? "kept")")
                }
                exit(0)
            }
            return
        }
        NSApp.setActivationPolicy(.regular)
        // TIDY_HIDE=1: a demo copy stays out of sight (its windows can still be captured for checks)
        if Dev.env("TIDY_HIDE") != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { NSApp.hide(nil) }
        }
        // opened by hand (Dock, Finder, Spotlight) → show the cleanup window; opened at login → stay quiet
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        MainActor.assumeIsolated {
            StatusItemController.shared.install()
            AppModel.shared.start()
            Updates.shared.start(isTest: AppModel.shared.env.isTest)
            let args = Dev.args
            #if TIDY_DEV
            if let i = args.firstIndex(of: "--trash-undo-check"), i + 1 < args.count {
                DevChecks.trashUndo(image: URL(fileURLWithPath: args[i + 1]), whileNaming: args.contains("while-naming"))
            }
            if let i = args.firstIndex(of: "--stuck-drag-check"), i + 1 < args.count {
                DevChecks.stuckDrag(image: URL(fileURLWithPath: args[i + 1]))
            }
            if args.contains("--reopen-check") { DevChecks.reopenReport() }
            #endif
            // --quiet: relaunched after a rebuild, so don't throw a window over whatever you're doing
            if !atLogin && AppModel.shared.hasOnboarded && !args.contains("--open-cleanup") && !args.contains("--preview-panels") && !args.contains("--quiet") {
                AppModel.shared.openCleanup(AppModel.shared.env.downloads)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.willTerminate() }
    }

    /// Right-click Tidy in the Dock.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        // the same items, in the same order, as the menu bar icon's right-click menu; Tidy Desktop and
        // Tidy Downloads run straight away with an Undo (the review windows are in the File menu)
        let m = NSMenu()
        m.addItem(DockMenuItem("Tidy Desktop") { AppModel.shared.tidyDesktopNow() })
        m.addItem(DockMenuItem("Tidy Downloads") { DownloadsNow.run() })
        m.addItem(DockMenuItem("Tidy Storage") { WindowManager.shared.showStorage() })
        m.addItem(DockMenuItem("Tidy Notes") { WindowManager.shared.showNotes() })
        m.addItem(DockMenuItem("Merge Finder Windows") { AppModel.shared.tidyWindows() })
        return m
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MainActor.assumeIsolated { AppModel.shared.openCleanup(AppModel.shared.env.downloads) } }
        return true
    }
}


/// A Dock menu item that runs a closure.
final class DockMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void
    init(_ title: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { MainActor.assumeIsolated { run() } }
}
