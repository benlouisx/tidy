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
}
