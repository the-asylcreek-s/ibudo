import IbudoCore
import Testing

@MainActor
struct CopyFolderScannerTests {
  @MainActor
  private final class Source {
    var listings: [String: UploadPickerListing] = [:]
    var listed: [String] = []
    var running = 0
    var peak = 0
    var onList: ((String) throws -> Void)?

    private(set) var scanner: CopyFolderScanner!

    init() {
      scanner = CopyFolderScanner { [unowned self] in try await list($0) }
    }

    private func list(_ path: String) async throws -> UploadPickerListing {
      listed.append(path)
      running += 1
      defer { running -= 1 }
      peak = max(peak, running)
      for _ in 0..<10 { await Task.yield() }
      try onList?(path)
      return try #require(listings[path])
    }

    func scan(
      excluded: Set<String> = [], filters: FileTreeFilters = FileTreeFilters()
    ) async throws -> CopyFolderContents {
      try await scanner.contents(of: folder("/s"), excluded: excluded, filters: filters)
    }
  }

  private struct Denied: Error {}

  @Test func listsNestedAndEmptyFoldersParentsFirst() async throws {
    let source = Source()
    source.listings = [
      "/s": .init([folder("/s/b"), folder("/s/a"), file("/s/z", size: 2)]),
      "/s/a": .init([folder("/s/a/empty"), file("/s/a/y", size: 3)]),
      "/s/a/empty": .init([]),
      "/s/b": .init([file("/s/b/x", size: 4)]),
    ]
    let contents = try await source.scan()
    #expect(contents.folders == ["/s", "/s/a", "/s/a/empty", "/s/b"])
    #expect(contents.files.map(\.path) == ["/s/a/y", "/s/b/x", "/s/z"])
    #expect(contents.bytes == 9)
    #expect(contents.links == 0)
    #expect(contents.hidden.isEmpty)
  }

  @Test func leavesOutExclusionsAndFilteredNames() async throws {
    let source = Source()
    source.listings = [
      "/s": .init(
        [folder("/s/skipped"), folder("/s/node_modules"), file("/s/.env"), file("/s/kept")],
        links: ["link", ".hidden-link"]),
      "/s/node_modules": .init([file("/s/node_modules/dep")]),
    ]
    let contents = try await source.scan(excluded: ["/s/skipped"])
    #expect(source.listed == ["/s"])
    #expect(contents.folders == ["/s"])
    #expect(contents.files.map(\.path) == ["/s/kept"])
    #expect(contents.links == 1)
    #expect(contents.hidden == ["node_modules", ".env"])

    let unfiltered = try await source.scan(
      excluded: ["/s/skipped", "/s/.env"],
      filters: FileTreeFilters(showHiddenDotfiles: true, showStaticNoise: true))
    #expect(source.listed == ["/s", "/s/node_modules"])
    #expect(unfiltered.files.map(\.path) == ["/s/kept", "/s/node_modules/dep"])
    #expect(unfiltered.links == 2)
    #expect(unfiltered.hidden.isEmpty)
  }

  @Test func leavesOutNamesWithControlCharacters() async throws {
    let source = Source()
    let family = "👨\u{200D}👩\u{200D}👧"
    source.listings = ["/s": .init([file("/s/Icon\r"), folder("/s/a\nb"), file("/s/\(family)")])]
    let contents = try await source.scan()
    #expect(contents.folders == ["/s"])
    #expect(contents.files.map(\.name) == [family])
    #expect(contents.hidden == ["Icon", "ab"])
  }

  @Test func listsAgainOnlyWhatIsNewOrForgotten() async throws {
    let source = Source()
    source.listings = [
      "/s": .init([folder("/s/a"), folder("/s/a-b")]),
      "/s/a": .init([folder("/s/a/c")]),
      "/s/a/c": .init([]),
      "/s/a-b": .init([]),
    ]
    _ = try await source.scan(excluded: ["/s/a-b"])
    source.listed = []
    _ = try await source.scan()
    #expect(source.listed == ["/s/a-b"])
    source.listed = []
    _ = try await source.scan(excluded: ["/s/a/c"])
    #expect(source.listed.isEmpty)
    source.scanner.forget("/s/a")
    _ = try await source.scan()
    #expect(source.listed == ["/s/a", "/s/a/c"])
  }

  @Test func failsOnACutShortListing() async {
    let source = Source()
    source.listings = [
      "/s": .init([folder("/s/big"), file("/s/kept")]),
      "/s/big": .init([file("/s/big/first")], limitedTotal: 5_000),
    ]
    do {
      _ = try await source.scan()
      Issue.record("Expected the scan to fail")
    } catch CopyFolderScanError.incomplete(let path, let total) {
      #expect(path == "/s/big")
      #expect(total == 5_000)
    } catch {
      Issue.record(error)
    }
  }

  @Test func failsOnAnUnreadableSubfolder() async {
    let source = Source()
    source.listings = ["/s": .init([folder("/s/locked")])]
    source.onList = { if $0 == "/s/locked" { throw Denied() } }
    do {
      _ = try await source.scan()
      Issue.record("Expected the scan to fail")
    } catch CopyFolderScanError.unreadable(let path, let underlying) {
      #expect(path == "/s/locked")
      #expect(underlying is Denied)
    } catch {
      Issue.record(error)
    }
  }

  @Test func stopsListingPastTheFileLimit() async throws {
    let source = Source()
    let files = (0..<CopyFolderScanner.maximumFiles).map { file("/s/\($0)") }
    source.listings = ["/s": .init(files), "/s/more": .init([])]
    #expect(try await source.scan().files.count == 10_000)

    source.scanner.forget("/s")
    source.listed = []
    source.listings["/s"] = .init(files + [file("/s/extra"), folder("/s/more")])
    do {
      _ = try await source.scan()
      Issue.record("Expected the scan to fail")
    } catch CopyFolderScanError.tooManyFiles {
      #expect(source.listed == ["/s"])
    } catch {
      Issue.record(error)
    }
  }

  @Test(arguments: [false, true])
  func cancellationStopsListing(listingFails: Bool) async {
    let source = Source()
    source.listings = ["/s": .init([folder("/s/a")]), "/s/a": .init([])]
    var scan: Task<CopyFolderContents, any Error>?
    source.onList = { _ in
      scan?.cancel()
      if listingFails { throw Denied() }
    }
    scan = Task { try await source.scan() }
    await #expect(throws: CancellationError.self) { _ = try await scan?.value }
    #expect(source.listed == ["/s"])
  }

  @Test func listsAtMostFourFoldersAtOnce() async throws {
    let source = Source()
    let folders = (0..<9).map { folder("/s/\($0)") }
    source.listings = ["/s": .init(folders)]
    for folder in folders { source.listings[folder.path] = .init([]) }
    #expect(try await source.scan().folders.count == 10)
    #expect(source.peak == 4)
  }
}

private func folder(_ path: String) -> UploadPickerEntry {
  entry(path, directory: true, size: 0)
}

private func file(_ path: String, size: Int64 = 1) -> UploadPickerEntry {
  entry(path, directory: false, size: size)
}

private func entry(_ path: String, directory: Bool, size: Int64) -> UploadPickerEntry {
  UploadPickerEntry(
    path: path, name: String(path.split(separator: "/").last ?? ""), isDirectory: directory,
    size: size)
}
