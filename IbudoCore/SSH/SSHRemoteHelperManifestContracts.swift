import Foundation

public enum SSHRemoteHelperPlatform: String, Sendable, Codable, Equatable, CaseIterable {
  case linuxAMD64 = "linux-amd64"
  case linuxARM64 = "linux-arm64"
  case darwinARM64 = "darwin-arm64"
}

public struct SSHRemoteHelperManifest: Sendable, Codable, Equatable {
  public static let supportedFormat: UInt16 = 1
  public static let supportedHelperVersion = "0.3.0"
  public static let supportedProtocolVersion: UInt16 = 1

  public let format: UInt16
  public let appVersion: String
  public let helperVersion: String
  public let protocolVersion: UInt16
  public let artifacts: [SSHRemoteHelperArtifact]

  public init(
    format: UInt16,
    appVersion: String,
    helperVersion: String,
    protocolVersion: UInt16,
    artifacts: [SSHRemoteHelperArtifact]
  ) throws {
    guard format == Self.supportedFormat else {
      throw SSHRemoteHelperManifestError.unsupportedFormat
    }
    guard Self.isSafeComponent(appVersion) else {
      throw SSHRemoteHelperManifestError.invalidAppVersion
    }
    guard helperVersion == Self.supportedHelperVersion else {
      throw SSHRemoteHelperManifestError.unsupportedHelperVersion
    }
    guard protocolVersion == Self.supportedProtocolVersion else {
      throw SSHRemoteHelperManifestError.unsupportedProtocolVersion
    }
    guard !artifacts.isEmpty,
      Set(artifacts.map(\.platform)).count == artifacts.count
    else {
      throw SSHRemoteHelperManifestError.invalidArtifacts
    }
    self.format = format
    self.appVersion = appVersion
    self.helperVersion = helperVersion
    self.protocolVersion = protocolVersion
    self.artifacts = artifacts
  }

  public static func decode(_ data: Data) throws -> Self {
    guard data.count <= SSHRemoteCapabilityProtocolLimits.maximumManifestBytes else {
      throw SSHRemoteHelperManifestError.manifestTooLarge
    }
    do {
      return try JSONDecoder().decode(Self.self, from: data)
    } catch let error as SSHRemoteHelperManifestError {
      throw error
    } catch {
      throw SSHRemoteHelperManifestError.malformedManifest
    }
  }

  public func select(platform: SSHRemoteHelperPlatform) -> SSHRemoteHelperSelection? {
    guard let artifact = artifacts.first(where: { $0.platform == platform }) else {
      return nil
    }
    return SSHRemoteHelperSelection(
      platform: platform,
      path: artifact.path,
      appVersion: appVersion,
      helperVersion: helperVersion,
      protocolVersion: protocolVersion,
      sha256: artifact.sha256,
      size: artifact.size,
      capabilities: artifact.capabilities
    )
  }

  public func selection(for platform: SSHRemoteHelperPlatform) -> SSHRemoteHelperManifestSelection {
    guard let selection = select(platform: platform) else {
      return .unsupportedPlatform
    }
    return .selected(selection)
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      format: container.decode(UInt16.self, forKey: .format),
      appVersion: container.decode(String.self, forKey: .appVersion),
      helperVersion: container.decode(String.self, forKey: .helperVersion),
      protocolVersion: container.decode(UInt16.self, forKey: .protocolVersion),
      artifacts: container.decode([SSHRemoteHelperArtifact].self, forKey: .artifacts)
    )
  }

  public static func isSafeComponent(_ value: String) -> Bool {
    !value.isEmpty && value != "." && value != ".."
      && value.utf8.count <= SSHRemoteCapabilityProtocolLimits.maximumTextFieldBytes
      && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
  }
}

public struct SSHRemoteHelperArtifact: Sendable, Codable, Equatable {
  public let platform: SSHRemoteHelperPlatform
  public let path: String
  public let size: Int
  public let sha256: String
  public let executable: Bool
  public let capabilities: [SSHRemoteHelperCapability]

  public init(
    platform: SSHRemoteHelperPlatform,
    path: String,
    size: Int,
    sha256: String,
    executable: Bool,
    capabilities: [SSHRemoteHelperCapability]
  ) throws {
    let pathComponents = path.split(separator: "/", omittingEmptySubsequences: false)
    guard !path.hasPrefix("/"), !pathComponents.isEmpty,
      pathComponents.allSatisfy({ SSHRemoteHelperManifest.isSafeComponent(String($0)) })
    else {
      throw SSHRemoteHelperManifestError.invalidPath
    }
    guard (1...SSHRemoteCapabilityProtocolLimits.maximumArtifactBytes).contains(size) else {
      throw SSHRemoteHelperManifestError.invalidSize
    }
    guard sha256.utf8.count == 64,
      sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
    else {
      throw SSHRemoteHelperManifestError.invalidDigest
    }
    guard executable else { throw SSHRemoteHelperManifestError.notExecutable }
    let declaredCapabilities = Set(capabilities)
    let requiredCapabilities = Set(
      RemoteCapabilityTransport.primary.requiredCapabilities
        + RemoteCapabilityTransport.filesystem.requiredCapabilities
    )
    guard requiredCapabilities.isSubset(of: declaredCapabilities),
      declaredCapabilities.count == capabilities.count
    else {
      throw SSHRemoteHelperManifestError.invalidCapabilities
    }
    self.platform = platform
    self.path = path
    self.size = size
    self.sha256 = sha256
    self.executable = executable
    self.capabilities = capabilities
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      platform: container.decode(SSHRemoteHelperPlatform.self, forKey: .platform),
      path: container.decode(String.self, forKey: .path),
      size: container.decode(Int.self, forKey: .size),
      sha256: container.decode(String.self, forKey: .sha256),
      executable: container.decode(Bool.self, forKey: .executable),
      capabilities: container.decode([SSHRemoteHelperCapability].self, forKey: .capabilities)
    )
  }
}

public struct SSHRemoteHelperSelection: Sendable, Equatable {
  public let platform: SSHRemoteHelperPlatform
  public let path: String
  public let appVersion: String
  public let helperVersion: String
  public let protocolVersion: UInt16
  public let sha256: String
  public let size: Int
  public let capabilities: [SSHRemoteHelperCapability]
}

public enum SSHRemoteHelperManifestSelection: Sendable, Equatable {
  case selected(SSHRemoteHelperSelection)
  case unsupportedPlatform
}

public enum SSHRemoteHelperManifestError: Error, Sendable, Equatable {
  case manifestTooLarge
  case malformedManifest
  case unsupportedFormat
  case invalidAppVersion
  case unsupportedHelperVersion
  case unsupportedProtocolVersion
  case invalidArtifacts
  case invalidPath
  case invalidSize
  case invalidDigest
  case notExecutable
  case invalidCapabilities
}
