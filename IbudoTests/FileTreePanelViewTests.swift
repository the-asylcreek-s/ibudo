import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class FileTreePanelViewTests: XCTestCase {
  func testPresentationKeepsCompatibleCachedTreeAndSearchResults() throws {
    let result = try searchResult(rootPath: "/repo", absolutePath: "/repo/README.md")
    let presentation = FileTreePanelPresentation(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "read"),
        results: [result]
      ),
      isRefreshing: true,
      compactFailure: nil
    )
    let model = FileTreePanelModel(presentation: presentation)

    XCTAssertEqual(
      model.visibleSearchRows(for: .init(searchQuery: "read")).map(\.relativePath),
      [
        "README.md"
      ])
    XCTAssertTrue(model.isRefreshing)
  }

  func testPresentationSearchCacheMissIsPreparationAndPreservesQuery() throws {
    let presentation = FileTreePanelPresentation(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: nil,
      isRefreshing: true,
      compactFailure: nil
    )
    let model = FileTreePanelModel(presentation: presentation)
    let state = FileTreePanelViewState(searchQuery: "read")

    XCTAssertEqual(
      model.searchContent(for: state),
      .message(title: "Searching files", detail: nil)
    )
    XCTAssertEqual(state.searchQuery, "read")
  }

  func testCompactFailureRetainsRowsAndExposesBoundedDetails() throws {
    let file = try entry(rootPath: "/repo", absolutePath: "/repo/README.md", kind: .file)
    let presentation = FileTreePanelPresentation(
      state: try panelState(rootPath: "/repo", entries: [file]),
      searchSnapshot: nil,
      isRefreshing: false,
      compactFailure: FileTreePanelCompactFailure(
        title: "Files refresh failed",
        detail: "Some folders could not be refreshed."
      )
    )
    let model = FileTreePanelModel(presentation: presentation)

    XCTAssertEqual(model.visibleRows.map(\.id), [file.id])
    XCTAssertEqual(model.compactFailure?.title, "Files refresh failed")
    XCTAssertEqual(model.compactFailure?.detail, "Some folders could not be refreshed.")
  }

  func testSearchLayoutUsesApprovedHeightAndSpacing() {
    XCTAssertEqual(FileTreePanelSearchLayout.rowHeight, 42)
    XCTAssertEqual(FileTreePanelSearchLayout.textSpacing, 3)
    XCTAssertEqual(FileTreePanelSearchLayout.rowSpacing, 4)
    XCTAssertEqual(FileTreePanelSearchLayout.placeholderOpacity, 0.40)
  }

  func testSearchFieldUsesTertiaryPlaceholderColor() throws {
    let field = FileTreePanelNSTextField()
    field.placeholderString = "Search"
    field.applyThemeStyling()

    let color = try XCTUnwrap(
      field.placeholderAttributedString?.attribute(
        .foregroundColor,
        at: 0,
        effectiveRange: nil
      ) as? NSColor
    )
    XCTAssertEqual(
      color,
      IbudoTheme.nsForeground.withAlphaComponent(FileTreePanelSearchLayout.placeholderOpacity)
    )
  }

  func testSearchFieldCoordinatorRoutesMoveAndSubmitCommands() {
    var moves: [Int] = []
    var submitCount = 0
    let field = FileTreePanelSearchField(
      text: .constant("query"),
      blurRequestToken: 0,
      onTextChange: { _ in },
      onSubmit: { submitCount += 1 },
      onMoveSelection: { moves.append($0) }
    )
    let coordinator = field.makeCoordinator()
    let control = NSTextField()
    let textView = NSTextView()

    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.moveUp(_:))
      )
    )
    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.moveDown(_:))
      )
    )
    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.insertNewline(_:))
      )
    )
    XCTAssertEqual(moves, [-1, 1])
    XCTAssertEqual(submitCount, 1)
  }

  func testSearchFieldCoordinatorResignsOnlyForNewBlurRequest() {
    let field = FileTreePanelSearchField(
      text: .constant("query"),
      blurRequestToken: 0,
      onTextChange: { _ in },
      onSubmit: {},
      onMoveSelection: { _ in }
    )
    var resignCount = 0
    let coordinator = FileTreePanelSearchField.Coordinator(
      parent: field,
      resignFirstResponder: { _ in
        resignCount += 1
        return true
      }
    )
    let textField = FileTreePanelNSTextField()

    XCTAssertFalse(coordinator.handleBlurRequest(0, field: textField))
    XCTAssertEqual(resignCount, 0)
    XCTAssertTrue(coordinator.handleBlurRequest(1, field: textField))
    XCTAssertEqual(resignCount, 1)
    XCTAssertFalse(coordinator.handleBlurRequest(1, field: textField))
    XCTAssertEqual(resignCount, 1)
  }

  func testSearchActivationReleasesFocusOnlyAfterSuccessfulOpen() {
    XCTAssertTrue(
      FileTreePanelSearchActivation.shouldReleaseFocus(
        after: ActionDispatchResult.succeeded(
          ActionDispatchReceipt(actionID: "file_preview.open")
        )
      )
    )
    XCTAssertFalse(
      FileTreePanelSearchActivation.shouldReleaseFocus(
        after: ActionDispatchResult.unavailable(
          ActionUnavailable(reason: "Unavailable", diagnosticCode: "unavailable")
        )
      )
    )
    XCTAssertFalse(
      FileTreePanelSearchActivation.shouldReleaseFocus(
        after: ActionDispatchResult.failed(
          ActionDispatchFailure(
            message: "Failed",
            diagnostic: ActionDispatchDiagnostic(
              actionID: "file_preview.open",
              domain: .fileTree,
              severity: .error,
              recovery: .retryable,
              message: "Failed",
              diagnosticCode: "failed"
            )
          )
        )
      )
    )
  }

  func testRootHeaderUsesBasenameHomeRelativeTooltipAndSourcePaneDetail() throws {
    let model = FileTreePanelModel(state: try panelState(rootPath: "/Users/asyl/Documents/ibudo"))

    XCTAssertEqual(model.header?.title, "ibudo")
    XCTAssertEqual(model.header?.tooltip, "~/Documents/ibudo")
    XCTAssertEqual(model.header?.sourceDetail, "Terminal 2")
  }

  func testContentStatesDescribeUnavailableLoadingFailedEmptyLimitedAndRows() throws {
    XCTAssertEqual(
      FileTreePanelModel(
        state: FileTreePanelState(directoryState: .unavailable(.noTerminalContext))
      )
      .content,
      .message(title: "No terminal context", detail: "Focus a terminal pane to browse local files.")
    )
    XCTAssertEqual(
      FileTreePanelModel(
        state: FileTreePanelState(directoryState: .unavailable(.remoteUnavailable))
      )
      .content,
      .message(title: "Remote unavailable", detail: "Remote file trees are not available yet.")
    )

    let identity = try requestIdentity(directoryPath: "/repo")
    XCTAssertEqual(
      FileTreePanelModel(
        state: FileTreePanelState(
          rootContext: try rootContext(rootPath: "/repo"),
          directoryState: .loading(identity)
        )
      ).content,
      .message(title: "Loading files", detail: nil)
    )
    XCTAssertEqual(
      FileTreePanelModel(
        state: FileTreePanelState(
          rootContext: try rootContext(rootPath: "/repo"),
          directoryState: .failed(.unreadable, identity)
        )
      ).content,
      .message(title: "Unable to load files", detail: "Unreadable")
    )
    XCTAssertEqual(
      FileTreePanelModel(
        state: FileTreePanelState(
          rootContext: try rootContext(rootPath: "/repo"),
          directoryState: .loaded(
            FileTreeDirectoryListing(entries: [], isLimited: false, totalEntryCount: 0),
            identity
          )
        )
      ).content,
      .message(title: "Empty folder", detail: nil)
    )

    let file = try entry(rootPath: "/repo", absolutePath: "/repo/README.md", kind: .file)
    let limitedModel = FileTreePanelModel(
      state: FileTreePanelState(
        rootContext: try rootContext(rootPath: "/repo"),
        directoryState: .loaded(
          FileTreeDirectoryListing(entries: [file], isLimited: true, totalEntryCount: 2_500),
          identity
        )
      )
    )

    XCTAssertEqual(limitedModel.content, .rows(limited: true, totalEntryCount: 2_500))
    XCTAssertEqual(limitedModel.visibleRows.map(\.entry.id), [file.id])
  }

  func testActionRequestsUseExactFileTreeCommandIDsAndPayloads() throws {
    let model = FileTreePanelModel(
      state: try panelState(
        rootPath: "/repo",
        entries: [
          entry(rootPath: "/repo", absolutePath: "/repo/README.md", kind: .file)
        ]))
    let row = try XCTUnwrap(model.visibleRows.first)

    XCTAssertEqual(model.refreshRequest(), ActionRequest(id: "file_tree.refresh"))
    XCTAssertEqual(model.toggleDotfilesRequest(), ActionRequest(id: "file_tree.toggle_dotfiles"))
    XCTAssertEqual(model.toggleNoiseRequest(), ActionRequest(id: "file_tree.toggle_noise"))
    XCTAssertEqual(
      model.openPreviewRequest(for: row),
      ActionRequest(
        id: "file_tree.open_preview",
        payload: ["path": .string("/repo/README.md"), "root_path": .string("/repo")]
      )
    )
    XCTAssertEqual(
      model.copyPathRequest(for: row),
      ActionRequest(id: "file_tree.copy_path", payload: ["path": .string("/repo/README.md")])
    )
    XCTAssertEqual(
      model.copyRelativePathRequest(for: row),
      ActionRequest(
        id: "file_tree.copy_relative_path",
        payload: ["path": .string("/repo/README.md"), "root_path": .string("/repo")]
      )
    )
    XCTAssertEqual(
      model.revealInFinderRequest(for: row),
      ActionRequest(id: "file_tree.reveal_in_finder", payload: ["path": .string("/repo/README.md")])
    )
    XCTAssertEqual(
      model.openExternallyRequest(for: row),
      ActionRequest(id: "file_tree.open_externally", payload: ["path": .string("/repo/README.md")])
    )
    XCTAssertEqual(model.openInNvimRequest(for: row, mode: .currentWindow), nil)
    XCTAssertEqual(
      model.visibleCommandIDs,
      [
        "file_tree.refresh",
        "file_tree.open_preview",
        "file_tree.copy_path",
        "file_tree.copy_relative_path",
        "file_tree.reveal_in_finder",
        "file_tree.open_externally",
        "file_tree.toggle_dotfiles",
        "file_tree.toggle_noise",
      ]
    )
  }

  func testNvimActionRequestsUseSourcePaneAndAllOpenModesWhenDetected() throws {
    let model = FileTreePanelModel(
      state: try panelState(
        rootPath: "/repo",
        entries: [
          entry(rootPath: "/repo", absolutePath: "/repo/README.md", kind: .file)
        ],
        sourcePaneHasNvimContext: true
      ))
    let row = try XCTUnwrap(model.visibleRows.first)

    XCTAssertEqual(
      model.openInNvimRequest(for: row, mode: .currentWindow),
      ActionRequest(
        id: "tool.nvim.open_file",
        payload: [
          "path": .string("/repo/README.md"),
          "mode": .string("current_window"),
          "pane_id": .string("pane"),
        ]
      )
    )
    XCTAssertEqual(
      model.openInNvimRequest(for: row, mode: .verticalSplit),
      ActionRequest(
        id: "tool.nvim.open_file",
        payload: [
          "path": .string("/repo/README.md"),
          "mode": .string("vertical_split"),
          "pane_id": .string("pane"),
        ]
      )
    )
    XCTAssertEqual(
      model.openInNvimRequest(for: row, mode: .horizontalSplit),
      ActionRequest(
        id: "tool.nvim.open_file",
        payload: [
          "path": .string("/repo/README.md"),
          "mode": .string("horizontal_split"),
          "pane_id": .string("pane"),
        ]
      )
    )
    XCTAssertEqual(
      model.visibleCommandIDs,
      [
        "file_tree.refresh",
        "file_tree.open_preview",
        "tool.nvim.open_file",
        "file_tree.copy_path",
        "file_tree.copy_relative_path",
        "file_tree.reveal_in_finder",
        "file_tree.open_externally",
        "file_tree.toggle_dotfiles",
        "file_tree.toggle_noise",
      ]
    )
  }

  func testSelectionIntentUpdatesRuntimeStateAndPanelReflectsRuntimeSelection() throws {
    let folder = try entry(rootPath: "/repo", absolutePath: "/repo/Sources", kind: .directory)
    let file = try entry(rootPath: "/repo", absolutePath: "/repo/README.md", kind: .file)
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [folder, file]))
    var state = FileTreePanelViewState()
    var runtimeState = model.state

    XCTAssertEqual(state.select(rowID: file.id, model: model), .selected(file.id))
    runtimeState.selectedEntryID = file.id

    let selectedModel = FileTreePanelModel(state: runtimeState)

    XCTAssertEqual(selectedModel.selectedEntryID, file.id)
    XCTAssertEqual(
      state.toggleExpansion(rowID: folder.id, model: model).actionRequest,
      model.openPreviewRequest(for: try XCTUnwrap(model.row(id: folder.id)))
    )
  }

  func testVisibleRowsFlattenLoadedChildrenUnderRuntimeExpandedDirectories() throws {
    let folder = try entry(rootPath: "/repo", absolutePath: "/repo/Sources", kind: .directory)
    let readme = try entry(rootPath: "/repo", absolutePath: "/repo/README.md", kind: .file)
    let sourceFile = try entry(
      rootPath: "/repo", absolutePath: "/repo/Sources/App.swift", kind: .file)
    let nestedFolder = try entry(
      rootPath: "/repo", absolutePath: "/repo/Sources/Nested", kind: .directory)
    let state = try panelState(
      rootPath: "/repo",
      entries: [folder, readme],
      directoryStates: [
        "/repo/Sources": .loaded(
          FileTreeDirectoryListing(
            entries: [sourceFile, nestedFolder], isLimited: false, totalEntryCount: 2),
          requestIdentity(rootPath: "/repo", directoryPath: "/repo/Sources")
        )
      ],
      expandedEntryIDs: [folder.id]
    )

    let model = FileTreePanelModel(state: state)

    XCTAssertEqual(
      model.visibleRows.map(\.entry.id), [folder.id, sourceFile.id, nestedFolder.id, readme.id])
    XCTAssertEqual(model.visibleRows.map(\.depth), [0, 1, 1, 0])
  }

  func testVisibleRowsExposeChildLoadingFailedUnavailableAndLimitedState() throws {
    let loadingFolder = try entry(
      rootPath: "/repo", absolutePath: "/repo/Loading", kind: .directory)
    let failedFolder = try entry(rootPath: "/repo", absolutePath: "/repo/Failed", kind: .directory)
    let unavailableFolder = try entry(
      rootPath: "/repo", absolutePath: "/repo/Unavailable", kind: .directory)
    let limitedFolder = try entry(
      rootPath: "/repo", absolutePath: "/repo/Limited", kind: .directory)
    let child = try entry(rootPath: "/repo", absolutePath: "/repo/Limited/Child.swift", kind: .file)
    let state = try panelState(
      rootPath: "/repo",
      entries: [loadingFolder, failedFolder, unavailableFolder, limitedFolder],
      directoryStates: [
        "/repo/Loading": .loading(
          requestIdentity(rootPath: "/repo", directoryPath: "/repo/Loading")),
        "/repo/Failed": .failed(
          .failedListing, requestIdentity(rootPath: "/repo", directoryPath: "/repo/Failed")),
        "/repo/Unavailable": .unavailable(.unreadable),
        "/repo/Limited": .loaded(
          FileTreeDirectoryListing(entries: [child], isLimited: true, totalEntryCount: 2_500),
          requestIdentity(rootPath: "/repo", directoryPath: "/repo/Limited")
        ),
      ],
      expandedEntryIDs: [loadingFolder.id, failedFolder.id, unavailableFolder.id, limitedFolder.id]
    )

    let model = FileTreePanelModel(state: state)

    XCTAssertEqual(model.row(id: loadingFolder.id)?.childState, .loading)
    XCTAssertEqual(model.row(id: failedFolder.id)?.childState, .failed(.failedListing))
    XCTAssertEqual(model.row(id: unavailableFolder.id)?.childState, .unavailable(.unreadable))
    XCTAssertEqual(
      model.row(id: limitedFolder.id)?.childState, .loaded(limited: true, totalEntryCount: 2_500))
  }

  func testKeyboardIntentsMoveSelectionExpandCollapseAndReturnPrimaryAction() throws {
    let folder = try entry(rootPath: "/repo", absolutePath: "/repo/Sources", kind: .directory)
    let file = try entry(rootPath: "/repo", absolutePath: "/repo/README.md", kind: .file)
    var runtimeState = try panelState(rootPath: "/repo", entries: [folder, file])
    var state = FileTreePanelViewState()

    var model = FileTreePanelModel(state: runtimeState)
    XCTAssertEqual(state.handle(.moveDown, model: model), .selected(folder.id))
    runtimeState.selectedEntryID = folder.id

    model = FileTreePanelModel(state: runtimeState)
    XCTAssertEqual(state.handle(.moveDown, model: model), .selected(file.id))
    runtimeState.selectedEntryID = file.id

    model = FileTreePanelModel(state: runtimeState)
    XCTAssertEqual(state.handle(.moveUp, model: model), .selected(folder.id))
    runtimeState.selectedEntryID = folder.id

    model = FileTreePanelModel(state: runtimeState)
    XCTAssertEqual(
      state.handle(.expandRight, model: model).actionRequest,
      model.openPreviewRequest(for: try XCTUnwrap(model.row(id: folder.id)))
    )
    XCTAssertEqual(state.handle(.collapseLeft, model: model), .none)
    XCTAssertEqual(
      state.handle(.primaryAction, model: model).actionRequest,
      model.openPreviewRequest(for: try XCTUnwrap(model.row(id: folder.id)))
    )

    runtimeState.selectedEntryID = file.id
    model = FileTreePanelModel(state: runtimeState)
    XCTAssertEqual(
      state.handle(.primaryAction, model: model).actionRequest,
      model.openPreviewRequest(for: try XCTUnwrap(model.row(id: file.id)))
    )
    XCTAssertEqual(state.handle(.refresh, model: model).actionRequest, model.refreshRequest())
  }

  func testKeyboardMoveDownSelectsThroughRuntimeSelectionClosure() throws {
    let folder = try entry(rootPath: "/repo", absolutePath: "/repo/Sources", kind: .directory)
    let file = try entry(rootPath: "/repo", absolutePath: "/repo/README.md", kind: .file)
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [folder, file]))
    var state = FileTreePanelViewState()
    var selectedEntryID: FileTreeEntryID?
    var dispatchedRequests: [ActionRequest] = []

    state.performKeyboardIntent(
      .moveDown,
      model: model,
      dispatch: { request in
        dispatchedRequests.append(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      selectEntry: { selectedEntryID = $0 }
    )

    XCTAssertEqual(selectedEntryID, folder.id)
    XCTAssertTrue(dispatchedRequests.isEmpty)
  }

  func testKeyboardActionsDispatchFromRuntimeOwnedSelectionWithoutCollapsingExpandedDirectory()
    throws
  {
    let folder = try entry(rootPath: "/repo", absolutePath: "/repo/Sources", kind: .directory)
    let file = try entry(rootPath: "/repo", absolutePath: "/repo/README.md", kind: .file)
    let model = FileTreePanelModel(
      state: try panelState(
        rootPath: "/repo",
        entries: [folder, file],
        expandedEntryIDs: [folder.id],
        selectedEntryID: folder.id
      )
    )
    var state = FileTreePanelViewState()
    var selectedEntryIDs: [FileTreeEntryID?] = []
    var dispatchedRequests: [ActionRequest] = []

    state.performKeyboardIntent(
      .expandRight,
      model: model,
      dispatch: { request in
        dispatchedRequests.append(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      selectEntry: { selectedEntryIDs.append($0) }
    )
    state.performKeyboardIntent(
      .expandRight,
      model: model,
      dispatch: { request in
        dispatchedRequests.append(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      selectEntry: { selectedEntryIDs.append($0) }
    )
    state.performKeyboardIntent(
      .collapseLeft,
      model: model,
      dispatch: { request in
        dispatchedRequests.append(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      selectEntry: { selectedEntryIDs.append($0) }
    )

    let selectedFileModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [folder, file], selectedEntryID: file.id)
    )
    state.performKeyboardIntent(
      .primaryAction,
      model: selectedFileModel,
      dispatch: { request in
        dispatchedRequests.append(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      selectEntry: { selectedEntryIDs.append($0) }
    )

    XCTAssertEqual(
      dispatchedRequests,
      [
        model.openPreviewRequest(for: try XCTUnwrap(model.row(id: folder.id))),
        selectedFileModel.openPreviewRequest(
          for: try XCTUnwrap(selectedFileModel.row(id: file.id))),
      ]
    )
    XCTAssertTrue(selectedEntryIDs.isEmpty)
  }

  func testKeyboardCollapseLeftSelectsNearestVisibleParentThroughRuntimeSelectionClosure() throws {
    let folder = try entry(rootPath: "/repo", absolutePath: "/repo/Sources", kind: .directory)
    let childFile = try entry(
      rootPath: "/repo", absolutePath: "/repo/Sources/App.swift", kind: .file)
    let childFolder = try entry(
      rootPath: "/repo", absolutePath: "/repo/Sources/Nested", kind: .directory)
    let model = FileTreePanelModel(
      state: try panelState(
        rootPath: "/repo",
        entries: [folder],
        directoryStates: [
          "/repo/Sources": .loaded(
            FileTreeDirectoryListing(
              entries: [childFile, childFolder], isLimited: false, totalEntryCount: 2),
            requestIdentity(rootPath: "/repo", directoryPath: "/repo/Sources")
          )
        ],
        expandedEntryIDs: [folder.id],
        selectedEntryID: childFolder.id
      )
    )
    var state = FileTreePanelViewState()
    var selectedEntryID: FileTreeEntryID?
    var dispatchedRequests: [ActionRequest] = []

    state.performKeyboardIntent(
      .collapseLeft,
      model: model,
      dispatch: { request in
        dispatchedRequests.append(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      selectEntry: { selectedEntryID = $0 }
    )

    XCTAssertEqual(selectedEntryID, folder.id)
    XCTAssertTrue(dispatchedRequests.isEmpty)
  }

  func testPrimaryActionForClickedRowDoesNotSelectRow() throws {
    let folder = try entry(rootPath: "/repo", absolutePath: "/repo/Sources", kind: .directory)
    let file = try entry(rootPath: "/repo", absolutePath: "/repo/README.md", kind: .file)
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [folder, file], selectedEntryID: folder.id)
    )
    var state = FileTreePanelViewState(selectedEntryID: folder.id)

    let result = state.primaryAction(rowID: file.id, model: model)

    XCTAssertEqual(
      result.actionRequest, model.openPreviewRequest(for: try XCTUnwrap(model.row(id: file.id))))
    XCTAssertEqual(state.selectedEntryID, folder.id)
  }

  func testEmptyQueryKeepsExistingTreeRows() throws {
    let treeFile = try entry(rootPath: "/repo", absolutePath: "/repo/README.md", kind: .file)
    let indexedFile = try searchResult(rootPath: "/repo", absolutePath: "/repo/Sources/App.swift")
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [treeFile]),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo", status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "app"),
        results: [
          indexedFile
        ])
    )
    let state = FileTreePanelViewState(searchQuery: "")

    XCTAssertEqual(model.visibleRows.map(\.entry.id), [treeFile.id])
    XCTAssertEqual(model.searchContent(for: state), .inactive)
  }

  func testNonEmptyQueryRendersIndexedResultsAndPreviewPayloads() throws {
    let treeFile = try entry(rootPath: "/repo", absolutePath: "/repo/TreeOnly.md", kind: .file)
    let readme = try searchResult(
      rootPath: "/repo",
      absolutePath: "/repo/README.md",
      byteSize: 42
    )
    let source = try searchResult(rootPath: "/repo", absolutePath: "/repo/Sources/App.swift")
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [treeFile]),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 2)),
        query: FileSearchQuery(rawText: "app"),
        results: [readme, source]
      )
    )
    let state = FileTreePanelViewState(searchQuery: "app")

    XCTAssertEqual(model.searchContent(for: state), .results(limited: false, totalResultCount: 2))
    XCTAssertEqual(model.visibleSearchRows(for: state).map(\.basename), ["README.md", "App.swift"])
    XCTAssertEqual(
      model.visibleSearchRows(for: state).map(\.relativePath), ["README.md", "Sources/App.swift"])
    XCTAssertEqual(model.visibleRows.map(\.entry.id), [treeFile.id])
    XCTAssertEqual(
      model.openPreviewRequest(for: try XCTUnwrap(model.visibleSearchRows(for: state).first)),
      ActionRequest(
        id: "file_preview.open",
        payload: ["path": .string("/repo/README.md"), "root_path": .string("/repo")]
      )
    )
  }

  func testSearchSelectionMovesDownAndClampsAtLastResult() throws {
    let first = try searchResult(rootPath: "/repo", absolutePath: "/repo/First.swift")
    let second = try searchResult(rootPath: "/repo", absolutePath: "/repo/Second.swift")
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 2)),
        query: FileSearchQuery(rawText: "swift"),
        results: [first, second]
      )
    )
    var state = FileTreePanelViewState(searchQuery: "swift")
    let rows = model.visibleSearchRows(for: state)

    XCTAssertEqual(state.moveSearchSelection(by: 1, model: model), rows[0].id)
    XCTAssertEqual(state.moveSearchSelection(by: 1, model: model), rows[1].id)
    XCTAssertEqual(state.moveSearchSelection(by: 1, model: model), rows[1].id)
  }

  func testSearchProjectionExcludesContainerResults() throws {
    let file = try searchResult(rootPath: "/repo", absolutePath: "/repo/File.swift")
    let directory = try searchResult(
      rootPath: "/repo",
      absolutePath: "/repo/Folder",
      kind: .directory
    )
    let package = try searchResult(
      rootPath: "/repo",
      absolutePath: "/repo/Bundle.app",
      kind: .package
    )
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 3)),
        query: FileSearchQuery(rawText: "file"),
        results: [directory, file, package]
      )
    )
    let state = FileTreePanelViewState(searchQuery: "file")

    XCTAssertEqual(model.visibleSearchRows(for: state).map(\.id), [file.record.id])
    XCTAssertEqual(
      model.searchContent(for: state),
      .results(limited: false, totalResultCount: 1)
    )
  }

  func testSearchRowPrimaryAndFileActionsTargetSourceNvimPane() throws {
    let result = try searchResult(rootPath: "/repo", absolutePath: "/repo/File.swift")
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", sourcePaneHasNvimContext: true),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "file"),
        results: [result]
      )
    )
    let row = try XCTUnwrap(
      model.visibleSearchRows(for: FileTreePanelViewState(searchQuery: "file")).first
    )

    XCTAssertEqual(
      model.primaryOpenRequest(for: row),
      ActionRequest(
        id: "tool.nvim.open_file",
        payload: [
          "path": .string("/repo/File.swift"),
          "mode": .string("current_window"),
          "pane_id": .string("pane"),
        ]
      )
    )
    XCTAssertEqual(
      model.openInNvimRequest(for: row, mode: .verticalSplit)?.payload,
      [
        "path": .string("/repo/File.swift"),
        "mode": .string("vertical_split"),
        "pane_id": .string("pane"),
      ]
    )
    XCTAssertEqual(
      model.copyPathRequest(for: row),
      ActionRequest(id: "file_tree.copy_path", payload: ["path": .string("/repo/File.swift")])
    )
    XCTAssertEqual(
      model.copyRelativePathRequest(for: row),
      ActionRequest(
        id: "file_tree.copy_relative_path",
        payload: ["path": .string("/repo/File.swift"), "root_path": .string("/repo")]
      )
    )
    XCTAssertEqual(
      model.revealInFinderRequest(for: row),
      ActionRequest(
        id: "file_tree.reveal_in_finder", payload: ["path": .string("/repo/File.swift")])
    )
    XCTAssertEqual(
      model.openExternallyRequest(for: row),
      ActionRequest(id: "file_tree.open_externally", payload: ["path": .string("/repo/File.swift")])
    )
  }

  func testSearchRowPrimaryFallsBackToPreviewWithoutNvim() throws {
    let result = try searchResult(rootPath: "/repo", absolutePath: "/repo/File.swift")
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "file"),
        results: [result]
      )
    )
    let row = try XCTUnwrap(
      model.visibleSearchRows(for: FileTreePanelViewState(searchQuery: "file")).first
    )

    XCTAssertEqual(model.primaryOpenRequest(for: row), model.openPreviewRequest(for: row))
  }

  func testSearchSelectionMovesUpFromNoSelectionToLastResult() throws {
    let first = try searchResult(rootPath: "/repo", absolutePath: "/repo/First.swift")
    let second = try searchResult(rootPath: "/repo", absolutePath: "/repo/Second.swift")
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 2)),
        query: FileSearchQuery(rawText: "swift"),
        results: [first, second]
      )
    )
    var state = FileTreePanelViewState(searchQuery: "swift")

    XCTAssertEqual(
      state.moveSearchSelection(by: -1, model: model),
      model.visibleSearchRows(for: state).last?.id
    )
  }

  func testSearchSelectionReconcilePreservesExistingIDOrFallsBackToFirstResult() throws {
    let first = try searchResult(rootPath: "/repo", absolutePath: "/repo/First.swift")
    let second = try searchResult(rootPath: "/repo", absolutePath: "/repo/Second.swift")
    let initialModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 2)),
        query: FileSearchQuery(rawText: "swift"),
        results: [first, second]
      )
    )
    var state = FileTreePanelViewState(
      selectedSearchResultID: second.record.id,
      searchQuery: "swift"
    )

    XCTAssertEqual(state.reconcileSearchSelection(model: initialModel), second.record.id)

    let refreshedModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "swift"),
        results: [first]
      )
    )

    XCTAssertEqual(state.reconcileSearchSelection(model: refreshedModel), first.record.id)
  }

  func testClearingSearchSelectionPreservesTreeSelectionAndReturnBuildsPreviewRequest() throws {
    let treeFile = try entry(rootPath: "/repo", absolutePath: "/repo/Tree.swift", kind: .file)
    let result = try searchResult(rootPath: "/repo", absolutePath: "/repo/Result.swift")
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [treeFile]),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "result"),
        results: [result]
      )
    )
    var state = FileTreePanelViewState(
      selectedEntryID: treeFile.id,
      selectedSearchResultID: result.record.id,
      searchQuery: "result"
    )

    XCTAssertEqual(
      state.selectedSearchResultPrimaryAction(model: model),
      ActionRequest(
        id: "file_preview.open",
        payload: ["path": .string("/repo/Result.swift"), "root_path": .string("/repo")]
      )
    )

    state.searchQuery = ""
    XCTAssertNil(state.reconcileSearchSelection(model: model))
    XCTAssertNil(state.selectedSearchResultID)
    XCTAssertEqual(state.selectedEntryID, treeFile.id)
  }

  func testSearchQueryHonorsCurrentTreeFilterFlags() throws {
    let state = FileTreePanelViewState(searchQuery: "read")
    let model = FileTreePanelModel(
      state: try panelState(
        rootPath: "/repo",
        filters: FileTreeFilters(showHiddenDotfiles: false, showStaticNoise: true)
      )
    )

    XCTAssertEqual(
      state.searchQueryRequest(model: model),
      FileSearchQuery(rawText: "read", includeHidden: false, includeStaticNoise: true)
    )

    let hiddenModel = FileTreePanelModel(
      state: try panelState(
        rootPath: "/repo",
        filters: FileTreeFilters(showHiddenDotfiles: true, showStaticNoise: false)
      )
    )

    XCTAssertEqual(
      state.searchQueryRequest(model: hiddenModel),
      FileSearchQuery(rawText: "read", includeHidden: true, includeStaticNoise: false)
    )
  }

  func testActiveSearchSynchronizationWaitsForCompatibleTargetAndIgnoresStatusChanges() throws {
    let state = FileTreePanelViewState(searchQuery: "read")
    let initiallyCompatibleModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .queued,
        query: FileSearchQuery(rawText: "read"),
        results: []
      )
    )
    let incompatibleModel = FileTreePanelModel(
      state: try panelState(rootPath: "/other"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "read"),
        results: [try searchResult(rootPath: "/repo", absolutePath: "/repo/README.md")]
      )
    )
    let sameRootOtherTabModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        workspaceTabID: "other-tab",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "read"),
        results: [try searchResult(rootPath: "/repo", absolutePath: "/repo/README.md")]
      )
    )
    let newlyCompatibleQueuedModel = FileTreePanelModel(
      state: try panelState(rootPath: "/other"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/other",
        status: .queued,
        query: FileSearchQuery(rawText: "read"),
        results: []
      )
    )
    let newlyCompatibleReadyModel = FileTreePanelModel(
      state: try panelState(rootPath: "/other"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/other",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "read"),
        results: []
      )
    )

    XCTAssertNotNil(initiallyCompatibleModel.searchReissueToken(for: state))
    XCTAssertNil(incompatibleModel.searchReissueToken(for: state))
    XCTAssertTrue(incompatibleModel.visibleSearchRows(for: state).isEmpty)
    XCTAssertNil(sameRootOtherTabModel.searchReissueToken(for: state))
    XCTAssertTrue(sameRootOtherTabModel.visibleSearchRows(for: state).isEmpty)
    XCTAssertNotNil(newlyCompatibleQueuedModel.searchReissueToken(for: state))
    XCTAssertEqual(
      newlyCompatibleQueuedModel.searchReissueToken(for: state),
      newlyCompatibleReadyModel.searchReissueToken(for: state)
    )
    XCTAssertNotEqual(
      newlyCompatibleReadyModel.searchReissueToken(for: state),
      newlyCompatibleReadyModel.searchReissueToken(
        for: FileTreePanelViewState(searchQuery: "other")
      )
    )
    XCTAssertNil(
      newlyCompatibleReadyModel.searchReissueToken(for: FileTreePanelViewState(searchQuery: "")))
  }

  func testLimitedAndFailedIndexStatesAreVisibleWithoutBlankingTreeRows() throws {
    let treeFile = try entry(rootPath: "/repo", absolutePath: "/repo/TreeOnly.md", kind: .file)
    let result = try searchResult(rootPath: "/repo", absolutePath: "/repo/README.md")
    let limitedModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [treeFile]),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .limited(.init(indexedCount: 1, limitReasons: [.recordCount])),
        query: FileSearchQuery(rawText: "read"),
        results: [result]
      )
    )
    let failedModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [treeFile]),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .failed(.failedQuery, .init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "read"),
        results: [result],
        hasAcceptedQueryPresentation: true
      )
    )
    let state = FileTreePanelViewState(searchQuery: "read")

    XCTAssertEqual(
      limitedModel.searchContent(for: state), .results(limited: true, totalResultCount: 1))
    XCTAssertEqual(
      failedModel.searchContent(for: state),
      .results(limited: false, totalResultCount: 1))
    XCTAssertEqual(failedModel.searchStatusLabel(for: state), "Failed")
    XCTAssertEqual(failedModel.visibleSearchRows(for: state).map(\.relativePath), ["README.md"])
    XCTAssertEqual(limitedModel.visibleRows.map(\.entry.id), [treeFile.id])
    XCTAssertEqual(failedModel.visibleRows.map(\.entry.id), [treeFile.id])
  }

  func testStaleEmptyIndexStateDoesNotRenderReadyEmptyMessage() throws {
    let treeFile = try entry(rootPath: "/repo", absolutePath: "/repo/TreeOnly.md", kind: .file)
    let readyModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [treeFile]),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 0)),
        query: FileSearchQuery(rawText: "missing"),
        results: []
      )
    )
    let staleModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo", entries: [treeFile]),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .stale(.init(indexedCount: 7)),
        query: FileSearchQuery(rawText: "missing"),
        results: []
      )
    )
    let state = FileTreePanelViewState(searchQuery: "missing")

    XCTAssertEqual(readyModel.searchContent(for: state), .message(title: "No results", detail: nil))
    XCTAssertEqual(
      staleModel.searchContent(for: state),
      .message(title: "Stale results", detail: "Index refresh pending"))
    XCTAssertEqual(staleModel.searchStatusLabel(for: state), "Stale")
    XCTAssertEqual(staleModel.visibleRows.map(\.entry.id), [treeFile.id])
  }

  func testPendingReadyIndexSearchRendersSearchingUntilEmptyResultCompletes() throws {
    let state = FileTreePanelViewState(searchQuery: "missing")
    let pendingModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 4)),
        query: FileSearchQuery(rawText: "missing"),
        hasAcceptedQueryPresentation: false,
        isSearching: true
      )
    )
    let completedModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 4)),
        query: FileSearchQuery(rawText: "missing"),
        hasAcceptedQueryPresentation: true
      )
    )
    let limitedPendingModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .limited(.init(indexedCount: 4, limitReasons: [.recordCount])),
        query: FileSearchQuery(rawText: "missing"),
        hasAcceptedQueryPresentation: false,
        isSearching: true
      )
    )
    let indexingCompletedModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .indexing(.init(indexedCount: 4)),
        query: FileSearchQuery(rawText: "missing"),
        hasAcceptedQueryPresentation: true
      )
    )
    let indexingPendingModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .indexing(.init(indexedCount: 4)),
        query: FileSearchQuery(rawText: "missing"),
        hasAcceptedQueryPresentation: false,
        isSearching: true
      )
    )

    XCTAssertEqual(
      pendingModel.searchContent(for: state),
      .message(title: "Searching files", detail: nil)
    )
    XCTAssertEqual(
      completedModel.searchContent(for: state),
      .message(title: "No results", detail: nil)
    )
    XCTAssertEqual(
      limitedPendingModel.searchContent(for: state),
      .message(title: "Searching files", detail: nil)
    )
    XCTAssertEqual(
      indexingCompletedModel.searchContent(for: state),
      .message(title: "Indexing files", detail: nil)
    )
    XCTAssertEqual(
      indexingPendingModel.searchContent(for: state),
      .message(title: "Indexing files", detail: nil)
    )
  }

  func testSameQueryPendingGenerationHidesStaleRowsAndActionsUntilAccepted() throws {
    let staleResult = try searchResult(
      rootPath: "/repo", absolutePath: "/repo/Stale.swift")
    let pendingModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "same"),
        results: [staleResult],
        hasAcceptedQueryPresentation: false,
        isSearching: true
      )
    )
    let acceptedModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "same"),
        results: [staleResult],
        hasAcceptedQueryPresentation: true
      )
    )
    var state = FileTreePanelViewState(
      selectedSearchResultID: staleResult.record.id,
      searchQuery: "same"
    )

    XCTAssertEqual(pendingModel.visibleSearchRows(for: state), [])
    XCTAssertNil(state.selectedSearchResultPrimaryAction(model: pendingModel))
    XCTAssertNil(state.reconcileSearchSelection(model: pendingModel))
    XCTAssertEqual(acceptedModel.visibleSearchRows(for: state).map(\.id), [staleResult.record.id])
    state.selectedSearchResultID = staleResult.record.id
    XCTAssertNotNil(state.selectedSearchResultPrimaryAction(model: acceptedModel))
  }

  func testMismatchedSearchSnapshotQueryAndFiltersHideOldRows() throws {
    let oldResult = try searchResult(rootPath: "/repo", absolutePath: "/repo/README.md")
    let queryMismatchModel = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "read"),
        results: [oldResult]
      )
    )
    let filterMismatchModel = FileTreePanelModel(
      state: try panelState(
        rootPath: "/repo",
        filters: FileTreeFilters(showHiddenDotfiles: true, showStaticNoise: false)
      ),
      searchSnapshot: try searchSnapshot(
        rootPath: "/repo",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "read", includeHidden: false, includeStaticNoise: false),
        results: [oldResult]
      )
    )
    let changedQueryState = FileTreePanelViewState(searchQuery: "app")
    let changedFilterState = FileTreePanelViewState(searchQuery: "read")

    XCTAssertEqual(queryMismatchModel.visibleSearchRows(for: changedQueryState), [])
    XCTAssertEqual(
      queryMismatchModel.searchContent(for: changedQueryState),
      .message(title: "Searching files", detail: nil)
    )
    XCTAssertNil(queryMismatchModel.visibleSearchRows(for: changedQueryState).first)

    XCTAssertEqual(filterMismatchModel.visibleSearchRows(for: changedFilterState), [])
    XCTAssertEqual(
      filterMismatchModel.searchContent(for: changedFilterState),
      .message(title: "Searching files", detail: nil)
    )
    XCTAssertNil(filterMismatchModel.visibleSearchRows(for: changedFilterState).first)
  }

  func testMismatchedSearchSnapshotRootHidesOldRowsWhileSearching() throws {
    let oldResult = try searchResult(rootPath: "/other", absolutePath: "/other/README.md")
    let model = FileTreePanelModel(
      state: try panelState(rootPath: "/repo"),
      searchSnapshot: try searchSnapshot(
        rootPath: "/other",
        status: .ready(.init(indexedCount: 1)),
        query: FileSearchQuery(rawText: "read"),
        results: [oldResult]
      )
    )
    let state = FileTreePanelViewState(searchQuery: "read")

    XCTAssertEqual(model.visibleSearchRows(for: state), [])
    XCTAssertEqual(
      model.searchContent(for: state),
      .message(title: "Searching files", detail: nil)
    )
    XCTAssertNil(model.visibleSearchRows(for: state).first)
  }

  private func panelState(
    rootPath: String,
    entries: [FileTreeEntry] = [],
    directoryStates: [String: FileTreeDirectoryState] = [:],
    expandedEntryIDs: Set<FileTreeEntryID> = [],
    selectedEntryID: FileTreeEntryID? = nil,
    filters: FileTreeFilters = FileTreeFilters(),
    sourcePaneHasNvimContext: Bool = false
  ) throws -> FileTreePanelState {
    let context = try rootContext(
      rootPath: rootPath,
      sourcePaneHasNvimContext: sourcePaneHasNvimContext
    )
    let identity = try requestIdentity(rootPath: rootPath, directoryPath: rootPath)
    let rootDirectoryState = FileTreeDirectoryState.loaded(
      FileTreeDirectoryListing(
        entries: entries,
        isLimited: false,
        totalEntryCount: entries.count
      ),
      identity
    )
    return FileTreePanelState(
      rootContext: context,
      directoryState: rootDirectoryState,
      directoryStates: directoryStates.merging([rootPath: rootDirectoryState]) { current, _ in
        current
      },
      expandedEntryIDs: expandedEntryIDs,
      selectedEntryID: selectedEntryID,
      filters: filters
    )
  }

  private func rootContext(
    rootPath: String,
    sourcePaneHasNvimContext: Bool = false
  ) throws -> FileTreeRootContext {
    try FileTreeRootContext(
      workspaceID: "workspace",
      workspaceTabID: "tab",
      rootPath: rootPath,
      sourcePaneContentID: "pane",
      sourcePaneTitle: "Terminal",
      sourcePaneIndex: 2,
      sourcePaneHasNvimContext: sourcePaneHasNvimContext
    )
  }

  private func requestIdentity(
    rootPath: String = "/repo",
    directoryPath: String
  ) throws -> FileTreeRequestIdentity {
    try FileTreeRequestIdentity(
      workspaceID: "workspace",
      workspaceTabID: "tab",
      panelMode: .files,
      rootPath: rootPath,
      directoryPath: directoryPath,
      sourcePaneContentID: "pane",
      contextGeneration: .initial,
      requestID: "request"
    )
  }

  private func entry(
    rootPath: String,
    absolutePath: String,
    kind: FileTreeEntryKind
  ) throws -> FileTreeEntry {
    try FileTreeEntry(rootPath: rootPath, absolutePath: absolutePath, kind: kind)
  }

  private func searchSnapshot(
    rootPath: String,
    workspaceTabID: WorkspaceTabID = "tab",
    status: FileSearchIndexStatus,
    query: FileSearchQuery = FileSearchQuery(rawText: ""),
    results: [FileSearchResult] = [],
    hasAcceptedQueryPresentation: Bool = true,
    isSearching: Bool = false
  ) throws -> FileTreePanelSearchSnapshot {
    FileTreePanelSearchSnapshot(
      identity: FileTreePanelSearchIdentity(
        workspaceID: "workspace",
        workspaceTabID: workspaceTabID,
        rootPath: rootPath,
        sourcePaneContentID: "pane",
        rootGeneration: .initial
      ),
      status: status,
      query: query,
      results: results,
      hasAcceptedQueryPresentation: hasAcceptedQueryPresentation,
      isSearching: isSearching
    )
  }

  private func searchResult(
    rootPath: String,
    absolutePath: String,
    kind: FileTreeEntryKind = .file,
    byteSize: Int? = nil
  ) throws -> FileSearchResult {
    try FileSearchResult(
      record: FileSearchRecord(
        rootPath: rootPath,
        absolutePath: absolutePath,
        kind: kind,
        byteSize: byteSize
      ),
      score: 100
    )
  }
}
