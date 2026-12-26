import Foundation

public struct CopyFolderContents: Sendable {
  /// Source paths, the ticked folder first and every parent before its children.
  public let folders: [String]
  public let files: [UploadPickerEntry]
  public let bytes: Int64
  public let links: Int
  /// Names of the files and folders left out by the filters, or because of a control character,
  /// such as Finder's custom icon file `Icon\r`.
  public let hidden: Set<String>
}

/// One ticked file or folder. `contents` is nil for a file.
public struct CopyItem: Sendable {
  public let entry: UploadPickerEntry
  public let contents: CopyFolderContents?

  public init(entry: UploadPickerEntry, contents: CopyFolderContents? = nil) {
    self.entry = entry
    self.contents = contents
  }
}

public enum CopyFolderScanError: Error {
  case tooManyFiles
  case incomplete(path: String, total: Int)
  case unreadable(path: String, underlying: any Error)
}

/// Lists a ticked folder completely before anything is copied, so that a folder is never copied in part.
@MainActor
public final class CopyFolderScanner {
  public static let maximumFiles = 10_000
  private static let maximumListings = 4

  private let list: @MainActor (String) async throws -> UploadPickerListing
  private var listings: [String: UploadPickerListing] = [:]

  public init(list: @escaping @MainActor (String) async throws -> UploadPickerListing) {
    self.list = list
  }

  public func forget(_ path: String) {
    listings = listings.filter { !CopySelection.contains(path, $0.key) }
  }

  public func contents(
    of folder: UploadPickerEntry, excluded: Set<String>, filters: FileTreeFilters
  ) async throws -> CopyFolderContents {
    var folders = [folder.path]
    var files: [UploadPickerEntry] = []
    var links = 0
    var hidden: Set<String> = []

    func add(_ listing: UploadPickerListing, of path: String) throws {
      if let total = listing.limitedTotal {
        throw CopyFolderScanError.incomplete(path: path, total: total)
      }
      links += listing.links.filter { !filters.hides($0) }.count
      for entry in listing.entries where !excluded.contains(entry.path) {
        if !SSHRemoteFilesRequest.isValidPath("/" + entry.name) {
          hidden.insert(entry.name.components(separatedBy: .controlCharacters).joined())
        } else if filters.hides(entry.name) {
          hidden.insert(entry.name)
        } else if entry.isDirectory {
          folders.append(entry.path)
        } else {
          files.append(entry)
        }
      }
      if files.count > Self.maximumFiles { throw CopyFolderScanError.tooManyFiles }
    }

    try await withThrowingTaskGroup(of: (String, UploadPickerListing).self) { group in
      var next = 0
      var running = 0
      while true {
        while next < folders.count, running < Self.maximumListings {
          let path = folders[next]
          next += 1
          if let listing = listings[path] {
            try add(listing, of: path)
          } else {
            running += 1
            group.addTask { [list] in
              do {
                return (path, try await list(path))
              } catch {
                try Task.checkCancellation()
                throw CopyFolderScanError.unreadable(path: path, underlying: error)
              }
            }
          }
        }
        guard let (path, listing) = try await group.next() else { break }
        try Task.checkCancellation()
        running -= 1
        listings[path] = listing
        try add(listing, of: path)
      }
    }

    return CopyFolderContents(
      folders: folders.sorted(), files: files.sorted { $0.path < $1.path },
      bytes: files.reduce(0) { $0 + $1.size }, links: links, hidden: hidden)
  }
}
