import CryptoKit
import Foundation
import Testing
@testable import TidyCore

@Suite struct RuleTests {
    @Test func installerKeys() {
        #expect(Rules.installerKey("Lumen-4.2") == "lumen")
        #expect(Rules.installerKey("Visual Studio Code-darwin-arm64") == "visualstudiocode")
        #expect(Rules.installerKey("Figma-mac") == "figma")
        #expect(Rules.installerKey("Setup-4.2.1") == nil)
        #expect(Rules.installerKey("Install Paperline") == "paperline")
        #expect(Rules.installerKey("Lumen Pro Trial Notes") == "lumenprotrialnotes")
        #expect(Rules.installerKey("ab-1.0") == nil)
    }

    @Test func copiesAndStems() {
        #expect(Rules.baseStem("lease-renewal (1)") == "lease-renewal")
        #expect(Rules.baseStem("Report copy 2") == "Report")
        #expect(Rules.hasCopySuffix("invoice-0921 (2)"))
        #expect(!Rules.hasCopySuffix("invoice-0921"))
        #expect(Rules.splitExt("Lumen.app", isDirectory: true).ext == "app")
        #expect(Rules.splitExt("Photos 2026.11", isDirectory: true).ext == "")
        #expect(Rules.splitExt(".hidden").ext == "")
    }

    @Test func categories() {
        #expect(Rules.category(name: "Screenshot 2026-11-28 at 9.41.12 AM.png", ext: "png", isDirectory: false, isPackage: false, isScreenCapture: false) == .screenshots)
        #expect(Rules.category(name: "photo.png", ext: "png", isDirectory: false, isPackage: false, isScreenCapture: true) == .screenshots)
        #expect(Rules.category(name: "Screen Recording 2026-11-28 at 9.41.12 AM.mov", ext: "mov", isDirectory: false, isPackage: false, isScreenCapture: false) == .screenRecordings)
        #expect(Rules.category(name: "clip.mov", ext: "mov", isDirectory: false, isPackage: false, isScreenCapture: true) == .screenRecordings)
        #expect(Rules.category(name: "trailer.mov", ext: "mov", isDirectory: false, isPackage: false, isScreenCapture: false) == .video)
        #expect(Rules.category(name: "photo.png", ext: "png", isDirectory: false, isPackage: false, isScreenCapture: false) == .images)
        #expect(Rules.category(name: "deck.key", ext: "key", isDirectory: true, isPackage: true, isScreenCapture: false) == .presentations)
        #expect(Rules.category(name: "Projects", ext: "", isDirectory: true, isPackage: false, isScreenCapture: false) == nil)
        #expect(Rules.category(name: "thing.xyz", ext: "xyz", isDirectory: false, isPackage: false, isScreenCapture: false) == .other)
    }

    @Test func screenshotNames() {
        #expect(ScreenshotNames.slug("Boarding Pass – JFK") == "boarding-pass-jfk")
        #expect(ScreenshotNames.slug("screenshot-of-figma-pricing-page.png") == "figma-pricing-page")
        #expect(ScreenshotNames.slug("Café menu\nsecond line") == "cafe-menu")
        #expect(ScreenshotNames.slug("2026 stripe invoice 1043") == "stripe-invoice-1043")
        #expect(ScreenshotNames.slug("a") == nil)
        #expect(ScreenshotNames.slug("trip-details-trip") == "trip-details")
        #expect(ScreenshotNames.slug("positano-text") == "positano")
        #expect(ScreenshotNames.fileName(original: "Screenshot 2026-11-28 at 9.41.12 AM.png", slug: "boarding-pass-jfk", created: nil)
                == "boarding-pass-jfk 2026-11-28 at 9.41.12 AM.png")
    }

    @Test func screenshotNamesKeepMacOSTime() {
        // the day and time exactly as macOS wrote them: its narrow space before PM, 24-hour clocks, its word for "at"
        #expect(ScreenshotNames.fileName(original: "Screenshot 2026-12-01 at 4.51.49\u{202F}PM.png", slug: "weekly-sync-summary", created: nil)
                == "weekly-sync-summary 2026-12-01 at 4.51.49\u{202F}PM.png")
        #expect(ScreenshotNames.fileName(original: "Screenshot 2026-12-01 at 16.51.49.png", slug: "weekly-sync", created: nil)
                == "weekly-sync 2026-12-01 at 16.51.49.png")
        #expect(ScreenshotNames.fileName(original: "Bildschirmfoto 2026-12-01 um 16.51.49.png", slug: "wochenplan", created: nil)
                == "wochenplan 2026-12-01 um 16.51.49.png")
        // no time in the name: the file's own time, in the Mac's time zone, written like macOS's
        let made = Date(timeIntervalSince1970: 1_764_600_082)   // 2025-12-01 14:41:22 UTC
        #expect(ScreenshotNames.fileName(original: "IMG_0412.PNG", slug: "dead-vlei", created: made, timeZone: TimeZone(identifier: "UTC")!)
                == "dead-vlei 2025-12-01 at 2.41.22\u{202F}PM.png")
        #expect(ScreenshotNames.fileName(original: "IMG_0412.PNG", slug: "dead-vlei", created: nil) == "dead-vlei.png")
    }

    @Test func screenshotNamesReadEitherOrder() {
        // words first; older names (day first) still read the same
        #expect(ScreenshotNames.split(stem: "weekly-sync-summary 2026-12-01 at 9.41.22\u{202F}AM") == ("weekly-sync-summary", "2026-12-01 at 9.41.22\u{202F}AM"))
        #expect(ScreenshotNames.split(stem: "weekly-sync 2026-12-01 at 16.51.49") == ("weekly-sync", "2026-12-01 at 16.51.49"))
        #expect(ScreenshotNames.split(stem: "Screenshot 2026-12-01 at 9.41.22 AM").words == "Screenshot")
        #expect(ScreenshotNames.split(stem: "weekly-sync-summary 2026-12-01") == ("weekly-sync-summary", "2026-12-01"))
        #expect(ScreenshotNames.split(stem: "2026-11-28 boarding-pass-jfk") == ("boarding-pass-jfk", "2026-11-28"))
        #expect(ScreenshotNames.split(stem: "Q3 Board Deck") == ("Q3 Board Deck", nil))
        #expect(ScreenshotNames.split(stem: "report 2026") == ("report 2026", nil))
        #expect(ScreenshotNames.split(stem: "2026-12-01") == ("2026-12-01", nil))
        let fallback = ScreenshotNames.fileName(original: "IMG_0412.PNG", slug: "dead-vlei", created: Date(timeIntervalSince1970: 1_796_000_000))
        #expect(ScreenshotNames.split(stem: Rules.splitExt(fallback).stem).words == "dead-vlei")
    }
}

