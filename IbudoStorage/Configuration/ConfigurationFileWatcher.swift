import CoreServices
import CryptoKit
import Foundation

public enum ConfigurationSourceKind: Hashable, Sendable, CaseIterable {
  case config, keymap, ghostty, themes
}

/// What the watcher observes. Files may be symlinks into another directory.
public struct ConfigurationWatchSources: Equatable, Sendable {
  public var config: URL
  public var keymap: URL
  public var ghostty: URL
  public var themeDirectories: [URL]

  public init(config: URL, keymap: URL, ghostty: URL, themeDirectories: [URL]) {
    self.config = config
    self.keymap = keymap
    self.ghostty = ghostty
    self.themeDirectories = themeDirectories
  }

  /// Mirrors `AppThemeCoordinator.productionCatalog`: the installed themes live next to
  /// `config.toml`, the user's Ghostty themes next to the Ghostty config.
  public init(configuration: ConfigurationBootstrapResult) {
    let ghostty = URL(
      fileURLWithPath: NSString(string: configuration.config.ghostty.configPath)
        .expandingTildeInPath)
    self.init(
      config: configuration.paths.configURL, keymap: configuration.paths.keymapURL,
      ghostty: ghostty,
      themeDirectories: [
        configuration.paths.configURL.deletingLastPathComponent()
          .appendingPathComponent("themes", isDirectory: true),
        ghostty.deletingLastPathComponent().appendingPathComponent("themes", isDirectory: true),
      ])
  }

  var files: [(kind: ConfigurationSourceKind, url: URL)] {
    [(.config, config), (.keymap, keymap), (.ghostty, ghostty)]
  }

  /// The directories to watch: each file's and theme directory's logical location and symlink
  /// target, or the nearest existing ancestor. Roots nested under another root are dropped
  /// because FSEvents is recursive.
  public var watchRoots: [String] {
    var candidates: [String] = []
    for (_, file) in files {
      candidates.append(file.deletingLastPathComponent().path)
      candidates.append(
        URL(fileURLWithPath: Self.realPath(file.path)).deletingLastPathComponent().path)
    }
    for directory in themeDirectories {
      candidates.append(directory.path)
      candidates.append(Self.realPath(directory.path))
    }
    let roots = Set(candidates.map(Self.existingDirectory)).sorted()
    return roots.filter { root in
      !roots.contains { $0 != root && (root.hasPrefix($0 + "/") || $0 == "/") }
    }
  }

  /// The kinds an FSEvents path belongs to. FSEvents reports real paths, so a file matches under
  /// its logical location (with the parent resolved) or its symlink target.
  func kinds(forEventPath path: String) -> Set<ConfigurationSourceKind> {
    // `ConfigurationSourceEditor` stages saves in `.ibudo-<UUID>` files next to the target.
    guard !(path as NSString).lastPathComponent.hasPrefix(".ibudo-") else { return [] }
    var kinds = Set<ConfigurationSourceKind>()
    for (kind, file) in files {
      let logical = (Self.realPath(file.deletingLastPathComponent().path) as NSString)
        .appendingPathComponent(file.lastPathComponent)
      if path == logical || path == Self.realPath(file.path) { kinds.insert(kind) }
    }
    for directory in themeDirectories {
      let logical = (Self.realPath(directory.deletingLastPathComponent().path) as NSString)
        .appendingPathComponent(directory.lastPathComponent)
      for base in [logical, Self.realPath(directory.path)]
      where path == base || path.hasPrefix(base + "/") {
        kinds.insert(.themes)
      }
    }
    return kinds
  }

  static let missing = "missing"

