import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

extension GitPanelViewTests {
  func testAvatarIdentityIgnoresRefreshPresentationButTracksAuthority() {
    let original = historyStashContext()
    func refreshed(generation: Int) -> GitFocusedRepoContext {
      GitFocusedRepoContext(workspaceID: original.workspaceID, workspaceTabID: original.workspaceTabID,
        sourcePaneContentID: original.sourcePaneContentID, sourcePaneTitle: "New title", sourcePaneIndex: 5,
        localCWD: original.localCWD, cwdSource: original.cwdSource,
        terminalProviderGeneration: original.terminalProviderGeneration, repositoryID: original.repositoryID,
        repoRoot: original.repoRoot, snapshot: nil, resolvedAt: Date(), requestID: GitRequestID("new-refresh"),
        contextGeneration: generation)
    }
    let sources: [GitAuthorAvatarSource] = [.commit(String(repeating: "a", count: 40))]
    let request = GitPanelAvatarRequest(context: original, sources: sources)
    XCTAssertEqual(request, GitPanelAvatarRequest(context: refreshed(generation: original.contextGeneration), sources: sources))
    XCTAssertNotEqual(request, GitPanelAvatarRequest(context: refreshed(generation: original.contextGeneration + 1), sources: sources))
    XCTAssertNotEqual(request, GitPanelAvatarRequest(context: original, sources: []))
  }

