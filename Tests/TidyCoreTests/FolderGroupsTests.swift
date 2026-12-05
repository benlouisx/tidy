import Foundation
import Testing
@testable import TidyCore

@Suite struct FolderGroupsTests {
    // a Desktop like a real one (made-up names)
    let desk = ["Archives", "Code", "Documents", "FIG-Bakery-V2", "FIG-Bakery-Website", "Harbor Studio", "Harbor Studio - GitHub upload",
                "Harbor Studio - icon options", "Images", "Invoices", "Orbit-Share-Cards", "Orbit-Share-Cards 2",
                "Fernpost-icon", "Book Club CRM", "Screenshots", "Pine Studio", "all-sketches", "fernpost", "fernpost 2"]

    @Test func plainRequestBecomesMoves() {
        let m = FolderGroups.parse("put my pine studio and any design folders like orbit fernpost in harbor studio folders", folders: desk)
        let names = Set(m.map(\.folder))
        #expect(m.allSatisfy { $0.into == "Harbor Studio" })
        #expect(names == ["Pine Studio", "Orbit-Share-Cards", "Orbit-Share-Cards 2", "Fernpost-icon", "fernpost", "fernpost 2"])
    }

    @Test func newFolderWhenTheTargetIsNew() {
        let m = FolderGroups.parse("Put FIG-Bakery-V2 and FIG-Bakery-Website into a new folder called FIG", folders: desk)
        #expect(m.map(\.into) == ["FIG", "FIG"])
        #expect(Set(m.map(\.folder)) == ["FIG-Bakery-V2", "FIG-Bakery-Website"])
    }

    @Test func nothingSillyGetsThrough() {
        // into itself, made-up folders, a target that is also moving
        let moves = [FolderGroups.Move(folder: "Harbor Studio", into: "harbor studio"),
                     FolderGroups.Move(folder: "Clients", into: "Harbor Studio"),
                     FolderGroups.Move(folder: "Pine Studio", into: "Harbor Studio"),
                     FolderGroups.Move(folder: "Harbor Studio", into: "Archives")]
        let v = FolderGroups.valid(moves, folders: desk)
        #expect(v == [FolderGroups.Move(folder: "Pine Studio", into: "Harbor Studio")])
    }

    @Test func matchingIgnoresCaseAndDashes() {
        #expect(FolderGroups.match("harbor studio folder", in: desk) == "Harbor Studio")
        #expect(FolderGroups.match("book club crm", in: desk) == "Book Club CRM")
        #expect(FolderGroups.match("nowhere", in: desk) == nil)
    }

    @Test func groupingMovesAndUndoPutsBack() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tidy-groups-\(UUID().uuidString)")
        let fm = FileManager.default
        for f in ["Harbor Studio", "Pine Studio", "fernpost"] {
            try fm.createDirectory(at: root.appendingPathComponent(f), withIntermediateDirectories: true)
            try "x".write(to: root.appendingPathComponent(f).appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        }
        defer { try? fm.removeItem(at: root) }
        let moves = FolderGroups.parse("pine studio and fernpost into harbor studio", folders: FolderGroups.folders(in: root))
        let (ops, problems) = FolderGroups.apply(moves, root: root, mover: Mover(root: root, trasher: FolderTrasher(dir: root.appendingPathComponent(".trash"))))
        #expect(problems.isEmpty)
        #expect(fm.fileExists(atPath: root.appendingPathComponent("Harbor Studio/Pine Studio/a.txt").path))
        #expect(fm.fileExists(atPath: root.appendingPathComponent("Harbor Studio/fernpost/a.txt").path))
        _ = Undo.reverse(ops, trasher: FolderTrasher(dir: root.appendingPathComponent(".trash")))
        #expect(fm.fileExists(atPath: root.appendingPathComponent("Pine Studio/a.txt").path))
        #expect(fm.fileExists(atPath: root.appendingPathComponent("fernpost/a.txt").path))
    }
}
