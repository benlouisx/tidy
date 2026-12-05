import Foundation

/// What went wrong with a file: in plain words for the person (what happened and what they can do),
/// and down to the system's own error number for the log.
public enum FileProblem {
    public enum Action: Sendable { case trash, move(into: String), rename }

    /// Where Tidy writes the technical version of every problem (problems.log in its support folder).
    nonisolated(unsafe) public static var log: ((String) -> Void)?

    /// macOS said no: no permission, or the operation isn't permitted here.
    public static func isPermission(_ error: Error) -> Bool {
        var e: NSError? = error as NSError
        while let x = e {
            if x.domain == NSCocoaErrorDomain && (x.code == NSFileWriteNoPermissionError || x.code == NSFileReadNoPermissionError) { return true }
            if x.domain == NSPOSIXErrorDomain && (x.code == Int(EPERM) || x.code == Int(EACCES)) { return true }
            e = x.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    static func isMissing(_ error: Error) -> Bool {
        var e: NSError? = error as NSError
        while let x = e {
            if x.domain == NSCocoaErrorDomain && (x.code == NSFileNoSuchFileError || x.code == NSFileReadNoSuchFileError) { return true }
            if x.domain == NSPOSIXErrorDomain && x.code == Int(ENOENT) { return true }
            e = x.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// The line shown under "left alone": what happened to this file, and what to do about it.
    public static func plain(_ error: Error, name: String, action: Action) -> String {
        log?("\(name) | \(action) | \(describe(error))")
        if isMissing(error) { return "\(name) wasn\u{2019}t there any more: it was moved or deleted after Tidy looked." }
        if isPermission(error) {
            switch action {
            case .trash:
                return "\(name): macOS didn\u{2019}t let Tidy move it to the Trash. Drag it to the Trash in Finder."
            case .move(let folder):
                return "\(name): macOS didn\u{2019}t let Tidy move it into \(folder). If it\u{2019}s open in another app or still syncing with iCloud, try again in a minute, or drag it there in Finder."
            case .rename:
                return "\(name): macOS didn\u{2019}t let Tidy rename it. Rename it in Finder."
            }
        }
        return "\(name): \((error as NSError).localizedDescription)"
    }

    /// "NSCocoaErrorDomain 513 / POSIX 1 EPERM (Operation not permitted) / file: ..."
    public static func describe(_ error: Error) -> String {
        let e = error as NSError
        var parts = ["\(e.domain) \(e.code)"]
        var u = e.userInfo[NSUnderlyingErrorKey] as? NSError
        while let x = u {
            if x.domain == NSPOSIXErrorDomain, let name = posixName(Int32(x.code)) {
                parts.append("POSIX \(x.code) \(name) (\(String(cString: strerror(Int32(x.code)))))")
            } else {
                parts.append("\(x.domain) \(x.code)")
            }
            u = x.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        if let p = e.userInfo[NSFilePathErrorKey] as? String { parts.append("file: \(p)") }
        parts.append(e.localizedDescription)
        return parts.joined(separator: " / ")
    }

    static func posixName(_ code: Int32) -> String? {
        switch code {
        case EPERM: return "EPERM"
        case EACCES: return "EACCES"
        case ENOENT: return "ENOENT"
        case EEXIST: return "EEXIST"
        case EXDEV: return "EXDEV"
        case EBUSY: return "EBUSY"
        case EROFS: return "EROFS"
        case ENOTEMPTY: return "ENOTEMPTY"
        default: return "errno \(code)"
        }
    }
}
