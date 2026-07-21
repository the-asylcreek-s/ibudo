import Foundation
import IbudoCore
import WebKit

public enum BrowserProfileDataStoreFailure: Equatable, Sendable {
  case profileUnavailable
}

public enum BrowserProfileDataStoreResult: Sendable {
  case available(BrowserProfileDataStore)
  case failure(BrowserProfileDataStoreFailure)
}

public struct BrowserProfileDataStore: @unchecked Sendable {
  public let profileID: BrowserProfileID
  let websiteDataStore: WKWebsiteDataStore

  public init(profileID: BrowserProfileID, websiteDataStore: WKWebsiteDataStore) {
    self.profileID = profileID
    self.websiteDataStore = websiteDataStore
  }
}
@MainActor
public struct BrowserProfileDataStoreProvider {
  private let resolve: @MainActor (BrowserProfileID) -> BrowserProfileDataStoreResult

  public init(
    resolve: @escaping @MainActor (BrowserProfileID) -> BrowserProfileDataStoreResult
  ) {
    self.resolve = resolve
  }

  public init() {
    resolve = { profileID in
      guard profileID == .default else {
        return .failure(.profileUnavailable)
      }

      return .available(BrowserProfileDataStore(
        profileID: profileID,
        websiteDataStore: WKWebsiteDataStore.default()))
    }
  }

  public func dataStore(for profileID: BrowserProfileID) -> BrowserProfileDataStoreResult {
    resolve(profileID)
  }
}
