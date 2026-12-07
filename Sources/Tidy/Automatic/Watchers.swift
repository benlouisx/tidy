import AppKit
import os
import CoreServices
import TidyCore

/// FSEvents on one folder. Calls back on the main queue; callers diff the folder listing themselves.
final class FolderWatcher {
    let url: URL
    private let onChange: () -> Void
    private var stream: FSEventStreamRef?

    init(url: URL, onChange: @escaping () -> Void) {
        self.url = url
        self.onChange = onChange
    }

    func start() {
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().onChange()
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, cb, &ctx, [url.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25, flags) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }

    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    deinit { stop() }

    /// A file's identity on disk. It stays the same when the file is renamed, moved out and back,
    /// or restored by Undo, so a file that returns is never mistaken for a new one.
    static func fileID(_ url: URL) -> UInt64? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        return UInt64(st.st_ino)
    }

    /// Identities of the finished files in a folder right now.
    static func ids(in url: URL) -> Set<UInt64> {
        Set(names(in: url).filter { !Rules.partialExts.contains(Rules.splitExt($0).ext.lowercased()) }
            .compactMap { fileID(url.appendingPathComponent($0)) })
    }

    static func names(in url: URL) -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { !$0.hasPrefix(".") })
    }
}

/// Sorts new downloads into their folders once they've finished. Never touches what was already there,
/// never trashes anything, and every move can be undone from the toast or the menu.
@MainActor
final class DownloadSorter {
    let root: URL
    var delay: TimeInterval
    let mover: Mover
    var onSorted: ((Run, Category) -> Void)?
    /// A file the download namer is still reading: sort it once it has its name.
    var isBusy: ((String) -> Bool)?

    private var watcher: FolderWatcher?
    private var timer: Timer?
    private var known: Set<String> = []
    private var seen: Set<UInt64> = []
    private var ignored: Set<String> = []
    private var pending: [String: Pending] = [:]

    struct Pending {
        var firstSeen: Date
        var lastSize: Int64 = -1
        var stableSince: Date
    }

    init(root: URL, delay: TimeInterval, mover: Mover) {
        self.root = root
        self.delay = delay
        self.mover = mover
    }

    func start() {
        known = FolderWatcher.names(in: root)
        seen = FolderWatcher.ids(in: root)
        watcher = FolderWatcher(url: root) { [weak self] in self?.lookForNew() }
        watcher?.start()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stop() {
        watcher?.stop(); watcher = nil
        timer?.invalidate(); timer = nil
        pending.removeAll()
    }

    /// Something the person put back by hand stays put.
    func ignore(_ name: String) { ignored.insert(name); pending[name] = nil }

    private func lookForNew() {
        let now = FolderWatcher.names(in: root)
        for n in now.subtracting(known) where !ignored.contains(n) && Category.fromFolderName(n) == nil {
            pending[n] = Pending(firstSeen: Date(), stableSince: Date())
        }
        known = now
    }

    private func tick() {
        let now = Date()
        for (name, p) in pending {
            let url = root.appendingPathComponent(name)
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .fileSizeKey]
            guard let rv = try? url.resourceValues(forKeys: keys) else { pending[name] = nil; continue }
            let isDir = rv.isDirectory ?? false, isPackage = rv.isPackage ?? false
            let ext = Rules.splitExt(name, isDirectory: isDir).ext
            if rv.isSymbolicLink == true || (isDir && !isPackage) || Rules.partialExts.contains(ext) { pending[name] = nil; continue }

            let size = isDir ? Scanner.folderSize(url).bytes : Int64(rv.fileSize ?? 0)
            if size != p.lastSize {
                pending[name]?.lastSize = size
                pending[name]?.stableSince = now
                continue
            }
            // Firefox and Safari keep a partial next to the final name while downloading.
            let siblings = ["\(name).part", "\(name).crdownload", "\(name).download"]
            if siblings.contains(where: { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }) { continue }
            if now.timeIntervalSince(p.stableSince) < 3 || now.timeIntervalSince(p.firstSeen) < delay { continue }
            if isBusy?(name) == true { continue }
            if size == 0 && now.timeIntervalSince(p.firstSeen) < 90 { continue }

            pending[name] = nil
            // a file that comes back (Undo, dragged out of a folder, renamed in Finder) isn't new
            guard let fid = FolderWatcher.fileID(url), seen.insert(fid).inserted else { continue }
            let md = Metadata.read(url)
            guard let cat = Rules.category(name: name, ext: ext, isDirectory: isDir, isPackage: isPackage, isScreenCapture: md.isScreenCapture) else { continue }
            do {
                let ops = try mover.move(url, into: cat.folderName, bytes: size)
                onSorted?(Run(kind: .autoSort, title: "\(name) \u{2192} \(cat.folderName)", root: root.path, ops: ops), cat)
            } catch {
                Logger(subsystem: "here.tidy.mac", category: "sort").error("couldn't sort \(name, privacy: .private): \(error.localizedDescription, privacy: .private)")
            }
        }
    }
}

