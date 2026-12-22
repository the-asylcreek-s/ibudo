#if SPARKLE
  import Sparkle
#endif

/// Finds and installs new releases. Only the Release build of Ibudo has one: the Debug app and the
/// tests are not built with Sparkle.
@MainActor
final class AppUpdater {
  #if SPARKLE
    static let shared: AppUpdater? = AppUpdater()

    private let controller = SPUStandardUpdaterController(
      startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    var checksAutomatically: Bool {
      get { controller.updater.automaticallyChecksForUpdates }
      set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    func checkForUpdates() { controller.updater.checkForUpdates() }
  #else
    static let shared: AppUpdater? = nil

    var checksAutomatically = false

    func checkForUpdates() {}
  #endif
}
