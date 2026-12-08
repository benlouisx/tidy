import AppKit
import FoundationModels
import PDFKit
import QuickLookThumbnailing
import TidyCore

// MARK: - What's in a file

/// The words and a picture of a file, read on this Mac.
struct DocContent: @unchecked Sendable {
    var text = ""
    var title: String?
    var kind = "file"
    var image: CGImage?
    var preview: NSImage?
    var site: String?
    /// photos and scans with few words: the picture tells more than the text
    var mostlyPicture = false
    var wordCount: Int { text.split(whereSeparator: { !$0.isLetter }).filter { $0.count >= 3 }.count }
}

enum DocReader {
    static let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "tiff", "tif", "bmp"]
    static let richExts: Set<String> = ["rtf", "rtfd", "doc", "docx", "odt"]
    /// Web pages are read as plain text (title and words), never handed to WebKit, which would load
    /// the page's images and scripts from the internet.
    static let webExts: Set<String> = ["html", "htm"]
    static let plainExts: Set<String> = ["txt", "md", "markdown", "csv", "tsv", "json", "xml", "log"]
    /// The one format each document is read as. Never left for AppKit to guess: a "document" that is
    /// really a web page would go to the HTML importer, which can load images from the internet.
    static func richType(_ ext: String) -> NSAttributedString.DocumentType? {
        switch ext {
        case "rtf": return .rtf
        case "rtfd": return .rtfd
        case "doc": return .docFormat
        case "docx": return .officeOpenXML
        case "odt": return .openDocument
        default: return nil
        }
    }
    /// A web page saved under a document's name keeps its name instead of being read.
    static func looksLikeMarkup(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        let head = String(decoding: (try? h.read(upToCount: 1024)) ?? Data(), as: UTF8.self)
            .replacingOccurrences(of: "\u{0}", with: "").lowercased()
        let start = head.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" || $0 == "\u{FFFD}" })
        return start.hasPrefix("<") || head.contains("<html") || head.contains("<!doctype")
    }
    /// Bigger documents keep their names: reading one would take a moment and lots of memory.
    static let maxRichBytes = 10_000_000
    static let lookExts: Set<String> = ["pptx", "ppt", "xlsx", "xls", "key", "numbers", "pages", "epub"]

    /// Files Tidy can read well enough to name. Archives, disk images, installers, audio and video keep
    /// their names: their content can't say what they are, and their names usually already do.
    static func canRead(_ name: String) -> Bool {
        let ext = Rules.splitExt(name).ext.lowercased()
        return ext == "pdf" || imageExts.contains(ext) || richExts.contains(ext) || webExts.contains(ext) || plainExts.contains(ext) || lookExts.contains(ext)
    }

    /// The start of a file as text (64 KB at most), however big the file is.
    static func head(_ url: URL, bytes: Int = 65_536) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let data = try? h.read(upToCount: bytes), !data.isEmpty else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func read(_ url: URL) async -> DocContent? {
        let ext = Rules.splitExt(url.lastPathComponent).ext.lowercased()
        var c = DocContent()
        c.site = site(for: url)
        if ext == "pdf" {
            guard let doc = PDFDocument(url: url) else { return nil }
            c.kind = "PDF, \(doc.pageCount) page\(doc.pageCount == 1 ? "" : "s")"
            c.title = (doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String).flatMap(usefulTitle)
            c.text = (0..<min(3, doc.pageCount)).compactMap { doc.page(at: $0)?.string }.joined(separator: "\n")
            if let page = doc.page(at: 0) {
                let thumb = page.thumbnail(of: NSSize(width: 1100, height: 1400), for: .mediaBox)
                c.preview = thumb
                c.image = thumb.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
            if c.wordCount < 15, let img = c.image {
                // a scan: read the page itself
                let t = Namer.readText(img)
                c.text = (t.largest + [t.body]).joined(separator: " | ")
                c.mostlyPicture = c.wordCount < 15
            }
        } else if imageExts.contains(ext) {
            guard let img = Namer.loadImage(url, maxPixel: 1600) else { return nil }
            c.kind = "\(ext.uppercased()) image"
            c.image = Namer.loadImage(url, maxPixel: 768) ?? img
            c.preview = NSImage(cgImage: c.image!, size: .zero)
            let t = Namer.readText(img)
            c.text = (t.largest + [t.body]).filter { !$0.isEmpty }.joined(separator: " | ")
            c.mostlyPicture = c.wordCount < 15
        } else if richExts.contains(ext) {
            let size = (try? url.resourceValues(forKeys: [.totalFileSizeKey]))?.totalFileSize ?? 0
            guard size <= maxRichBytes, let type = richType(ext), !looksLikeMarkup(url),
                  let text = await MainActor.run(body: { (try? NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil))?.string }) else { return nil }
            c.kind = "\(ext.uppercased()) document"
            c.text = String(text.prefix(4000))
            c.preview = await lookPreview(url)
        } else if webExts.contains(ext) {
            guard let html = head(url) else { return nil }
            c.kind = "web page"
            let title = html.range(of: "<title[^>]*>([^<]*)</title>", options: [.regularExpression, .caseInsensitive])
                .map { String(html[$0]).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression) }
            c.title = title.flatMap(usefulTitle)
            let body = html.replacingOccurrences(of: "(?is)<(script|style)[^>]*>.*?</\\1>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            c.text = String(body.prefix(3000))
        } else if plainExts.contains(ext) {
            guard let s = head(url) else { return nil }
            c.kind = "\(ext.uppercased()) file"
            c.text = String(s.prefix(3000))
            c.preview = await lookPreview(url)
        } else if lookExts.contains(ext) {
            // slides, spreadsheets, iWork: Quick Look draws the first page, Vision reads it
            guard let p = await lookPreview(url, size: 1200), let img = p.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            c.kind = ["pptx", "ppt", "key"].contains(ext) ? "slide deck" : ["xlsx", "xls", "numbers"].contains(ext) ? "spreadsheet" : "\(ext.uppercased()) document"
            c.preview = p
            c.image = img
            let t = Namer.readText(img)
            c.text = (t.largest + [t.body]).joined(separator: " | ")
        } else {
            return nil
        }
        c.text = Namer.redact(c.text).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        if c.preview == nil { c.preview = NSWorkspace.shared.icon(forFile: url.path) }
        return c
    }

    /// Titles like "Microsoft Word - Document1" or "untitled" say nothing.
    static func usefulTitle(_ t: String) -> String? {
        let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count >= 4, !NameRules.needsName(s + ".pdf") else { return nil }
        let lower = s.lowercased()
        if lower.hasPrefix("microsoft word") || lower.hasPrefix("untitled") || lower.hasSuffix(".doc") || lower.hasSuffix(".docx") { return nil }
        return s
    }

    static func lookPreview(_ url: URL, size: CGFloat = 600) async -> NSImage? {
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: 2, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req).nsImage
    }

    /// "stripe.com" from where the browser says the file came from.
    static func site(for url: URL) -> String? {
        var froms: [String] = []
        if let item = MDItemCreate(nil, url.path as CFString), let f = MDItemCopyAttribute(item, kMDItemWhereFroms) as? [String] { froms = f }
        if froms.isEmpty {
            let attr = "com.apple.metadata:kMDItemWhereFroms"
            let n = getxattr(url.path, attr, nil, 0, 0, 0)
            if n > 0 {
                var data = Data(count: n)
                _ = data.withUnsafeMutableBytes { getxattr(url.path, attr, $0.baseAddress, n, 0, 0) }
                froms = (try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String]) ?? []
            }
        }
        guard let host = froms.lazy.compactMap({ URL(string: $0)?.host }).first(where: { !$0.isEmpty }) else { return nil }
        var h = host.lowercased()
        for p in ["www.", "mail.", "drive.", "docs.", "dl.", "download.", "cdn.", "files.", "storage."] where h.hasPrefix(p) { h.removeFirst(p.count) }
        // file hosts aren't who the file is from
        let hosts = ["googleusercontent.com", "amazonaws.com", "cloudfront.net", "dropboxusercontent.com", "box.com",
                     "sharepoint.com", "slack-edge.com", "discordapp.net", "discordapp.com", "whatsapp.net", "icloud.com", "blob.core.windows.net",
                     // mail, drives and photo libraries carry other people's files
                     "google.com", "gmail.com", "live.com", "outlook.com", "office.com", "yahoo.com", "proton.me", "dropbox.com",
                     "wetransfer.com", "we.tl", "apple.com", "onedrive.com", "1drv.ms", "slack.com", "notion.so", "github.com", "githubusercontent.com"]
        if hosts.contains(where: { h == $0 || h.hasSuffix("." + $0) }) { return nil }
        return h
    }
}

