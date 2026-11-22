import Testing

@testable import IbudoTerminalRuntime

struct LocalServerLaunchEnvironmentTests {
  @Test(arguments: [nil, "", "invalid-before-ghostty"] as [String?])
  func initializedLocaleReplacesStaleLanguage(staleLanguage: String?) {
    var inherited = ["PATH": "/test/bin", "HOME": "/test/home"]
    inherited["LANG"] = staleLanguage
    let environment = LocalServerLaunchEnvironment.make(
      inherited: inherited, initializedLanguage: "en_US.UTF-8", overrides: [:])
    #expect(environment["LANG"] == "en_US.UTF-8")
    #expect(environment["PATH"] == "/test/bin")
    #expect(environment["HOME"] == "/test/home")
  }

  @Test func explicitLocaleOverridesRemainAuthoritative() {
    let environment = LocalServerLaunchEnvironment.make(
      inherited: ["LANG": "en_US.UTF-8", "LC_TIME": "de_DE.UTF-8"],
      initializedLanguage: "en_US.UTF-8",
      overrides: ["LANG": "C", "LC_ALL": "C", "LC_CTYPE": "C"])
    #expect(environment["LANG"] == "C")
    #expect(environment["LC_ALL"] == "C")
    #expect(environment["LC_CTYPE"] == "C")
    #expect(environment["LC_TIME"] == "de_DE.UTF-8")
  }

  @Test func inheritedLocaleCategoriesAreNotOverwritten() {
    let environment = LocalServerLaunchEnvironment.make(
      inherited: ["LC_ALL": "fr_FR.UTF-8", "LC_CTYPE": "de_DE.UTF-8"],
      initializedLanguage: "en_US.UTF-8", overrides: [:])
    #expect(environment["LC_ALL"] == "fr_FR.UTF-8")
    #expect(environment["LC_CTYPE"] == "de_DE.UTF-8")
  }

  @Test func unavailableInitializedLanguagePreservesInheritedValue() {
    let environment = LocalServerLaunchEnvironment.make(
      inherited: ["LANG": "C"], initializedLanguage: nil, overrides: [:])
    #expect(environment["LANG"] == "C")
  }
}
