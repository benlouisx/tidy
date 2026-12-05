import Foundation

/// The folders Tidy sorts into, in order. Screen Recordings has its own folder because on a Desktop
/// they pile up next to the screenshots.
public enum Category: String, CaseIterable, Codable, Sendable, Identifiable {
    case screenshots = "Screenshots"
    case screenRecordings = "Screen Recordings"
    case images = "Images"
    case documents = "Documents"
    case spreadsheets = "Spreadsheets"
    case presentations = "Presentations"
    case video = "Video"
    case audio = "Audio"
    case archives = "Archives"
    case installers = "Installers"
    case code = "Code"
    case fonts = "Fonts"
    case other = "Other"

    public var id: String { rawValue }
    public var folderName: String { rawValue }

    /// SF Symbol for sidebars and rows.
    public var symbol: String {
        switch self {
        case .screenshots: return "camera.viewfinder"
        case .screenRecordings: return "record.circle"
        case .images: return "photo"
        case .documents: return "doc.text"
        case .spreadsheets: return "tablecells"
        case .presentations: return "rectangle.on.rectangle"
        case .video: return "film"
        case .audio: return "waveform"
        case .archives: return "archivebox"
        case .installers: return "externaldrive"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .fonts: return "textformat"
        case .other: return "folder"
        }
    }

    public static func fromFolderName(_ name: String) -> Category? {
        allCases.first { $0.folderName.caseInsensitiveCompare(name) == .orderedSame }
    }
}

public enum Rules {
    static let extTable: [Category: String] = [
        .images: "png jpg jpeg heic heif gif webp avif tif tiff bmp svg ico icns raw dng cr2 cr3 nef arw orf rw2 psd ai eps sketch fig xd afphoto afdesign",
        .documents: "pdf doc docx pages rtf rtfd txt text md markdown odt epub mobi tex",
        .spreadsheets: "xls xlsx xlsm numbers csv tsv ods",
        .presentations: "ppt pptx key odp",
        .video: "mp4 mov m4v avi mkv webm wmv flv mpg mpeg 3gp mts",
        .audio: "mp3 m4a wav aif aiff flac aac ogg oga opus mid midi caf m4r",
        .archives: "zip rar 7z tar gz tgz bz2 tbz tbz2 xz txz zst lz lzma cpgz sit sitx",
        .installers: "dmg pkg mpkg iso app",
        .code: "py js mjs cjs ts tsx jsx json html htm css scss sass less sh zsh bash rb go rs java kt swift c h cc cpp hpp m mm php sql yml yaml toml xml ipynb lua r pl ini cfg conf plist",
        .fonts: "ttf otf woff woff2 ttc dfont",
    ]

    public static let extCategory: [String: Category] = {
        var map: [String: Category] = [:]
        for (cat, exts) in extTable {
            for e in exts.split(separator: " ") { map[String(e)] = cat }
        }
        return map
    }()

    public static let partialExts: Set<String> = ["crdownload", "download", "part", "partial", "opdownload"]
    public static let packageExts: Set<String> = ["app", "rtfd", "pages", "numbers", "key", "download", "bundle", "pkg", "mpkg",
                                                  "fcpbundle", "photoslibrary", "sparsebundle", "band", "logicx", "sketch"]
    public static let installerExts: Set<String> = ["dmg", "pkg", "mpkg"]
    public static let shotExts: Set<String> = ["png", "jpg", "jpeg", "heic", "tif", "tiff", "gif", "webp"]

