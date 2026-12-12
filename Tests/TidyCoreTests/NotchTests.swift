import CoreGraphics
import Foundation
import Testing
@testable import TidyCore

/// The notch: where it is, what a file dropped on it gets, and which files show under it.
struct NotchTests {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    @Test func notchIsTheGapBetweenTheMenuBarHalves() {
        let left = CGRect(x: 0, y: 950, width: 663, height: 32)
        let right = CGRect(x: 849, y: 950, width: 663, height: 32)
        let n = NotchLayout.notch(screen: screen, safeTop: 32, left: left, right: right)
        #expect(n == CGRect(x: 663, y: 950, width: 186, height: 32))
    }

    @Test func aScreenWithoutACameraHousingHasNoNotch() {
        #expect(NotchLayout.notch(screen: screen, safeTop: 0, left: nil, right: nil) == nil)
        // a safe area with nothing beside it (or halves that touch) isn't a notch either
        #expect(NotchLayout.notch(screen: screen, safeTop: 32, left: nil, right: nil) == nil)
        let half = CGRect(x: 0, y: 950, width: 756, height: 32)
        #expect(NotchLayout.notch(screen: screen, safeTop: 32, left: half, right: half.offsetBy(dx: 756, dy: 0)) == nil)
    }

    @Test func pointingAtTheNotchOrTheTopEdgeIsTheHotZone() {
        let n = CGRect(x: 663, y: 950, width: 186, height: 32)
        let withNotch = NotchLayout.hotZone(screen: screen, notch: n)
        #expect(withNotch.contains(CGPoint(x: 756, y: 981.5)))
        #expect(!withNotch.contains(CGPoint(x: 600, y: 970)))
        let plain = NotchLayout.hotZone(screen: screen, notch: nil)
        #expect(plain.contains(CGPoint(x: 756, y: 981)))
        // the menu bar just below the edge is not it
        #expect(!plain.contains(CGPoint(x: 756, y: 970)))
        #expect(!plain.contains(CGPoint(x: 400, y: 981)))
    }

    @Test func aDraggedFileNearTheTopMiddleBringsTheTargetOut() {
        #expect(NotchLayout.isNear(CGPoint(x: 756, y: 900), screen: screen))
        #expect(!NotchLayout.isNear(CGPoint(x: 756, y: 700), screen: screen))
        #expect(!NotchLayout.isNear(CGPoint(x: 200, y: 950), screen: screen))
        // it stays out a little longer on the way back
        #expect(NotchLayout.isNear(CGPoint(x: 756, y: 760), screen: screen, leaving: true))
        // another screen's pointer never counts
        #expect(!NotchLayout.isNear(CGPoint(x: 2300, y: 950), screen: screen))
    }

    @Test func onlyLooseFilesInTidysFoldersAreFiled() {
        let desk = URL(fileURLWithPath: "/Users/you/Desktop", isDirectory: true)
        let down = URL(fileURLWithPath: "/Users/you/Downloads", isDirectory: true)
        func v(_ path: String, dir: Bool = false, pkg: Bool = false) -> DropFiling.Verdict {
            DropFiling.verdict(for: URL(fileURLWithPath: path), isDirectory: dir, isPackage: pkg, roots: [desk, down])
        }
        #expect(v("/Users/you/Desktop/IMG_2775.PNG") == .file(root: desk))
        #expect(v("/Users/you/Downloads/document (3).pdf") == .file(root: down))
        #expect(v("/Users/you/Downloads/Documents/lease.pdf") == .alreadyTidy(folder: "Documents"))
        // a file inside a folder of your own is never pulled out of it
        #expect(v("/Users/you/Desktop/Harbor Studio/brief.pdf") == .outside)
        #expect(v("/Users/you/Documents/taxes.pdf") == .outside)
        #expect(v("/Users/you/Desktop/Harbor Studio", dir: true) == .folder)
        // a package (Keynote, an app) is one file
        #expect(v("/Users/you/Desktop/Deck.key", dir: true, pkg: true) == .file(root: desk))
    }

    @Test func recentFilesAreTheNewestThatAreStillThere() {
        func run(_ ops: [TidyCore.Operation], undone: Bool = false) -> Run {
            var r = Run(kind: .autoSort, title: "", root: "/d", ops: ops)
            r.undone = undone
            return r
        }
        let runs = [
            run([Operation(op: .rename, from: "/d/a.png", to: "/d/sync.png")]),
            run([Operation(op: .move, from: "/d/x.pdf", to: "/d/Documents/x.pdf")], undone: true),
            run([Operation(op: .mkdir, from: "/d/Images", to: nil),
                 Operation(op: .move, from: "/d/1.jpg", to: "/d/Images/1.jpg"),
                 Operation(op: .move, from: "/d/2.jpg", to: "/d/Images/2.jpg")]),
            run([Operation(op: .trash, from: "/d/old.dmg", to: "/t/old.dmg")]),
            run([Operation(op: .move, from: "/d/gone.zip", to: "/d/Archives/gone.zip")]),
            run([Operation(op: .rename, from: "/d/b.png", to: "/d/sync.png")]),
        ]
        let files = Recents.files(in: runs, limit: 5) { $0 != "/d/Archives/gone.zip" }
        #expect(files.map(\.path) == ["/d/sync.png", "/d/Images/2.jpg", "/d/Images/1.jpg"])
        #expect(Recents.files(in: runs, limit: 2) { _ in true }.count == 2)
    }

    @Test func foldersAreTheOnesUsedMost() {
        func run(_ to: [String], undone: Bool = false) -> Run {
            var r = Run(kind: .autoSort, title: "", root: "/d", ops: to.map { Operation(op: .move, from: "/d/x", to: $0) })
            r.undone = undone
            return r
        }
        let runs = [
            run(["/d/Documents/a.pdf"]),
            run(["/d/Images/1.jpg", "/d/Images/2.jpg", "/d/Archives/z.zip"]),
            run(["/d/Music/s.mp3", "/d/Music/t.mp3", "/d/Music/u.mp3"], undone: true),
            run(["/e/Images/3.jpg", "/d/Gone/g.txt", "/d/Gone/h.txt", "/d/Gone/i.txt"]),
            run(["/d/Images/4.jpg"]),
        ]
        let folders = Recents.folders(in: runs) { $0 != "/d/Gone" }
        // most used first; equal counts keep the one used last ahead; the same name in two places is two folders
        #expect(folders.map(\.path) == ["/d/Images", "/d/Documents", "/d/Archives", "/e/Images"])
        #expect(Recents.folders(in: runs, limit: 1) { _ in true }.map(\.path) == ["/d/Images"])
    }
}
