import AppKit
import SwiftUI
import TidyCore

/// Tidy Storage: the space Tidy can clear without second-guessing, from the Desktop and
/// Downloads and the Tidy folders inside them. Duplicates, installers for apps you have, zips you
/// already unzipped and downloads that never finished are ticked; big files you haven't opened in
/// months are listed for you to pick. One button sends the ticked files to the Trash. Nothing is
/// deleted (the space comes back when you empty the Trash), nothing is sorted, and Undo puts it back.
@MainActor @Observable
final class StorageSession {
    enum Stage {
        case scanning
        case ready
        case working
        case done(trashed: Int, bytes: Int64, runs: [Run], problems: [String])
    }

    var stage: Stage = .scanning
    var items: [TidyStorage.Item] = []
    var chosen: Set<String> = []
    var open: Set<TidyStorage.Kind> = []
    private var scans: [ScanResult] = []

    var kinds: [TidyStorage.Kind] { TidyStorage.Kind.allCases.filter { k in items.contains { $0.kind == k } } }
    func items(_ k: TidyStorage.Kind) -> [TidyStorage.Item] { items.filter { $0.kind == k } }
    var chosenItems: [TidyStorage.Item] { items.filter { chosen.contains($0.id) } }
    var chosenBytes: Int64 { chosenItems.reduce(0) { $0 + $1.localBytes } }
    var offeredBytes: Int64 { items.filter { $0.kind.onByDefault }.reduce(0) { $0 + $1.localBytes } }

    func scan() {
        stage = .scanning
        let env = AppModel.shared.env
        let roots = [env.desktop, env.downloads]
        let apps = env.appDirs
        Task { @MainActor in
            let scans = await Task.detached(priority: .userInitiated) {
                roots.compactMap { try? TidyCore.Scanner(appDirs: apps).scan($0) }
            }.value
            self.scans = scans
            self.items = TidyStorage.items(scans).sorted { $0.localBytes > $1.localBytes }
            self.chosen = TidyStorage.defaultChoice(self.items)
            self.stage = .ready
        }
    }

    /// The tick for a whole kind: on when every file in it is ticked.
    func isOn(_ k: TidyStorage.Kind) -> Bool { items(k).allSatisfy { chosen.contains($0.id) } }

    func set(_ k: TidyStorage.Kind, _ on: Bool) {
        for it in items(k) { if on { chosen.insert(it.id) } else { chosen.remove(it.id) } }
    }

    func set(_ it: TidyStorage.Item, _ on: Bool) {
        if on { chosen.insert(it.id) } else { chosen.remove(it.id) }
    }

    func apply() {
        guard case .ready = stage, !chosen.isEmpty else { return }
        stage = .working
        let scans = self.scans
        let chosen = self.chosen
        let bytes = chosenBytes
        let trasher = AppModel.shared.env.trasher
        Task { @MainActor in
            let results = await Task.detached(priority: .userInitiated) { () -> [(ScanResult, CleanupResult)] in
                scans.map { scan in
                    let plan = TidyStorage.plan(scan, trash: chosen.intersection(scan.items.map(\.id)))
                    guard !plan.toTrash.isEmpty else { return (scan, CleanupResult()) }
                    return (scan, Cleanup.apply(plan, mover: Mover(root: scan.root, trasher: trasher),
                                                confirm: DuplicateCheck.confirm, sortUnconfirmed: false))
                }
            }.value
            var runs: [Run] = []
            var trashed = 0
            var problems: [String] = []
            for (scan, r) in results where !r.ops.isEmpty {
                let run = Run(kind: .cleanup, title: "Tidied storage \u{00B7} \(Fmt.count(r.trashed, "file")) to the Trash",
                              root: scan.root.path, ops: r.ops)
                AppModel.shared.record(run)
                runs.append(run)
                trashed += r.trashed
            }
            for (_, r) in results { problems += r.problems }
            self.stage = .done(trashed: trashed, bytes: bytes, runs: runs, problems: problems)
            AppModel.shared.refreshSummary(force: true)
        }
    }

    func undo() {
        guard case .done(_, _, let runs, _) = stage else { return }
        for r in runs { AppModel.shared.undo(r, quiet: true) }
        HUD.shared.show(symbol: "arrow.uturn.backward", text: "Put back", undo: nil)
        scan()
    }
}

