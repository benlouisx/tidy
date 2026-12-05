import AppKit
import TidyCore

/// Keeps the Desktop from turning into a pile of screenshots. Screenshots and screen recordings that
/// have sat on the Desktop for a day go into Desktop/Screenshots and Desktop/Screen Recordings. The
/// fresh ones stay where you can grab them, and nothing else on the Desktop moves (documents you're
/// working on, folders, apps). Every sweep is one line in history with Undo.
@MainActor
final class DesktopKeeper {
    let root: URL
    let mover: Mover
    /// how long a screenshot stays on the Desktop before it's put away
    var after: TimeInterval = 24 * 3600
    var onRun: ((Run) -> Void)?
    var onUndo: ((Run) -> Void)?
    private var timer: Timer?
    /// files you put back with Undo: they stay on the Desktop for good
    private let defaults: UserDefaults
    private var ignored: Set<String> {
        get { Set(defaults.stringArray(forKey: "desktopKeeperIgnored") ?? []) }
        set { defaults.set(Array(newValue), forKey: "desktopKeeperIgnored") }
    }

    func ignore(_ names: [String]) { ignored.formUnion(names) }

    static let kinds: Set<Category> = [.screenshots, .screenRecordings]

    init(root: URL, mover: Mover, defaults: UserDefaults) {
        self.root = root
        self.mover = mover
        self.defaults = defaults
        // TIDY_DESKTOP_AFTER=<seconds>: a shorter wait, for tests
        if let s = Double(Dev.env("TIDY_DESKTOP_AFTER") ?? "") { after = s }
    }

    /// Sweeps a moment after it's switched on, then every half hour.
    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sweep() }
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.sweep()
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    /// What a sweep would move right now.
    func due(now: Date = Date()) -> [(URL, Category, Int64)] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .addedToDirectoryDateKey,
                                         .creationDateKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys),
                                                                      options: [.skipsHiddenFiles]) else { return [] }
        var out: [(URL, Category, Int64)] = []
        let ignored = self.ignored
        for url in urls where !ignored.contains(url.lastPathComponent) {
            guard let rv = try? url.resourceValues(forKeys: keys), rv.isDirectory != true, rv.isSymbolicLink != true else { continue }
            // a file with its naming card up stays put
            if RenameFlow.inUse.contains(url.path) { continue }
            let name = url.lastPathComponent
            let ext = Rules.splitExt(name).ext
            guard let cat = Rules.category(name: name, ext: ext, isDirectory: false, isPackage: false,
                                           isScreenCapture: Metadata.read(url).isScreenCapture),
                  Self.kinds.contains(cat) else { continue }
            let arrived = rv.addedToDirectoryDate ?? rv.creationDate ?? now
            guard now.timeIntervalSince(arrived) > after else { continue }
            // still being edited (markup, a recording finishing): next time
            if let m = rv.contentModificationDate, now.timeIntervalSince(m) < min(600, after) { continue }
            out.append((url, cat, Int64(rv.fileSize ?? 0)))
        }
        return out
    }

    func sweep() {
        let items = due()
        guard !items.isEmpty else { return }
        var ops: [TidyCore.Operation] = []
        var counts: [Category: Int] = [:]
        for (url, cat, bytes) in items {
            guard let moved = try? mover.move(url, into: cat.folderName, bytes: bytes) else { continue }
            ops += moved
            counts[cat, default: 0] += 1
        }
        guard !ops.isEmpty else { return }
        let parts = Category.allCases.compactMap { c in counts[c].map { Fmt.count($0, c == .screenshots ? "screenshot" : "recording") } }
        let what = parts.joined(separator: " and ")
        let run = Run(kind: .autoSort, title: "Tidied the Desktop \u{00B7} \(what)", root: root.path, ops: ops)
        onRun?(run)
        HUD.shared.show(symbol: "menubar.dock.rectangle", text: "Put away \(what) from the Desktop") { [weak self] in
            self?.onUndo?(run)
        }
    }
}
