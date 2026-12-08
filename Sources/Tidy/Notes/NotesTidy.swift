import AppKit
import Foundation
import FoundationModels
import SwiftUI
import TidyCore

// Tidy Notes: files Apple Notes into folders by what each note is about.
// Same safety model as the file cleanup: nothing moves until Apply, notes are moved (never edited or
// deleted), locked notes are left alone, and Undo puts every note back where it was.
// Reading and moving go through Notes' own scripting (JavaScript for Automation via osascript), so
// macOS asks once for permission to control Notes. Sorting runs on this Mac: keywords first, then
// Apple's on-device model when Apple Intelligence is on. Nothing is uploaded.

struct NoteItem: Identifiable, Hashable {
    let id: String
    let title: String
    let body: String
    let folderId: String
    let folderName: String
    let accountId: String
    let accountName: String
    let inDefaultFolder: Bool
    let modified: Date?
}

/// The folders Tidy proposes, with their own pressed-in icons.
enum NoteShelf {
    static let starter = ["Work", "Ideas", "Lists", "Recipes", "Travel", "Money", "Health", "Home", "Learning", "Journal", "Other"]

    static let keywords: [String: [String]] = [
        "Recipes": ["recipe", "ingredients", "tbsp", "tsp", "teaspoon", "tablespoon", "cups", "oven", "bake", "preheat", "simmer", "minced", "garlic", "flour", "serves"],
        "Lists": ["groceries", "grocery", "to do", "todo", "to-do", "shopping list", "checklist", "packing", "buy:", "list"],
        "Travel": ["flight", "hotel", "airport", "itinerary", "booking", "trip", "passport", "check-in", "airbnb", "boarding", "terminal", "gate", "visa", "reservation"],
        "Money": ["invoice", "receipt", "paid", "budget", "tax", "bank", "payment", "expense", "salary", "rent due", "subscription", "refund", "$", "€", "£"],
        "Work": ["meeting", "agenda", "client", "project", "deadline", "standup", "sync", "proposal", "deck", "roadmap", "q1", "q2", "q3", "q4", "kpi", "launch", "hiring", "interview"],
        "Health": ["workout", "gym", "doctor", "sleep", "calories", "protein", "appointment", "meds", "dentist", "run ", "miles", "reps", "therapy", "symptoms"],
        "Ideas": ["idea", "ideas", "concept", "what if", "brainstorm", "could build", "app idea", "startup", "pitch", "name ideas"],
        "Learning": ["lecture", "chapter", "course", "learn", "summary", "book notes", "notes on", "quote", "takeaways", "study"],
        "Journal": ["today i", "feeling", "grateful", "dear diary", "this morning", "tonight", "i feel", "reflection"],
        "Home": ["lease", "landlord", "wifi", "plumber", "furniture", "apartment", "repair", "utilities", "move in", "moving", "garden"],
    ]

    /// Keyword pass: instant and deterministic. The model refines it afterwards.
    static func guess(_ n: NoteItem, among choices: [String]) -> String {
        let text = (n.title + "\n" + n.body.prefix(1200)).lowercased()
        var best = ("Other", 0)
        for (folder, words) in keywords where choices.contains(folder) {
            let score = words.reduce(0) { $0 + (text.contains($1) ? ($1.count > 3 ? 2 : 1) : 0) }
            if score > best.1 { best = (folder, score) }
        }
        // checkbox-y notes are lists even without the word
        if best.1 == 0 {
            let lines = n.body.split(separator: "\n")
            let bullets = lines.filter { $0.hasPrefix("- ") || $0.hasPrefix("• ") || $0.hasPrefix("* ") || $0.hasPrefix("[ ]") }.count
            if lines.count >= 3 && bullets * 2 >= lines.count, choices.contains("Lists") { return "Lists" }
        }
        // an existing folder named in the title wins over a weak guess
        for c in choices where !starter.contains(c) && best.1 < 2 && text.contains(c.lowercased()) { return c }
        return best.0
    }

