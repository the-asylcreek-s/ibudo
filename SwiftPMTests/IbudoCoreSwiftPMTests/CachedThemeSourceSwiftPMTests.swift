import Foundation
import IbudoCore
import Testing

@Suite("CachedThemeSource")
struct CachedThemeSourceSwiftPMTests {
  private struct Failure: Error {}

  /// Counts `list()` calls; the first `failures` of them throw.
  private final class CountingSource: ThemeSource, @unchecked Sendable {
    let id = ThemeSourceID.ghostty
    private let lock = NSLock()
    private var calls = 0
    private let failures: Int
    private let summaries: [ThemeSummary]

    init(failures: Int = 0, summaries: [ThemeSummary] = []) {
      self.failures = failures
      self.summaries = summaries
    }

    var listCount: Int { lock.withLock { calls } }

    func list() async throws -> [ThemeSummary] {
      let call = lock.withLock {
        calls += 1
        return calls
      }
      await Task.yield()
      if call <= failures { throw Failure() }
      return summaries
    }

    func load(id: String) async throws -> ThemeDefinition { throw ThemeError.notFound }
  }

  private func summary(_ name: String) -> ThemeSummary {
    ThemeSummary(id: "ghostty:\(name)", name: name, appearance: .dark, source: .ghostty)
  }

  private func ghosttyFile(background: String) -> String {
    "background = \(background)\nforeground = #ffffff\npalette = 4=#0000ff\n"
  }

  @Test
  func listsTheInnerSourceOnceIncludingConcurrentCallers() async throws {
    let inner = CountingSource(summaries: [summary("A")])
    let cached = CachedThemeSource(inner)

    async let first = cached.list()
    async let second = cached.list()
    let concurrent = try await [first, second]
    let later = try await cached.list()

    #expect(concurrent.allSatisfy { $0 == [summary("A")] })
    #expect(later == [summary("A")])
    #expect(inner.listCount == 1)
  }

  @Test
  func aFailedListingIsRetried() async throws {
    let inner = CountingSource(failures: 1, summaries: [summary("A")])
    let cached = CachedThemeSource(inner)

    await #expect(throws: Failure.self) { try await cached.list() }
    #expect(try await cached.list() == [summary("A")])
    #expect(try await cached.list() == [summary("A")])
    #expect(inner.listCount == 2)
  }

  @Test
  func userFilesShadowTheFallbackByName() async throws {
    let fixture = try ThemeSourcesSwiftPMTests.Fixture()
    let user = try fixture.directory(
      "user",
      files: [
        "Shared": ghosttyFile(background: "#111111"),
        "Broken": "not a theme\n",
      ])
    let fallback = CountingSource(summaries: [
      summary("Shared"), summary("Broken"), summary("Only Built-in"),
    ])
    let source = GhosttyFilesThemeSource(directories: [user], fallback: fallback)

    let summaries = try await source.list()
    #expect(Set(summaries.map(\.id)) == ["ghostty:Shared", "ghostty:Only Built-in"])
    #expect(summaries.count == 2)
    #expect(try await source.load(id: "Shared").chrome.background.hex == "#111111")
  }

  @Test
  func userDirectoryIsRescannedWhileTheFallbackListsOnce() async throws {
    let fixture = try ThemeSourcesSwiftPMTests.Fixture()
    let user = try fixture.directory("user", files: [:])
    let fallback = CountingSource(summaries: [summary("Built-in")])
    let source = GhosttyFilesThemeSource(directories: [user], fallback: CachedThemeSource(fallback))

    #expect(try await source.list().map(\.id) == ["ghostty:Built-in"])
    try ghosttyFile(background: "#222222")
      .write(to: user.appendingPathComponent("Added"), atomically: true, encoding: .utf8)

    #expect(Set(try await source.list().map(\.id)) == ["ghostty:Added", "ghostty:Built-in"])
    #expect(fallback.listCount == 1)
  }

  @Test
  func loadFallsBackWhenNoDirectoryHasTheFile() async throws {
    let fixture = try ThemeSourcesSwiftPMTests.Fixture()
    let user = try fixture.directory("user", files: [:])
    let builtIn = try fixture.directory("builtin", files: ["Deep": ghosttyFile(background: "#333333")])
    let source = GhosttyFilesThemeSource(
      directories: [user], fallback: GhosttyFilesThemeSource(directories: [builtIn]))

    #expect(try await source.load(id: "Deep").chrome.background.hex == "#333333")
    await #expect(throws: ThemeError.notFound) { try await source.load(id: "Nope") }
  }
}