/// Names new screenshots by what's in them, on this Mac, and shows the new name on the rename card.
@MainActor
final class ScreenshotNamer {
    let root: URL
    let mover: Mover
    var frontApp: (() -> String?)?
    var onNamed: ((Run) -> Void)?
    var onUndo: ((Run) -> Void)?
    var showCard: () -> Bool = { true }

    private let namer = Namer()
    private var watcher: FolderWatcher?
    private var dragWatcher: ThumbnailDragWatcher?
    private var known: Set<String> = []
    private var seen: Set<UInt64> = []
    private var handled: Set<String> = []
    /// When a new screenshot file last showed up.
    private var lastNewShot = Date.distantPast

    init(root: URL, mover: Mover) {
        self.root = root
        self.mover = mover
    }

    func start() {
        known = FolderWatcher.names(in: root)
        seen = FolderWatcher.ids(in: root)
        watcher = FolderWatcher(url: root) { [weak self] in self?.lookForNew() }
        watcher?.start()
        dragWatcher = ThumbnailDragWatcher(folder: root)
        dragWatcher?.start()
        // the card goes up the moment a shot is taken, before macOS saves it
        CaptureSignal.shared.onCapture = { [weak self] in
            guard let self, self.showCard() else { return }
            let aspect = Self.lastSelectionAspect()
            guard !SystemThumbnail.isOn else {
                Polaroid.shared.presentWaiting(folder: self.root, aspect: aspect)
                return
            }
            // macOS's thumbnail is off, so the file lands at once and the card comes up with the
            // picture in it. Only a save that's slow (a huge display, a busy Mac) shows the tile first.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(700))
                guard let self, Date().timeIntervalSince(self.lastNewShot) > 1.5 else { return }
                Polaroid.shared.presentWaiting(folder: self.root, aspect: aspect)
            }
        }
        CaptureSignal.shared.start()
        Task.detached { await Namer.prewarm() }
        ScreenshotHelper.checkAtLaunch()
    }

    func stop() {
        watcher?.stop(); watcher = nil; dragWatcher?.stop(); dragWatcher = nil
        CaptureSignal.shared.onCapture = nil
        CaptureSignal.shared.stop()
    }

    /// The shape of the area just captured, from macOS's own screenshot settings, so the waiting card
    /// already has the shot's shape. A window capture doesn't update it; the card reshapes on landing.
    static func lastSelectionAspect() -> CGFloat? {
        CFPreferencesAppSynchronize("com.apple.screencapture" as CFString)
        guard let sel = CFPreferencesCopyAppValue("last-selection" as CFString, "com.apple.screencapture" as CFString) as? [String: Any],
              let w = (sel["Width"] as? NSNumber)?.doubleValue, let h = (sel["Height"] as? NSNumber)?.doubleValue, w > 0, h > 0 else { return nil }
        return CGFloat(w / h)
    }

    private func lookForNew() {
        let now = FolderWatcher.names(in: root)
        for n in now.subtracting(known) where !handled.contains(n) {
            let ext = Rules.splitExt(n).ext
            guard Rules.isScreenshotName(n, ext: ext) else { continue }
            let url = root.appendingPathComponent(n)
            // a screenshot that comes back (Undo, dragged out of a folder) isn't new, and neither is
            // one taken hours ago
            guard let fid = FolderWatcher.fileID(url), seen.insert(fid).inserted else { continue }
            if let taken = ScreenshotNames.captureDate(from: n), Date().timeIntervalSince(taken) > 6 * 3600 { continue }
            handled.insert(n)
            lastNewShot = Date()
            let app = frontApp?()
            Task { await self.handle(url, app: app) }
        }
        known = now
    }

    /// The file is a PNG that ends in its IEND chunk: written all the way.
    nonisolated static func pngComplete(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "png", let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        guard let end = try? h.seekToEnd(), end > 64 else { return false }
        try? h.seek(toOffset: end - 8)
        let tail = (try? h.read(upToCount: 8)) ?? Data()
        // "IEND" and its CRC
        return tail == Data([0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82])
    }

    /// Shows a polaroid for an existing image without renaming anything (for demos and stills).
    func demo(_ url: URL) {
        let card = Polaroid.shared.present(image: url, original: url.lastPathComponent)
        Task {
            let slug = await namer.slug(for: url, appName: frontApp?())
            card.finish(name: slug.map { ScreenshotNames.fileName(original: url.lastPathComponent, slug: $0, created: Date()) })
        }
    }

    private func handle(_ url: URL, app: String?) async {
        // wait for the capture to finish writing: a PNG that already ends in its IEND chunk is whole,
        // so the usual case goes on at once (a quarter second sooner); other kinds wait for the size to settle
        var last: Int64 = -1
        for _ in 0..<80 {
            if Self.pngComplete(url) { break }
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            if size > 0 && size == last { break }
            last = size
            try? await Task.sleep(for: .milliseconds(125))
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let original = url.lastPathComponent
        let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
        // macOS writes the file once its floating thumbnail has gone: about 5 s after the shot, or
        // sooner when it's dragged or the next shot pushes it out. A file that lands long after it
        // was taken is an earlier screenshot (its thumbnail was kept open, or macOS's screenshot
        // helper is stuck): it's named quietly, so the card is always the one you just took.
        var taken = ScreenshotNames.captureDate(from: original) ?? created
        // a shot can't land before it was taken: if its name says so, the clock moved (a new time
        // zone), so the file's own time is the honest one
        if let t = taken, let c = created, t > c.addingTimeInterval(60) { taken = c }
        let age = taken.map { Date().timeIntervalSince($0) } ?? 0
        // dragged out of macOS's thumbnail just now: the shot you're working with, however long you held it
        let dragged = ThumbnailDragWatcher.isFromDrag(original)
        let earlier = age > 12 && !dragged
        // a minute late: thumbnails don't stay that long by themselves; see if the helper is stuck
        if age > 60 && !dragged { ScreenshotHelper.screenshotLandedLate() }
        // the card that went up at the capture takes this file; otherwise a new card. The picture is
        // decoded small, off the main thread, so it fills the card without a hitch.
        let wantCard = showCard() && !earlier
        let preview = wantCard ? await Task.detached(priority: .userInitiated) { Polaroid.previewImage(url) }.value : nil
        let card: PolaroidCard? = wantCard
            ? (Polaroid.shared.adoptWaiting(url: url, original: original, preview: preview)
               ?? Polaroid.shared.present(image: url, original: original, preview: preview)) : nil
        card?.fromDrag = ThumbnailDragWatcher.kept.contains(original)
        let flow = RenameFlow(card: card, file: url, root: root, mover: mover, kind: .screenshotName, toastSymbol: "camera.viewfinder", quiet: earlier)
        flow.onNamed = { [weak self] run in self?.onNamed?(run) }
        flow.onUndo = { [weak self] run in self?.onUndo?(run) }
        flow.onRenamedTo = { [weak self] name in self?.handled.insert(name) }
        // TIDY_NAME_DELAY=<seconds> holds the "Naming…" state, for tests and demos
        if let d = Double(Dev.env("TIDY_NAME_DELAY") ?? "") { try? await Task.sleep(for: .seconds(d)) }
        let slug = await namer.slug(for: url, appName: app)
        flow.auto(slug.map { ScreenshotNames.fileName(original: original, slug: $0, created: created) })
    }
}
