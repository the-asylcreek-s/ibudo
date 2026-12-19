import IbudoStorage

extension IbudoAppLaunch {
  /// Reloads the configuration when its files change on disk. The owner keeps the watcher alive
  /// through its `didReload` chain, which also re-resolves the watched roots after every pass.
  func startConfigurationWatch(_ owner: AppConfigurationOwner) {
    guard !isRunningUnderXCTest else { return }
    let watcher = ConfigurationFileWatcher(
      sources: ConfigurationWatchSources(configuration: owner.current)
    ) { [weak owner] kinds in
      guard let owner else { return }
      Task {
        await owner.filesChangedOnDisk(
          themes: kinds.contains(.themes), ghostty: kinds.contains(.ghostty))
      }
    }
    owner.beforeRead = { [weak watcher] in watcher?.recordProcessed() }
    let previous = owner.didReload
    owner.didReload = { configuration in
      previous?(configuration)
      watcher.update(sources: ConfigurationWatchSources(configuration: configuration))
    }
    watcher.start()
  }
}