  /// A content fingerprint: file contents, or for theme directories the sorted visible entries
  /// with size and modification time. `missing` when nothing is there.
  func fingerprint(_ kind: ConfigurationSourceKind) -> String {
    if kind == .themes {
      var hasher = SHA256()
      var found = false
      for directory in themeDirectories {
        guard
          let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        else { continue }
        found = true
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
          let target = URL(fileURLWithPath: Self.realPath(entry.path))
          let values = try? target.resourceValues(forKeys: [
            .fileSizeKey, .contentModificationDateKey,
          ])
          let modified = values?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
          hasher.update(
            data: Data(
              "\(directory.path)/\(entry.lastPathComponent)|\(values?.fileSize ?? -1)|\(modified)\n"
                .utf8))
        }
      }
      return found ? Self.hex(hasher.finalize()) : Self.missing
    }
    guard let url = files.first(where: { $0.kind == kind })?.url,
      let data = try? Data(contentsOf: url)
    else { return Self.missing }
    return Self.hex(SHA256.hash(data: data))
  }

  private static func hex(_ digest: SHA256.Digest) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
  }

  /// `realpath`, resolving as far as the path exists. (`resolvingSymlinksInPath` strips
  /// `/private`, which FSEvents reports.)
  static func realPath(_ path: String) -> String {
    if let resolved = realpath(path, nil) {
      defer { free(resolved) }
      return String(cString: resolved)
    }
    guard path != "/" else { return path }
    let url = URL(fileURLWithPath: path)
    return (realPath(url.deletingLastPathComponent().path) as NSString)
      .appendingPathComponent(url.lastPathComponent)
  }

  private static func existingDirectory(_ path: String) -> String {
    var url = URL(fileURLWithPath: realPath(path))
    var isDirectory: ObjCBool = false
    while url.path != "/"
      && !(FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        && isDirectory.boolValue)
    {
      url.deleteLastPathComponent()
    }
    return url.path
  }
}

/// Reloads the configuration after the user edits a watched file, including edits made through
/// symlinks. Events only trigger a check: a kind reloads when its content fingerprint differs
/// from the last one a reload pass read, which also drops the echo of the app's own saves.
@MainActor
public final class ConfigurationFileWatcher {
  private var sources: ConfigurationWatchSources
  private let latency: TimeInterval
  private let settleDelay: Duration
  private let reload: @MainActor (Set<ConfigurationSourceKind>) -> Void
  private var stream: FSEventStreamRef?
  private var roots: [String] = []
  private var generation = 0
  private var lastProcessed: [ConfigurationSourceKind: String] = [:]
  private var unsettled: Set<ConfigurationSourceKind> = []
  private var settleTask: Task<Void, Never>?
  private let queue = DispatchQueue(label: "com.ibudo.configuration-watcher")

  /// A missing file reloads as defaults, so a file that vanished is re-checked after
  /// `settleDelay`: replacing a file by unlink and rename must not run a defaults pass.
  public init(
    sources: ConfigurationWatchSources, latency: TimeInterval = 0.2,
    settleDelay: Duration = .milliseconds(500),
    reload: @escaping @MainActor (Set<ConfigurationSourceKind>) -> Void
  ) {
    self.sources = sources
    self.latency = latency
    self.settleDelay = settleDelay
    self.reload = reload
  }

  public func start() {
    for kind in ConfigurationSourceKind.allCases {
      lastProcessed[kind] = sources.fingerprint(kind)
    }
    restartStream()
  }

  public func stop() {
    generation += 1
    settleTask?.cancel()
    settleTask = nil
    stopStream()
  }

  /// Called when a reload pass starts reading: later events compare against what it read.
  /// Every pass reads the TOML and keymap. Only the pass their own change starts re-reads the
  /// Ghostty config and theme files, so those keep the fingerprint that pass saw.
  public func recordProcessed() {
    for kind in [ConfigurationSourceKind.config, .keymap] {
      lastProcessed[kind] = sources.fingerprint(kind)
    }
  }

