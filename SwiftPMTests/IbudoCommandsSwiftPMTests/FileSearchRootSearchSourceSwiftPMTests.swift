import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct FileSearchRootSearchSourceSwiftPMTests {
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
    expectEqual(row.primaryAction.title, "Open File")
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
  func fileRowsOmitUnsafeSecondaryActions() throws {
    let row = try #require(
      FileSearchRootSearchSource(
        root: try Self.root(path: "/workspace"),
        records: [try Self.record(rootPath: "/workspace", path: "/workspace/README.md")]
      ).rows(context: .empty).first
    )

    expectEqual(row.secondaryActions, [])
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

    expectEqual(Self.ids(engine.search("View", rows: rows, usage: [:], context: .empty, limit: 10)), [
      "file:/qqqzroot:Sources/App/View.swift"
    ])
    expectEqual(
      Self.ids(engine.search("Sources", rows: rows, usage: [:], context: .empty, limit: 10)),
      ["file:/qqqzroot:Sources/App/View.swift"]
    )
    expectEqual(
      Self.ids(engine.search("qqqzroot", rows: rows, usage: [:], context: .empty, limit: 10)),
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
