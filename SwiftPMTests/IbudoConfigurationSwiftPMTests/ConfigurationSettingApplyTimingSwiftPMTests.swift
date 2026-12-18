import Testing

@testable import IbudoStorage

struct ConfigurationSettingApplyTimingSwiftPMTests {
  @Test
  func keymapBrowserAndExitSettingsApplyLive() {
    for setting in [
      ConfigurationSetting.leader, .leaderTimeout, .paletteNumberHintDelay, .searchEngine,
      .pullRequestDestination, .lastPaneExit,
    ] {
      #expect(setting.applyTiming == .live)
    }
  }

  @Test
  func startupAndStorageSettingsKeepTheirTiming() {
    #expect(ConfigurationSetting.restoreOnStartup.applyTiming == .nextLaunch)
    #expect(ConfigurationSetting.runtimeLogRetention.applyTiming == .nextLaunch)
    #expect(ConfigurationSetting.githubCacheTTL.applyTiming == .restart)
  }
}
