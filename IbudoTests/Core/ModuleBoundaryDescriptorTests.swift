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

  func testAppShellBoundaryAllowsCommandRoutingDependency() {
    let appShell = ModuleBoundaryDescriptor.initialModules.first { $0.id == .appShell }
    let commands = ModuleDependencyID(rawValue: "IbudoCommands")

    XCTAssertNotNil(commands)
    XCTAssertEqual(
      appShell?.allowedDependencies.map(\.rawValue),
      ["IbudoCore", "IbudoCommands", "SwiftUI", "AppKit"]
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
        .webAssets,
      ]
    )
  }
}
