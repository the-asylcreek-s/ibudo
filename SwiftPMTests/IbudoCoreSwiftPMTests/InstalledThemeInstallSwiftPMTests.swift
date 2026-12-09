import Foundation
import IbudoCore
import Testing

@Suite("InstalledThemeSource install")
struct InstalledThemeInstallSwiftPMTests {
  typealias Fixtures = OpenVSXFixtures
  private static let lightHardURL = Fixtures.fileURL(
    "acme", "tint", "1.0.0", "themes/gruvbox-light-hard.json")
  private static let lightHard = Fixtures.variant(
    path: "./themes/gruvbox-light-hard.json", label: "Gruvbox Light Hard", appearance: .light)

  /// A fresh directory that does not exist yet, removed when the test ends.
  private func withDirectory(_ body: (URL) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-install-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try await body(directory)
  }

  private func fakeWithLightHard() async throws -> FakeOpenVSX {
    let fake = FakeOpenVSX()
    await fake.serve(Self.lightHardURL, data: try Fixtures.gruvboxLightHardTheme())
    return fake
  }

  @Test
  func installWritesDefinitionPlusSourceAndReadsBack() async throws {
    let fake = try await fakeWithLightHard()
    try await withDirectory { directory in
      let source = InstalledThemeSource(directory: directory)

      let id = try await fake.client.install(Self.lightHard, into: source)

      #expect(id == "acme.tint.gruvbox-light-hard")
      let data = try Data(contentsOf: directory.appendingPathComponent("\(id).json"))
      let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
      let stored = try #require(json["source"] as? [String: String])
      #expect(
        stored == [
          "kind": "openvsx", "extension": "acme/tint", "version": "1.0.0",
          "label": "Gruvbox Light Hard", "license": "MIT",
        ])
      #expect(json["name"] as? String == "Gruvbox Light Hard")

      let loaded = try await source.load(id: id)
      #expect(loaded.id == "installed:\(id)")
      #expect(loaded.chrome.background.hex == "#f9f5d7")
      #expect(loaded.appearance == .light)

      let installed = try source.installed()
      #expect(installed.map(\.summary.id) == ["installed:\(id)"])
      #expect(installed.first?.origin?.extensionID == "acme/tint")
      #expect(installed.first?.origin?.license == "MIT")
      let listed = try await source.list()
      #expect(listed.map(\.id) == ["installed:\(id)"])
    }
  }

  @Test
  func reinstallingTheSameThemeReplacesItAndUpdatesTheVersion() async throws {
    let fake = try await fakeWithLightHard()
    await fake.serve(
      Fixtures.fileURL("acme", "tint", "2.0.0", "themes/gruvbox-light-hard.json"),
      data: try Fixtures.gruvboxLightHardTheme())
    try await withDirectory { directory in
      let source = InstalledThemeSource(directory: directory)
      let first = try await fake.client.install(Self.lightHard, into: source)
      var newer = Self.lightHard
      newer.version = "2.0.0"

      let second = try await fake.client.install(newer, into: source)

      #expect(second == first)
      let installed = try source.installed()
      #expect(installed.count == 1)
      #expect(installed.first?.origin?.version == "2.0.0")
    }
  }

  // MARK: - Update

  private static let latestURL = "\(Fixtures.api)acme/tint"

  private func serveLatest(_ fake: FakeOpenVSX, version: String, label: String) async throws {
    await fake.serve(
      Self.latestURL, #"{"namespace":"acme","name":"tint","version":"\#(version)","license":"MIT"}"#)
    await fake.serve(
      Fixtures.detailURL("acme", "tint", version), #"{"license":"MIT","downloadCount":1}"#)
    await fake.serve(
      Fixtures.manifestURL("acme", "tint", version),
      Fixtures.manifest([(label, "vs", "./themes/gruvbox-light-hard.json")]))
    await fake.serve(
      Fixtures.fileURL("acme", "tint", version, "themes/gruvbox-light-hard.json"),
      data: try Fixtures.gruvboxLightHardTheme())
  }

  @Test
  func updateReplacesTheInstalledFileWithTheLatestVersion() async throws {
    let fake = try await fakeWithLightHard()
    try await serveLatest(fake, version: "2.0.0", label: "Gruvbox Light Hard")
    try await withDirectory { directory in
      let source = InstalledThemeSource(directory: directory)
      let id = try await fake.client.install(Self.lightHard, into: source)
      let origin = try #require(try source.installed().first?.origin)

      let updated = try await fake.client.update(origin, into: source)

      #expect(updated == id)
      let installed = try source.installed()
      #expect(installed.count == 1)
      #expect(installed.first?.origin?.version == "2.0.0")
    }
  }

  @Test
  func updateLeavesTheFileAloneWhenTheLatestVersionDroppedTheTheme() async throws {
    let fake = try await fakeWithLightHard()
    try await serveLatest(fake, version: "2.0.0", label: "Renamed")
    try await withDirectory { directory in
      let source = InstalledThemeSource(directory: directory)
      _ = try await fake.client.install(Self.lightHard, into: source)
      let origin = try #require(try source.installed().first?.origin)

      await #expect(throws: OpenVSXError.themeGone) {
        try await fake.client.update(origin, into: source)
      }

      #expect(try source.installed().first?.origin?.version == "1.0.0")
    }
  }

  @Test
  func aHandMadeFileWithTheSameNameIsNeverOverwritten() async throws {
    let fake = try await fakeWithLightHard()
    try await withDirectory { directory in
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let handMade = try JSONEncoder().encode(ThemeDefinition.gruvboxDark)
      let handMadeURL = directory.appendingPathComponent("acme.tint.gruvbox-light-hard.json")
      try handMade.write(to: handMadeURL)
      let source = InstalledThemeSource(directory: directory)

      let id = try await fake.client.install(Self.lightHard, into: source)
      let again = try await fake.client.install(Self.lightHard, into: source)

      #expect(id == "acme.tint.gruvbox-light-hard-2")
      #expect(again == id)
      let afterwards = try Data(contentsOf: handMadeURL)
      let installed = try source.installed()
      #expect(afterwards == handMade)
      #expect(installed.count == 2)
    }
  }

  @Test
  func aFailedInstallWritesNothing() async throws {
    let fake = FakeOpenVSX()
    await fake.fail(Self.lightHardURL, .network)
    await fake.serve(
      Fixtures.fileURL("acme", "tint", "1.0.0", "themes/broken.json"), #"{"colors": {}}"#)
    try await withDirectory { directory in
      let source = InstalledThemeSource(directory: directory)

      await #expect(throws: OpenVSXError.network) {
        try await fake.client.install(Self.lightHard, into: source)
      }
      await #expect(throws: ThemeError.missingRequiredColor("editor.background")) {
        try await fake.client.install(Fixtures.variant(path: "./themes/broken.json"), into: source)
      }

      #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
  }

  @Test
  func removeDeletesOnlyThatThemeAndRejectsUnknownOrUnsafeIDs() async throws {
    let fake = try await fakeWithLightHard()
    try await withDirectory { directory in
      let source = InstalledThemeSource(directory: directory)
      let id = try await fake.client.install(Self.lightHard, into: source)
      let other = directory.appendingPathComponent("other.json")
      try JSONEncoder().encode(ThemeDefinition.gruvboxDark).write(to: other)

      try source.remove(localID: id)

      #expect(try source.installed().map(\.summary.id) == ["installed:other"])
      #expect(throws: ThemeError.notFound) { try source.remove(localID: id) }
      #expect(throws: ThemeError.notFound) { try source.remove(localID: "../other") }
      #expect(FileManager.default.fileExists(atPath: other.path))
    }
  }

  @Test
  func installedThemesKeepTheirPlainLoaderBehaviour() async throws {
    try await withDirectory { directory in
      let source = InstalledThemeSource(directory: directory)
      let installed = try source.installed()
      #expect(installed.isEmpty)
      await #expect(throws: ThemeError.notFound) { try await source.load(id: "missing") }
    }
  }
}
