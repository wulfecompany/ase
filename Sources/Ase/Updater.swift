import AppKit
import Combine
import Sparkle

/// Wraps Sparkle. The feed URL and public signing key live in Info.plist
/// (SUFeedURL / SUPublicEDKey); updates are published with scripts/release.sh.
@MainActor
final class Updater: NSObject, ObservableObject {
    private var controller: SPUStandardUpdaterController!
    @Published var canCheckForUpdates = false

    private var updater: SPUUpdater { controller.updater }

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheckForUpdates)
    }

    var automaticallyChecks: Bool {
        get { updater.automaticallyChecksForUpdates }
        set {
            objectWillChange.send()
            updater.automaticallyChecksForUpdates = newValue
        }
    }

    var automaticallyDownloads: Bool {
        get { updater.automaticallyDownloadsUpdates }
        set {
            objectWillChange.send()
            updater.automaticallyDownloadsUpdates = newValue
        }
    }

    var lastCheck: Date? { updater.lastUpdateCheckDate }

    var currentVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(version) (\(build))"
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}