  /// Re-resolves the sources after a pass; restarts the stream when the roots changed.
  public func update(sources newSources: ConfigurationWatchSources) {
    // The pass that moved the Ghostty config already re-read it at the new path.
    if newSources.ghostty != sources.ghostty {
      lastProcessed[.ghostty] = newSources.fingerprint(.ghostty)
    }
    sources = newSources
    guard stream != nil, newSources.watchRoots != roots else { return }
    restartStream()
    // Changes made while the stream was being replaced.
    check(Set(ConfigurationSourceKind.allCases))
  }

  func handle(paths: [String]) {
    var kinds = Set<ConfigurationSourceKind>()
    for path in paths { kinds.formUnion(sources.kinds(forEventPath: path)) }
    check(kinds)
  }

  private func check(_ kinds: Set<ConfigurationSourceKind>, settled: Bool = false) {
    var changed = Set<ConfigurationSourceKind>()
    for kind in kinds {
      let fingerprint = sources.fingerprint(kind)
      guard fingerprint != lastProcessed[kind] else { continue }
      if fingerprint == ConfigurationWatchSources.missing && !settled {
        unsettled.insert(kind)
      } else {
        lastProcessed[kind] = fingerprint
        changed.insert(kind)
      }
    }
    if !changed.isEmpty { reload(changed) }
    if !unsettled.isEmpty, settleTask == nil {
      settleTask = Task { [weak self, settleDelay] in
        try? await Task.sleep(for: settleDelay)
        guard !Task.isCancelled, let self else { return }
        let kinds = unsettled
        unsettled = []
        settleTask = nil
        check(kinds, settled: true)
      }
    }
  }

  private func restartStream() {
    stopStream()
    generation += 1
    roots = sources.watchRoots
    let generation = generation
    let handler: @Sendable ([String], Bool) -> Void = { [weak self] paths, rescan in
      Task { @MainActor [weak self] in
        guard let self, generation == self.generation else { return }
        if rescan {
          self.check(Set(ConfigurationSourceKind.allCases))
        } else {
          self.handle(paths: paths)
        }
      }
    }
    let box = Unmanaged.passRetained(CallbackBox(handler))
    var context = FSEventStreamContext(
      version: 0, info: box.toOpaque(),
      retain: nil, release: releaseCallbackBox, copyDescription: nil)
    guard
      let stream = FSEventStreamCreate(
        nil, deliverEvents, &context, roots as CFArray,
        FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
        latency,
        FSEventStreamCreateFlags(
          kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagNoDefer))
    else {
      box.release()
      return
    }
    FSEventStreamSetDispatchQueue(stream, queue)
    FSEventStreamStart(stream)
    self.stream = stream
  }

  private func stopStream() {
    guard let stream else { return }
    FSEventStreamStop(stream)
    FSEventStreamInvalidate(stream)
    FSEventStreamRelease(stream)
    self.stream = nil
  }
}

// The FSEvents callbacks are file-level so they stay nonisolated: they run on the private queue.
private final class CallbackBox: @unchecked Sendable {
  let handler: @Sendable ([String], Bool) -> Void
  init(_ handler: @escaping @Sendable ([String], Bool) -> Void) { self.handler = handler }
}

private func releaseCallbackBox(_ info: UnsafeRawPointer?) {
  if let info { Unmanaged<CallbackBox>.fromOpaque(info).release() }
}

private func deliverEvents(
  _ stream: ConstFSEventStreamRef, _ info: UnsafeMutableRawPointer?, _ count: Int,
  _ eventPaths: UnsafeMutableRawPointer, _ eventFlags: UnsafePointer<FSEventStreamEventFlags>,
  _ eventIDs: UnsafePointer<FSEventStreamEventId>
) {
  guard let info else { return }
  let box = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue()
  let paths = unsafeBitCast(eventPaths, to: CFArray.self) as? [String] ?? []
  let lossy = FSEventStreamEventFlags(
    kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
      | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged)
  let rescan = UnsafeBufferPointer(start: eventFlags, count: count).contains { $0 & lossy != 0 }
  box.handler(paths, rescan)
}
