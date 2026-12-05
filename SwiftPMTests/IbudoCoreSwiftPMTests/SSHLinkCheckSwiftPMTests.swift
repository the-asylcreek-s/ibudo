import Foundation
import IbudoCore
import Testing

@Suite("SSHLinkCheck")
struct SSHLinkCheckSwiftPMTests {
  /// Answers stat and resolve from tables and records what was asked.
  final class Host: @unchecked Sendable {
    var stats: [String: Result<SSHRemoteFileKind, SSHRemoteFilesError>] = [:]
    var resolved: [String: Result<(String, SSHRemoteFileKind), SSHRemoteFilesError>] = [:]
    /// The stat answers only once the resolve has been asked, as when both are in flight.
    var statWaitsForResolve = false
    private(set) var resolveWasAskedBeforeTheStatAnswered = false
    private let lock = NSLock()
    private var asked: [SSHRemoteFilesMethod] = []
    var methods: Set<SSHRemoteFilesMethod> { lock.withLock { Set(asked) } }

    func read(_ request: SSHRemoteFilesRequest) async throws -> SSHRemoteFilesResponse {
      lock.withLock { asked.append(request.method) }
      switch request.method {
      case .stat:
        if statWaitsForResolve {
          for _ in 0..<200 where !methods.contains(.resolve) { try await Task.sleep(for: .milliseconds(5)) }
          resolveWasAskedBeforeTheStatAnswered = methods.contains(.resolve)
        }
        return .stat(.init(kind: try (stats[request.path] ?? .success(.file)).get(), size: 1))
      case .resolve:
        let (path, kind) = try (resolved[request.path] ?? .failure(.unavailable)).get()
        return .resolve(path: path, kind: kind)
      default:
        throw SSHRemoteFilesError.helperFailure
      }
    }
  }

  private func inspect(
    _ host: Host, path: String, root: String = "/work", sessionRoot: String = "/work"
  ) async -> SSHLinkCheck {
    await SSHLinkCheck.inspect(
      path: path, root: root, sessionRoot: sessionRoot, until: .now + .seconds(30),
      read: { try await host.read($0) })
  }

  @Test func aRegularFileOpensAsWritten() async {
    let host = Host()
    host.resolved["/work/a.txt"] = .success(("/private/work/a.txt", .file))  // A folder reached through a link.
    #expect(await inspect(host, path: "/work/a.txt") == .open)
  }

  @Test func aLinkCostsOneRoundTripBecauseStatAndResolveGoOutTogether() async {
    let host = Host()
    host.statWaitsForResolve = true
    host.stats["/work/link"] = .success(.symlink)
    host.resolved["/work/link"] = .success(("/work/real.txt", .file))
    #expect(await inspect(host, path: "/work/link") == .follow(path: "/work/real.txt", root: "/work"))
    #expect(host.methods == [.stat, .resolve])
    #expect(host.resolveWasAskedBeforeTheStatAnswered)
  }

  @Test func aLinkInsideTheRootOpensAtItsTargetInTheSameRoot() async {
    let host = Host()
    host.stats["/work/link"] = .success(.symlink)
    host.resolved["/work/link"] = .success(("/work/src/real.txt", .file))
    #expect(await inspect(host, path: "/work/link") == .follow(path: "/work/src/real.txt", root: "/work"))
  }

  @Test func aLinkLeavingTheRootOpensRootedAtItsTargetsFolder() async {
    let host = Host()
    host.stats["/work/link"] = .success(.symlink)
    host.resolved["/work/link"] = .success(("/nix/store/abc/conf", .file))
    #expect(await inspect(host, path: "/work/link") == .follow(path: "/nix/store/abc/conf", root: "/nix/store/abc"))
  }

  @Test func aParentFolderLinkLeavingTheRootIsFollowedToo() async {
    let host = Host()
    host.stats["/work/dir/a.txt"] = .failure(.readFailure(.invalidPath))
    host.resolved["/work/dir/a.txt"] = .success(("/srv/a.txt", .file))
    #expect(await inspect(host, path: "/work/dir/a.txt") == .follow(path: "/srv/a.txt", root: "/srv"))
  }

