import AppKit
import Foundation
import SwiftUI
import TidyCore

// In Tidy, a tag isn't a tiny dot after the name, it's a coloured index tab sticking out of
// the top of the file, readable from across the room. These are real Finder tags (the same extended
// attribute Finder writes), so they show up in Finder too, colour included.

struct FinderTag: Hashable, Codable, Identifiable {
    var name: String
    /// Finder's colour index: 0 none, 1 grey, 2 green, 3 purple, 4 blue, 5 yellow, 6 red, 7 orange.
    var color: Int
    var id: String { name }

    var tint: Color { FinderTag.palette[max(0, min(7, color))] }

    static let palette: [Color] = [
        Color(white: 0.55),                              // none
        Color(red: 0.56, green: 0.56, blue: 0.58),      // grey
        Color(red: 0.20, green: 0.74, blue: 0.36),      // green
        Color(red: 0.64, green: 0.40, blue: 0.90),      // purple
        Color(red: 0.16, green: 0.53, blue: 1.00),      // blue
        Color(red: 0.98, green: 0.78, blue: 0.16),      // yellow
        Color(red: 0.94, green: 0.30, blue: 0.27),      // red
        Color(red: 1.00, green: 0.58, blue: 0.16),      // orange
    ]
    static let colorNames = ["None", "Grey", "Green", "Purple", "Blue", "Yellow", "Red", "Orange"]
}

enum FinderTags {
    static let key = "com.apple.metadata:_kMDItemUserTags"

    static func read(_ url: URL) -> [FinderTag] {
        let path = url.path
        let size = getxattr(path, key, nil, 0, 0, 0)
        guard size > 0 else { return [] }
        var data = Data(count: size)
        let got = data.withUnsafeMutableBytes { getxattr(path, key, $0.baseAddress, size, 0, 0) }
        guard got > 0, let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else { return [] }
        return list.map { s in
            let parts = s.split(separator: "\n", maxSplits: 1)
            return FinderTag(name: String(parts.first ?? ""), color: parts.count > 1 ? Int(parts[1]) ?? 0 : 0)
        }.filter { !$0.name.isEmpty }
    }

    static func write(_ url: URL, _ tags: [FinderTag]) -> Bool {
        let path = url.path
        if tags.isEmpty { return removexattr(path, key, 0) == 0 || errno == ENOATTR }
        let strings = tags.map { $0.color > 0 ? "\($0.name)\n\($0.color)" : $0.name }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: strings, format: .binary, options: 0) else { return false }
        return data.withUnsafeBytes { setxattr(path, key, $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) } == 0
    }
}

/// The tags on the files in one cleanup, plus tags made in Tidy (kept so they can be offered again).
@MainActor @Observable
final class TagStore {
    private(set) var byFile: [String: [FinderTag]] = [:]
    private(set) var made: [FinderTag] = []
    var creating = false
    /// The file a new tag should go on once it's made, if any.
    var createFor: FileItem?

    init() {
        if let data = AppModel.shared.env.defaults.data(forKey: "tidyTags"), let t = try? JSONDecoder().decode([FinderTag].self, from: data) { made = t }
    }

    func load(_ items: [FileItem]) {
        let pairs = items.map { ($0.id, $0.url) }
        Task.detached(priority: .utility) {
            var map: [String: [FinderTag]] = [:]
            for (id, url) in pairs { let t = FinderTags.read(url); if !t.isEmpty { map[id] = t } }
            await MainActor.run { self.byFile = map }
        }
    }

    func tags(_ it: FileItem) -> [FinderTag] { byFile[it.id] ?? [] }

    /// Every tag in play: on files here, or made in Tidy. Most used first.
    var known: [FinderTag] {
        var seen: [String: FinderTag] = [:]
        for t in made { seen[t.name] = t }
        for list in byFile.values { for t in list where seen[t.name] == nil || seen[t.name]!.color == 0 { seen[t.name] = t } }
        return seen.values.sorted { count($0) != count($1) ? count($0) > count($1) : $0.name < $1.name }
    }

