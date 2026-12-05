import AppKit
import TidyCore

/// Tidy Downloads from the menu bar icon or the Dock: no review window.
///
/// The Downloads window opens in Finder so you can watch. Files whose names say nothing
/// (IMG_2775.PNG, document (3).pdf, download.pdf, random ids) get a name from their own words, one
/// by one as each is ready, with the same rules as new downloads (DocReader + DocNamer: no word the
/// file doesn't back up; nothing honest, the name stays). Files only in iCloud keep their names,
/// since reading them would download them. Whatever isn't named within a few seconds keeps its name.
/// Then everything goes into its folder and duplicates go to the Trash (CleanupPlan.quick, the same
/// as Tidy Desktop: installers, unzipped zips and unfinished downloads wait for the review window),
/// the window's icons line up if it's in icon view, and one Undo puts names and places back.
@MainActor
enum DownloadsNow {
    private(set) static var running = false

    /// How long names may take before Tidy moves on to sorting.
    static var namingWindow: Double { Double(Dev.env("TIDY_NAMING_WINDOW") ?? "") ?? 12 }

    /// From the menus: the whole thing, then an Undo note.
    static func run() {
        guard !running else { return }
        running = true
        Task { @MainActor in
            defer { running = false }
            let (run, summary) = await perform()
            guard let run else {
                HUD.shared.show(symbol: "checkmark.circle", text: summary, action: "", hold: 3, run: nil)
                return
            }
            HUD.shared.show(symbol: "sparkles", text: summary, action: "Undo", hold: 8) { AppModel.shared.undo(run) }
        }
    }

    /// Renames, sorts and lines up. Returns the run (nil if nothing changed) and the line to show.
    static func perform() async -> (Run?, String) {
        let model = AppModel.shared
        let root = model.env.downloads
        let apps = model.env.appDirs
        let mover = Mover(root: root, trasher: model.env.trasher)
        // TIDY_HIDE=1: a test copy works out of sight (no Finder window)
        let watch = Dev.env("TIDY_HIDE") == nil

        // the on-device model loads while Finder opens (the first name of a session is the slow one)
        Task.detached(priority: .userInitiated) { await Namer.prewarm() }
        if watch {
            NSWorkspace.shared.open(root)
            try? await Task.sleep(for: .milliseconds(700))
        }

        // 1. names, one by one as they're ready; never for a copy that's about to go to the Trash
        let first = await Task.detached(priority: .userInitiated, operation: { try? TidyCore.Scanner(appDirs: apps).scan(root) }).value
        let goingAway = Set((first?.items ?? []).filter { $0.flag?.isDuplicate == true }.map { $0.url.standardizedFileURL.path })
        let named = await renameJunk(in: root, mover: mover, within: namingWindow, skipping: goingAway)

        // 2. folders (a fresh look, so the new names decide where things go)
        var sorted = CleanupResult()
        if let scan = await Task.detached(priority: .userInitiated, operation: { try? TidyCore.Scanner(appDirs: apps).scan(root) }).value {
            let plan = CleanupPlan.quick(scan)
            if !plan.toMove.isEmpty || !plan.toTrash.isEmpty {
                sorted = await Task.detached(priority: .userInitiated) {
                    Cleanup.apply(plan, mover: mover, confirm: DuplicateCheck.confirm)
                }.value
            }
        }

        // 3. the window's icons in a row, when Finder lets us
        if watch { _ = await Task.detached { lineUpWindow(root) }.value }

        let ops = named.ops + sorted.ops
        guard !ops.isEmpty else { return (nil, "Downloads is already tidy") }
        var parts: [String] = []
        if named.count > 0 { parts.append("\(named.count) renamed") }
        if sorted.moved > 0 { parts.append("\(Fmt.count(sorted.moved, "file")) into folders") }
        if sorted.trashed > 0 { parts.append("\(Fmt.trashCount(sorted.trashed, duplicates: sorted.duplicates)) to the Trash") }
        var title = "Tidied Downloads"
        if named.count > 0 { title += " \u{00B7} \(named.count) renamed" }
        if sorted.moved > 0 { title += " \u{00B7} \(sorted.moved) sorted" }
        if sorted.trashed > 0 { title += " \u{00B7} \(Fmt.trashCount(sorted.trashed, duplicates: sorted.duplicates)) to the Trash" }
        let run = Run(kind: .cleanup, title: title, root: root.path, ops: ops)
        model.record(run)
        model.refreshSummary(force: true)
        return (run, parts.joined(separator: " \u{00B7} "))
    }

