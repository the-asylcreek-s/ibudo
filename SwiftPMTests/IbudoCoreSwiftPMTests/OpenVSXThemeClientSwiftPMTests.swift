import Foundation
import IbudoCore
import Testing

/// An in-memory Open VSX: answers from a table, records every URL, and can hold requests open.
actor FakeOpenVSX {
  private(set) var urls: [String] = []
  private var responses: [String: Result<Data, OpenVSXError>] = [:]
  private var gated: Set<String> = []
  private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
  private(set) var held = 0

  nonisolated var client: OpenVSXThemeClient {
    OpenVSXThemeClient(fetch: { url, _ in try await self.respond(url.absoluteString) })
  }

  func serve(_ url: String, _ body: String) { responses[url] = .success(Data(body.utf8)) }
  func serve(_ url: String, data: Data) { responses[url] = .success(data) }
  func fail(_ url: String, _ error: OpenVSXError) { responses[url] = .failure(error) }
  /// Requests for `url` wait until the task is cancelled.
  func hold(_ url: String) { gated.insert(url) }

  private func respond(_ url: String) async throws -> Data {
    urls.append(url)
    if gated.contains(url) { try await waitForCancellation() }
    guard let response = responses[url] else { throw OpenVSXError.badStatus(404) }
    return try response.get()
  }

  private func waitForCancellation() async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await park(id)
    } onCancel: {
      Task { await self.release(id) }
    }
  }

  /// Registers on the actor, so a cancel that arrived first is seen by `Task.isCancelled`.
  private func park(_ id: UUID) async throws {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, Error>) in
      if Task.isCancelled {
        continuation.resume(throwing: CancellationError())
      } else {
        waiters[id] = continuation
        held += 1
      }
    }
  }

  private func release(_ id: UUID) {
    waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
  }
}

@Suite("OpenVSXThemeClient")
struct OpenVSXThemeClientSwiftPMTests {
  typealias Fixtures = OpenVSXFixtures

  private func serveGruvbox(_ fake: FakeOpenVSX) async {
    await fake.serve(Fixtures.searchURL("gruvbox", size: 5), Fixtures.search)
    await fake.serve(Fixtures.detailURL("jdinhlife", "gruvbox", "1.29.2"), Fixtures.gruvboxDetail)
    await fake.serve(Fixtures.manifestURL("jdinhlife", "gruvbox", "1.29.2"), Fixtures.gruvboxManifest)
    await fake.serve(Fixtures.detailURL("CGoodwin90", "github-purple-cursor", "0.0.1"), "{}")
    await fake.serve(
      Fixtures.manifestURL("CGoodwin90", "github-purple-cursor", "0.0.1"), Fixtures.purpleManifest)
    await fake.serve(Fixtures.detailURL("Catppuccin", "catppuccin-vsc-icons", "1.26.0"), "{}")
    await fake.serve(
      Fixtures.manifestURL("Catppuccin", "catppuccin-vsc-icons", "1.26.0"), Fixtures.iconsManifest)
  }

  // MARK: - Search

