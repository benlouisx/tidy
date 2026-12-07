import Foundation
import Testing
@testable import TidyCore

/// Folders Tidy refuses to organize, and the limits on names it gives files.
struct SafetyTests {
    @Test func systemFoldersAreRefusedWithEverythingUnderThem() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let refused = [URL(fileURLWithPath: "/System/Library"), URL(fileURLWithPath: "/usr/local"),
                       URL(fileURLWithPath: "/Library/Preferences"), URL(fileURLWithPath: "/Applications/Utilities"),
                       home.appendingPathComponent("Library/Preferences"), home]
        for url in refused {
            #expect(throws: (any Error).self, "\(url.path) should be refused") { try Safety.checkRoot(url) }
        }
    }

    @Test func ordinaryAndTemporaryFoldersAreAllowed() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        try Safety.checkRoot(home.appendingPathComponent("Downloads"))
        try Safety.checkRoot(home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Projects"))
        try Safety.checkRoot(FileManager.default.temporaryDirectory.appendingPathComponent("tidy-safety-test"))
    }

    @Test func namesAreLimitedInBytesAndPlainCharacters() {
        #expect(Safety.isSafeName(String(repeating: "a", count: 240) ))
        #expect(!Safety.isSafeName(String(repeating: "a", count: 241)))
        // 100 Japanese characters are 300 bytes, over the disk's 255-byte limit
        #expect(!Safety.isSafeName(String(repeating: "\u{3042}", count: 100)))
        #expect(!Safety.isSafeName("two\nlines.png"))
        #expect(!Safety.isSafeName(".hidden"))
        #expect(!Safety.isSafeName("a/b"))
    }

    @Test func aCaseOnlyRenameNeverReplacesAnotherFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tidy-case-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("Report.pdf")
        try Data("one".utf8).write(to: a)
        // same file under another case on this (case-insensitive) disk
        #expect(Safety.isSameFile(a, dir.appendingPathComponent("report.pdf")) == true)
        let mover = Mover(root: dir, trasher: SystemTrasher())
        let (_, renamed) = try mover.rename(a, to: "report.pdf")
        #expect(renamed.lastPathComponent == "report.pdf")
        #expect(try String(contentsOf: renamed, encoding: .utf8) == "one")
    }

    /// history.json could be edited by another app: Undo never moves anything from or to outside the run's folder.
    @Test func undoLeavesPathsOutsideTheRunAlone() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("undo-\(UUID().uuidString)")
        let root = base.appendingPathComponent("Desk"), other = base.appendingPathComponent("Private")
        let trashDir = base.appendingPathComponent("Trash"), trasher = FolderTrasher(dir: trashDir)
        for d in [root, other, trashDir, root.appendingPathComponent("Images")] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        let secret = other.appendingPathComponent("taxes.pdf")
        try Data("x".utf8).write(to: secret)
        // a planted run that would "put back" a private file into the folder
        let planted = Operation(op: .move, from: root.appendingPathComponent("taxes.pdf").path, to: secret.path)
        #expect(Undo.reverse([planted], root: root.path, trasher: trasher).restored == 0)
        #expect(fm.fileExists(atPath: secret.path))
        // a run rooted at a refused folder does nothing at all
        #expect(Undo.reverse([planted], root: "/System", trasher: trasher).restored == 0)
        // inside the folder, Undo works as before
        let moved = root.appendingPathComponent("Images/a.png")
        try Data("y".utf8).write(to: moved)
        let ok = Operation(op: .move, from: root.appendingPathComponent("a.png").path, to: moved.path)
        #expect(Undo.reverse([ok], root: root.path, trasher: trasher).restored == 1)
        #expect(fm.fileExists(atPath: root.appendingPathComponent("a.png").path))
        // a trashed file comes back only out of the Trash
        let inTrash = trashDir.appendingPathComponent("b.png")
        try Data("z".utf8).write(to: inTrash)
        let from = root.appendingPathComponent("b.png").path
        #expect(Undo.allowed(Operation(op: .trash, from: from, to: inTrash.path), root: root, trasher: trasher))
        #expect(!Undo.allowed(Operation(op: .trash, from: from, to: secret.path), root: root, trasher: trasher))
        #expect(SystemTrasher().holds(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash/b.png")))
        #expect(!SystemTrasher().holds(URL(fileURLWithPath: NSHomeDirectory() + "/Documents/b.png")))
    }
}