    static func mark(for name: String) -> AnyShape { AnyShape(NoteGlyph(name: name)) }
}

/// Icons for note folders, same grid and weight as the file-kind icons.
struct NoteGlyph: Shape {
    let name: String

    func path(in r: CGRect) -> Path {
        let u = min(r.width, r.height) / 24
        let ox = r.midX - 12 * u, oy = r.midY - 12 * u
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * u, y: oy + y * u) }
        var p = Path()
        func line(_ pts: [(CGFloat, CGFloat)], close: Bool = false) {
            p.move(to: pt(pts[0].0, pts[0].1))
            for q in pts.dropFirst() { p.addLine(to: pt(q.0, q.1)) }
            if close { p.closeSubpath() }
        }
        func box(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ rad: CGFloat) {
            p.addRoundedRect(in: CGRect(origin: pt(x0, y0), size: CGSize(width: (x1 - x0) * u, height: (y1 - y0) * u)),
                             cornerSize: CGSize(width: rad * u, height: rad * u), style: .continuous)
        }
        func ring(_ x: CGFloat, _ y: CGFloat, _ rad: CGFloat) {
            p.addEllipse(in: CGRect(x: ox + (x - rad) * u, y: oy + (y - rad) * u, width: 2 * rad * u, height: 2 * rad * u))
        }
        switch name {
        case "Work":
            box(3, 8, 21, 20, 2.5); line([(9, 8), (9, 5), (15, 5), (15, 8)]); line([(3, 13.5), (21, 13.5)])
        case "Ideas":
            ring(12, 10, 6); line([(9.5, 17), (14.5, 17)]); line([(10.5, 20.5), (13.5, 20.5)])
        case "Lists":
            line([(3.5, 6.5), (5, 8), (7.5, 5)]); line([(10.5, 6.5), (20.5, 6.5)])
            line([(3.5, 12.5), (5, 14), (7.5, 11)]); line([(10.5, 12.5), (20.5, 12.5)])
            ring(5.5, 18.5, 0.6); line([(10.5, 18.5), (17, 18.5)])
        case "Recipes":
            box(4.5, 10.5, 19.5, 20, 3); line([(2.8, 10.5), (21.2, 10.5)])
            line([(9, 4), (9, 7)]); line([(12, 3), (12, 7)]); line([(15, 4), (15, 7)])
        case "Travel":
            line([(12, 3), (12, 19)]); line([(3, 13.5), (12, 9), (21, 13.5)]); line([(8.5, 21), (12, 19), (15.5, 21)])
        case "Money":
            ring(12, 12, 8.6)
            line([(14.6, 9.2), (12, 8.3), (9.5, 9.2), (9.5, 11), (14.5, 13), (14.5, 14.8), (12, 15.7), (9.4, 14.8)])
            line([(12, 6.2), (12, 7.6)]); line([(12, 16.4), (12, 17.8)])
        case "Health":
            p.move(to: pt(12, 20))
            p.addCurve(to: pt(3, 9.5), control1: pt(6.5, 16.5), control2: pt(3, 13))
            p.addCurve(to: pt(12, 7.5), control1: pt(3, 4.5), control2: pt(9.5, 3.6))
            p.addCurve(to: pt(21, 9.5), control1: pt(14.5, 3.6), control2: pt(21, 4.5))
            p.addCurve(to: pt(12, 20), control1: pt(21, 13), control2: pt(17.5, 16.5))
        case "Home":
            line([(3, 11.5), (12, 3.8), (21, 11.5)]); line([(5.5, 9.5), (5.5, 20), (18.5, 20), (18.5, 9.5)])
            line([(10, 20), (10, 14.5), (14, 14.5), (14, 20)])
        case "Learning":
            line([(12, 6), (12, 20)])
            line([(12, 6), (8, 4.5), (3, 5), (3, 18.5), (8, 18), (12, 20)])
            line([(12, 6), (16, 4.5), (21, 5), (21, 18.5), (16, 18), (12, 20)])
        case "Journal":
            line([(4, 20), (5, 15.5), (16.5, 4), (20, 7.5), (8.5, 19), (4, 20)], close: true); line([(14, 6.5), (17.5, 10)])
        case "Other":
            ring(5.5, 12, 0.5); ring(12, 12, 0.5); ring(18.5, 12, 0.5)
        default:            // a folder you already have: lines of text
            line([(5, 7), (19, 7)]); line([(5, 12), (19, 12)]); line([(5, 17), (14, 17)])
        }
        return p
    }
}

