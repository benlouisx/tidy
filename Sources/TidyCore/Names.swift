import Foundation

/// How Tidy decides a name is worth replacing, and how a model's answer becomes an honest file name.
/// Accuracy over coverage: a good name is never touched, and a word the file doesn't back up never
/// makes it into a name.
public enum NameRules {
    /// Words that say nothing about a file on their own ("IMG_2775", "document (3)", "download").
    static let generic: Set<String> = [
        "download", "downloads", "file", "files", "document", "documents", "doc", "docs", "untitled", "unnamed",
        "image", "images", "img", "photo", "photos", "pic", "pics", "picture", "scan", "scanned", "attachment",
        "attachments", "export", "exported", "output", "print", "printout", "temp", "tmp", "new", "copy", "final",
        "draft", "pdf", "dsc", "dscn", "dscf", "pxl", "mvimg", "screenshot", "screen", "shot", "capture", "report",
        "invoice", "receipt", "statement", "data", "sheet", "page", "form", "letter", "upload", "uploaded", "media",
        "video", "audio", "clip", "rec", "recording", "camera", "whatsapp", "signal", "telegram", "fullsizerender",
        "edited", "generated", "default", "item", "record", "version", "ver", "rev", "blob", "attachment", "share",
        "shared", "sample", "test", "image0", "frame", "still", "snapshot", "noname", "none", "null", "undefined",
    ]

    /// Kinds of thing a file can be. A model may use these without the file spelling them out.
    static let describers: Set<String> = [
        "invoice", "receipt", "statement", "contract", "agreement", "lease", "renewal", "resume", "cv", "ticket",
        "tickets", "boarding", "pass", "itinerary", "booking", "reservation", "confirmation", "quote", "estimate",
        "proposal", "report", "slides", "deck", "presentation", "spreadsheet", "budget", "form", "application",
        "letter", "certificate", "policy", "manual", "guide", "menu", "schedule", "timetable", "syllabus",
        "transcript", "paystub", "payslip", "tax", "taxes", "return", "bill", "order", "shipping", "label",
        "photo", "logo", "diagram", "chart", "map", "poster", "flyer", "brochure", "catalog", "newsletter",
        "article", "paper", "notes", "minutes", "agenda", "invite", "invitation", "card", "passport", "license",
        "warranty", "terms", "nda", "plan", "design", "mockup", "wireframe", "icon", "banner", "thumbnail",
        "screenshot", "page", "website", "site", "settings", "calendar", "notification", "dialog", "chat",
        "message", "messages", "email", "inbox", "code", "terminal", "error", "dashboard", "pricing", "checkout",
        "cart", "profile", "login", "signup", "onboarding", "editor", "preview", "graph", "table", "list", "recipe",
        "portrait", "selfie", "landscape", "sunset", "beach", "city", "street", "dog", "cat", "food", "drawing",
        "sketch", "illustration", "wallpaper", "meme", "screenshots", "photos", "scan", "id", "w2", "w9",
        "summary", "overview", "draft", "signed", "cover", "brief", "spec", "specs", "roadmap", "timeline",
    ]

    static let months: [String: [String]] = [
        "jan": ["jan", "january"], "feb": ["feb", "february"], "mar": ["mar", "march"], "apr": ["apr", "april"],
        "may": ["may"], "jun": ["jun", "june"], "jul": ["jul", "july"], "aug": ["aug", "august"],
        "sep": ["sep", "sept", "september"], "oct": ["oct", "october"], "nov": ["nov", "november"],
        "dec": ["dec", "december"],
    ]

    /// Short words that still carry meaning in a file name.
    static let keepShort: Set<String> = ["us", "uk", "eu", "ai", "ui", "ux", "tv", "pr", "hr", "id", "q1", "q2", "q3", "q4",
                                         "w2", "w9", "3d", "4k", "ar", "vr", "ny", "la", "sf", "dc", "go", "ok", "cv", "os",
                                         "ip", "ev", "pc", "nyc"]

    static let filler: Set<String> = ["the", "a", "an", "of", "for", "and", "to", "in", "on", "at", "by", "with", "from", "your", "my"]

    // MARK: is this name worth replacing?

    /// True when a download's name tells you nothing: camera and messenger names, numbers, random ids,
    /// "document (3)". Anything with a real word in it ("Figma-124.3", "lease renewal") is left alone.
    public static func needsName(_ fileName: String) -> Bool {
        var stem = Rules.splitExt(fileName).stem.lowercased()
        // browser and Finder duplicates: "file (1)", "file-1", "file copy 2"
        stem = stem.replacingOccurrences(of: "\\s*\\(\\d+\\)$", with: "", options: .regularExpression)
        stem = stem.replacingOccurrences(of: "\\s+copy(\\s+\\d+)?$", with: "", options: .regularExpression)
        if stem.hasPrefix("untitled") { return true }
        let compact = stem.filter { $0.isLetter || $0.isNumber }
        if compact.isEmpty { return true }
        if isRandomID(compact) { return true }
        let words = tokens(stem)
        // short words that carry meaning count too: "Q4 report" and "W2 2026" are real names
        let meaningful = words.filter { w in
            (w.count >= 3 || keepShort.contains(w)) && w.contains(where: \.isLetter) && !generic.contains(w) && !isRandomID(w)
                && !(w.count >= 8 && w.contains(where: \.isNumber))
        }
        return meaningful.isEmpty
    }

