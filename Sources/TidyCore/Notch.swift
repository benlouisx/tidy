import CoreGraphics
import Foundation

/// Where the camera housing is on a screen, and the spots around it that Tidy reacts to.
/// Plain geometry in screen coordinates (origin bottom left), so it can be tested without a screen.
public enum NotchLayout {
    /// The camera housing: the gap between the two halves of the menu bar. nil on a screen without one.
    public static func notch(screen: CGRect, safeTop: CGFloat, left: CGRect?, right: CGRect?) -> CGRect? {
        guard safeTop > 0, let l = left, let r = right, r.minX - l.maxX > 40 else { return nil }
        return CGRect(x: l.maxX, y: screen.maxY - safeTop, width: r.minX - l.maxX, height: safeTop)
    }

    /// Pointing here opens the recent files: the housing itself, or on a screen without one a thin
    /// strip at the very top, in the middle. It reaches a little above the screen, since the pointer
    /// stops on the top edge.
    public static func hotZone(screen: CGRect, notch: CGRect?) -> CGRect {
        if let n = notch { return CGRect(x: n.minX, y: n.minY, width: n.width, height: n.height + 2) }
        return CGRect(x: screen.midX - 90, y: screen.maxY - 3, width: 180, height: 5)
    }

    /// A dragged file this close to the top middle of the screen brings the drop target out.
    /// `leaving` is the wider area it has to leave again before the target goes back in.
    public static func isNear(_ p: CGPoint, screen: CGRect, leaving: Bool = false) -> Bool {
        let down: CGFloat = leaving ? 250 : 170, side: CGFloat = leaving ? 430 : 320
        return p.x >= screen.minX && p.x <= screen.maxX && p.y >= screen.minY && p.y <= screen.maxY + 2
            && screen.maxY - p.y < down && abs(p.x - screen.midX) < side
    }
}

/// What Tidy does with a file dropped on the notch.
public enum DropFiling {
    public enum Verdict: Equatable, Sendable {
        /// Loose at the top of a folder Tidy tidies: it's named and put into its folder there.
        case file(root: URL)
        /// Already inside one of Tidy's folders.
        case alreadyTidy(folder: String)
        /// Folders stay where they are.
        case folder
        /// Somewhere Tidy doesn't tidy: left alone.
        case outside
    }

    /// `roots`: the folders Tidy tidies (Desktop, Downloads, the screenshot folder).
    public static func verdict(for url: URL, isDirectory: Bool, isPackage: Bool, roots: [URL]) -> Verdict {
        if isDirectory && !isPackage { return .folder }
        func resolved(_ u: URL) -> String { u.standardizedFileURL.resolvingSymlinksInPath().path }
        let parent = url.deletingLastPathComponent()
        let parentPath = resolved(parent), grandPath = resolved(parent.deletingLastPathComponent())
        for root in roots {
            let r = resolved(root)
            if parentPath == r { return .file(root: root) }
            if grandPath == r, Category.fromFolderName(parent.lastPathComponent) != nil {
                return .alreadyTidy(folder: parent.lastPathComponent)
            }
        }
        return .outside
    }
}

/// The files Tidy named or put away most recently, newest first, for the row under the notch.
public enum Recents {
    public static func files(in runs: [Run], limit: Int = 5,
                             exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [URL] {
        var out: [URL] = []
        var seen = Set<String>()
        for run in runs where !run.undone {
            // within one tidy, the last file handled first
            for op in run.ops.reversed() where op.op == .move || op.op == .rename {
                guard let to = op.to, seen.insert(to).inserted, exists(to) else { continue }
                out.append(URL(fileURLWithPath: to))
                if out.count == limit { return out }
            }
        }
        return out
    }

    /// The folders Tidy has put the most files into lately, most used first (a tie goes to the one
    /// used last), for the row under the recent files.
    public static func folders(in runs: [Run], limit: Int = 4, lookBack: Int = 400,
                               exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [URL] {
        var count: [String: Int] = [:]
        var order: [String] = []
        var seen = 0
        for run in runs where !run.undone {
            for op in run.ops.reversed() where op.op == .move {
                guard let to = op.to, seen < lookBack else { continue }
                seen += 1
                let dir = (to as NSString).deletingLastPathComponent
                if count[dir] == nil { order.append(dir) }
                count[dir, default: 0] += 1
            }
        }
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        return order.sorted { (count[$0]!, -rank[$0]!) > (count[$1]!, -rank[$1]!) }
            .filter(exists).prefix(limit).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
}
