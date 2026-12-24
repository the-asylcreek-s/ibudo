import Foundation

public struct OpenVSXSearchResults: Sendable, Equatable {
  public let extensions: [OpenVSXExtension]
  /// Matches whose details could not be loaded.
  public let failedCount: Int

  public init(extensions: [OpenVSXExtension] = [], failedCount: Int = 0) {
    self.extensions = extensions
    self.failedCount = failedCount
  }
}

/// Searches Open VSX for colour themes and turns one into a `ThemeDefinition`. Stateless: the caller
/// debounces and cancels.
///
/// Every URL is built from constants plus validated segments; no URL from a response is followed.
/// An extension is mapped as a virtual file system rooted at `file:///extension/`, so the mapper's
/// root check also bounds what a theme's `include` can ask for.
public struct OpenVSXThemeClient: Sendable {
  static let searchLimit = 512 * 1024
  static let fileLimit = 256 * 1024
  static let maxVariantsPerExtension = 40
  /// The mapper follows at most 8 includes, so a chain needs at most 9 files.
  private static let maxFileFetches = 12
  private static let root = URL(fileURLWithPath: "/extension", isDirectory: true)
  private static let manifestFile = root.appendingPathComponent("package.json")
  private static let apiBase = "https://open-vsx.org/api/"
  private static let unpkgBase = "https://open-vsx.org/vscode/unpkg/"

  private let fetch: OpenVSXFetch

  public init(fetch: @escaping OpenVSXFetch = OpenVSXHTTP.fetch()) {
    self.fetch = fetch
  }

  // MARK: - Search

  /// Extensions in search order, each with its theme variants in manifest order. Extensions that
  /// contribute no theme are left out; those that cannot be expanded are counted.
  public func search(_ query: String, limit: Int = 8) async throws -> OpenVSXSearchResults {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return OpenVSXSearchResults() }
    let size = max(1, limit)
    let url = URL(
      string: "\(Self.apiBase)-/search?query=\(Self.encodeQuery(trimmed))&category=Themes&size=\(size)")
    guard let url else { throw OpenVSXError.invalidResponse }
    let response: OpenVSXSearchResponse = try await decode(url, maxBytes: Self.searchLimit)

    let hits = response.extensions.prefix(size).filter {
      Self.isSafeSegment($0.namespace) && Self.isSafeSegment($0.name)
        && Self.isSafeSegment($0.version, allowingPlus: true)
        && $0.namespace.lowercased() != "vscode"
    }
    let results = try await withThrowingTaskGroup(
      of: (Int, Result<OpenVSXExtension?, OpenVSXError>).self
    ) { group in
      for (index, hit) in hits.enumerated() {
        group.addTask { (index, await expand(hit)) }
      }
      var all: [(Int, Result<OpenVSXExtension?, OpenVSXError>)] = []
      for try await result in group { all.append(result) }
      return all.sorted { $0.0 < $1.0 }.map(\.1)
    }
    try Task.checkCancellation()

