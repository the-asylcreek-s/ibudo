import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitPanelVisibleTreeProjectionTests: XCTestCase {
  func testProjectionIncludesOnlyExpandedTreeRows() {
    let sourceFile = changeRow(path: "Sources/App.swift")
    let readme = changeRow(path: "README.md")
    let sources = GitPanelTreeNode(
      id: "Sources",
      title: "Sources",
      row: nil,
      children: [
        GitPanelTreeNode(
          id: sourceFile.path,
          title: "App.swift",
          row: sourceFile,
          children: [],
          checkboxState: .unchecked
        )
      ],
      checkboxState: .unchecked
    )
    let readmeNode = GitPanelTreeNode(
      id: readme.path,
      title: "README.md",
      row: readme,
      children: [],
      checkboxState: .unchecked
    )
    let section = GitPanelSection(
      id: "tracked",
      title: "Tracked",
      rows: [sourceFile, readme],
      tree: [sources, readmeNode]
    )

    let collapsedFolderRows = GitPanelVisibleTreeProjection.rows(
      sections: [section],
      expandedNodeIDs: ["section:tracked"],
      checkboxRequest: { _, _ in nil },
      openRequest: { _ in nil }
    )
    XCTAssertEqual(
      collapsedFolderRows.map(\.id),
      ["section:tracked", "folder:tracked:Sources", "README.md"]
    )
    XCTAssertEqual(collapsedFolderRows.map(\.depth), [0, 0, 0])

    let expandedFolderRows = GitPanelVisibleTreeProjection.rows(
      sections: [section],
      expandedNodeIDs: ["section:tracked", "folder:tracked:Sources"],
      checkboxRequest: { _, _ in nil },
      openRequest: { _ in nil }
    )
    XCTAssertEqual(
      expandedFolderRows.map(\.id),
      ["section:tracked", "folder:tracked:Sources", "Sources/App.swift", "README.md"]
    )
    XCTAssertEqual(expandedFolderRows.map(\.depth), [0, 0, 1, 0])
  }

  func testFolderExpansionIdentityIsScopedToSection() {
    let trackedFile = changeRow(path: "Sources/Tracked.swift")
    let untrackedFile = changeRow(path: "Sources/Untracked.swift")
    let tracked = section(id: "tracked", file: trackedFile)
    let untracked = section(id: "untracked", file: untrackedFile)

    let rows = GitPanelVisibleTreeProjection.rows(
      sections: [tracked, untracked],
      expandedNodeIDs: [
        "section:tracked",
        "section:untracked",
        "folder:tracked:Sources",
      ],
      checkboxRequest: { _, _ in nil },
      openRequest: { _ in nil }
    )

    XCTAssertEqual(
      rows.map(\.id),
      [
        "section:tracked",
        "folder:tracked:Sources",
        "Sources/Tracked.swift",
        "section:untracked",
        "folder:untracked:Sources",
      ]
    )
  }

  func testSectionEqualityDoesNotRecursivelyCompareDerivedTree() {
    let row = changeRow(path: "Sources/App.swift")
    let lhs = GitPanelSection(id: "tracked", title: "Tracked", rows: [row], tree: [])
    let rhs = GitPanelSection(
      id: "tracked",
      title: "Tracked",
      rows: [row],
      tree: [
        GitPanelTreeNode(
          id: row.path,
          title: "App.swift",
          row: row,
          children: [],
          checkboxState: .unchecked
        )
      ]
    )

    XCTAssertEqual(lhs, rhs)
  }

  func testVisibleRowViewEqualityIgnoresActionClosureIdentity() {
    let row = GitPanelVisibleTreeRow.section(
      GitPanelVisibleSectionRow(
        id: "section:tracked",
        title: "Tracked",
        count: 1,
        isExpanded: true,
        addsTopSpacing: false
      )
    )
    let lhs = GitPanelVisibleTreeRowView(
      row: row,
      selectedPath: nil,
      expansionDefaults: ["section:tracked"],
      dispatch: { _ in fatalError() },
      updateInteraction: { _ in }
    )
    let rhs = GitPanelVisibleTreeRowView(
      row: row,
      selectedPath: nil,
      expansionDefaults: ["section:tracked"],
      dispatch: { _ in fatalError() },
      updateInteraction: { _ in }
    )
    let changedDefaults = GitPanelVisibleTreeRowView(
      row: row,
      selectedPath: nil,
      expansionDefaults: ["section:tracked", "folder:Sources"],
      dispatch: { _ in fatalError() },
      updateInteraction: { _ in }
    )

    XCTAssertEqual(lhs, rhs)
    XCTAssertNotEqual(lhs, changedDefaults)
  }

  func testExpansionDefaultsAreBuiltOnlyBeforeExpansionIsCustomized() {
    let row = changeRow(path: "Sources/App.swift")
    let section = GitPanelSection(
      id: "tracked",
      title: "Tracked",
      rows: [row],
      tree: [
        GitPanelTreeNode(
          id: "Sources",
          title: "Sources",
          row: nil,
          children: [
            GitPanelTreeNode(
              id: row.path,
              title: "App.swift",
              row: row,
              children: [],
              checkboxState: .unchecked
            )
          ],
          checkboxState: .unchecked
        )
      ]
    )

    XCTAssertEqual(
      GitPanelVisibleTreeProjection.expansionDefaults(
        sections: [section],
        expandedNodeIDs: nil
      ),
      ["section:tracked", "folder:tracked:Sources"]
    )
    XCTAssertEqual(
      GitPanelVisibleTreeProjection.expansionDefaults(
        sections: [section],
        expandedNodeIDs: ["section:tracked"]
      ),
      []
    )
  }

  func testSectionProjectionCacheReusesDerivedTreeForUnchangedContent() {
    let cache = GitPanelSectionProjectionCache()
    let files = [
      GitChangedFile(path: "Sources/App.swift", status: .modified, bucket: .unstaged)
    ]

    let first = cache.sections(files: files, pending: [:])
    let second = cache.sections(files: files, pending: [:])

    XCTAssertEqual(first, second)
    XCTAssertEqual(cache.missCount, 1)

    let pending = cache.sections(files: files, pending: ["Sources/App.swift": .stage])
    XCTAssertEqual(pending.first?.rows.first?.pendingTitle, "Staging")
    XCTAssertEqual(cache.missCount, 2)

    _ = cache.sections(
      files: files + [GitChangedFile(path: "README.md", status: .untracked, bucket: .untracked)],
      pending: ["Sources/App.swift": .stage]
    )
    XCTAssertEqual(cache.missCount, 3)
  }

  func testNavigatorPreservesNestedCollapseAcrossFilteringAndNewFiles() {
    let files = [changeRow(path: "Sources/Nested/One.swift"),
      changeRow(path: "Sources/Two.swift"), changeRow(path: "README.md")]
    let all = GitPanelVisibleTreeProjection.navigatorRows(rows: files, collapsedFolderIDs: [])
    XCTAssertEqual(all.map(\.id), ["folder:navigator:Sources", "folder:navigator:Sources/Nested",
      "Sources/Nested/One.swift", "Sources/Two.swift", "README.md"])
    XCTAssertEqual(all.map(\.depth), [0, 1, 2, 1, 0])

    let collapsed: Set<String> = ["folder:navigator:Sources/Nested"]
    let parentCollapsed = GitPanelVisibleTreeProjection.navigatorRows(rows: files,
      collapsedFolderIDs: collapsed.union(["folder:navigator:Sources"]))
    XCTAssertEqual(parentCollapsed.map(\.id), ["folder:navigator:Sources", "README.md"])
    let filtered = GitPanelVisibleTreeProjection.navigatorRows(rows: [files[2]],
      collapsedFolderIDs: collapsed)
    XCTAssertEqual(filtered.map(\.id), ["README.md"])

    let restored = GitPanelVisibleTreeProjection.navigatorRows(
      rows: files + [changeRow(path: "New/File.swift")], collapsedFolderIDs: collapsed)
    XCTAssertFalse(restored.contains { $0.id == "Sources/Nested/One.swift" })
    XCTAssertTrue(restored.contains { $0.id == "Sources/Two.swift" })
    XCTAssertTrue(restored.contains { $0.id == "New/File.swift" })
    XCTAssertEqual(Set(restored.map(\.id)).count, restored.count)
  }

  func testNavigatorCompactsSingleChildFolderChains() {
    let rows = GitPanelVisibleTreeProjection.navigatorRows(rows: [
      changeRow(path: "src/deep/nested/One.swift"), changeRow(path: "src/deep/nested/Two.swift"),
    ], collapsedFolderIDs: [])
    XCTAssertEqual(rows.map(\.id), ["folder:navigator:src/deep/nested",
      "src/deep/nested/One.swift", "src/deep/nested/Two.swift"])
    XCTAssertEqual(rows.map(\.depth), [0, 1, 1])
    guard case .folder(let folder) = rows.first else { return XCTFail("Expected a folder row") }
    XCTAssertEqual(folder.title, "src/deep/nested")
  }

  private func changeRow(path: String) -> GitPanelChangeRow {
    GitPanelChangeRow(
      id: path,
      path: path,
      title: path,
      detail: nil,
      status: .modified,
      statusTitle: "Unstaged",
      pendingTitle: nil,
      checkboxState: .unchecked,
      actionIDs: ["git.stage_file"],
      canStage: true,
      canUnstage: false
    )
  }

  private func section(id: String, file: GitPanelChangeRow) -> GitPanelSection {
    GitPanelSection(
      id: id,
      title: id,
      rows: [file],
      tree: [
        GitPanelTreeNode(
          id: "Sources",
          title: "Sources",
          row: nil,
          children: [
            GitPanelTreeNode(
              id: file.path,
              title: file.title,
              row: file,
              children: [],
              checkboxState: .unchecked
            )
          ],
          checkboxState: .unchecked
        )
      ]
    )
  }
}
