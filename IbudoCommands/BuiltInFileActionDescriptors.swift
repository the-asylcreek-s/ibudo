import Foundation
import IbudoCore

extension BuiltInActions {
  private static let filePreviewOpenPayloadSchema = ActionPayloadSchema(fields: [
    "path": ActionPayloadField(.string),
    "root_path": ActionPayloadField(.string, required: false),
    "line": ActionPayloadField(.number, required: false),
  ])

  private static let filePreviewPanePayloadSchema = ActionPayloadSchema(fields: [
    "pane_id": ActionPayloadField(.string, required: false)
  ])

  private static let filePreviewOpenSiblingPayloadSchema = ActionPayloadSchema(fields: [
    "pane_id": ActionPayloadField(.string),
    "path": ActionPayloadField(.string),
  ])

  private static let fileTreeOpenPayloadSchema = ActionPayloadSchema(fields: [
    "path": ActionPayloadField(.string),
    "root_path": ActionPayloadField(.string, required: false),
    "remote_root_id": ActionPayloadField(.string, required: false),
  ])

  private static let fileTreeOptionalPathPayloadSchema = ActionPayloadSchema(fields: [
    "path": ActionPayloadField(.string, required: false),
    "remote_root_id": ActionPayloadField(.string, required: false),
  ])

  private static let fileTreePathPayloadSchema = ActionPayloadSchema(fields: [
    "path": ActionPayloadField(.string),
    "remote_root_id": ActionPayloadField(.string, required: false),
  ])

  private static let fileTreeRelativePathPayloadSchema = ActionPayloadSchema(fields: [
    "path": ActionPayloadField(.string),
    "root_path": ActionPayloadField(.string),
    "remote_root_id": ActionPayloadField(.string, required: false),
  ])

  static func filePreviewDescriptors(actions: FilePreviewActionHandlers)
    -> [ActionDescriptor]
  {
    [
      descriptor(
        id: "file_preview.choose_local_file",
        title: "Open Local File Preview",
        category: .filePreview,
        context: .workspaceTab,
        availability: actions.chooseLocalFileAvailability,
        handler: { request, context, _ in actions.chooseLocalFile(request, context) }
      ),
      descriptor(
        id: "file_preview.open",
        title: "Open File Preview",
        category: .filePreview,
        context: .workspaceTab,
        payloadSchema: filePreviewOpenPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.openAvailability,
        asyncHandler: actions.openAsync,
        handler: { request, context, _ in actions.open(request, context) }
      ),
      descriptor(
        id: "file_preview.refresh",
        title: "Refresh Preview",
        category: .filePreview,
        context: .filePreviewPane,
        payloadSchema: filePreviewPanePayloadSchema,
        availability: actions.refreshAvailability,
        handler: { request, context, _ in actions.refresh(request, context) }
      ),
      descriptor(
        id: "file_preview.copy_path",
        title: "Copy Preview Path",
        category: .filePreview,
        context: .filePreviewPane,
        payloadSchema: filePreviewPanePayloadSchema,
        availability: actions.copyPathAvailability,
        handler: { request, context, _ in actions.copyPath(request, context) }
      ),
      descriptor(
        id: "file_preview.copy_selection",
        title: "Copy Preview Selection",
        category: .filePreview,
        context: .filePreviewPane,
        payloadSchema: filePreviewPanePayloadSchema,
        availability: actions.copySelectionAvailability,
        handler: { request, context, _ in actions.copySelection(request, context) }
      ),
      descriptor(
        id: "file_preview.reveal_in_finder",
        title: "Reveal Preview in Finder",
        category: .filePreview,
        context: .filePreviewPane,
        payloadSchema: filePreviewPanePayloadSchema,
        availability: actions.revealInFinderAvailability,
        handler: { request, context, _ in actions.revealInFinder(request, context) }
      ),
      descriptor(
        id: "file_preview.open_externally",
        title: "Open Preview Externally",
        category: .filePreview,
        context: .filePreviewPane,
        payloadSchema: filePreviewPanePayloadSchema,
        availability: actions.openExternallyAvailability,
        handler: { request, context, _ in actions.openExternally(request, context) }
      ),
      descriptor(
        id: "file_preview.open_remote_sibling",
        title: "Open Remote File Preview",
        category: .filePreview,
        context: .filePreviewPane,
        payloadSchema: filePreviewOpenSiblingPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.openRemoteSiblingAvailability,
        handler: { request, context, _ in actions.openRemoteSibling(request, context) }
      ),
      descriptor(
        id: "file_preview.download",
        title: "Download Preview File",
        category: .filePreview,
        context: .filePreviewPane,
        payloadSchema: filePreviewPanePayloadSchema,
        availability: actions.downloadAvailability,
        handler: { request, context, _ in actions.download(request, context) }
      ),
      descriptor(
        id: "file_preview.toggle_wrap",
        title: "Toggle Text Wrap in Preview",
        category: .filePreview,
        context: .filePreviewPane,
        payloadSchema: filePreviewPanePayloadSchema,
        availability: actions.textToggleAvailability,
        handler: { request, context, _ in actions.toggleText(request, context) }
      ),
      descriptor(
        id: "file_preview.toggle_markdown",
        title: "Toggle Markdown Preview",
        category: .filePreview,
        context: .filePreviewPane,
        payloadSchema: filePreviewPanePayloadSchema,
        availability: actions.textToggleAvailability,
        handler: { request, context, _ in actions.toggleText(request, context) }
      ),
    ]
  }

