import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@MainActor
final class RuntimeLaunchBootstrapNvimTests: XCTestCase {
  static func runtime(
    fakeRPC: RecordingNvimRPCClient = RecordingNvimRPCClient(),
    postDispatchObserver: ActionPostDispatchObserver? = nil
  ) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      postDispatchObserver: postDispatchObserver,
      nvimRPCClient: fakeRPC
    )
  }

  func registerProvider(
    runtime: IbudoRuntime,
    paneID: PaneContentID,
    directory: URL,
    lastSeenAt: Date = Date(),
    staleAfter: TimeInterval = Date().addingTimeInterval(60).timeIntervalSince1970,
    supportedOpenModes: [NvimOpenFileMode] = [.currentWindow, .verticalSplit, .horizontalSplit],
    nvimCapabilities: [NvimTerminalContextCapability] = [],
    currentFilePath: String? = nil,
    bufferFilePaths: [String]? = nil
  ) {
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: directory.path,
        instanceID: "nvim-1",
        currentFilePath: currentFilePath,
        bufferFilePaths: bufferFilePaths ?? [directory.appendingPathComponent("buffer.swift").path],
        rpcAddress: "/tmp/ibudo-nvim.sock",
        supportedOpenModes: supportedOpenModes,
        nvimCapabilities: nvimCapabilities,
        lastSeenAt: lastSeenAt,
        staleAfter: staleAfter
      ),
      for: paneID
    )
  }

  static func state(_ runtime: IbudoRuntime) -> RuntimeNvimMutationState {
    let tab = runtime.workspaceTabStore.selectedTab
    return RuntimeNvimMutationState(
      focusedPaneID: tab?.focusState.selectedPaneContentID,
      paneKinds: tab?.paneContents.map(\.kind) ?? [],
      providerSnapshot: runtime.terminalContextProviderSnapshot()
    )
  }

  static func expectUnavailable(_ result: ActionDispatchResult, code: String) {
    guard case .unavailable(let unavailable) = result else {
      XCTFail("Expected unavailable, got \(result)")
      return
    }
    XCTAssertEqual(unavailable.diagnosticCode, code)
  }

  static func expectFailure(
    _ result: ActionDispatchResult,
    code: String,
    message: String? = nil
  ) {
    guard case .failed(let failure) = result else {
      XCTFail("Expected failure, got \(result)")
      return
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, code)
    if let message {
      XCTAssertEqual(failure.message, message)
    }
  }
}

struct RuntimeNvimMutationState: Equatable {
  var focusedPaneID: PaneContentID?
  var paneKinds: [PaneKind]
  var providerSnapshot: TerminalContextProviderStoreSnapshot
}

final class RecordingNvimRPCClient: NvimRPCClient, @unchecked Sendable {
  private let result: Result<Void, NvimRPCOpenFileFailure>
  private let navigationResult: Result<NvimRPCNavigationOutcome, NvimRPCNavigationFailure>
  private(set) var requests: [NvimRPCOpenFileRequest] = []
  private(set) var navigationRequests: [NvimRPCNavigationRequest] = []

  init(
    result: Result<Void, NvimRPCOpenFileFailure> = .success(()),
    navigationResult: Result<NvimRPCNavigationOutcome, NvimRPCNavigationFailure> = .success(
      .handled)
  ) {
    self.result = result
    self.navigationResult = navigationResult
  }

  func openFile(_ request: NvimRPCOpenFileRequest) -> Result<Void, NvimRPCOpenFileFailure> {
    requests.append(request)
    return result
  }

  func navigate(_ request: NvimRPCNavigationRequest)
    -> Result<NvimRPCNavigationOutcome, NvimRPCNavigationFailure>
  {
    navigationRequests.append(request)
    return navigationResult
  }
}
