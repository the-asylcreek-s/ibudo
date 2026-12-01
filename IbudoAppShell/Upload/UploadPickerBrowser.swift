import Foundation
import IbudoCore
import Observation

public enum UploadPickerSide: Hashable, Sendable { case source, destination }

public typealias UploadPickerEndpoint = CopyPickerEndpoint

public struct UploadPickerProvenance: Sendable {
  public let endpoint: UploadPickerEndpoint
  public let label: String
  public let profileID: UUID?
  public let path: String
  public init(endpoint: UploadPickerEndpoint, label: String, profileID: UUID? = nil, path: String) {
    self.endpoint = endpoint
    self.label = label
    self.profileID = profileID
    self.path = path
  }
}

/// Each pane owns its endpoint and request identities, even when both use the same SSH session.
@MainActor @Observable
public final class UploadPickerBrowser {
  public var endpoint: UploadPickerEndpoint
  public var root: String
  public var folder: String
  public var children: [String: [UploadPickerEntry]] = [:]
  public var filters = FileTreeFilters()
  public var expanded: Set<String> = []
  public var errors: [String: String] = [:]
  public var error: String?
  /// True while `choose` is still resolving the endpoint's home, so the view does not offer a second Retry.
  public private(set) var isLoadingHome = false
  private var generation = UUID()
  private var requests: [String: UUID] = [:]
  private let home: @MainActor (UploadPickerEndpoint) async throws -> String
  private let list: @MainActor (UploadPickerEndpoint, String) async throws -> [UploadPickerEntry]

  public init(
    endpoint: UploadPickerEndpoint = .local,
    home: @escaping @MainActor (UploadPickerEndpoint) async throws -> String,
    list: @escaping @MainActor (UploadPickerEndpoint, String) async throws -> [UploadPickerEntry]
  ) {
    self.endpoint = endpoint
    let initialRoot = endpoint == .local ? FileManager.default.homeDirectoryForCurrentUser.path : ""
    root = initialRoot
    folder = initialRoot
    self.home = home
    self.list = list
  }

  public func choose(
    _ endpoint: UploadPickerEndpoint, initialFolder: String? = nil, requiresSelection: Bool = false
  ) {
    self.endpoint = endpoint
    generation = UUID()
    requests = [:]
    children = [:]
    errors = [:]
    expanded = []
    root = ""
    folder = ""
    error = "Loading home…"
    isLoadingHome = true
    let request = generation
    Task {
      guard generation == request else { return }
      do {
        let path = try await home(endpoint)
        guard generation == request, self.endpoint == endpoint else { return }
        isLoadingHome = false
        error = nil
        navigate(initialFolder ?? path)
        if requiresSelection { folder = "" }
      } catch {
        guard generation == request, self.endpoint == endpoint else { return }
        isLoadingHome = false
        self.error = Self.message(error)
      }
    }
  }

  /// Replaces the loading message while the endpoint's home is still being resolved.
  public func showProgress(_ message: String) {
    if error != nil { error = message }
  }

  public func load(_ path: String) {
    let request = UUID()
    let generation = generation
    let endpoint = endpoint
    requests[path] = request
    errors[path] = nil
    Task {
      do {
        let entries = try await list(endpoint, path)
        guard self.generation == generation, self.endpoint == endpoint, requests[path] == request
        else { return }
        children[path] = entries
      } catch {
        guard self.generation == generation, self.endpoint == endpoint, requests[path] == request
        else { return }
        children[path] = nil
        errors[path] = Self.message(error)
      }
    }
  }
  public func navigate(_ path: String) {
    root = path
    folder = path
    load(path)
  }
  public func expand(_ path: String) {
    folder = path
    if expanded.remove(path) == nil { expanded.insert(path) }
    load(path)
  }
  public func refresh() async {
    generation = UUID()
    requests = [:]
    let generation = generation
    let endpoint = endpoint
    var refreshed: [String: [UploadPickerEntry]] = [:]
    var failures: [String: String] = [:]
    for path in expanded.union([root]) {
      do { refreshed[path] = try await list(endpoint, path) } catch {
        failures[path] = Self.message(error)
      }
    }
    guard self.generation == generation, self.endpoint == endpoint else { return }
    children = refreshed
    errors = failures
  }
  public func visible(_ path: String) -> [UploadPickerEntry] {
    (children[path] ?? []).filter {
      (filters.showHiddenDotfiles || !FileTreePolicy.isHiddenDotfile($0.name))
        && (filters.showStaticNoise || !FileTreePolicy.isStaticNoiseName($0.name))
    }
  }
  public func flattened(_ path: String) -> [UploadPickerEntry] {
    visible(path).flatMap { entry in
      [entry] + (entry.isDirectory && expanded.contains(entry.path) ? flattened(entry.path) : [])
    }
  }
  private static func message(_ error: Error) -> String {
    if let error = error as? SSHRemoteFilesError { return error.uploadPickerMessage }
    return (error as? SSHFileUploadError)?.uploadPickerMessage ?? error.localizedDescription
  }
}