    func count(_ t: FinderTag) -> Int { byFile.values.filter { $0.contains { $0.name == t.name } }.count }

    func add(_ t: FinderTag, to it: FileItem) {
        // what Finder has now, not what the scan saw (tags may have changed since)
        var list = FinderTags.read(it.url)
        guard !list.contains(where: { $0.name == t.name }) else { return }
        list.append(t)
        if FinderTags.write(it.url, list) {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.62)) { byFile[it.id] = list }
        }
    }

    func add(named name: String, to it: FileItem) {
        if let t = known.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { add(t, to: it) }
    }

    func remove(_ t: FinderTag, from it: FileItem) {
        let list = FinderTags.read(it.url).filter { $0.name != t.name }
        if FinderTags.write(it.url, list) {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { byFile[it.id] = list.isEmpty ? nil : list }
        }
    }

    func make(name: String, color: Int) -> FinderTag {
        let t = FinderTag(name: name.trimmingCharacters(in: .whitespacesAndNewlines), color: color)
        made.removeAll { $0.name == t.name }
        made.append(t)
        if let data = try? JSONEncoder().encode(made) { AppModel.shared.env.defaults.set(data, forKey: "tidyTags") }
        if let f = createFor { add(t, to: f) }
        createFor = nil
        return t
    }
}

// MARK: - Views

/// A tag as an index tab: white bold name on the tag's colour, rounded on top only.
struct TagTab: View {
    let tag: FinderTag
    var height: CGFloat = 26
    var body: some View {
        Text(tag.name)
            .font(.system(size: height * 0.5, weight: .bold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, height * 0.42)
            .frame(height: height)
            .frame(maxWidth: 130)
            .background(UnevenRoundedRectangle(topLeadingRadius: 7, topTrailingRadius: 7, style: .continuous).fill(tag.tint))
    }
}

/// A removable chip for the details panel.
struct TagChip: View {
    let tag: FinderTag
    let remove: () -> Void
    @State private var hover = false
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(tag.tint).frame(width: 8, height: 8)
            Text(tag.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
            if hover {
                Button(action: remove) { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background(Capsule().fill(tag.tint.opacity(0.18)))
        .overlay(Capsule().strokeBorder(tag.tint.opacity(0.5)))
        .onHover { hover = $0 }
    }
}

/// Name a tag and pick its colour (Finder's seven).
struct NewTagSheet: View {
    @Bindable var store: TagStore
    @State private var name = ""
    @State private var color = 6
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("New Tag").font(.system(size: 17, weight: .semibold))
            HStack(alignment: .bottom, spacing: 14) {
                TagTab(tag: FinderTag(name: name.isEmpty ? "Tag" : name, color: color), height: 30)
                    .animation(.snappy, value: color)
                Spacer()
            }
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(create)
            HStack(spacing: 10) {
                ForEach([6, 7, 5, 2, 4, 3, 1], id: \.self) { c in
                    Button { color = c } label: {
                        Circle().fill(FinderTag.palette[c]).frame(width: 22, height: 22)
                            .overlay(Circle().strokeBorder(Color.white, lineWidth: color == c ? 2.5 : 0))
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.15)))
                    }
                    .buttonStyle(.plain)
                    .help(FinderTag.colorNames[c])
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { store.createFor = nil; dismiss() }
                Button("Create", action: create)
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 340)
    }

    private func create() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        _ = store.make(name: name, color: color)
        dismiss()
    }
}

/// Sidebar section: every tag with its count. Drag one onto a file in Riffle to tag it.
struct TagsSection: View {
    @Bindable var session: CleanupSession

    var body: some View {
        Section("Tags") {
            ForEach(session.tags.known) { t in
                Label {
                    Text(t.name)
                } icon: {
                    Circle().fill(t.tint).frame(width: 10, height: 10)
                }
                .badge(session.tags.count(t))
                .tag(CleanupSession.Pane.tag(t.name))
                .draggable(t.name)
            }
            Button { session.tags.createFor = nil; session.tags.creating = true } label: {
                Label("New Tag\u{2026}", systemImage: "plus")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
    }
}
