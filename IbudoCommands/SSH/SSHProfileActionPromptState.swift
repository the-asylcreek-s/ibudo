import Foundation

final class SSHProfileActionPromptState: @unchecked Sendable {
  enum Domain: Sendable, Hashable {
    case operation
    case conflict
  }

  private static let capacity = 128
  private let lock = NSLock()
  private var emissions: [Domain: [Emission]] = [:]

  func register(confirmationID: String, requestKey: String, domain: Domain) {
    lock.withLock {
      var domainEmissions = emissions[domain, default: []]
      guard
        !domainEmissions.contains(where: {
          $0.confirmationID == confirmationID && $0.requestKey == requestKey
        })
      else { return }
      domainEmissions.append(Emission(confirmationID: confirmationID, requestKey: requestKey))
      if domainEmissions.count > Self.capacity { domainEmissions.removeFirst() }
      emissions[domain] = domainEmissions
    }
  }

  func consume(confirmationID: String, requestKey: String, domain: Domain) -> Bool {
    lock.withLock {
      guard var domainEmissions = emissions[domain],
        let index = domainEmissions.firstIndex(where: {
          $0.confirmationID == confirmationID && $0.requestKey == requestKey
        })
      else { return false }
      domainEmissions.remove(at: index)
      emissions[domain] = domainEmissions
      return true
    }
  }

  private struct Emission {
    let confirmationID: String
    let requestKey: String
  }
}
