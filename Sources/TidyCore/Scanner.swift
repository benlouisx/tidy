import CoreServices
import CryptoKit
import Foundation

public enum FlagKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case installed, unzipped, duplicate, likelyDuplicate, partial, oldBig

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .installed: return "Already installed"
        case .unzipped: return "Already unzipped"
        case .duplicate: return "Duplicate"
        case .likelyDuplicate: return "Likely duplicate"
        case .partial: return "Unfinished download"
        case .oldBig: return "Old and big"
        }
    }
}

/// Why a file is suggested for the Trash. Only these rules flag files.
public struct Flag: Hashable, Codable, Sendable {
    public var kind: FlagKind
    public var detail: String
    public var suggestTrash: Bool
    /// For a duplicate: the copy that stays (a file next to it, or one already in a Tidy folder).
    public var original: String?

    public init(kind: FlagKind, detail: String, suggestTrash: Bool, original: String? = nil) {
        self.kind = kind
        self.detail = detail
        self.suggestTrash = suggestTrash
        self.original = original
    }

    public var isDuplicate: Bool { kind == .duplicate || kind == .likelyDuplicate }
}

public struct FileItem: Identifiable, Hashable, Codable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let name: String
    public let ext: String
    public let isDirectory: Bool
    public let isPackage: Bool
    public let bytes: Int64
    public let created: Date?
    public let modified: Date?
    public let added: Date?
    public let lastOpened: Date?
    public let whereFrom: String?
    public let isScreenCapture: Bool
    public let isDataless: Bool
    public var category: Category?
    public var flag: Flag?

    public var stem: String { Rules.splitExt(name, isDirectory: isDirectory).stem }
    /// When it showed up in the folder, best guess.
    public var arrived: Date? { added ?? created ?? modified }
}

public struct ExistingFolder: Hashable, Sendable {
    public let name: String
    public let items: Int
    public let bytes: Int64
}

public struct ScanResult: Sendable {
    public let root: URL
    public var items: [FileItem]
    public var skipped: [(name: String, reason: String)]
    public var existing: [ExistingFolder]
    public var totalItems: Int
    public var availableBytes: Int64?

    public var flagged: [FileItem] { items.filter { $0.flag != nil } }
    public var sortable: [FileItem] { items.filter { $0.category != nil } }
}

public struct Scanner: Sendable {
    public var appDirs: [URL]
    public var now: Date
    public var freshSeconds: TimeInterval = 120
    public var partialMinAge: TimeInterval = 24 * 3600
    public var oldDays: Double = 90
    public var bigBytes: Int64 = 500 * 1000 * 1000
    public var hashDuplicates = true
    /// Also look for duplicates inside the folders Tidy sorts into (Desktop/Images, Downloads/Documents...).
    public var lookInsideFolders = true
    /// Whether a file is only in iCloud (not on this Mac). Swappable for tests.
    public var isDatalessCheck: @Sendable (URL) -> Bool = { Scanner.isDataless($0) }

    public init(appDirs: [URL]? = nil, now: Date = Date()) {
        self.appDirs = appDirs ?? Scanner.defaultAppDirs()
        self.now = now
    }

    public static func defaultAppDirs() -> [URL] {
        [URL(fileURLWithPath: "/Applications"),
         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
    }

    static let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey,
                                         .fileSizeKey, .totalFileAllocatedSizeKey, .creationDateKey,
                                         .contentModificationDateKey, .addedToDirectoryDateKey]

    public func scan(_ root: URL) throws -> ScanResult {
        let fm = FileManager.default
        try Safety.checkRoot(root)
        let urls = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Self.keys, options: [])
        var items: [FileItem] = []
        var skipped: [(String, String)] = []
        var existing: [ExistingFolder] = []
        var total = 0

        for url in urls.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            let name = url.lastPathComponent
            if name.hasPrefix(".") { continue }
            total += 1
            guard let rv = try? url.resourceValues(forKeys: Set(Self.keys)) else { continue }
            if rv.isSymbolicLink == true { skipped.append((name, "Shortcut (symlink), left alone")); continue }
            let isDir = rv.isDirectory ?? false
            let isPackage = rv.isPackage ?? false
            let (_, ext) = Rules.splitExt(name, isDirectory: isDir)
            let modified = rv.contentModificationDate

            if isDir && !isPackage {
                let (n, b) = Self.folderSize(url)
                existing.append(ExistingFolder(name: name, items: n, bytes: b))
                continue
            }
            if let m = modified, now.timeIntervalSince(m) < freshSeconds {
                skipped.append((name, "Changed in the last 2 minutes, may still be downloading")); continue
            }
            let isPartial = Rules.partialExts.contains(ext)
            if isPartial, let m = modified, now.timeIntervalSince(m) < partialMinAge {
                skipped.append((name, "Download in progress")); continue
            }

