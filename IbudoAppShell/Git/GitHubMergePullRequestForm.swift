import IbudoCore
import Observation
import SwiftUI

public struct GitHubMergePullRequestFormPresentation: Equatable, Sendable {
  public let targetTitle: String
  public let baseTitle: String
  public let headTitle: String
  public let allowedMethods: [GitHubMergeMethod]
  public let selectedMethod: GitHubMergeMethod?
  public let queueStatusTitle: String?
  public let isSubmissionEnabled: Bool
  public let canDeleteLocalHead: Bool
  public let canDeleteRemoteHead: Bool
  public let requiresSwitchForLocalDeletion: Bool
  public let switchTargets: [String]
  public let selectedSwitchTarget: String?

  public init(
    targetTitle: String, baseTitle: String, headTitle: String,
    allowedMethods: [GitHubMergeMethod], selectedMethod: GitHubMergeMethod?,
    queueStatusTitle: String? = nil, isSubmissionEnabled: Bool = true,
    canDeleteLocalHead: Bool = false,
    canDeleteRemoteHead: Bool = false,
    requiresSwitchForLocalDeletion: Bool = false,
    switchTargets: [String] = [], selectedSwitchTarget: String? = nil
  ) {
    self.targetTitle = targetTitle
    self.baseTitle = baseTitle
    self.headTitle = headTitle
    self.allowedMethods = allowedMethods
    self.selectedMethod = selectedMethod
    self.queueStatusTitle = queueStatusTitle
    self.isSubmissionEnabled = isSubmissionEnabled
    self.canDeleteLocalHead = canDeleteLocalHead
    self.canDeleteRemoteHead = canDeleteRemoteHead
    self.requiresSwitchForLocalDeletion = requiresSwitchForLocalDeletion
    self.switchTargets = switchTargets
    self.selectedSwitchTarget = selectedSwitchTarget
  }
}

public struct GitHubMergePullRequestFormValue: Equatable, Sendable {
  public let method: GitHubMergeMethod?
  public let deleteLocalHead: Bool
  public let deleteRemoteHead: Bool
  public let switchTarget: String?

  public init(
    method: GitHubMergeMethod?, deleteLocalHead: Bool,
    deleteRemoteHead: Bool, switchTarget: String?
  ) {
    self.method = method
    self.deleteLocalHead = deleteLocalHead
    self.deleteRemoteHead = deleteRemoteHead
    self.switchTarget = switchTarget
  }
}

@MainActor
@Observable
public final class GitHubMergePullRequestFormState {
  public private(set) var presentation: GitHubMergePullRequestFormPresentation
  public var selectedMethod: GitHubMergeMethod?
  public var deleteLocalHead = false
  public var deleteRemoteHead = false
  public var switchesBranch = false
  public var switchTarget: String?
  public var feedback: String?
  public private(set) var resultTitle: String?
  public private(set) var resultDetails: String?
  public var isPending = false
  public var isTerminal = false
  public private(set) var isLoading: Bool
  public var locksOptions = false
  public var submitTitle: String

  public init(
    presentation: GitHubMergePullRequestFormPresentation,
    isLoading: Bool = false
  ) {
    self.presentation = presentation
    self.isLoading = isLoading
    selectedMethod = presentation.selectedMethod
    switchTarget = presentation.selectedSwitchTarget
    submitTitle = presentation.queueStatusTitle == nil ? "Merge" : "Queue Merge"
  }

  public var value: GitHubMergePullRequestFormValue {
    GitHubMergePullRequestFormValue(
      method: selectedMethod,
      deleteLocalHead: deleteLocalHead,
      deleteRemoteHead: deleteRemoteHead,
      switchTarget: switchesBranch ? switchTarget : nil)
  }

  public var canDeleteLocalHead: Bool {
    presentation.canDeleteLocalHead
      && (!presentation.requiresSwitchForLocalDeletion || validSwitchTarget != nil)
  }

  public var canSubmit: Bool {
    guard resultDetails == nil, !isLoading, presentation.isSubmissionEnabled else {
      return false
    }
    if deleteLocalHead && !canDeleteLocalHead { return false }
    if deleteRemoteHead && !presentation.canDeleteRemoteHead { return false }
    if switchesBranch && validSwitchTarget == nil { return false }
    return true
  }

  public func reconcile() {
    if !canDeleteLocalHead {
      deleteLocalHead = false
    }
    if !presentation.canDeleteRemoteHead {
      deleteRemoteHead = false
    }
    if presentation.switchTargets.isEmpty {
      switchesBranch = false
    }
  }

  public func apply(_ presentation: GitHubMergePullRequestFormPresentation) {
    self.presentation = presentation
    selectedMethod = presentation.selectedMethod
    switchTarget = presentation.selectedSwitchTarget
    submitTitle = presentation.queueStatusTitle == nil ? "Merge" : "Queue Merge"
    isLoading = false
    feedback = nil
    reconcile()
  }

  public func failLoading(_ message: String) {
    isLoading = false
    isTerminal = true
    feedback = message
  }

  public func showResult(title: String, details: String) {
    resultTitle = title
    resultDetails = details
    feedback = nil
    isPending = false
    isTerminal = true
  }

  private var validSwitchTarget: String? {
    guard switchesBranch, let switchTarget,
      presentation.switchTargets.contains(switchTarget)
    else { return nil }
    return switchTarget
  }
}

