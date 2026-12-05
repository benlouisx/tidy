import AppKit
import Observation
import SwiftUI
import TidyCore

@MainActor @Observable
final class CleanupSession {
    enum Stage {
        case scanning
        case ready
        case applying(done: Int, total: Int)
        case done(CleanupResult, Run)
        case failed(String)
    }

    enum Pane: Hashable {
        case overview, deck, folders
        case category(Category)
        case tag(String)
        case windows
        case groups
    }

    let root: URL
    let tags = TagStore()
    var stage: Stage = .scanning
    var plan: CleanupPlan?
    var pane: Pane = .overview
    var deckIndex = 0
    var lastDecision: (id: String, decision: Decision)?
    var confirming = false
    private var undoStack: [(index: Int, id: String, previous: Decision?)] = []

    init(root: URL) { self.root = root }

    var title: String {
        root.path == FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads").path ? "Downloads" : root.lastPathComponent
    }

    var cards: [FileItem] { plan?.trashCandidates ?? [] }
    var currentCard: FileItem? { deckIndex < cards.count ? cards[deckIndex] : nil }

    var reviewedTrash: [FileItem] { cards.prefix(deckIndex).filter { plan?.decisions[$0.id] == .trash } }
    var reviewedKeep: [FileItem] { cards.prefix(deckIndex).filter { plan?.decisions[$0.id] == .keep } }

    var subtitle: String {
        guard let plan else { return "" }
        if case .done = stage { return "Tidied" }
        if case .applying = stage { return "Sorting\u{2026}" }
        switch pane {
        case .deck:
            let n = cards.count
            return n == 0 ? "Nothing to review" : "\(min(deckIndex + 1, n)) of \(n) \u{00B7} \(Fmt.bytes(plan.trashBytes)) to Trash"
        case .windows:
            return "Gather open windows into one"
        case .groups:
            return "Put folders that belong together into one"
        case .overview:
            // the home screen says it all in its own words
            return ""
        default:
            // say what Apply will do, so the button never needs explaining
            let t = plan.toTrash.count, m = plan.toMove.count
            if t == 0 && m == 0 { return "Nothing to apply" }
            var parts: [String] = []
            if t > 0 { parts.append("\(t) to the Trash") }
            if m > 0 { parts.append("\(m) to sort") }
            return parts.joined(separator: " \u{00B7} ")
        }
    }

    func scan() {
        stage = .scanning
        let root = self.root
        let apps = AppModel.shared.env.appDirs
        Task.detached(priority: .userInitiated) {
            do {
                let scan = try Scanner(appDirs: apps).scan(root)
                let plan = CleanupPlan(scan: scan)
                await MainActor.run {
                    self.plan = plan
                    self.tags.load(scan.items)
                    self.deckIndex = 0
                    self.undoStack = []
                    self.stage = .ready
                }
            } catch {
                await MainActor.run { self.stage = .failed(error.localizedDescription) }
            }
        }
    }

    // MARK: deck

    func decide(_ d: Decision) {
        guard let card = currentCard else { return }
        undoStack.append((deckIndex, card.id, plan?.decisions[card.id]))
        plan?.decisions[card.id] = d
        lastDecision = (card.id, d)
        deckIndex += 1
    }

    func undoDecision() {
        guard let last = undoStack.popLast() else { return }
        plan?.decisions[last.id] = last.previous
        deckIndex = last.index
        lastDecision = nil
    }

    // MARK: folders

    func isIncluded(_ it: FileItem) -> Bool { !(plan?.excluded.contains(it.id) ?? false) }

    func setIncluded(_ it: FileItem, _ on: Bool) {
        if on { plan?.excluded.remove(it.id) } else { plan?.excluded.insert(it.id) }
    }

    func setIncluded(_ items: [FileItem], _ on: Bool) {
        for it in items { setIncluded(it, on) }
    }