  @Test func aPathOutsideTheSessionRootIsResolvedWithoutAStat() async {
    let host = Host()
    host.resolved["/etc/alternatives/editor"] = .success(("/usr/bin/vim", .file))
    let check = await inspect(host, path: "/etc/alternatives/editor", root: "/etc/alternatives")
    #expect(check == .follow(path: "/usr/bin/vim", root: "/usr/bin"))
    #expect(host.methods == [.resolve])  // Nothing to stat: the path is outside the session root.
  }

  @Test func aPlainFileOutsideTheSessionRootOpensAsWritten() async {
    let host = Host()
    host.resolved["/etc/hosts"] = .success(("/etc/hosts", .file))
    #expect(await inspect(host, path: "/etc/hosts", root: "/etc") == .open)
  }

  @Test func linksToFoldersAndDanglingLinksAreRefused() async {
    let host = Host()
    host.stats["/work/dirlink"] = .success(.symlink)
    host.resolved["/work/dirlink"] = .success(("/srv/folder", .directory))
    host.stats["/work/gone"] = .success(.symlink)
    host.resolved["/work/gone"] = .failure(.readFailure(.notFound))
    host.stats["/work/loop"] = .success(.symlink)
    host.resolved["/work/loop"] = .failure(.readFailure(.invalidPath))
    host.stats["/work/pipe"] = .success(.symlink)
    host.resolved["/work/pipe"] = .success(("/srv/pipe", .other))
    for name in ["dirlink", "gone", "loop", "pipe"] {
      guard case .reject = await inspect(host, path: "/work/" + name) else {
        Issue.record("\(name) was not refused")
        continue
      }
    }
  }

  @Test func foldersAndMissingPathsAreRefused() async {
    let host = Host()
    host.stats["/work/dir"] = .success(.directory)
    host.stats["/work/none"] = .failure(.readFailure(.notFound))
    for name in ["dir", "none"] {
      guard case .reject = await inspect(host, path: "/work/" + name) else {
        Issue.record("\(name) was not refused")
        continue
      }
    }
  }

  @Test func anOldHelperRefusesALinkItCannotResolveButLetsOtherPathsThrough() async {
    let host = Host()
    host.stats["/work/link"] = .success(.symlink)
    host.resolved["/work/link"] = .failure(.unavailable)
    guard case .reject = await inspect(host, path: "/work/link") else {
      Issue.record("a link the old helper cannot resolve was not refused")
      return
    }
    // Not known to be a link: an unreachable resolve changes nothing about the open.
    host.resolved["/etc/x"] = .failure(.unavailable)
    #expect(await inspect(host, path: "/etc/x", root: "/etc") == .open)
  }

  @Test func aStatThatCannotBeAnsweredLetsTheOpenGoOn() async {
    let host = Host()
    host.stats["/work/a"] = .failure(.deadline)
    #expect(await inspect(host, path: "/work/a") == .open)
  }

  // `fs.resolve` answers with every link followed, the folder itself included, so the target is
  // judged against the resolved root and kept in terms of the root as written.

  @Test func aLinkInAFolderReachedThroughALinkIsNotReRooted() async {
    let host = Host()
    host.resolved["/tmp/proj"] = .success(("/private/tmp/proj", .directory))
    host.stats["/tmp/proj/link"] = .success(.symlink)
    host.resolved["/tmp/proj/link"] = .success(("/private/tmp/proj/src/target.txt", .file))
    let check = await inspect(host, path: "/tmp/proj/link", root: "/tmp/proj", sessionRoot: "/tmp/proj")
    #expect(check == .follow(path: "/tmp/proj/src/target.txt", root: "/tmp/proj"))
  }

  @Test func aLinkLeavingAFolderReachedThroughALinkIsRootedAtItsTarget() async {
    let host = Host()
    host.resolved["/tmp/proj"] = .success(("/private/tmp/proj", .directory))
    host.stats["/tmp/proj/conf"] = .success(.symlink)
    host.resolved["/tmp/proj/conf"] = .success(("/nix/store/abc/conf", .file))
    let check = await inspect(host, path: "/tmp/proj/conf", root: "/tmp/proj", sessionRoot: "/tmp/proj")
    #expect(check == .follow(path: "/nix/store/abc/conf", root: "/nix/store/abc"))
  }