// MARK: - Naming

enum DocNamer {
    static let instructions = """
    You name downloaded files so they are easy to find later in Finder. Reply with only the name: \
    2 to 6 lowercase English words separated by hyphens. Say who it is from or what it is about, \
    then what kind of thing it is, then one identifying detail when the content has one (an invoice \
    or order number, a month and year, a place). Prefer the document's own title or heading. \
    Use only facts that appear in the content. Never guess, never invent a company, date or number. \
    Examples: stripe-invoice-1043-nov-2026, lease-renewal-agreement-2027, delta-boarding-pass-jfk-lax, \
    acme-q3-board-deck, chase-statement-oct-2026, ikea-malm-assembly-manual, golden-gate-bridge-sunset. \
    Never include the words file, download, copy, final or a file extension, and never include email \
    addresses, phone numbers or account numbers. If the content does not make clear what this is, reply: keep
    """

    /// A name for the file, or nil to keep the one it has.
    static func name(_ c: DocContent, original: String, log: Bool = false) async -> String? {
        let evidence = [c.text, c.title ?? "", original, c.site ?? ""].joined(separator: " ")
        if let reply = await askModel(c, original: original, log: log), let slug = NameRules.clean(reply) {
            // a document with real text: every word must come from it
            if !c.mostlyPicture && c.wordCount >= 12 {
                let g = NameRules.grounded(slug, in: evidence)
                if log { print("  grounded: \(g ?? "nil")") }
                if let g { return g }
            } else if slug.split(separator: "-").count >= 2 {
                return slug
            }
        }
        // no model, or nothing it said held up: the document's own title, if it has a good one
        if let t = c.title, let s = NameRules.clean(t), s.split(separator: "-").count >= 2 { return s }
        return nil
    }