            let bytes: Int64 = isDir ? Self.folderSize(url).bytes : Int64(rv.fileSize ?? rv.totalFileAllocatedSize ?? 0)
            let md = Metadata.read(url)
            let dataless = isDatalessCheck(url)
            let cat = Rules.category(name: name, ext: ext, isDirectory: isDir, isPackage: isPackage, isScreenCapture: md.isScreenCapture)
            items.append(FileItem(url: url, name: name, ext: ext, isDirectory: isDir, isPackage: isPackage, bytes: bytes,
                                  created: rv.creationDate, modified: modified, added: rv.addedToDirectoryDate ?? md.added,
                                  lastOpened: md.lastUsed, whereFrom: md.whereFrom, isScreenCapture: md.isScreenCapture,
                                  isDataless: dataless, category: cat, flag: nil))
        }

        flag(&items, root: root, existing: existing)
        if hashDuplicates && lookInsideFolders { items += duplicatesInsideFolders(root: root, existing: existing) }
        let avail = (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        return ScanResult(root: root, items: items, skipped: skipped, existing: existing, totalItems: total, availableBytes: avail)
    }

    // MARK: flags

    func flag(_ items: inout [FileItem], root: URL, existing: [ExistingFolder]) {
        let apps = installedApps()
        let folderNames = Dictionary(existing.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })

        for i in items.indices {
            let it = items[i]
            if Rules.partialExts.contains(it.ext) {
                items[i].flag = Flag(kind: .partial, detail: "Stopped \(Fmt.day(it.modified ?? now))", suggestTrash: true)
                continue
            }
            if Rules.installerExts.contains(it.ext), let key = Rules.installerKey(it.stem), let app = apps[key] {
                items[i].flag = Flag(kind: .installed, detail: "\(app).app is in Applications", suggestTrash: true)
                continue
            }
            if it.ext == "app", let app = apps[Rules.appKey(it.stem)] {
                items[i].flag = Flag(kind: .installed, detail: "\(app).app is also in Applications", suggestTrash: false)
                continue
            }
            if it.ext == "zip" {
                let stem = it.stem
                let candidates = [stem, Rules.baseStem(stem), stem + " 2"]
                if let hit = candidates.compactMap({ folderNames[$0.lowercased()] }).first(where: { $0.items > 0 }) {
                    items[i].flag = Flag(kind: .unzipped, detail: "The folder \u{201C}\(hit.name)\u{201D} is right next to it", suggestTrash: true)
                    continue
                }
            }
        }

        if hashDuplicates {
            flagDuplicates(&items)
            flagLikelyDuplicates(&items)
            flagAlreadyFiled(&items, root: root, existing: existing)
        }

        for i in items.indices where items[i].flag == nil {
            let it = items[i]
            guard it.bytes >= bigBytes else { continue }
            let last = it.lastOpened ?? it.modified ?? now
            if now.timeIntervalSince(last) > oldDays * 86400 {
                items[i].flag = Flag(kind: .oldBig, detail: "Not opened since \(Fmt.day(last))", suggestTrash: false)
            }
        }
    }

    func flagDuplicates(_ items: inout [FileItem], place: String? = nil) {
        let at = place.map { " in \($0)" } ?? ""
        var bySize: [Int64: [Int]] = [:]
        for (i, it) in items.enumerated() where it.flag == nil && !it.isDirectory && !it.isDataless && it.bytes > 0 {
            bySize[it.bytes, default: []].append(i)
        }
        for (_, group) in bySize where group.count > 1 {
            var byQuick: [String: [Int]] = [:]
            for i in group { if let q = Hashing.quick(items[i].url) { byQuick[q, default: []].append(i) } }
            for (_, g2) in byQuick where g2.count > 1 {
                var byFull: [String: [Int]] = [:]
                for i in g2 { if let h = Hashing.sha256(items[i].url) { byFull[h, default: []].append(i) } }
                for (_, same) in byFull where same.count > 1 {
                    let ordered = keepFirst(same, items)
                    let keep = items[ordered[0]]
                    for i in ordered.dropFirst() {
                        items[i].flag = Flag(kind: .duplicate, detail: "Same file as \u{201C}\(keep.name)\u{201D}\(at)", suggestTrash: true,
                                             original: keep.url.path)
                    }
                }
            }
        }
    }

    /// Which of several identical files stays: the one without a copy ending, then the first to arrive,
    /// then the shortest name.
    func keepFirst(_ idx: [Int], _ items: [FileItem]) -> [Int] {
        idx.sorted { a, b in
            let A = items[a], B = items[b]
            let ca = Rules.hasCopySuffix(A.stem), cb = Rules.hasCopySuffix(B.stem)
            if ca != cb { return !ca }
            let da = A.arrived ?? .distantFuture, db = B.arrived ?? .distantFuture
            if da != db { return da < db }
            return A.name.count < B.name.count
        }
    }

    /// Files only in iCloud can't be read without downloading them, so the exact check can't see them.
    /// Same size and the same name apart from a copy ending ("x 2.png", "x copy.png", "x (1).pdf")
    /// makes a likely duplicate. It's never trashed on that alone: Cleanup.apply checks it byte for byte
    /// first (downloading just those two files) and puts it away instead if they differ.
    func flagLikelyDuplicates(_ items: inout [FileItem], place: String? = nil) {
        let at = place.map { " in \($0)" } ?? ""
        var byKey: [String: [Int]] = [:]
        for (i, it) in items.enumerated() where it.flag == nil && !it.isDirectory && it.bytes > 0 {
            byKey[Self.likeKey(stem: it.stem, ext: it.ext, bytes: it.bytes), default: []].append(i)
        }
        for (_, group) in byKey where group.count > 1 && group.contains(where: { items[$0].isDataless }) {
            let ordered = keepFirst(group, items)
            let keep = items[ordered[0]]
            for i in ordered.dropFirst() {
                // two files on this Mac that the exact check didn't match aren't the same
                if !keep.isDataless && !items[i].isDataless { continue }
                items[i].flag = Flag(kind: .likelyDuplicate,
                                     detail: "Same name and size as \u{201C}\(keep.name)\u{201D}\(at), checked before it goes",
                                     suggestTrash: true, original: keep.url.path)
            }
        }
    }

    /// A file that's already in the folder it would go to (Desktop/Screenshots has the same picture)
    /// goes to the Trash instead of moving in as "name 2".
    func flagAlreadyFiled(_ items: inout [FileItem], root: URL, existing: [ExistingFolder]) {
        let folders = Set(existing.map(\.name))
        var indexes: [String: [Int64: [URL]]] = [:]
        for i in items.indices where items[i].flag == nil && !items[i].isDirectory && items[i].bytes > 0 {
            let it = items[i]
            guard let cat = it.category, folders.contains(cat.folderName) else { continue }
            if indexes[cat.folderName] == nil { indexes[cat.folderName] = Self.filesBySize(root.appendingPathComponent(cat.folderName)) }
            for other in indexes[cat.folderName]?[it.bytes] ?? [] {
                let otherName = other.lastPathComponent
                let otherDataless = isDatalessCheck(other)
                if !it.isDataless && !otherDataless {
                    guard Hashing.quick(it.url) == Hashing.quick(other), let a = Hashing.sha256(it.url), a == Hashing.sha256(other) else { continue }
                    items[i].flag = Flag(kind: .duplicate, detail: "Already in \(cat.folderName) as \u{201C}\(otherName)\u{201D}",
                                         suggestTrash: true, original: other.path)
                    break
                }
                let (stem, ext) = Rules.splitExt(otherName)
                guard Self.likeKey(stem: stem, ext: ext, bytes: it.bytes) == Self.likeKey(stem: it.stem, ext: it.ext, bytes: it.bytes) else { continue }
                items[i].flag = Flag(kind: .likelyDuplicate,
                                     detail: "Same name and size as \u{201C}\(otherName)\u{201D} in \(cat.folderName), checked before it goes",
                                     suggestTrash: true, original: other.path)
                break
            }
        }
    }

    /// Duplicates inside the folders Tidy sorts into (Desktop/Images, Downloads/Documents...), with the
    /// same rules, one folder at a time. Only the copies that would go are added to the scan. They're
    /// filed already, so they never move (no category); they only go to the Trash, after the same
    /// byte-for-byte check when they're only in iCloud.
    func duplicatesInsideFolders(root: URL, existing: [ExistingFolder]) -> [FileItem] {
        let tidyFolders = Set(Category.allCases.map(\.folderName))
        var out: [FileItem] = []
        for f in existing where tidyFolders.contains(f.name) {
            var files = topFiles(root.appendingPathComponent(f.name))
            guard files.count > 1 else { continue }
            flagDuplicates(&files, place: f.name)
            flagLikelyDuplicates(&files, place: f.name)
            out += files.filter { $0.flag?.isDuplicate == true }
        }
        return out
    }

    /// The finished files at the top of a folder, as scan items with no folder to go to.
    func topFiles(_ dir: URL) -> [FileItem] {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Self.keys, options: [.skipsHiddenFiles]) else { return [] }
        var out: [FileItem] = []
        for url in urls.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            guard let rv = try? url.resourceValues(forKeys: Set(Self.keys)), rv.isSymbolicLink != true,
                  rv.isDirectory != true, rv.isPackage != true else { continue }
            let name = url.lastPathComponent
            let ext = Rules.splitExt(name).ext
            if Rules.partialExts.contains(ext) { continue }
            if let m = rv.contentModificationDate, now.timeIntervalSince(m) < freshSeconds { continue }
            let bytes = Int64(rv.fileSize ?? rv.totalFileAllocatedSize ?? 0)
            guard bytes > 0 else { continue }
            out.append(FileItem(url: url, name: name, ext: ext, isDirectory: false, isPackage: false, bytes: bytes,
                                created: rv.creationDate, modified: rv.contentModificationDate, added: rv.addedToDirectoryDate,
                                lastOpened: nil, whereFrom: nil, isScreenCapture: false, isDataless: isDatalessCheck(url),
                                category: nil, flag: nil))
        }
        return out
    }

    /// "Lease 2.PDF" at 120 KB and "lease.pdf" at 120 KB share a key.
    static func likeKey(stem: String, ext: String, bytes: Int64) -> String {
        "\(Rules.baseStem(stem).lowercased())|\(ext.lowercased())|\(bytes)"
    }

    /// The files at the top of a folder, by size.
    static func filesBySize(_ dir: URL) -> [Int64: [URL]] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [:] }
        var out: [Int64: [URL]] = [:]
        for u in urls {
            guard let rv = try? u.resourceValues(forKeys: Set(keys)), rv.isDirectory != true, rv.isSymbolicLink != true,
                  let n = rv.fileSize, n > 0 else { continue }
            out[Int64(n), default: []].append(u)
        }
        return out
    }

    /// app key -> display name, from the Applications folders (one level of subfolders too).
    func installedApps() -> [String: String] {
        let fm = FileManager.default
        var out: [String: String] = [:]
        func add(_ dir: URL, depth: Int) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
            for n in names where !n.hasPrefix(".") {
                if n.lowercased().hasSuffix(".app") {
                    let stem = String(n.dropLast(4))
                    let key = Rules.appKey(stem)
                    if key.count >= 3 { out[key] = out[key] ?? stem }
                } else if depth == 0 {
                    var isDir: ObjCBool = false
                    let p = dir.appendingPathComponent(n)
                    if fm.fileExists(atPath: p.path, isDirectory: &isDir), isDir.boolValue { add(p, depth: 1) }
                }
            }
        }
        for d in appDirs { add(d, depth: 0) }
        return out
    }

    // MARK: helpers

    public static func folderSize(_ url: URL, cap: Int = 200_000) -> (items: Int, bytes: Int64) {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey],
                                                     options: [], errorHandler: { _, _ in true }) else { return (0, 0) }
        var n = 0, top = 0
        var b: Int64 = 0
        for case let u as URL in e {
            n += 1
            if e.level == 1 && !u.lastPathComponent.hasPrefix(".") { top += 1 }
            if n > cap { break }
            if let rv = try? u.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey]) {
                b += Int64(rv.fileSize ?? rv.totalFileAllocatedSize ?? 0)
            }
        }
        return (top, b)
    }

    public static func isDataless(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_flags & 0x4000_0000) != 0
    }
}