/// Builds a fake Downloads folder in a temp dir. Nothing outside it is touched.
final class Fixture {
    let base: URL
    let downloads: URL
    let apps: URL
    let trash: URL
    let outside: URL

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("tidy-test-\(UUID().uuidString)")
        downloads = base.appendingPathComponent("Downloads")
        apps = base.appendingPathComponent("Applications")
        trash = base.appendingPathComponent("Trash")
        outside = base.appendingPathComponent("outside.txt")
        let fm = FileManager.default
        for d in [downloads, apps, trash] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        try fm.createDirectory(at: apps.appendingPathComponent("Lumen.app/Contents"), withIntermediateDirectories: true)
        try fm.createDirectory(at: apps.appendingPathComponent("Utilities/Paperline.app"), withIntermediateDirectories: true)
        try "outside".write(to: outside, atomically: true, encoding: .utf8)
        let old = Date().addingTimeInterval(-3 * 86400)

        func file(_ name: String, _ body: String, date: Date = old) throws {
            let u = downloads.appendingPathComponent(name)
            try body.write(to: u, atomically: true, encoding: .utf8)
            try fm.setAttributes([.modificationDate: date, .creationDate: date], ofItemAtPath: u.path)
        }
        try file("Lumen-4.2.dmg", "dmg-bytes-lumen")
        try file("Install Paperline-arm64.pkg", "pkg-paperline")
        try file("Setup-4.2.1.dmg", "generic-setup")
        try file("Photos from Dana.zip", "zip-bytes")
        try fm.createDirectory(at: downloads.appendingPathComponent("Photos from Dana"), withIntermediateDirectories: true)
        try "jpeg".write(to: downloads.appendingPathComponent("Photos from Dana/1.jpg"), atomically: true, encoding: .utf8)
        try file("lease-renewal.pdf", "lease pdf body", date: old.addingTimeInterval(-100))
        try file("lease-renewal (1).pdf", "lease pdf body")
        try file("lease-renewal 2.pdf", "lease pdf body")
        try file("notes.txt", "different body same len")
        try file("big-video.crdownload", "partial")
        try file("Screenshot 2026-11-26 at 9.41.12 AM.png", "png")
        try file("budget.numbers.csv", "a,b")
        try file("fresh.pdf", "just arrived", date: Date())
        try file(".DS_Store", "hidden")
        try fm.createSymbolicLink(at: downloads.appendingPathComponent("link-out"), withDestinationURL: outside)
    }

    func snapshot() throws -> [String: String] {
        var out: [String: String] = [:]
        let e = FileManager.default.enumerator(at: downloads, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])!
        for case let u as URL in e {
            let rel = String(u.path.dropFirst(downloads.path.count))
            let rv = try u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if rv.isSymbolicLink == true { out[rel] = "link"; continue }
            if rv.isDirectory == true { out[rel] = "dir"; continue }
            let d = try Data(contentsOf: u)
            out[rel] = SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
        }
        return out
    }

    deinit { try? FileManager.default.removeItem(at: base) }
}

