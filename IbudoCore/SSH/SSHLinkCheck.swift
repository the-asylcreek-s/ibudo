import Foundation

/// What opening a link row of the Files tree on an SSH host should do. The helper's reads refuse
/// links, so a link is resolved first and the preview opens at its target: in the same root when
/// the target is inside it, otherwise rooted at the target's own folder. Only a link the user
/// chose reaches this; listing and expanding never resolve.
public enum SSHLinkCheck: Equatable, Sendable {
  case open
  case reject(String)
  case follow(path: String, root: String)
  /// The SSH context went away or the open was cancelled while the host was asked: open nothing.
  case abandoned

  public typealias Read = @Sendable (SSHRemoteFilesRequest) async throws -> SSHRemoteFilesResponse
  private typealias Resolution = Result<(path: String, kind: SSHRemoteFileKind), SSHRemoteFilesError>

  /// Resolves `path` and `root` alongside, since the helper's answers have every link followed.
  /// `sessionRoot` is the root the read session accepts: the pane's reported folder. `isLink`: the
  /// host already said it is one, so a failure to resolve it refuses the open instead of letting a
  /// read that cannot succeed go on.
  public static func follow(
    path: String, root: String, sessionRoot: String, isLink: Bool, read: @escaping Read
  ) async -> SSHLinkCheck {
    async let resolution = resolve(path: path, sessionRoot: sessionRoot, read: read)
    async let rootResolution = resolve(path: root, sessionRoot: sessionRoot, read: read)
    return decide(
      await resolution, root: await rootResolution, path: path, rootPath: root, isLink: isLink)
  }

  private static func resolve(path: String, sessionRoot: String, read: Read) async -> Resolution {
    do {
      let request = try SSHRemoteFilesRequest(method: .resolve, root: sessionRoot, path: path)
      guard case .resolve(let resolved, let kind) = try await read(request) else {
        return .failure(.protocolFailure)
      }
      return .success((resolved, kind))
    } catch {
      return .failure((error as? SSHRemoteFilesError) ?? .helperFailure)
    }
  }

  /// The resolved path is judged against the resolved root, so a root reached through a link
  /// does not make every target look like it escapes. A target inside keeps the root as written.
  private static func decide(
    _ resolution: Resolution, root rootResolution: Resolution, path: String, rootPath: String,
    isLink: Bool
  ) -> SSHLinkCheck {
    switch resolution {
    case .success(let resolved):
      switch resolved.kind {
      case .directory: return .reject("the path is a directory on the SSH host")
      case .other, .symlink: return .reject("the path is not a regular file on the SSH host")
      case .file:
        let resolvedRoot = (try? rootResolution.get().path) ?? rootPath
        if let escaped = FilePreviewSymlinkTarget.escaping(
          resolvedPath: resolved.path, resolvedRoot: resolvedRoot)
        { return .follow(path: escaped.path, root: escaped.root) }
        let inside = rebased(resolved.path, from: resolvedRoot, onto: rootPath)
        return SSHRemoteFilesRequest.pathsEqual(inside, path)
          ? .open : .follow(path: inside, root: rootPath)
      }
    case .failure(.readFailure(.notFound)), .failure(.readFailure(.notDirectory)):
      return .reject("the path does not exist on the SSH host")
    case .failure(.readFailure(.invalidPath)):
      return .reject("the link loops on the SSH host")
    case .failure(.staleContext), .failure(.cancelled):
      return isLink ? .abandoned : .open
    case .failure:
      // Not known to be a link: a host that cannot answer changes nothing about the open.
      return isLink
        ? .reject("the SSH host could not follow the link; reconnect if its helper is outdated")
        : .open
    }
  }

  private static func rebased(_ path: String, from resolvedRoot: String, onto root: String) -> String {
    guard resolvedRoot != "/" else { return root == "/" ? path : root + path }
    let relative = path.dropFirst(resolvedRoot.count)
    return root == "/" ? (relative.isEmpty ? "/" : String(relative)) : root + relative
  }
}
