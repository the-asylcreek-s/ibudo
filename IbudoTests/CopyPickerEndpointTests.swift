import Foundation
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class CopyPickerEndpointTests: XCTestCase {
  private let first = UploadPickerEndpoint.remote(PaneContentID("first"))
  private let second = UploadPickerEndpoint.remote(PaneContentID("second"))
  private let file = UploadPickerEntry(path: "/source/a", name: "a", isDirectory: false, size: 7)

  func testAllDirectionsFreezeBothEndpointsAndPrepareOnlyOnceAcrossRetry() async {
    for (source, target) in [
      (UploadPickerEndpoint.local, first), (first, .local), (first, second), (first, first),
    ] {
      var captures: [(UploadPickerEndpoint, UploadPickerEndpoint, String, [String])] = []
      var observations: [UploadPickerObservation] = []
      var fail = true
      let model = UploadPickerModel(
        originWindowID: nil, endpoints: endpoints, home: { _, _ in "/home" },
        list: { _, _, _ in .init([]) },
        prepare: { source, target, path, entries in
          captures.append((source, target, path, entries.map(\.path)))
          return [:]
        },
        transfer: { file, path, _, _, _, _ in
          if fail { throw SSHFileUploadError.writeFailed }
          return SSHFileUploadResult(
            outcome: .uploaded, basename: file.name,
            path: path + "/" + file.name, bytes: file.size)
        })
      model.source.endpoint = source
      model.source.root = "/source"
      model.target.endpoint = target
      model.target.root = "/destination"
      model.target.folder = "/destination"
      model.target.children["/destination"] = []
      model.selected = [file.path: file]
      model.observation = { observations.append($0) }
      XCTAssertTrue(model.canUpload)
      model.upload()
      await finish(model)
      XCTAssertEqual(model.retryable.count, 1)
      fail = false
      model.source.endpoint = .local
      model.target.endpoint = .local
      model.target.folder = "/other"
      model.retryFailed()
      await finish(model)
      XCTAssertEqual(captures.count, 1)
      XCTAssertEqual(captures.first?.0, source)
      XCTAssertEqual(captures.first?.1, target)
      XCTAssertEqual(captures.first?.2, "/destination")
      XCTAssertEqual(captures.first?.3, [file.path])
      XCTAssertEqual(model.results.first?.result?.path, "/destination/a")
      XCTAssertTrue(
        observations.allSatisfy {
          $0.sourceEndpoint.endpoint == source && $0.destinationEndpoint.endpoint == target
        })
      XCTAssertTrue(observations.allSatisfy { $0.destinationEndpoint.path == "/destination" })
      XCTAssertTrue(
        observations.filter { $0.basename != nil }.allSatisfy {
          $0.sourceEndpoint.path == file.path
        })
    }
  }

  func testLocalToLocalIsDisabledAndDestinationChangeKeepsSourceSelection() async {
    let model = makeModel()
    model.target.folder = "/local"
    model.target.children["/local"] = []
    model.selected = [file.path: file]
    XCTAssertNotNil(model.pairDisabledReason)
    XCTAssertFalse(model.canUpload)
    model.chooseDestination(first)
    await settle()
    XCTAssertEqual(model.selected.keys.sorted(), [file.path])
    XCTAssertTrue(model.canUpload)
    model.chooseDestination(.local)
    XCTAssertTrue(model.target.children.isEmpty)
    XCTAssertEqual(model.selected.count, 1)
    XCTAssertFalse(model.canUpload)
  }

  func testSourceChangeClearsSelectionAnchorAndDiscardsLateHomeAndListing() async {
    var oldHome: CheckedContinuation<String, Never>?
    var oldListing: CheckedContinuation<[UploadPickerEntry], Never>?
    var resets = 0
    let model = UploadPickerModel(
      originWindowID: nil, endpoints: endpoints,
      home: { _, endpoint in
        if endpoint == self.first { return await withCheckedContinuation { oldHome = $0 } }
        return "/new"
      },
      list: { _, endpoint, _ in
        if endpoint == .local { return .init(await withCheckedContinuation { oldListing = $0 }) }
        return .init([])
      }, resetSources: { resets += 1 },
      transfer: { _, _, _, _, _, _ in throw SSHFileUploadError.protocolFailure })
    model.source.load("/old")
    await settle()
    model.select(file, visible: [file], command: false, shift: false)
    model.chooseSource(first)
    await settle()
    XCTAssertTrue(model.selected.isEmpty)
    model.chooseSource(second)
    await settle()
    oldHome?.resume(returning: "/stale-home")
    oldListing?.resume(returning: [file])
    await settle()
    XCTAssertEqual(model.source.endpoint, second)
    XCTAssertEqual(model.source.root, "/new")
    XCTAssertNil(model.source.children["/old"])
    XCTAssertNil(model.source.children["/stale-home"])
    XCTAssertEqual(resets, 2)
    let last = UploadPickerEntry(path: "/source/z", name: "z", isDirectory: false, size: 9)
    model.select(last, visible: [file, last], command: false, shift: true)
    XCTAssertEqual(model.selected.keys.sorted(), [last.path])
  }

  func testSuccessfulRemoteToLocalRefreshesDestinationAndCopyMoreResetsCaptures() async {
    var listed: [(UploadPickerEndpoint, String)] = []
    var resets = 0
    var captures = 0
    let model = UploadPickerModel(
      originWindowID: nil, endpoints: endpoints, home: { _, _ in "/source" },
      list: { _, endpoint, path in
        listed.append((endpoint, path))
        return .init([self.file])
      },
      resetSources: { resets += 1 },
      prepare: { _, _, _, _ in
        captures += 1
        return [:]
      },
      transfer: { file, path, _, _, _, _ in
        SSHFileUploadResult(
          outcome: .uploaded, basename: file.name, path: path + "/a", bytes: file.size)
      })
    model.source.endpoint = first
    model.source.root = "/source"
    model.source.filters.showHiddenDotfiles = true
    model.target.folder = "/local"
    model.target.children["/local"] = []
    model.selected = [file.path: file]
    model.upload()
    await finish(model)
    await settle()
    XCTAssertTrue(listed.contains { $0.0 == .local && $0.1 == "/local" })
    let batch = model.batchID
    await model.uploadMore()
    XCTAssertEqual(resets, 1)
    XCTAssertEqual(captures, 1)
    XCTAssertNotEqual(batch, model.batchID)
    XCTAssertEqual(model.source.endpoint, first)
    XCTAssertTrue(model.source.filters.showHiddenDotfiles)
    XCTAssertEqual(model.target.folder, "/local")
    model.selected = [file.path: file]
    model.upload()
    await finish(model)
    XCTAssertEqual(captures, 2)
  }

  func testSameSessionDelayedHomeAndListingsRemainOwnedByTheirSide() async {
    var sourceHome: CheckedContinuation<String, Never>?
    var sourceListing: CheckedContinuation<[UploadPickerEntry], Never>?
    var homes: [UploadPickerSide] = []
    let model = UploadPickerModel(
      originWindowID: nil, endpoints: endpoints,
      home: { side, _ in
        homes.append(side)
        if side == .source { return await withCheckedContinuation { sourceHome = $0 } }
        return "/destination"
      },
      list: { side, _, _ in
        if side == .source { return .init(await withCheckedContinuation { sourceListing = $0 }) }
        return .init([])
      }, transfer: { _, _, _, _, _, _ in throw SSHFileUploadError.protocolFailure })
    model.chooseSource(first)
    await settle()
    model.chooseDestination(first)
    await settle()
    XCTAssertEqual(model.target.root, "/destination")
    XCTAssertNotNil(model.target.children["/destination"])
    XCTAssertEqual(model.source.root, "")
    sourceHome?.resume(returning: "/source")
    await settle()
    XCTAssertEqual(model.source.root, "/source")
    XCTAssertEqual(model.target.root, "/destination")
    model.chooseDestination(second, initialFolder: "/other")
    await settle()
    sourceListing?.resume(returning: [file])
    await settle()
    XCTAssertEqual(model.source.children["/source"]?.map(\.path), [file.path])
    XCTAssertEqual(model.source.endpoint, first)
    XCTAssertEqual(model.target.endpoint, second)
    XCTAssertNil(model.target.children["/source"])
    XCTAssertEqual(model.target.root, "/other")
    XCTAssertEqual(homes, [.source, .destination, .destination])
  }

  private var endpoints: CopyPickerEndpoints {
    CopyPickerEndpoints([
      .init(id: .local, label: "This Mac"), .init(id: first, label: "First"),
      .init(id: second, label: "Second"),
    ])
  }

  private func makeModel() -> UploadPickerModel {
    UploadPickerModel(
      originWindowID: nil, endpoints: endpoints, home: { _, _ in "/home" },
      list: { _, _, _ in .init([]) },
      transfer: { _, _, _, _, _, _ in throw SSHFileUploadError.protocolFailure })
  }
  private func settle() async { for _ in 0..<100 { await Task.yield() } }
  private func finish(_ model: UploadPickerModel) async {
    for _ in 0..<1000 where model.running { await Task.yield() }
    XCTAssertFalse(model.running)
  }
}