    private static func askModel(_ c: DocContent, original: String, log: Bool) async -> String? {
        guard #available(macOS 26.0, *), case .available = Namer.model.availability else { return nil }
        var prompt = "Name this file.\nCurrent name: \(original)\nKind: \(c.kind)"
        if let s = c.site { prompt += "\nDownloaded from: \(s)" }
        if let t = c.title { prompt += "\nTitle: \(t)" }
        if !c.text.isEmpty { prompt += "\nText in it: \(c.text.prefix(1800))" }
        let usePicture = c.image != nil && (c.mostlyPicture || c.wordCount < 40)
        let promptText = prompt, image = c.image
        if log { print("  prompt: \(prompt.replacingOccurrences(of: "\n", with: " / ").prefix(500))") }
        let options = GenerationOptions(temperature: 0.1, maximumResponseTokens: 28)
        return await Namer.withTimeout(seconds: 25) {
            for withImage in usePicture ? [true, false] : [false] {
                do {
                    let session = LanguageModelSession(model: Namer.model, instructions: instructions)
                    let reply: String
                    if withImage, let image, #available(macOS 27.0, *) {
                        reply = try await session.respond(options: options) { promptText; Attachment(image) }.content
                    } else {
                        reply = try await session.respond(to: promptText, options: options).content
                    }
                    if log { print("  reply (\(withImage ? "picture" : "text")): \(reply)") }
                    return reply
                } catch {
                    if log { print("  model error: \(error)") }
                }
            }
            return nil
        }
    }
}