    struct Named {
        var ops: [TidyCore.Operation] = []
        var count = 0
        /// Not named in time (they keep their names).
        var late = 0
    }

    /// The files at the top of Downloads whose names say nothing and that Tidy can read here and now.
    static func junkNamed(in root: URL, skipping: Set<String> = []) -> [URL] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return names.compactMap { n -> URL? in
            let ext = Rules.splitExt(n).ext
            guard !n.hasPrefix("."), NameRules.needsName(n), DocReader.canRead(n), !Rules.isScreenshotName(n, ext: ext) else { return nil }
            let u = root.appendingPathComponent(n)
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
            guard let rv = try? u.resourceValues(forKeys: keys), rv.isRegularFile == true, rv.isSymbolicLink != true,
                  (rv.fileSize ?? 0) > 0 else { return nil }
            // still arriving, only in iCloud, or being named on a card right now: left alone
            if let m = rv.contentModificationDate, Date().timeIntervalSince(m) < 120 { return nil }
            if TidyCore.Scanner.isDataless(u) || RenameFlow.inUse.contains(u.path) || skipping.contains(u.standardizedFileURL.path) { return nil }
            return u
        }
    }

    /// Names them a few at a time and renames each the moment its name is ready, so you can watch them
    /// change in Finder. Stops waiting after `within` seconds; the rest keep their names.
    static func renameJunk(in root: URL, mover: Mover, within seconds: Double, skipping: Set<String> = []) async -> Named {
        let files = junkNamed(in: root, skipping: skipping)
        var out = Named()
        guard !files.isEmpty else { return out }
        let queue = WorkQueue(files)
        let (stream, cont) = AsyncStream<(URL, String?)>.makeStream()
        for _ in 0..<min(3, files.count) {
            Task.detached(priority: .userInitiated) {
                while let u = await queue.next() {
                    var name: String?
                    if let c = await DocReader.read(u), let slug = await DocNamer.name(c, original: u.lastPathComponent) {
                        name = NameRules.fileName(slug: slug, original: u.lastPathComponent)
                    }
                    cont.yield((u, name))
                }
            }
        }
        let timer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            await queue.stop()
            cont.finish()
        }
        var waiting = files.count
        for await (u, name) in stream {
            waiting -= 1
            if let name, name != u.lastPathComponent, FileManager.default.fileExists(atPath: u.path),
               let (op, _) = try? mover.rename(u, to: name) {
                out.ops.append(op)
                out.count += 1
            }
            if waiting == 0 { break }
        }
        timer.cancel()
        await queue.stop()
        out.late = waiting
        return out
    }

    actor WorkQueue {
        private var items: [URL]
        private var stopped = false
        init(_ items: [URL]) { self.items = items }
        func next() -> URL? { stopped || items.isEmpty ? nil : items.removeFirst() }
        func stop() { stopped = true }
    }

    /// Finder's own Clean Up By Name on the folder's window, in icon view only. Quietly nothing
    /// otherwise (list view, no window, no permission).
    nonisolated static func lineUpWindow(_ folder: URL) -> Bool {
        let src = """
        on run argv
            set f to (POSIX file (item 1 of argv)) as alias
            tell application "Finder"
                try
                    if current view of container window of f is icon view then
                        clean up container window of f by name
                    end if
                end try
            end tell
        end run
        """
        if case .success = FinderScript.run(src, args: [folder.path]) { return true }
        return false
    }
}