  @Test
  func searchGroupsVariantsUnderTheirExtensionInOrder() async throws {
    let fake = FakeOpenVSX()
    await serveGruvbox(fake)

    let results = try await fake.client.search("gruvbox", limit: 5).extensions

    // The icon pack contributes no theme, so it is gone.
    #expect(results.map(\.id) == ["jdinhlife/gruvbox", "CGoodwin90/github-purple-cursor"])
    let gruvbox = try #require(results.first)
    #expect(gruvbox.version == "1.29.2")
    #expect(gruvbox.displayName == "Gruvbox Theme")
    #expect(gruvbox.license == "MIT")
    #expect(gruvbox.downloadCount == 280_240)
    #expect(
      gruvbox.variants.map(\.label) == [
        "Gruvbox Dark Medium", "Gruvbox Dark Hard", "Gruvbox Dark Soft",
        "Gruvbox Light Medium", "Gruvbox Light Hard", "Gruvbox Light Soft",
      ])
    #expect(gruvbox.variants.map(\.appearance) == [.dark, .dark, .dark, .light, .light, .light])
    let lightHard = gruvbox.variants[4]
    #expect(
      lightHard.id == "jdinhlife/gruvbox@1.29.2/./themes/gruvbox-light-hard.json#Gruvbox Light Hard")
    #expect(lightHard.path == "./themes/gruvbox-light-hard.json")
    #expect(lightHard.license == "MIT")
    #expect(lightHard.downloadCount == 280_240)

    // Optional keys missing from the search hit and the detail: still a usable row.
    let purple = try #require(results.last)
    #expect(purple.displayName == "github-purple-cursor")
    #expect(purple.license == nil)
    #expect(purple.downloadCount == 0)
    #expect(purple.variants.map(\.path) == ["./themes/Purple Github-color-theme.json"])

    let urls = await fake.urls
    #expect(urls.first == Fixtures.searchURL("gruvbox", size: 5))
    #expect(urls.count == 7)
  }

  @Test
  func searchDropsWhatCannotBeUsed() async throws {
    let fake = FakeOpenVSX()
    await fake.serve(
      Fixtures.searchURL("x", size: 8),
      Fixtures.searchResponse([
        ("a", "good", "1.0.0"), ("a", "gone", "1.0.0"), ("a", "paths", "1.0.0"),
        ("vscode", "builtin", "1.0.0"), ("a", "bad name", "1.0.0"), ("a", "no-themes", "1.0.0"),
      ]))
    for name in ["good", "gone", "paths", "no-themes"] {
      await fake.serve(Fixtures.detailURL("a", name, "1.0.0"), "{}")
    }
    await fake.serve(
      Fixtures.manifestURL("a", "good", "1.0.0"),
      Fixtures.manifest([("Good", "vs", "./g.json")]))
    await fake.fail(Fixtures.manifestURL("a", "gone", "1.0.0"), .badStatus(404))
    await fake.serve(
      Fixtures.manifestURL("a", "paths", "1.0.0"),
      Fixtures.manifest([
        ("Up", "vs", "../x.json"), ("Abs", "vs", "/etc/passwd.json"), ("Plist", "vs", "./t.tmTheme"),
        ("Ok", "vs-dark", "./sub/ok.jsonc"),
      ]))
    await fake.serve(Fixtures.manifestURL("a", "no-themes", "1.0.0"), Fixtures.iconsManifest)

    let found = try await fake.client.search("x")
    let results = found.extensions

    // Only the one whose manifest could not be fetched.
    #expect(found.failedCount == 1)
    #expect(results.map(\.id) == ["a/good", "a/paths"])
    #expect(results[1].variants.map(\.label) == ["Ok"])
    let urls = await fake.urls
    #expect(!urls.contains { $0.contains("builtin") || $0.contains("bad") })
  }

  @Test
  func searchRethrowsWhenEveryExpansionFails() async {
    let fake = FakeOpenVSX()
    await fake.serve(Fixtures.searchURL("x", size: 8), Fixtures.searchResponse([("a", "one", "1.0.0")]))
    await fake.fail(Fixtures.detailURL("a", "one", "1.0.0"), .badStatus(429))
    await fake.fail(Fixtures.manifestURL("a", "one", "1.0.0"), .badStatus(429))
    await #expect(throws: OpenVSXError.badStatus(429)) { try await fake.client.search("x") }
  }

  @Test
  func searchFailuresThrowTypedErrors() async {
    let fake = FakeOpenVSX()
    await fake.fail(Fixtures.searchURL("down", size: 8), .network)
    await fake.serve(Fixtures.searchURL("junk", size: 8), "not json")
    await #expect(throws: OpenVSXError.network) { try await fake.client.search("down") }
    await #expect(throws: OpenVSXError.invalidResponse) { try await fake.client.search("junk") }
  }

  @Test
  func emptyQueryMakesNoRequest() async throws {
    let fake = FakeOpenVSX()
    #expect(try await fake.client.search("  \n") == OpenVSXSearchResults())
    #expect(await fake.urls.isEmpty)
  }

  @Test
  func searchQueryIsPercentEncoded() async throws {
    let fake = FakeOpenVSX()
    _ = try? await fake.client.search("c++ & dark")
    #expect(
      await fake.urls == ["https://open-vsx.org/api/-/search?query=c%2B%2B%20%26%20dark&category=Themes&size=8"]
    )
  }

  @Test
  func cancellingASearchStopsItWithoutMoreRequests() async throws {
    let fake = FakeOpenVSX()
    await fake.serve(Fixtures.searchURL("x", size: 8), Fixtures.searchResponse([("a", "one", "1.0.0")]))
    await fake.hold(Fixtures.detailURL("a", "one", "1.0.0"))
    await fake.hold(Fixtures.manifestURL("a", "one", "1.0.0"))
    let client = fake.client
    let search = Task { try await client.search("x") }

    for _ in 0..<100_000 where await fake.held < 2 { await Task.yield() }
    #expect(await fake.held == 2)
    search.cancel()

    await #expect(throws: CancellationError.self) { try await search.value }
    #expect(await fake.urls.count == 3)
  }

  // MARK: - Fetch

  @Test
  func fetchThemeMapsTheRealGruvboxLightHardFile() async throws {
    let fake = FakeOpenVSX()
    let variant = Fixtures.variant(
      path: "./themes/gruvbox-light-hard.json", label: "Gruvbox Light Hard", appearance: .light)
    await fake.serve(
      Fixtures.fileURL("acme", "tint", "1.0.0", "themes/gruvbox-light-hard.json"),
      data: try Fixtures.gruvboxLightHardTheme())

    let theme = try await fake.client.fetchTheme(variant)

    #expect(theme.name == "Gruvbox Light Hard")
    #expect(theme.appearance == .light)
    #expect(theme.chrome.background.hex == "#f9f5d7")
    #expect(theme.chrome.accent.hex == "#076678")
    #expect(await fake.urls.count == 1)
  }

  @Test
  func fetchThemeFollowsTheIncludeChainInsideTheExtension() async throws {
    let fake = FakeOpenVSX()
    let base = "https://open-vsx.org/vscode/unpkg/acme/tint/1.0.0/extension/"
    await fake.serve(
      base + "themes/root.json",
      Fixtures.themeFile(
        background: "#202020", include: "./base.json", extra: ##", "terminal.ansiRed": "#aa0000""##))
    await fake.serve(
      base + "themes/base.json", Fixtures.themeFile(include: "../shared/with space#.json"))
    await fake.serve(
      base + "shared/with%20space%23.json",
      Fixtures.themeFile(
        background: "#303030", extra: ##", "terminal.ansiGreen": "#00aa00""##))

    let theme = try await fake.client.fetchTheme(Fixtures.variant(path: "./themes/root.json"))

    // Parent first, so the child's background wins and the parent's green is kept.
    #expect(theme.chrome.background.hex == "#202020")
    #expect(theme.terminal.palette[1]?.hex == "#aa0000")
    #expect(theme.terminal.palette[2]?.hex == "#00aa00")
    #expect(
      await fake.urls == [
        base + "themes/root.json", base + "themes/base.json",
        base + "shared/with%20space%23.json",
      ])
  }

  @Test
  func fetchThemeRefusesAnIncludeThatLeavesTheExtension() async {
    let fake = FakeOpenVSX()
    let root = "https://open-vsx.org/vscode/unpkg/acme/tint/1.0.0/extension/themes/root.json"
    for include in ["../../x.json", "https://evil.com/x.json", "//evil.com/x.json", "/etc/passwd"] {
      await fake.serve(root, Fixtures.themeFile(include: include))
      await #expect(throws: ThemeError.includeOutsideRoot) {
        try await fake.client.fetchTheme(Fixtures.variant(path: "./themes/root.json"))
      }
    }
    // Only the root file was ever requested, and always on open-vsx.org.
    let urls = await fake.urls
    #expect(urls == Array(repeating: root, count: 4))
  }

  @Test(arguments: ["../x.json", "/etc/passwd", "./a/../../b.json", "a\\b.json", "a\0b.json", ""])
  func fetchThemeRejectsUnsafeManifestPathsWithoutARequest(path: String) async {
    let fake = FakeOpenVSX()
    await #expect(throws: OpenVSXError.unsafePath) {
      try await fake.client.fetchTheme(Fixtures.variant(path: path))
    }
    #expect(await fake.urls.isEmpty)
  }

  @Test
  func fetchThemeRejectsAHostileExtensionName() async {
    let fake = FakeOpenVSX()
    var variant = Fixtures.variant(path: "./t.json")
    for namespace in ["../x", "..", "a/b", ""] {
      variant.namespace = namespace
      await #expect(throws: OpenVSXError.unsafePath) { try await fake.client.fetchTheme(variant) }
    }
    #expect(await fake.urls.isEmpty)
  }

  @Test
  func includeCyclesAndLongChainsKeepTheirExistingErrors() async {
    let fake = FakeOpenVSX()
    let base = "https://open-vsx.org/vscode/unpkg/acme/tint/1.0.0/extension/themes/"
    await fake.serve(base + "root.json", Fixtures.themeFile(include: "./other.json"))
    await fake.serve(base + "other.json", Fixtures.themeFile(include: "./root.json"))
    await #expect(throws: ThemeError.includeCycle) {
      try await fake.client.fetchTheme(Fixtures.variant(path: "./themes/root.json"))
    }

    await fake.serve(base + "chain.json", Fixtures.themeFile(include: "./t1.json"))
    for index in 1..<12 {
      await fake.serve(base + "t\(index).json", Fixtures.themeFile(include: "./t\(index + 1).json"))
    }
    await #expect(throws: ThemeError.includeDepthExceeded) {
      try await fake.client.fetchTheme(Fixtures.variant(path: "./themes/chain.json"))
    }
  }

  @Test
  func aMissingFileSurfacesTheStatusError() async {
    let fake = FakeOpenVSX()
    await #expect(throws: OpenVSXError.badStatus(404)) {
      try await fake.client.fetchTheme(Fixtures.variant(path: "./themes/none.json"))
    }
  }
}
