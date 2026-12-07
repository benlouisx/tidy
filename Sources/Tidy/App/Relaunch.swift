import AppKit

/// Restarts Tidy, for the one thing only a restart clears: a drag macOS lost midway, after which
/// AppKit won't start another drag from this process. The card that was up comes back afterwards.
@MainActor
enum Relaunch {
    /// Added to a test copy's restart, for dev checks.
    static var testArgs: [String] = []

    /// false: Tidy already restarted for this in the last minute, so it doesn't now.
    @discardableResult
    static func now(showingCardFor file: URL?) -> Bool {
        let model = AppModel.shared
        let d = model.env.defaults
        if let last = d.object(forKey: "relaunchedAt") as? Date, Date().timeIntervalSince(last) < 60 { return false }
        d.set(Date(), forKey: "relaunchedAt")
        if let file { d.set(file.path, forKey: "reopenCard") } else { d.removeObject(forKey: "reopenCard") }
        model.relaunching = true
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        if model.env.isTest {
            // a test copy runs its own binary again, with the same folders
            p.arguments = ["-c", #"sleep 0.7; exec "$0" --quiet "$@""#, Bundle.main.executablePath ?? ""] + testArgs
        } else {
            p.arguments = ["-c", #"sleep 0.7; /usr/bin/open -g "$0" --args --quiet"#, Bundle.main.bundlePath]
        }
        do { try p.run() } catch { model.relaunching = false; return false }
        NSApp.terminate(nil)
        return true
    }
}
