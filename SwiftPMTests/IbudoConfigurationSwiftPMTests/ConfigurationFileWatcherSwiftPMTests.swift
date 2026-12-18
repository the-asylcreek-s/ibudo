import Foundation
import Testing

@testable import IbudoStorage

@MainActor
@Suite("ConfigurationFileWatcher")
struct ConfigurationFileWatcherSwiftPMTests {
  /// Temp layout: `ibudo/{config.toml,keymap.jsonc}`, `ghostty/config`, theme directories beside
  /// them, and `dots/` as a symlink target outside those directories.
  final class Layout {
    let base: URL
    var ibudo: URL { base.appendingPathComponent("ibudo") }
    var ghostty: URL { base.appendingPathComponent("ghostty") }
    var dots: URL { base.appendingPathComponent("dots") }
    var config: URL { ibudo.appendingPathComponent("config.toml") }
    var sources: ConfigurationWatchSources {
      ConfigurationWatchSources(
        config: config, keymap: ibudo.appendingPathComponent("keymap.jsonc"),
        ghostty: ghostty.appendingPathComponent("config"),
        themeDirectories: [
          ibudo.appendingPathComponent("themes"), ghostty.appendingPathComponent("themes"),
        ])
    }

    init() throws {
      let raw = FileManager.default.temporaryDirectory
        .appendingPathComponent("ibudo-watch-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
      base = URL(fileURLWithPath: ConfigurationWatchSources.realPath(raw.path))
      for directory in [ibudo, ghostty, dots] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      }
    }

    deinit { try? FileManager.default.removeItem(at: base) }
  }

  /// Emulates the owner: a reload records what it reads, then re-resolves the roots.
  @MainActor final class Recorder {
    var reloads: [Set<ConfigurationSourceKind>] = []
    var configMissingAtReload = false
    var watcher: ConfigurationFileWatcher?
    let layout: Layout

    init(_ layout: Layout) { self.layout = layout }

    func start(settle: Duration = .milliseconds(200)) -> ConfigurationFileWatcher {
      let watcher = ConfigurationFileWatcher(
        sources: layout.sources, latency: 0.02, settleDelay: settle
      ) { [unowned self] kinds in
        reloads.append(kinds)
        if layout.sources.fingerprint(.config) == ConfigurationWatchSources.missing {
          configMissingAtReload = true
        }
        self.watcher?.recordProcessed()
        self.watcher?.update(sources: layout.sources)
      }
      self.watcher = watcher
      watcher.start()
      return watcher
    }
  }

  private func waitUntil(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<1000 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
  }

  /// Lets a late or duplicate reload show up.
  private func quiet() async { try? await Task.sleep(for: .milliseconds(300)) }

  private func write(_ text: String, to url: URL, atomically: Bool = false) throws {
    try text.write(to: url, atomically: atomically, encoding: .utf8)
  }

  // MARK: Pure

  @Test
  func rootsFollowSymlinkTargetsAndDropNestedRoots() throws {
    let layout = try Layout()
    try write("a", to: layout.dots.appendingPathComponent("config.toml"))
    try FileManager.default.createSymbolicLink(
      at: layout.config, withDestinationURL: layout.dots.appendingPathComponent("config.toml"))
    #expect(
      layout.sources.watchRoots == [layout.dots.path, layout.ghostty.path, layout.ibudo.path])

