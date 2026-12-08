import CoreGraphics
import Foundation
import FoundationModels
import ImageIO
import TidyCore
import Vision

/// Names a screenshot from what's in it. Everything runs on this Mac: Vision reads the text,
/// Apple's on-device model looks at the picture (macOS 27) and proposes a few words.
/// No network, no API key. If the model isn't available, the name comes from the text alone.
actor Namer {
    static let instructions = """
    You name screenshots so they are easy to find later in Finder. Reply with only the name: \
    2 to 4 lowercase English words separated by hyphens. Name what the screenshot is about, using the \
    most specific words on screen: a title or heading, a place, a product, an order or invoice number. \
    Add the app or site only when it helps tell screenshots apart. Avoid generic words such as app, \
    window, screen, file, explorer, interface, dashboard, details, mac. \
    Examples: boarding-pass-jfk, figma-pricing-page, positano-trip-photos, stripe-invoice-1043, \
    xcode-build-failed, weekly-sync-calendar. Never include dates, times, stray numbers, single letters, \
    pieces of words, file extensions, the word screenshot, or personal details such as email addresses, \
    phone numbers, names of people or account numbers. Only use words that describe what is really shown.
    """

    /// Naming a screenshot is transforming content the person already has, so the permissive
    /// guardrails apply; the default ones refuse harmless UI mockups now and then.
    @available(macOS 26.0, *)
    static var model: SystemLanguageModel { modelBox as! SystemLanguageModel }
    /// The model exists on macOS 26 and later. Earlier versions name shots from the words on screen,
    /// as Macs without Apple Intelligence do.
    private static let modelBox: Any? = {
        if #available(macOS 26.0, *) { return SystemLanguageModel(guardrails: .permissiveContentTransformations) }
        return nil
    }()

    /// Loads Vision's text models and the language model ahead of the first screenshot.
    static func prewarm() async {
        if let ctx = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
           let img = ctx.makeImage() { DispatchQueue.global(qos: .utility).async { _ = readText(img) } }   // never holds up the model's prewarm
        guard #available(macOS 26.0, *), case .available = model.availability else { return }
        LanguageModelSession(model: model, instructions: instructions).prewarm()
    }

    static var modelStatus: String {
        guard #available(macOS 26.0, *) else { return "Names come from the text on screen" }
        switch SystemLanguageModel.default.availability {
        case .available: return "On-device model ready"
        case .unavailable(let r):
            switch r {
            case .appleIntelligenceNotEnabled: return "Turn on Apple Intelligence for better names"
            case .deviceNotEligible: return "Names come from the text on screen"
            case .modelNotReady: return "On-device model is still downloading"
            @unknown default: return "Names come from the text on screen"
            }
        }
    }

    func slug(for url: URL, appName: String?, log: Bool = false) async -> String? {
        let t0 = Date()
        guard let image = Self.loadImage(url, maxPixel: 1600) else { return nil }
        // Vision can stall for minutes while macOS rebuilds its text model (after a system update):
        // the card never waits on it longer than this; the picture alone names the shot then.
        let text = await Self.withTimeout(seconds: 6) { await Self.readTextOffPool(image) } ?? ReadText()
        let t1 = Date()
        // the model gets a smaller copy: the words already come from Vision, it only needs the gist
        let small = Self.loadImage(url, maxPixel: 768) ?? image
        let model = await askModel(image: small, text: text, app: appName)
        if log {
            print(String(format: "read text %.1fs, model %.1fs -> %@ | fallback: %@", t1.timeIntervalSince(t0), Date().timeIntervalSince(t1),
                         model ?? "nil", Self.fallback(text: text, app: appName) ?? "nil"))
        }
        return model ?? Self.fallback(text: text, app: appName)
    }

    private func askModel(image: CGImage, text: ReadText, app: String?) async -> String? {
        guard #available(macOS 26.0, *), case .available = Self.model.availability else { return nil }
        var prompt = "Name this screenshot."
        if let app { prompt += "\nApp in front when it was taken: \(app)." }
        if !text.largest.isEmpty { prompt += "\nLargest text on screen: \(text.largest.joined(separator: " | "))" }
        if !text.body.isEmpty { prompt += "\nOther text on screen: \(text.body)" }
        let options = GenerationOptions(temperature: 0.2, maximumResponseTokens: 24)
        let promptText = prompt
        if Dev.args.contains("--name-test") { print("  prompt: \(prompt.replacingOccurrences(of: "\n", with: " / ").prefix(400))") }
        let testing = Dev.args.contains("--name-test")
        // a name in seconds or not at all: past 12 s the words on screen name it instead
        return await Self.withTimeout(seconds: 12) {
            // Words first when the screen has 12 words or more: they take about a second and name a
            // page, a doc or a chat as well as the picture does. The picture (8 to 12 s) goes first for
            // photos and graphics with few words. Whichever goes first, the other is the fallback.
            var modes: [Bool] = Self.wordCount(text) >= 12 ? [false, true] : [true, false]
            switch Dev.env("TIDY_NAMER_MODE") {
            case "text": modes = [false]
            case "image": modes = [true]
            default: break
            }
            for withImage in modes {
                do {
                    let session = LanguageModelSession(model: Self.model, instructions: Self.instructions)
                    let reply: String
                    if withImage, #available(macOS 27.0, *) {
                        reply = try await session.respond(options: options) {
                            promptText
                            Attachment(image)
                        }.content
                    } else {
                        reply = try await session.respond(to: promptText, options: options).content
                    }
                    if testing { print("  reply (\(withImage ? "image" : "text")): \(reply)") }
                    if let s = Self.tidy(reply, text: text, app: app) { return s }
                } catch {
                    if testing { print("  model error (\(withImage ? "image" : "text")): \(error)") }
                }
                if !withImage && text.largest.isEmpty { continue }
            }
            return nil
        }
    }

    /// Returns nil after the deadline without waiting for the slow work to finish.
    static func withTimeout<T>(seconds: Double, _ work: @escaping @Sendable () async -> T?) async -> T? {
        let gate = Gate()
        return await withCheckedContinuation { (cont: CheckedContinuation<T?, Never>) in
            let job = Task { let r = await work(); if gate.open() { cont.resume(returning: r) } }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if gate.open() { job.cancel(); cont.resume(returning: nil) }
            }
        }
    }

    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func open() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }

    struct ReadText {
        var largest: [String] = []
        var body = ""
    }

    static func loadImage(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// Vision blocks its thread; run it on GCD so a stall never ties up Swift's few cooperative threads.
    static func readTextOffPool(_ image: CGImage) async -> ReadText {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: readText(image)) }
        }
    }

    static func readText(_ image: CGImage) -> ReadText {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: image).perform([req])
        let lines: [(text: String, height: CGFloat, top: CGFloat, left: CGFloat)] = (req.results ?? []).compactMap { o in
            guard let c = o.topCandidates(1).first, c.confidence > 0.3 else { return nil }
            let t = c.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.count >= 2 else { return nil }
            return (redact(t), o.boundingBox.height, 1 - o.boundingBox.maxY, o.boundingBox.minX)
        }
        var out = ReadText()
        out.largest = lines.sorted { $0.height > $1.height }.prefix(5).map(\.text)
        let reading = lines.sorted { abs($0.top - $1.top) > 0.01 ? $0.top < $1.top : $0.left < $1.left }.map(\.text)
        out.body = String(reading.joined(separator: " | ").prefix(700))
        return out
    }

    /// Keeps emails and long digit runs out of names (and out of the prompt).
    static func redact(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "[A-Z0-9._%+-]+@[A-Z0-9.-]+\\.[A-Z]{2,}", with: "", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: "\\d[\\d \\-]{8,}\\d", with: "", options: .regularExpression)
        return t
    }

    /// Words of three letters or more on screen.
    static func wordCount(_ text: ReadText) -> Int {
        text.body.split(whereSeparator: { !$0.isLetter }).filter { $0.count >= 3 }.count
    }

    /// Real words only: the biggest line that has some. The app's name only when the screen has no
    /// words at all ("everything-else-tidies", never "everything-else-tidies-claude"). Never a bare time or number.
    static func fallback(text: ReadText, app: String?) -> String? {
        func words(_ s: String) -> [String] {
            s.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
                .filter { w in w.count >= 3 && w.contains(where: \.isLetter) }
        }
        let head = text.largest.lazy.map(words).first(where: { !$0.isEmpty }) ?? []
        let all = head.isEmpty ? (app.map(words) ?? []) : Array(head.prefix(4))
        return all.isEmpty ? nil : NameRules.clean(all.joined(separator: " "), maxWords: 5).flatMap { ScreenshotNames.slug($0) }
    }

    /// The model's answer, cleaned: no stray numbers or word fragments, and on a screen full of text,
    /// no word that isn't on it (unless it's the kind of screen it plainly is: calendar, chat, settings).
    static func tidy(_ reply: String, text: ReadText, app: String?) -> String? {
        guard let cleaned = NameRules.clean(reply, maxWords: 6, maxLength: 48), var slug = ScreenshotNames.slug(cleaned) else { return nil }
        slug = withoutApp(slug, text: text, app: app)
        let evidence = ([text.body] + text.largest + [app ?? ""]).joined(separator: " ")
        let words = evidence.split(whereSeparator: { !$0.isLetter }).filter { $0.count >= 3 }.count
        if words >= 15, let g = NameRules.grounded(slug, in: evidence, minWords: 2) { return g }
        return slug
    }

    /// The app in front is only where the shot was taken: its name stays in the slug only when it is
    /// also on screen ("figma-pricing-page" from a Figma file), and only if two other words are left.
    static func withoutApp(_ slug: String, text: ReadText, app: String?) -> String {
        guard let app else { return slug }
        let appWords = Set(app.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 3 })
        guard !appWords.isEmpty else { return slug }
        let onScreen = Set(([text.body] + text.largest).joined(separator: " ").lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        let words = slug.split(separator: "-").map(String.init)
        let kept = words.filter { !appWords.contains($0) || onScreen.contains($0) }
        return kept.count >= 2 && kept.count < words.count ? kept.joined(separator: "-") : slug
    }
}
