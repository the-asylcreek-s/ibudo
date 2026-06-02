import XCTest

@testable import IbudoCore

final class ModuleBoundaryDescriptorTests: XCTestCase {
  func testInitialModulesAreSmallAndOrdered() {
    XCTAssertEqual(
      ModuleBoundaryDescriptor.initialModules.map(\.id),
      [.core, .appShell, .app]
    )
  }

  func testCoreHasNoRuntimeDependencies() {
    let core = ModuleBoundaryDescriptor.initialModules.first { $0.id == .core }

    XCTAssertEqual(core?.allowedDependencies, [])
    XCTAssertEqual(
      core?.forbiddenDependencies,
      [.swiftUI, .appKit, .sqlite, .webKit, .libghostty, .externalProcess]
    )
  }

  func testFutureSubsystemTargetsAreDocumentedButNotInitial() {
    XCTAssertEqual(
      ModuleBoundaryDescriptor.futureModules.map(\.id),
      [
        .commands,
        .storage,
        .diagnostics,
        .paneRuntime,
        .terminalRuntime,
        .services,
        .browserRuntime,
        .webAssets
      ]
    )
  }
}
