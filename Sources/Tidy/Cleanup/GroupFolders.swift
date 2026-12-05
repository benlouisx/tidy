import AppKit
import FoundationModels
import SwiftUI
import TidyCore

/// Group Folders: say or type which folders belong together ("put Pine Studio, Orbit and
/// Fernpost into Harbor Studio"), see exactly what will move, press one button, Undo puts it back.
/// Names you say are matched to the real folders by rules; vaguer words ("any design folders") go to
/// the on-device model, and what only the model thought of starts unticked.
@MainActor @Observable
final class GroupFoldersModel {
    enum Phase: Equatable { case idle, thinking, planned, nothing, done(String) }

    let root: URL
    var folders: [String] = []
    var request = ""
    var moves: [FolderGroups.Move] = []
    /// folders only the model suggested: shown, but not ticked
    var suggested: Set<String> = []
    var on: Set<String> = []
    var phase: Phase = .idle
    private(set) var lastRun: Run?
    private(set) var lastTargets: [String] = []

    init(root: URL) {
        self.root = root
        refresh()
    }

    func refresh() { folders = FolderGroups.folders(in: root) }

    /// A believable example from the folders that are really here.
    var example: String {
        let own = Set(Category.allCases.map(\.folderName))
        let f = folders.filter { !own.contains($0) }
        guard f.count >= 3 else { return "Put the client folders into Work" }
        return "Put \(f[0]) and \(f[1]) into \(f[2])"
    }

    func add(_ name: String) {
        let t = request.trimmingCharacters(in: .whitespaces)
        request = t.isEmpty ? name : (t.hasSuffix(",") || t.lowercased().hasSuffix(" and") ? "\(t) \(name)" : "\(t), \(name)")
    }

    func plan() {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, phase != .thinking else { return }
        refresh()
        let sure = FolderGroups.parse(text, folders: folders)
        phase = .thinking
        let folders = self.folders
        Task {
            let asked = await FolderPlanner.ask(text, folders: folders)
            var all = sure
            for m in FolderGroups.valid(asked, folders: folders) where !all.contains(where: { $0.folder == m.folder }) {
                // the model's extras only join a target you already named, unless you named none
                if sure.isEmpty || sure.contains(where: { $0.into == m.into }) { all.append(m) }
            }
            let plan = FolderGroups.valid(all, folders: folders)
            let named = Set(sure.map(\.folder))
            withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                moves = plan
                // nothing named outright: the model's reading is the plan, ticked but marked as guesses
                suggested = Set(plan.map(\.folder)).subtracting(named)
                on = named.isEmpty ? Set(plan.map(\.folder)) : named
                phase = plan.isEmpty ? .nothing : .planned
            }
        }
    }

    var chosen: [FolderGroups.Move] { moves.filter { on.contains($0.folder) } }

    func isNew(_ target: String) -> Bool { !folders.contains(target) }

    func apply() {
        let chosen = self.chosen
        guard !chosen.isEmpty else { return }
        let mover = Mover(root: root, trasher: AppModel.shared.env.trasher)
        let (ops, problems) = FolderGroups.apply(chosen, root: root, mover: mover)
        let targets = Array(Set(chosen.map(\.into))).sorted()
        let moved = ops.filter { $0.op == .move }.count
        let title = "Grouped \(Fmt.count(moved, "folder")) into \(targets.joined(separator: ", "))"
        if !ops.isEmpty {
            let run = Run(kind: .cleanup, title: title, root: root.path, ops: ops)
            AppModel.shared.record(run)
            lastRun = run
        }
        lastTargets = targets
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
            phase = .done(problems.isEmpty ? title : "\(title) \u{00B7} \(Fmt.count(problems.count, "folder")) couldn't move")
        }
        refresh()
    }

    func undo() {
        if let r = lastRun { AppModel.shared.undo(r) }
        lastRun = nil
        withAnimation { phase = .idle; moves = [] }
        refresh()
    }

    func startOver() {
        withAnimation { phase = .idle; moves = []; on = []; suggested = [] }
    }
}

/// The on-device model, for requests that don't name every folder. Never decides alone: its answer
/// is matched to real folders and checked like any other.
enum FolderPlanner {
    static let instructions = """
    You help organize folders. You get a list of folder names and a request. Reply with one line per \
    folder to move, exactly: folder name => target folder name. Use folder names exactly as listed. \
    The target is a listed folder, or a short new folder name if the request asks for a new one. \
    Only move folders the request means. No other text.
    """

    static func ask(_ request: String, folders: [String]) async -> [FolderGroups.Move] {
        guard case .available = Namer.model.availability, !folders.isEmpty else { return [] }
        let prompt = "Folders:\n" + folders.joined(separator: "\n") + "\n\nRequest: " + request
        let reply = await Namer.withTimeout(seconds: 15) {
            let session = LanguageModelSession(model: Namer.model, instructions: instructions)
            return try? await session.respond(to: prompt, options: GenerationOptions(temperature: 0.1, maximumResponseTokens: 400)).content
        }
        guard let reply else { return [] }
        return reply.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.components(separatedBy: "=>")
            guard parts.count == 2 else { return nil }
            let clean = { (s: String) in s.trimmingCharacters(in: CharacterSet(charactersIn: " \t-*\"'`")) }
            return FolderGroups.Move(folder: clean(parts[0]), into: clean(parts[1]))
        }
    }
}

struct GroupFoldersView: View {
    @State private var model: GroupFoldersModel
    @FocusState private var typing: Bool
    let place: String

