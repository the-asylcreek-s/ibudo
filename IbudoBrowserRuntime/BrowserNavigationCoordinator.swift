import Foundation
import IbudoCore

@MainActor
public struct BrowserNavigationCoordinator {
  private let store: BrowserRuntimeStore

  public init(store: BrowserRuntimeStore) {
    self.store = store
  }

  public func navigate(
    paneContentID: PaneContentID,
    rawInput: String,
    profileID: BrowserProfileID = .default
  ) -> BrowserURLPolicyResult {
    let trimmedInput = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
    let result = BrowserURLPolicy.resolve(
      rawInput,
      isEmptyNewPane: trimmedInput == "about:blank"
    )

    guard let handle = store.handle(for: paneContentID), handle.profileID == profileID else {
      return result
    }

    if case .embeddedLoad(let url, _) = result {
      handle.navigate(to: url)
    } else if case .emptyNewPane = result, let url = URL(string: "about:blank") {
      handle.navigate(to: url)
    }

    return result
  }
}
