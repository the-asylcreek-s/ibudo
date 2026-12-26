public struct UploadPickerEntry: Identifiable, Sendable {
  public let path: String
  public let name: String
  public let isDirectory: Bool
  public let size: Int64
  public var id: String { path }
  public init(path: String, name: String, isDirectory: Bool, size: Int64) {
    self.path = path
    self.name = name
    self.isDirectory = isDirectory
    self.size = size
  }
}

public struct UploadPickerListing: Sendable {
  public let entries: [UploadPickerEntry]
  /// Names of the folder's symbolic links, which `entries` leaves out.
  public let links: [String]
  /// How many entries the folder holds when `entries` is cut short.
  public let limitedTotal: Int?
  public init(_ entries: [UploadPickerEntry], links: [String] = [], limitedTotal: Int? = nil) {
    self.entries = entries
    self.links = links
    self.limitedTotal = limitedTotal
  }
}
