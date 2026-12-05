import Foundation

/// One thing Tidy did, kept so it can be undone.
public struct Run: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case cleanup, autoSort, screenshotName, downloadName }
    public var id = UUID()
    public var date = Date()
    public var kind: Kind
    public var title: String
    public var root: String
    public var ops: [Operation]
    public var undone = false

    public init(kind: Kind, title: String, root: String, ops: [Operation]) {
        self.kind = kind
        self.title = title
        self.root = root
        self.ops = ops
    }
}

/// The undo log: ~/Library/Application Support/Tidy/history.json.
public final class History: @unchecked Sendable {
    public let file: URL
    public private(set) var runs: [Run] = []
    private let lock = NSLock()
    public var keep = 500

    public init(directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appendingPathComponent("history.json")
        if let d = try? Data(contentsOf: file) {
            if let r = try? JSONDecoder.tidy.decode([Run].self, from: d) { runs = r }
            else {
                // can't read it (damaged, or written by a newer Tidy): keep it aside rather than write over it
                let aside = directory.appendingPathComponent("history-unreadable-\(Int(Date().timeIntervalSince1970)).json")
                try? FileManager.default.moveItem(at: file, to: aside)
            }
        }
    }

    public static func defaultDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tidy", isDirectory: true)
    }

    public func add(_ run: Run) {
        lock.lock(); defer { lock.unlock() }
        runs.insert(run, at: 0)
        if runs.count > keep { runs.removeLast(runs.count - keep) }
        save()
    }

    public func markUndone(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        if let i = runs.firstIndex(where: { $0.id == id }) { runs[i].undone = true }
        save()
    }

    private func save() {
        if let d = try? JSONEncoder.tidy.encode(runs) { try? d.write(to: file, options: .atomic) }
    }
}

extension JSONEncoder {
    static var tidy: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }
}

extension JSONDecoder {
    static var tidy: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

public enum Fmt {
    /// Finder's units: decimal, "2.4 MB".
    public static func bytes(_ n: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        f.zeroPadsFractionDigits = false
        return f.string(fromByteCount: n)
    }

    /// "Nov 24", or "Nov 24, 2025" when it isn't this year.
    public static func day(_ d: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = cal.component(.year, from: d) == cal.component(.year, from: now) ? "MMM d" : "MMM d, yyyy"
        return f.string(from: d)
    }

    public static func count(_ n: Int, _ one: String, _ many: String? = nil) -> String {
        "\(n.formatted()) \(n == 1 ? one : (many ?? one + "s"))"
    }

    /// Files going to the Trash, saying plainly how many are duplicates:
    /// "12 duplicates", "3 files", "12 duplicates and 3 other files".
    public static func trashCount(_ total: Int, duplicates: Int) -> String {
        let d = min(max(duplicates, 0), total)
        if d == 0 { return count(total, "file") }
        if d == total { return count(total, "duplicate") }
        return "\(count(d, "duplicate")) and \(count(total - d, "other file"))"
    }
}

/// Screenshot naming rules. The model proposes words; these rules decide what ends up on disk.
public enum ScreenshotNames {
    static let dateRe = try! NSRegularExpression(pattern: "(\\d{4})-(\\d{2})-(\\d{2})")
    static let banned: Set<String> = ["screenshot", "screen", "shot", "capture", "image", "picture", "photo", "text", "of", "a", "an", "the", "png", "jpg", "jpeg", "file"]

    /// "Screenshot 2026-11-28 at 9.41.12 AM.png" -> "2026-11-28"
    public static func day(from name: String, fallback: Date? = nil) -> String? {
        if let m = dateRe.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)), let r = Range(m.range, in: name) {
            return String(name[r])
        }
        guard let d = fallback else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    static let timeRe = try! NSRegularExpression(pattern: "(\\d{4})-(\\d{2})-(\\d{2})\\D+?(\\d{1,2})[.:](\\d{2})[.:](\\d{2})(?:\\s*([AaPp])\\.?[Mm]\\.?)?")

