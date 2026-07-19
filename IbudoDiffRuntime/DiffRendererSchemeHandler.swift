import CryptoKit
import Foundation
import IbudoWebAssets
import WebKit

public enum DiffRendererSchemeFailure: Int, Error, Equatable, Sendable {
  case invalidURL = 1
  case unsupportedMethod
  case unknownScheme
  case unknownHost
  case credentialsNotAllowed
  case portNotAllowed
  case queryNotAllowed
  case fragmentNotAllowed
  case invalidPath
  case undeclaredResource
  case resourceUnavailable
  case hashMismatch
  case bodyTooLarge
}

public struct DiffRendererSchemeResource: Equatable, Sendable {
  public let path: String
  public let sha256: String
  public let mimeType: String

  public init(path: String, sha256: String, mimeType: String) {
    self.path = path
    self.sha256 = sha256
    self.mimeType = mimeType
  }
}

public struct DiffRendererSchemeAssetSource: @unchecked Sendable {
  public let entryPath: String
  public let protocolVersion: Int
  public let buildIdentity: String
  public let resources: [DiffRendererSchemeResource]
  private let loader: @Sendable (String) throws -> Data

  public init(
    entryPath: String,
    protocolVersion: Int,
    buildIdentity: String,
    resources: [DiffRendererSchemeResource],
    load: @escaping @Sendable (String) throws -> Data
  ) {
    self.entryPath = entryPath
    self.protocolVersion = protocolVersion
    self.buildIdentity = buildIdentity
    self.resources = resources
    loader = load
  }

  public init(catalog: DiffRendererAssetCatalog) {
    self.init(
      entryPath: catalog.manifest.entryHTML,
      protocolVersion: catalog.manifest.protocolVersion,
      buildIdentity: catalog.manifest.buildIdentity,
      resources: catalog.resources.map {
        DiffRendererSchemeResource(path: $0.path, sha256: $0.sha256, mimeType: $0.mime)
      },
      load: { try catalog.data(for: $0) }
    )
  }

  func data(for path: String) throws -> Data {
    try loader(path)
  }
}

public struct DiffRendererSchemeResponse: Equatable, Sendable {
  public let url: URL
  public let mimeType: String
  public let body: Data

  public var expectedContentLength: Int { body.count }
}

public struct DiffRendererSchemeRequestResolver: Sendable {
  public static let scheme = "ibudo-diff"
  public static let host = "bundle"

  public let source: DiffRendererSchemeAssetSource
  public let maximumBodyBytes: Int
  private let resourcesByPath: [String: DiffRendererSchemeResource]

  public init(
    source: DiffRendererSchemeAssetSource,
    maximumBodyBytes: Int = 2 * 1_024 * 1_024
  ) {
    self.source = source
    self.maximumBodyBytes = maximumBodyBytes
    resourcesByPath = Dictionary(uniqueKeysWithValues: source.resources.map { ($0.path, $0) })
  }

  public var entryURL: URL {
    URL(string: "\(Self.scheme)://\(Self.host)/\(source.entryPath)")!
  }

  public func resolve(
    _ request: URLRequest
  ) -> Result<DiffRendererSchemeResponse, DiffRendererSchemeFailure> {
    guard request.httpMethod?.uppercased() == "GET" else { return .failure(.unsupportedMethod) }
    guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return .failure(.invalidURL) }
    guard components.scheme?.lowercased() == Self.scheme else { return .failure(.unknownScheme) }
    guard components.host?.lowercased() == Self.host else { return .failure(.unknownHost) }
    guard components.user == nil, components.password == nil else {
      return .failure(.credentialsNotAllowed)
    }
    guard components.port == nil else { return .failure(.portNotAllowed) }
    guard components.percentEncodedQuery == nil else { return .failure(.queryNotAllowed) }
    guard components.percentEncodedFragment == nil else { return .failure(.fragmentNotAllowed) }
    guard let path = canonicalPath(components.percentEncodedPath) else {
      return .failure(.invalidPath)
    }
    guard let resource = resourcesByPath[path] else { return .failure(.undeclaredResource) }

    do {
      let body = try source.data(for: path)
      guard body.count <= maximumBodyBytes else { return .failure(.bodyTooLarge) }
      let hash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
      guard hash == resource.sha256 else { return .failure(.hashMismatch) }
      return .success(
        DiffRendererSchemeResponse(url: url, mimeType: resource.mimeType, body: body)
      )
    } catch let failure as DiffRendererSchemeFailure {
      return .failure(failure)
    } catch {
      return .failure(.resourceUnavailable)
    }
  }

  private func canonicalPath(_ encodedPath: String) -> String? {
    guard encodedPath.hasPrefix("/"), !encodedPath.hasPrefix("//") else { return nil }
    let path = String(encodedPath.dropFirst())
    guard !path.isEmpty, !path.contains("%"), !path.contains("\\") else { return nil }
    let components = path.split(separator: "/", omittingEmptySubsequences: false)
    guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
    return path
  }
}

public final class DiffRendererSchemeHandler: NSObject, WKURLSchemeHandler {
  public typealias FailureHandler = @MainActor @Sendable (DiffRendererSchemeFailure) -> Void
  public typealias ResourceHandler = @MainActor @Sendable (String) -> Void

  private let resolver: DiffRendererSchemeRequestResolver
  private let failureHandler: FailureHandler?
  private let resourceHandler: ResourceHandler?

  public init(
    resolver: DiffRendererSchemeRequestResolver,
    failureHandler: FailureHandler? = nil,
    resourceHandler: ResourceHandler? = nil
  ) {
    self.resolver = resolver
    self.failureHandler = failureHandler
    self.resourceHandler = resourceHandler
  }

  public func webView(_: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
    switch resolver.resolve(urlSchemeTask.request) {
    case .success(let value):
      let path = String(value.url.path.dropFirst())
      Task { @MainActor [resourceHandler] in resourceHandler?(path) }
      let response = URLResponse(
        url: value.url,
        mimeType: value.mimeType,
        expectedContentLength: value.expectedContentLength,
        textEncodingName: value.mimeType.hasPrefix("text/") ? "utf-8" : nil
      )
      urlSchemeTask.didReceive(response)
      urlSchemeTask.didReceive(value.body)
      urlSchemeTask.didFinish()
    case .failure(let failure):
      Task { @MainActor [failureHandler] in failureHandler?(failure) }
      urlSchemeTask.didFailWithError(
        NSError(domain: "IbudoDiffRuntime.DiffRendererScheme", code: failure.rawValue)
      )
    }
  }

  public func webView(_: WKWebView, stop _: any WKURLSchemeTask) {}
}