    if !results.isEmpty, case .failure(let error)? = results.first, results.allSatisfy(\.isFailure) {
      throw error
    }
    return OpenVSXSearchResults(
      extensions: results.compactMap { try? $0.get() },
      failedCount: results.count(where: \.isFailure))
  }

  /// nil for an extension with no usable theme. A cancelled expansion cancels the whole search.
  private func expand(
    _ hit: OpenVSXSearchResponse.Item
  ) async -> Result<OpenVSXExtension?, OpenVSXError> {
    let base = "\(hit.namespace)/\(hit.name)/\(hit.version)"
    do {
      guard let detailURL = URL(string: "\(Self.apiBase)\(base)"),
        let manifestURL = Self.unpkgURL(
          namespace: hit.namespace, name: hit.name, version: hit.version, file: Self.manifestFile)
      else { throw OpenVSXError.invalidResponse }
      async let detail: OpenVSXDetail = decode(detailURL, maxBytes: Self.fileLimit)
      async let manifest: OpenVSXManifest = decode(manifestURL, maxBytes: Self.fileLimit)
      let (detailValue, manifestValue) = try await (detail, manifest)

      let displayName = hit.displayName ?? hit.name
      let downloads = detailValue.downloadCount ?? hit.downloadCount ?? 0
      let variants = (manifestValue.contributes?.themes ?? []).compactMap {
        Self.variant(
          $0, namespace: hit.namespace, name: hit.name, version: hit.version,
          displayName: displayName, license: detailValue.license, downloads: downloads)
      }
      guard !variants.isEmpty else { return .success(nil) }
      return .success(
        OpenVSXExtension(
          namespace: hit.namespace, name: hit.name, version: hit.version,
          displayName: displayName, downloadCount: downloads, license: detailValue.license,
          variants: Array(variants.prefix(Self.maxVariantsPerExtension))))
    } catch let error as OpenVSXError {
      return .failure(error)
    } catch {
      // Cancellation: the group is already cancelled, so what is returned here is discarded.
      return .failure(.network)
    }
  }

  private static func variant(
    _ theme: OpenVSXManifest.Theme, namespace: String, name: String, version: String,
    displayName: String, license: String?, downloads: Int
  ) -> OpenVSXVariant? {
    guard let path = theme.path,
      ThemeFiles.resolve(path, besides: manifestFile, within: root) != nil
    else { return nil }
    let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    guard ["json", "jsonc"].contains((path as NSString).pathExtension.lowercased()) else {
      return nil
    }
    let label = theme.label.flatMap { $0.isEmpty || $0.hasPrefix("%") ? nil : $0 } ?? stem
    let appearance: ThemeDefinition.Appearance? =
      switch theme.uiTheme {
      case "vs", "hc-light": .light
      case "vs-dark", "hc-black": .dark
      default: nil
      }
    return OpenVSXVariant(
      namespace: namespace, extensionName: name, version: version, displayName: displayName,
      license: license, downloadCount: downloads, label: label, appearance: appearance,
      path: path)
  }

  // MARK: - Fetch and install

  /// Fetches the theme file and its `include` chain and maps it. Writes nothing.
  public func fetchTheme(_ variant: OpenVSXVariant) async throws -> ThemeDefinition {
    guard Self.isSafeSegment(variant.namespace), Self.isSafeSegment(variant.extensionName),
      Self.isSafeSegment(variant.version, allowingPlus: true),
      let file = ThemeFiles.resolve(variant.path, besides: Self.manifestFile, within: Self.root)
    else { throw OpenVSXError.unsafePath }

    var files: [String: Data] = [:]
    for _ in 0..<Self.maxFileFetches {
      var missing: URL?
      do {
        return try VSCodeThemeMapper.definition(
          id: ThemeSourceID.openVSX.qualify(
            InstalledThemeSource.localID(for: Self.origin(of: variant))),
          name: variant.label, fileURL: file, within: Self.root, uiTheme: variant.appearance,
          read: { url in
            if let data = files[url.path] { return data }
            missing = url
            throw CocoaError(.fileReadNoSuchFile)
          })
      } catch {
        // The mapper reads one file at a time and stops at the first one it lacks.
        guard let missing else { throw error }
        guard
          let url = Self.unpkgURL(
            namespace: variant.namespace, name: variant.extensionName, version: variant.version,
            file: missing)
        else { throw OpenVSXError.unsafePath }
        files[missing.path] = try await request(url, maxBytes: Self.fileLimit)
      }
    }
    throw ThemeError.includeDepthExceeded
  }

  /// Fetches the theme and saves it. Returns the installed local id; the theme to pick is
  /// `installed:<id>`.
  public func install(
    _ variant: OpenVSXVariant, into source: InstalledThemeSource
  ) async throws -> String {
    let theme = try await fetchTheme(variant)
    // A cancelled apply must not leave a file behind.
    try Task.checkCancellation()
    return try source.install(theme, origin: Self.origin(of: variant))
  }

  /// Re-fetches the latest version of an installed theme's extension and replaces the file. The
  /// theme is found again by its label. Returns the installed local id. Throws
  /// `OpenVSXError.themeGone` when the latest version no longer has it; the file is left alone.
  public func update(
    _ origin: InstalledThemeOrigin, into source: InstalledThemeSource
  ) async throws -> String {
    let parts = origin.extensionID.split(separator: "/").map(String.init)
    guard parts.count == 2, parts.allSatisfy({ Self.isSafeSegment($0) }),
      let url = URL(string: "\(Self.apiBase)\(parts[0])/\(parts[1])")
    else { throw OpenVSXError.unsafePath }
    let latest: OpenVSXSearchResponse.Item = try await decode(url, maxBytes: Self.fileLimit)
    guard Self.isSafeSegment(latest.namespace), Self.isSafeSegment(latest.name),
      Self.isSafeSegment(latest.version, allowingPlus: true)
    else { throw OpenVSXError.invalidResponse }
    let expanded = try await expand(latest).get()
    guard let variant = expanded?.variants.first(where: { $0.label == origin.label }) else {
      throw OpenVSXError.themeGone
    }
    return try await install(variant, into: source)
  }

  private static func origin(of variant: OpenVSXVariant) -> InstalledThemeOrigin {
    InstalledThemeOrigin(
      kind: ThemeSourceID.openVSX.rawValue,
      extensionID: "\(variant.namespace)/\(variant.extensionName)", version: variant.version,
      label: variant.label, license: variant.license)
  }

  // MARK: - Requests

  private func decode<T: Decodable>(_ url: URL, maxBytes: Int) async throws -> T {
    let data = try await request(url, maxBytes: maxBytes)
    do {
      return try JSONDecoder().decode(T.self, from: data)
    } catch {
      throw OpenVSXError.invalidResponse
    }
  }

  private func request(_ url: URL, maxBytes: Int) async throws -> Data {
    try Task.checkCancellation()
    do {
      return try await fetch(url, maxBytes)
    } catch let error as OpenVSXError {
      throw error
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as URLError where error.code == .cancelled {
      throw CancellationError()
    } catch {
      throw OpenVSXError.network
    }
  }

  // MARK: - URLs

  /// An extension file by its virtual path under `file:///extension/`.
  private static func unpkgURL(
    namespace: String, name: String, version: String, file: URL
  ) -> URL? {
    guard isWithinRoot(file) else { return nil }
    let relative = file.standardizedFileURL.path.dropFirst(root.path.count)
      .split(separator: "/", omittingEmptySubsequences: true)
    let encoded = relative.compactMap { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) }
    guard encoded.count == relative.count else { return nil }
    return URL(
      string: "\(unpkgBase)\(namespace)/\(name)/\(version)/extension/\(encoded.joined(separator: "/"))"
    )
  }

  private static func isWithinRoot(_ url: URL) -> Bool { ThemeFiles.isWithin(url, root: root) }

  /// Letters, digits and `._-`, starting with a letter or digit, so it cannot be `.` or `..`.
  private static func isSafeSegment(_ segment: String, allowingPlus: Bool = false) -> Bool {
    guard let first = segment.first, first.isASCII, first.isLetter || first.isNumber else {
      return false
    }
    return segment.allSatisfy {
      $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0) || (allowingPlus && $0 == "+"))
    }
  }

  private static func encodeQuery(_ text: String) -> String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
  }
}

extension Result {
  fileprivate var isFailure: Bool {
    if case .failure = self { true } else { false }
  }
}
