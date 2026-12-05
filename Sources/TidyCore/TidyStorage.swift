import Foundation

/// Tidy Storage: what Tidy can clear without second-guessing, from its scans of the Desktop and
/// Downloads (and the Tidy folders inside them). Only things the scan already trusts: duplicates
/// (files only in iCloud are compared byte for byte before they go), installers for apps that are
/// already installed, zips that are already unzipped, downloads that never finished. Big files not
/// opened in months are listed for you to pick, never ticked for you.
///
/// It only sends files to the Trash. Nothing is sorted, nothing is deleted, and Undo puts it all back.
public enum TidyStorage {
    public enum Kind: String, CaseIterable, Sendable, Identifiable {
        case duplicates, installers, unzipped, unfinished, oldBig

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .duplicates: return "Duplicates"
            case .installers: return "Installers for apps you have"
            case .unzipped: return "Zips you already unzipped"
            case .unfinished: return "Downloads that never finished"
            case .oldBig: return "Big files you haven\u{2019}t opened"
            }
        }

        /// Ticked to start with. Big old files are only ever your pick.
        public var onByDefault: Bool { self != .oldBig }

        /// Which kind a scan flag is, or nil when Tidy wouldn't offer it (an app that's also in
        /// Applications is a judgment call, not clutter).
        public static func of(_ flag: Flag) -> Kind? {
            switch flag.kind {
            case .duplicate, .likelyDuplicate: return .duplicates
            case .installed: return flag.suggestTrash ? .installers : nil
            case .unzipped: return .unzipped
            case .partial: return .unfinished
            case .oldBig: return .oldBig
            }
        }
    }

    public struct Item: Identifiable, Sendable, Hashable {
        public let file: FileItem
        public let kind: Kind
        public var id: String { file.id }
        /// Space it takes on this Mac. A file that's only in iCloud takes none, so it never counts
        /// toward the space Tidy says it frees.
        public var localBytes: Int64 { file.isDataless ? 0 : file.bytes }
    }

    /// Everything Tidy could offer from these scans, kind by kind.
    public static func items(_ scans: [ScanResult]) -> [Item] {
        scans.flatMap(\.items).compactMap { it in it.flag.flatMap(Kind.of).map { Item(file: it, kind: $0) } }
    }

    /// The ones ticked to start with.
    public static func defaultChoice(_ items: [Item]) -> Set<String> {
        Set(items.filter { $0.kind.onByDefault }.map(\.id))
    }

    /// A plan for one scanned folder that sends exactly the chosen files to the Trash and moves
    /// nothing else.
    public static func plan(_ scan: ScanResult, trash chosen: Set<String>) -> CleanupPlan {
        var p = CleanupPlan(scan: scan)
        for it in scan.items {
            if chosen.contains(it.id) {
                p.decisions[it.id] = .trash
            } else {
                p.decisions[it.id] = .keep
                p.excluded.insert(it.id)
            }
        }
        return p
    }
}
