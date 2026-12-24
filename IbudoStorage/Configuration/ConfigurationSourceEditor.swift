import Darwin
import Foundation

public struct ConfigurationSourceSnapshot: Equatable, Sendable {
  public let url: URL
  public let source: String
  public let loadResult: IbudoConfigLoadResult
  fileprivate let targetURL: URL
  fileprivate let revision: Revision

  fileprivate struct Revision: Equatable, Sendable {
    let data: Data
    let inode: UInt64
    let modified: Date
    let permissions: Int
    let owner: UInt32
    let group: UInt32
    let acl: String
  }
}

public enum ConfigurationSourceEditError: Error, LocalizedError, Equatable {
  case missingFile
  case invalidSource
  case invalidValue
  case invalidValueMessage(String)
  case ambiguousAssignment
  case commentInArray
  case revisionChanged
  case removalNotSupported
  case notWritable(URL)
  case fileAlreadyExists

  public var errorDescription: String? {
    switch self {
    case .missingFile: "The source file is missing. Create the selected default file explicitly."
    case .invalidSource: "The config is invalid. Open Config to correct it before saving settings."
    case .invalidValue: "The value is invalid for this setting."
    case .invalidValueMessage(let message): message
    case .ambiguousAssignment: "The assignment is ambiguous or duplicated. Edit it with Open Config."
    case .commentInArray: "Saving would drop a comment inside this list. Edit it with Open Config."
    case .revisionChanged: "The source changed since this edit began. Reload and retry your edit."
    case .removalNotSupported: "Only terminal overrides can be removed with this control."
    case .notWritable(let target):
      "\(target.path) or its folder is read-only. If another tool manages it, such as Home Manager, "
        + "change the setting there. Otherwise fix its permissions, then Reload and retry."
    case .fileAlreadyExists: "The selected source already exists. Reload to read it."
    }
  }
}

/// Callers serialize app-owned saves. Revision checks also protect intervening external edits.
public struct ConfigurationSourceEditor {
  private let fileManager: FileManager
  private let beforeCommit: (URL) throws -> Void

  public init(fileManager: FileManager = .default) {
    self.fileManager = fileManager
    self.beforeCommit = { _ in }
  }

  init(fileManager: FileManager = .default, beforeCommit: @escaping (URL) throws -> Void) {
    self.fileManager = fileManager
    self.beforeCommit = beforeCommit
  }

