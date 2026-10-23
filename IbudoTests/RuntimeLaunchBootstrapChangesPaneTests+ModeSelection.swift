import IbudoCore
import IbudoDiffRuntime
import IbudoServices
import XCTest

@MainActor
extension RuntimeLaunchBootstrapChangesPaneTests {
  func testModeSwitchProjectsAcceptedStatusWithoutWaitingForGit() async throws {
    for shared in [false, true] {
      let harness = ChangesPaneRuntimeHarness()
      let model = harness.makeModel(repoRoot: "/captured/repo", stagedPaths: ["One.swift"], sharedRefresh: shared)
      defer { model.cancel(); harness.cancelAll() }
      model.startRefresh(operationID: nil, trigger: .automaticRestore)
      await harness.waitForAcquisitionCount(1)
      harness.completeNext(with: harness.snapshot(generation: 1, paths: ["Two.swift"]))
      await harness.waitUntil { model.presentationState == .ready }
      if shared { model.setSharedVisibility(true) }
      var registeredDemand: GitRepositoryDemand?
      harness.sharedRefreshRuntime?.onReconcileDemands = { registeredDemand = model.sharedRefreshDemand }
      model.selectMode(.staged)
      if shared {
        guard case .changesPane(let receipt) = try XCTUnwrap(registeredDemand).source else {
          return XCTFail("Expected current Changes demand")
        }
        XCTAssertEqual(receipt.activeSourceMode, .staged)
        XCTAssertEqual(receipt.paneAcquisitionGeneration, model.generation)
      }
      XCTAssertEqual(model.context.diffMode, .staged)
      XCTAssertEqual(model.presentationState, .ready)
      XCTAssertEqual(model.lastSafeDocument?.files.map(\.displayPath), ["One.swift"])
      XCTAssertEqual(model.lastSafeDocument?.files.first?.lane, .staged)
      let action = try XCTUnwrap(model.lastSafeDocument?.fileRail?.rows.first?.unstageActionID)
      XCTAssertTrue(model.fileAction(action)?.isEligible == true)
      let identity = try modeIdentity(model)
      let support = try XCTUnwrap(model.nativeSupport(identity: identity, openPreview: { _, _, _ in nil }))
      XCTAssertEqual(support.context.requestID.rawValue, identity.requestID)
      await model.refreshTask?.value
      XCTAssertEqual(harness.refreshedRepoRoots.count, 1)
      XCTAssertEqual(harness.acquisitionRequests.count, 1)
      XCTAssertTrue(harness.sharedRefreshRuntime?.requests.isEmpty ?? true)
      XCTAssertEqual(harness.sessionFactory.sessions.first?.renderedDocuments.last?.files.first?.lane, .staged)
    }
  }

  func testRapidModeFlipsRejectOldLaneFileRead() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", stagedPaths: ["One.swift"])
    defer { model.cancel(); harness.cancelAll() }
    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["Two.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    model.selectMode(.staged)
    let oldIdentity = try modeIdentity(model)
    XCTAssertTrue(model.requestFileDiff(try RepositoryRelativePath("One.swift")))
    await harness.waitForFileAcquisitionCount(1)
    let oldTask = model.fileDiffTasks[try RepositoryRelativePath("One.swift")]
    model.selectMode(.workingTree)
    XCTAssertEqual(model.lastSafeDocument?.files.map(\.displayPath), ["Two.swift"])
    XCTAssertNil(model.nativeSupport(identity: oldIdentity, openPreview: { _, _, _ in nil }))
    harness.completeNextFile(with: harness.loadedFile(path: "One.swift"))
    await oldTask?.value
    await model.refreshTask?.value
    XCTAssertEqual(model.lastSafeDocument?.files.map(\.displayPath), ["Two.swift"])
    XCTAssertEqual(model.lastSafeDocument?.files.first?.lane, .unstaged)
    XCTAssertEqual(harness.refreshedRepoRoots.count, 1)
    XCTAssertEqual(harness.acquisitionRequests.count, 1)
  }

  func testModeSwitchDoesNotRestoreFocusFromPreviouslyVisitedLane() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", stagedPaths: ["One.swift"])
    defer { model.cancel(); harness.cancelAll() }
    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["Two.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    model.selectMode(.staged)
    await model.refreshTask?.value
    let fileID = try XCTUnwrap(model.lastSafeDocument?.files.first?.fileID)
    model.updateContext(model.context.replacingRendererRestoreState(
      ChangesPaneRendererRestoreState(values: ["focused_file": fileID])))
    model.selectMode(.workingTree)
    await model.refreshTask?.value
    model.selectMode(.staged)
    await model.refreshTask?.value
    let session = try XCTUnwrap(harness.sessionFactory.sessions.first)
    XCTAssertTrue(session.restoredHints.isEmpty, "Lane switches must not reopen persisted selections")
    XCTAssertEqual(model.lastSafeDocument?.files.first?.lane, .staged)
  }

  private func modeIdentity(_ model: ChangesPaneRuntimeModel) throws -> DiffRendererIdentity {
    let document = try XCTUnwrap(model.lastSafeDocument)
    return DiffRendererIdentity(requestID: try XCTUnwrap(model.requestID).rawValue,
      paneID: model.paneContentID.rawValue, documentID: document.documentID, generation: document.generation)
  }
}
