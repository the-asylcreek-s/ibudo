import Foundation
import IbudoCore
import Observation

public enum SSHImportConfirmationFailureCode: String, Equatable, Sendable {
  case confirmationFailed = "confirmation_failed"
  case unconfirmed = "operation_unconfirmed"
  case outcomeLost = "operation_outcome_lost"
}

public enum SSHImportConfirmationResult: Equatable, Sendable {
  case succeeded(importedCount: Int)
  case cancelled
  case failure(SSHImportConfirmationFailureCode)

  public var importedCount: Int? {
    guard case .succeeded(let importedCount) = self else { return nil }
    return importedCount
  }
}

public typealias SSHImportConfirmation =
  @MainActor @Sendable ([String]) async -> SSHImportConfirmationResult

@MainActor
@Observable
public final class SSHImportPreviewState {
  /// The last preview stays after dismissal so the closing sheet keeps its content.
  public private(set) var preview: SSHImportPreview?
  public private(set) var isPresented = false
  public private(set) var selectedAliases: Set<String> = []
  public private(set) var confirmationResult: SSHImportConfirmationResult?
  private var nextConfirmationGeneration: UInt64 = 0
  private var activeConfirmationGeneration: UInt64?

  public init() {}

  public var isConfirming: Bool { activeConfirmationGeneration != nil }

  /// A preview whose import the server lost track of can only be closed.
  public var canConfirm: Bool {
    !isConfirming && confirmationResult != .failure(.outcomeLost)
  }

  public var selectedCount: Int { selectedAliases.count }

  /// Selected aliases in the order the config declares them.
  public var selectedAliasList: [String] {
    preview?.newAliases.filter(selectedAliases.contains) ?? []
  }

  public var confirmationFailureMessage: String? {
    guard case .failure(let code) = confirmationResult else { return nil }
    switch code {
    case .confirmationFailed: return "SSH profiles could not be imported."
    case .unconfirmed:
      return
        "The import is unconfirmed. Keep the same selection and retry to check its original result."
    case .outcomeLost:
      return "The import could not be confirmed. Check your SSH profiles before importing again."
    }
  }

  public var rootFailureMessage: String? {
    guard let failure = preview?.rootFailure else { return nil }
    return switch failure {
    case .unreadableRoot: "Your ~/.ssh/config could not be read."
    case .invalidRoot: "Your ~/.ssh/config is invalid."
    case .resourceLimitExceeded: "Your ~/.ssh/config exceeded the import limits."
    case .previewUnavailable: "The import preview could not be loaded. Try again."
    }
  }

  public func present(_ preview: SSHImportPreview) {
    guard !isConfirming else { return }
    self.preview = preview
    selectedAliases = Set(preview.newAliases)
    confirmationResult = nil
    isPresented = true
  }

  public func presentUnconfirmed(_ preview: SSHImportPreview, aliases: [String]) {
    guard !isConfirming else { return }
    present(preview)
    selectedAliases = Set(aliases)
    confirmationResult = .failure(.unconfirmed)
  }

  public func setSelected(_ alias: String, _ selected: Bool) {
    guard preview?.newAliases.contains(alias) == true else { return }
    if selected {
      selectedAliases.insert(alias)
    } else {
      selectedAliases.remove(alias)
    }
  }

  public func dismiss() {
    isPresented = false
    activeConfirmationGeneration = nil
  }

  public func confirm(
    using confirmation: SSHImportConfirmation
  ) async {
    guard isPresented, canConfirm else { return }
    let aliases = selectedAliasList
    nextConfirmationGeneration += 1
    let generation = nextConfirmationGeneration
    activeConfirmationGeneration = generation
    confirmationResult = nil
    let result = await confirmation(aliases)
    guard activeConfirmationGeneration == generation else { return }
    activeConfirmationGeneration = nil
    confirmationResult = result
    switch result {
    case .succeeded:
      dismiss()
    case .cancelled:
      break
    case .failure:
      break
    }
  }
}