// MARK: - Talking to Notes

enum NotesBridge {
    struct Failure: Error { let message: String; let needsPermission: Bool }

    static let readScript = #"""
    function run(argv) {
      const Notes = Application('Notes');
      const out = [];
      const seen = {};
      function take(acc, accId, defId, f) {
        let fid; try { fid = f.id(); } catch (e) { return; }
        if (seen[fid]) return; seen[fid] = true;
        const fname = f.name();
        if (fname === 'Recently Deleted') return;
        const rec = { account: acc, accountId: accId, folder: fname, folderId: fid, isDefault: fid === defId, notes: [] };
        let ids = []; try { ids = f.notes.id(); } catch (e) {}
        if (ids.length) {
          let names = [], locked = [], mods = [], texts = [];
          try { names = f.notes.name(); } catch (e) { names = ids.map(() => ''); }
          try { locked = f.notes.passwordProtected(); } catch (e) { locked = ids.map(() => false); }
          try { mods = f.notes.modificationDate(); } catch (e) { mods = ids.map(() => null); }
          try { texts = f.notes.plaintext(); } catch (e) {
            texts = ids.map((id, i) => { if (locked[i]) return ''; try { return Notes.notes.byId(id).plaintext(); } catch (e2) { return ''; } });
          }
          for (let i = 0; i < ids.length; i++) {
            rec.notes.push({ id: ids[i], title: String(names[i] || ''), body: locked[i] ? '' : String(texts[i] || '').slice(0, 1500),
                             locked: !!locked[i], modified: mods[i] ? mods[i].toISOString() : null });
          }
        }
        out.push(rec);
        let subs = []; try { subs = f.folders(); } catch (e) {}
        for (const s of subs) take(acc, accId, defId, s);
      }
      for (const a of Notes.accounts()) {
        const accName = a.name(), accId = a.id();
        let defId = ''; try { defId = a.defaultFolder().id(); } catch (e) {}
        let fs = []; try { fs = a.folders(); } catch (e) {}
        for (const f of fs) take(accName, accId, defId, f);
      }
      return JSON.stringify(out);
    }
    """#

    /// Moves notes. Each entry is either {noteId, accountId, folder} (by name, created if missing) or
    /// {noteId, folderId} (back to an exact folder, for Undo).
    static let moveScript = #"""
    function run(argv) {
      const Notes = Application('Notes');
      const plan = JSON.parse(argv[0]);
      const results = [];
      const cache = {};
      for (const m of plan) {
        try {
          let target;
          if (m.folderId) {
            target = Notes.folders.byId(m.folderId);
          } else {
            const key = m.accountId + '|' + m.folder;
            target = cache[key];
            if (!target) {
              const acc = Notes.accounts.byId(m.accountId);
              let f = acc.folders.byName(m.folder);
              if (!f.exists()) {
                acc.folders.push(Notes.Folder({ name: m.folder }));
                f = acc.folders.byName(m.folder);
                results.push({ created: f.id(), name: m.folder });
              }
              target = f; cache[key] = f;
            }
          }
          const note = Notes.notes.byId(m.noteId);
          const from = note.container().id();
          Notes.move(note, { to: target });
          results.push({ noteId: m.noteId, from: from, to: target.id(), ok: true });
        } catch (e) {
          results.push({ noteId: m.noteId, ok: false, error: String(e) });
        }
      }
      return JSON.stringify(results);
    }
    """#

    static func run(_ script: String, args: [String] = []) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-l", "JavaScript", "-e", script] + args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let msg = String(data: errData, encoding: .utf8) ?? ""
            let denied = msg.contains("-1743") || msg.localizedCaseInsensitiveContains("not authorized") || msg.localizedCaseInsensitiveContains("not allowed")
            throw Failure(message: denied ? "Tidy isn't allowed to use Notes yet." : "Notes didn't answer: \(msg.trimmingCharacters(in: .whitespacesAndNewlines).suffix(160))",
                          needsPermission: denied)
        }
        return data
    }

    struct FolderRecord: Decodable {
        let account: String, accountId: String, folder: String, folderId: String, isDefault: Bool
        let notes: [NoteRecord]
    }
    struct NoteRecord: Decodable { let id: String, title: String, body: String, locked: Bool, modified: String? }
    struct MoveResult: Decodable { let noteId: String?; let from: String?; let to: String?; let ok: Bool?; let error: String?; let created: String?; let name: String? }

    static func readAll() throws -> (notes: [NoteItem], folders: [(id: String, name: String, accountId: String)], locked: Int) {
        let data = try run(readScript)
        let recs = try JSONDecoder().decode([FolderRecord].self, from: data)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var notes: [NoteItem] = [], locked = 0
        for f in recs {
            for n in f.notes {
                if n.locked { locked += 1; continue }
                notes.append(NoteItem(id: n.id, title: n.title, body: n.body, folderId: f.folderId, folderName: f.folder,
                                      accountId: f.accountId, accountName: f.account, inDefaultFolder: f.isDefault,
                                      modified: n.modified.flatMap { iso.date(from: $0) }))
            }
        }
        return (notes, recs.filter { !$0.isDefault }.map { ($0.folderId, $0.folder, $0.accountId) }, locked)
    }

    static func move(_ plan: [[String: String]]) throws -> [MoveResult] {
        let json = String(data: try JSONSerialization.data(withJSONObject: plan), encoding: .utf8) ?? "[]"
        return try JSONDecoder().decode([MoveResult].self, from: run(moveScript, args: [json]))
    }

    /// Made-up notes for trying the window without touching real Notes (TIDY_NOTES_DEMO=1).
    static func demo() -> [NoteItem] {
        let samples: [(String, String)] = [
            ("Q3 roadmap sync", "Agenda: launch dates, hiring plan, KPI review. Client deck due Friday."),
            ("Banana bread", "Ingredients: 3 bananas, 2 cups flour, 1 tsp baking soda. Preheat oven to 350."),
            ("Lisbon trip", "Flight TP 202 Fri 9:40. Hotel check-in 3pm. Passport in the blue bag."),
            ("Groceries", "- oat milk\n- eggs\n- spinach\n- coffee beans\n- lemons"),
            ("App idea: alarm that checks traffic", "What if the alarm moved earlier when the commute is slow? Could build with Routes API."),
            ("Rent and bills", "Rent paid Nov 1. Electric $84. Internet $60. Budget for December."),
            ("Leg day", "Squats 5x5, lunges 3x10, 2 miles run. Sleep 8h."),
            ("Notes on Atomic Habits", "Chapter 2 takeaways: identity-based habits, small wins compound."),
            ("Nov 20", "Today I finally shipped the build. Feeling grateful for the team."),
            ("Apartment", "Call landlord about the wifi box and the plumber for the sink."),
            ("Pitch names", "Brainstorm: Tidy, Sortly, Neat. Concept: a drawer that files itself."),
            ("Packing list", "- charger\n- adapter\n- sunscreen\n- headphones"),
            ("Dentist", "Appointment Dec 3, 10am. Ask about the sensitive tooth."),
            ("Invoice 1043", "Sent to client, payment due in 30 days. $2,500."),
            ("Hiring", "Interview loop for the designer role: portfolio review, then pairing."),
            ("Random thought", "The sky was weird and orange this evening."),
        ]
        return samples.enumerated().map { i, s in
            NoteItem(id: "demo-\(i)", title: s.0, body: s.1, folderId: "demo-notes", folderName: "Notes", accountId: "demo",
                     accountName: "iCloud", inDefaultFolder: true, modified: Date().addingTimeInterval(Double(-i) * 86_400))
        }
    }
}

// MARK: - The on-device model

actor NoteSorter {
    /// The same on-device model that names screenshots; macOS 26 and later only.
    @available(macOS 26.0, *)
    static var model: SystemLanguageModel { Namer.model }
    static var available: Bool {
        if #available(macOS 26.0, *), case .available = model.availability { return true }
        return false
    }
    /// Under the list when the model can't help. Apple Intelligence can be turned on for this only on macOS 26 and later.
    static var keywordsNote: String {
        if #available(macOS 26.0, *) { return "Sorted by keywords. Turn on Apple Intelligence for smarter picks." }
        return "Sorted by keywords."
    }

    func folder(for n: NoteItem, choices: [String]) async -> String? {
        guard #available(macOS 26.0, *), Self.available else { return nil }
        let session = LanguageModelSession(model: Self.model, instructions: """
        You file notes into folders. Reply with exactly one folder name from the list and nothing else. \
        Choose Other only when no folder fits.
        """)
        let prompt = """
        Folders: \(choices.joined(separator: ", "))
        Note title: \(n.title)
        Note text: \(n.body.prefix(700))
        Which folder?
        """
        guard let reply = try? await session.respond(to: prompt, options: GenerationOptions(temperature: 0, maximumResponseTokens: 12)).content
        else { return nil }
        let r = reply.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased()
        return choices.first { $0.lowercased() == r } ?? choices.first { r.contains($0.lowercased()) }
    }
}

// MARK: - Session

@MainActor @Observable
final class NotesSession {
    enum Stage: Equatable { case reading, ready, applying, done(String), failed(String, permission: Bool) }

    var stage: Stage = .reading
    var notes: [NoteItem] = []
    var choices: [String] = NoteShelf.starter
    var existing: [(id: String, name: String, accountId: String)] = []
    var lockedCount = 0
    var assignment: [String: String] = [:]
    var excluded: Set<String> = []
    var manual: Set<String> = []
    var includeFiled = false { didSet { if includeFiled != oldValue { regroup() } } }
    var refining: (done: Int, total: Int)? = nil
    var confirming = false
    var lastRun: [(noteId: String, from: String)] = []
    let demo = Dev.env("TIDY_NOTES_DEMO") != nil
    private var refineTask: Task<Void, Never>?

    /// Notes in play: unfiled ones, plus filed ones when asked.
    var candidates: [NoteItem] { notes.filter { includeFiled || $0.inDefaultFolder } }

    /// Notes that would actually move: included, and going to a real folder they aren't in yet.
    /// "Other" means no folder fits, so those notes stay where they are.
    var moves: [NoteItem] {
        candidates.filter { n in
            guard !excluded.contains(n.id), let f = assignment[n.id], !f.isEmpty, f != "Other" else { return false }
            return f != n.folderName
        }
    }

    static func label(_ folder: String) -> String { folder == "Other" ? "Stays put" : folder }

    var groups: [(folder: String, notes: [NoteItem])] {
        let g = Dictionary(grouping: candidates) { assignment[$0.id] ?? "Other" }
        return choices.compactMap { c in g[c].map { (c, $0) } }
    }

    func load() {
        stage = .reading
        if demo {
            notes = NotesBridge.demo()
            finishLoad(existing: [], locked: 1)
            return
        }
        Task.detached {
            do {
                let r = try NotesBridge.readAll()
                await MainActor.run {
                    self.notes = r.notes
                    self.finishLoad(existing: r.folders, locked: r.locked)
                }
            } catch let f as NotesBridge.Failure {
                await MainActor.run { self.stage = .failed(f.message, permission: f.needsPermission) }
            } catch {
                await MainActor.run { self.stage = .failed(error.localizedDescription, permission: false) }
            }
        }
    }

    private func finishLoad(existing: [(id: String, name: String, accountId: String)], locked: Int) {
        self.existing = existing
        lockedCount = locked
        let own = Array(Set(existing.map(\.name))).filter { !NoteShelf.starter.contains($0) }.sorted()
        choices = NoteShelf.starter.dropLast() + own + ["Other"]
        regroup()
        stage = .ready
    }

    private func regroup() {
        for n in candidates where assignment[n.id] == nil {
            assignment[n.id] = (!n.inDefaultFolder) ? n.folderName : NoteShelf.guess(n, among: choices)
        }
        refine()
    }

    /// Second pass with the on-device model, one note at a time; picks the user changed are left alone.
    private func refine() {
        refineTask?.cancel()
        guard NoteSorter.available else { refining = nil; return }
        let todo = candidates.filter { !manual.contains($0.id) && $0.inDefaultFolder }
        guard !todo.isEmpty else { refining = nil; return }
        refining = (0, todo.count)
        let choices = self.choices
        refineTask = Task {
            let sorter = NoteSorter()
            for (i, n) in todo.enumerated() {
                if Task.isCancelled { return }
                if let f = await sorter.folder(for: n, choices: choices), !manual.contains(n.id), assignment[n.id] != f {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { assignment[n.id] = f }
                }
                refining = (i + 1, todo.count)
            }
            refining = nil
        }
    }

    func reassign(_ n: NoteItem, to folder: String) {
        manual.insert(n.id)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { assignment[n.id] = folder }
    }

    func isIncluded(_ n: NoteItem) -> Bool { !excluded.contains(n.id) }
    func setIncluded(_ n: NoteItem, _ on: Bool) { if on { excluded.remove(n.id) } else { excluded.insert(n.id) } }

    var summary: String {
        let m = moves
        let folders = Set(m.compactMap { assignment[$0.id] }).count
        return "\(Fmt.count(m.count, "note")) into \(Fmt.count(folders, "folder"))"
    }

    func apply() {
        refineTask?.cancel()
        refining = nil
        let m = moves
        guard !m.isEmpty else { return }
        stage = .applying
        let plan = m.map { ["noteId": $0.id, "accountId": $0.accountId, "folder": assignment[$0.id] ?? "Other"] }
        let folderCount = Set(plan.compactMap { $0["folder"] }).count
        if demo {
            lastRun = m.map { ($0.id, $0.folderId) }
            stage = .done("\(Fmt.count(m.count, "note")) filed into \(Fmt.count(folderCount, "folder"))")
            return
        }
        Task.detached {
            do {
                let results = try NotesBridge.move(plan)
                let moved = results.filter { $0.ok == true }
                let failed = results.filter { $0.ok == false }
                await MainActor.run {
                    self.lastRun = moved.compactMap { r in r.noteId.flatMap { id in r.from.map { (id, $0) } } }
                    self.saveUndoLog()
                    var text = "\(Fmt.count(moved.count, "note")) filed into \(Fmt.count(folderCount, "folder"))"
                    if !failed.isEmpty { text += " \u{00B7} \(failed.count) couldn't move" }
                    self.stage = .done(text)
                }
            } catch let f as NotesBridge.Failure {
                await MainActor.run { self.stage = .failed(f.message, permission: f.needsPermission) }
            } catch {
                await MainActor.run { self.stage = .failed(error.localizedDescription, permission: false) }
            }
        }
    }

    func undo() {
        let back = lastRun.map { ["noteId": $0.noteId, "folderId": $0.from] }
        guard !back.isEmpty else { return }
        stage = .applying
        if demo { lastRun = []; stage = .done("Every note is back where it was"); return }
        Task.detached {
            let results = (try? NotesBridge.move(back)) ?? []
            let okIDs = Set(results.filter { $0.ok == true }.compactMap(\.noteId))
            let ok = okIDs.count
            await MainActor.run {
                // keep the ones that didn't go back, so Undo can try them again
                self.lastRun = self.lastRun.filter { !okIDs.contains($0.noteId) }
                self.saveUndoLog()
                self.stage = .done(ok == back.count ? "Every note is back where it was" : "\(ok) of \(back.count) notes put back")
            }
        }
    }

    init() { loadUndoLog() }

    private func loadUndoLog() {
        let url = AppModel.shared.env.supportDir.appendingPathComponent("notes-undo.json")
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = obj["moves"] as? [[String: String]] else { return }
        lastRun = rows.compactMap { r in r["noteId"].flatMap { id in r["from"].map { (id, $0) } } }
    }

    /// Kept on disk so a run can still be undone after Tidy restarts.
    private func saveUndoLog() {
        let url = AppModel.shared.env.supportDir.appendingPathComponent("notes-undo.json")
        let rows = lastRun.map { ["noteId": $0.noteId, "from": $0.from] }
        if let data = try? JSONSerialization.data(withJSONObject: ["date": ISO8601DateFormatter().string(from: Date()), "moves": rows], options: .prettyPrinted) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url)
        }
    }
}

// MARK: - Window

struct NotesWindow: View {
    @Bindable var session: NotesSession
    @State private var selected: String?

    var body: some View {
        NavigationSplitView {
            Group {
                if session.stage == .ready { shelf } else { Color.clear }
            }
            .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 300)
        } detail: {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
            .frame(minWidth: 860, minHeight: 600)
            .tidyPointer()
            .navigationTitle("Notes")
            .navigationSubtitle(subtitle)
            .toolbar {
                if !session.lastRun.isEmpty, case .ready = session.stage {
                    ToolbarItem(placement: .secondaryAction) {
                        Button("Undo Last Move") { session.undo() }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(session.moves.isEmpty ? "Move Notes" : "Move \(Fmt.count(session.moves.count, "Note"))") { session.confirming = true }
                        .glassProminentButton()
                        .disabled(session.stage != .ready || session.moves.isEmpty)
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
            .confirmationDialog("File \(session.summary)?", isPresented: $session.confirming) {
                Button("Move Notes") { session.apply() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Folders are made where needed. Notes are moved, never changed or deleted, and Undo puts every note back.")
            }
            .onAppear { if session.notes.isEmpty { session.load() } }
    }

    private var subtitle: String {
        switch session.stage {
        case .reading: return "Reading your notes\u{2026}"
        case .applying: return "Filing\u{2026}"
        case .done(let s): return s
        case .failed: return "Couldn't read Notes"
        case .ready: return session.moves.isEmpty ? "Nothing to file" : session.summary
        }
    }

    @ViewBuilder private var content: some View {
        switch session.stage {
        case .reading, .applying:
            VStack(spacing: 14) {
                ProgressView().controlSize(.large)
                Text(session.stage == .reading ? "Reading your notes on this Mac\u{2026}" : "Moving notes\u{2026}").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let msg, let permission):
            ContentUnavailableView {
                Label(msg, systemImage: "note.text")
            } description: {
                Text(permission ? "Allow Tidy under Privacy & Security \u{203A} Automation \u{203A} Notes, then try again." : "Open Notes once, then try again.")
            } actions: {
                if permission {
                    Button("Open Automation Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
                    }
                }
                Button("Try Again") { session.load() }
            }
        case .done(let text):
            VStack(spacing: 16) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(Brand.accent)
                Text(text).font(.system(size: 20, weight: .semibold))
                HStack(spacing: 10) {
                    if !session.lastRun.isEmpty { Button("Undo") { session.undo() }.glassButton().controlSize(.large) }
                    Button("Done") { WindowManager.shared.closeNotes() }.glassProminentButton().controlSize(.large)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            board
        }
    }

    // left: the folders this will make
    private var shelf: some View {
        VStack(alignment: .leading, spacing: 0) {
            List(selection: $selected) {
                Section("Folders") {
                    ForEach(session.groups, id: \.folder) { g in
                        HStack(spacing: 10) {
                            FolderArt(tint: Brand.accent, width: 30, mark: NoteShelf.mark(for: g.folder))
                            Text(NotesSession.label(g.folder))
                            Spacer()
                            Text("\(g.notes.filter { session.isIncluded($0) }.count)").foregroundStyle(.secondary).monospacedDigit()
                        }
                        .tag(g.folder)
                    }
                }
            }
            .listStyle(.sidebar)
            VStack(alignment: .leading, spacing: 8) {
                if let r = session.refining {
                    HStack(spacing: 8) {
                        ProgressView(value: Double(r.done), total: Double(max(1, r.total))).progressViewStyle(.linear).frame(width: 90)
                        Text("Reading closer \u{00B7} \(r.done) of \(r.total)").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                } else if !NoteSorter.available {
                    Text(NoteSorter.keywordsNote).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Toggle("Include notes already in folders", isOn: $session.includeFiled).toggleStyle(.checkbox).font(.system(size: 12))
                if session.lockedCount > 0 {
                    Text("\(Fmt.count(session.lockedCount, "locked note")) left alone").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                Text("Read on this Mac. Nothing is uploaded.").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            .padding(14)
        }
    }

    // right: the notes, as cards, under the folder each is going to
    private var board: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26, pinnedViews: []) {
                    ForEach(session.groups, id: \.folder) { g in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 10) {
                                FolderArt(tint: Brand.accent, width: 40, mark: NoteShelf.mark(for: g.folder))
                                Text(NotesSession.label(g.folder)).font(.system(size: 17, weight: .semibold))
                                Text("\(g.notes.count)").foregroundStyle(.secondary).monospacedDigit()
                            }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 14)], spacing: 14) {
                                ForEach(g.notes) { n in NoteCard(note: n, session: session) }
                            }
                        }
                        .id(g.folder)
                    }
                }
                .padding(22)
            }
            .onChange(of: selected) { _, f in if let f { withAnimation { proxy.scrollTo(f, anchor: .top) } } }
        }
    }
}

/// A note as a small sheet of paper: title, the first lines, where it lives now, and where it's going.
struct NoteCard: View {
    let note: NoteItem
    @Bindable var session: NotesSession

    var body: some View {
        let on = session.isIncluded(note)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Text(note.title.isEmpty ? "Untitled" : note.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.black.opacity(0.85))
                    .lineLimit(2)
                Spacer(minLength: 4)
                Toggle("", isOn: Binding(get: { on }, set: { session.setIncluded(note, $0) }))
                    .toggleStyle(.checkbox).labelsHidden()
            }
            Text(note.body.replacingOccurrences(of: note.title, with: "", options: .anchored).trimmingCharacters(in: .whitespacesAndNewlines))
                .font(.system(size: 11.5))
                .foregroundStyle(Color.black.opacity(0.55))
                .lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Text("in \(note.folderName)").font(.system(size: 10.5)).foregroundStyle(Color.black.opacity(0.4)).lineLimit(1)
                Spacer()
                Menu {
                    ForEach(session.choices, id: \.self) { c in
                        Button(NotesSession.label(c)) { session.reassign(note, to: c) }
                    }
                } label: {
                    Text(NotesSession.label(session.assignment[note.id] ?? "Other")).font(.system(size: 11, weight: .medium))
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .fixedSize()
                .tint(Brand.accent)
            }
        }
        .padding(12)
        .frame(height: 140)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(red: 0.95, green: 0.94, blue: 0.92)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.black.opacity(0.08)))
        .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
        .opacity(on ? 1 : 0.5)
        .environment(\.colorScheme, .light)   // controls on paper draw in their light style
    }
}
