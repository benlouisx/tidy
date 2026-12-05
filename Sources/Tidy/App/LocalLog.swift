import Foundation

/// Tidy's own logs (problems.log, drag.log) stay on this Mac in Application Support/Tidy and are never
/// sent anywhere. They're kept small: past 512 KB, the older half goes.
enum LocalLog {
    static let limit = 512 * 1024

    static func trim(_ url: URL) {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > limit,
              let data = try? Data(contentsOf: url) else { return }
        var tail = data.suffix(limit / 2)
        // start on a whole line
        if let nl = tail.firstIndex(of: 0x0A) { tail = tail[tail.index(after: nl)...] }
        try? Data(tail).write(to: url, options: .atomic)
    }
}