    var nested = layout.sources
    nested.themeDirectories = [layout.ibudo.appendingPathComponent("themes/deeper")]
    #expect(nested.watchRoots == [layout.dots.path, layout.ghostty.path, layout.ibudo.path])
  }

  @Test
  func missingDirectoriesFallBackToTheNearestExistingAncestor() throws {
    let layout = try Layout()
    var sources = layout.sources
    sources.ghostty = layout.base.appendingPathComponent("absent/deeper/config")
    sources.themeDirectories = [layout.base.appendingPathComponent("absent/deeper/themes")]
    // `absent` is missing, so `base` is the ancestor, which also covers `ibudo`.
    #expect(sources.watchRoots == [layout.base.path])
  }

  @Test
  func eventPathsMapToKindsAndIgnoreStagingFiles() throws {
    let layout = try Layout()
    let target = layout.dots.appendingPathComponent("keymap.jsonc")
    try write("{}", to: target)
    let link = layout.ibudo.appendingPathComponent("keymap.jsonc")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    let sources = layout.sources
    #expect(sources.kinds(forEventPath: link.path) == [.keymap])
    #expect(sources.kinds(forEventPath: target.path) == [.keymap])
    #expect(sources.kinds(forEventPath: layout.config.path) == [.config])
    #expect(
      sources.kinds(forEventPath: layout.ghostty.appendingPathComponent("themes/x").path)
        == [.themes])
    #expect(
      sources.kinds(forEventPath: layout.ibudo.appendingPathComponent(".ibudo-ABC").path) == [])
    #expect(
      sources.kinds(forEventPath: layout.ibudo.appendingPathComponent("notes.txt").path) == [])
  }

  @Test
  func fingerprintsTrackContentAndMissing() throws {
    let layout = try Layout()
    let sources = layout.sources
    #expect(sources.fingerprint(.config) == ConfigurationWatchSources.missing)
    try write("a", to: layout.config)
    let first = sources.fingerprint(.config)
    try write("a", to: layout.config)
    #expect(sources.fingerprint(.config) == first)
    try write("b", to: layout.config)
    #expect(sources.fingerprint(.config) != first)

    #expect(sources.fingerprint(.themes) == ConfigurationWatchSources.missing)
    let themes = layout.ibudo.appendingPathComponent("themes")
    try FileManager.default.createDirectory(at: themes, withIntermediateDirectories: true)
    let empty = sources.fingerprint(.themes)
    try write("x", to: themes.appendingPathComponent("night"))
    #expect(sources.fingerprint(.themes) != empty)
  }

  @Test
  func aVanishedFileReloadsOnlyIfItStaysMissing() async throws {
    let layout = try Layout()
    try write("a", to: layout.config)
    var reloads = 0
    let watcher = ConfigurationFileWatcher(
      sources: layout.sources, settleDelay: .milliseconds(100)
    ) { _ in reloads += 1 }
    watcher.recordProcessed()

    try FileManager.default.removeItem(at: layout.config)
    watcher.handle(paths: [layout.config.path])
    try write("a", to: layout.config)  // same content back inside the window
    try await Task.sleep(for: .milliseconds(200))  // past the settle delay
    #expect(reloads == 0)

    try FileManager.default.removeItem(at: layout.config)
    watcher.handle(paths: [layout.config.path])
    #expect(reloads == 0)
    #expect(await waitUntil { reloads == 1 })
    watcher.handle(paths: [layout.config.path])
    await quiet()
    #expect(reloads == 1)
  }

  @Test
  func aGhosttyEditStillReloadsWhenAnotherPassStartsBeforeItsEvent() throws {
    let layout = try Layout()
    let ghostty = layout.sources.ghostty
    try write("a", to: ghostty)
    var reloads: [Set<ConfigurationSourceKind>] = []
    let watcher = ConfigurationFileWatcher(sources: layout.sources) { reloads.append($0) }
    watcher.start()
    watcher.stop()

    try write("b", to: ghostty)
    watcher.recordProcessed()  // a TOML pass, which does not re-read Ghostty
    watcher.handle(paths: [ghostty.path])
    #expect(reloads == [[.ghostty]])
  }

  // MARK: Real FSEvents

  @Test
  func movingTheGhosttyConfigDoesNotReloadItAgain() async throws {
    let layout = try Layout()
    try write("a", to: layout.sources.ghostty)
    let moved = layout.dots.appendingPathComponent("ghostty-config")
    try write("b", to: moved)
    var reloads = 0
    let watcher = ConfigurationFileWatcher(sources: layout.sources) { _ in reloads += 1 }
    watcher.start()
    defer { watcher.stop() }

    var sources = layout.sources
    sources.ghostty = moved
    watcher.update(sources: sources)  // after the pass that read the new path
    await quiet()
    #expect(reloads == 0)
  }

  @Test
  func inPlaceEditReloadsOnce() async throws {
    let layout = try Layout()
    try write("a", to: layout.config)
    let recorder = Recorder(layout)
    let watcher = recorder.start()
    defer { watcher.stop() }
    try await Task.sleep(for: .milliseconds(100))
    try write("b", to: layout.config)
    #expect(await waitUntil { !recorder.reloads.isEmpty })
    await quiet()
    #expect(recorder.reloads == [[.config]])
  }

  @Test
  func atomicTempAndRenameReloadsOnce() async throws {
    let layout = try Layout()
    try write("a", to: layout.config)
    let recorder = Recorder(layout)
    let watcher = recorder.start()
    defer { watcher.stop() }
    try await Task.sleep(for: .milliseconds(100))
    let temp = layout.ibudo.appendingPathComponent(".ibudo-\(UUID().uuidString)")
    try write("b", to: temp)
    _ = try FileManager.default.replaceItemAt(layout.config, withItemAt: temp)
    #expect(await waitUntil { !recorder.reloads.isEmpty })
    await quiet()
    #expect(recorder.reloads == [[.config]])
  }

  @Test
  func editingASymlinkTargetInAnotherDirectoryReloadsOnce() async throws {
    let layout = try Layout()
    let target = layout.dots.appendingPathComponent("config.toml")
    try write("a", to: target)
    try FileManager.default.createSymbolicLink(at: layout.config, withDestinationURL: target)
    let recorder = Recorder(layout)
    let watcher = recorder.start()
    defer { watcher.stop() }
    try await Task.sleep(for: .milliseconds(100))
    try write("b", to: target)
    #expect(await waitUntil { !recorder.reloads.isEmpty })
    await quiet()
    #expect(recorder.reloads == [[.config]])
  }

  @Test
  func retargetingASymlinkRebuildsTheRoots() async throws {
    let layout = try Layout()
    let old = layout.dots.appendingPathComponent("config.toml")
    let newDirectory = layout.base.appendingPathComponent("generation-2")
    let new = newDirectory.appendingPathComponent("config.toml")
    try FileManager.default.createDirectory(at: newDirectory, withIntermediateDirectories: true)
    try write("a", to: old)
    try write("b", to: new)
    try FileManager.default.createSymbolicLink(at: layout.config, withDestinationURL: old)
    let recorder = Recorder(layout)
    let watcher = recorder.start()
    defer { watcher.stop() }
    try await Task.sleep(for: .milliseconds(100))

    let temp = layout.ibudo.appendingPathComponent(".ibudo-link")
    try FileManager.default.createSymbolicLink(at: temp, withDestinationURL: new)
    #expect(rename(temp.path, layout.config.path) == 0)  // the link is replaced, not followed
    #expect(await waitUntil { recorder.reloads.count == 1 })
    await quiet()
    #expect(recorder.reloads.count == 1)

    try write("c", to: new)
    #expect(await waitUntil { recorder.reloads.count == 2 })
    await quiet()
    #expect(recorder.reloads.count == 2)
  }

  @Test
  func anOwnSaveEchoDoesNotReloadAgain() async throws {
    let layout = try Layout()
    try write("a", to: layout.config)
    let recorder = Recorder(layout)
    let watcher = recorder.start()
    defer { watcher.stop() }
    try await Task.sleep(for: .milliseconds(100))
    try write("b", to: layout.config)
    watcher.recordProcessed()  // the save's own reload pass starts
    await quiet()
    #expect(recorder.reloads.isEmpty)
  }

  @Test
  func unlinkThenRecreateInsideTheSettleWindowNeverReloadsDefaults() async throws {
    let layout = try Layout()
    try write("a", to: layout.config)
    let recorder = Recorder(layout)
    let watcher = recorder.start(settle: .milliseconds(300))
    defer { watcher.stop() }
    try await Task.sleep(for: .milliseconds(100))
    try FileManager.default.removeItem(at: layout.config)
    try await Task.sleep(for: .milliseconds(80))  // longer than the stream latency
    try write("b", to: layout.config)
    #expect(await waitUntil { !recorder.reloads.isEmpty })
    try await Task.sleep(for: .milliseconds(450))  // past the settle delay
    #expect(recorder.reloads == [[.config]])
    #expect(!recorder.configMissingAtReload)
  }
}
