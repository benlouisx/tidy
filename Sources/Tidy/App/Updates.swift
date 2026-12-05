import AppKit
import Observation
import Sparkle

/// Updates for the direct download, with Sparkle 2.
///
/// Tidy asks for updates only when you choose Check for Updates… or switch on automatic checks in
/// Settings (off to start with). A check fetches https://tidy.here/appcast.xml, a list of versions;
/// the request carries only Sparkle's usual user agent (Tidy's name and version, Sparkle's version).
/// System profiling is off, so no Mac model, usage or identifier is sent. If you install an update, its
/// zip comes from GitHub Releases and must carry the EdDSA signature of Tidy's update key, or Sparkle
/// refuses it. Offline, checks just fail quietly and everything else works as before.
@MainActor @Observable
final class Updates {
    static let shared = Updates()

    @ObservationIgnored private var controller: SPUStandardUpdaterController?

    /// A build with an update feed (scripts/build-app.sh adds it once the key's public half is in
    /// scripts/sparkle-public-key.txt), running for real (never in a TIDY_* test copy).
    private(set) var available = false

    func start(isTest: Bool) {
        guard controller == nil, !isTest, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        available = true
    }

    /// Tidy › Check for Updates…
    func checkNow() { controller?.checkForUpdates(nil) }

    /// Settings › Check for updates automatically (Sparkle remembers it; once a day when on).
    var automatic: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }
}
