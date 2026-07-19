import CryptoKit
import Foundation

public enum DiffRendererAssetCatalogError: Error, Equatable {
  case manifestMissing
  case manifestMalformed
  case unsupportedProtocol
  case invalidBuildIdentity
  case invalidPath
  case duplicatePath
  case undeclaredPath
  case resourceMissing
  case hashMismatch
  case mimeMismatch
  case entryMissing
  case workerMissing
  case licenseMissing
}

public struct DiffRendererAssetCatalog: Sendable {
  public let manifest: DiffRendererAssetManifest
  public let resources: [DiffRendererAssetResource]

  private let bundle: Bundle
  private let resourceSubdirectory: String
  private let resourcesByPath: [String: DiffRendererAssetResource]

  public init(bundle: Bundle) throws {
    self.bundle = bundle
    let resourceSubdirectories: [String] = ["DiffRenderer", "build"]
    guard let resourceSubdirectory = resourceSubdirectories.first(where: { subdirectory in
      bundle.url(
        forResource: "ibudo-diff-renderer-manifest",
        withExtension: "json",
        subdirectory: subdirectory
      ) != nil
    }) else {
      throw DiffRendererAssetCatalogError.manifestMissing
    }
    guard let manifestURL = bundle.url(
        forResource: "ibudo-diff-renderer-manifest",
        withExtension: "json",
        subdirectory: resourceSubdirectory
      )
    else {
      throw DiffRendererAssetCatalogError.manifestMissing
    }
    let manifestData = try Data(contentsOf: manifestURL)
    guard let decoded = try? JSONDecoder().decode(DiffRendererAssetManifest.self, from: manifestData)
    else {
      throw DiffRendererAssetCatalogError.manifestMalformed
    }
    guard decoded.protocolVersion == 1 else {
      throw DiffRendererAssetCatalogError.unsupportedProtocol
    }
    guard decoded.buildIdentity.count == 64, decoded.buildIdentity.allSatisfy(\.isHexDigit) else {
      throw DiffRendererAssetCatalogError.invalidBuildIdentity
    }
    let identityMaterial = decoded.resources.map {
      "\($0.path):\($0.sha256):\($0.mime):\($0.role.rawValue)"
    }.joined(separator: "\n")
    let computedIdentity = SHA256.hash(data: Data(identityMaterial.utf8)).map {
      String(format: "%02x", $0)
    }.joined()
    guard computedIdentity == decoded.buildIdentity else {
      throw DiffRendererAssetCatalogError.invalidBuildIdentity
    }

    var indexed: [String: DiffRendererAssetResource] = [:]
    for resource in decoded.resources {
      guard Self.isCanonical(resource.path) else {
        throw DiffRendererAssetCatalogError.invalidPath
      }
      guard indexed[resource.path] == nil else {
        throw DiffRendererAssetCatalogError.duplicatePath
      }
      guard resource.mime == Self.mimeType(for: resource.path) else {
        throw DiffRendererAssetCatalogError.mimeMismatch
      }
      guard let resourceURL = bundle.url(
        forResource: resource.path,
        withExtension: nil,
        subdirectory: resourceSubdirectory
      ) else {
        throw DiffRendererAssetCatalogError.resourceMissing
      }
      let resourceData = try Data(contentsOf: resourceURL)
      let resourceHash = SHA256.hash(data: resourceData).map {
        String(format: "%02x", $0)
      }.joined()
      guard resourceHash == resource.sha256 else {
        throw DiffRendererAssetCatalogError.hashMismatch
      }
      indexed[resource.path] = resource
    }
    guard indexed[decoded.entryHTML]?.role == .entry else {
      throw DiffRendererAssetCatalogError.entryMissing
    }
    guard decoded.resources.contains(where: { $0.role == .worker }) else {
      throw DiffRendererAssetCatalogError.workerMissing
    }
    guard Set(decoded.workers) == Set(decoded.resources.filter { $0.role == .worker }.map(\.path))
    else {
      throw DiffRendererAssetCatalogError.workerMissing
    }
    guard decoded.resources.contains(where: { $0.role == .license }) else {
      throw DiffRendererAssetCatalogError.licenseMissing
    }

    manifest = decoded
    resources = decoded.resources
    self.resourceSubdirectory = resourceSubdirectory
    resourcesByPath = indexed
  }

  public func data(for path: String) throws -> Data {
    guard Self.isCanonical(path) else {
      throw DiffRendererAssetCatalogError.invalidPath
    }
    guard let resource = resourcesByPath[path] else {
      throw DiffRendererAssetCatalogError.undeclaredPath
    }
    guard let url = bundle.url(
      forResource: path,
      withExtension: nil,
      subdirectory: resourceSubdirectory
    ) else {
      throw DiffRendererAssetCatalogError.resourceMissing
    }
    let value = try Data(contentsOf: url)
    guard try verify(resource: resource, data: value) else {
      throw DiffRendererAssetCatalogError.hashMismatch
    }
    return value
  }

  public func verify(resource: DiffRendererAssetResource, data: Data) throws -> Bool {
    guard resourcesByPath[resource.path] == resource else {
      throw DiffRendererAssetCatalogError.undeclaredPath
    }
    guard resource.mime == Self.mimeType(for: resource.path) else {
      throw DiffRendererAssetCatalogError.mimeMismatch
    }
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == resource.sha256
  }

  private static func isCanonical(_ path: String) -> Bool {
    guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else { return false }
    let components = path.split(separator: "/", omittingEmptySubsequences: false)
    return components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
  }

  private static func mimeType(for path: String) -> String {
    switch URL(fileURLWithPath: path).pathExtension.lowercased() {
    case "html": "text/html"
    case "css": "text/css"
    case "js": "text/javascript"
    case "json", "map": "application/json"
    case "svg": "image/svg+xml"
    case "png": "image/png"
    case "woff2": "font/woff2"
    case "txt", "md": "text/plain"
    default: "application/octet-stream"
    }
  }
}
