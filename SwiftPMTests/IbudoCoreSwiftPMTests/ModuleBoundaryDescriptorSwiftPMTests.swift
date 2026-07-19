import IbudoCore
import Testing

@Suite("ModuleBoundaries")
struct ModuleBoundariesSwiftPMTests {
  @Test
  func initialModulesAreSmallAndOrdered() {
    #expect(
      ModuleBoundaryDescriptor.initialModules.map(\.id)
        == [.core, .appShell, .diagnostics, .app, .browserRuntime, .webAssets, .diffRuntime]
    )
  }

  @Test
  func coreHasNoRuntimeDependencies() {
    let core = ModuleBoundaryDescriptor.initialModules.first { $0.id == .core }

    #expect(core?.allowedDependencies == [])
    #expect(
      core?.forbiddenDependencies
        == [
          .webAssets, .diffRuntime, .swiftUI, .appKit, .sqlite, .webKit, .libghostty,
          .externalProcess,
        ]
    )
  }

  @Test
  func appShellBoundaryAllowsCommandRoutingDependency() {
    let appShell = ModuleBoundaryDescriptor.initialModules.first { $0.id == .appShell }
    let commands = ModuleDependencyID(rawValue: "IbudoCommands")

    #expect(commands != nil)
    #expect(
      appShell?.allowedDependencies.map(\.rawValue)
        == ["IbudoCore", "IbudoCommands", "SwiftUI", "AppKit"]
    )
  }

  @Test
  func appBoundaryAllowsDiagnosticsDependency() {
    let app = ModuleBoundaryDescriptor.initialModules.first { $0.id == .app }

    #expect(
      app?.allowedDependencies.map(\.rawValue)
        == [
          "IbudoCore",
          "IbudoAppShell",
          "IbudoCommands",
          "IbudoStorage",
          "IbudoDiagnostics",
          "IbudoPaneRuntime",
          "IbudoTerminalRuntime",
          "IbudoBrowserRuntime",
          "IbudoServices",
          "IbudoDiffRuntime",
          "IbudoWebAssets",
          "SwiftUI",
          "AppKit",
        ]
    )
  }

  @Test
  func futureSubsystemTargetsAreDocumentedButNotInitial() {
    #expect(
      ModuleBoundaryDescriptor.futureModules.map(\.id)
        == [
          .commands,
          .storage,
          .paneRuntime,
          .terminalRuntime,
          .services,
        ]
    )
  }

  @Test
  func diagnosticsBoundaryDoesNotImportRuntimeOrStorageLayers() {
    let diagnostics = ModuleBoundaryDescriptor.initialModules.first { $0.id == .diagnostics }

    #expect(diagnostics?.allowedDependencies == [.core])
    #expect(
      diagnostics?.forbiddenDependencies
        == [
          .appShell,
          .commands,
          .storage,
          .swiftUI,
          .appKit,
          .sqlite,
          .webKit,
          .libghostty,
          .externalProcess,
        ]
    )
  }

  @Test
  func paneRuntimeBoundaryStaysBelowCommandsShellAndStorage() {
    let paneRuntime = ModuleBoundaryDescriptor.futureModules.first { $0.id == .paneRuntime }

    #expect(paneRuntime?.allowedDependencies == [.core])
    #expect(paneRuntime?.forbiddenDependencies.contains(.appShell) == true)
    #expect(paneRuntime?.forbiddenDependencies.contains(.commands) == true)
    #expect(paneRuntime?.forbiddenDependencies.contains(.storage) == true)
    #expect(paneRuntime?.forbiddenDependencies.contains(.sqlite) == true)
    #expect(paneRuntime?.forbiddenDependencies.contains(.webKit) == true)
    #expect(paneRuntime?.forbiddenDependencies.contains(.externalProcess) == true)
  }

  @Test
  func storageBoundaryOwnsParsingOnly() {
    let storage = ModuleBoundaryDescriptor.futureModules.first { $0.id == .storage }

    #expect(storage?.allowedDependencies == [.core])
    #expect(storage?.forbiddenDependencies.contains(.paneRuntime) == true)
    #expect(storage?.forbiddenDependencies.contains(.terminalRuntime) == true)
  }

  @Test
  func terminalRuntimeBoundaryOwnsGhosttySymbols() {
    let terminalRuntime = ModuleBoundaryDescriptor.futureModules.first { $0.id == .terminalRuntime }

    #expect(terminalRuntime?.allowedDependencies == [.core, .diagnostics, .appKit, .libghostty])
    #expect(terminalRuntime?.forbiddenDependencies.contains(.appShell) == true)
    #expect(terminalRuntime?.forbiddenDependencies.contains(.swiftUI) == true)
    #expect(terminalRuntime?.forbiddenDependencies.contains(.sqlite) == true)
  }

  @Test
  func servicesBoundaryAllowsDiagnosticsButNoRuntimeStorageOrUI() {
    let services = ModuleBoundaryDescriptor.futureModules.first { $0.id == .services }

    #expect(services?.allowedDependencies == [.core, .diagnostics])
    #expect(
      services?.forbiddenDependencies
        == [
          .appShell,
          .commands,
          .storage,
          .paneRuntime,
          .terminalRuntime,
          .swiftUI,
          .appKit,
          .webKit,
          .sqlite,
          .libghostty,
        ]
    )
  }

  @Test
  func browserRuntimeBoundaryOwnsWebKitWithoutAppShellOrSiblingRuntimeDependencies() {
    let browserRuntime = ModuleBoundaryDescriptor.initialModules.first { $0.id == .browserRuntime }

    #expect(browserRuntime?.allowedDependencies == [.core, .diagnostics, .appKit, .webKit])
    #expect(
      browserRuntime?.forbiddenDependencies
        == [
          .appShell,
          .commands,
          .storage,
          .paneRuntime,
          .terminalRuntime,
          .services,
          .swiftUI,
          .sqlite,
          .libghostty,
          .externalProcess,
        ]
    )
  }

  @Test
  func diffRuntimeOwnsWebKitAndDependsOnlyOnCoreDiagnosticsAndWebAssets() {
    let diffRuntime = ModuleBoundaryDescriptor.initialModules.first { $0.id == .diffRuntime }

    #expect(
      diffRuntime?.allowedDependencies
        == [.core, .diagnostics, .webAssets, .appKit, .webKit]
    )
    #expect(diffRuntime?.forbiddenDependencies.contains(.appShell) == true)
    #expect(diffRuntime?.forbiddenDependencies.contains(.commands) == true)
    #expect(diffRuntime?.forbiddenDependencies.contains(.storage) == true)
    #expect(diffRuntime?.forbiddenDependencies.contains(.paneRuntime) == true)
    #expect(diffRuntime?.forbiddenDependencies.contains(.browserRuntime) == true)
    #expect(diffRuntime?.forbiddenDependencies.contains(.terminalRuntime) == true)
    #expect(diffRuntime?.forbiddenDependencies.contains(.services) == true)
    #expect(diffRuntime?.forbiddenDependencies.contains(.swiftUI) == true)
    #expect(diffRuntime?.forbiddenDependencies.contains(.sqlite) == true)
    #expect(diffRuntime?.forbiddenDependencies.contains(.libghostty) == true)
    #expect(diffRuntime?.forbiddenDependencies.contains(.externalProcess) == true)
  }
}