    /// Sets (or clears) a file's keep/trash decision directly, for trashing from Riffle and putting back.
    func setDecision(_ it: FileItem, _ d: Decision?) { plan?.decisions[it.id] = d }

    // MARK: apply

    var applySummary: String {
        guard let plan else { return "" }
        let moves = plan.toMove
        let folders = Set(moves.compactMap { $0.category }).count
        var parts: [String] = []
        if !moves.isEmpty { parts.append("\(Fmt.count(moves.count, "item")) get sorted into \(Fmt.count(folders, "folder"))") }
        if !plan.toTrash.isEmpty { parts.append("\(Fmt.trashCount(plan.toTrash.count, duplicates: plan.toTrash.filter { $0.flag?.isDuplicate == true }.count)) go to the Trash (\(Fmt.bytes(plan.trashBytes)))") }
        return parts.isEmpty ? "Nothing to change." : parts.joined(separator: " and ") + ". Nothing is deleted, and you can undo all of it."
    }

    /// The real Desktop (not a demo folder): Tidy lines its icons up too.
    var isDesktop: Bool { AppModel.shared.isRealDesktop(root) }

    /// The Desktop with nothing to sort or clear: Tidy still lines the icons up (never mid-tidy).
    var canLineUp: Bool {
        guard isDesktop, case .ready = stage else { return false }
        return true
    }

    func lineUpOnly() { if canLineUp { AppModel.shared.lineUpDesktop() } }

    var canApply: Bool {
        guard let plan, case .ready = stage else { return false }
        return !plan.toMove.isEmpty || !plan.toTrash.isEmpty
    }

    /// Where the Desktop's icons were before Tidy Desktop, so Undo puts them back too.
    private var desktopBefore: [DesktopLayout.Icon] = []

    func apply() {
        guard let plan else { return }
        let mover = Mover(root: root, trasher: AppModel.shared.env.trasher)
        let total = plan.toTrash.count + plan.toMove.count
        stage = .applying(done: 0, total: total)
        let root = self.root
        let desktop = AppModel.shared.isRealDesktop(root)
        if desktop && DesktopFlight.wanted {
            // the real Desktop: sorted on the Desktop itself, files flying into their folders
            Task { @MainActor in
                let (result, before) = await DesktopFlight.run(plan: plan, desktop: root) {
                    Cleanup.apply(plan, mover: mover, confirm: DuplicateCheck.confirm)
                }
                self.desktopBefore = before
                self.finish(result)
            }
            return
        }
        Task.detached(priority: .userInitiated) {
            let result = Cleanup.apply(plan, mover: mover, confirm: DuplicateCheck.confirm) { done, total in
                if done % 10 == 0 || done == total {
                    Task { @MainActor in self.stage = .applying(done: done, total: total) }
                }
            }
            // the Desktop with Reduce Motion on: no show, but the icons still line up
            if desktop { _ = DesktopLayout.lineUp(desktop: root) }
            await MainActor.run { self.finish(result) }
        }
    }

    private func finish(_ result: CleanupResult) {
        var label = "Tidied \(title)"
        if result.moved > 0 { label += " \u{00B7} \(result.moved) sorted" }
        if result.trashed > 0 { label += " \u{00B7} \(Fmt.trashCount(result.trashed, duplicates: result.duplicates)) to the Trash" }
        let run = Run(kind: .cleanup, title: label, root: root.path, ops: result.ops)
        if !run.ops.isEmpty { AppModel.shared.record(run) }
        stage = .done(result, run)
        AppModel.shared.refreshSummary(force: true)
    }

    func undoApply() {
        guard case .done(_, let run) = stage else { return }
        AppModel.shared.undo(run)
        // back where they were on the Desktop, once Finder has seen them return
        let before = desktopBefore
        desktopBefore = []
        if !before.isEmpty {
            Task.detached(priority: .userInitiated) {
                try? await Task.sleep(for: .milliseconds(700))
                _ = DesktopLayout.setPositions(before)
            }
        }
        scan()
        pane = .overview
    }
}
