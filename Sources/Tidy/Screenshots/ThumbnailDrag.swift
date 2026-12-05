import AppKit
import TidyCore

/// Dragging macOS's floating screenshot thumbnail straight into an app (Messages, Slack, a browser)
/// hands the app the picture and keeps no file at all, so Tidy never saw it and showed nothing.
/// Now Tidy notices the drag: the drag pasteboard names macOS's own temp copy of the screenshot.
/// When the drop really happened (macOS logs "Drag completed"), and it wasn't into Finder (you filed
/// it yourself) or the screenshot folder (Tidy sees that anyway), Tidy keeps a copy in the screenshot
/// folder. That lands like any screenshot: the card comes up top right and it gets a name.
/// A cancelled drag does nothing: macOS saves that screenshot the usual way a few seconds later.
@MainActor
final class ThumbnailDragWatcher {
    let folder: URL
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var lastCount: Int
    /// Screenshots dragged out of the thumbnail in the last minute: when one lands it's the shot you
    /// just took, however long ago it was captured, so it gets the card.
    static var recent: [String: Date] = [:]
    /// Copies Tidy kept itself (the card says so).
    static var kept: Set<String> = []

    init(folder: URL) {
        self.folder = folder
        lastCount = NSPasteboard(name: .drag).changeCount
    }

    /// A glance at the drag pasteboard's counter a few times a second; it costs next to nothing.
    func start() {
        // Tidy usually has no window open, so macOS would nap it and slow this to a crawl. Screenshot
        // work has to feel instant; the Mac can still sleep.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                                                         reason: "Naming screenshots as they're taken")
        let t = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate(); timer = nil
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }

    static func isFromDrag(_ name: String) -> Bool {
        guard let at = recent[name] else { return false }
        return Date().timeIntervalSince(at) < 90
    }

    private func check() {
        let pb = NSPasteboard(name: .drag)
        guard pb.changeCount != lastCount else { return }
        lastCount = pb.changeCount
        // only macOS's own temp copy of a screenshot (…/TemporaryItems/NSIRD_screencaptureui_…/name),
        // never any file another app happens to drag
        guard let src = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first,
              src.deletingLastPathComponent().lastPathComponent.hasPrefix("NSIRD_screencaptureui_"),
              src.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "TemporaryItems",
              Rules.isScreenshotName(src.lastPathComponent, ext: Rules.splitExt(src.lastPathComponent).ext) else { return }
        let name = src.lastPathComponent
        // read it now, while macOS's temp copy is surely there; the picture on the pasteboard is the fallback
        let data = (try? Data(contentsOf: src)) ?? pb.data(forType: .png)
        Self.recent[name] = Date()
        Self.note("drag \(name): \(data.map { "\($0.count) bytes" } ?? "unreadable")")
        guard let data else { return }
        // the card that went up at the capture gets the picture now
        Polaroid.shared.fillWaiting(with: data, name: name)
        let started = Date()
        Task { await self.afterDrop(name: name, data: data, started: started) }
    }

    private func afterDrop(name: String, data: Data, started: Date) async {
        // the drag ends when the button comes up
        for _ in 0..<1200 where NSEvent.pressedMouseButtons != 0 { try? await Task.sleep(for: .milliseconds(50)) }
        // TIDY_DRAG_TEST=1: treat a drag put on the pasteboard by a test as dropped into an app
        let test = Dev.env("TIDY_DRAG_TEST") != nil
        let onFinder = !test && Self.finderUnderPointer()
        // the live stream hears "Drag completed" within a moment; without it, search the log (slower)
        var dropped: Bool? = test ? true : nil
        if dropped == nil, CaptureSignal.shared.isListening {
            for _ in 0..<30 {
                if CaptureSignal.shared.dropCompleted(since: started) == true { dropped = true; break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            if dropped == nil { dropped = false }
        }
        try? await Task.sleep(for: .milliseconds(150))
        let dst = folder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dst.path) { Self.note("  dropped into the folder: the watcher has it"); return }
        if onFinder {
            Self.note("  dropped on Finder: filed on purpose, no copy")
            // dropped on the Desktop itself, it lands in a moment and takes the card; elsewhere it goes
            Polaroid.shared.expireWaiting(after: 4)
            return
        }
        if dropped == nil { dropped = await Self.dropCompleted(since: started) }
        guard dropped == true else {
            Self.note("  cancelled: macOS keeps it")
            // macOS saves it in a few seconds; the card waits for that
            Polaroid.shared.expireWaiting(after: 9)
            return
        }
        do {
            Self.kept.insert(name)
            try data.write(to: dst, options: .withoutOverwriting)
            Self.note("  kept a copy: \(dst.path)")
        } catch { Self.note("  couldn't keep a copy: \(error.localizedDescription)") }
    }

    /// Finder (a window or the Desktop) under the pointer as the drag ends.
    static func finderUnderPointer() -> Bool {
        let m = NSEvent.mouseLocation
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let p = CGPoint(x: m.x, y: top - m.y)
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        for w in list {
            guard let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.contains(p),
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let layer = w[kCGWindowLayer as String] as? Int, layer <= 0 || layer == Int(CGWindowLevelForKey(.desktopIconWindow)) else { continue }
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            if owner == "screencaptureui" || owner == "Window Server" || owner == "Dock" { continue }
            return owner == "Finder"
        }
        return false
    }

    /// macOS logs "Drag completed" when the thumbnail was really dropped somewhere.
    static func dropCompleted(since: Date) async -> Bool {
        let secs = max(5, Int(Date().timeIntervalSince(since)) + 3)
        return await Task.detached { () -> Bool in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/log")
            p.arguments = ["show", "--style", "compact", "--last", "\(secs)s", "--predicate",
                           "process == \"screencaptureui\" AND eventMessage CONTAINS \"Drag completed\""]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return true }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(decoding: data, as: UTF8.self).contains("Drag completed")
        }.value
    }

    /// A short record in Tidy's support folder (drag.log), so a drag that didn't work can be traced.
    static func note(_ line: String) {
        let url = AppModel.shared.env.supportDir.appendingPathComponent("drag.log")
        LocalLog.trim(url)
        let stamp = ISO8601DateFormatter().string(from: Date())
        let text = "\(stamp) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close()
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
