import Foundation
import Testing
@testable import TidyCore

/// "Left alone" lines say what happened in plain words; the log gets the system's own error.
@Suite struct FileProblemTests {
    func permission() -> NSError {
        NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError,
                userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))])
    }

    @Test func permissionInPlainWords() {
        let trash = FileProblem.plain(permission(), name: "resume 2.pdf", action: .trash)
        #expect(trash == "resume 2.pdf: macOS didn\u{2019}t let Tidy move it to the Trash. Drag it to the Trash in Finder.")
        let move = FileProblem.plain(permission(), name: "cartoon-face.png", action: .move(into: "Screenshots"))
        #expect(move.hasPrefix("cartoon-face.png: macOS didn\u{2019}t let Tidy move it into Screenshots."))
        #expect(move.contains("drag it there in Finder"))
    }

    @Test func goneInPlainWords() {
        let gone = NSError(domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError)
        #expect(FileProblem.plain(gone, name: "a.png", action: .trash) == "a.png wasn\u{2019}t there any more: it was moved or deleted after Tidy looked.")
    }

    @Test func logGetsTheErrno() {
        var logged: [String] = []
        FileProblem.log = { logged.append($0) }
        defer { FileProblem.log = nil }
        _ = FileProblem.plain(permission(), name: "x.png", action: .trash)
        #expect(logged.count == 1)
        #expect(logged[0].contains("NSCocoaErrorDomain 513") && logged[0].contains("POSIX 1 EPERM"))
        #expect(FileProblem.isPermission(permission()) && !FileProblem.isPermission(NSError(domain: NSCocoaErrorDomain, code: 4)))
    }
}
