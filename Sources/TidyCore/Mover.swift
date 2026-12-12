import Foundation

public enum TidyError: LocalizedError {
    case refusedFolder(String)
    case outside(String)
    case missing(String)
    case unsafeName(String)

    public var errorDescription: String? {
        switch self {
        case .refusedFolder(let p): return "Tidy won't organize \(p)."
        case .outside(let p): return "\(p) is outside the folder."
        case .missing(let p): return "\(p) isn't there anymore."
        case .unsafeName(let n): return "\u{201C}\(n)\u{201D} can't be used as a name."
        }
    }
}

public enum Safety {
    /// Folders Tidy never organizes.
    public static func checkRoot(_ root: URL) throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.resolvingSymlinksInPath().path
        let p = root.standardizedFileURL.resolvingSymlinksInPath().path
        let refused = ["/", home, "/Users", "/Volumes"]
        // these and everything under them: apps, settings and the system. iCloud Drive and other cloud
        // storage live inside ~/Library but are ordinary folders of your own, so they stay allowed.
        let refusedTrees = [home + "/Library", home + "/Applications", home + "/.Trash", "/Applications", "/System",
                            "/Library", "/usr", "/bin", "/sbin", "/private", "/opt", "/cores", "/dev", "/etc", "/var", "/tmp"]
        // allowed inside those: iCloud Drive and cloud storage (ordinary folders of your own that live in
        // ~/Library) and temporary folders. Paths come back without /private (resolvingSymlinksInPath).
        let allowedInside = [home + "/Library/Mobile Documents/", home + "/Library/CloudStorage/",
                             "/var/folders/", "/tmp/", "/private/var/folders/", "/private/tmp/"]
        let inRefusedTree = refusedTrees.contains { p == $0 || p.hasPrefix($0 + "/") }
            && !allowedInside.contains { p.hasPrefix($0) }
        if refused.contains(p) || inRefusedTree || p.split(separator: "/").contains(where: { $0.hasPrefix(".") || $0.hasSuffix(".app") }) {
            throw TidyError.refusedFolder(p)
        }
    }

    /// The parent is resolved, the item itself is never followed.
    public static func isWithin(_ root: URL, _ url: URL) -> Bool {
        let r = root.standardizedFileURL.resolvingSymlinksInPath().path
        let parent = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
        let full = parent + "/" + url.lastPathComponent
        return full.hasPrefix(r + "/")
    }

    /// "name.pdf" -> "name 2.pdf" -> "name 3.pdf" until free. Never overwrites.
    public static func uniqueURL(_ url: URL) -> URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) && (try? url.checkResourceIsReachable()) != true { return url }
        let dir = url.deletingLastPathComponent()
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        let (stem, ext) = Rules.splitExt(url.lastPathComponent, isDirectory: isDir)
        var n = 2
        while true {
            let name = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            let cand = dir.appendingPathComponent(name)
            if !fm.fileExists(atPath: cand.path) { return cand }
            n += 1
        }
    }

    public static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains(":") && name.utf8.count <= 240
            && name.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    /// Two paths name the very same file (same disk, same inode): what a case-only rename on a
    /// case-insensitive disk looks like.
    public static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        var sa = stat(), sb = stat()
        guard lstat(a.path, &sa) == 0, lstat(b.path, &sb) == 0 else { return false }
        return sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino
    }
}

public protocol Trasher: Sendable {
    /// Moves the item to the Trash and returns where it landed, when known. Never deletes.
    func trash(_ url: URL) throws -> URL?
    /// Whether an item at this path is in this Trash: Undo only brings trashed things back out of one.
    func holds(_ url: URL) -> Bool
}

public extension Trasher {
    /// The system Trash: ~/.Trash, a volume's .Trashes, iCloud Drive's .Trash.
    func holds(_ url: URL) -> Bool {
        url.standardizedFileURL.pathComponents.dropLast().contains { $0 == ".Trash" || $0 == ".Trashes" }
    }
}

