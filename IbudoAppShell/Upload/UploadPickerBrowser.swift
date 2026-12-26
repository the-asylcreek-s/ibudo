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

public struct UploadPickerNewFolder: Identifiable, Sendable {
  public let id = UUID()
  public let parent: String
  public var name = "untitled folder" {
    didSet { if name != oldValue { error = nil } }
  }
  public var error: String?
  public var creating = false
}

/// Each pane owns its endpoint and request identities, even when both use the same SSH session.
@MainActor @Observable
public final class UploadPickerBrowser {
  public var endpoint: UploadPickerEndpoint
  public var root: String {
    // Typing in the path field already moves the tree away from the folder being named.
    didSet { if root != oldValue { newFolder = nil } }
  }
  public var folder: String
  public var newFolder: UploadPickerNewFolder?
  public var children: [String: [UploadPickerEntry]] = [:]
  public var limited: [String: Int] = [:]
  public var filters = FileTreeFilters() {
    didSet { if filters != oldValue { needsRecount() } }
  }
  /// The filters changed, or the connection behind `endpoint` was captured again.
  @ObservationIgnored var needsRecount: @MainActor () -> Void = {}
  public var expanded: Set<String> = []
  public var errors: [String: String] = [:]
  public var error: String?
  /// True while `choose` is still resolving the endpoint's home, so the view does not offer a second Retry.
  public private(set) var isLoadingHome = false
  private var generation = UUID()
  private var requests: [String: UUID] = [:]
  private let home: @MainActor (UploadPickerEndpoint) async throws -> String
  private let list: @MainActor (UploadPickerEndpoint, String) async throws -> UploadPickerListing
  private let create: @MainActor (UploadPickerEndpoint, String) async throws -> Void

  public init(
    endpoint: UploadPickerEndpoint = .local,
    home: @escaping @MainActor (UploadPickerEndpoint) async throws -> String,
    list: @escaping @MainActor (UploadPickerEndpoint, String) async throws -> UploadPickerListing,
    create: @escaping @MainActor (UploadPickerEndpoint, String) async throws -> Void = { _, _ in
      throw SSHFileUploadError.destinationUnavailable
    }
  ) {
    self.endpoint = endpoint
    let initialRoot = endpoint == .local ? FileManager.default.homeDirectoryForCurrentUser.path : ""
    root = initialRoot
    folder = initialRoot
    self.home = home
    self.list = list
    self.create = create
  }

  public func choose(
    _ endpoint: UploadPickerEndpoint, initialFolder: String? = nil, requiresSelection: Bool = false
  ) {
    self.endpoint = endpoint
    generation = UUID()
    requests = [:]
    children = [:]
    limited = [:]
    errors = [:]
    expanded = []
    newFolder = nil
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
        needsRecount()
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
        let listing = try await list(endpoint, path)
        guard self.generation == generation, self.endpoint == endpoint, requests[path] == request
        else { return }
        children[path] = listing.entries
        limited[path] = listing.limitedTotal
      } catch {
        guard self.generation == generation, self.endpoint == endpoint, requests[path] == request
        else { return }
        children[path] = nil
        limited[path] = nil
        errors[path] = Self.message(error)
      }
    }
  }
  public func navigate(_ path: String) {
    newFolder = nil
    // Paths are compared as text, so `/tmp/` must become `/tmp`.
    var path = path
    while path.count > 1, path.hasSuffix("/") { path.removeLast() }
    root = path
    folder = path
    load(path)
  }
  public func expand(_ path: String) {
    guard newFolder == nil else { return }
    folder = path
    if expanded.remove(path) == nil { expanded.insert(path) }
    load(path)
  }
  public var canBeginFolder: Bool {
    newFolder == nil && error == nil && children[folder] != nil && showsFolder
  }
  /// False while a path is being typed, because `root` changes before `folder` follows it.
  public var showsFolder: Bool {
    var path = folder
    while path != root {
      let parent = (path as NSString).deletingLastPathComponent
      guard parent != path, parent == root || expanded.contains(parent),
        children[parent]?.contains(where: { $0.path == path }) == true
      else { return false }
      path = parent
    }
    return true
  }
  public func beginFolder() {
    guard canBeginFolder else { return }
    if folder != root, expanded.insert(folder).inserted { load(folder) }
    newFolder = UploadPickerNewFolder(parent: folder)
  }
  public func cancelFolder() { newFolder = nil }
  public func createFolder() {
    guard let naming = newFolder, !naming.creating else { return }
    if let problem = Self.problem(withFolderName: naming.name) {
      newFolder?.error = problem
      return
    }
    newFolder?.creating = true
    newFolder?.error = nil
    let endpoint = endpoint
    let path = (naming.parent as NSString).appendingPathComponent(naming.name)
    Task {
      do {
        try await create(endpoint, path)
        guard newFolder?.id == naming.id else { return }
        newFolder = nil
        folder = path
        expanded.insert(path)
        load(naming.parent)
        load(path)
      } catch {
        guard newFolder?.id == naming.id else { return }
        newFolder?.creating = false
        // Here the rejected destination is the new name, not the folder it goes in.
        newFolder?.error =
          error as? SSHFileUploadError == .invalidDestination
          ? "This name cannot be used. Choose another name." : Self.message(error)
      }
    }
  }
  public func refresh() async {
    generation = UUID()
    requests = [:]
    let generation = generation
    let endpoint = endpoint
    var refreshed: [String: [UploadPickerEntry]] = [:]
    var totals: [String: Int] = [:]
    var failures: [String: String] = [:]
    for path in expanded.union([root]) {
      do {
        let listing = try await list(endpoint, path)
        refreshed[path] = listing.entries
        totals[path] = listing.limitedTotal
      } catch {
        failures[path] = Self.message(error)
      }
    }
    guard self.generation == generation, self.endpoint == endpoint else { return }
    children = refreshed
    limited = totals
    errors = failures
  }
  public func visible(_ path: String) -> [UploadPickerEntry] {
    (children[path] ?? []).filter { !filters.hides($0.name) }
  }
  /// The chosen folder stays listed even when a filter would hide it.
  public func visibleDestinations(_ path: String) -> [UploadPickerEntry] {
    (children[path] ?? []).filter {
      !filters.hides($0.name) || folder == $0.path || folder.hasPrefix($0.path + "/")
    }
  }
  public func flattened(_ path: String) -> [UploadPickerEntry] {
    visible(path).flatMap { entry in
      [entry] + (entry.isDirectory && expanded.contains(entry.path) ? flattened(entry.path) : [])
    }
  }
  private static func problem(withFolderName name: String) -> String? {
    if name.contains("/") { return "Use a name without “/”." }
    return ["", ".", ".."].contains(name) ? "Enter a folder name." : nil
  }
  static func message(_ error: Error) -> String {
    if let error = error as? SSHRemoteFilesError { return error.uploadPickerMessage }
    return (error as? SSHFileUploadError)?.uploadPickerMessage ?? error.localizedDescription
  }
}
