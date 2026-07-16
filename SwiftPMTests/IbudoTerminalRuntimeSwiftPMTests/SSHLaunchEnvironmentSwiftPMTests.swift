@testable import IbudoTerminalRuntime
import Testing

@Suite("SSHLaunchEnvironmentSwiftPMTests")
struct SSHLaunchEnvironmentSwiftPMTests {
  @Test
  func missingLocaleDefaultsCharacterEncodingToUTF8() {
    let environment = FoundationHostManagedSSHTerminalSession.launchEnvironment(
      processEnvironment: ["PATH": "/usr/bin"],
      overrides: [:]
    )

    #expect(environment["LC_CTYPE"] == "C.UTF-8")
  }

  @Test(arguments: ["LANG", "LC_CTYPE", "LC_ALL"])
  func explicitLocaleIsPreserved(_ localeName: String) {
    let environment = FoundationHostManagedSSHTerminalSession.launchEnvironment(
      processEnvironment: [localeName: "en_US.UTF-8"],
      overrides: [:]
    )

    #expect(environment[localeName] == "en_US.UTF-8")
    #expect(environment["LC_CTYPE"] == (localeName == "LC_CTYPE" ? "en_US.UTF-8" : nil))
  }
}
