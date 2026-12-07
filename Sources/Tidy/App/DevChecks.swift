#if TIDY_DEV
import AppKit
import TidyCore

/// Checks that drive the real app end to end. Builds from source only, and only in a test copy
/// (TIDY_SUPPORT, with its own folders and TIDY_TRASH), never on your own files.
@MainActor
enum DevChecks {
    /// Quits without leaving the screenshot listener (a process of its own) running.
    static func quit(_ code: Int32) -> Never {
        CaptureSignal.shared.stop()
        fflush(stdout)
        exit(code)
    }

    static func fail(_ why: String) -> Never { print("FAIL: \(why)"); quit(1) }

    /// A screenshot written fresh into the test folder, as a capture lands (a copy would keep the
    /// image's own, older creation time, and Tidy rightly takes a file like that for an earlier
    /// shot: no card). Returns once its card is up and Tidy has named it.
    private static func landShot(_ image: URL) async -> PolaroidCard? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' h.mm.ss a"
        let shot = AppModel.shared.env.screenshots.appendingPathComponent("Screenshot \(f.string(from: Date())).png")
        guard (try? Data(contentsOf: image).write(to: shot)) != nil else { return nil }
        for _ in 0..<120 {
            if let c = Polaroid.shared.cardForCheck, !c.waiting, c.phase != .naming { return c }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    /// --stuck-drag-check <png>: a card is up; a drag that macOS lost is still open (as after
    /// "SendDragIPCMessage failed"); a press on the card has to restart Tidy and bring the same
    /// shot back on a card, ready to drag. The restarted copy reports with --reopen-check.
    static func stuckDrag(image: URL) {
        let model = AppModel.shared
        guard model.env.isTest else { print("FAIL: run it in a test copy (TIDY_SUPPORT)"); quit(2) }
        model.showNamingCard = true
        model.nameScreenshots = true
        model.env.defaults.removeObject(forKey: "relaunchedAt")
        Task {
            try? await Task.sleep(for: .seconds(1))
            guard let card = await landShot(image) else { print("FAIL: no card"); quit(1) }
            let file = card.name.map { card.url.deletingLastPathComponent().appendingPathComponent($0) } ?? card.url
            print("card up: \(file.lastPathComponent)")
            // a press with no drag open is just a press
            if FileDrag.DragView.recoverIfStuck(file: file) { fail("restarted with no lost drag") }
            FileDrag.DragView.openSince = Date().addingTimeInterval(-5)
            Relaunch.testArgs = ["--reopen-check"]
            print("press on the card after a lost drag: restarting...")
            fflush(stdout)
            if !FileDrag.DragView.recoverIfStuck(file: file) { fail("didn't restart") }
        }
    }

    /// --reopen-check: the restarted copy says what card came back, then quits.
    static func reopenReport() {
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            let c = Polaroid.shared.cardForCheck
            let ok = c?.phase == .restored && c?.restoredLine == "Ready to drag" && c.map { FileManager.default.fileExists(atPath: $0.url.path) } == true
            print("after restart: \(c.map { "\($0.restoredLine) | \($0.url.lastPathComponent)" } ?? "no card")")
            print(ok ? "PASS" : "FAIL")
            quit(ok ? 0 : 1)
        }
    }
    /// --trash-undo-check <png> [while-naming]: a screenshot lands and gets its card; once Tidy has
    /// named it (or at once, while it's still naming), the card's Trash sends it to the Trash and the
    /// card goes. Seconds later, the note's Undo has to put it back and show it on a card again.
    /// Prints PASS or FAIL and quits.
    static func trashUndo(image: URL, whileNaming: Bool = false) {
        let model = AppModel.shared
        guard model.env.isTest, Dev.env("TIDY_TRASH") != nil else {
            print("FAIL: run it in a test copy (TIDY_SUPPORT and TIDY_TRASH)"); quit(2)
        }
        model.showNamingCard = true
        model.nameScreenshots = true
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' h.mm.ss a"
        let shot = model.env.screenshots.appendingPathComponent("Screenshot \(f.string(from: Date())).png")
        Task {
            try? await Task.sleep(for: .seconds(1))
            // written fresh, as a capture lands (a copy would keep the image's own, older creation
            // time, and Tidy rightly takes a file like that for an earlier shot: no card)
            do { try Data(contentsOf: image).write(to: shot) } catch { fail("couldn't write the shot: \(error)") }
            var card: PolaroidCard?
            for _ in 0..<120 {
                if let c = Polaroid.shared.cardForCheck, !c.waiting, whileNaming || c.phase != .naming { card = c; break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard let card else { fail("no card, or naming never finished") }
            let file = card.name.map { card.url.deletingLastPathComponent().appendingPathComponent($0) } ?? card.url
            print("card up: \(file.lastPathComponent)")
            card.onTrash?()
            let trashed = !FileManager.default.fileExists(atPath: file.path)
            // a person reads the note first; by then naming has finished too
            try? await Task.sleep(for: .seconds(whileNaming ? 4 : 2))
            HUD.shared.clickActionForCheck()
            try? await Task.sleep(for: .seconds(1))
            let back = FileManager.default.fileExists(atPath: file.path)
            let c = Polaroid.shared.cardForCheck
            let onCard = c?.phase == .restored && c?.url.path == file.path
            print("in the Trash: \(trashed) | back after Undo: \(back) | on a card again: \(onCard) (\(c.map { $0.restoredLine } ?? "no card"))")
            print(trashed && back && onCard ? "PASS" : "FAIL")
            try? await Task.sleep(for: .seconds(3))
            quit(trashed && back && onCard ? 0 : 1)
        }
    }
}
#endif
