import AppKit
import TidyCore

/// One file's trip from its old name to its new one, shared by screenshots and downloads.
/// You can name it yourself at any moment, even while Tidy is still working on a name: your name
/// always wins. Tidy's own name waits while you type, shows up as a hint, and only lands if you
/// close the box without saving. Every step goes into history, and Undo puts the old name back.
@MainActor
final class RenameFlow {
    private weak var card: PolaroidCard?
    private let mover: Mover
    private let root: URL
    private let kind: Run.Kind
    private let original: String
    private let toastSymbol: String
    private let quiet: Bool
    private(set) var current: URL
    private var run: Run?
    /// You named it yourself; remembered here too, so it holds after the card is gone.
    private var userNamed = false
    private let hadCard: Bool

    /// Files being named or with a card still up. The download sorter leaves these where they are,
    /// so a file never moves out from under its card.
    static var inUse: Set<String> = []

    var onNamed: ((Run) -> Void)?
    var onUndo: ((Run) -> Void)?
    /// so the folder watcher doesn't mistake the new name for a new file
    var onRenamedTo: ((String) -> Void)?

    /// quiet: no card and no notice (an earlier screenshot landing late); it's still in Recent with Undo.
    init(card: PolaroidCard?, file: URL, root: URL, mover: Mover, kind: Run.Kind, toastSymbol: String, quiet: Bool = false) {
        self.quiet = quiet
        self.card = card
        self.current = file
        self.original = file.lastPathComponent
        self.root = root
        self.mover = mover
        self.kind = kind
        self.toastSymbol = toastSymbol
        self.hadCard = card != nil
        RenameFlow.inUse.insert(file.path)
        card?.onClose = { [self] in RenameFlow.inUse.remove(self.current.path) }
        // the card keeps the flow alive; the flow only looks at the card
        card?.onRename = { [self] typed in self.manual(typed) }
        card?.onUndo = { [self] in self.undo() }
        card?.onTrash = { [self] in self.trashFile() }
        card?.onRestored = { [self] url, line in self.restored(url, line: line) }
    }

    /// The card's Trash button. The file goes to the Trash (never deleted), Tidy's name never lands on
    /// it, it's one line in history, and the note that says so has Undo.
    private func trashFile() {
        guard let card else { return }
        // stop Tidy's name from landing on it later
        userNamed = true
        card.pendingAuto = nil
        let file = current
        let bytes = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        guard FileManager.default.fileExists(atPath: file.path), let op = try? mover.trash(file, bytes: bytes) else {
            card.dismiss(); return
        }
        RenameFlow.inUse.remove(file.path)
        let r = Run(kind: kind, title: "Trashed \(file.lastPathComponent)", root: root.path, ops: [op])
        onNamed?(r)
        card.dismiss()
        // the note holds the app's Undo itself, not this flow (which goes with the card), and stays
        // a little longer than most: Undo puts the shot back and shows it on a card again
        let undo = onUndo
        HUD.shared.show(symbol: "trash", text: "\(file.lastPathComponent) moved to the Trash",
                        action: "Undo", hold: 8, run: { undo?(r) })
    }

    /// Your name, from the card's box.
    func manual(_ typed: String) {
        guard let card else { return }
        guard let name = NameRules.manualFileName(typed, original: original) else { card.cancelEditing(); return }
        userNamed = true
        card.userNamed = true
        card.pendingAuto = nil
        if name == current.lastPathComponent || rename(to: name) {
            card.finish(name: current.lastPathComponent)
        } else {
            // a file by that name is already there, or the file is gone
            card.finish(name: current.lastPathComponent == original ? nil : current.lastPathComponent)
        }
    }

    /// Tidy's name, when it's ready. nil: nothing honest came up, so the file keeps its name.
    func auto(_ fileName: String?) {
        if userNamed { return }
        guard let card else {
            // no card (or you closed it): rename, with a notice up top only if there never was a card
            defer { RenameFlow.inUse.remove(current.path) }
            if let f = fileName, rename(to: f), !quiet, !hadCard {
                // same here: nothing keeps this flow once it returns
                let r = run, undo = onUndo
                HUD.shared.show(symbol: toastSymbol, text: "\(original) \u{2192} \(current.lastPathComponent)") {
                    if let r { undo?(r) }
                }
            }
            return
        }
        if card.userNamed { return }
        if card.editing {
            // you're typing: offer it as a hint, and keep it for if you close without saving
            card.suggestion = fileName.map { f -> String in
                // "weekly-sync-summary 2026-12-01.png" -> "weekly-sync-summary": the words are the suggestion
                ScreenshotNames.split(stem: Rules.splitExt(f).stem).words
            }
            card.pendingAuto = { [weak self] in self?.auto(fileName) }
            return
        }
        guard let f = fileName, rename(to: f) else { card.finish(name: nil); return }
        card.finish(name: current.lastPathComponent)
    }

    /// The card's Undo: the old name comes back and the card stays, showing the shot under that name
    /// (AppModel.undo hands it back through `restored`), so you can name it yourself or close it.
    private func undo() {
        guard let card else { return }
        guard let run, let onUndo else { card.dismiss(); return }
        onUndo(run)
        // nothing came back to this card (the file was moved meanwhile): it goes as before
        if card.phase != .restored { card.dismiss() }
    }

    /// Undo put the file back here: this flow starts over with it, as if it had just landed and Tidy
    /// had kept its name. Your own name can still come; Tidy's never lands now.
    private func restored(_ url: URL, line: String) {
        RenameFlow.inUse.remove(current.path)
        RenameFlow.inUse.insert(url.path)
        current = url
        run = nil
        userNamed = false
        guard let card else { return }
        card.url = url
        card.original = url.lastPathComponent
        card.name = nil
        card.userNamed = false
        card.suggestion = nil
        card.pendingAuto = nil
        card.editing = false
        card.owner?.showRestored(card, line: line)
    }

    @discardableResult
    private func rename(to name: String) -> Bool {
        guard FileManager.default.fileExists(atPath: current.path),
              let (op, dst) = try? mover.rename(current, to: name) else { return false }
        RenameFlow.inUse.remove(current.path)
        RenameFlow.inUse.insert(dst.path)
        current = dst
        onRenamedTo?(dst.lastPathComponent)
        if run == nil {
            let r = Run(kind: kind, title: "\(original) \u{2192} \(dst.lastPathComponent)", root: root.path, ops: [op])
            run = r
            onNamed?(r)
        } else {
            // a later rename is its own line in history, and part of this card's Undo
            run?.ops.append(op)
            onNamed?(Run(kind: kind, title: "Renamed \(dst.lastPathComponent)", root: root.path, ops: [op]))
        }
        return true
    }
}