public struct SystemTrasher: Trasher {
    public init() {}
    public func trash(_ url: URL) throws -> URL? {
        do {
            var landed: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &landed)
            return landed as URL?
        } catch let e as NSError where FileProblem.isPermission(e) {
            // With Desktop & Documents in iCloud, the system's trash call refuses a file it would put in
            // iCloud Drive's own Trash ("you don't have permission", while Tidy can move files
            // everywhere else). Moving it there ourselves lands it exactly where macOS would, still in the
            // Trash (iCloud keeps it 30 days), and Undo knows the way back.
            guard let bin = Self.iCloudTrash(for: url) else { throw e }
            let dst = Safety.uniqueURL(bin.appendingPathComponent(url.lastPathComponent))
            try FileManager.default.moveItem(at: url, to: dst)
            return dst
        }
    }

    /// iCloud Drive's Trash, for a file that lives in iCloud (Desktop & Documents sync, iCloud Drive).
    static func iCloudTrash(for url: URL) -> URL? {
        guard (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true else { return nil }
        let bin = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/.Trash", isDirectory: true)
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: bin.path, isDirectory: &isDir) && isDir.boolValue ? bin : nil
    }
}

/// For tests and demos: a plain folder stands in for the Trash.
public struct FolderTrasher: Trasher {
    public let dir: URL
    public init(dir: URL) { self.dir = dir }
    public func trash(_ url: URL) throws -> URL? {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dst = Safety.uniqueURL(dir.appendingPathComponent(url.lastPathComponent))
        try FileManager.default.moveItem(at: url, to: dst)
        return dst
    }
    public func holds(_ url: URL) -> Bool { Safety.isWithin(dir, url) }
}

public struct Operation: Codable, Hashable, Sendable {
    public enum Op: String, Codable, Sendable { case move, rename, trash, mkdir }
    public var op: Op
    public var from: String
    public var to: String?
    public var bytes: Int64 = 0

    public init(op: Op, from: String, to: String?, bytes: Int64 = 0) {
        self.op = op
        self.from = from
        self.to = to
        self.bytes = bytes
    }
}

/// Does the moving. Every change is returned as an Operation so it can be undone.
public struct Mover: Sendable {
    public let root: URL
    public let trasher: Trasher

    public init(root: URL, trasher: Trasher = SystemTrasher()) {
        self.root = root
        self.trasher = trasher
    }

    func checkSource(_ url: URL) throws {
        guard Safety.isWithin(root, url) else { throw TidyError.outside(url.lastPathComponent) }
        guard (try? url.checkResourceIsReachable()) == true || FileManager.default.fileExists(atPath: url.path) else {
            throw TidyError.missing(url.lastPathComponent)
        }
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { throw TidyError.outside(url.lastPathComponent) }
    }

    /// Moves a top-level item into root/<folder>/, creating the folder if needed.
    public func move(_ url: URL, into folder: String, bytes: Int64 = 0) throws -> [Operation] {
        try checkSource(url)
        guard folder.split(separator: "/").allSatisfy({ Safety.isSafeName(String($0)) && $0 != ".." }) else { throw TidyError.unsafeName(folder) }
        var ops: [Operation] = []
        let dir = root.appendingPathComponent(folder, isDirectory: true)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if !fm.fileExists(atPath: dir.path, isDirectory: &isDir) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            ops.append(Operation(op: .mkdir, from: dir.path, to: nil))
        } else if !isDir.boolValue {
            throw TidyError.unsafeName(folder)
        }
        let dst = Safety.uniqueURL(dir.appendingPathComponent(url.lastPathComponent))
        guard Safety.isWithin(root, dst) else { throw TidyError.outside(dst.path) }
        try fm.moveItem(at: url, to: dst)
        ops.append(Operation(op: .move, from: url.path, to: dst.path, bytes: bytes))
        return ops
    }

    public func rename(_ url: URL, to newName: String) throws -> (Operation, URL) {
        try checkSource(url)
        guard Safety.isSafeName(newName) else { throw TidyError.unsafeName(newName) }
        let target = url.deletingLastPathComponent().appendingPathComponent(newName)
        if target.lastPathComponent != url.lastPathComponent && target.path.lowercased() == url.path.lowercased()
            && (!FileManager.default.fileExists(atPath: target.path) || Safety.isSameFile(url, target)) {
            // only the case changes and the "existing" file is this one (a case-insensitive disk); on a
            // case-sensitive disk with another file at the new name, it gets a free name below instead
            guard Darwin.rename(url.path, target.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            return (Operation(op: .rename, from: url.path, to: target.path), target)
        }
        let dst = Safety.uniqueURL(target)
        try FileManager.default.moveItem(at: url, to: dst)
        return (Operation(op: .rename, from: url.path, to: dst.path), dst)
    }

    public func trash(_ url: URL, bytes: Int64 = 0) throws -> Operation {
        try checkSource(url)
        let landed = try trasher.trash(url)
        return Operation(op: .trash, from: url.path, to: landed?.path, bytes: bytes)
    }
}

