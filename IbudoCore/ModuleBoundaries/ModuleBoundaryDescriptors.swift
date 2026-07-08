public enum ModuleBoundaryID: String, CaseIterable, Sendable {
  case core = "IbudoCore"
  case appShell = "IbudoAppShell"
  case app = "Ibudo"
  case commands = "IbudoCommands"
  case storage = "IbudoStorage"
  case diagnostics = "IbudoDiagnostics"
  case paneRuntime = "IbudoPaneRuntime"
  case terminalRuntime = "IbudoTerminalRuntime"
  case services = "IbudoServices"
  case browserRuntime = "IbudoBrowserRuntime"
  case webAssets = "IbudoWebAssets"
}

public enum ModuleDependencyID: String, CaseIterable, Sendable {
  case core = "IbudoCore"
  case appShell = "IbudoAppShell"
  case commands = "IbudoCommands"
  case storage = "IbudoStorage"
  case diagnostics = "IbudoDiagnostics"
  case paneRuntime = "IbudoPaneRuntime"
  case terminalRuntime = "IbudoTerminalRuntime"
  case browserRuntime = "IbudoBrowserRuntime"
  case services = "IbudoServices"
  case swiftUI = "SwiftUI"
  case appKit = "AppKit"
  case sqlite = "SQLite"
  case webKit = "WebKit"
  case libghostty
  case externalProcess
}

public struct ModuleBoundaryDescriptor: Equatable, Sendable {
  public let id: ModuleBoundaryID
  public let allowedDependencies: [ModuleDependencyID]
  public let forbiddenDependencies: [ModuleDependencyID]

  public init(
    id: ModuleBoundaryID,
    allowedDependencies: [ModuleDependencyID],
    forbiddenDependencies: [ModuleDependencyID]
  ) {
    self.id = id
    self.allowedDependencies = allowedDependencies
    self.forbiddenDependencies = forbiddenDependencies
  }

  public static let initialModules: [ModuleBoundaryDescriptor] = [
    ModuleBoundaryDescriptor(
      id: .core,
      allowedDependencies: [],
      forbiddenDependencies: [.swiftUI, .appKit, .sqlite, .webKit, .libghostty, .externalProcess]
    ),
    ModuleBoundaryDescriptor(
      id: .appShell,
      allowedDependencies: [.core, .commands, .swiftUI, .appKit],
      forbiddenDependencies: [.sqlite, .webKit, .libghostty, .externalProcess]
    ),
    ModuleBoundaryDescriptor(
      id: .diagnostics,
      allowedDependencies: [.core],
      forbiddenDependencies: [
        .appShell, .commands, .storage, .swiftUI, .appKit, .sqlite, .webKit, .libghostty,
        .externalProcess,
      ]
    ),
    ModuleBoundaryDescriptor(
      id: .app,
      allowedDependencies: [
        .core, .appShell, .commands, .storage, .diagnostics, .paneRuntime, .terminalRuntime,
        .browserRuntime, .services, .swiftUI, .appKit,
      ],
      forbiddenDependencies: [.sqlite, .webKit, .libghostty, .externalProcess]
    ),
    ModuleBoundaryDescriptor(
      id: .browserRuntime,
      allowedDependencies: [.core, .diagnostics, .appKit, .webKit],
      forbiddenDependencies: [
        .appShell, .commands, .storage, .paneRuntime, .terminalRuntime, .services, .swiftUI,
        .sqlite, .libghostty, .externalProcess,
      ]
    ),
  ]

  public static let futureModules: [ModuleBoundaryDescriptor] = [
    ModuleBoundaryDescriptor(
      id: .commands,
      allowedDependencies: [.core],
      forbiddenDependencies: [.appShell, .sqlite, .webKit, .libghostty, .externalProcess]
    ),
    ModuleBoundaryDescriptor(
      id: .storage,
      allowedDependencies: [.core],
      forbiddenDependencies: [
        .appShell, .paneRuntime, .terminalRuntime, .swiftUI, .appKit, .webKit, .libghostty,
        .externalProcess,
      ]
    ),
    ModuleBoundaryDescriptor(
      id: .paneRuntime,
      allowedDependencies: [.core],
      forbiddenDependencies: [.appShell, .commands, .storage, .sqlite, .webKit, .externalProcess]
    ),
    ModuleBoundaryDescriptor(
      id: .terminalRuntime,
      allowedDependencies: [.core, .diagnostics, .appKit, .libghostty],
      forbiddenDependencies: [.appShell, .swiftUI, .webKit, .sqlite]
    ),
    ModuleBoundaryDescriptor(
      id: .services,
      allowedDependencies: [.core, .diagnostics],
      forbiddenDependencies: [
        .appShell, .commands, .storage, .paneRuntime, .terminalRuntime, .swiftUI, .appKit,
        .webKit, .sqlite, .libghostty,
      ]
    ),
    ModuleBoundaryDescriptor(
      id: .webAssets,
      allowedDependencies: [.core],
      forbiddenDependencies: [.appShell, .swiftUI, .appKit, .sqlite, .libghostty, .externalProcess]
    ),
  ]
}
