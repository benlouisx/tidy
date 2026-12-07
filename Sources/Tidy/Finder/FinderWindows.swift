import AppKit
import os
import ApplicationServices
import SwiftUI
import TidyCore

// Finder Windows: see every open Finder window, which ones show the same folder, and turn them all
// into one window with a tab per folder. Reading uses Finder's scripting (macOS asks once to let
// Tidy control Finder); merging presses Finder's own Window › Merge All Windows, which needs
// Accessibility. Without it, Tidy can still close duplicates and lay windows out side by side.

/// Whether macOS lets Tidy work Finder, straight from macOS (not guessed from an error).
enum FinderAccess: Equatable, Sendable {
    case allowed, notAsked, denied, finderClosed

    /// ask: show macOS's own "Tidy wants to control Finder" prompt if it hasn't been answered yet.
    /// Blocks while the prompt is up, so call it off the main thread.
    nonisolated static func check(ask: Bool) -> FinderAccess {
        let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
        guard let desc = target.aeDesc else { return .denied }
        switch AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask) {
        case noErr: return .allowed
        case OSStatus(errAEEventWouldRequireUserConsent): return .notAsked
        case OSStatus(procNotFound): return .finderClosed
        default: return .denied
        }
    }

    static let automationSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!
    static let accessibilitySettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
}

@MainActor @Observable
final class FinderWindowsModel {
    struct Win: Identifiable, Hashable {
        let id: Int
        let name: String
        let path: String
        /// Finder reports every tab as a window; tabs of one window share its frame, so this groups them.
        var frame: String = ""
        /// The frontmost window showing the same folder, when this one is a repeat.
        var duplicateOf: Int?
    }
    enum State: Equatable { case idle, loading, ready, needsPermission, failed(String) }

    var state: State = .idle
    var windows: [Win] = []
    var result: String?
    var busy = false
    var axTrusted = AXIsProcessTrusted()
    var access: FinderAccess = .allowed
    let demo = Dev.env("TIDY_FINDER_DEMO") != nil
    private var timer: Timer?
    private var reading = false

    var duplicates: [Win] { windows.filter { $0.duplicateOf != nil } }
    var folders: [Win] { windows.filter { $0.duplicateOf == nil } }
    /// Real windows on screen, each with its tabs, front to back.
    var groups: [[Win]] {
        var order: [String] = [], map: [String: [Win]] = [:]
        for w in windows {
            let k = w.frame.isEmpty ? "id:\(w.id)" : w.frame
            if map[k] == nil { order.append(k) }
            map[k, default: []].append(w)
        }
        return order.map { map[$0]! }
    }
    var windowCount: Int { groups.count }
    var isTidy: Bool { windowCount <= 1 && duplicates.isEmpty }

    func startWatching() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func stopWatching() { timer?.invalidate(); timer = nil }

    func refresh() {
        axTrusted = AXIsProcessTrusted()
        if demo {
            if windows.isEmpty && result == nil { windows = Self.mark(Self.demoWindows) }
            state = .ready
            return
        }
        guard !reading else { return }
        reading = true
        if state == .idle { state = .loading }
        Task.detached(priority: .userInitiated) {
            let access = FinderAccess.check(ask: false)
            if access == .notAsked || access == .denied {
                await MainActor.run {
                    self.reading = false
                    self.access = access
                    self.state = .needsPermission
                }
                return
            }
            let r = Self.read()
            await MainActor.run {
                self.reading = false
                self.access = access
                switch r {
                case .success(let list):
                    let marked = Self.mark(list)
                    if marked != self.windows { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { self.windows = marked } }
                    self.state = .ready
                case .failure(let e):
                    if e.denied { self.access = .denied }
                    self.state = e.denied ? .needsPermission : .failed(e.message)
                }
            }
        }
    }

    // MARK: actions