public struct GitHubMergePullRequestFormView: View {
  @Bindable private var state: GitHubMergePullRequestFormState
  private let changed: @MainActor () -> Void
  private let submit: @MainActor () -> Void
  private let cancel: @MainActor () -> Void

  public init(
    state: GitHubMergePullRequestFormState,
    changed: @escaping @MainActor () -> Void,
    submit: @escaping @MainActor () -> Void,
    cancel: @escaping @MainActor () -> Void
  ) {
    self.state = state
    self.changed = changed
    self.submit = submit
    self.cancel = cancel
  }

  public var body: some View {
    VStack(spacing: 0) {
      header
      SeparatorLine(axis: .horizontal)
      form
      SeparatorLine(axis: .horizontal)
      footer
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background {
      WindowGlassBackground()
        .ignoresSafeArea()
    }
    .onChange(of: state.selectedMethod) { _, _ in changed() }
    .onChange(of: state.deleteLocalHead) { _, _ in changed() }
    .onChange(of: state.deleteRemoteHead) { _, _ in changed() }
    .onChange(of: state.switchesBranch) { _, _ in changed() }
    .onChange(of: state.switchTarget) { _, _ in changed() }
  }

  private var header: some View {
    HStack {
      VStack(alignment: .leading, spacing: 4) {
        Text(state.resultTitle ?? "Merge Pull Request")
          .font(AppChromeStyle.titleFont(size: 14))
        Text(state.presentation.targetTitle)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.secondaryText)
      }
      Spacer(minLength: 0)
      Text("\(state.presentation.baseTitle) ← \(state.presentation.headTitle)")
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(AppChromeStyle.secondaryText)
    }
    .padding(AppChromeStyle.innerPadding)
    .accessibilityIdentifier("github-merge-context")
  }

  private var form: some View {
    VStack(alignment: .leading, spacing: 16) {
      if let resultDetails = state.resultDetails {
        ScrollView {
          Text(resultDetails)
            .font(AppChromeStyle.bodyFont(size: 12))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .accessibilityIdentifier("github-merge-result")
      } else {
        if state.isLoading {
          HStack(spacing: 8) {
            ProgressView()
              .controlSize(.small)
            Text("Loading merge options…")
              .font(AppChromeStyle.bodyFont(size: 12))
              .foregroundStyle(AppChromeStyle.secondaryText)
          }
          .accessibilityIdentifier("github-merge-loading")
        } else if state.presentation.allowedMethods.isEmpty {
          Text(state.presentation.queueStatusTitle ?? "Merge queue method is fixed.")
            .font(AppChromeStyle.bodyFont(size: 12))
            .foregroundStyle(AppChromeStyle.secondaryText)
            .accessibilityIdentifier("github-merge-queue-status")
        } else {
          HStack(spacing: 8) {
            Text("Merge method")
            IbudoPopUpButton(
              selection: $state.selectedMethod,
              options: state.presentation.allowedMethods.map { (Optional($0), $0.displayTitle) },
              fontSize: 12,
              accessibilityLabel: "Merge method",
              accessibilityIdentifier: "github-merge-method"
            )
          }
        }

        Toggle("Delete local head", isOn: $state.deleteLocalHead)
          .disabled(state.isPending || state.locksOptions || !state.canDeleteLocalHead)
          .accessibilityIdentifier("github-merge-delete-local")

        Toggle("Delete remote head", isOn: $state.deleteRemoteHead)
          .disabled(
            state.isPending || state.locksOptions
              || !state.presentation.canDeleteRemoteHead
          )
          .accessibilityIdentifier("github-merge-delete-remote")

        HStack {
          Toggle("Switch branch and fast-forward", isOn: $state.switchesBranch)
            .disabled(
              state.isPending || state.locksOptions
                || state.presentation.switchTargets.isEmpty
            )
            .accessibilityIdentifier("github-merge-switch")

          if !state.presentation.switchTargets.isEmpty {
            IbudoPopUpButton(
              selection: $state.switchTarget,
              options: state.presentation.switchTargets.map { (Optional($0), $0) },
              fontSize: 12,
              accessibilityLabel: "Switch target",
              accessibilityIdentifier: "github-merge-switch-target"
            )
            .frame(width: 220)
            .disabled(state.isPending || state.locksOptions || !state.switchesBranch)
          }
        }
      }

      Spacer(minLength: 0)
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .toggleStyle(.checkbox)
    .padding(AppChromeStyle.innerPadding)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private var footer: some View {
    HStack(spacing: 10) {
      if let feedback = state.feedback {
        Text(feedback)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(IbudoTheme.error)
          .lineLimit(2)
          .accessibilityIdentifier("github-merge-feedback")
      }

      Spacer(minLength: 0)

      Button(action: cancel) {
        Text(state.resultDetails == nil ? "Cancel" : "Close")
          .font(AppChromeStyle.bodyFont(size: 12))
      }
      .keyboardShortcut(.cancelAction)
      .disabled(state.isPending)
      .accessibilityIdentifier("github-modal-cancel")

      if state.resultDetails == nil {
        Button(action: submit) { Text(state.submitTitle).font(AppChromeStyle.bodyFont(size: 12)) }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
          .disabled(state.isPending || state.isTerminal || !state.canSubmit)
          .accessibilityIdentifier("github-merge-submit")
      }
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .padding(AppChromeStyle.innerPadding)
  }
}

extension GitHubMergeMethod {
  fileprivate var displayTitle: String {
    switch self {
    case .mergeCommit: "Merge commit"
    case .squash: "Squash"
    case .rebase: "Rebase"
    }
  }
}
