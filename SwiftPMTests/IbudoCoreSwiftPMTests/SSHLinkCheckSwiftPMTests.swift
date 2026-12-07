import Foundation
import IbudoCore
import Testing

@Suite("SSHLinkCheck")
struct SSHLinkCheckSwiftPMTests {
  /// Answers resolve from a table and records what was asked.
  final class Host: @unchecked Sendable {
    var resolved: [String: Result<(String, SSHRemoteFileKind), SSHRemoteFilesError>] = [:]
    private let lock = NSLock()
    private var asked: [SSHRemoteFilesMethod] = []
    var methods: Set<SSHRemoteFilesMethod> { lock.withLock { Set(asked) } }

    func read(_ request: SSHRemoteFilesRequest) async throws -> SSHRemoteFilesResponse {
      lock.withLock { asked.append(request.method) }
      guard request.method == .resolve else { throw SSHRemoteFilesError.helperFailure }
      let (path, kind) = try (resolved[request.path] ?? .failure(.unavailable)).get()
      return .resolve(path: path, kind: kind)
    }
  }

  private func follow(
    _ host: Host, path: String, root: String = "/work", sessionRoot: String = "/work",
    isLink: Bool = true
  ) async -> SSHLinkCheck {
    await SSHLinkCheck.follow(
      path: path, root: root, sessionRoot: sessionRoot, isLink: isLink,
      read: { try await host.read($0) })
  }

  @Test func aLinkInsideTheRootOpensAtItsTargetInTheSameRoot() async {
    let host = Host()
    host.resolved["/work/link"] = .success(("/work/src/real.txt", .file))
    #expect(await follow(host, path: "/work/link") == .follow(path: "/work/src/real.txt", root: "/work"))
    #expect(host.methods == [.resolve])
  }

  @Test func aLinkLeavingTheRootOpensRootedAtItsTargetsFolder() async {
    let host = Host()
    host.resolved["/work/link"] = .success(("/nix/store/abc/conf", .file))
    #expect(
      await follow(host, path: "/work/link")
        == .follow(path: "/nix/store/abc/conf", root: "/nix/store/abc"))
  }

  @Test func linksToFoldersAndDanglingLinksAreRefused() async {
    let host = Host()
    host.resolved["/work/dirlink"] = .success(("/srv/folder", .directory))
    host.resolved["/work/gone"] = .failure(.readFailure(.notFound))
    host.resolved["/work/loop"] = .failure(.readFailure(.invalidPath))
    host.resolved["/work/pipe"] = .success(("/srv/pipe", .other))
    for name in ["dirlink", "gone", "loop", "pipe"] {
      guard case .reject = await follow(host, path: "/work/" + name) else {
        Issue.record("\(name) was not refused")
        continue
      }
    }
  }

  @Test func anOldHelperRefusesALinkItCannotResolveButLetsOtherPathsThrough() async {
    let host = Host()
    host.resolved["/work/link"] = .failure(.unavailable)
    guard case .reject = await follow(host, path: "/work/link") else {
      Issue.record("a link the old helper cannot resolve was not refused")
      return
    }
    // Not known to be a link: an unreachable resolve changes nothing about the open.
    host.resolved["/etc/x"] = .failure(.unavailable)
    #expect(await follow(host, path: "/etc/x", root: "/etc", isLink: false) == .open)
  }

  // `fs.resolve` answers with every link followed, the folder itself included, so the target is
  // judged against the resolved root and kept in terms of the root as written.

  @Test func aLinkInAFolderReachedThroughALinkIsNotReRooted() async {
    let host = Host()
    host.resolved["/tmp/proj"] = .success(("/private/tmp/proj", .directory))
    host.resolved["/tmp/proj/link"] = .success(("/private/tmp/proj/src/target.txt", .file))
    let check = await follow(
      host, path: "/tmp/proj/link", root: "/tmp/proj", sessionRoot: "/tmp/proj")
    #expect(check == .follow(path: "/tmp/proj/src/target.txt", root: "/tmp/proj"))
  }

  @Test func aLinkLeavingAFolderReachedThroughALinkIsRootedAtItsTarget() async {
    let host = Host()
    host.resolved["/tmp/proj"] = .success(("/private/tmp/proj", .directory))
    host.resolved["/tmp/proj/conf"] = .success(("/nix/store/abc/conf", .file))
    let check = await follow(
      host, path: "/tmp/proj/conf", root: "/tmp/proj", sessionRoot: "/tmp/proj")
    #expect(check == .follow(path: "/nix/store/abc/conf", root: "/nix/store/abc"))
  }

  @Test func aPlainFileKeepsItsPathWhenTheHostResolvesItElsewhere() async {
    let host = Host()
    host.resolved["/etc"] = .success(("/private/etc", .directory))
    host.resolved["/etc/hosts"] = .success(("/private/etc/hosts", .file))
    #expect(await follow(host, path: "/etc/hosts", root: "/etc", isLink: false) == .open)
  }

  @Test func aLinkLoopSaysSo() async {
    let host = Host()
    host.resolved["/work/loop"] = .failure(.readFailure(.invalidPath))
    #expect(await follow(host, path: "/work/loop") == .reject("the link loops on the SSH host"))
  }

  @Test func aLinkWhoseContextWentAwayOpensNothing() async {
    for error in [SSHRemoteFilesError.staleContext, .cancelled] {
      let host = Host()
      host.resolved["/work/link"] = .failure(error)
      #expect(await follow(host, path: "/work/link") == .abandoned)
    }
  }
}
