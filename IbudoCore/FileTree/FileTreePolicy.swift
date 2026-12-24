import Foundation

public enum FileTreePathValidationError: Error, Equatable, Sendable {
  case emptyPath
  case remotePath
  case relativePath
  case nulByte
  case malformedPath
  case nonNormalizablePath
  case outsideRoot
}

public enum FileTreePolicy {
  public static let defaultRowLimit = 2_000

  public static func validateLocalAbsolutePath(_ path: String) throws -> String {
    guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw FileTreePathValidationError.emptyPath
    }

    guard !path.contains("\u{0}") else {
      throw FileTreePathValidationError.nulByte
    }

    if path.hasPrefix("/") {
      return try normalizeAbsoluteLocalPath(path)
    }

    if hasMalformedFileURLPrefix(path) {
      throw FileTreePathValidationError.malformedPath
    }

    if hasSchemePrefix(path) || hasKnownRemoteURLPrefix(path) || hasRemoteLikePrefix(path) {
      throw FileTreePathValidationError.remotePath
    }

    throw FileTreePathValidationError.relativePath
  }

  public static func isLexicallyContained(path: String, root: String) throws -> Bool {
    let normalizedPath = try validateLocalAbsolutePath(path)
    let normalizedRoot = try validateLocalAbsolutePath(root)

    return normalizedRoot == "/"
      || normalizedPath == normalizedRoot
      || normalizedPath.hasPrefix(normalizedRoot + "/")
  }

  public static func relativePath(rootPath: String, absolutePath: String) throws -> String {
    let normalizedRoot = try validateLocalAbsolutePath(rootPath)
    let normalizedPath = try validateLocalAbsolutePath(absolutePath)

    guard try isLexicallyContained(path: normalizedPath, root: normalizedRoot) else {
      throw FileTreePathValidationError.outsideRoot
    }

    if normalizedPath == normalizedRoot {
      return ""
    }

    if normalizedRoot == "/" {
      return String(normalizedPath.dropFirst())
    }

    return String(normalizedPath.dropFirst(normalizedRoot.count + 1))
  }

  public static func entryID(rootPath: String, absolutePath: String) throws -> FileTreeEntryID {
    FileTreeEntryID(try relativePath(rootPath: rootPath, absolutePath: absolutePath))
  }

  public static func isExpandedDirectoryPath(
    _ path: String,
    rootPath: String,
    expandedEntryIDs: Set<FileTreeEntryID>
  ) -> Bool {
    guard
      let relativePath = try? relativePath(rootPath: rootPath, absolutePath: path),
      !relativePath.isEmpty
    else {
      return false
    }
    var ancestorPath = ""
    for component in relativePath.split(separator: "/") {
      ancestorPath = ancestorPath.isEmpty ? String(component) : ancestorPath + "/" + component
      guard expandedEntryIDs.contains(FileTreeEntryID(ancestorPath)) else {
        return false
      }
    }
    return true
  }

  public static func displayName(relativePath: String, absolutePath: String) -> String {
    guard !relativePath.isEmpty else {
      return absolutePath == "/" ? "/" : String(absolutePath.split(separator: "/").last ?? "")
    }

    return String(relativePath.split(separator: "/").last ?? "")
  }

  public static func isHiddenDotfile(_ name: String) -> Bool {
    name.hasPrefix(".") && name != "." && name != ".."
  }

  public static func isStaticNoiseName(_ name: String) -> Bool {
    defaultNoiseNames.contains(name)
  }

  public static func visibleEntries(
    _ entries: [FileTreeEntry],
    filters: FileTreeFilters
  ) -> [FileTreeEntry] {
    entries.filter { entry in
      (filters.showHiddenDotfiles || !entry.isHidden)
        && (filters.showStaticNoise || !entry.isStaticNoise)
    }
  }

  public static func sortedEntries(_ entries: [FileTreeEntry]) -> [FileTreeEntry] {
    entries.sorted { lhs, rhs in
      if isContainerKind(lhs.kind), !isContainerKind(rhs.kind) {
        return true
      }

      if !isContainerKind(lhs.kind), isContainerKind(rhs.kind) {
        return false
      }

      return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
  }

  public static func isContainerKind(_ kind: FileTreeEntryKind) -> Bool {
    kind == .directory || kind == .package
  }

  public static func cappedListing(
    _ entries: [FileTreeEntry],
    limit: Int = defaultRowLimit
  ) -> FileTreeDirectoryListing {
    let normalizedLimit = max(0, limit)
    let cappedEntries = Array(entries.prefix(normalizedLimit))

    return FileTreeDirectoryListing(
      entries: cappedEntries,
      isLimited: entries.count > normalizedLimit,
      totalEntryCount: entries.count,
      rowLimit: normalizedLimit
    )
  }

  public static func prepareListing(
    entries: [FileTreeEntry],
    filters: FileTreeFilters,
    limit: Int = defaultRowLimit
  ) -> FileTreeDirectoryListing {
    cappedListing(
      sortedEntries(visibleEntries(entries, filters: filters)),
      limit: limit
    )
  }

  public static func isStale(
    resultFor identity: FileTreeRequestIdentity,
    current: FileTreeRequestIdentity
  ) -> Bool {
    !current.accepts(resultFor: identity)
  }

  /// What `files.noise` holds until the config sets it.
  public static let defaultNoiseNames = [
    ".DS_Store",
    ".build",
    ".cache",
    ".git",
    ".next",
    ".svelte-kit",
    ".swiftpm",
    "build",
    "dist",
    "node_modules",
    "target",
    "vendor",
  ]

  private static func normalizeAbsoluteLocalPath(_ path: String) throws -> String {
    do {
      return try LocalFileLocation(path: path).path
    } catch LocalFileLocationValidationError.nulByte {
      throw FileTreePathValidationError.nulByte
    } catch LocalFileLocationValidationError.malformedPath {
      throw FileTreePathValidationError.malformedPath
    } catch LocalFileLocationValidationError.remotePath {
      throw FileTreePathValidationError.remotePath
    } catch LocalFileLocationValidationError.emptyPath {
      throw FileTreePathValidationError.emptyPath
    } catch {
      throw FileTreePathValidationError.nonNormalizablePath
    }
  }

  private static func hasMalformedFileURLPrefix(_ path: String) -> Bool {
    path.lowercased().hasPrefix("file://")
  }

  private static func hasKnownRemoteURLPrefix(_ path: String) -> Bool {
    let lowercasedPath = path.lowercased()

    return lowercasedPath.hasPrefix("ssh://") || lowercasedPath.hasPrefix("sftp://")
  }

  private static func hasSchemePrefix(_ path: String) -> Bool {
    guard let schemeEnd = path.range(of: "://")?.lowerBound else {
      return false
    }

    return path[..<schemeEnd].allSatisfy { character in
      character.isLetter || character.isNumber || character == "+" || character == "-"
        || character == "."
    }
  }

  private static func hasRemoteLikePrefix(_ path: String) -> Bool {
    guard let colonIndex = path.firstIndex(of: ":") else {
      return false
    }

    let prefix = path[..<colonIndex]
    let afterColon = path.index(after: colonIndex)

    if prefix.contains("@") {
      return true
    }

    if startsLikeRemotePathTarget(path[afterColon...]) {
      return true
    }

    guard afterColon < path.endIndex, path[afterColon] == "/" else {
      return path[afterColon...].contains("/")
    }

    guard let slashIndex = path.firstIndex(of: "/") else {
      return true
    }

    return colonIndex < slashIndex
  }

  private static func startsLikeRemotePathTarget(_ target: Substring) -> Bool {
    guard let first = target.first else {
      return false
    }

    return first.isLetter || first == "." || first == "~"
  }
}
