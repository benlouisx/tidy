import AppKit
import TidyCore

/// A file dropped on the notch is put away the way Tidy would have done it: a name that says
/// nothing gets a real one, then the file goes into its folder (Images, Documents, …) in the place
/// it came from. Only loose files at the top of the Desktop, Downloads or the screenshot folder
/// move; a file inside a folder of your own is never pulled out of it, and folders stay put.
/// Something dragged out of an app (a picture from a web page, an attachment) is saved into
/// Downloads, in its folder. Every move is in history with Undo.
@MainActor
enum NotchDrop {
    struct Outcome {
        var runs: [Run] = []
        var filed = 0
        /// The last file put away: what the note names and hands back for dragging.
        var last: (name: String, folder: String, symbol: String, url: URL)?
        var already: String?
        var folders = 0
        var outside = 0
        var failed = 0
        /// Screenshots dragged straight out of macOS's thumbnail; the thumbnail watcher keeps those.
        var screenshots = 0
    }

    static var roots: [URL] {
        let e = AppModel.shared.env
        var out: [URL] = []
        for u in [e.desktop, e.downloads, e.screenshots] where !out.contains(where: { $0.standardizedFileURL == u.standardizedFileURL }) { out.append(u) }
        return out
    }

    static func file(_ urls: [URL]) async -> Outcome {
        var o = Outcome()
        let roots = roots
        for url in urls {
            // macOS's own temp copy of a screenshot being dragged from its thumbnail
            if url.deletingLastPathComponent().lastPathComponent.hasPrefix("NSIRD_screencaptureui_") { o.screenshots += 1; continue }
            let rv = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey])
            if rv?.isSymbolicLink == true { o.outside += 1; continue }
            switch DropFiling.verdict(for: url, isDirectory: rv?.isDirectory ?? false, isPackage: rv?.isPackage ?? false, roots: roots) {
            case .folder: o.folders += 1
            case .outside: o.outside += 1
            case .alreadyTidy(let folder): o.already = folder
            case .file(let root): await put(url, in: root, into: &o)
            }
        }
        if o.filed > 0 { AppModel.shared.refreshSummary(force: true) }
        return o
    }

    /// Renames (if the name says nothing) and moves one loose file into its folder under `root`.
    private static func put(_ url: URL, in root: URL, into o: inout Outcome) async {
        let app = AppModel.shared
        let mover = Mover(root: root, trasher: app.env.trasher)
        let original = url.lastPathComponent
        var ops: [TidyCore.Operation] = []
        var current = url
        if let better = await betterName(for: url), FileManager.default.fileExists(atPath: url.path),
           let (op, dst) = try? mover.rename(url, to: better) {
            ops.append(op)
            current = dst
        }
        let rv = try? current.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .fileSizeKey])
        let isDir = rv?.isDirectory ?? false, isPackage = rv?.isPackage ?? false
        let name = current.lastPathComponent
        let ext = Rules.splitExt(name, isDirectory: isDir).ext
        let shot = Metadata.read(current).isScreenCapture
        guard let cat = Rules.category(name: name, ext: ext, isDirectory: isDir, isPackage: isPackage, isScreenCapture: shot) else {
            o.folders += 1; return
        }
        do {
            ops += try mover.move(current, into: cat.folderName, bytes: Int64(rv?.fileSize ?? 0))
        } catch {
            FileProblem.log?("notch drop \(name): \(error.localizedDescription)")
            // a new name that did land is still worth keeping, with its Undo
            if ops.isEmpty { o.failed += 1; return }
        }
        let run = Run(kind: .autoSort, title: "\(original) \u{2192} \(cat.folderName)", root: root.path, ops: ops)
        app.record(run)
        o.runs.append(run)
        o.filed += 1
        let landed = ops.last?.to.map { URL(fileURLWithPath: $0) } ?? current
        o.last = (landed.lastPathComponent, cat.folderName, cat.symbol, landed)
    }

    /// A real name for a file whose name says nothing, read from the file on this Mac. nil: keep it.
    static func betterName(for url: URL) async -> String? {
        let name = url.lastPathComponent
        let ext = Rules.splitExt(name).ext
        // only in iCloud, or already on a card that's naming it
        if TidyCore.Scanner.isDataless(url) || RenameFlow.inUse.contains(url.path) { return nil }
        if Rules.isScreenshotName(name, ext: ext) {
            let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
            let slug = await Namer.withTimeout(seconds: 10) { await Namer().slug(for: url, appName: nil) }
            return slug.map { ScreenshotNames.fileName(original: name, slug: $0, created: created) }
        }
        guard NameRules.needsName(name), DocReader.canRead(name) else { return nil }
        return await Namer.withTimeout(seconds: 12) { () -> String? in
            guard let c = await DocReader.read(url), let slug = await DocNamer.name(c, original: name) else { return nil }
            return NameRules.fileName(slug: slug, original: name)
        }
    }

    // MARK: things dragged out of apps

    /// Has each promised file written into a temp folder of Tidy's own, and returns what landed.
    static func receive(_ receivers: [NSFilePromiseReceiver]) async -> [URL] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TidyDrop-\(UUID().uuidString)", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return [] }
        let expected = receivers.reduce(0) { $0 + max(1, $1.fileTypes.count) }
        let box = PromiseBox(expected: expected)
        let queue = OperationQueue()
        for r in receivers {
            r.receivePromisedFiles(atDestination: dir, options: [:], operationQueue: queue) { url, error in
                box.add(error == nil ? url : nil)
            }
        }
        // an app that never delivers doesn't hold the notch open
        for _ in 0..<150 where !box.done { try? await Task.sleep(for: .milliseconds(100)) }
        return box.urls
    }

    final class PromiseBox: @unchecked Sendable {
        private let lock = NSLock()
        private var got: [URL] = []
        private var count = 0
        private let expected: Int
        init(expected: Int) { self.expected = expected }
        func add(_ url: URL?) { lock.lock(); count += 1; if let url { got.append(url) }; lock.unlock() }
        var done: Bool { lock.lock(); defer { lock.unlock() }; return count >= expected }
        var urls: [URL] { lock.lock(); defer { lock.unlock() }; return got }
    }

    /// Files an app just handed over: each goes into its folder in Downloads under a real name.
    /// History records it as a move inside Downloads, so Undo leaves the file at the top of Downloads.
    static func file(promised urls: [URL]) async -> Outcome {
        var o = Outcome()
        let app = AppModel.shared
        let root = app.env.downloads
        let fm = FileManager.default
        for tmp in urls {
            let rv = try? tmp.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .fileSizeKey])
            let isDir = rv?.isDirectory ?? false, isPackage = rv?.isPackage ?? false
            var name = tmp.lastPathComponent
            if let better = await betterName(for: tmp) { name = better }
            let ext = Rules.splitExt(name, isDirectory: isDir).ext
            guard Safety.isSafeName(name),
                  let cat = Rules.category(name: name, ext: ext, isDirectory: isDir, isPackage: isPackage, isScreenCapture: false) else {
                o.failed += 1; continue
            }
            var ops: [TidyCore.Operation] = []
            let dir = root.appendingPathComponent(cat.folderName, isDirectory: true)
            do {
                var isFolder: ObjCBool = false
                if !fm.fileExists(atPath: dir.path, isDirectory: &isFolder) {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    ops.append(TidyCore.Operation(op: .mkdir, from: dir.path, to: nil))
                } else if !isFolder.boolValue { throw TidyError.unsafeName(cat.folderName) }
                let dst = Safety.uniqueURL(dir.appendingPathComponent(name))
                guard Safety.isWithin(root, dst) else { throw TidyError.outside(dst.path) }
                try fm.moveItem(at: tmp, to: dst)
                ops.append(TidyCore.Operation(op: .move, from: root.appendingPathComponent(dst.lastPathComponent).path, to: dst.path, bytes: Int64(rv?.fileSize ?? 0)))
                let run = Run(kind: .autoSort, title: "\(dst.lastPathComponent) \u{2192} \(cat.folderName)", root: root.path, ops: ops)
                app.record(run)
                o.runs.append(run)
                o.filed += 1
                o.last = (dst.lastPathComponent, cat.folderName, cat.symbol, dst)
            } catch {
                FileProblem.log?("notch drop \(name): \(error.localizedDescription)")
                o.failed += 1
            }
        }
        // the temp folder goes once it's empty; a file that couldn't be moved stays there, never deleted
        if let first = urls.first { rmdir(first.deletingLastPathComponent().path) }
        if o.filed > 0 { app.refreshSummary(force: true) }
        return o
    }
}
