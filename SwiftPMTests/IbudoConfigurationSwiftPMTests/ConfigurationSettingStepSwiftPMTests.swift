import Testing

@testable import IbudoStorage

struct ConfigurationSettingStepSwiftPMTests {
  @Test
  func arrowKeysMoveANumberToTheNextStepWithinItsLimits() {
    #expect(ConfigurationSetting.leaderTimeout.stepped(150, up: true) == 200)
    #expect(ConfigurationSetting.leaderTimeout.stepped(150, up: false) == 100)
    // A value between steps lands on one.
    #expect(ConfigurationSetting.leaderTimeout.stepped(130, up: true) == 150)
    #expect(ConfigurationSetting.leaderTimeout.stepped(130, up: false) == 100)
    #expect(ConfigurationSetting.leaderTimeout.stepped(50, up: false) == 1)
    #expect(ConfigurationSetting.leaderTimeout.stepped(1, up: true) == 50)
    #expect(ConfigurationSetting.githubCacheTTL.stepped(0, up: false) == 0)
    #expect(ConfigurationSetting.sidebarWidth.stepped(1200, up: true) == 1200)
    // A typed number can be any size.
    #expect(ConfigurationSetting.leaderTimeout.stepped(.max, up: true) == 5000)
    #expect(ConfigurationSetting.uiFont.stepped(13, up: true) == nil)
  }
}