/// Spotlight attributes Tidy uses. Domain only for where-from, never the full URL.
public struct Metadata: Sendable {
    public var lastUsed: Date?
    public var added: Date?
    public var whereFrom: String?
    public var isScreenCapture = false

    public static func read(_ url: URL) -> Metadata {
        var m = Metadata()
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return m }
        m.lastUsed = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
        m.added = MDItemCopyAttribute(item, kMDItemDateAdded) as? Date
        if let n = MDItemCopyAttribute(item, "kMDItemIsScreenCapture" as CFString) as? NSNumber { m.isScreenCapture = n.boolValue }
        if let froms = MDItemCopyAttribute(item, kMDItemWhereFroms) as? [String] {
            m.whereFrom = froms.lazy.compactMap { URL(string: $0)?.host }.first.map {
                $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0
            }
        }
        return m
    }
}

public enum Hashing {
    static let chunk = 1 << 20

    /// Size plus first and last 64 KB: cheap first pass before a full hash.
    public static func quick(_ url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        if let head = try? h.read(upToCount: 65536) { hasher.update(data: head) }
        if let end = try? h.seekToEnd(), end > 131072 {
            try? h.seek(toOffset: end - 65536)
            if let tail = try? h.read(upToCount: 65536) { hasher.update(data: tail) }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256(_ url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while true {
            guard let d = try? h.read(upToCount: chunk), !d.isEmpty else { break }
            hasher.update(data: d)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
