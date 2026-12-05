import Foundation

/// Test and demo hooks: launch flags such as --name-test or --preview-panels, and TIDY_* environment
/// variables that point Tidy at other folders, a stand-in Trash, demo data or slower timings.
/// They work only in builds made with scripts/build-app.sh, which compiles with -DTIDY_DEV. The
/// released app ignores them, so no other program can borrow Tidy's file access through them.
enum Dev {
    #if TIDY_DEV
    static let enabled = true
    #else
    static let enabled = false
    #endif

    /// A TIDY_* environment variable; always nil in the released app.
    static func env(_ key: String) -> String? {
        enabled ? ProcessInfo.processInfo.environment[key] : nil
    }

    /// The launch arguments. In the released app only --quiet (relaunched after an update: no window)
    /// gets through.
    static var args: [String] {
        let a = ProcessInfo.processInfo.arguments
        return enabled ? a : a.filter { $0 == "--quiet" }
    }

    /// The whole environment, for Env.load; empty in the released app.
    static var environment: [String: String] {
        enabled ? ProcessInfo.processInfo.environment : [:]
    }
}