  func testAuthorPhotosPreferenceAppliesToAnOpenPanel() async throws {
    let preference = GitAuthorPhotosPreference.shared
    let original = preference.showsAuthorPhotos
    defer { preference.apply(showsAuthorPhotos: original) }
    preference.apply(showsAuthorPhotos: false)
    let context = historyStashContext(
      latestCommit: GitHistoryEntry(
        objectID: try GitObjectID(String(repeating: "a", count: 40)),
        authorName: "Author", subject: "Latest commit"))
    var loads = 0
    let view = GitPanelView(
      model: GitPanelModel(state: .resolved(context)),
      dispatch: { .succeeded(ActionDispatchReceipt(actionID: $0.id)) },
      diffContext: context
    )
    .environment(
      \.gitAuthorAvatarProvider,
      GitAuthorAvatarProvider { _, _ in
        loads += 1
        return .empty
      })
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 480), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: view)
    defer { window.close() }
    window.contentView?.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(loads, 0)

    preference.apply(showsAuthorPhotos: true)
    for _ in 0..<400 where loads == 0 { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertEqual(loads, 1)
  }

  func testLatestCommitRequestUsesCapturedTargetWithoutLoadingHistory() throws {
    let commit = GitHistoryEntry(objectID: try GitObjectID(String(repeating: "a", count: 40)),
      authorName: "Author", subject: "Latest commit")
    let state = GitFocusedRepoPanelState.resolved(historyStashContext(latestCommit: commit))
    let model = GitPanelModel(state: state,
      transient: GitPanelTransientState(latestCommitTargetID: "latest-target"))
    XCTAssertEqual(model.selectedTab, .diff)
    XCTAssertTrue(model.historyRows.isEmpty)
    XCTAssertEqual(model.latestCommitRequest,
      ActionRequest(id: "git.open_commit_diff", payload: ["target_id": .string("latest-target")]))
    XCTAssertTrue(model.visibleActionIDs.contains("git.open_commit_diff"))
    XCTAssertNil(GitPanelModel(state: state).latestCommitRequest)
    XCTAssertNil(GitPanelModel(state: state,
      transient: GitPanelTransientState(isRetargeting: true, latestCommitTargetID: "latest-target"))
      .latestCommitRequest)
  }

  func testHistoryAndStashRowsPreserveOrderMetadataAndOpaqueTargets() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let model = GitPanelModel(
      state: .resolved(
        historyStashContext(
          history: [
            GitHistoryEntry(
              objectID: try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
              shortHash: "aaaaaaa",
              authorName: "Ada",
              authorEmail: "ada@example.test",
              authoredAt: now.addingTimeInterval(-3_600),
              subject: "First commit"
            ),
            GitHistoryEntry(
              objectID: try GitObjectID("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"),
              shortHash: "bbbbbbb",
              authorName: "Ben",
              authoredAt: now,
              subject: "Second commit"
            ),
            GitHistoryEntry(
              objectID: try GitObjectID("1212121212121212121212121212121212121212"),
              shortHash: "1212121",
              authorName: "Cy",
              subject: "Third commit"
            ),
            GitHistoryEntry(
              objectID: try GitObjectID("3434343434343434343434343434343434343434"),
              shortHash: "3434343",
              authorName: "Dee",
              subject: "Fourth commit"
            ),
          ],
          stashes: [
            GitStashEntry(
              ref: "stash@{0}",
              index: 0,
              objectID: try GitObjectID("cccccccccccccccccccccccccccccccccccccccc"),
              subject: "Newest stash",
              branchName: "main",
              createdAt: now.addingTimeInterval(-120)
            ),
            GitStashEntry(
              ref: "stash@{1}",
              index: 1,
              objectID: try GitObjectID("dddddddddddddddddddddddddddddddddddddddd"),
              subject: "Older stash"
            ),
          ]
        )
      ),
      transient: GitPanelTransientState(
        selectedTab: .history,
        historyTargetIDs: [
          "commit-target-1",
          "commit-target-2",
          "commit-target-3",
          "commit-target-4",
        ],
        stashTargetIDs: ["stash-target-1", "stash-target-2"]
      ),
      now: now
    )

    XCTAssertEqual(
      model.historyRows.map(\.subject),
      ["First commit", "Second commit", "Third commit", "Fourth commit"]
    )
    XCTAssertEqual(model.historyRows.map(\.author), ["Ada", "Ben", "Cy", "Dee"])
    XCTAssertEqual(model.historyRows.first?.authorEmail, "ada@example.test")
    XCTAssertEqual(model.historyRows.first?.commitID, String(repeating: "a", count: 40))
    XCTAssertEqual(
      model.historyRows.map(\.relativeTime), ["1 hour ago", "just now", nil, nil])
    XCTAssertNotNil(model.historyRows.first?.absoluteTime)
    XCTAssertEqual(model.stashRows.map(\.selector), ["stash@{0}", "stash@{1}"])
    XCTAssertEqual(model.stashRows.first?.branch, "main")
    XCTAssertEqual(
      model.request(for: try XCTUnwrap(model.historyRows.first)),
      ActionRequest(
        id: "git.open_commit_diff",
        payload: ["target_id": .string("commit-target-1")]
      )
    )
    XCTAssertEqual(
      model.request(for: try XCTUnwrap(model.historyRows.last)),
      ActionRequest(
        id: "git.open_commit_diff",
        payload: ["target_id": .string("commit-target-4")]
      )
    )
    XCTAssertEqual(
      model.request(
        for: try XCTUnwrap(model.stashRows.last),
        actionID: "git.open_stash_diff"
      ),
      ActionRequest(
        id: "git.open_stash_diff",
        payload: ["target_id": .string("stash-target-2")]
      )
    )
  }

  func testStashMutationRequestsAndCreateRequestCarryOnlyClosedTargets() throws {
    let model = GitPanelModel(
      state: .resolved(
        historyStashContext(
          stashes: [
            GitStashEntry(
              ref: "stash@{0}",
              index: 0,
              objectID: try GitObjectID("eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"),
              subject: "Work"
            )
          ]
        )
      ),
      transient: GitPanelTransientState(
        selectedTab: .history,
        stashTargetIDs: ["opaque-stash-target"]
      )
    )
    let stash = try XCTUnwrap(model.stashRows.first)

    XCTAssertEqual(
      model.request(for: stash, actionID: "git.apply_stash"),
      ActionRequest(
        id: "git.apply_stash",
        payload: ["target_id": .string("opaque-stash-target")]
      )
    )
    XCTAssertEqual(
      model.request(for: stash, actionID: "git.pop_stash"),
      ActionRequest(
        id: "git.pop_stash",
        payload: ["target_id": .string("opaque-stash-target")]
      )
    )
    XCTAssertEqual(
      model.request(for: stash, actionID: "git.drop_stash"),
      ActionRequest(
        id: "git.drop_stash",
        payload: ["target_id": .string("opaque-stash-target")]
      )
    )
    XCTAssertEqual(
      model.createStashRequest(target: .includeUntracked, message: "  Save work  "),
      ActionRequest(
        id: "git.create_stash",
        payload: [
          "target": .string(GitStashCreateTarget.includeUntracked.rawValue),
          "message": .string("Save work"),
        ]
      )
    )
    XCTAssertEqual(
      model.createStashRequest(target: .tracked, message: " \n "),
      ActionRequest(
        id: "git.create_stash",
        payload: ["target": .string(GitStashCreateTarget.tracked.rawValue)]
      )
    )
    XCTAssertEqual(model.createStashOptions.count, 5)
  }

  func testPendingStashMutationDisablesMutationsButKeepsReadOnlyOpens() throws {
    let model = GitPanelModel(
      state: .resolved(
        historyStashContext(
          stashes: [
            GitStashEntry(
              ref: "stash@{0}",
              index: 0,
              objectID: try GitObjectID("ffffffffffffffffffffffffffffffffffffffff"),
              subject: "Work"
            )
          ]
        )
      ),
      transient: GitPanelTransientState(
        selectedTab: .history,
        stashTargetIDs: ["opaque-stash-target"],
        isStashOperationPending: true
      )
    )
    let stash = try XCTUnwrap(model.stashRows.first)

    XCTAssertNotNil(model.request(for: stash, actionID: "git.open_stash_diff"))
    XCTAssertNil(model.request(for: stash, actionID: "git.apply_stash"))
    XCTAssertNil(model.createStashRequest(target: .tracked, message: nil))
    XCTAssertEqual(model.stashPendingMessage, "Stash operation in progress…")
  }

  func testStashInlineNotificationIsActionSpecificAndRetainedRowsStayVisible() throws {
    let model = GitPanelModel(
      state: .resolved(
        historyStashContext(
          stashes: [
            GitStashEntry(
              ref: "stash@{0}",
              index: 0,
              objectID: try GitObjectID("1111111111111111111111111111111111111111"),
              subject: "Cached stash"
            )
          ]
        )
      ),
      transient: GitPanelTransientState(
        stashInlineNotification: GitPanelInlineFailure(
          actionID: "git.pop_stash",
          message: "Stash was not popped",
          recovery:
            "The repository changed before Git could start. Review the current changes and try again."
        ),
        selectedTab: .history,
        stashRefreshPhase: .revalidating,
        stashTargetIDs: ["opaque-stash-target"]
      )
    )

    XCTAssertEqual(model.stashRows.map(\.subject), ["Cached stash"])
    XCTAssertEqual(model.stashRefreshMessage, "Refreshing stashes…")
    XCTAssertEqual(model.stashInlineFailure?.message, "Stash was not popped")
    XCTAssertNil(model.generalInlineFailure)
  }

  func testStashPickerStateGatesActionsAndHostedViewRenders() {
    let options = GitStashCreateTarget.allCases.map { target in
      GitPanelStashCreateOption(
        target: target,
        title: target.rawValue,
        availability: target == .staged ? .unavailable(.noEligibleChanges) : .available
      )
    }
    let state = GitStashCreatePickerState()
    state.prepare(options: options)
    var submissions: [(GitStashCreateTarget, String?)] = []
    var cancelCount = 0
    let picker = GitStashCreatePicker(
      options: options,
      isPending: false,
      state: state,
      submit: { submissions.append(($0, $1)) },
      cancel: { cancelCount += 1 }
    )
    let host = NSHostingView(rootView: picker)
    host.frame = NSRect(x: 0, y: 0, width: 420, height: 420)
    host.layoutSubtreeIfNeeded()

    XCTAssertTrue(host.rootView.renderedOptionTitles.contains("staged — Unavailable"))
    assertRenderedSurface(host)
    XCTAssertFalse(state.select(.staged, options: options))
    XCTAssertNotEqual(state.selectedTarget, .staged)
    host.rootView.cancel()
    XCTAssertEqual(cancelCount, 1)
    XCTAssertTrue(submissions.isEmpty)

    XCTAssertTrue(state.select(.includeUntracked, options: options))
    state.message = "Save work"
    state.submit(options: options) { submissions.append(($0, $1)) }
    state.submit(options: options) { submissions.append(($0, $1)) }
    XCTAssertEqual(submissions.count, 1)
    XCTAssertEqual(submissions.first?.0, .includeUntracked)
    XCTAssertEqual(submissions.first?.1, "Save work")

    state.prepare(ownerID: "tab-2|/repo", options: options)
    XCTAssertEqual(state.selectedTarget, .tracked)
    XCTAssertEqual(state.message, "")
    XCTAssertFalse(state.hasSubmitted)
  }

  private func historyStashContext(
    history: [GitHistoryEntry] = [],
    latestCommit: GitHistoryEntry? = nil,
    stashes: [GitStashEntry] = []
  ) -> GitFocusedRepoContext {
    GitFocusedRepoContext(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1",
      sourcePaneTitle: "Terminal",
      sourcePaneIndex: 1,
      localCWD: "/repo",
      cwdSource: .shellReported,
      terminalProviderGeneration: 1,
      repositoryID: GitRepositoryID(root: "/repo"),
      repoRoot: "/repo",
      pathKind: .directory,
      snapshot: GitRepositorySnapshot(
        repositoryID: GitRepositoryID(root: "/repo"),
        displayName: "repo",
        branch: GitBranchSnapshot(currentName: "main", latestCommit: latestCommit),
        workingTree: GitWorkingTreeSnapshot(),
        recentHistory: history,
        stashes: stashes,
        availability: GitRepositoryAvailability(state: .available)
      ),
      resolvedAt: Date(timeIntervalSince1970: 1),
      requestID: GitRequestID("request"),
      contextGeneration: 1
    )
  }

  private func assertRenderedSurface<Content: View>(_ host: NSHostingView<Content>) {
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
      return XCTFail("Expected a bitmap representation for the hosted view")
    }
    host.cacheDisplay(in: host.bounds, to: bitmap)
    guard let data = bitmap.bitmapData else {
      return XCTFail("Expected rendered bitmap data")
    }
    let byteCount = bitmap.bytesPerRow * bitmap.pixelsHigh
    XCTAssertGreaterThan(byteCount, 0)
    XCTAssertTrue(
      UnsafeBufferPointer(start: data, count: byteCount).contains { $0 != 0 },
      "Expected the hosted view to render non-empty pixels"
    )
  }

}
