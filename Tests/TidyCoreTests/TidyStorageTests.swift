import Foundation
import Testing
@testable import TidyCore

/// Tidy Storage: only safe kinds are ticked, iCloud-only files never count as space on this
/// Mac, and applying only ever sends the chosen files to the Trash.
@Suite struct TidyStorageTests {
    final class Folder {
        let root: URL, trash: URL, apps: URL
        init() throws {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("tidy-storage-\(UUID().uuidString)")
            root = base.appendingPathComponent("Downloads")
            trash = base.appendingPathComponent("Trash")
            apps = base.appendingPathComponent("Applications")
            for d in [root, trash, apps] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
            try FileManager.default.createDirectory(at: apps.appendingPathComponent("Lumen.app/Contents"), withIntermediateDirectories: true)
        }
        func file(_ path: String, _ body: String, daysAgo: Double = 3) throws {
            let u = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: u, atomically: true, encoding: .utf8)
            let d = Date().addingTimeInterval(-daysAgo * 86400)
            try FileManager.default.setAttributes([.modificationDate: d, .creationDate: d], ofItemAtPath: u.path)
        }
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }
        func scanner(icloud: Set<String> = [], bigBytes: Int64? = nil) -> TidyCore.Scanner {
            var s = TidyCore.Scanner(appDirs: [apps])
            s.isDatalessCheck = { icloud.contains($0.lastPathComponent) }
            if let b = bigBytes { s.bigBytes = b; s.oldDays = 1 }
            return s
        }
        deinit { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    }

    func build(_ f: Folder) throws {
        try f.file("Lumen-4.2.dmg", "dmg bytes")                       // installer, app is installed
        try f.file("Photos from Dana.zip", "zip bytes")                // already unzipped
        try f.file("Photos from Dana/1.jpg", "jpeg")
        try f.file("lease.pdf", "lease body")
        try f.file("lease (1).pdf", "lease body")                      // duplicate
        try f.file("keynote.mov.crdownload", "partial", daysAgo: 3)    // never finished
        try f.file("wedding-footage.mov", String(repeating: "v", count: 4000), daysAgo: 200)   // big, old
        try f.file("notes.txt", "keep me")                              // ordinary: never offered
    }

    @Test func offersOnlyTrustedKindsAndTicksTheSafeOnes() throws {
        let f = try Folder(); try build(f)
        let items = TidyStorage.items([try f.scanner(bigBytes: 1000).scan(f.root)])
        func kind(_ n: String) -> TidyStorage.Kind? { items.first { $0.file.name == n }?.kind }
        #expect(kind("Lumen-4.2.dmg") == .installers)
        #expect(kind("Photos from Dana.zip") == .unzipped)
        #expect(kind("lease (1).pdf") == .duplicates)
        #expect(kind("keynote.mov.crdownload") == .unfinished)
        #expect(kind("wedding-footage.mov") == .oldBig)
        #expect(kind("notes.txt") == nil && kind("lease.pdf") == nil)
        let ticked = TidyStorage.defaultChoice(items)
        #expect(!ticked.contains { $0.hasSuffix("wedding-footage.mov") })   // big old files: only your pick
        #expect(ticked.count == 4)
    }

    @Test func iCloudOnlyFilesDontCountAsSpaceHere() throws {
        let f = try Folder()
        try f.file("chart.png", "same-size-body")
        try f.file("chart 2.png", "same-size-body")
        let items = TidyStorage.items([try f.scanner(icloud: ["chart 2.png"]).scan(f.root)])
        #expect(items.count == 1)
        #expect(items[0].kind == .duplicates && items[0].localBytes == 0)
    }

    @Test func applyingOnlyTrashesTheChosenFiles() throws {
        let f = try Folder(); try build(f)
        let scan = try f.scanner(bigBytes: 1000).scan(f.root)
        let chosen = TidyStorage.defaultChoice(TidyStorage.items([scan]))
        let r = Cleanup.apply(TidyStorage.plan(scan, trash: chosen), mover: Mover(root: f.root, trasher: FolderTrasher(dir: f.trash)),
                              confirm: { _ in true }, sortUnconfirmed: false)
        #expect(r.trashed == 4 && r.moved == 0)
        #expect(f.exists("wedding-footage.mov") && f.exists("notes.txt") && f.exists("lease.pdf"))   // nothing else touched
        #expect(!f.exists("Documents") && !f.exists("Images"))                                      // nothing sorted
        let rep = Undo.reverse(r.ops, trasher: FolderTrasher(dir: f.trash))
        #expect(rep.problems.isEmpty && f.exists("lease (1).pdf") && f.exists("Lumen-4.2.dmg"))
    }

    @Test func aLikelyDuplicateThatDiffersStaysPut() throws {
        let f = try Folder()
        try f.file("chart.png", "same-size-body")
        try f.file("chart 2.png", "same-size-body")
        let scan = try f.scanner(icloud: ["chart 2.png"]).scan(f.root)
        let chosen = TidyStorage.defaultChoice(TidyStorage.items([scan]))
        let r = Cleanup.apply(TidyStorage.plan(scan, trash: chosen), mover: Mover(root: f.root, trasher: FolderTrasher(dir: f.trash)),
                              confirm: { _ in false }, sortUnconfirmed: false)
        #expect(r.trashed == 0 && r.moved == 0)
        #expect(f.exists("chart 2.png"))          // not trashed, and not put away either
    }
}
