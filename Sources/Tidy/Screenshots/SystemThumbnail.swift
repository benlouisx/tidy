import Foundation

/// macOS's floating screenshot thumbnail (bottom right) keeps each shot in memory and saves the file
/// only once the thumbnail goes, about 5 s later; no copy exists anywhere before that unless it's
/// dragged (as screencaptureui's log shows). So with it on, Tidy's card can only show a waiting
/// tile until then. With it off, macOS saves at once and the card shows the picture straight away.
/// The card does the thumbnail's job: drag the picture anywhere, click it to see the file.
/// The same switch as ⇧⌘5 › Options › Show Floating Thumbnail. Tidy turns it off by itself while
/// screenshots are named with the card, and puts back exactly what was there before when they aren't.
@MainActor
enum SystemThumbnail {
    /// A test copy (TIDY_SUPPORT) never touches the real screenshot settings.
    static var domain: CFString {
        (AppModel.shared.env.isTest ? "here.tidy.mac.test.screencapture" : "com.apple.screencapture") as CFString
    }
    static let key = "show-thumbnail" as CFString

    /// macOS shows its thumbnail (its default when the setting was never changed).
    static var isOn: Bool {
        CFPreferencesAppSynchronize(domain)
        guard let v = CFPreferencesCopyAppValue(key, domain) else { return true }
        return (v as? NSNumber)?.boolValue ?? true
    }

    static func set(on: Bool) {
        CFPreferencesSetAppValue(key, on ? kCFBooleanTrue : kCFBooleanFalse, domain)
        CFPreferencesAppSynchronize(domain)
    }

    /// Off while `wanted`; not wanted any more (or Tidy quits), what you had before comes back.
    /// Returns false when you turned macOS's thumbnail back on yourself (⇧⌘5 › Options) while Tidy had
    /// it off: that's your answer, so Tidy stops managing it and the caller turns its switch off to match.
    @discardableResult
    static func manage(wanted: Bool, defaults d: UserDefaults) -> Bool {
        let applied = d.bool(forKey: "thumbnailOffByTidy")
        if applied && isOn {
            d.set(false, forKey: "thumbnailOffByTidy")
            return false
        }
        if wanted, !applied {
            CFPreferencesAppSynchronize(domain)
            let before = CFPreferencesCopyAppValue(key, domain)
            // "unset" means macOS's default (on)
            d.set(before == nil ? "unset" : ((before as? NSNumber)?.boolValue == false ? "off" : "on"), forKey: "thumbnailBefore")
            set(on: false)
            d.set(true, forKey: "thumbnailOffByTidy")
        } else if !wanted, applied {
            switch d.string(forKey: "thumbnailBefore") {
            case "off": set(on: false)
            case "on": set(on: true)
            default:
                CFPreferencesSetAppValue(key, nil, domain)
                CFPreferencesAppSynchronize(domain)
            }
            d.set(false, forKey: "thumbnailOffByTidy")
        }
        return true
    }
}