    static let shotRegex = try! NSRegularExpression(
        pattern: "^(screen ?shot|screenshot|cleanshot|screen capture|capture d.?.cran|bildschirmfoto|captura de pantalla|schermata|\u{30b9}\u{30af}\u{30ea}\u{30fc}\u{30f3}\u{30b7}\u{30e7}\u{30c3}\u{30c8})",
        options: [.caseInsensitive])
    /// macOS's own recording names, in the languages it ships most
    static let recordingRegex = try! NSRegularExpression(
        pattern: "^(screen recording|bildschirmaufnahme|enregistrement de l.?.cran|grabaci.n de pantalla|registrazione schermo|grava..o de (tela|ecr.)|\u{753B}\u{9762}\u{53CE}\u{9332})",
        options: [.caseInsensitive])
    static let recordingExts: Set<String> = ["mov", "mp4"]
    static let copyRegex = try! NSRegularExpression(pattern: "(?: \\(\\d+\\)| copy(?: \\d+)?| \\d{1,2}|-\\d{1,2})$", options: [.caseInsensitive])
    static let versionish = try! NSRegularExpression(pattern: "^(v?\\d+[a-z]{0,3}\\d*|b\\d+|r\\d+|rc\\d*|build\\d*|beta\\d*|alpha\\d*|[0-9a-f]{7,})$")

    static let platformWords: Set<String> = [
        "mac", "macos", "osx", "darwin", "apple", "silicon", "applesilicon", "arm", "arm64",
        "aarch64", "x64", "x86", "amd64", "intel", "universal", "univ", "setup", "installer",
        "install", "latest", "release", "stable", "beta", "alpha", "signed", "full", "en", "us",
        "enus", "update", "desktop", "app", "client", "dmg", "pkg", "x86_64", "64bit", "64",
    ]
    static let leadNoise: Set<String> = ["install", "setup", "installer", "get", "download"]
    static let genericAppKeys: Set<String> = ["install", "setup", "installer", "app", "mac", "update", "download", "file",
                                              "untitled", "archive", "test", "demo"]

    static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// ("Report", "pdf"). Plain folders have no extension; only package folders do.
    public static func splitExt(_ name: String, isDirectory: Bool = false) -> (stem: String, ext: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        let stem = String(name[..<dot])
        let ext = String(name[name.index(after: dot)...])
        if ext.isEmpty || ext.contains(" ") || ext.count > 12 { return (name, "") }
        let lower = ext.lowercased()
        if isDirectory && !packageExts.contains(lower) { return (name, "") }
        return (stem, lower)
    }

    /// "lease-renewal (1)" -> "lease-renewal"; "Report copy 2" -> "Report".
    public static func baseStem(_ stem: String) -> String {
        var s = stem
        for _ in 0..<3 {
            let t = copyRegex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
            if t == s || t.isEmpty { break }
            s = t
        }
        return s
    }

    public static func hasCopySuffix(_ stem: String) -> Bool { matches(copyRegex, stem) }

    public static func appKey(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII })
    }

    /// "Lumen-4.2" -> "lumen"; "Visual Studio Code-darwin-arm64" -> "visualstudiocode".
    /// nil when anything left over is not a version or platform word (be conservative).
    public static func installerKey(_ stem: String) -> String? {
        let lowered = stem.lowercased().replacingOccurrences(of: "x86_64", with: "x64")
        var toks = lowered.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }).map(String.init)
        while let first = toks.first, leadNoise.contains(first) { toks.removeFirst() }
        var lead: [String] = []
        var i = 0
        while i < toks.count, !(matches(versionish, toks[i]) || platformWords.contains(toks[i])) {
            lead.append(toks[i]); i += 1
        }
        let rest = toks[i...]
        if lead.isEmpty { return nil }
        if rest.contains(where: { !(matches(versionish, $0) || platformWords.contains($0)) }) { return nil }
        let key = lead.joined()
        if key.count < 3 || genericAppKeys.contains(key) { return nil }
        return key
    }

    public static func isScreenshotName(_ name: String, ext: String) -> Bool {
        shotExts.contains(ext) && matches(shotRegex, name)
    }

    /// Where a top-level item belongs. nil for plain folders: they stay where they are.
    public static func category(name: String, ext: String, isDirectory: Bool, isPackage: Bool, isScreenCapture: Bool) -> Category? {
        if isDirectory && !isPackage { return nil }
        if shotExts.contains(ext) && (isScreenCapture || matches(shotRegex, name)) { return .screenshots }
        if recordingExts.contains(ext) && (isScreenCapture || matches(recordingRegex, name)) { return .screenRecordings }
        return extCategory[ext] ?? .other
    }
}
