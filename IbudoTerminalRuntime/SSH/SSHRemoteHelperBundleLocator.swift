import CryptoKit
import Darwin
import Foundation
import IbudoCore

public enum SSHRemoteHelperBundleLocatorError: Error, Sendable, Equatable {
  case invalidLocalManifest
  case unsupportedPlatform
}

public struct SSHRemoteHelperVerifiedArtifact: Sendable, Equatable {
  public let selection: SSHRemoteHelperSelection
  public let bytes: Data
}

public struct SSHRemoteHelperVerifiedCatalog: Sendable {
  public let manifest: SSHRemoteHelperManifest
  private let artifacts: [SSHRemoteHelperPlatform: SSHRemoteHelperVerifiedArtifact]

  fileprivate init(
    manifest: SSHRemoteHelperManifest,
    artifacts: [SSHRemoteHelperPlatform: SSHRemoteHelperVerifiedArtifact]
  ) {
    self.manifest = manifest
    self.artifacts = artifacts
  }

  public func select(platform: SSHRemoteHelperPlatform) throws -> SSHRemoteHelperVerifiedArtifact {
    guard let artifact = artifacts[platform] else {
      throw SSHRemoteHelperBundleLocatorError.unsupportedPlatform
    }
    return artifact
  }
}

public struct SSHRemoteHelperBundleLocator: Sendable {
  private let rootURL: URL

  public init(rootURL: URL) {
    self.rootURL = rootURL.standardizedFileURL
  }

  /// Digests of the bundled helpers, read from the manifest alone so a pane
  /// launch does not hash every artifact. Empty when the manifest is unusable.
  public func manifestDigests() -> [String] {
    let manifestURL = rootURL.appending(path: "helper-manifest.json")
    guard
      let data = try? boundedData(
        at: manifestURL, maximum: SSHRemoteCapabilityProtocolLimits.maximumManifestBytes),
      let manifest = try? SSHRemoteHelperManifest.decode(data)
    else { return [] }
    return manifest.artifacts.map(\.sha256)
  }

  public func load() throws -> SSHRemoteHelperVerifiedCatalog {
    do {
      let manifestURL = rootURL.appending(path: "helper-manifest.json")
      let manifestData = try boundedData(
        at: manifestURL,
        maximum: SSHRemoteCapabilityProtocolLimits.maximumManifestBytes
      )
      let manifest = try SSHRemoteHelperManifest.decode(manifestData)
      var verified: [SSHRemoteHelperPlatform: SSHRemoteHelperVerifiedArtifact] = [:]
      for artifact in manifest.artifacts {
        guard let selection = manifest.select(platform: artifact.platform) else {
          throw SSHRemoteHelperBundleLocatorError.invalidLocalManifest
        }
        verified[artifact.platform] = try verify(selection)
      }
      return SSHRemoteHelperVerifiedCatalog(manifest: manifest, artifacts: verified)
    } catch let error as SSHRemoteHelperBundleLocatorError {
      throw error
    } catch {
      throw SSHRemoteHelperBundleLocatorError.invalidLocalManifest
    }
  }

  private func verify(_ selection: SSHRemoteHelperSelection) throws
    -> SSHRemoteHelperVerifiedArtifact
  {
    guard Self.isCanonicalRelativePath(selection.path) else {
      throw SSHRemoteHelperBundleLocatorError.invalidLocalManifest
    }
    let artifactURL = rootURL.appending(path: selection.path).standardizedFileURL
    let resolvedRoot = rootURL.resolvingSymlinksInPath().path
    let resolvedArtifact = artifactURL.resolvingSymlinksInPath().path
    guard resolvedArtifact.hasPrefix(resolvedRoot + "/") else {
      throw SSHRemoteHelperBundleLocatorError.invalidLocalManifest
    }

    var metadata = stat()
    guard lstat(artifactURL.path, &metadata) == 0,
      metadata.st_mode & S_IFMT == S_IFREG,
      metadata.st_mode & 0o7777 == 0o755,
      metadata.st_size == selection.size
    else {
      throw SSHRemoteHelperBundleLocatorError.invalidLocalManifest
    }

    let (bytes, digest) = try streamingDataAndDigest(
      at: artifactURL,
      expectedSize: selection.size
    )
    guard digest == selection.sha256 else {
      throw SSHRemoteHelperBundleLocatorError.invalidLocalManifest
    }
    return SSHRemoteHelperVerifiedArtifact(selection: selection, bytes: bytes)
  }

  private func boundedData(at url: URL, maximum: Int) throws -> Data {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let data = try handle.read(upToCount: maximum + 1) ?? Data()
    guard data.count <= maximum else {
      throw SSHRemoteHelperBundleLocatorError.invalidLocalManifest
    }
    return data
  }

  private func streamingDataAndDigest(at url: URL, expectedSize: Int) throws -> (Data, String) {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    var bytes = Data()
    bytes.reserveCapacity(expectedSize)
    while let chunk = try handle.read(upToCount: 1 * 1_024 * 1_024), !chunk.isEmpty {
      guard bytes.count <= expectedSize - chunk.count else {
        throw SSHRemoteHelperBundleLocatorError.invalidLocalManifest
      }
      hasher.update(data: chunk)
      bytes.append(chunk)
    }
    guard bytes.count == expectedSize else {
      throw SSHRemoteHelperBundleLocatorError.invalidLocalManifest
    }
    let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    return (bytes, digest)
  }

  private static func isCanonicalRelativePath(_ path: String) -> Bool {
    guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else { return false }
    let components = path.split(separator: "/", omittingEmptySubsequences: false)
    return components.allSatisfy {
      !$0.isEmpty && SSHRemoteHelperManifest.isSafeComponent(String($0))
    }
  }
}

extension SSHRemoteCapabilityRuntimeManaging {
  public var bundledHelperDigests: [String] { [] }
}

extension SSHRemoteCapabilityRuntimeCoordinator {
  public var bundledHelperDigests: [String] {
    SSHRemoteHelperBundleLocator(rootURL: bundleRootURL).manifestDigests()
  }
}
