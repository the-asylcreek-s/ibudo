import Foundation
import IbudoCore
import IbudoServices

/// Host I/O dependencies. Production uses the socket owner; tests may supply
/// isolated readers without changing the runtime's routing behavior.
struct FilesRuntimeServices {
  let preview: LocalFilePreviewRuntimeLoader
  let tree: LocalFileTreeRuntimeLoader
  let index: FileSearchRuntimeIndexer
  let watch: LocalFileWatchStarter
  let server: ServerFilesService?
  /// Follows a built index's changes; nil where nothing reports them.
  var indexChanges: FileSearchRuntimeFeedFetcher?

  static func server(_ service: ServerFilesService) -> Self {
    Self(
      preview: { await ServerFilePreviewService(service: service).load($0) },
      tree: { await service.list($0) }, index: { await service.rebuild($0) },
      watch: {
        await LocalFileWatchService(source: ServerFilesWatchSource(service: service)).startWatching(
          $0)
      },
      server: service,
      indexChanges: { root, token in
        try await service.indexChanges(
          rootPath: root.rootPath, token: token, generation: root.indexGeneration)
      })
  }
}
