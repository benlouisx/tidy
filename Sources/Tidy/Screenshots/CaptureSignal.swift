import AppKit

/// Hears a screenshot the moment it's taken, seconds before macOS saves the file.
///
/// macOS saves a screenshot only once its floating thumbnail has gone (about 5 s, longer when you
/// hold or drag it), so a card that waits for the file is always late. macOS's screenshot helper
/// (screencaptureui) logs the moment itself: the capture tool connects to it once when the crosshair
/// comes up and again at the capture, then quits within a fraction of a second. A shot cancelled
/// with Esc never connects the second time, and a recording keeps its tool running, so "connected
/// twice, then quit" is exactly a screenshot.
///
/// The same stream says when a drag out of the thumbnail was really dropped ("Drag completed"),
/// so Tidy doesn't have to search the log after each drop.
@MainActor
final class CaptureSignal {
    static let shared = CaptureSignal()

    /// A screenshot was just taken.
    var onCapture: (() -> Void)?

    private var process: Process?
    private var buffer = Data()
    private var connects: [Int32: Int] = [:]
    private var dragsCompleted: [Date] = []
    private var wanted = false

    var isListening: Bool { process?.isRunning == true }

    func start() {
        wanted = true
        guard process == nil else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        p.arguments = ["stream", "--style", "compact", "--predicate",
                       #"process == "screencaptureui" AND (eventMessage CONTAINS "screencaptureui.peer" OR eventMessage CONTAINS "client process (pid" OR eventMessage CONTAINS "Drag completed")"#]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { h.readabilityHandler = nil; return }
            Task { @MainActor in CaptureSignal.shared.consume(d) }
        }
        p.terminationHandler = { _ in
            Task { @MainActor in
                let s = CaptureSignal.shared
                s.process = nil
                // log stream ended by itself (logd restarted): listen again in a moment
                guard s.wanted else { return }
                try? await Task.sleep(for: .seconds(5))
                if s.wanted { s.start() }
            }
        }
        do { try p.run(); process = p } catch { process = nil }
    }

    func stop() {
        wanted = false
        process?.terminate()
        process = nil
    }

    /// The thumbnail was dropped somewhere since this moment (nil: not listening, so unknown).
    func dropCompleted(since: Date) -> Bool? {
        guard isListening else { return nil }
        return dragsCompleted.contains { $0 >= since.addingTimeInterval(-0.5) }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...nl)
            handle(line)
        }
    }

    func handle(_ line: String) {
        if line.contains("Drag completed") {
            dragsCompleted.append(Date())
            dragsCompleted.removeAll { Date().timeIntervalSince($0) > 120 }
            return
        }
        if line.contains("activating connection"), let pid = Self.pid(in: line, after: "screencaptureui.peer[") {
            connects[pid, default: 0] += 1
            if connects.count > 32 { connects.removeAll() }
            return
        }
        if let pid = Self.pid(in: line, after: "client process (pid ") {
            // the tool quits right after the capture; the second of its two connections was the shot
            if let n = connects.removeValue(forKey: pid), n >= 2 { onCapture?() }
        }
    }

    static func pid(in line: String, after marker: String) -> Int32? {
        guard let r = line.range(of: marker) else { return nil }
        return Int32(line[r.upperBound...].prefix { $0.isNumber })
    }
}
