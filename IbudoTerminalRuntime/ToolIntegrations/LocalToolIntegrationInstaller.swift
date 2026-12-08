import Darwin
import Foundation

public enum LocalToolIntegrationChannel: Equatable, Sendable {
  case release
  case debug

  public static func application(bundleIdentifier: String?) -> Self? {
    switch bundleIdentifier {
    case "com.ibudo.app":
      .release
    case "com.ibudo.app.debug":
      .debug
    default:
      nil
    }
  }
}

public enum LocalToolIntegration: String, CaseIterable, Equatable, Sendable {
  case nvim = "ibudo.nvim"
  case tmux = "ibudo-tmux"
}

public struct LocalToolIntegrationInstallationFailure: Equatable, Sendable {
  public let channel: LocalToolIntegrationChannel
  public let integration: LocalToolIntegration
  public let diagnosticCode: String

  public init(
    channel: LocalToolIntegrationChannel,
    integration: LocalToolIntegration,
    diagnosticCode: String
  ) {
    self.channel = channel
    self.integration = integration
    self.diagnosticCode = diagnosticCode
  }
}

public enum LocalToolIntegrationApplicationInstaller {
  public static func install(
    bundleIdentifier: String?,
    resourceURL: URL?,
    homeDirectoryURL: URL,
    isRunningUnderTests: Bool
  ) -> [LocalToolIntegrationInstallationFailure] {
    guard !isRunningUnderTests,
      let channel = LocalToolIntegrationChannel.application(bundleIdentifier: bundleIdentifier)
    else { return [] }
    guard let resourceURL else {
      return LocalToolIntegration.allCases.map {
        LocalToolIntegrationInstallationFailure(
          channel: channel,
          integration: $0,
          diagnosticCode: "invalid_bundled_source"
        )
      }
    }
    let installer = LocalToolIntegrationInstaller(
      bundledRootURL: resourceURL.appending(
        path: "tool-integrations",
        directoryHint: .isDirectory
      ),
      homeDirectoryURL: homeDirectoryURL,
      channel: channel
    )
    return LocalToolIntegration.allCases.compactMap { integration in
      do {
        _ = try installer.install(integration)
        return nil
      } catch let error as LocalToolIntegrationInstallationError {
        return LocalToolIntegrationInstallationFailure(
          channel: channel,
          integration: integration,
          diagnosticCode: error.diagnosticCode
        )
      } catch {
        return LocalToolIntegrationInstallationFailure(
          channel: channel,
          integration: integration,
          diagnosticCode: "filesystem_failure"
        )
      }
    }
  }
}

public enum LocalToolIntegrationInstallOutcome: Equatable, Sendable {
  case installed
  case unchanged
}

public enum LocalToolIntegrationInstallationError: Error, Equatable, Sendable {
  case invalidBundledSource
  case unsafeDestination
  case stagingFailed
  case stagingVerificationFailed
  case replacementFailed

  public var diagnosticCode: String {
    switch self {
    case .invalidBundledSource:
      "invalid_bundled_source"
    case .unsafeDestination:
      "unsafe_destination"
    case .stagingFailed:
      "staging_failed"
    case .stagingVerificationFailed:
      "staging_verification_failed"
    case .replacementFailed:
      "replacement_failed"
    }
  }
}

public struct LocalToolIntegrationInstaller: Sendable {
  public let bundledRootURL: URL
  public let homeDirectoryURL: URL
  public let channel: LocalToolIntegrationChannel
  private let copyItem: @Sendable (URL, URL) throws -> Void
  private let replaceItem: @Sendable (URL, URL) throws -> Void

