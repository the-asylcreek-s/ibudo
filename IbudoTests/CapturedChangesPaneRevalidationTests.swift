import Foundation
import IbudoCore
import IbudoDiffRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class CapturedChangesPaneRevalidationTests: XCTestCase {
  func testRefreshRetainsAcceptedPresentationAndPublishesReplacementBeforeRendering() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(
      repoRoot: "/captured/repo",
      capturedSource: .commit(objectID: try GitObjectID(String(repeating: "a", count: 40))))
    defer { model.cancel(); harness.cancelAll() }
    model.load()
    try await harness.waitForCapturedAcquisitionCount(1)
    harness.completeNextCaptured(
      with: harness.capturedSnapshot(generation: 1, paths: ["Retained.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    let session = try XCTUnwrap(harness.sessionFactory.sessions.first)
    let identity = try XCTUnwrap(session.renderedIdentities.last)
    let retainedDocument = model.lastSafeDocument

    XCTAssertTrue(model.consumeRendererIntent(.refreshChangesPane, identity: identity))
    try await harness.waitForCapturedAcquisitionCount(2)
    XCTAssertEqual(model.presentationState, .ready)
    XCTAssertTrue(model.canRefresh)
    XCTAssertTrue(model.ownsPresentation(identity: identity))
    XCTAssertEqual(model.lastSafeDocument, retainedDocument)
    XCTAssertEqual(session.renderedIdentities.last, identity)

    session.suspendNextRender()
    harness.completeNextCaptured(
      with: harness.capturedSnapshot(generation: 1, paths: ["Replacement.swift"]))
    await session.waitUntilRenderSuspends()
    XCTAssertFalse(model.ownsPresentation(identity: identity))
    let replacementIdentity = try XCTUnwrap(model.presentedCapturedProjectionIdentity)
    XCTAssertTrue(model.ownsPresentation(identity: replacementIdentity))
    XCTAssertTrue(model.canRefresh)
    XCTAssertEqual(model.lastSafeDocument?.files.map(\.displayPath), ["Replacement.swift"])
    session.resumeSuspendedRender()
    await harness.waitUntil { model.capturedRefreshRequestID == nil }
    XCTAssertFalse(model.ownsPresentation(identity: identity))
    XCTAssertEqual(model.lastSafeDocument?.files.map(\.displayPath), ["Replacement.swift"])
  }

  func testUnchangedCapturedRefreshPreservesDocumentAndContextGeneration() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(
      repoRoot: "/captured/repo",
      capturedSource: .commit(objectID: try GitObjectID(String(repeating: "c", count: 40))))
    defer { model.cancel(); harness.cancelAll() }
    model.load()
    try await harness.waitForCapturedAcquisitionCount(1)
    harness.completeNextCaptured(
      with: harness.capturedSnapshot(generation: 1, paths: ["Retained.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    let document = model.lastSafeDocument
    let acceptedRequestID = model.requestID
    let acceptedGeneration = model.generation

    model.refresh()
    try await harness.waitForCapturedAcquisitionCount(2)
    let request = try XCTUnwrap(harness.capturedAcquisitionRequests.last)
    XCTAssertEqual(request.generation, acceptedGeneration)
    XCTAssertNotEqual(request.requestID, acceptedRequestID)
    harness.completeNextCaptured(
      with: harness.capturedSnapshot(generation: request.generation, paths: ["Retained.swift"]))
    await harness.waitUntil { model.capturedRefreshRequestID == nil }
    XCTAssertEqual(model.lastSafeDocument, document)
    XCTAssertEqual(model.generation, acceptedGeneration)
    XCTAssertEqual(model.requestID, request.requestID)
  }

  func testSupersededRefreshCannotReplaceAcceptedPresentation() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(
      repoRoot: "/captured/repo",
      capturedSource: .commit(objectID: try GitObjectID(String(repeating: "b", count: 40))))
    defer { model.cancel(); harness.cancelAll() }
    model.load()
    try await harness.waitForCapturedAcquisitionCount(1)
    harness.completeNextCaptured(
      with: harness.capturedSnapshot(generation: 1, paths: ["Retained.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    let identity = try XCTUnwrap(harness.sessionFactory.sessions.first?.renderedIdentities.last)

    model.refresh()
    try await harness.waitForCapturedAcquisitionCount(2)
    let superseded = harness.capturedSnapshot(generation: 1, paths: ["Superseded.swift"])
    XCTAssertTrue(model.consumeRendererIntent(.refreshChangesPane, identity: identity))
    try await harness.waitForCapturedAcquisitionCount(3)
    let current = try XCTUnwrap(harness.capturedAcquisitionRequests.last)
    harness.completeNextCaptured(with: superseded)
    await harness.waitUntil { harness.capturedReadOutcomes.contains { $0.result == .cancelled } }
    XCTAssertEqual(model.lastSafeDocument?.files.map(\.displayPath), ["Retained.swift"])
    XCTAssertTrue(model.ownsPresentation(identity: identity))

    let replacement = harness.capturedSnapshot(generation: current.generation, paths: ["Current.swift"])
    harness.completeNextCaptured(with: GitCapturedDiffSnapshot(
      repoRoot: current.repoRoot, requestID: current.requestID, source: current.source,
      classification: replacement.classification, document: replacement.document))
    await harness.waitUntil { model.capturedRefreshRequestID == nil }
    XCTAssertEqual(model.lastSafeDocument?.files.map(\.displayPath), ["Current.swift"])
    XCTAssertFalse(model.ownsPresentation(identity: identity))
  }
}
