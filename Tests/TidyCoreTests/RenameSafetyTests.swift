import Foundation
import Testing
@testable import TidyCore

@Suite struct RenameSafetyTests {
    let base: URL
    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("tidy-rename-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
    }

    var root: URL { base.appendingPathComponent("Downloads") }

    @Test func caseOnlyRenameKeepsTheName() throws {
        let f = root.appendingPathComponent("stripe-invoice.pdf")
        try Data("x".utf8).write(to: f)
        let mover = Mover(root: root, trasher: FolderTrasher(dir: base.appendingPathComponent("Trash")))
        let (op, dst) = try mover.rename(f, to: "Stripe-Invoice.pdf")
        #expect(dst.lastPathComponent == "Stripe-Invoice.pdf")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["Stripe-Invoice.pdf"])
        // and Undo brings the old case back, not "stripe-invoice 2.pdf"
        let rep = Undo.reverse([op], trasher: FolderTrasher(dir: base.appendingPathComponent("Trash")))
        #expect(rep.restored == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["stripe-invoice.pdf"])
    }

    @Test func renameNeverOverwrites() throws {
        try Data("a".utf8).write(to: root.appendingPathComponent("a.pdf"))
        try Data("b".utf8).write(to: root.appendingPathComponent("taken.pdf"))
        let mover = Mover(root: root, trasher: FolderTrasher(dir: base.appendingPathComponent("Trash")))
        let (_, dst) = try mover.rename(root.appendingPathComponent("a.pdf"), to: "taken.pdf")
        #expect(dst.lastPathComponent == "taken 2.pdf")
        #expect(try String(contentsOf: root.appendingPathComponent("taken.pdf"), encoding: .utf8) == "b")
    }

    @Test func undoLeavesAFolderThatGotAFile() throws {
        let dir = root.appendingPathComponent("Images")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: dir.appendingPathComponent("arrived-later.png"))
        _ = Undo.reverse([Operation(op: .mkdir, from: dir.path, to: nil)], trasher: FolderTrasher(dir: base.appendingPathComponent("Trash")))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("arrived-later.png").path))
    }
}