    /// "a8f3e9c2b1d4", "f_3a9c1e77", "Xk9fQ2LmP0aZ7bT1"
    static func isRandomID(_ s: String) -> Bool {
        let lower = s.lowercased()
        let hasDigit = lower.contains(where: \.isNumber), hasLetter = lower.contains(where: \.isLetter)
        if lower.count >= 10, hasDigit, hasLetter, lower.allSatisfy({ $0.isHexDigit }) { return true }
        // long mixed runs with no vowels pattern of real words: 16+ chars, digits and letters interleaved
        if lower.count >= 16, hasDigit, hasLetter {
            let switches = zip(lower, lower.dropFirst()).filter { $0.0.isNumber != $0.1.isNumber }.count
            return switches >= 4
        }
        return false
    }

    /// Letter runs and digit runs: "IMG_2775" -> ["img", "2775"], "inv0042" -> ["inv", "0042"]
    static func tokens(_ s: String) -> [String] {
        var out: [String] = [], cur = ""
        var curIsDigit: Bool?
        for ch in s.lowercased() {
            guard ch.isASCII, ch.isLetter || ch.isNumber else {
                if !cur.isEmpty { out.append(cur) }; cur = ""; curIsDigit = nil; continue
            }
            let d = ch.isNumber
            if let c = curIsDigit, c != d, !cur.isEmpty, !(cur.count <= 2 && !c) { out.append(cur); cur = "" }
            cur.append(ch); curIsDigit = d
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    // MARK: model answer -> name

    /// "Stripe Invoice #1043 – Nov 2026" -> "stripe-invoice-1043-nov-2026". Keeps years and real numbers,
    /// drops stray one- or two-digit numbers, word fragments, filler, repeats and split compounds
    /// ("quicktime-player-quick-time" -> "quicktime-player"). nil when nothing honest is left.
    public static func clean(_ raw: String, maxWords: Int = 7, maxLength: Int = 60) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let line = s.split(whereSeparator: \.isNewline).first { s = String(line) }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`*.:"))
        s = s.applyingTransform(.toLatin, reverse: false) ?? s
        s = s.applyingTransform(.stripDiacritics, reverse: false) ?? s
        s = s.lowercased()
        if let dot = s.lastIndex(of: "."), s.distance(from: dot, to: s.endIndex) <= 5,
           s[s.index(after: dot)...].allSatisfy(\.isLetter) { s = String(s[..<dot]) }
        if s == "keep" || s.hasPrefix("keep ") || s.hasPrefix("i can") || s.hasPrefix("sorry") { return nil }
        var words = s.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }).map(String.init)
        words = words.filter { w in
            if filler.contains(w) { return false }
            if ["file", "download", "downloaded", "copy", "final", "untitled", "screenshot", "png", "jpg", "pdf"].contains(w) { return false }
            if w.allSatisfy(\.isNumber) { return w.count >= 3 && w.count <= 10 }
            if w.count <= 2 { return keepShort.contains(w) }
            return true
        }
        // split compounds: "quick" + "time" when "quicktime" is there too
        let set = Set(words)
        var drop = Set<Int>()
        for i in words.indices.dropLast() where set.contains(words[i] + words[i + 1]) { drop.insert(i); drop.insert(i + 1) }
        words = words.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
        var seen = Set<String>()
        words = words.filter { seen.insert($0).inserted }
        var out: [String] = []
        for w in words.prefix(maxWords) {
            if (out + [w]).joined(separator: "-").count > maxLength { break }
            out.append(w)
        }
        let joined = out.joined(separator: "-")
        return joined.count >= 3 ? joined : nil
    }

    /// Drops every word the file doesn't back up. A word counts when it (or its first five letters)
    /// appears in the file's text, its old name or where it came from; kinds of document ("invoice",
    /// "boarding pass") count when they appear or when the file is mostly pictures; month names count
    /// only when the text has that month. nil when fewer than `minWords` words survive.
    public static func grounded(_ slug: String, in evidence: String, minWords: Int = 2, allowDescribers: Bool = true) -> String? {
        let hay = " " + evidence.lowercased().map { ($0.isLetter || $0.isNumber) ? $0 : " " }.reduce(into: "") { $0.append($1) } + " "
        let squashed = hay.replacingOccurrences(of: " ", with: "")
        func appears(_ w: String) -> Bool {
            if hay.contains(" \(w)") || squashed.contains(w) { return true }
            if w.count >= 6 { return hay.contains(" \(w.prefix(5))") }
            return false
        }
        let kept = slug.split(separator: "-").map(String.init).filter { w in
            if let forms = months[String(w.prefix(3))], forms.contains(w) { return forms.contains { hay.contains(" \($0)") } }
            if w.allSatisfy(\.isNumber) { return hay.contains(w) }
            if appears(w) { return true }
            return allowDescribers && describers.contains(w)
        }
        guard kept.count >= minWords, kept.contains(where: { !describers.contains($0) || appears($0) }) else { return nil }
        return kept.joined(separator: "-")
    }

    /// Your own name, as you typed it: only what Finder can't take ("/" and ":") is swapped, a typed
    /// extension isn't doubled, and the file keeps its own. nil for an empty or hidden name.
    public static func manualFileName(_ typed: String, original: String) -> String? {
        var t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.replacingOccurrences(of: "[/:]", with: "-", options: .regularExpression)
        let ext = Rules.splitExt(original).ext
        if !ext.isEmpty, t.lowercased().hasSuffix("." + ext.lowercased()) { t = String(t.dropLast(ext.count + 1)) }
        t = t.trimmingCharacters(in: .whitespaces)
        t = String(t.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        guard !t.isEmpty, !t.hasPrefix("."), t.utf8.count <= 220 else { return nil }
        return ext.isEmpty ? t : "\(t).\(ext)"
    }

    /// "stripe-invoice-1043" + "pdf" -> "stripe-invoice-1043.pdf"
    public static func fileName(slug: String, original: String) -> String {
        let ext = Rules.splitExt(original).ext
        return ext.isEmpty ? slug : "\(slug).\(ext.lowercased())"
    }
}