    /// Closes duplicates, then merges the rest into one window with tabs.
    func merge() {
        guard !busy else { return }
        let before = windowCount, dupes = duplicates.map(\.id), tabs = folders.count
        guard before > 1 || !dupes.isEmpty else { result = "Already one window"; return }
        busy = true
        if demo {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.82)) {
                windows = folders.map { Win(id: $0.id, name: $0.name, path: $0.path, frame: "merged", duplicateOf: nil) }
                result = "\(before) windows \u{2192} 1 window with \(tabs) tabs"
                busy = false
            }
            return
        }
        if !dupes.isEmpty { WindowTidier.closeWindows(dupes) }
        if before > 1 && tabs > 1 {
            if !AXIsProcessTrusted() {
                result = dupes.isEmpty ? "Allow Accessibility so Tidy can merge windows" : "Closed \(Fmt.count(dupes.count, "duplicate")). Allow Accessibility to merge the rest"
                askForAccessibility()
            } else if WindowTidier.mergeAllWindows() {
                result = "\(before) windows \u{2192} 1 window with \(tabs) tabs"
            } else {
                // Accessibility is on but Finder's menu item wasn't found (another language, say)
                WindowTidier.arrangeInGrid(ids: groups.filter { !($0.allSatisfy { dupes.contains($0.id) }) }.map { $0[0].id })
                result = "Couldn't reach Finder's Merge All Windows, so the windows are side by side"
            }
        } else {
            result = "Closed \(Fmt.count(dupes.count, "duplicate")) \u{00B7} one window left"
        }
        finish()
    }

    func closeDuplicates() {
        let dupes = duplicates.map(\.id)
        guard !dupes.isEmpty, !busy else { return }
        busy = true
        if demo {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { windows.removeAll { $0.duplicateOf != nil } }
            result = "Closed \(Fmt.count(dupes.count, "duplicate"))"
            busy = false
            return
        }
        WindowTidier.closeWindows(dupes)
        result = "Closed \(Fmt.count(dupes.count, "duplicate"))"
        finish()
    }

    func arrange() {
        guard windowCount > 1, !busy else { return }
        busy = true
        if !demo { WindowTidier.arrangeInGrid(ids: groups.map { $0[0].id }) }
        result = "\(windowCount) windows side by side"
        finish()
    }

    /// Brings one window to the front in Finder.
    func show(_ w: Win) {
        guard !demo else { return }
        let src = """
        tell application "Finder"
            activate
            try
                set index of (first Finder window whose id is \(w.id)) to 1
            end try
        end tell
        """
        var err: NSDictionary?
        NSAppleScript(source: src)?.executeAndReturnError(&err)
    }

    /// Finder to the front with its front window: after a merge, the one merged window. Through Finder
    /// itself (Tidy already has Automation for it), because a background app activating another app
    /// directly is refused on current macOS.
    static func bringFinderForward() {
        var err: NSDictionary?
        NSAppleScript(source: "tell application \"Finder\" to activate")?.executeAndReturnError(&err)
    }

    /// Shows macOS's prompt; if you said no before, opens the exact place to switch it on.
    func askForFinder() {
        if access == .denied { NSWorkspace.shared.open(FinderAccess.automationSettings); return }
        Task.detached(priority: .userInitiated) {
            let a = FinderAccess.check(ask: true)
            await MainActor.run {
                self.access = a
                if a == .allowed { self.state = .loading; self.refresh() }
            }
        }
    }

    /// You've said yes to Accessibility before (here or in Settings). macOS only asks once, so from
    /// then on the button opens Settings instead.
    var askedAccessibility: Bool {
        get { UserDefaults.standard.bool(forKey: "askedAccessibility") }
        set { UserDefaults.standard.set(newValue, forKey: "askedAccessibility") }
    }

    func askForAccessibility() {
        if askedAccessibility {
            NSWorkspace.shared.open(FinderAccess.accessibilitySettings)
            return
        }
        askedAccessibility = true
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        axTrusted = AXIsProcessTrustedWithOptions(opts)
    }

    private func finish() {
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            busy = false
            refresh()
        }
    }

    // MARK: reading

    struct ReadError: Error { let message: String; let denied: Bool }

    nonisolated static func read() -> Result<[Win], ReadError> {
        // Finder only hands over plain values; every "as text" happens out here in AppleScript.
        // Asking Finder itself to turn a window id into text fails on macOS 27 ("Unknown object
        // type", -1731), and that one error would stop the whole list.
        let src = """
        set sep to character id 9
        set nl to character id 10
        set out to ""
        tell application "Finder" to set ws to every Finder window
        repeat with w in ws
            set wid to missing value
            set wname to ""
            set t to missing value
            set b to missing value
            tell application "Finder"
                try
                    set wid to id of w
                    set wname to name of w
                end try
                try
                    set t to URL of (target of w)
                end try
                try
                    set b to bounds of w
                end try
            end tell
            if wid is not missing value then
                set p to ""
                if t is not missing value then set p to t
                set bt to ""
                if b is not missing value then set bt to ((item 1 of b) as text) & "," & ((item 2 of b) as text) & "," & ((item 3 of b) as text) & "," & ((item 4 of b) as text)
                set out to out & (wid as text) & sep & wname & sep & bt & sep & p & nl
            end if
        end repeat
        return out
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", src]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return .failure(ReadError(message: "Couldn't ask Finder", denied: false)) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let denied = errText.contains("-1743") || errText.localizedCaseInsensitiveContains("not authorized")
            Logger(subsystem: "here.tidy.mac", category: "finder").error("Finder read failed: \(errText, privacy: .private)")
            return .failure(ReadError(message: "Finder didn't answer: " + errText.trimmingCharacters(in: .whitespacesAndNewlines), denied: denied))
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        let wins: [Win] = text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
            guard f.count >= 2, let id = Int(f[0]) else { return nil }
            return Win(id: id, name: String(f[1]), path: f.count > 3 ? Self.posix(String(f[3])) : "", frame: f.count > 2 ? String(f[2]) : "", duplicateOf: nil)
        }
        return .success(wins)
    }

    /// "file:///Users/you/Downloads/" -> "/Users/you/Downloads/"
    nonisolated static func posix(_ s: String) -> String {
        guard s.hasPrefix("file://"), let u = URL(string: s) else { return s }
        var p = u.path(percentEncoded: false)
        if s.hasSuffix("/") && !p.hasSuffix("/") { p += "/" }
        return p
    }

    /// Front to back: the first window on a folder is the one kept, later ones are its duplicates.
    nonisolated static func mark(_ list: [Win]) -> [Win] {
        var first: [String: Int] = [:]
        return list.map { w in
            var w = w
            // without a real folder (a search, Recents) two windows can't be proven the same
            guard !w.path.isEmpty else { return w }
            let key = w.path
            if let f = first[key] { w.duplicateOf = f } else { first[key] = w.id }
            return w
        }
    }

    nonisolated static let demoWindows: [Win] = [
        Win(id: 1, name: "Downloads", path: "/Users/you/Downloads/", frame: "a"),
        Win(id: 2, name: "Clients", path: "/Users/you/Documents/Clients/", frame: "b"),
        Win(id: 3, name: "Downloads", path: "/Users/you/Downloads/", frame: "c"),
        Win(id: 4, name: "Screenshots", path: "/Users/you/Desktop/Screenshots/", frame: "d"),
        Win(id: 5, name: "Invoices", path: "/Users/you/Documents/Invoices/", frame: "e"),
        Win(id: 6, name: "Clients", path: "/Users/you/Documents/Clients/", frame: "f"),
    ]
}

// MARK: - View

struct FinderWindowsView: View {
    @Bindable var model: FinderWindowsModel

    var body: some View {
        Group {
            switch model.state {
            case .idle, .loading:
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Looking at your Finder windows\u{2026}").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .needsPermission:
                PermissionsCard(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let msg):
                ContentUnavailableView(msg, systemImage: "exclamationmark.triangle", description: Text("Make sure Finder is running, then try again."))
            case .ready:
                ready
            }
        }
        .onAppear { model.startWatching() }
        .onDisappear { model.stopWatching() }
    }

    private var ready: some View {
        ScrollView {
            VStack(spacing: 26) {
                MergeDiagram(folders: model.folders.map(\.name), windowCount: model.windowCount)
                    .frame(height: 190)
                    .padding(.top, 8)

                VStack(spacing: 8) {
                    Text(headline).font(.system(size: 26, weight: .bold)).multilineTextAlignment(.center)
                    Text(subline).font(.system(size: 14)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                }

                if !model.isTidy {
                    VStack(spacing: 12) {
                        Button { model.merge() } label: {
                            Label(model.windowCount > 1 ? "Merge into One Window" : "Close \(Fmt.count(model.duplicates.count, "Duplicate"))",
                                  systemImage: "rectangle.stack")
                                .frame(minWidth: 240)
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.extraLarge)
                        .disabled(model.busy || (model.folders.count > 1 && !model.axTrusted && model.duplicates.isEmpty && !model.demo))
                        HStack(spacing: 16) {
                            if !model.duplicates.isEmpty && model.windowCount > 1 {
                                Button("Close \(Fmt.count(model.duplicates.count, "duplicate")) only") { model.closeDuplicates() }
                            }
                            if model.windowCount > 1 { Button("Lay out side by side") { model.arrange() } }
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 13))
                    }
                }

                if let r = model.result {
                    Label(r, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Brand.accent)
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                }

                if !model.axTrusted && model.windowCount > 1 && !model.demo {
                    VStack(spacing: 8) {
                        PermissionRow(number: nil, title: "One more step: Accessibility", why: "So Tidy can press Finder's Window \u{203A} Merge All Windows for you",
                                      done: false, button: model.askedAccessibility ? "Open Settings" : "Allow") { model.askForAccessibility() }
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
                        if model.askedAccessibility { StaleApprovalHint() }
                    }
                    .frame(maxWidth: 560)
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        model.axTrusted = AXIsProcessTrusted()
                    }
                }

                list.frame(maxWidth: 560)

                Text("\u{2318}T merges from anywhere in Tidy. You can also right-click Tidy in the Dock.")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.result)
    }

    private var headline: String {
        let n = model.windowCount, tabs = model.windows.count
        switch n {
        case 0: return "No Finder windows open"
        case 1: return tabs > 1 ? "One Finder window, \(tabs) tabs" : "One Finder window. Already tidy."
        default: return "\(n) Finder windows open"
        }
    }

    private var subline: String {
        let d = model.duplicates.count
        if model.windowCount <= 1 {
            if d > 0 { return d == 1 ? "One tab shows the same folder as another." : "\(d) tabs show folders that are already open." }
            return model.windows.count > 1 ? "Already one window, with a tab for each folder." : "Open a few folders and Tidy will gather them into one window."
        }
        let tabs = model.folders.count
        let dupText = d == 0 ? "" : (d == 1 ? "One is a duplicate. " : "\(d) are duplicates. ")
        return dupText + (tabs > 1 ? "Merge them into one window with a tab for each of the \(tabs) folders." : "They all show the same folder.")
    }

    private var list: some View {
        // one plain list when no window has tabs; grouped by window once some do
        let hasTabs = model.groups.contains { $0.count > 1 }
        let groups = hasTabs ? model.groups : [model.windows]
        return VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(groups.enumerated()), id: \.offset) { gi, tabs in
                VStack(alignment: .leading, spacing: 6) {
                    if hasTabs {
                        Text(tabs.count > 1 ? "Window \(gi + 1) \u{00B7} \(tabs.count) tabs" : "Window \(gi + 1)")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 4)
                    }
                    VStack(spacing: 0) {
                        ForEach(Array(tabs.enumerated()), id: \.element.id) { i, w in
                            row(w)
                            if i < tabs.count - 1 { Divider().padding(.leading, 54) }
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.045)))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
                }
            }
        }
    }

    private func row(_ w: FinderWindowsModel.Win) -> some View {
        HStack(spacing: 12) {
            FolderArt(tint: Brand.accent, width: 28)
                .opacity(w.duplicateOf == nil ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 1) {
                Text(w.name).font(.system(size: 13, weight: .semibold))
                Text(w.path.isEmpty ? "Finder" : (w.path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if w.duplicateOf != nil {
                Text("Duplicate")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
            }
            Button("Show") { model.show(w) }
                .buttonStyle(.borderless)
                .font(.system(size: 12))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

/// Before → after: a loose stack of windows becomes one window with a tab per folder.
struct MergeDiagram: View {
    let folders: [String]
    let windowCount: Int

    var body: some View {
        HStack(spacing: 30) {
            // before
            ZStack {
                let shown = min(4, max(1, windowCount))
                ForEach(0..<shown, id: \.self) { i in
                    MiniWindow(title: i == shown - 1 ? (folders.first ?? "Folder") : "", tabs: [])
                        .frame(width: 150, height: 100)
                        .rotationEffect(.degrees(Double(i) * 5 - 7))
                        .offset(x: CGFloat(i) * 16 - 24, y: CGFloat(i) * 12 - 18)
                        .opacity(1 - Double(i) * 0.12)
                }
            }
            .frame(width: 200, height: 170)
            Image(systemName: "arrow.right")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.tertiary)
            // after
            MiniWindow(title: folders.first ?? "Folder", tabs: Array(folders.prefix(4)) + (folders.count > 4 ? ["+\(folders.count - 4)"] : []))
                .frame(width: 210, height: 140)
        }
        .opacity(windowCount <= 1 ? 0.55 : 1)
    }
}

struct MiniWindow: View {
    let title: String
    let tabs: [String]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18), Color(red: 0.16, green: 0.79, blue: 0.25)], id: \.self) { c in
                    Circle().fill(c).frame(width: 7, height: 7)
                }
                Spacer()
            }
            .padding(.horizontal, 9)
            .frame(height: 20)
            if !tabs.isEmpty {
                HStack(spacing: 2) {
                    ForEach(Array(tabs.enumerated()), id: \.offset) { i, t in
                        Text(t)
                            .font(.system(size: 8.5, weight: i == 0 ? .semibold : .regular))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .frame(height: 16)
                            .background(RoundedRectangle(cornerRadius: 4).fill(i == 0 ? Color.primary.opacity(0.14) : Color.primary.opacity(0.05)))
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 4)
            }
            // a few folder icons in the window body
            HStack(spacing: 10) {
                ForEach(0..<3, id: \.self) { _ in FolderArt(tint: Brand.accent, width: 24) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                if tabs.isEmpty {
                    Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 9).padding(.top, 2)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.14)))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
    }
}

/// The two yeses merging needs, in plain words, each with its own button and a tick once given.
struct PermissionsCard: View {
    @Bindable var model: FinderWindowsModel

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "macwindow.on.rectangle")
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(Brand.accent)
            VStack(spacing: 6) {
                Text("Let Tidy merge your Finder windows").font(.system(size: 24, weight: .bold))
                Text("macOS asks before one app can work another. Two yeses, once, and \u{2318}T does the rest.")
                    .font(.system(size: 14)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            VStack(spacing: 0) {
                PermissionRow(number: 1, title: "Control Finder", why: "So Tidy can see which windows are open and close repeats",
                              done: model.access == .allowed, button: model.access == .denied ? "Open Settings" : "Allow") { model.askForFinder() }
                Divider().padding(.leading, 46)
                PermissionRow(number: 2, title: "Accessibility", why: "So Tidy can press Finder's Window \u{203A} Merge All Windows for you",
                              done: model.axTrusted, button: model.askedAccessibility ? "Open Settings" : "Allow") { model.askForAccessibility() }
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.05)))
            .frame(maxWidth: 520)
            if model.access == .denied {
                Text("You chose Don't Allow before. In Settings, open Tidy and turn on Finder, then come back.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            if !model.axTrusted && model.askedAccessibility { StaleApprovalHint().frame(maxWidth: 440) }
            Button("Check Again") { model.state = .loading; model.refresh() }
                .buttonStyle(.link).font(.system(size: 13))
        }
        .padding(32)
        // back from Settings: the ticks update by themselves
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.axTrusted = AXIsProcessTrusted()
        }
    }
}

struct PermissionRow: View {
    /// nil: a single step on its own, shown with a hand instead of a number
    let number: Int?
    let title: String
    let why: String
    let done: Bool
    let button: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(done ? Brand.accent : Color.primary.opacity(0.08))
                if done {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(.white)
                } else if let number {
                    Text("\(number)").font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary)
                } else {
                    Image(systemName: "hand.raised.fill").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(why).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 10)
            if done {
                Text("Allowed").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            } else {
                Button(button, action: action).buttonStyle(.glassProminent)
            }
        }
        .padding(.vertical, 12)
    }
}


/// Seen in testing: Tidy switched on in Accessibility, merging still refused. macOS had kept the approval of
/// an older copy of Tidy (pinned to that exact build), so the switch showed on and did nothing.
struct StaleApprovalHint: View {
    var body: some View {
        Text("Already switched on and still not ticked? macOS is holding an older copy's approval. In Accessibility, select Tidy, click \u{2212} to remove it, then press Open Settings here and turn Tidy on again.")
            .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .lineLimit(4)
    }
}