  @Test func aPlainFileOutsideTheSessionRootKeepsItsPathWhenTheHostResolvesItElsewhere() async {
    let host = Host()
    host.resolved["/etc"] = .success(("/private/etc", .directory))
    host.resolved["/etc/hosts"] = .success(("/private/etc/hosts", .file))
    #expect(await inspect(host, path: "/etc/hosts", root: "/etc") == .open)
  }

  @Test func aLinkOutsideTheSessionRootStaysInItsOwnFolderWhenThatFolderIsALink() async {
    let host = Host()
    host.resolved["/tmp/x"] = .success(("/private/tmp/x", .directory))
    host.resolved["/tmp/x/link"] = .success(("/private/tmp/x/real.txt", .file))
    let check = await inspect(host, path: "/tmp/x/link", root: "/tmp/x")
    #expect(check == .follow(path: "/tmp/x/real.txt", root: "/tmp/x"))
  }

  @Test func aTreeLinkIsJudgedAgainstTheResolvedTreeRoot() async {
    let host = Host()
    host.resolved["/tmp/proj"] = .success(("/private/tmp/proj", .directory))
    host.resolved["/tmp/proj/link"] = .success(("/private/tmp/proj/real.md", .file))
    let check = await SSHLinkCheck.follow(
      path: "/tmp/proj/link", root: "/tmp/proj", sessionRoot: "/tmp/proj", isLink: true,
      read: { try await host.read($0) })
    #expect(check == .follow(path: "/tmp/proj/real.md", root: "/tmp/proj"))
  }

  @Test func aLinkLoopSaysSo() async {
    let host = Host()
    host.stats["/work/loop"] = .success(.symlink)
    host.resolved["/work/loop"] = .failure(.readFailure(.invalidPath))
    #expect(await inspect(host, path: "/work/loop") == .reject("the link loops on the SSH host"))
  }

  @Test func aLinkWhoseContextWentAwayOpensNothing() async {
    for error in [SSHRemoteFilesError.staleContext, .cancelled] {
      let host = Host()
      host.stats["/work/link"] = .success(.symlink)
      host.resolved["/work/link"] = .failure(error)
      #expect(await inspect(host, path: "/work/link") == .abandoned)
      let tree = await SSHLinkCheck.follow(
        path: "/work/link", root: "/work", sessionRoot: "/work", isLink: true,
        read: { try await host.read($0) })
      #expect(tree == .abandoned)
    }
  }

  @Test func aHostThatAnswersInTimeIsHeard() async {
    let host = Host()
    host.stats["/work/link"] = .success(.symlink)
    host.resolved["/work/link"] = .success(("/srv/real.txt", .file))
    let check = await SSHLinkCheck.inspect(
      path: "/work/link", root: "/work", sessionRoot: "/work", until: .now + .seconds(30),
      read: { try await host.read($0) })
    #expect(check == .follow(path: "/srv/real.txt", root: "/srv"))
  }

  @Test func aHostThatIsNotAnsweringChangesNothingAboutTheOpenOnceTheDeadlinePasses() async {
    let started = ContinuousClock.now
    let check = await SSHLinkCheck.inspect(
      path: "/work/link", root: "/work", sessionRoot: "/work", until: .now + .milliseconds(100),
      read: { _ in
        // Ignores cancellation, like a read waiting on a dead connection.
        await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
        throw SSHRemoteFilesError.helperFailure
      })
    #expect(check == .open)
    #expect(ContinuousClock.now - started < .seconds(5))
  }

  @Test func followResolvesOnlyWhenAskedAndKeepsTheTreeRoot() async {
    let host = Host()
    host.resolved["/work/link"] = .success(("/work/real.md", .file))
    let check = await SSHLinkCheck.follow(
      path: "/work/link", root: "/work", sessionRoot: "/work", isLink: true,
      read: { try await host.read($0) })
    #expect(check == .follow(path: "/work/real.md", root: "/work"))
    #expect(host.methods == [.resolve])
  }
}
