import XCTest

@testable import IbudoCore

final class ModuleBoundaryDescriptorTests: XCTestCase {
  func testInitialModulesAreSmallAndOrdered() {
    XCTAssertEqual(
      ModuleBoundaryDescriptor.initialModules.map(\.id),
      [.core, .appShell, .diagnostics, .app]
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

  func testAppBoundaryAllowsDiagnosticsDependency() {
    let app = ModuleBoundaryDescriptor.initialModules.first { $0.id == .app }

    XCTAssertEqual(
      app?.allowedDependencies.map(\.rawValue),
      [
        "IbudoCore",
        "IbudoAppShell",
        "IbudoCommands",
        "IbudoStorage",
        "IbudoDiagnostics",
        "SwiftUI",
        "AppKit",
      ]
    )
  }

  func testFutureSubsystemTargetsAreDocumentedButNotInitial() {
    XCTAssertEqual(
      ModuleBoundaryDescriptor.futureModules.map(\.id),
      [
        .commands,
        .storage,
        .paneRuntime,
        .terminalRuntime,
        .services,
        .browserRuntime,
        .webAssets,
      ]
    )
  }

  func testDiagnosticsBoundaryDoesNotImportRuntimeOrStorageLayers() {
    let diagnostics = ModuleBoundaryDescriptor.initialModules.first { $0.id == .diagnostics }

    XCTAssertEqual(diagnostics?.allowedDependencies, [.core])
    XCTAssertEqual(
      diagnostics?.forbiddenDependencies,
      [
        .appShell,
        .commands,
        .storage,
        .swiftUI,
        .appKit,
        .sqlite,
        .webKit,
        .libghostty,
        .externalProcess
      ]
    )
  }
}
