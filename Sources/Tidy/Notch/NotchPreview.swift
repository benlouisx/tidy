#if TIDY_DEV
import AppKit
import SwiftUI
import TidyCore

/// --preview-notch <image> --save <png> [--only <name>] [--at <seconds>]: every state of the notch
/// drawn side by side into a picture, in a window that's never on screen. Nothing else starts: no
/// watchers, no monitors, no files touched.
@MainActor
enum NotchPreview {
    static var window: NSWindow?

    static func model(_ mode: NotchModel.Mode, notch: Bool = true, at: Double, _ set: (NotchModel) -> Void = { _ in }) -> NotchModel {
        let m = NotchModel()
        m.hasNotch = notch
        m.notch = notch ? CGSize(width: 186, height: 32) : CGSize(width: 160, height: 0)
        m.freeze = at
        set(m)
        m.mode = mode
        return m
    }

    static func card(_ image: URL, _ original: String, _ set: (PolaroidCard) -> Void) -> PolaroidCard {
        let c = PolaroidCard(url: image, original: original)
        if let img = NSImage(contentsOf: image), img.size.height > 0 {
            c.image = img
            c.aspect = max(0.6, min(2.4, img.size.width / img.size.height))
        }
        c.shown = true
        set(c)
        return c
    }

    static func states(image: URL, at: Double) -> [(String, NotchModel)] {
        let folder = image.deletingLastPathComponent()
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let home = URL(fileURLWithPath: "/Users/you", isDirectory: true)
        let dirs = ["Downloads/Images", "Downloads/Documents", "Desktop/Images", "Downloads/Spreadsheets"].map { home.appendingPathComponent($0, isDirectory: true) }
        let shot = "Screenshot 2026-12-11 at 9.41.22\u{202F}AM.png"
        return [
            ("closed", model(.closed, at: at)),
            ("peek", model(.peek, at: at) { $0.mood = .ready }),
            ("open", model(.peek, at: 0.4) { $0.mood = .open; $0.targeted = true }),
            ("working", model(.working, at: at) { $0.mood = .eat }),
            ("note", model(.note, at: 0.22) { $0.mood = .happy; $0.noteSymbol = "sparkles"; $0.noteText = "64 files into folders \u{00B7} 12 duplicates to the Trash"; $0.noteRun = {} }),
            ("note-file", model(.note, at: 0.22) { $0.mood = .happy; $0.noteText = "lease-renewal-2027.pdf \u{2192} Documents"; $0.noteRun = {}; $0.noteFile = image }),
            ("note-long", model(.note, at: at) { $0.mood = .unsure; $0.noteSymbol = "exclamationmark.triangle"; $0.noteText = "Tidy puts away files from the Desktop and Downloads" }),
            ("note-short", model(.note, at: at) { $0.mood = .idle; $0.noteSymbol = "arrow.uturn.backward"; $0.noteText = "Put back" }),
            ("ask", model(.ask, at: at) { $0.mood = .ready; $0.askText = "Sort 157 downloads into folders"; $0.askDetail = "Nothing is deleted"; $0.askPrimary = "Sort 157" }),
            ("card-waiting", model(.card, at: at) { $0.card = card(image, "Screenshot") { $0.image = nil; $0.waiting = true; $0.aspect = 1.6 } }),
            ("card-naming", model(.card, at: at) { $0.card = card(image, shot) { _ in } }),
            ("card-named", model(.card, at: 0.22) { $0.card = card(image, shot) { $0.name = "weekly-sync-summary 2026-12-11 at 9.41.22\u{202F}AM.png"; $0.phase = .named; $0.hovering = true; $0.onTrash = {} } }),
            ("card-typing", model(.card, at: at) { $0.card = card(image, shot) { $0.editing = true; $0.suggestion = "weekly-sync-summary"; $0.onTrash = {} } }),
            ("card-doc", model(.card, at: 0.22) { $0.card = card(image, "download (2).pdf") { $0.isDocument = true; $0.aspect = 0.77; $0.name = "stripe-invoice-1043-nov-2026.pdf"; $0.phase = .named } }),
            ("recents", model(.recents, at: at) { $0.recents = Array(files.prefix(5)); $0.folders = Array(dirs.prefix(4)) }),
            ("recents-many", model(.recents, at: at) { $0.recents = Array(files.prefix(9)); $0.folders = Array(dirs.prefix(3)) }),
            ("recents-two", model(.recents, at: at) { $0.recents = Array(files.prefix(2)); $0.folders = Array(dirs.prefix(4)) }),
            ("recents-plain", model(.recents, notch: false, at: at) { $0.showCharacter = false; $0.recents = Array(files.prefix(7)); $0.folders = Array(dirs.prefix(1)) }),
            ("recents-one", model(.recents, at: at) { $0.recents = Array(files.prefix(1)) }),
            ("recents-empty", model(.recents, at: at) { $0.mood = .sleep }),
            ("plain-note", model(.note, notch: false, at: 0.22) { $0.mood = .happy; $0.noteText = "IMG_2775.PNG \u{2192} Images"; $0.noteRun = {} }),
            ("plain-card", model(.card, notch: false, at: 0.22) { $0.card = card(image, shot) { $0.name = "weekly-sync-summary 2026-12-11 at 9.41.22\u{202F}AM.png"; $0.phase = .named } }),
            ("plain-closed", model(.closed, notch: false, at: at)),
            ("no-guy-note", model(.note, at: at) { $0.showCharacter = false; $0.noteSymbol = "doc.text"; $0.noteText = "lease-renewal-2027.pdf \u{2192} Documents"; $0.noteRun = {} }),
            ("no-guy-peek", model(.peek, at: at) { $0.showCharacter = false }),
            ("no-guy-card", model(.card, at: at) { $0.showCharacter = false; $0.card = card(image, shot) { $0.name = "weekly-sync-summary 2026-12-11 at 9.41.22\u{202F}AM.png"; $0.phase = .named } }),
        ]
    }

