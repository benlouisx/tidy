import Foundation

public enum Decision: String, Codable, Sendable { case trash, keep }

/// What one cleanup will do. Built from a scan; the person flips decisions; apply does exactly this.
public struct CleanupPlan: Sendable {
    public let scan: ScanResult
    /// path -> trash or keep, for flagged files only.
    public var decisions: [String: Decision] = [:]
    /// paths the person unchecked in Folders.
    public var excluded: Set<String> = []

    public init(scan: ScanResult) {
        self.scan = scan
        for it in scan.flagged { decisions[it.id] = it.flag!.suggestTrash ? .trash : .keep }
    }

    public var trashCandidates: [FileItem] {
        scan.flagged.sorted { a, b in
            let ka = FlagKind.allCases.firstIndex(of: a.flag!.kind)!, kb = FlagKind.allCases.firstIndex(of: b.flag!.kind)!
            if ka != kb { return ka < kb }
            return a.bytes > b.bytes
        }
    }

    public func decision(_ it: FileItem) -> Decision? { decisions[it.id] }

    public var toTrash: [FileItem] { scan.items.filter { decisions[$0.id] == .trash } }

    /// Everything that will be sorted into a folder: unflagged plus kept, minus unchecked.
    public var toMove: [FileItem] {
        scan.items.filter { $0.category != nil && decisions[$0.id] != .trash && !excluded.contains($0.id) }
    }

    /// Candidates for sorting, checked or not, grouped by folder.
    public var movesByCategory: [(Category, [FileItem])] {
        let items = scan.items.filter { $0.category != nil && decisions[$0.id] != .trash }
        let groups = Dictionary(grouping: items, by: { $0.category! })
        return Category.allCases.compactMap { c in groups[c].map { (c, $0.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) } }
    }

    public var trashBytes: Int64 { toTrash.reduce(0) { $0 + $1.bytes } }

    /// Tidy Desktop straight from a menu, with no review: everything goes into its folder and
    /// duplicates go to the Trash (likely ones only after the byte check in apply). The other Trash
    /// suggestions (an installer already installed, a zip already unzipped, an unfinished download)
    /// stay exactly where they are, for the review window to ask about.
    public static func quick(_ scan: ScanResult) -> CleanupPlan {
        var p = CleanupPlan(scan: scan)
        for it in scan.flagged where it.flag?.isDuplicate != true && it.flag?.suggestTrash == true {
            p.decisions[it.id] = .keep
            p.excluded.insert(it.id)
        }
        return p
    }

    public func bytes(for kind: FlagKind) -> Int64 {
        scan.items.filter { $0.flag?.kind == kind && decisions[$0.id] == .trash }.reduce(0) { $0 + $1.bytes }
    }
}

public struct CleanupResult: Sendable {
    public var ops: [Operation] = []
    public var moved = 0
    public var trashed = 0
    public var trashedBytes: Int64 = 0
    /// How many of the trashed files were duplicates.
    public var duplicates = 0
    public var folders: Set<String> = []
    public var problems: [String] = []

    public init() {}
}

public enum Cleanup {
    /// Trash first, then sort. Every change is recorded for undo.
    ///
    /// A likely duplicate (only in iCloud, so never read) goes to the Trash only once `confirm` says
    /// it's byte for byte the same as the copy that stays. Without a confirm, or if they differ, it's
    /// put away like any other file: Tidy never trashes on a guess.
    /// `sortUnconfirmed`: a likely duplicate that turns out to differ is put away in its folder (a
    /// tidy) or left exactly where it is (Tidy Storage, which only ever trashes).
    public static func apply(_ plan: CleanupPlan, mover: Mover, confirm: ((FileItem) -> Bool)? = nil,
                             sortUnconfirmed: Bool = true,
                             progress: ((Int, Int) -> Void)? = nil) -> CleanupResult {
        var r = CleanupResult()
        let trash = plan.toTrash
        let trashPaths = Set(trash.map { $0.url.path })
        var moves = plan.toMove
        let total = trash.count + moves.count
        var done = 0
        for it in trash {
            // re-check: never trash something that changed since the scan
            if let m = (try? it.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, let was = it.modified,
               abs(m.timeIntervalSince(was)) > 1 {
                r.problems.append("\(it.name) changed since the scan, left alone"); done += 1; progress?(done, total); continue
            }
            // a copy only goes because another copy stays: that copy must still be there, and not be
            // on its way to the Trash in this same cleanup
            if it.flag?.isDuplicate == true, let orig = it.flag?.original,
               !FileManager.default.fileExists(atPath: orig) || trashPaths.contains(orig) {
                let other = URL(fileURLWithPath: orig).lastPathComponent
                r.problems.append("\(it.name) left alone: the copy it matches (\u{201C}\(other)\u{201D}) isn\u{2019}t staying")
                done += 1; progress?(done, total); continue
            }
            if it.flag?.kind == .likelyDuplicate, confirm?(it) != true {
                let other = it.flag?.original.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "the other copy"
                if it.category != nil && sortUnconfirmed {
                    // counted when it's put away below
                    r.problems.append("\(it.name) isn\u{2019}t the same as \u{201C}\(other)\u{201D}, so it was put away instead")
                    moves.append(it)
                    continue
                }
                r.problems.append("\(it.name) isn\u{2019}t the same as \u{201C}\(other)\u{201D}, left alone")
                done += 1; progress?(done, total); continue
            }
            do {
                r.ops.append(try mover.trash(it.url, bytes: it.bytes))
                r.trashed += 1
                r.trashedBytes += it.bytes
                if it.flag?.isDuplicate == true { r.duplicates += 1 }
            } catch { r.problems.append(FileProblem.plain(error, name: it.name, action: .trash)) }
            done += 1; progress?(done, total)
        }
        for it in moves {
            guard let cat = it.category else { continue }
            // re-check: never move something that changed since the scan
            if let m = (try? it.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, let was = it.modified,
               abs(m.timeIntervalSince(was)) > 1 {
                r.problems.append("\(it.name) changed since the scan, left alone"); done += 1; continue
            }
            do {
                r.ops += try mover.move(it.url, into: cat.folderName, bytes: it.bytes)
                r.moved += 1
                r.folders.insert(cat.folderName)
            } catch { r.problems.append(FileProblem.plain(error, name: it.name, action: .move(into: cat.folderName))) }
            done += 1; progress?(done, total)
        }
        return r
    }
}

/// The byte-for-byte check behind a likely duplicate.
public enum DuplicateCheck {
    /// Downloads just these two files from iCloud if they aren't on this Mac (waiting up to `timeout`),
    /// then compares every byte. Not downloaded in time, or different: false.
    public static func sameContent(_ a: URL, _ b: URL, timeout: TimeInterval = 30) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: a.path), fm.fileExists(atPath: b.path) else { return false }
        for u in [a, b] where Scanner.isDataless(u) { try? fm.startDownloadingUbiquitousItem(at: u) }
        let deadline = Date().addingTimeInterval(timeout)
        while Scanner.isDataless(a) || Scanner.isDataless(b) {
            if Date() > deadline { return false }
            Thread.sleep(forTimeInterval: 0.2)
        }
        let sa = (try? a.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        guard sa != nil, sa == (try? b.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return false }
        guard let ha = Hashing.sha256(a) else { return false }
        return ha == Hashing.sha256(b)
    }

    /// The confirm Cleanup.apply uses in the app: the file against the copy that stays.
    public static func confirm(_ it: FileItem) -> Bool {
        guard let o = it.flag?.original else { return false }
        return sameContent(it.url, URL(fileURLWithPath: o))
    }
}
