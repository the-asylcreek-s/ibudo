import Foundation

public enum AppStorageNamespace {
  public static let infoDictionaryKey = "IbudoStorageNamespace"
  public static let defaultValue = "Ibudo"

  public static func resolve(from infoDictionary: [String: Any]?) -> String {
    guard
      let value = infoDictionary?[infoDictionaryKey] as? String,
      !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      return defaultValue
    }
    return value
  }
}