// MARK: - Watching Downloads

/// Gives new downloads real names once they finish: "IMG_2775.PNG" or "document (3).pdf" becomes what
/// the file actually is. Only names that say nothing are replaced, the file is never moved or changed,
/// and every rename can be undone from the card, the toast or the menu.
@MainActor
final class DownloadNamer {
    let root: URL
    let mover: Mover
    var onNamed: ((Run) -> Void)?
    var onUndo: ((Run) -> Void)?
    var showCard: () -> Bool = { true }
    /// Files being read or named right now; the sorter leaves them alone until they have their name.
    private(set) var busy: Set<String> = []

    private var watcher: FolderWatcher?
    private var timer: Timer?
    private var known: Set<String> = []
    private var seen: Set<UInt64> = []
    private var handled: Set<String> = []
    private var pending: [String: (firstSeen: Date, lastSize: Int64, stableSince: Date)] = [:]

    init(root: URL, mover: Mover) {
        self.root = root
        self.mover = mover
    }

    func start() {
        known = FolderWatcher.names(in: root)
        seen = FolderWatcher.ids(in: root)
        watcher = FolderWatcher(url: root) { [weak self] in self?.lookForNew() }
        watcher?.start()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        Task.detached { await Namer.prewarm() }
    }

    func stop() {
        watcher?.stop(); watcher = nil
        timer?.invalidate(); timer = nil
        pending.removeAll()
    }

    private func lookForNew() {
        let now = FolderWatcher.names(in: root)
        for n in now.subtracting(known) where !handled.contains(n) && Category.fromFolderName(n) == nil {
            pending[n] = (Date(), -1, Date())
        }
        known = now
    }

    private func tick() {
        let now = Date()
        for (name, p) in pending {
            let url = root.appendingPathComponent(name)
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .isHiddenKey]
            guard let rv = try? url.resourceValues(forKeys: keys) else { pending[name] = nil; continue }
            let ext = Rules.splitExt(name).ext.lowercased()
            if rv.isDirectory == true || rv.isSymbolicLink == true || rv.isHidden == true || Rules.partialExts.contains(ext) {
                pending[name] = nil; continue
            }
            let size = Int64(rv.fileSize ?? 0)
            if size != p.lastSize { pending[name] = (p.firstSeen, size, now); continue }
            let siblings = ["\(name).part", "\(name).crdownload", "\(name).download"]
            if siblings.contains(where: { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }) { continue }
            if now.timeIntervalSince(p.stableSince) < 1.5 { continue }
            if size == 0 && now.timeIntervalSince(p.firstSeen) < 90 { continue }
            pending[name] = nil
            handled.insert(name)
            // a file that comes back (Undo, dragged out of a folder, renamed in Finder) isn't new
            guard let fid = FolderWatcher.fileID(url), seen.insert(fid).inserted else { continue }
            // screenshots saved here are the screenshot namer's; good names stay as they are
            guard size > 0, DocReader.canRead(name), NameRules.needsName(name),
                  !Rules.isScreenshotName(name, ext: ext) else { continue }
            busy.insert(name)
            Task {
                await self.handle(url)
                self.busy.remove(name)
            }
        }
    }

    private func handle(_ url: URL) async {
        let original = url.lastPathComponent
        guard let content = await DocReader.read(url) else { return }
        let card: PolaroidCard? = showCard() ? Polaroid.shared.present(image: url, original: original, preview: content.preview, isDocument: true) : nil
        let flow = RenameFlow(card: card, file: url, root: root, mover: mover, kind: .downloadName, toastSymbol: "doc.text.magnifyingglass")
        flow.onNamed = { [weak self] run in self?.onNamed?(run) }
        flow.onUndo = { [weak self] run in self?.onUndo?(run) }
        flow.onRenamedTo = { [weak self] name in self?.handled.insert(name) }
        let slug = await DocNamer.name(content, original: original)
        flow.auto(slug.map { NameRules.fileName(slug: $0, original: original) })
    }
}