struct StorageView: View {
    @Bindable var session: StorageSession

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                switch session.stage {
                case .scanning:
                    VStack(spacing: 14) {
                        ProgressView().controlSize(.large)
                        Text("Looking for space\u{2026}").font(.system(size: 15)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 420)
                case .ready, .working:
                    ready
                case .done(let trashed, let bytes, _, let problems):
                    done(trashed: trashed, bytes: bytes, problems: problems)
                }
            }
            .frame(maxWidth: 560)
            .padding(.horizontal, 36)
            .padding(.vertical, 34)
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: 600, minHeight: 560)
        .onAppear { session.scan() }
    }

    // MARK: ready

    @ViewBuilder private var ready: some View {
        VStack(spacing: 8) {
            Text("Tidy Storage").font(.system(size: 32, weight: .bold))
            Text(session.items.isEmpty ? "Nothing on your Desktop or in Downloads that Tidy can clear safely right now."
                                       : "\(Fmt.bytes(session.offeredBytes)) Tidy can clear safely from your Desktop and Downloads.")
                .font(.system(size: 15)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        if !session.items.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(session.kinds.enumerated()), id: \.element) { i, k in
                    if i > 0 { Divider().padding(.leading, 46) }
                    kindRow(k)
                    if session.open.contains(k) { fileList(k) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.primary.opacity(0.05)))

            VStack(spacing: 10) {
                Button { session.apply() } label: {
                    Group {
                        if case .working = session.stage {
                            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Moving to the Trash\u{2026}") }
                        } else {
                            Text(session.chosen.isEmpty ? "Move to the Trash" : "Move \(Fmt.bytes(session.chosenBytes)) to the Trash")
                        }
                    }
                    .font(.system(size: 16, weight: .semibold)).frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(session.chosen.isEmpty || { if case .working = session.stage { return true }; return false }())
                Text("Nothing is deleted. It all goes to the Trash, and Undo puts it back. The space comes back when you empty the Trash.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func kindRow(_ k: TidyStorage.Kind) -> some View {
        let all = session.items(k)
        let on = all.filter { session.chosen.contains($0.id) }
        let bytes = (on.isEmpty ? all : on).reduce(Int64(0)) { $0 + $1.localBytes }
        return HStack(spacing: 12) {
            Toggle("", isOn: Binding(get: { session.isOn(k) }, set: { session.set(k, $0) }))
                .toggleStyle(.checkbox).labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                Text(k.title).font(.system(size: 14.5, weight: .semibold))
                Text(detail(k, count: all.count, ticked: on.count))
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(bytes > 0 ? Fmt.bytes(bytes) : "in iCloud")
                .font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(.secondary)
            Button {
                withAnimation(.easeOut(duration: 0.18)) {
                    if session.open.contains(k) { session.open.remove(k) } else { session.open.insert(k) }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .rotationEffect(.degrees(session.open.contains(k) ? 180 : 0))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(session.open.contains(k) ? "Hide the files" : "Show the files")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func detail(_ k: TidyStorage.Kind, count: Int, ticked: Int) -> String {
        let n = Fmt.count(count, "file")
        switch k {
        case .oldBig: return ticked == 0 ? "\(n), not opened in months. Only what you tick goes." : "\(n), \(ticked) ticked"
        case .duplicates: return "\(n). The copy you keep stays where it is."
        default: return ticked == count ? n : "\(n), \(ticked) ticked"
        }
    }

    private func fileList(_ k: TidyStorage.Kind) -> some View {
        VStack(spacing: 0) {
            ForEach(session.items(k)) { it in
                HStack(spacing: 10) {
                    Toggle("", isOn: Binding(get: { session.chosen.contains(it.id) }, set: { session.set(it, $0) }))
                        .toggleStyle(.checkbox).labelsHidden()
                    VStack(alignment: .leading, spacing: 1) {
                        Text(it.file.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        Text("\(place(it)) \u{00B7} \(it.file.flag?.detail ?? k.title)")
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    Spacer(minLength: 8)
                    Text(it.localBytes > 0 ? Fmt.bytes(it.localBytes) : "in iCloud")
                        .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(.secondary)
                    Button { NSWorkspace.shared.activateFileViewerSelecting([it.file.url]) } label: {
                        Image(systemName: "magnifyingglass").font(.system(size: 11))
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Show in Finder")
                }
                .padding(.leading, 44).padding(.trailing, 16).padding(.vertical, 6)
            }
        }
        .padding(.bottom, 8)
    }

    /// "Desktop", "Downloads", "Desktop/Images"
    private func place(_ it: TidyStorage.Item) -> String {
        let parent = it.file.url.deletingLastPathComponent()
        let env = AppModel.shared.env
        for root in [env.desktop, env.downloads] where parent.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path) {
            let rest = parent.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count)
            return root.lastPathComponent + rest
        }
        return parent.lastPathComponent
    }

    // MARK: done

    @ViewBuilder private func done(trashed: Int, bytes: Int64, problems: [String]) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark")
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 76, height: 76)
                .background(Circle().fill(Brand.accent))
                .shadow(color: Brand.accent.opacity(0.35), radius: 14, y: 4)
            Text(trashed == 0 ? "Nothing moved" : "\(Fmt.bytes(bytes)) in the Trash").font(.system(size: 28, weight: .bold))
            Text(trashed == 0 ? "Everything is where it was." : "\(Fmt.count(trashed, "file")) moved to the Trash. Empty the Trash to get the space back.")
                .font(.system(size: 15)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if !problems.isEmpty {
                DisclosureGroup("\(problems.count) left alone") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(problems, id: \.self) { Text($0).font(.system(size: 12)).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(width: 420)
            }
            HStack(spacing: 10) {
                if trashed > 0 {
                    Button("Undo") { session.undo() }.buttonStyle(.glass).controlSize(.large)
                    Button("Open Trash") {
                        NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"))
                    }
                    .buttonStyle(.glass).controlSize(.large)
                }
                Button("Done") { WindowManager.shared.closeStorage() }.buttonStyle(.glassProminent).controlSize(.large)
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, minHeight: 420)
    }
}