  public init(
    bundledRootURL: URL,
    homeDirectoryURL: URL,
    channel: LocalToolIntegrationChannel
  ) {
    self.bundledRootURL = bundledRootURL
    self.homeDirectoryURL = homeDirectoryURL
    self.channel = channel
    copyItem = { source, destination in
      try FileManager.default.copyItem(at: source, to: destination)
    }
    replaceItem = { destination, staging in
      if FileManager.default.fileExists(atPath: destination.path) {
        guard
          renameatx_np(
            AT_FDCWD,
            staging.path,
            AT_FDCWD,
            destination.path,
            UInt32(RENAME_SWAP)
          ) == 0
        else {
          throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
      } else {
        guard rename(staging.path, destination.path) == 0 else {
          throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
      }
    }
  }

  init(
    bundledRootURL: URL,
    homeDirectoryURL: URL,
    channel: LocalToolIntegrationChannel,
    replaceItem: @escaping @Sendable (URL, URL) throws -> Void
  ) {
    self.bundledRootURL = bundledRootURL
    self.homeDirectoryURL = homeDirectoryURL
    self.channel = channel
    copyItem = { source, destination in
      try FileManager.default.copyItem(at: source, to: destination)
    }
    self.replaceItem = replaceItem
  }

  init(
    bundledRootURL: URL,
    homeDirectoryURL: URL,
    channel: LocalToolIntegrationChannel,
    copyItem: @escaping @Sendable (URL, URL) throws -> Void,
    replaceItem: @escaping @Sendable (URL, URL) throws -> Void
  ) {
    self.bundledRootURL = bundledRootURL
    self.homeDirectoryURL = homeDirectoryURL
    self.channel = channel
    self.copyItem = copyItem
    self.replaceItem = replaceItem
  }

  public func destinationURL(for integration: LocalToolIntegration) -> URL {
    var root = homeDirectoryURL.appending(path: ".ibudo/integrations", directoryHint: .isDirectory)
    if channel == .debug {
      root.append(path: "dev", directoryHint: .isDirectory)
    }
    return root.appending(path: integration.rawValue, directoryHint: .isDirectory)
  }

  public func install(
    _ integration: LocalToolIntegration
  ) throws -> LocalToolIntegrationInstallOutcome {
    let source = bundledRootURL.appending(path: integration.rawValue, directoryHint: .isDirectory)
    let destination = destinationURL(for: integration)
    let sourceSnapshot: LocalToolIntegrationTreeSnapshot
    do {
      sourceSnapshot = try LocalToolIntegrationTreeSnapshot(rootURL: source)
    } catch {
      throw LocalToolIntegrationInstallationError.invalidBundledSource
    }
    do {
      try prepareDestinationRoot()
    } catch {
      throw LocalToolIntegrationInstallationError.unsafeDestination
    }
    let lock = try acquireInstallLock(in: destination.deletingLastPathComponent())
    defer {
      _ = flock(lock, LOCK_UN)
      close(lock)
    }
    if try itemTypeIfPresent(at: destination) != nil {
      let destinationSnapshot: LocalToolIntegrationTreeSnapshot
      do {
        destinationSnapshot = try LocalToolIntegrationTreeSnapshot(rootURL: destination)
      } catch {
        throw LocalToolIntegrationInstallationError.unsafeDestination
      }
      if sourceSnapshot == destinationSnapshot {
        return .unchanged
      }
    }
    let staging = destination.deletingLastPathComponent().appending(
      path: ".\(integration.rawValue)-install-\(UUID().uuidString)",
      directoryHint: .isDirectory
    )
    defer { try? FileManager.default.removeItem(at: staging) }
    do {
      try copyItem(source, staging)
    } catch {
      throw LocalToolIntegrationInstallationError.stagingFailed
    }
    guard let stagedSnapshot = try? LocalToolIntegrationTreeSnapshot(rootURL: staging) else {
      throw LocalToolIntegrationInstallationError.stagingVerificationFailed
    }
    guard stagedSnapshot == sourceSnapshot else {
      throw LocalToolIntegrationInstallationError.stagingVerificationFailed
    }
    do {
      try replaceItem(destination, staging)
    } catch {
      throw LocalToolIntegrationInstallationError.replacementFailed
    }
    return .installed
  }

  private func acquireInstallLock(in directory: URL) throws -> Int32 {
    let url = directory.appending(path: ".install.lock")
    let fd = open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, mode_t(0o600))
    guard fd >= 0 else { throw LocalToolIntegrationInstallationError.unsafeDestination }
    var info = stat()
    guard fstat(fd, &info) == 0,
      info.st_mode & S_IFMT == S_IFREG,
      info.st_mode & 0o022 == 0,
      info.st_uid == geteuid(),
      info.st_nlink == 1
    else {
      close(fd)
      throw LocalToolIntegrationInstallationError.unsafeDestination
    }
    let deadline = ContinuousClock.now + .seconds(5)
    while flock(fd, LOCK_EX | LOCK_NB) != 0 {
      guard errno == EWOULDBLOCK, ContinuousClock.now < deadline else {
        close(fd)
        throw LocalToolIntegrationInstallationError.replacementFailed
      }
      usleep(20_000)
    }
    return fd
  }

  private func prepareDestinationRoot(fileManager: FileManager = .default) throws {
    guard try itemTypeIfPresent(at: homeDirectoryURL, fileManager: fileManager) == .typeDirectory
    else {
      throw LocalToolIntegrationInstallationError.unsafeDestination
    }
    var directory = homeDirectoryURL
    var components = [".ibudo", "integrations"]
    if channel == .debug {
      components.append("dev")
    }
    for component in components {
      directory.append(path: component, directoryHint: .isDirectory)
      if let type = try itemTypeIfPresent(at: directory, fileManager: fileManager) {
        guard type == .typeDirectory else {
          throw LocalToolIntegrationInstallationError.unsafeDestination
        }
      } else {
        do {
          try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
          )
        } catch {
          guard try itemTypeIfPresent(at: directory, fileManager: fileManager) == .typeDirectory
          else { throw error }
        }
      }
    }
  }

