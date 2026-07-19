import Foundation

public struct DiffRendererAssetManifest: Sendable, Decodable, Equatable {
  public let protocolVersion: Int
  public let entryHTML: String
  public let buildIdentity: String
  public let workers: [String]
  public let resources: [DiffRendererAssetResource]
}

public struct DiffRendererAssetResource: Sendable, Decodable, Equatable {
  public let path: String
  public let sha256: String
  public let mime: String
  public let role: DiffRendererAssetRole
}

public enum DiffRendererAssetRole: String, Sendable, Decodable, Equatable {
  case entry
  case style
  case chunk
  case worker
  case image
  case metadata
  case license
}