  static func fileTreeDescriptors(actions: FileTreeActionHandlers) -> [ActionDescriptor] {
    [
      descriptor(
        id: "file_tree.open_preview",
        title: "Open Preview",
        category: .fileTree,
        context: .fileTreePanel,
        payloadSchema: fileTreeOpenPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.openPreviewAvailability,
        handler: { request, context, _ in actions.openPreview(request, context) }
      ),
      descriptor(
        id: "file_tree.refresh",
        title: "Refresh Files",
        category: .fileTree,
        context: .fileTreePanel,
        payloadSchema: fileTreeOptionalPathPayloadSchema,
        availability: actions.refreshAvailability,
        handler: { request, context, _ in actions.refresh(request, context) }
      ),
      descriptor(
        id: "file_tree.copy_path",
        title: "Copy Path",
        category: .fileTree,
        context: .fileTreePanel,
        payloadSchema: fileTreePathPayloadSchema,
        sideEffects: [.mutatesExternalState],
        availability: actions.copyPathAvailability,
        handler: { request, context, _ in actions.copyPath(request, context) }
      ),
      descriptor(
        id: "file_tree.copy_relative_path",
        title: "Copy Relative Path",
        category: .fileTree,
        context: .fileTreePanel,
        payloadSchema: fileTreeRelativePathPayloadSchema,
        sideEffects: [.mutatesExternalState],
        availability: actions.copyRelativePathAvailability,
        handler: { request, context, _ in actions.copyRelativePath(request, context) }
      ),
      descriptor(
        id: "file_tree.reveal_in_finder",
        title: "Reveal in Finder",
        category: .fileTree,
        context: .fileTreePanel,
        payloadSchema: fileTreePathPayloadSchema,
        sideEffects: [.mutatesExternalState],
        availability: actions.revealInFinderAvailability,
        handler: { request, context, _ in actions.revealInFinder(request, context) }
      ),
      descriptor(
        id: "file_tree.open_externally",
        title: "Open Externally",
        category: .fileTree,
        context: .fileTreePanel,
        payloadSchema: fileTreePathPayloadSchema,
        sideEffects: [.mutatesExternalState],
        availability: actions.openExternallyAvailability,
        handler: { request, context, _ in actions.openExternally(request, context) }
      ),
      descriptor(
        id: "file_tree.toggle_dotfiles",
        title: "Toggle Dotfiles in Files Panel",
        category: .fileTree,
        context: .fileTreePanel,
        availability: actions.toggleDotfilesAvailability,
        handler: { request, context, _ in actions.toggleDotfiles(request, context) }
      ),
      descriptor(
        id: "file_tree.toggle_noise",
        title: "Toggle Noise in Files Panel",
        category: .fileTree,
        context: .fileTreePanel,
        availability: actions.toggleNoiseAvailability,
        handler: { request, context, _ in actions.toggleNoise(request, context) }
      ),
    ]
  }

  static func fileSearchDiagnosticDescriptors(
    actions: FileSearchDiagnosticActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "diagnostics.rebuild_indexes",
        title: "Rebuild File Search Index",
        keywords: ["indexes"],
        category: .diagnostics,
        context: .workspaceTab,
        recordsActivity: true,
        availability: actions.rebuildIndexesAvailability,
        handler: { request, context, _ in actions.rebuildIndexes(request, context) }
      ),
      descriptor(
        id: "diagnostics.reset_file_search_index",
        title: "Clear File Search Index",
        keywords: ["reset"],
        category: .diagnostics,
        context: .workspaceTab,
        recordsActivity: true,
        availability: actions.resetFileSearchIndexAvailability,
        handler: { request, context, _ in actions.resetFileSearchIndex(request, context) }
      ),
    ]
  }
}