public struct UndoReport: Sendable {
    public var restored = 0
    public var putBackByHand: [String] = []
    public var problems: [String] = []
}

public enum Undo {
    /// Reverses a run's operations, newest first.
    /// With `root` (the folder the run tidied), an operation that reaches outside it is left alone:
    /// history lives in a file another app could edit, so Undo never takes its paths on trust.
    public static func reverse(_ ops: [Operation], root: String? = nil, trasher: Trasher = SystemTrasher()) -> UndoReport {
        let fm = FileManager.default
        var rep = UndoReport()
        var inside: URL?
        if let root {
            let r = URL(fileURLWithPath: root, isDirectory: true)
            guard (try? Safety.checkRoot(r)) != nil else {
                rep.problems.append("\(r.lastPathComponent) isn't a folder Tidy organizes"); return rep
            }
            inside = r
        }
        for op in ops.reversed() {
            if let r = inside, !allowed(op, root: r, trasher: trasher) {
                rep.problems.append("\(URL(fileURLWithPath: op.from).lastPathComponent): outside \(r.lastPathComponent), left alone")
                continue
            }
            switch op.op {
            case .move, .rename, .trash:
                guard let to = op.to else {
                    rep.putBackByHand.append(URL(fileURLWithPath: op.from).lastPathComponent); continue
                }
                let src = URL(fileURLWithPath: to)
                guard fm.fileExists(atPath: src.path) else {
                    if op.op == .trash { rep.putBackByHand.append(src.lastPathComponent) } else { rep.problems.append("\(src.lastPathComponent) moved again") }
                    continue
                }
                let from = URL(fileURLWithPath: op.from)
                let caseOnly = from.path.lowercased() == src.path.lowercased()
                    && (!fm.fileExists(atPath: from.path) || Safety.isSameFile(src, from))
                let dst = caseOnly ? from : Safety.uniqueURL(from)
                do {
                    try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if caseOnly {
                        guard Darwin.rename(src.path, dst.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
                    } else {
                        try fm.moveItem(at: src, to: dst)
                    }
                    rep.restored += 1
                } catch {
                    rep.problems.append("\(src.lastPathComponent): \(error.localizedDescription)")
                }
            case .mkdir:
                let dir = URL(fileURLWithPath: op.from)
                let contents = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? ["?"]
                if contents.isEmpty {
                    // rmdir only ever removes an empty folder, even if a file lands in it a moment later
                    rmdir(dir.path)
                } else if contents == [".DS_Store"] {
                    _ = try? trasher.trash(dir)
                }
            }
        }
        return rep
    }

    /// Where an operation may put things back from and to: inside the run's folder, or out of the Trash.
    public static func allowed(_ op: Operation, root: URL, trasher: Trasher) -> Bool {
        guard Safety.isWithin(root, URL(fileURLWithPath: op.from)) else { return false }
        guard let to = op.to else { return true }
        let t = URL(fileURLWithPath: to)
        return op.op == .trash ? trasher.holds(t) : Safety.isWithin(root, t)
    }
}
