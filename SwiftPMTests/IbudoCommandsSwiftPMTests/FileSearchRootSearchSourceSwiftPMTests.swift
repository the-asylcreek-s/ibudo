import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct FileSearchRootSearchSourceSwiftPMTests {
  @Test(arguments: [true, false])
  func serverNeovimIsPrimaryInEitherView(allowsViewerPaths: Bool) throws {
    let root = try Self.root(path: "/repo")
    let records = [try Self.record(rootPath: "/repo", path: "/repo/other.txt")]
    let configured = FileSearchRootSearchSource(
      root: root, records: records, allowsViewerPaths: allowsViewerPaths,
      forwardedNvimPayload: ["registration_id": .string("nvim")])
    let row = try #require(configured.rows(context: .empty).first)
    #expect(row.primaryAction.actionID == RemoteToolActions.openNvim)
    #expect(row.primaryAction.payload?["remote_path"] == .string("/repo/other.txt"))
    #expect(row.secondaryActions.contains { $0.actionID == "file_preview.open" })

    let unregistered = FileSearchRootSearchSource(
      root: root, records: records, allowsViewerPaths: allowsViewerPaths)
    #expect(unregistered.rows(context: .empty).first?.primaryAction.actionID == "file_preview.open")
  }

  @Test
  func fileRecordsBecomePreviewRowsWithScopedPayload() throws {
    let source = FileSearchRootSearchSource(
      root: try Self.root(path: "/workspace"),
      records: [
        try Self.record(rootPath: "/workspace", path: "/workspace/Sources/App/View.swift")
      ]
    )

    let row = try #require(source.rows(context: .empty).first)

    expectEqual(row.id, "file:/workspace:Sources/App/View.swift")
    expectEqual(row.kind, .file)
    expectEqual(row.title, "View.swift")
    expectEqual(row.subtitle, "Sources/App/View.swift")
    expectEqual(row.category, "Files")
    expectEqual(row.typeLabel, "File")
    expectEqual(row.actionID, nil)
    expectEqual(row.context, .workspaceTab)
    expectEqual(row.primaryAction.title, "Open Preview")
    expectEqual(row.primaryAction.actionID, "file_preview.open")
    expectEqual(
      row.primaryAction.payload,
      [
        "path": .string("/workspace/Sources/App/View.swift"),
        "root_path": .string("/workspace"),
      ]
    )
  }

  @Test
  func fileRowsExposeOrderedSafeSecondaryActionsWithoutNvim() throws {
    let row = try #require(
      FileSearchRootSearchSource(
        root: try Self.root(path: "/workspace"),
        records: [try Self.record(rootPath: "/workspace", path: "/workspace/README.md")]
      ).rows(context: .empty).first
    )

    expectEqual(row.primaryAction.title, "Open Preview")
    expectEqual(row.primaryAction.actionID, "file_preview.open")
    expectEqual(
      row.secondaryActions.map(\.title),
      ["Copy Path", "Copy Relative Path", "Reveal in Finder", "Open Externally"]
    )
    expectEqual(
      row.secondaryActions.map(\.actionID),
      [
        "file_tree.copy_path",
        "file_tree.copy_relative_path",
        "file_tree.reveal_in_finder",
        "file_tree.open_externally",
      ]
    )
    let copyRelative = try #require(
      row.secondaryActions.first { $0.actionID == "file_tree.copy_relative_path" }
    )
    expectEqual(
      copyRelative.payload,
      [
        "path": .string("/workspace/README.md"),
        "root_path": .string("/workspace"),
      ]
    )
  }

  @Test
  func availableLastTerminalLikeNvimBecomesPrimaryAndTargetsCapturedPane() throws {
    let row = try #require(
      FileSearchRootSearchSource(
        root: try Self.root(path: "/workspace"),
        records: [try Self.record(rootPath: "/workspace", path: "/workspace/README.md")]
      ).rows(context: Self.nvimContext(paneID: "pane-nvim")).first
    )

    expectEqual(row.primaryAction.title, "Open in nvim - Current Window")
    expectEqual(row.primaryAction.actionID, "tool.nvim.open_file")
    expectEqual(
      row.primaryAction.payload,
      [
        "path": .string("/workspace/README.md"),
        "mode": .string(NvimOpenFileMode.currentWindow.rawValue),
        "pane_id": .string("pane-nvim"),
      ]
    )
    expectEqual(
      row.secondaryActions.map(\.title),
      [
        "Open in nvim - Vertical Split",
        "Open in nvim - Horizontal Split",
        "Open Preview",
        "Copy Path",
        "Copy Relative Path",
        "Reveal in Finder",
        "Open Externally",
      ]
    )
    expectEqual(
      row.secondaryActions.prefix(2).compactMap(\.payload),
      [
        [
          "path": .string("/workspace/README.md"),
          "mode": .string(NvimOpenFileMode.verticalSplit.rawValue),
          "pane_id": .string("pane-nvim"),
        ],
        [
          "path": .string("/workspace/README.md"),
          "mode": .string(NvimOpenFileMode.horizontalSplit.rawValue),
          "pane_id": .string("pane-nvim"),
        ],
      ]
    )
  }

  @Test
  func nvimActionsRespectSupportedOpenModes() throws {
    let currentOnlyRow = try #require(
      FileSearchRootSearchSource(
        root: try Self.root(path: "/workspace"),
        records: [try Self.record(rootPath: "/workspace", path: "/workspace/README.md")]
      ).rows(
        context: Self.nvimContext(
          paneID: "pane-nvim",
          supportedOpenModes: [.currentWindow]
        )
      ).first
    )

    expectEqual(currentOnlyRow.primaryAction.title, "Open in nvim - Current Window")
    expectEqual(
      currentOnlyRow.secondaryActions.map(\.title),
      ["Open Preview", "Copy Path", "Copy Relative Path", "Reveal in Finder", "Open Externally"]
    )

    let splitOnlyRow = try #require(
      FileSearchRootSearchSource(
        root: try Self.root(path: "/workspace"),
        records: [try Self.record(rootPath: "/workspace", path: "/workspace/README.md")]
      ).rows(
        context: Self.nvimContext(
          paneID: "pane-nvim",
          supportedOpenModes: [.verticalSplit]
        )
      ).first
    )

    expectEqual(splitOnlyRow.primaryAction.title, "Open Preview")
    expectEqual(
      splitOnlyRow.secondaryActions.map(\.title),
      ["Copy Path", "Copy Relative Path", "Reveal in Finder", "Open Externally"]
    )
  }

  @Test
  func searchableTextIncludesBasenameAndRootRelativePathOnly() throws {
    let rows = FileSearchRootSearchSource(
      root: try Self.root(path: "/qqqzroot"),
      records: [
        try Self.record(rootPath: "/qqqzroot", path: "/qqqzroot/Sources/App/View.swift")
      ]
    ).rows(context: .empty)
    let engine = RootSearchEngine()
    let files = PaletteScopes.scope(id: "files")

    expectEqual(Self.ids(engine.search("View", rows: rows, usage: [:], context: .empty, limit: 10, scope: files)), [
      "file:/qqqzroot:Sources/App/View.swift"
    ])
    expectEqual(
      Self.ids(engine.search("Sources", rows: rows, usage: [:], context: .empty, limit: 10, scope: files)),
      ["file:/qqqzroot:Sources/App/View.swift"]
    )
    expectEqual(
      Self.ids(engine.search("qqqzroot", rows: rows, usage: [:], context: .empty, limit: 10, scope: files)),
      []
    )
  }

  @Test
  func rowsAreScopedToTheSuppliedCurrentRoot() throws {
    let source = FileSearchRootSearchSource(
      root: try Self.root(path: "/workspace/one"),
      records: [
        try Self.record(rootPath: "/workspace/one", path: "/workspace/one/first.swift"),
        try Self.record(rootPath: "/workspace/two", path: "/workspace/two/second.swift"),
      ]
    )

    expectEqual(source.rows(context: .empty).map(\.title), ["first.swift"])
  }

  @Test
  func rowsIncludeOnlyFileRecords() throws {
    let source = FileSearchRootSearchSource(
      root: try Self.root(path: "/workspace"),
      records: [
        try Self.record(rootPath: "/workspace", path: "/workspace/README.md", kind: .file),
        try Self.record(rootPath: "/workspace", path: "/workspace/Sources", kind: .directory),
        try Self.record(rootPath: "/workspace", path: "/workspace/App.app", kind: .package),
      ]
    )

    expectEqual(source.rows(context: .empty).map(\.title), ["README.md"])
  }

  @Test
  func rowsAreBoundedBeforeFuzzyRanking() throws {
    let records = try (0..<205).map { index in
      try Self.record(rootPath: "/workspace", path: "/workspace/File-\(index).swift")
    }
    let rows = FileSearchRootSearchSource(
      root: try Self.root(path: "/workspace"),
      records: records
    ).rows(context: .empty)

    expectEqual(rows.count, FileSearchPolicy.defaultQueryLimit)
    expectEqual(rows.first?.title, "File-0.swift")
    expectEqual(rows.last?.title, "File-199.swift")
    expectFalse(rows.contains { $0.title == "File-200.swift" })
  }

  @Test
  func missingRootProducesNoRows() throws {
    let source = FileSearchRootSearchSource(
      root: nil,
      records: [try Self.record(rootPath: "/workspace", path: "/workspace/README.md")]
    )

    expectEqual(source.rows(context: .empty), [])
  }

  private static func ids(_ result: RootSearchResult) -> [String] {
    result.sections.flatMap(\.rows).map(\.id)
  }

  private static func nvimContext(
    paneID: PaneContentID,
    supportedOpenModes: [NvimOpenFileMode] = [
      .currentWindow, .verticalSplit, .horizontalSplit,
    ]
  ) -> RootSearchContext {
    let resolved = ResolvedTerminalContextSnapshot(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneContentID: paneID,
      paneKind: .terminal,
      resolvedAt: Date(timeIntervalSince1970: 1),
      localCWD: "/workspace",
      cwdSource: .nvimPlugin,
      nvim: NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/workspace",
        instanceID: "nvim-1",
        supportedOpenModes: supportedOpenModes
      )
    )
    return RootSearchContext(
      capturedActionContext: ActionContextSnapshot(
        lastTerminalLikePane: TerminalLikeActionContext(
          id: paneID,
          localCWD: "/workspace",
          resolvedTerminalContext: resolved
        ),
        activePanelMode: .files
      ),
      activeContexts: [.fileTreePanel, .terminalPane],
      paletteOpen: true
    )
  }

  private static func root(path: String) throws -> FileSearchRootIdentity {
    try FileSearchRootIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: path,
      sourcePaneContentID: "pane-1"
    )
  }

  private static func record(
    rootPath: String,
    path: String,
    kind: FileTreeEntryKind = .file
  ) throws -> FileSearchRecord {
    try FileSearchRecord(rootPath: rootPath, absolutePath: path, kind: kind)
  }
}
