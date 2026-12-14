import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapGitSSHPrivacyTests: XCTestCase {
  func testOpenDiffPaneUnavailableActivityOmitsSSHIdentityAndPathFromSQLite() async throws {
    let directory = try runtimeTemporaryDirectory()
    let databaseURL = directory.appendingPathComponent("activity.sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    defer {
      try? database.close()
      try? FileManager.default.removeItem(at: directory)
    }
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let profileID = try XCTUnwrap(UUID(uuidString: "a11ce000-0000-4000-8000-000000000004"))
    let sentinels = [
      "SSH_GIT_ACTIVITY_PATH_SENTINEL",
      "SSH_GIT_ACTIVITY_LOCAL_CWD_SENTINEL",
      "SSH_GIT_ACTIVITY_TITLE_SENTINEL",
      "SSH_GIT_ACTIVITY_HOST_SENTINEL.invalid",
      "SSH_GIT_ACTIVITY_USER_SENTINEL",
      "SSH_GIT_ACTIVITY_PROFILE_SENTINEL",
      "SSH_GIT_ACTIVITY_SESSION_SENTINEL",
      profileID.uuidString,
    ]
    let profile = try SSHProfileEditableDraft(
      displayName: sentinels[5],
      address: sentinels[3],
      username: sentinels[4]
    ).makeProfile(id: profileID, createdAt: .distantPast, updatedAt: .distantPast)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path
    )
    try replaceSelectedPane(
      in: runtime,
      withKind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        launchIdentity: try SSHPaneLaunchIdentity(profile: profile),
        reportedRemoteCWD: RemoteLocation(
          authority: sentinels[3], path: "/\(sentinels[0])", trust: .reported),
        remoteCapabilitySessionID: sentinels[6],
        titleMetadata: TerminalTitleMetadata(programTitle: sentinels[2])
      )
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let current = runtime.currentActionContext()
    let pane = try XCTUnwrap(current.selectedPane)
    let adversarialPane = PaneActionContext(
      id: pane.id,
      index: pane.index,
      kind: .sshTerminal,
      title: sentinels[2],
      localCWD: "/\(sentinels[1])",
      remoteCWD: "/\(sentinels[0])",
      resolvedTerminalContext: pane.resolvedTerminalContext
    )
    let adversarialTerminal = TerminalLikeActionContext(
      id: pane.id,
      sourcePaneTitle: sentinels[2],
      sourcePaneIndex: pane.index,
      localCWD: "/\(sentinels[1])",
      remoteCWD: "/\(sentinels[0])",
      resolvedTerminalContext: pane.resolvedTerminalContext
    )
    let context = ActionContextSnapshot(
      workspace: current.workspace,
      workspaceTab: current.workspaceTab,
      keyboardOwnerPane: adversarialPane,
      selectedPane: adversarialPane,
      deliveryTargetPane: adversarialPane,
      lastTerminalLikePane: adversarialTerminal
    )

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(ActionRequest(id: "git.open_diff_pane"), context: context),
      .unavailable(GitActionHandlers.missingResolvedRepo())
    )
    let event = try XCTUnwrap(try runtime.activityEventStore.recent(limit: 10).first?.draft)
    XCTAssertEqual(event.actionID, "git.open_diff_pane")
    XCTAssertEqual(event.context.paneKind, .sshTerminal)
    XCTAssertEqual(event.context.scopeType, .panel)
    XCTAssertNil(event.context.paneTitle)
    XCTAssertNil(event.context.cwd)
    XCTAssertNil(event.context.repoPath)
    XCTAssertNil(event.context.hostAlias)
    XCTAssertNil(event.context.remoteContext)

    let sqliteArtifacts = [databaseURL, URL(filePath: databaseURL.path + "-wal")]
      .compactMap { try? Data(contentsOf: $0) }
      .reduce(into: Data()) { $0.append($1) }
    let persistedText =
      String(decoding: sqliteArtifacts, as: UTF8.self)
      + String(describing: event)
    for sentinel in sentinels {
      XCTAssertFalse(persistedText.contains(sentinel), sentinel)
    }
  }
}
