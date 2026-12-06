#if TIDY_DEV
import AppKit
import TidyCore

/// Checks that drive the real app end to end. Builds from source only, and only in a test copy
/// (TIDY_SUPPORT, with its own folders and TIDY_TRASH), never on your own files.
@MainActor
enum DevChecks {
    /// --trash-undo-check <png> [while-naming]: a screenshot lands and gets its card; once Tidy has
    /// named it (or at once, while it's still naming), the card's Trash sends it to the Trash and the
    /// card goes. Seconds later, the note's Undo has to put it back and show it on a card again.
    /// Prints PASS or FAIL and quits.
    static func trashUndo(image: URL, whileNaming: Bool = false) {
        let model = AppModel.shared
        guard model.env.isTest, Dev.env("TIDY_TRASH") != nil else {
            print("FAIL: run it in a test copy (TIDY_SUPPORT and TIDY_TRASH)"); exit(2)
        }
        model.showNamingCard = true
        model.nameScreenshots = true
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' h.mm.ss a"
        let shot = model.env.screenshots.appendingPathComponent("Screenshot \(f.string(from: Date())).png")
        func fail(_ why: String) -> Never { print("FAIL: \(why)"); exit(1) }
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
            exit(trashed && back && onCard ? 0 : 1)
        }
    }
}
#endif
