import CoreGraphics

enum ShellRegionID: String, CaseIterable, Equatable {
    case workspaceSidebar
    case contextHeader
    case workspaceTabStrip
    case paneCanvas
    case rightSidebar
    case composerDrawer
    case statusBar
}

struct ShellRegionDescriptor: Equatable {
    let id: ShellRegionID
    let label: String

    static let defaultRegions: [ShellRegionDescriptor] = [
        ShellRegionDescriptor(id: .workspaceSidebar, label: "Workspaces"),
        ShellRegionDescriptor(id: .contextHeader, label: "Context Header"),
        ShellRegionDescriptor(id: .workspaceTabStrip, label: "Workspace Tabs"),
        ShellRegionDescriptor(id: .paneCanvas, label: "Pane Canvas"),
        ShellRegionDescriptor(id: .rightSidebar, label: "Right Sidebar"),
        ShellRegionDescriptor(id: .composerDrawer, label: "Composer"),
        ShellRegionDescriptor(id: .statusBar, label: "Status Bar"),
    ]
}

enum RightSidebarModeID: String, CaseIterable, Equatable, Hashable {
    case files
    case git
    case snippets
    case ports
    case activity
    case ssh
}

enum PanelContextStrategy: Equatable {
    case terminalLike
    case appGlobal
    case localMachine
    case workspace
}

struct RightSidebarModeDescriptor: Equatable, Identifiable {
    let id: RightSidebarModeID
    let label: String
    let symbolName: String
    let contextStrategy: PanelContextStrategy
    let unavailableTitle: String
    let unavailableDetail: String
    let minimumWidth: CGFloat
    let defaultWidth: CGFloat
    let maximumWidth: CGFloat

    static let defaultModes: [RightSidebarModeDescriptor] = [
        RightSidebarModeDescriptor(
            id: .files,
            label: "Files",
            symbolName: "folder",
            contextStrategy: .terminalLike,
            unavailableTitle: "No terminal context",
            unavailableDetail: "Focus a terminal or SSH pane to browse files.",
            minimumWidth: 240,
            defaultWidth: 300,
            maximumWidth: 380
        ),
        RightSidebarModeDescriptor(
            id: .git,
            label: "Git",
            symbolName: "point.3.connected.trianglepath.dotted",
            contextStrategy: .terminalLike,
            unavailableTitle: "No repo context",
            unavailableDetail: "Focus a terminal pane inside a Git repository.",
            minimumWidth: 260,
            defaultWidth: 320,
            maximumWidth: 420
        ),
        RightSidebarModeDescriptor(
            id: .snippets,
            label: "Snippets",
            symbolName: "text.quote",
            contextStrategy: .appGlobal,
            unavailableTitle: "Snippets storage pending",
            unavailableDetail: "Snippet data arrives after storage is implemented.",
            minimumWidth: 240,
            defaultWidth: 300,
            maximumWidth: 380
        ),
        RightSidebarModeDescriptor(
            id: .ports,
            label: "Ports",
            symbolName: "network",
            contextStrategy: .localMachine,
            unavailableTitle: "Port detection pending",
            unavailableDetail: "Local port scanning is implemented in a later task.",
            minimumWidth: 240,
            defaultWidth: 300,
            maximumWidth: 380
        ),
        RightSidebarModeDescriptor(
            id: .activity,
            label: "Activity",
            symbolName: "waveform.path.ecg",
            contextStrategy: .workspace,
            unavailableTitle: "Diagnostics store pending",
            unavailableDetail: "Activity events arrive after diagnostics storage exists.",
            minimumWidth: 260,
            defaultWidth: 320,
            maximumWidth: 420
        ),
        RightSidebarModeDescriptor(
            id: .ssh,
            label: "SSH",
            symbolName: "lock.rectangle.stack",
            contextStrategy: .appGlobal,
            unavailableTitle: "SSH profile loading pending",
            unavailableDetail: "SSH host discovery is implemented in a later task.",
            minimumWidth: 240,
            defaultWidth: 300,
            maximumWidth: 380
        ),
    ]

    static let defaultMode = defaultModes[0]
}

struct ComposerEmptyState: Equatable {
    let targetLabel: String
    let detail: String
    let canSend: Bool

    static let noTerminalTarget = ComposerEmptyState(
        targetLabel: "No terminal target",
        detail: "Focus a terminal or SSH pane to enable send.",
        canSend: false
    )
}
