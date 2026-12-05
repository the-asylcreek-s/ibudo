import Foundation

/// What a path the user clicked or opened on an SSH host should do. The helper's stat does not
/// follow links and its reads refuse them, so a link is resolved first and the preview opens at
/// its target: in the same root when the target is inside it, otherwise rooted at the target's own
/// folder. Only a link the user chose reaches this; listing and expanding never resolve.
public enum SSHLinkCheck: Equatable, Sendable {
  case open
  case reject(String)
  case follow(path: String, root: String)
  /// The SSH context went away or the open was cancelled while the host was asked: open nothing.
  case abandoned

  public typealias Read = @Sendable (SSHRemoteFilesRequest) async throws -> SSHRemoteFilesResponse
  private typealias Resolution = Result<(path: String, kind: SSHRemoteFileKind), SSHRemoteFilesError>

  /// `sessionRoot` is the root the read session accepts: the pane's reported folder. `root` is
  /// the root the open would use. A path under the session root is statted, so a plain file
  /// keeps its root even when the folder is itself reached through a link. Its resolve goes out
  /// with the stat, which makes a link cost one round trip instead of two. Any other path cannot
  /// be statted and is only resolved. The root is resolved alongside, since the helper's answers
  /// have every link followed. A host that has not answered by `deadline` refuses the open: the
  /// click's budget is spent, so nothing could open anyway, and the log names the cause.
  public static func inspect(
    path: String, root: String, sessionRoot: String, until deadline: ContinuousClock.Instant,
    read: @escaping Read
  ) async -> SSHLinkCheck {
    let (checks, continuation) = AsyncStream.makeStream(of: SSHLinkCheck.self)
    // Unstructured, so a read that ignores cancellation cannot hold the answer back.
    let work = Task {
      continuation.yield(
        await inspect(path: path, root: root, sessionRoot: sessionRoot, read: read))
    }
    let timer = Task {
      guard (try? await Task.sleep(until: deadline, clock: .continuous)) != nil else { return }
      continuation.yield(.reject("the SSH host did not answer in time"))
    }
    defer {
      work.cancel()
      timer.cancel()
    }
    for await check in checks { return check }
    return .abandoned
  }

  /// Resolves `path`. `isLink`: the host already said it is one, so a failure to resolve it
  /// refuses the open instead of letting a read that cannot succeed go on.
  public static func follow(
    path: String, root: String, sessionRoot: String, isLink: Bool, read: @escaping Read
  ) async -> SSHLinkCheck {
    async let resolution = resolve(path: path, sessionRoot: sessionRoot, read: read)
    async let rootResolution = resolve(path: root, sessionRoot: sessionRoot, read: read)
    return decide(
      await resolution, root: await rootResolution, path: path, rootPath: root, isLink: isLink)
  }

  private static func inspect(
    path: String, root: String, sessionRoot: String, read: @escaping Read
  ) async -> SSHLinkCheck {
    guard SSHRemoteFilesRequest.pathsEqual(root, sessionRoot) else {
      return await follow(path: path, root: root, sessionRoot: sessionRoot, isLink: false, read: read)
    }
    async let resolution = resolve(path: path, sessionRoot: sessionRoot, read: read)
    async let rootResolution = resolve(path: root, sessionRoot: sessionRoot, read: read)
    switch await stat(path: path, root: root, read: read) {
    case .decided(let check): return check
    case .link:
      return decide(
        await resolution, root: await rootResolution, path: path, rootPath: root, isLink: true)
    }
  }

  private enum Statted {
    case decided(SSHLinkCheck)
    case link
  }

  private static func stat(path: String, root: String, read: Read) async -> Statted {
    do {
      let request = try SSHRemoteFilesRequest(method: .stat, root: root, path: path)
      guard case .stat(let metadata) = try await read(request) else { return .decided(.open) }
      switch metadata.kind {
      case .file: return .decided(.open)
      case .directory: return .decided(.reject("the path is a directory on the SSH host"))
      case .other: return .decided(.reject("the path is not a regular file on the SSH host"))
      case .symlink: return .link
      }
    } catch SSHRemoteFilesError.readFailure(.notFound), SSHRemoteFilesError.readFailure(.notDirectory) {
      return .decided(.reject("the path does not exist on the SSH host"))
    } catch SSHRemoteFilesError.readFailure(.invalidPath) {
      // A parent folder that is a link leaving the root fails the stat the same way.
      return .link
    } catch {
      return .decided(.open)
    }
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
