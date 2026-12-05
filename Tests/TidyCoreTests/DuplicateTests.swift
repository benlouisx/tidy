import Foundation
import Testing
@testable import TidyCore

/// Duplicates: files only in iCloud, files already in the folder they'd go to, the check
/// before a likely duplicate is trashed, and plain wording.
@Suite struct DuplicateTests {
    /// A throwaway folder with files dated three days ago (fresh files are skipped by the scan).
    final class Folder {
        let root: URL
        let trash: URL
        init() throws {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("tidy-dup-\(UUID().uuidString)")
            root = base.appendingPathComponent("Desktop")
            trash = base.appendingPathComponent("Trash")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        }
        func file(_ path: String, _ body: String) throws {
            let u = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: u, atomically: true, encoding: .utf8)
            let old = Date().addingTimeInterval(-3 * 86400)
            try FileManager.default.setAttributes([.modificationDate: old, .creationDate: old], ofItemAtPath: u.path)
        }
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }
        deinit { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    }

    /// /var and /private/var are the same folder.
    func real(_ p: String?) -> String? { p.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } }

    /// A scanner that treats the named files as only in iCloud.
    func scanner(icloud: Set<String>) -> TidyCore.Scanner {
        var s = TidyCore.Scanner(appDirs: [])
        s.isDatalessCheck = { icloud.contains($0.lastPathComponent) }
        return s
    }

    @Test func iCloudCopiesAreLikelyDuplicates() throws {
        let f = try Folder()
        try f.file("chart.png", "same-size-body")
        try f.file("chart 2.png", "same-size-body")     // only in iCloud: can't be read
        try f.file("draft.txt", "first version!")
        try f.file("draft 2.txt", "second version")     // same size, different words, both here
        try f.file("other.png", "same-size-bodX")       // same size, unrelated name, other bytes
        let scan = try scanner(icloud: ["chart 2.png"]).scan(f.root)
        func flag(_ n: String) -> Flag? { scan.items.first { $0.name == n }?.flag }

        #expect(flag("chart 2.png")?.kind == .likelyDuplicate)
        #expect(flag("chart 2.png")?.suggestTrash == true)
        #expect(real(flag("chart 2.png")?.original) == real(f.root.appendingPathComponent("chart.png").path))
        #expect(flag("chart.png") == nil)       // the copy that stays
        #expect(flag("draft 2.txt") == nil)     // read and compared: not the same
        #expect(flag("other.png") == nil)       // a name that doesn't match is never a guess
    }

    @Test func alreadyInItsFolderGoesToTheTrash() throws {
        let f = try Folder()
        let shot = "Screenshot 2026-11-26 at 9.41.12 AM.png"
        try f.file(shot, "the same picture")
        try f.file("Screenshots/\(shot)", "the same picture")
        try f.file("photo.jpg", "jpeg body one")
        try f.file("Images/photo.jpg", "jpeg body two")    // same size, different picture
        try f.file("clip.mov", "movie-bytes")
        try f.file("Video/clip.mov", "movie-bytes")         // only in iCloud
        let scan = try scanner(icloud: ["clip.mov"]).scan(f.root)
        func flag(_ n: String) -> Flag? { scan.items.first { $0.name == n }?.flag }

        #expect(flag(shot)?.kind == .duplicate)
        #expect(flag(shot)?.detail == "Already in Screenshots as \u{201C}\(shot)\u{201D}")
        #expect(real(flag(shot)?.original) == real(f.root.appendingPathComponent("Screenshots/\(shot)").path))
        #expect(flag("photo.jpg") == nil)
        #expect(flag("clip.mov")?.kind == .likelyDuplicate)

        // the duplicate goes to the Trash instead of moving in as "name 2"
        let result = Cleanup.apply(CleanupPlan(scan: scan), mover: Mover(root: f.root, trasher: FolderTrasher(dir: f.trash)),
                                   confirm: { _ in true })
        #expect(!f.exists("Screenshots/Screenshot 2026-11-26 at 9.41.12 AM 2.png"))
        #expect(!f.exists(shot))
        #expect(f.exists("Images/photo 2.jpg"))
        #expect(result.duplicates == 2)
    }

    @Test func likelyDuplicateIsCheckedBeforeTheTrash() throws {
        let f = try Folder()
        try f.file("chart.png", "same-size-body")
        try f.file("chart 2.png", "same-size-body")
        let scan = try scanner(icloud: ["chart 2.png"]).scan(f.root)
        let mover = Mover(root: f.root, trasher: FolderTrasher(dir: f.trash))

        // the check says they differ: put away, never trashed
        var asked: [String] = []
        let kept = Cleanup.apply(CleanupPlan(scan: scan), mover: mover, confirm: { asked.append($0.name); return false })
        #expect(asked == ["chart 2.png"])
        #expect(kept.trashed == 0 && kept.duplicates == 0)
        #expect(f.exists("Images/chart 2.png"))
        #expect(kept.problems.contains { $0.contains("isn\u{2019}t the same as") })
    }

    @Test func likelyDuplicateWithoutACheckIsKept() throws {
        let f = try Folder()
        try f.file("chart.png", "same-size-body")
        try f.file("chart 2.png", "same-size-body")
        let scan = try scanner(icloud: ["chart 2.png"]).scan(f.root)
        // no confirm at all: Tidy never trashes on a guess
        let r = Cleanup.apply(CleanupPlan(scan: scan), mover: Mover(root: f.root, trasher: FolderTrasher(dir: f.trash)))
        #expect(r.trashed == 0)
        #expect(f.exists("Images/chart 2.png"))
    }

    @Test func confirmedLikelyDuplicateGoes() throws {
        let f = try Folder()
        try f.file("chart.png", "same-size-body")
        try f.file("chart 2.png", "same-size-body")
        let scan = try scanner(icloud: ["chart 2.png"]).scan(f.root)
        let r = Cleanup.apply(CleanupPlan(scan: scan), mover: Mover(root: f.root, trasher: FolderTrasher(dir: f.trash)),
                              confirm: { DuplicateCheck.confirm($0) })   // both really here, so it can read them
        #expect(r.trashed == 1 && r.duplicates == 1)
        #expect(f.exists("Images/chart.png"))
        #expect(!f.exists("chart 2.png"))
    }

    @Test func sameContentReadsEveryByte() throws {
        let f = try Folder()
        try f.file("a.txt", "abcdef")
        try f.file("b.txt", "abcdef")
        try f.file("c.txt", "abcdeg")
        #expect(DuplicateCheck.sameContent(f.root.appendingPathComponent("a.txt"), f.root.appendingPathComponent("b.txt")))
        #expect(!DuplicateCheck.sameContent(f.root.appendingPathComponent("a.txt"), f.root.appendingPathComponent("c.txt")))
        #expect(!DuplicateCheck.sameContent(f.root.appendingPathComponent("a.txt"), f.root.appendingPathComponent("missing.txt")))
    }

    @Test func duplicatesInsideTidyFolders() throws {
        let f = try Folder()
        try f.file("Images/pic.png", "picture body")
        try f.file("Images/pic (1).png", "picture body")       // exact copy, already filed
        try f.file("Images/IMG_2695.PNG", "phone shot")
        try f.file("Images/IMG_2695 (1).PNG", "phone shot")    // only in iCloud
        try f.file("Images/other.png", "picture bodY")         // same size, different
        try f.file("Projects/a.txt", "same words")
        try f.file("Projects/a 2.txt", "same words")           // not a Tidy folder: never looked in
        let scan = try scanner(icloud: ["IMG_2695 (1).PNG"]).scan(f.root)
        func item(_ n: String) -> FileItem? { scan.items.first { $0.name == n } }

        #expect(item("pic (1).png")?.flag?.kind == .duplicate)
        #expect(item("pic (1).png")?.flag?.detail == "Same file as \u{201C}pic.png\u{201D} in Images")
        #expect(item("pic (1).png")?.category == nil)            // filed already: it only ever goes to the Trash
        #expect(item("IMG_2695 (1).PNG")?.flag?.kind == .likelyDuplicate)
        #expect(item("pic.png") == nil && item("other.png") == nil && item("IMG_2695.PNG") == nil)
        #expect(item("a 2.txt") == nil)
        #expect(scan.sortable.isEmpty)

        // the check says the iCloud copy differs: it stays in Images, untouched
        let r = Cleanup.apply(CleanupPlan(scan: scan), mover: Mover(root: f.root, trasher: FolderTrasher(dir: f.trash)),
                              confirm: { _ in false })
        #expect(r.trashed == 1 && r.duplicates == 1 && r.moved == 0)
        #expect(!f.exists("Images/pic (1).png") && f.exists("Images/pic.png"))
        #expect(f.exists("Images/IMG_2695 (1).PNG"))
        #expect(FileManager.default.fileExists(atPath: f.trash.appendingPathComponent("pic (1).png").path))
    }

    @Test func undoPutsAFolderDuplicateBack() throws {
        let f = try Folder()
        try f.file("Documents/lease.pdf", "lease body")
        try f.file("Documents/lease 2.pdf", "lease body")
        let scan = try scanner(icloud: []).scan(f.root)
        let trasher = FolderTrasher(dir: f.trash)
        let r = Cleanup.apply(CleanupPlan(scan: scan), mover: Mover(root: f.root, trasher: trasher))
        #expect(r.duplicates == 1 && !f.exists("Documents/lease 2.pdf"))
        let rep = Undo.reverse(r.ops, trasher: trasher)
        #expect(rep.problems.isEmpty)
        #expect(f.exists("Documents/lease 2.pdf"))
    }

    @Test func quickTidyOnlySortsAndDropsDuplicates() throws {
        let f = try Folder()
        try f.file("chart.png", "chart body")
        try f.file("chart 2.png", "chart body")                 // duplicate: goes
        try f.file("Photos from Dana.zip", "zip body")          // already unzipped: stays for review
        try f.file("Photos from Dana/1.jpg", "jpeg")
        try f.file("notes.txt", "plain notes")
        let scan = try scanner(icloud: []).scan(f.root)
        #expect(scan.items.first { $0.name == "Photos from Dana.zip" }?.flag?.kind == .unzipped)
        let plan = CleanupPlan.quick(scan)
        #expect(plan.toTrash.map(\.name) == ["chart 2.png"])
        #expect(!plan.toMove.contains { $0.name == "Photos from Dana.zip" })
        let r = Cleanup.apply(plan, mover: Mover(root: f.root, trasher: FolderTrasher(dir: f.trash)))
        #expect(r.duplicates == 1 && r.trashed == 1)
        #expect(f.exists("Photos from Dana.zip"))               // untouched, still on the Desktop
        #expect(f.exists("Images/chart.png") && f.exists("Documents/notes.txt"))
    }

    @Test func plainWords() {
        #expect(FlagKind.duplicate.label == "Duplicate")
        #expect(Fmt.trashCount(12, duplicates: 12) == "12 duplicates")
        #expect(Fmt.trashCount(1, duplicates: 1) == "1 duplicate")
        #expect(Fmt.trashCount(3, duplicates: 0) == "3 files")
        #expect(Fmt.trashCount(15, duplicates: 12) == "12 duplicates and 3 other files")
        #expect(Fmt.trashCount(13, duplicates: 12) == "12 duplicates and 1 other file")
    }
}
