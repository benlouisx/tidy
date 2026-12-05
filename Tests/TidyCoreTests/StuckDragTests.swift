import Testing
@testable import TidyCore

@Suite struct StuckDragTests {
    // lines as `log show --style compact` prints them on a real Mac
    let ok = "2026-11-29 10:33:39.792 Df screencaptureui[57703:a1bc16] [com.apple.screencapture:annotations] Drag completed with copy/move"
    let ipc = "2026-11-29 11:14:55.707 E  screencaptureui[57703:a1bc16] [com.apple.HIServices:DragAndDrop] 10d SendDragIPCMessage failed with error -1866"
    let refused = "2026-11-30 01:46:16.937 E  screencaptureui[57703:a1bc16] [com.apple.AppKit:DragAndDrop] Cannot start a new drag. A previous drag has not finished."

    @Test func dragThatNeverFinishedIsStuck() {
        #expect(StuckDrag.isStuck(log: [ok, ipc, ipc].joined(separator: "\n")))
        #expect(StuckDrag.isStuck(log: [ok, ipc, refused, refused].joined(separator: "\n")))
        #expect(StuckDrag.isStuck(log: refused))
    }

    @Test func finishedDragsAreFine() {
        #expect(!StuckDrag.isStuck(log: ""))
        #expect(!StuckDrag.isStuck(log: ok))
        // a hiccup that still ended in a drop
        #expect(!StuckDrag.isStuck(log: [ipc, ok].joined(separator: "\n")))
    }
}
