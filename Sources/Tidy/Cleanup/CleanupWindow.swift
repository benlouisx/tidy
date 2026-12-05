import AppKit
import SwiftUI
import TidyCore

/// Never use .fixedSize(horizontal: false, vertical: true) on text anywhere inside this window: in a
/// NavigationSplitView it makes SwiftUI measure the text at a tiny width, the window asks for more height
/// than the screen has, and the sidebar comes up blank (seen with Finder Windows' permission card). Use lineLimit.
struct CleanupWindow: View {
    @Bindable var session: CleanupSession

    var body: some View {
        NavigationSplitView {
            Sidebar(session: session)
                .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 280)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(paneTitle)
        .navigationSubtitle(session.subtitle)
        .pointerStyle(Brand.pointer)
        .sheet(isPresented: Binding(get: { session.tags.creating }, set: { session.tags.creating = $0 })) {
            NewTagSheet(store: session.tags)
        }
        .toolbar {
            if isReview {
                ToolbarItem(placement: .navigation) {
                    Button { session.pane = .overview } label: { Label("Back", systemImage: "chevron.left") }
                        .help("Back to Tidy \(session.title)")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Done") { session.pane = .overview }
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
    }

    /// Reviewing what Tidy will do: the Trash pile, the folders, a tag.
    private var isReview: Bool {
        guard case .ready = session.stage else { return false }
        switch session.pane {
        case .deck, .folders, .category, .tag: return true
        default: return false
        }
    }

    private var paneTitle: String {
        switch session.pane {
        case .windows: return "Finder Windows"
        case .groups: return "Group Folders"
        case .deck: return isReview ? "Review the Trash" : session.title
        case .folders, .category: return isReview ? "Review the Folders" : session.title
        default: return session.title
        }
    }

    @ViewBuilder private var detail: some View {
        if session.pane == .windows {
            // a tool, not part of tidying the folder: shown whatever the scan is doing
            FinderWindowsView(model: AppModel.shared.finderWindows)
        } else if session.pane == .groups {
            GroupFoldersView(root: session.root, place: session.title).id(session.root)
        } else {
            stageDetail
        }
    }

    @ViewBuilder private var stageDetail: some View {
        switch session.stage {
        case .scanning:
            VStack(spacing: 14) {
                ProgressView().controlSize(.large)
                Text("Looking through \(session.title)\u{2026}").foregroundStyle(.secondary)
            }
        case .failed(let msg):
            ContentUnavailableView("Can't tidy this folder", systemImage: "exclamationmark.triangle", description: Text(msg))
        case .applying(let done, let total):
            VStack(spacing: 14) {
                ProgressView(value: Double(done), total: Double(max(total, 1))).frame(width: 280)
                Text("Sorting \(done) of \(total)\u{2026}").foregroundStyle(.secondary).monospacedDigit()
            }
        case .done(let result, _):
            DoneView(session: session, result: result)
        case .ready:
            switch session.pane {
            case .overview: OverviewView(session: session)
            case .deck: DeckView(session: session)
            case .folders: FoldersView(session: session, only: nil)
            case .category(let c): FoldersView(session: session, only: c)
            case .windows:
                FinderWindowsView(model: AppModel.shared.finderWindows)
            case .groups:
                GroupFoldersView(root: session.root, place: session.title).id(session.root)
            case .tag(let name):
                if let plan = session.plan {
                    let items = plan.scan.items.filter { it in session.tags.tags(it).contains { $0.name == name } }
                    if items.isEmpty {
                        ContentUnavailableView("Nothing tagged \u{201C}\(name)\u{201D} yet", systemImage: "tag",
                                               description: Text("Drag the tag from the sidebar onto a file in Flip Through."))
                    } else {
                        RiffleView(session: session, entries: items.map { (category: $0.category ?? .other, item: $0) })
                            .padding(.top, 40)
                    }
                }
            }
        }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @Bindable var session: CleanupSession
    @Environment(AppModel.self) private var model

    var body: some View {
        List(selection: $session.pane) {
            LocationPicker(session: session)
                .selectionDisabled()
                .listRowSeparator(.hidden)

            Section {
                Label("Tidy \(session.title)", systemImage: "sparkles").tag(CleanupSession.Pane.overview)
                Label("Group Folders", systemImage: "folder.badge.plus").tag(CleanupSession.Pane.groups)
                Label { Text("Finder Windows") } icon: { Image(systemName: "macwindow.on.rectangle") }
                    .badge(model.finderWindows.windows.count > 1 ? model.finderWindows.windows.count : 0)
                    .tag(CleanupSession.Pane.windows)
                Button { WindowManager.shared.showNotes() } label: {
                    Label("Tidy Notes", systemImage: "note.text")
                }
                .buttonStyle(.plain)
            }

            if !session.tags.known.isEmpty { TagsSection(session: session) }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { AutomaticPanel() }
    }
}

/// What Tidy does on its own, right where you can see it and switch it.
struct AutomaticPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 9) {
            Text("Automatically").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            row("Name screenshots", "New screenshots get names from what's in them", $model.nameScreenshots)
            row("Rename downloads", "IMG_2775 and document (3) get real names", $model.renameDownloads)
            row("Sort new downloads", "New downloads go into folders by kind", $model.sortDownloads)
            row("Tidy Desktop", "Screenshots and recordings go into folders after a day", $model.tidyDesktop)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func row(_ title: String, _ help: String, _ on: Binding<Bool>) -> some View {
        HStack {
            Text(title).font(.system(size: 12.5))
            Spacer(minLength: 8)
            Toggle(title, isOn: on).toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
        .help(help)
    }
}

/// The folder being cleaned, as the sidebar's title, with a menu to switch.
struct LocationPicker: View {
    @Bindable var session: CleanupSession
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            Button { model.openCleanup(model.env.downloads) } label: { Label("Downloads", systemImage: "arrow.down.circle") }
            Button { model.openCleanup(model.env.desktop) } label: { Label("Desktop", systemImage: "menubar.dock.rectangle") }
            Divider()
            Button { model.chooseFolderAndClean() } label: { Label("Other Folder\u{2026}", systemImage: "folder.badge.plus") }
        } label: {
            HStack(spacing: 10) {
                TidyMark().frame(width: 22, height: 19)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Tidying").font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
                    Text(session.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .padding(.vertical, 6)
        .help("Choose which folder to tidy")
    }
}

// MARK: - Overview

struct OverviewView: View {
    @Bindable var session: CleanupSession

    var body: some View {
        if let plan = session.plan {
            let tidy = plan.trashCandidates.isEmpty && plan.movesByCategory.isEmpty
            GeometryReader { geo in
            ScrollView {
                VStack(spacing: 30) {
                    VStack(spacing: 8) {
                        Text(tidy ? "All tidy" : "Tidy \(session.title)")
                            .font(.system(size: 32, weight: .bold))
                        Text(tidy ? "Nothing in \(session.title) to clear or put away right now." : "One click clears what you don't need and puts the rest into folders.")
                            .font(.system(size: 15)).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    if !tidy {
                        VStack(spacing: 0) {
                            trashRow(plan)
                            Divider().padding(.leading, 76)
                            foldersRow(plan)
                        }
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.primary.opacity(0.05)))

                        VStack(spacing: 10) {
                            // on the Desktop, Tidy always does something: with nothing left to sort it lines the icons up
                            tidyButton(enabled: session.canApply || session.canLineUp) {
                                if session.canApply { session.apply() } else { session.lineUpOnly() }
                            }
                            Text("Trashed files stay in the Trash, and Undo puts everything back.")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    } else if session.isDesktop {
                        VStack(spacing: 10) {
                            tidyButton(enabled: session.canLineUp) { session.lineUpOnly() }
                            Text("Lines up the icons on your Desktop.")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: 540)
                .padding(.horizontal, 40)
                .padding(.vertical, 40)
                .frame(maxWidth: .infinity, minHeight: geo.size.height * 0.9)
            }
            }
        }
    }

    private func tidyButton(enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("Tidy").font(.system(size: 16, weight: .semibold)).frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.extraLarge)
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(!enabled)
    }

    private func trashRow(_ plan: CleanupPlan) -> some View {
        let n = plan.toTrash.count
        let dups = plan.toTrash.filter { $0.flag?.isDuplicate == true }.count
        // duplicates are one thing to the eye, whether checked already or checked before they go
        let labels = FlagKind.allCases.filter { k in
            k != .likelyDuplicate && plan.toTrash.contains { it in it.flag?.kind == k || (k == .duplicate && it.flag?.kind == .likelyDuplicate) }
        }.map { $0 == .duplicate ? "Duplicates" : $0.label }
        let kinds = labels.enumerated().map { $0.offset == 0 ? $0.element : $0.element.lowercased() }
        return PlanRow(title: n == 0 ? "Nothing goes to the Trash" : "\(Fmt.trashCount(n, duplicates: dups)) to the Trash",
                       detail: n == 0 ? "You kept everything Tidy suggested" : (kinds.count > 2 ? kinds.prefix(2).joined(separator: ", ") + " and more" : kinds.joined(separator: " and ")),
                       trailing: n == 0 ? nil : Fmt.bytes(plan.trashBytes),
                       enabled: !plan.trashCandidates.isEmpty) {
            session.pane = .deck
        } art: {
            ZStack {
                TrashCan(layer: .back, open: false, balls: [], fill: 0, bump: false)
                TrashCan(layer: .front, open: false, balls: [], bump: false)
            }
            .scaleEffect(0.36)
        }
    }

    private func foldersRow(_ plan: CleanupPlan) -> some View {
        let n = plan.toMove.count
        let names = plan.movesByCategory.map(\.0.folderName)
        return PlanRow(title: n == 0 ? "Nothing to put away" : "\(Fmt.count(n, "file")) into folders",
                       detail: names.count > 3 ? names.prefix(3).joined(separator: ", ") + " and \(names.count - 3) more" : names.joined(separator: ", "),
                       trailing: nil,
                       enabled: !plan.movesByCategory.isEmpty) {
            session.pane = .folders
        } art: {
            FolderArt(tint: Brand.accent, width: 40)
        }
    }
}

/// One line of what Tidy will do, with a way to look first.
struct PlanRow<Art: View>: View {
    let title: String
    let detail: String
    let trailing: String?
    let enabled: Bool
    let review: () -> Void
    @ViewBuilder let art: Art

    var body: some View {
        HStack(spacing: 14) {
            art.frame(width: 46, height: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .semibold))
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let trailing {
                Text(trailing).font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(.secondary)
            }
            Button("Review", action: review).buttonStyle(.glass).disabled(!enabled)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}

// MARK: - Folders

struct FoldersView: View {
    @Bindable var session: CleanupSession
    let only: Category?

    @AppStorage("foldersLook") private var look = "riffle"

    var body: some View {
        if let plan = session.plan {
            let groups = plan.movesByCategory.filter { only == nil || $0.0 == only }
            if groups.isEmpty {
                ContentUnavailableView("Nothing to sort", systemImage: "folder", description: Text("Everything here is already in a folder."))
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        // which folder to look through; replaces the old list of folders in the sidebar
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                FolderChip(title: "All", count: plan.toMove.count, selected: only == nil, kind: nil) { session.pane = .folders }
                                ForEach(plan.movesByCategory, id: \.0) { cat, items in
                                    FolderChip(title: cat.folderName, count: items.filter { session.isIncluded($0) }.count,
                                               selected: only == cat, kind: cat) { session.pane = .category(cat) }
                                }
                            }
                            .padding(.trailing, 24)
                        }
                        // more chips fade out instead of being cut off
                        .mask(HStack(spacing: 0) {
                            Rectangle()
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 28)
                        })
                        Picker("Look", selection: $look) {
                            Image(systemName: "rectangle.stack").help("Flip Through").tag("riffle")
                            Image(systemName: "list.bullet").help("List").tag("list")
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 92)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    if look == "riffle" {
                        RiffleView(session: session, entries: groups.flatMap { cat, items in items.map { (category: cat, item: $0) } })
                    } else {
                        List {
                            ForEach(groups, id: \.0) { cat, items in
                                Section {
                                    ForEach(items) { it in row(it) }
                                } header: {
                                    header(cat, items)
                                }
                            }
                        }
                        .listStyle(.inset)
                        .alternatingRowBackgrounds()
                    }
                }
            }
        }
    }

    private func header(_ cat: Category, _ items: [FileItem]) -> some View {
        let on = items.filter { session.isIncluded($0) }
        return HStack(spacing: 8) {
            FolderArt(tint: cat.tint, width: 20)
            Text(cat.folderName).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
            Text("\(on.count) of \(items.count) \u{00B7} \(Fmt.bytes(on.reduce(0) { $0 + $1.bytes }))")
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
            Spacer()
            Button(on.count == items.count ? "Uncheck All" : "Check All") {
                session.setIncluded(items, on.count != items.count)
            }
            .buttonStyle(.link)
            .font(.system(size: 12))
        }
        .padding(.vertical, 4)
    }

    private func row(_ it: FileItem) -> some View {
        Toggle(isOn: Binding(get: { session.isIncluded(it) }, set: { session.setIncluded(it, $0) })) {
            HStack(spacing: 10) {
                ThumbnailView(item: it, size: 64).frame(width: 26, height: 26)
                Text(it.name).lineLimit(1).truncationMode(.middle)
                if it.flag != nil {
                    Text("Kept").font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Text(Fmt.bytes(it.bytes)).foregroundStyle(.secondary).monospacedDigit().frame(width: 80, alignment: .trailing)
                Text(it.arrived.map { Fmt.day($0) } ?? "").foregroundStyle(.secondary).frame(width: 96, alignment: .trailing)
            }
            .font(.system(size: 13))
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 1)
    }
}

/// A folder filter in the Sort screen: a tiny blue folder, the name, the count.
struct FolderChip: View {
    let title: String
    let count: Int
    let selected: Bool
    let kind: Category?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if kind != nil { FolderArt(tint: selected ? .white : Brand.accent, width: 15) }
                Text(title).font(.system(size: 12, weight: selected ? .semibold : .regular))
                Text("\(count)").font(.system(size: 11).monospacedDigit()).foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(Capsule().fill(selected ? Brand.accent : Color.primary.opacity(0.06)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.snappy(duration: 0.2), value: selected)
    }
}

// MARK: - Done

struct DoneView: View {
    @Bindable var session: CleanupSession
    let result: CleanupResult

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark")
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 76, height: 76)
                .background(Circle().fill(Brand.accent))
                .shadow(color: Brand.accent.opacity(0.35), radius: 14, y: 4)
            Text(result.trashedBytes > 0 ? "\(Fmt.bytes(result.trashedBytes)) cleared" : "All tidy").font(.system(size: 28, weight: .bold))
            Text(line).font(.system(size: 15)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if !result.problems.isEmpty {
                DisclosureGroup("\(result.problems.count) left alone") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(result.problems, id: \.self) { Text($0).font(.system(size: 12)).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(width: 420)
            }
            HStack(spacing: 10) {
                Button("Undo") { session.undoApply() }.buttonStyle(.glass).controlSize(.large)
                Button("Show in Finder") { NSWorkspace.shared.open(session.root) }.buttonStyle(.glass).controlSize(.large)
                Button("Done") { WindowManager.shared.closeCleanup() }.buttonStyle(.glassProminent).controlSize(.large)
            }
            .padding(.top, 6)
        }
        .padding(40)
    }

    private var line: String {
        var parts: [String] = []
        if result.moved > 0 { parts.append("\(Fmt.count(result.moved, "file")) put into \(Fmt.count(result.folders.count, "folder"))") }
        if result.trashed > 0 { parts.append("\(Fmt.trashCount(result.trashed, duplicates: result.duplicates)) in the Trash") }
        return parts.isEmpty ? "Nothing changed." : parts.joined(separator: " \u{00B7} ")
    }
}

// MARK: - Flow layout

struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineH: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > maxW { x = 0; y += lineH + lineSpacing; lineH = 0 }
            x += sz.width + spacing
            lineH = max(lineH, sz.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, maxW), height: y + lineH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX { x = bounds.minX; y += lineH + lineSpacing; lineH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += sz.width + spacing
            lineH = max(lineH, sz.height)
        }
    }
}
