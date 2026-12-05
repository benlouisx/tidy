import Foundation

/// macOS's screenshot helper (screencaptureui) draws the floating thumbnail. If a drag from it never
/// finishes, it refuses every later drag ("A previous drag has not finished") and its thumbnails stop
/// saving on their own: each screenshot reaches the Desktop only when the next one is taken. Only a
/// restart of the helper clears it. This reads the helper's log to tell that state apart from a
/// thumbnail someone simply kept open.
public enum StuckDrag {
    static let failures = ["previous drag has not finished", "SendDragIPCMessage failed"]
    static let finished = "Drag completed"

    /// For `log show --predicate`: only the helper's drag lines.
    public static let predicate = "process == \"screencaptureui\" AND (eventMessage CONTAINS \"previous drag has not finished\""
        + " OR eventMessage CONTAINS \"SendDragIPCMessage failed\" OR eventMessage CONTAINS \"Drag completed\")"

    /// True when the helper's last drag never finished: a failure with no completed drag after it.
    public static func isStuck(log: String) -> Bool {
        var stuck = false
        for line in log.split(whereSeparator: \.isNewline) {
            if line.contains(finished) { stuck = false }
            else if failures.contains(where: { line.contains($0) }) { stuck = true }
        }
        return stuck
    }
}