    /// When it was taken, from macOS's own name: "Screenshot 2026-11-29 at 4.51.49\u{202F}PM.png".
    /// Works for 12- and 24-hour names. nil when the name doesn't carry a time. The clock follows
    /// the Mac's time zone as it changes (travel), never the one Tidy started in.
    public static func captureDate(from name: String, timeZone: TimeZone = .autoupdatingCurrent) -> Date? {
        guard let m = timeRe.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) else { return nil }
        func n(_ i: Int) -> Int? { Range(m.range(at: i), in: name).flatMap { Int(name[$0]) } }
        guard let y = n(1), let mo = n(2), let d = n(3), var h = n(4), let mi = n(5), let se = n(6) else { return nil }
        if let r = Range(m.range(at: 7), in: name) {
            let pm = name[r].lowercased() == "p"
            if h == 12 { h = pm ? 12 : 0 } else if pm { h += 12 }
        }
        var c = DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: se)
        c.timeZone = timeZone
        return Calendar(identifier: .gregorian).date(from: c)
    }

    /// Model output -> "boarding-pass-jfk". nil when nothing usable is left.
    public static func slug(_ raw: String, maxWords: Int = 6, maxLength: Int = 48) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let line = s.split(whereSeparator: \.isNewline).first { s = String(line) }
        s = s.applyingTransform(.toLatin, reverse: false) ?? s
        s = s.applyingTransform(.stripDiacritics, reverse: false) ?? s
        s = s.lowercased()
        if let dot = s.lastIndex(of: "."), s.distance(from: dot, to: s.endIndex) <= 5 { s = String(s[..<dot]) }
        var words = s.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }).map(String.init)
        words = words.filter { !banned.contains($0) }
        // dates and times belong to the prefix, not the slug
        words = words.filter { !($0.count >= 4 && $0.allSatisfy(\.isNumber) && ($0.hasPrefix("19") || $0.hasPrefix("20"))) }
        var seen = Set<String>()
        words = words.filter { seen.insert($0).inserted }
        var out: [String] = []
        for w in words.prefix(maxWords) {
            let next = (out + [w]).joined(separator: "-")
            if next.count > maxLength { break }
            out.append(w)
        }
        let joined = out.joined(separator: "-")
        return joined.count >= 3 ? joined : nil
    }

    /// "Screenshot 2026-12-01 at 9.41.22 AM.png" -> "2026-12-01 at 9.41.22 AM": the day and time exactly
    /// as macOS wrote them (its clock format, its narrow space before AM/PM, its word for "at" in the
    /// Mac's language). nil when the name has no time.
    static let whenRe = try! NSRegularExpression(
        pattern: "(\\d{4}-\\d{2}-\\d{2}) (\\p{L}+) (\\d{1,2}[.:]\\d{2}[.:]\\d{2}(?:[ \u{00A0}\u{202F}]?[AaPp]\\.?[Mm]\\.?)?)")

    public static func when(from name: String) -> String? {
        guard let m = whenRe.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
              let r = Range(m.range, in: name) else { return nil }
        return String(name[r])
    }

    /// The day and time for a file whose name doesn't carry them: when it was made, in the Mac's time
    /// zone, written the way macOS writes a screenshot's ("2026-12-01 at 9.41.22 AM").
    static func when(of date: Date, timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd 'at' h.mm.ss"
        let ampm = DateFormatter()
        ampm.locale = Locale(identifier: "en_US_POSIX")
        ampm.timeZone = timeZone
        ampm.dateFormat = "a"
        return f.string(from: date) + "\u{202F}" + ampm.string(from: date)
    }

    /// "boarding-pass-jfk 2026-11-28 at 9.41.12 AM.png": the words first, then the day and time it was
    /// taken, as macOS wrote them. No time in the original name: the
    /// file's own time; no time at all: the day only; nothing: the words only.
    public static func fileName(original: String, slug: String, created: Date?, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        let ext = Rules.splitExt(original).ext
        // read from the name without its extension, so "AM.png" never takes the dot along
        let stamp = when(from: Rules.splitExt(original).stem) ?? created.map { when(of: $0, timeZone: timeZone) } ?? day(from: original)
        let base = [slug, stamp].compactMap { $0 }.joined(separator: " ")
        return ext.isEmpty ? base : "\(base).\(ext)"
    }

    /// The words and the day (and time) of a Tidy name, in any shape Tidy has written:
    /// "weekly-sync-summary 2026-12-01 at 9.41.22 AM" (current), "weekly-sync-summary 2026-12-01" and
    /// "2026-12-01 weekly-sync-summary" (older versions). Any other name is all words.
    public static func split(stem: String) -> (words: String, date: String?) {
        if let m = whenRe.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem)),
           let r = Range(m.range, in: stem), r.upperBound == stem.endIndex, r.lowerBound > stem.startIndex,
           stem[stem.index(before: r.lowerBound)] == " " {
            return (String(stem[..<stem.index(before: r.lowerBound)]), String(stem[r]))
        }
        func isDay(_ s: Substring) -> Bool {
            s.count == 10 && dateRe.firstMatch(in: String(s), range: NSRange(location: 0, length: 10)) != nil
        }
        guard stem.count > 11 else { return (stem, nil) }
        let tail = stem.suffix(10), head = stem.prefix(10)
        if stem.dropLast(10).last == " ", isDay(tail) { return (String(stem.dropLast(11)), String(tail)) }
        if stem.dropFirst(10).first == " ", isDay(head) { return (String(stem.dropFirst(11)), String(head)) }
        return (stem, nil)
    }
}
