import Foundation

/// Putting folders that belong together into one ("Pine Studio, Orbit and Fernpost into Harbor
/// Studio"). The words can be typed or dictated; these rules turn them into moves Tidy can trust: only
/// folders that are really there, never a folder into itself, and a target that is either a real
/// folder or a new one with a clean name. Every move goes through Mover, so Undo puts it all back.
public enum FolderGroups {
    public struct Move: Equatable, Sendable, Identifiable, Codable {
        /// a folder at the top of the location, exactly as named on disk
        public var folder: String
        /// an existing folder there, or a new one to make
        public var into: String
        public var id: String { folder }
        public init(folder: String, into: String) { self.folder = folder; self.into = into }
    }

    /// Folders at the top of `root`: not hidden, not packages (apps, bundles), not links.
    public static func folders(in root: URL) -> [String] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys),
                                                                 options: [.skipsHiddenFiles])) ?? []
        return urls.compactMap { u -> String? in
            guard let rv = try? u.resourceValues(forKeys: keys), rv.isDirectory == true,
                  rv.isPackage != true, rv.isSymbolicLink != true else { return nil }
            return u.lastPathComponent
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Lowercase letters and digits only: "Orbit-Share-Cards 2" -> "orbitsharecards2".
    static func key(_ s: String) -> String {
        String(s.lowercased().applyingTransform(.stripDiacritics, reverse: false) ?? s.lowercased())
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static func words(_ s: String) -> [String] {
        s.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    /// The real folder someone meant: case, spaces and dashes don't matter.
    public static func match(_ said: String, in folders: [String]) -> String? {
        let k = key(said)
        guard !k.isEmpty else { return nil }
        if let exact = folders.first(where: { key($0) == k }) { return exact }
        // "harbor studio folder" -> "Harbor Studio": the longest folder whose whole name is in what was said
        let inside = folders.filter { let f = key($0); return f.count >= 3 && k.contains(f) }
        return inside.max { key($0).count < key($1).count }
    }

    /// A new folder's name from what was said: "a new folder called client work" -> "Client Work".
    static func newFolderName(_ said: String) -> String? {
        var w = said.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let filler: Set<String> = ["a", "an", "the", "my", "new", "folder", "folders", "called", "named", "one", "single"]
        w = w.map { $0.trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty && !filler.contains($0.lowercased()) }
        guard !w.isEmpty else { return nil }
        let name = w.map { $0.first!.isLowercase ? $0.prefix(1).uppercased() + $0.dropFirst() : $0 }.joined(separator: " ")
        guard name.count <= 60, Safety.isSafeName(name) else { return nil }
        return name
    }

    /// Keeps the moves that make sense: real folders, never into itself, one target per folder, and a
    /// folder that receives others stays where it is.
    public static func valid(_ moves: [Move], folders: [String]) -> [Move] {
        var out: [Move] = []
        var seen = Set<String>()
        for m in moves {
            guard let f = match(m.folder, in: folders), !seen.contains(f),
                  let into = match(m.into, in: folders) ?? newFolderName(m.into),
                  key(into) != key(f) else { continue }
            seen.insert(f)
            out.append(Move(folder: f, into: into))
        }
        let targets = Set(out.map { key($0.into) })
        return out.filter { !targets.contains(key($0.folder)) }
    }

    static let joiners = [" into ", " inside ", " under ", " in ", " to "]

    /// Plain requests without the model: "put A, B and C into D". The folders named before into/in/
    /// inside/under/to, and the place after it. A name counts when its whole name is there
    /// ("pine studio") or its first word is ("orbit" -> every Orbit folder).
    public static func parse(_ request: String, folders: [String]) -> [Move] {
        // cut at the last joiner, keeping the words as typed (a new folder keeps its capitals: "FIG")
        let padded = " " + request + " "
        guard let cut = joiners.compactMap({ j in padded.range(of: j, options: [.backwards, .caseInsensitive]) })
            .max(by: { $0.lowerBound < $1.lowerBound }) else { return [] }
        let left = String(padded[..<cut.lowerBound]), right = String(padded[cut.upperBound...])
        guard let into = match(right, in: folders) ?? newFolderName(right) else { return [] }
        let leftKey = key(left), leftWords = Set(words(left))
        var moves: [Move] = []
        for f in folders where key(f) != key(into) {
            let fk = key(f)
            let first = words(f).first ?? ""
            if (fk.count >= 3 && leftKey.contains(fk)) || (first.count >= 4 && leftWords.contains(first)) {
                moves.append(Move(folder: f, into: into))
            }
        }
        return valid(moves, folders: folders)
    }

    /// Moves each folder inside its target (made if it's new). Every step is undoable.
    public static func apply(_ moves: [Move], root: URL, mover: Mover) -> (ops: [Operation], problems: [String]) {
        var ops: [Operation] = []
        var problems: [String] = []
        for m in moves {
            let src = root.appendingPathComponent(m.folder, isDirectory: true)
            do { ops += try mover.move(src, into: m.into) }
            catch { problems.append(FileProblem.plain(error, name: m.folder, action: .move(into: m.into))) }
        }
        return (ops, problems)
    }
}