  public func read(from url: URL) throws -> ConfigurationSourceSnapshot {
    let target = url.resolvingSymlinksInPath()
    guard fileManager.fileExists(atPath: target.path) else {
      throw ConfigurationSourceEditError.missingFile
    }
    let attributes = try fileManager.attributesOfItem(atPath: target.path)
    guard attributes[.type] as? FileAttributeType == .typeRegular else {
      throw ConfigurationSourceEditError.invalidSource
    }
    let data = try Data(contentsOf: target)
    guard let source = String(data: data, encoding: .utf8) else {
      throw ConfigurationSourceEditError.invalidSource
    }
    return ConfigurationSourceSnapshot(
      url: url, source: source,
      loadResult: IbudoConfigLoader().loadConfig(source: source, sourceURL: url),
      targetURL: target,
      revision: .init(
        data: data, inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,
        modified: attributes[.modificationDate] as? Date ?? .distantPast,
        permissions: (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0,
        owner: (attributes[.ownerAccountID] as? NSNumber)?.uint32Value ?? 0,
        group: (attributes[.groupOwnerAccountID] as? NSNumber)?.uint32Value ?? 0,
        acl: try accessControlList(at: target)))
  }

  public func set(
    _ setting: ConfigurationSetting, value: String, expected: ConfigurationSourceSnapshot
  ) throws -> ConfigurationSourceSnapshot {
    if let message = setting.validationMessage(value) {
      throw ConfigurationSourceEditError.invalidValueMessage(message)
    }
    let serialized = setting.tomlValue(value)
    guard !serialized.contains("\n"), !serialized.contains("\r"),
      SimpleTomlParser().stripComment(from: serialized) == serialized
    else { throw ConfigurationSourceEditError.invalidValue }
    let validation = IbudoConfigLoader().loadConfig(
      source: "\(setting.rawValue) = \(serialized)", sourceURL: expected.url)
    guard validation.state == .loaded else { throw ConfigurationSourceEditError.invalidValue }
    return try edit(setting, replacement: serialized, expected: expected)
  }

  public func remove(
    _ setting: ConfigurationSetting, expected: ConfigurationSourceSnapshot
  ) throws -> ConfigurationSourceSnapshot {
    guard setting.allowsRemoval else { throw ConfigurationSourceEditError.removalNotSupported }
    return try reset(setting, expected: expected)
  }

  public func reset(
    _ setting: ConfigurationSetting, expected: ConfigurationSourceSnapshot
  ) throws -> ConfigurationSourceSnapshot {
    try edit(setting, replacement: nil, expected: expected)
  }

  public func createDefaultFile(_ file: ConfigurationTemplateFile, at url: URL) throws {
    // A dangling symlink is an existing source, never a request to replace the link.
    guard (try? fileManager.attributesOfItem(atPath: url.path)) == nil else {
      throw ConfigurationSourceEditError.fileAlreadyExists
    }
    try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let source = file == .config
      ? ConfigurationTemplateWriter.configTemplate : ConfigurationTemplateWriter.keymapTemplate
    let temporary = url.deletingLastPathComponent().appendingPathComponent(".ibudo-\(UUID().uuidString)")
    defer { try? fileManager.removeItem(at: temporary) }
    try Data(source.utf8).write(to: temporary, options: .withoutOverwriting)
    guard link(temporary.path, url.path) == 0 else {
      if errno == EEXIST { throw ConfigurationSourceEditError.fileAlreadyExists }
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  /// Writes both theme keys in one commit, so a pick is never half saved.
  public func setTheme(
    _ pick: ThemePick, expected: ConfigurationSourceSnapshot
  ) throws -> ConfigurationSourceSnapshot {
    let (themeSource, theme) = pick.assignments
    return try edit(expected: expected) { source in
      let withSource = try ConfigurationSourceMutation.replace(
        settingKey: "appearance.theme_source",
        replacement: ConfigurationSetting.tomlString(themeSource.rawValue), source: source)
      return try ConfigurationSourceMutation.replace(
        settingKey: "appearance.theme",
        replacement: theme.map(ConfigurationSetting.tomlString), source: withSource)
    }
  }

  private func edit(
    _ setting: ConfigurationSetting, replacement: String?, expected: ConfigurationSourceSnapshot
  ) throws -> ConfigurationSourceSnapshot {
    try edit(expected: expected) { source in
      var candidate = source
      // The legacy alias is read forward, so a leftover would win over a reset or shadow a set.
      if let legacyKey = setting.legacyKey {
        candidate = try ConfigurationSourceMutation.replace(
          settingKey: legacyKey, replacement: nil, source: candidate)
      }
      // A face name belongs to its family, so a different family drops the saved style.
      let current = setting.value(in: expected.loadResult.config)
      if let companion = setting.styleCompanion,
        replacement != (current.isEmpty ? nil : setting.tomlValue(current))
      {
        candidate = try ConfigurationSourceMutation.replace(
          settingKey: companion.rawValue, replacement: nil, source: candidate)
      }
      return try ConfigurationSourceMutation.replace(
        settingKey: setting.rawValue, replacement: replacement, source: candidate)
    }
  }

  private func edit(
    expected: ConfigurationSourceSnapshot, transform: (String) throws -> String
  ) throws -> ConfigurationSourceSnapshot {
    try checkRevision(expected)
    guard expected.loadResult.state == .loaded else { throw ConfigurationSourceEditError.invalidSource }
    let candidate = try transform(expected.source)
    guard IbudoConfigLoader().loadConfig(source: candidate, sourceURL: expected.url).state == .loaded else {
      throw ConfigurationSourceEditError.invalidValue
    }
    if candidate == expected.source { return expected }
    let target = expected.targetURL
    let directory = target.deletingLastPathComponent()
    guard expected.revision.permissions & 0o222 != 0,
      fileManager.isWritableFile(atPath: target.path),
      fileManager.isWritableFile(atPath: directory.path)
    else { throw ConfigurationSourceEditError.notWritable(target) }
    let temporary = directory.appendingPathComponent(".ibudo-\(UUID().uuidString)")
    defer { try? fileManager.removeItem(at: temporary) }
    guard copyfile(target.path, temporary.path, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_EXCL)) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    let handle = try FileHandle(forWritingTo: temporary)
    do {
      try handle.truncate(atOffset: 0)
      try handle.write(contentsOf: Data(candidate.utf8))
      try handle.close()
    } catch {
      try? handle.close()
      throw error
    }
    let metadata = try read(from: temporary).revision
    guard metadata.permissions == expected.revision.permissions,
      metadata.owner == expected.revision.owner, metadata.group == expected.revision.group,
      metadata.acl == expected.revision.acl
    else { throw ConfigurationSourceEditError.notWritable(target) }
    try beforeCommit(temporary)
    try checkRevision(expected)
    guard rename(temporary.path, target.path) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    return try read(from: expected.url)
  }

  private func accessControlList(at url: URL) throws -> String {
    guard let acl = acl_get_file(url.path, ACL_TYPE_EXTENDED) else {
      // macOS reports ENOENT when an existing file has no extended ACL.
      if errno == ENOENT, fileManager.fileExists(atPath: url.path) { return "" }
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    defer { acl_free(UnsafeMutableRawPointer(acl)) }
    guard let text = acl_to_text(acl, nil) else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    defer { acl_free(text) }
    return String(cString: text)
  }

  private func checkRevision(_ expected: ConfigurationSourceSnapshot) throws {
    guard let current = try? read(from: expected.url),
      current.targetURL == expected.targetURL, current.revision == expected.revision
    else { throw ConfigurationSourceEditError.revisionChanged }
  }
}
