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

  init(profileID: BrowserProfileID, websiteDataStore: WKWebsiteDataStore) {
    self.profileID = profileID
    self.websiteDataStore = websiteDataStore
  }
}
@MainActor
public struct BrowserProfileDataStoreProvider {
  public init() {}

  public func dataStore(for profileID: BrowserProfileID) -> BrowserProfileDataStoreResult {
    guard profileID == .default else {
      return .failure(.profileUnavailable)
    }

    return .available(
      BrowserProfileDataStore(
        profileID: profileID,
        websiteDataStore: WKWebsiteDataStore.default()
      )
    )
  }
}
