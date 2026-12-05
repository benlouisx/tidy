import AppKit
import TidyCore

/// Keeps an eye on macOS's screenshot helper (screencaptureui), which draws the floating thumbnail.
/// When a drag from that thumbnail never finishes, the helper refuses every later drag and stops
/// saving thumbnails on its own until it restarts (it can stay stuck for hours). Tidy sees
/// the symptom first, because screenshots then land long after they were taken. It confirms it in
/// the helper's log and offers to restart the helper; macOS starts a fresh one with the next shot.
@MainActor
enum ScreenshotHelper {
    static let bundleID = "com.apple.screencaptureui"
    private static var lastCheck: Date?

    /// A screenshot reached the folder long after it was taken. Checks at most every ten minutes.
    static func screenshotLandedLate() {
        if let t = lastCheck, Date().timeIntervalSince(t) < 600 { return }
        lastCheck = Date()
        Task { if await isStuck() { offerFix() } }
    }

    /// Once at launch, quietly, in case the helper got stuck while Tidy wasn't running.
    static func checkAtLaunch() {
        Task {
            try? await Task.sleep(for: .seconds(8))
            if await isStuck() { offerFix() }
        }
    }

    static func offerFix(demo: Bool = false) {
        HUD.shared.show(symbol: "exclamationmark.triangle", text: "macOS screenshots are stuck and won't drag",
                        action: "Fix", hold: 30) { Task { await fix(demo: demo) } }
    }

    /// Restarts the helper. The thumbnail on screen right now goes with it, so it says to retake it.
    static func fix(demo: Bool = false) async {
        let ok = demo ? true : await restart()
        HUD.shared.show(symbol: ok ? "checkmark" : "xmark",
                        text: ok ? "Fixed. Screenshots drag again; retake the last one" : "Couldn't restart macOS's screenshot helper",
                        undo: nil)
    }

    static func isStuck() async -> Bool {
        guard let helper = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return false }
        // only this run of the helper counts, and no more than a day of it
        let since = max(helper.launchDate ?? .distantPast, Date().addingTimeInterval(-24 * 3600))
        let log = await Task.detached { readLog(since: since) }.value
        return StuckDrag.isStuck(log: log)
    }

    nonisolated private static func readLog(since: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        p.arguments = ["show", "--style", "compact", "--start", f.string(from: since), "--predicate", StuckDrag.predicate]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// Asks the helper to quit, then insists. Nothing to restart by hand: the next screenshot
    /// launches a fresh one.
    static func restart() async -> Bool {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        guard !running.isEmpty else { return true }
        running.forEach { $0.terminate() }
        for _ in 0..<20 where !running.allSatisfy(\.isTerminated) { try? await Task.sleep(for: .milliseconds(100)) }
        running.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
        for _ in 0..<10 where !running.allSatisfy(\.isTerminated) { try? await Task.sleep(for: .milliseconds(100)) }
        return running.allSatisfy(\.isTerminated)
    }
}