@Suite struct ScanApplyUndoTests {
    @Test func scanFlags() throws {
        let fx = try Fixture()
        let scan = try Scanner(appDirs: [fx.apps]).scan(fx.downloads)
        func flag(_ n: String) -> FlagKind? { scan.items.first { $0.name == n }?.flag?.kind }

        #expect(flag("Lumen-4.2.dmg") == .installed)
        #expect(flag("Install Paperline-arm64.pkg") == .installed)
        #expect(flag("Setup-4.2.1.dmg") == nil)
        #expect(flag("Photos from Dana.zip") == .unzipped)
        #expect(flag("big-video.crdownload") == .partial)
        #expect(flag("lease-renewal.pdf") == nil)
        #expect(flag("lease-renewal (1).pdf") == .duplicate)
        #expect(flag("lease-renewal 2.pdf") == .duplicate)
        #expect(flag("notes.txt") == nil)
        #expect(scan.items.first { $0.name == "Screenshot 2026-11-26 at 9.41.12 AM.png" }?.category == .screenshots)
        #expect(!scan.items.contains { $0.name == "fresh.pdf" })        // still downloading
        #expect(!scan.items.contains { $0.name == ".DS_Store" })        // hidden
        #expect(!scan.items.contains { $0.name == "link-out" })         // symlink
        #expect(!scan.items.contains { $0.name == "Photos from Dana" }) // plain folder stays
    }

    @Test func applyThenUndoRestoresExactly() throws {
        let fx = try Fixture()
        let before = try fx.snapshot()
        let outsideBefore = try String(contentsOf: fx.outside, encoding: .utf8)
        let scan = try Scanner(appDirs: [fx.apps]).scan(fx.downloads)
        let plan = CleanupPlan(scan: scan)
        let trasher = FolderTrasher(dir: fx.trash)
        let result = Cleanup.apply(plan, mover: Mover(root: fx.downloads, trasher: trasher))

        #expect(result.problems.isEmpty)
        #expect(result.trashed == 6)
        let top = try FileManager.default.contentsOfDirectory(atPath: fx.downloads.path).filter { !$0.hasPrefix(".") }.sorted()
        #expect(top.contains("Documents") && top.contains("Screenshots") && top.contains("fresh.pdf") && top.contains("Photos from Dana"))
        #expect(!top.contains("lease-renewal.pdf"))
        #expect(FileManager.default.fileExists(atPath: fx.downloads.appendingPathComponent("Documents/lease-renewal.pdf").path))

        let rep = Undo.reverse(result.ops, trasher: trasher)
        #expect(rep.problems.isEmpty && rep.putBackByHand.isEmpty)
        #expect(try fx.snapshot() == before)
        #expect(try String(contentsOf: fx.outside, encoding: .utf8) == outsideBefore)
    }

    @Test func keepingAFlaggedFileSortsIt() throws {
        let fx = try Fixture()
        let scan = try Scanner(appDirs: [fx.apps]).scan(fx.downloads)
        var plan = CleanupPlan(scan: scan)
        let dmg = scan.items.first { $0.name == "Lumen-4.2.dmg" }!
        plan.decisions[dmg.id] = .keep
        let result = Cleanup.apply(plan, mover: Mover(root: fx.downloads, trasher: FolderTrasher(dir: fx.trash)))
        #expect(result.trashed == 5)
        #expect(FileManager.default.fileExists(atPath: fx.downloads.appendingPathComponent("Installers/Lumen-4.2.dmg").path))
    }

    @Test func neverOverwrites() throws {
        let fx = try Fixture()
        let docs = fx.downloads.appendingPathComponent("Documents")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try "existing".write(to: docs.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let src = fx.downloads.appendingPathComponent("notes.txt")
        let ops = try Mover(root: fx.downloads, trasher: FolderTrasher(dir: fx.trash)).move(src, into: "Documents")
        #expect(ops.last?.to?.hasSuffix("Documents/notes 2.txt") == true)
        #expect(try String(contentsOf: docs.appendingPathComponent("notes.txt"), encoding: .utf8) == "existing")
    }

    @Test func refusesOutsideAndRoots() throws {
        let fx = try Fixture()
        let mover = Mover(root: fx.downloads, trasher: FolderTrasher(dir: fx.trash))
        #expect(throws: TidyError.self) { try mover.trash(fx.outside) }
        #expect(throws: TidyError.self) { try mover.move(fx.downloads.appendingPathComponent("link-out"), into: "Other") }
        #expect(throws: TidyError.self) { try mover.move(fx.downloads.appendingPathComponent("notes.txt"), into: "../escape") }
        #expect(throws: TidyError.self) { try Safety.checkRoot(FileManager.default.homeDirectoryForCurrentUser) }
        #expect(throws: TidyError.self) { try Safety.checkRoot(URL(fileURLWithPath: "/Applications")) }
    }
}
