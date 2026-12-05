import AppKit
import SwiftUI
import TidyCore

struct MenuContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TidyMark().frame(width: 20, height: 17)
                Text("Tidy").font(.system(size: 14, weight: .semibold))
                Spacer()
                Button { WindowManager.shared.showSettings() } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless)
                    .help("Settings")
            }

            summaryCard

            PanelLabel("Automatically")
            VStack(spacing: 0) {
                SwitchRow(symbol: "camera.viewfinder", title: "Name screenshots",
                          detail: "By what's in them", isOn: $model.nameScreenshots)
                Divider().padding(.leading, 40)
                SwitchRow(symbol: "doc.text.magnifyingglass", title: "Rename downloads",
                          detail: "IMG_2775 gets a real name", isOn: $model.renameDownloads)
                Divider().padding(.leading, 40)
                SwitchRow(symbol: "tray.and.arrow.down", title: "Sort new downloads",
                          detail: "Into folders by kind", isOn: $model.sortDownloads)
                Divider().padding(.leading, 40)
                SwitchRow(symbol: "menubar.dock.rectangle", title: "Tidy Desktop",
                          detail: "Screenshots put away after a day", isOn: $model.tidyDesktop)
            }
            .padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))

            PanelLabel("Tools")
            VStack(spacing: 0) {
                ToolRow(symbol: "macwindow.on.rectangle", title: "Finder windows", detail: "Into one, with tabs",
                        button: "Merge", shortcut: "\u{2318}T") { model.tidyWindows() } open: {
                    if let s = WindowManager.shared.session { s.pane = .windows; model.openCleanup(s.root) }
                    else { model.openCleanup(model.env.downloads); WindowManager.shared.session?.pane = .windows }
                }
                Divider().padding(.leading, 40)
                ToolRow(symbol: "note.text", title: "Notes", detail: "Into folders",
                        button: "Open", shortcut: nil) { WindowManager.shared.showNotes() } open: { WindowManager.shared.showNotes() }
            }
            .padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))

            if !model.recent.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recent").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 4)
                    ForEach(model.recent.prefix(4)) { run in RecentRow(run: run) }
                }
            }

            HStack {
                Button("Tidy a Folder\u{2026}") { model.chooseFolderAndClean() }
                Button("Tidy Storage") { WindowManager.shared.showStorage() }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 330)
        .onAppear { model.refreshSummary() }
    }

    @ViewBuilder private var summaryCard: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                switch model.summary {
                case .checking:
                    Text("Checking Downloads\u{2026}").font(.system(size: 15, weight: .semibold))
                    Text("Nothing moves until you say so").font(.system(size: 12)).foregroundStyle(.secondary)
                case .ready(let bytes, let files, let sortable):
                    if files == 0 && sortable == 0 {
                        Text("All tidy").font(.system(size: 15, weight: .semibold))
                        Text("Nothing to sort in Downloads").font(.system(size: 12)).foregroundStyle(.secondary)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    } else {
                        (Text(Fmt.bytes(bytes)).font(.system(size: 20, weight: .bold)) + Text(" to clear").font(.system(size: 15)).foregroundStyle(.secondary))
                        Text("\(files) to Trash \u{00B7} \(sortable) to sort").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                case .unavailable(let msg):
                    Text("Can't read Downloads").font(.system(size: 15, weight: .semibold))
                    Text(msg).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Button("Tidy") { model.openCleanup(model.env.downloads) }
                .buttonStyle(.glassProminent)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

struct PanelLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 4).padding(.bottom, -6)
    }
}

/// A tool in the menu bar panel: the row opens it, the button does it right away.
struct ToolRow: View {
    let symbol: String
    let title: String
    let detail: String
    let button: String
    let shortcut: String?
    let action: () -> Void
    let open: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 12) {
                    Image(systemName: symbol).font(.system(size: 14)).frame(width: 22).foregroundStyle(Brand.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.system(size: 13))
                        Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let shortcut { Text(shortcut).font(.system(size: 11).monospaced()).foregroundStyle(.tertiary) }
            Button(button, action: action)
                .buttonStyle(.glass)
                .controlSize(.small)
        }
        .padding(.vertical, 8)
    }
}

struct SwitchRow: View {
    let symbol: String
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 14)).frame(width: 22).foregroundStyle(Brand.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn).toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
        .padding(.vertical, 8)
    }
}

struct RecentRow: View {
    let run: Run
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 12)).frame(width: 18).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 0) {
                Text(run.title).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                Text(run.date, format: .relative(presentation: .named)).font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 6)
            if run.undone {
                Text("Undone").font(.system(size: 11)).foregroundStyle(.tertiary)
            } else {
                Button("Undo") { model.undo(run) }.buttonStyle(.borderless).font(.system(size: 11))
            }
        }
        .padding(.horizontal, 4)
    }

    private var symbol: String {
        switch run.kind {
        case .cleanup: return "sparkles"
        case .autoSort: return "tray.and.arrow.down"
        case .screenshotName: return "camera.viewfinder"
        case .downloadName: return "doc.text.magnifyingglass"
        }
    }
}