    init(root: URL, place: String) {
        _model = State(initialValue: GroupFoldersModel(root: root))
        self.place = place
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                header
                input
                switch model.phase {
                case .idle: chips
                case .thinking:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Reading that\u{2026}").foregroundStyle(.secondary)
                    }
                case .nothing:
                    VStack(spacing: 14) {
                        Text("Tidy couldn't match that to folders in \(place). Name them, or tap them below.")
                            .font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        chips
                    }
                case .planned: planList
                case .done(let text): doneCard(text)
                }
            }
            .frame(maxWidth: 580)
            .padding(.horizontal, 28)
            .padding(.vertical, 36)
            .frame(maxWidth: .infinity)
        }
        .onAppear { model.refresh(); typing = true }
    }

    private var header: some View {
        VStack(spacing: 6) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 32, weight: .regular))
                .foregroundStyle(Brand.accent)
                .padding(.bottom, 6)
            Text("Group folders").font(.system(size: 24, weight: .bold))
            Text("Say which folders in \(place) belong together. Tidy moves them into one, and Undo puts them back.")
                .font(.system(size: 14)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .lineLimit(3)
        }
    }

    private var input: some View {
        HStack(alignment: .center, spacing: 10) {
            TextField(model.example, text: $model.request, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .lineLimit(1...4)
                .focused($typing)
                .onSubmit { model.plan() }
            Button {
                // macOS's own dictation, into this box
                typing = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
                }
            } label: {
                Image(systemName: "mic.fill").font(.system(size: 14, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help("Say it instead of typing")
            Button("Plan") { model.plan() }
                .buttonStyle(.glassProminent)
                .disabled(model.request.trimmingCharacters(in: .whitespaces).isEmpty || model.phase == .thinking)
        }
        .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(typing ? 0.18 : 0.08)))
    }

    /// The folders that are here, to tap into the sentence.
    private var chips: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("In \(place)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            FlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(model.folders, id: \.self) { name in
                    Button { model.add(name); typing = true } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "folder.fill").font(.system(size: 10)).foregroundStyle(Brand.accent)
                            Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        }
                        .padding(.horizontal, 9).frame(height: 26)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(PressStyle())
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var planList: some View {
        VStack(spacing: 16) {
            VStack(spacing: 0) {
                ForEach(Array(model.moves.enumerated()), id: \.element.id) { i, m in
                    if i > 0 { Divider().padding(.leading, 44) }
                    planRow(m)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.05)))

            HStack(spacing: 12) {
                Button("Start Over") { model.startOver(); typing = true }
                    .buttonStyle(.glass).controlSize(.large)
                Button {
                    model.apply()
                } label: {
                    Text(model.chosen.isEmpty ? "Group Folders" : "Group \(Fmt.count(model.chosen.count, "Folder"))")
                        .font(.system(size: 15, weight: .semibold)).frame(minWidth: 180)
                }
                .buttonStyle(.glassProminent).controlSize(.large)
                .disabled(model.chosen.isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
            }
            if !model.suggested.isEmpty {
                Text(model.suggested.count == model.moves.count
                     ? "These are Tidy's guesses from what you said. Untick any that don't belong."
                     : "Unticked ones are Tidy's guesses from what you said. Tick them to include them.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }

    private func planRow(_ m: FolderGroups.Move) -> some View {
        let isOn = Binding(get: { model.on.contains(m.folder) },
                           set: { v in if v { model.on.insert(m.folder) } else { model.on.remove(m.folder) } })
        return HStack(spacing: 10) {
            Toggle("", isOn: isOn).toggleStyle(.checkbox).labelsHidden()
            folderIcon(m.folder)
            Text(m.folder).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                .layoutPriority(1)
            Image(systemName: "arrow.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
            folderIcon(model.isNew(m.into) ? nil : m.into)
            Text(m.into).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
            if model.isNew(m.into) { tag("New") }
            if model.suggested.contains(m.folder) { tag("Guess") }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 40)
        .opacity(model.on.contains(m.folder) ? 1 : 0.55)
    }

    private func tag(_ s: String) -> some View {
        Text(s).font(.system(size: 10, weight: .semibold)).foregroundStyle(Brand.accent)
            .padding(.horizontal, 6).frame(height: 17)
            .background(Capsule().fill(Brand.accent.opacity(0.13)))
    }

    private func folderIcon(_ name: String?) -> some View {
        let img = name.map { NSWorkspace.shared.icon(forFile: model.root.appendingPathComponent($0).path) }
            ?? NSWorkspace.shared.icon(for: .folder)
        return Image(nsImage: img).resizable().frame(width: 22, height: 22)
    }

    private func doneCard(_ text: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 30))
                .foregroundStyle(.white, Brand.accent)
                .symbolEffect(.bounce, value: text)
            Text(text).font(.system(size: 15, weight: .semibold)).multilineTextAlignment(.center)
                .lineLimit(3)
            HStack(spacing: 12) {
                if model.lastRun != nil {
                    Button("Undo") { model.undo() }.buttonStyle(.glass).controlSize(.large)
                }
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting(model.lastTargets.map { model.root.appendingPathComponent($0) })
                }
                .buttonStyle(.glass).controlSize(.large)
                Button("Group More") { model.request = ""; model.startOver(); typing = true }
                    .buttonStyle(.glassProminent).controlSize(.large)
            }
        }
        .padding(.top, 6)
    }
}