  private func itemTypeIfPresent(
    at url: URL,
    fileManager: FileManager = .default
  ) throws -> FileAttributeType? {
    do {
      return try fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
    } catch {
      let fileError = error as NSError
      if fileError.domain == NSCocoaErrorDomain,
        fileError.code == NSFileReadNoSuchFileError || fileError.code == NSFileNoSuchFileError
      {
        return nil
      }
      throw error
    }
  }
}

struct LocalToolIntegrationTreeSnapshot: Equatable {
  struct Entry: Equatable {
    enum Kind: Equatable {
      case directory
      case file
    }

    let path: String
    let kind: Kind
    let contents: Data?
    let executable: Bool
  }

  let entries: [Entry]

  init(rootURL: URL, fileManager: FileManager = .default) throws {
    guard try Self.itemType(at: rootURL, fileManager: fileManager) == .typeDirectory else {
      throw CocoaError(.fileReadUnsupportedScheme)
    }
    entries = try Self.entries(
      at: rootURL,
      relativeDirectory: "",
      fileManager: fileManager
    )
  }

  private static func entries(
    at directory: URL,
    relativeDirectory: String,
    fileManager: FileManager
  ) throws -> [Entry] {
    var result: [Entry] = []
    let children = try fileManager.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil
    ).sorted { $0.lastPathComponent < $1.lastPathComponent }
    for child in children {
      let type = try itemType(at: child, fileManager: fileManager)
      let relativePath =
        relativeDirectory.isEmpty
        ? child.lastPathComponent
        : "\(relativeDirectory)/\(child.lastPathComponent)"
      switch type {
      case .typeDirectory:
        result.append(
          Entry(path: relativePath, kind: .directory, contents: nil, executable: false)
        )
        result.append(
          contentsOf: try entries(
            at: child,
            relativeDirectory: relativePath,
            fileManager: fileManager
          )
        )
      case .typeRegular:
        let attributes = try fileManager.attributesOfItem(atPath: child.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.uint16Value ?? 0
        result.append(
          Entry(
            path: relativePath,
            kind: .file,
            contents: try Data(contentsOf: child),
            executable: permissions & 0o111 != 0
          )
        )
      default:
        throw CocoaError(.fileReadUnsupportedScheme)
      }
    }
    return result
  }

  private static func itemType(
    at url: URL,
    fileManager: FileManager
  ) throws -> FileAttributeType {
    let attributes = try fileManager.attributesOfItem(atPath: url.path)
    return try attributes[.type] as? FileAttributeType
      ?? { throw CocoaError(.fileReadUnknown) }()
  }
}