    /// One state on a stand-in for the top of a screen: a wallpaper, the menu bar, the camera housing.
    static func tile(_ name: String, _ m: NotchModel) -> some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.36, green: 0.52, blue: 0.74), Color(red: 0.80, green: 0.72, blue: 0.66)], startPoint: .top, endPoint: .bottom)
            Rectangle().fill(.white.opacity(0.22)).frame(height: m.hasNotch ? 32 : 24)
            if m.hasNotch {
                NotchShape(top: 6, bottom: 10).fill(.black).frame(width: 186 + 12, height: 32)
            }
            if m.hasNotch, m.mode == .closed {
                RestView(notch: m.notch).offset(x: -(Island.wing + 6) / 2)
            }
            IslandView(model: m)
            Text(name).font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(.black.opacity(0.6))
                .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 6)
        }
        .frame(width: 560, height: 330)
        .clipped()
    }

    static func moods(at: Double) -> some View {
        let all: [(String, GuyMood)] = [("idle", .idle), ("ready", .ready), ("open", .open), ("eat", .eat), ("happy", .happy), ("sleep", .sleep), ("think", .think), ("unsure", .unsure)]
        return HStack(spacing: 26) {
            ForEach(all, id: \.0) { name, mood in
                VStack(spacing: 6) {
                    TidyGuy(mood: mood, width: 150, at: mood == .open ? 0.4 : at)
                    TidyGuy(mood: mood, width: 30, at: mood == .open ? 0.4 : at)
                    Text(name).font(.system(size: 11, design: .monospaced)).foregroundStyle(.white.opacity(0.7))
                }
            }
        }
        .padding(24)
        .frame(width: 560 * 3, height: 260)
        .background(Color.black)
    }

    static func run(image: URL) {
        let args = Dev.args
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        let at = Double(value("--at") ?? "") ?? 1.0
        var all = states(image: image, at: at)
        if let only = value("--only") { all = all.filter { $0.0 == only } }
        let cols = all.count == 1 ? 1 : 3
        let rows = stride(from: 0, to: all.count, by: cols).map { Array(all[$0..<min($0 + cols, all.count)]) }
        let root = VStack(alignment: .leading, spacing: 0) {
            if all.count > 1 { moods(at: at) }
            ForEach(0..<rows.count, id: \.self) { r in
                HStack(spacing: 0) { ForEach(rows[r], id: \.0) { tile($0.0, $0.1) } }
            }
        }
        .environment(AppModel.shared)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        let size = NSSize(width: CGFloat(560 * cols), height: CGFloat(330 * rows.count + (all.count > 1 ? 260 : 0)))
        host.frame = NSRect(origin: .zero, size: size)
        let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = host
        w.isReleasedWhenClosed = false
        w.orderFrontRegardless()
        window = w
        let out = URL(fileURLWithPath: value("--save") ?? "/tmp/notch.png")
        Task {
            // thumbnails load on their own time
            try? await Task.sleep(for: .seconds(2.5))
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                rep.size = host.bounds.size
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: out)
                print("saved \(out.path)")
            } else { print("FAIL: nothing drawn") }
            fflush(stdout)
            exit(0)
        }
    }
}
#endif
